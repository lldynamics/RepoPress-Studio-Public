import Foundation

extension WorkbenchPersistence {
  public func exportRecoveryFiles(to directoryURL: URL) throws -> URL {
    try withRecordFileLock {
      try archiveRecoveryFiles(in: directoryURL, folderPrefix: "PersonalSitePublisher-Recovery")
    }
  }

  /// Validates a chosen snapshot before archiving the unreadable files and
  /// replacing both persistence copies. The live store should restart before it
  /// uses this file so no state from the temporary blank workbench is merged in.
  @discardableResult
  public func installRecoverySnapshot(from sourceURL: URL) throws -> URL {
    try installRecoverySnapshot(
      from: sourceURL,
      fileOperations: WorkbenchRecoveryFileOperations(
        writeAtomically: { data, destinationURL in
          try writeStorageData(data, to: destinationURL)
        },
        archiveExistingSnapshots: {
          try archiveUnrecoverableSnapshotFilesUnlocked()
        }
      )
    )
  }

  @discardableResult
  func installRecoverySnapshot(
    from sourceURL: URL,
    fileOperations: WorkbenchRecoveryFileOperations
  ) throws -> URL {
    try withRecordFileLock {
      try validateRecoveryBaseline()
      let archive = try installRecoverySnapshotUnlocked(
        from: sourceURL, fileOperations: fileOperations)
      baseline.observe(try currentStorageVersion(), for: fileURL.path)
      return archive
    }
  }

  private func installRecoverySnapshotUnlocked(
    from sourceURL: URL,
    fileOperations: WorkbenchRecoveryFileOperations
  ) throws -> URL {
    let data: Data
    do {
      // Resolve either a portable legacy snapshot or a record manifest while
      // its sibling document directory is still in the source location.
      let snapshot = try loadStoredSnapshot(at: sourceURL)
      data = try JSONEncoder.workbench.encode(snapshot)
    } catch {
      throw WorkbenchPersistenceError.invalidRecoverySnapshot(error.localizedDescription)
    }
    do {
      try validateSnapshotData(data)
    } catch {
      throw WorkbenchPersistenceError.invalidRecoverySnapshot(error.localizedDescription)
    }

    let fileManager = FileManager.default
    let parentDirectoryURL = fileURL.deletingLastPathComponent()
    try fileManager.createDirectory(
      at: parentDirectoryURL,
      withIntermediateDirectories: true
    )

    let stagingDirectoryURL = parentDirectoryURL.appendingPathComponent(
      ".workbench-recovery-\(UUID().uuidString)",
      isDirectory: true
    )
    try fileManager.createDirectory(
      at: stagingDirectoryURL,
      withIntermediateDirectories: false
    )
    defer {
      try? fileManager.removeItem(at: stagingDirectoryURL)
    }

    let stagedPrimaryURL = stagingDirectoryURL.appendingPathComponent(fileURL.lastPathComponent)
    let stagedLastKnownGoodURL = stagingDirectoryURL.appendingPathComponent(
      lastKnownGoodURL.lastPathComponent
    )
    do {
      try fileOperations.writeAtomically(data, stagedPrimaryURL)
      try fileOperations.writeAtomically(data, stagedLastKnownGoodURL)
      try validateStagedRecoverySnapshot(at: stagedPrimaryURL, expectedData: data)
      try validateStagedRecoverySnapshot(at: stagedLastKnownGoodURL, expectedData: data)
    } catch let error as WorkbenchRecoveryTransactionError {
      throw error
    } catch {
      throw WorkbenchRecoveryTransactionError.stagingFailed(error.localizedDescription)
    }

    let archiveURL: URL
    do {
      archiveURL = try fileOperations.archiveExistingSnapshots()
    } catch {
      throw WorkbenchRecoveryTransactionError.archiveFailed(error.localizedDescription)
    }
    do {
      try fileOperations.writeAtomically(data, lastKnownGoodURL)
    } catch {
      throw WorkbenchRecoveryTransactionError.backupInstallFailed(error.localizedDescription)
    }
    do {
      try fileOperations.writeAtomically(data, fileURL)
    } catch {
      throw WorkbenchRecoveryTransactionError.primaryInstallFailed(error.localizedDescription)
    }
    // Reclaim only byte-identical archived generations after both portable snapshots are installed.
    retireArchivedRecordDirectories(in: archiveURL, installedSnapshot: data)
    return archiveURL
  }

  private func validateStagedRecoverySnapshot(at url: URL, expectedData: Data) throws {
    let stagedData = try BoundedFileReader.data(
      at: url,
      maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount
    )
    guard stagedData == expectedData else {
      throw WorkbenchRecoveryTransactionError.stagedDataMismatch(url.lastPathComponent)
    }
    try validateSnapshotData(stagedData)
  }

  /// Preserves both unreadable persistence copies before an explicit reset.
  @discardableResult
  public func archiveUnrecoverableSnapshotFiles() throws -> URL {
    try withRecordFileLock {
      try validateRecoveryBaseline()
      let archive = try archiveUnrecoverableSnapshotFilesUnlocked()
      baseline.observe(try currentStorageVersion(), for: fileURL.path)
      return archive
    }
  }

  /// Caller must hold the record file lock, including injected recovery operations.
  func archiveUnrecoverableSnapshotFilesUnlocked() throws -> URL {
    try archiveRecoveryFiles(
      in: recoveryArchiveDirectoryURL,
      folderPrefix: "UnrecoverableWorkbench"
    )
  }

  private func validateRecoveryBaseline() throws {
    _ = try validatePersistenceBaseline(
      missingMessage: CoreL10n.text("主工作台数据文件已缺失。请重新载入后再恢复数据。"),
      changedMessage: CoreL10n.text("工作台存储状态已发生变化。请重新载入后再恢复数据。"),
      requiresBaseline: false
    )
  }

  private func archiveRecoveryFiles(in parentDirectoryURL: URL, folderPrefix: String) throws -> URL
  {
    let fileManager = FileManager.default
    let sourceURLs = try [fileURL, lastKnownGoodURL].filter { try storagePathExists($0) }
    let generations = try recordDirectoriesForRecovery(markers: sourceURLs)
    guard !sourceURLs.isEmpty || !generations.isEmpty else {
      throw WorkbenchPersistenceError.recoveryFilesUnavailable
    }

    try rejectStorageSymlink(parentDirectoryURL)
    let destination = parentDirectoryURL.standardizedFileURL.resolvingSymlinksInPath().path
    let storeRoot = recordStoreDirectoryURL.standardizedFileURL.resolvingSymlinksInPath().path
    guard destination != storeRoot, !destination.hasPrefix(storeRoot + "/") else {
      throw WorkbenchPersistenceError.recoveryFilesUnavailable
    }
    try fileManager.createDirectory(at: parentDirectoryURL, withIntermediateDirectories: true)
    let archiveURL = parentDirectoryURL.appendingPathComponent(
      "\(folderPrefix)-\(UUID().uuidString)",
      isDirectory: true
    )
    try fileManager.createDirectory(at: archiveURL, withIntermediateDirectories: false)
    do {
      for sourceURL in sourceURLs {
        try copyRecoveryItem(
          sourceURL, to: archiveURL.appendingPathComponent(sourceURL.lastPathComponent))
      }
      if !generations.isEmpty {
        let store = archiveURL.appendingPathComponent(recordStoreDirectoryURL.lastPathComponent)
        try fileManager.createDirectory(at: store, withIntermediateDirectories: false)
        for directory in generations {
          try copyRecoveryItem(
            directory, to: store.appendingPathComponent(directory.lastPathComponent))
        }
      }
    } catch {
      do {
        try fileManager.removeItem(at: archiveURL)
      } catch let cleanupError {
        throw WorkbenchPersistenceError.recoveryArchiveCleanupFailed(
          path: archiveURL.path,
          reason: "复制失败：\(error.localizedDescription)；清理失败：\(cleanupError.localizedDescription)"
        )
      }
      throw error
    }
    return archiveURL
  }

}
