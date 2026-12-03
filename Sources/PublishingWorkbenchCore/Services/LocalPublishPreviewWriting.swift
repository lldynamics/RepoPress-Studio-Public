import CryptoKit
import Foundation

extension LocalPublishPreviewService {
  public func write(package: PublishPackage, profile: SiteProfile) throws -> [String] {
    guard let rootURL = profile.localRepositoryRootURL else {
      throw LocalPublishPreviewError.missingRepositoryRoot
    }
    return try writeWithEvidence(package: package, rootURL: rootURL, profile: profile).writtenPaths
  }

  public func write(preview: LocalPublishPreview, profile: SiteProfile) throws -> [String] {
    guard let rootURL = profile.localRepositoryRootURL else {
      throw LocalPublishPreviewError.missingRepositoryRoot
    }
    return try writeWithEvidence(
      package: preview.package, rootURL: rootURL, preview: preview, profile: profile
    ).writtenPaths
  }

  public func writeAsync(package: PublishPackage, profile: SiteProfile) async throws -> [String] {
    try await Task.detached(priority: .userInitiated) {
      try write(package: package, profile: profile)
    }.value
  }

  public func writeAsync(preview: LocalPublishPreview, profile: SiteProfile) async throws
    -> [String]
  {
    try await Task.detached(priority: .userInitiated) {
      try write(preview: preview, profile: profile)
    }.value
  }

  func write(package: PublishPackage, rootURL: URL) throws -> [String] {
    try writeWithEvidence(package: package, rootURL: rootURL).writtenPaths
  }

  func write(preview: LocalPublishPreview, rootURL: URL) throws -> [String] {
    try writeWithEvidence(package: preview.package, rootURL: rootURL, preview: preview).writtenPaths
  }

  func writeWithEvidence(
    package: PublishPackage,
    rootURL: URL,
    preview: LocalPublishPreview? = nil,
    profile: SiteProfile? = nil,
    beforeDestinationIsolation: ((URL) throws -> Void)? = nil,
    afterDestinationIsolation: ((URL) throws -> Void)? = nil
  ) throws -> LocalPublishWriteResult {
    try withRepositoryWriteLock(at: rootURL, profile: profile) {
      try recoverInterruptedTransactionWhileLocked(at: rootURL)
      return try writeAfterRecoveryWhileLocked(
        package: package, rootURL: rootURL, preview: preview,
        beforeDestinationIsolation: beforeDestinationIsolation,
        afterDestinationIsolation: afterDestinationIsolation
      )
    }
  }

  /// The caller holds the repository write lock and has already recovered the
  /// previous transaction, before capturing any new autosave baseline.
  func writeAfterRecoveryWhileLocked(
    package: PublishPackage,
    rootURL: URL,
    preview: LocalPublishPreview?,
    preservingUnchangedImages: Bool = false,
    beforeDestinationIsolation: ((URL) throws -> Void)? = nil,
    afterDestinationIsolation: ((URL) throws -> Void)? = nil
  ) throws -> LocalPublishWriteResult {
    let previewBaseStates: [String: LocalPublishFileState]?
    let previewSourceStates: [String: LocalPublishSourceFileState]?
    if let preview {
      previewBaseStates = try expectedBaseStates(for: package, preview: preview)
      previewSourceStates = try expectedSourceStates(for: package, preview: preview)
    } else {
      previewBaseStates = nil
      previewSourceStates = nil
    }
    var seenDestinationPaths = Set<String>()
    let allPreparedWrites = try package.files.map { file -> PreparedLocalPublishWrite in
      guard !isGitControlPath(file.repositoryPath) else {
        throw LocalPublishPreviewError.unsafePath(file.repositoryPath)
      }
      let destinationURL = try validatedDestinationURLForWrite(
        rootURL: rootURL,
        repositoryPath: file.repositoryPath
      )
      guard seenDestinationPaths.insert(destinationURL.path).inserted else {
        throw LocalPublishPreviewError.unsafePath(file.repositoryPath)
      }

      if file.operation == .delete {
        return PreparedLocalPublishWrite(
          file: file,
          destinationURL: destinationURL,
          sourceURL: nil,
          expectedSourceState: nil
        )
      }

      let sourceURL: URL?
      let expectedSourceState: LocalPublishSourceFileState?
      switch file.kind {
      case .markdown:
        sourceURL = nil
        expectedSourceState = nil
      case .image, .video:
        guard let sourceFilePath = file.sourceFilePath else {
          throw LocalPublishPreviewError.missingSource(file.repositoryPath)
        }
        let candidate = URL(fileURLWithPath: sourceFilePath)
        let currentSourceState = try localPublishSourceFileState(
          at: candidate,
          repositoryPath: file.repositoryPath
        )
        let normalizedPath = file.repositoryPath.normalizedRelativePath()
        if let previewSourceState = previewSourceStates?[normalizedPath],
          currentSourceState != previewSourceState
        {
          throw LocalPublishPreviewError.sourcePreviewOutdated(file.repositoryPath)
        }
        expectedSourceState = currentSourceState
        sourceURL = candidate
      }
      return PreparedLocalPublishWrite(
        file: file,
        destinationURL: destinationURL,
        sourceURL: sourceURL,
        expectedSourceState: expectedSourceState
      )
    }

    for prepared in allPreparedWrites {
      try validatePreviewBaseline(
        for: prepared.file,
        destinationURL: prepared.destinationURL,
        expectedBaseStates: previewBaseStates
      )
    }

    // Live autosave reuses identical managed images without replacing their
    // inode or making a full rollback copy on every body edit. Preserve their
    // preview evidence and recheck it while the Markdown transaction applies.
    // Explicit publish keeps its existing behavior unless this is opted into.
    let preservedImages = allPreparedWrites.filter { prepared in
      guard preservingUnchangedImages, prepared.file.kind == .image,
        prepared.file.operation == .upsert,
        let sourceState = prepared.expectedSourceState,
        let baseline = previewBaseStates?[prepared.file.repositoryPath.normalizedRelativePath()]
      else { return false }
      return baseline == .fileDigest(sourceState.sha256)
    }
    let preservedPaths = Set(
      preservedImages.map { $0.file.repositoryPath.normalizedRelativePath() })
    let preparedWrites = allPreparedWrites.filter {
      !preservedPaths.contains($0.file.repositoryPath.normalizedRelativePath())
    }
    func validatePreservedImages() throws {
      for prepared in preservedImages {
        try validatePreviewBaseline(
          for: prepared.file, destinationURL: prepared.destinationURL,
          expectedBaseStates: previewBaseStates)
        if let sourceURL = prepared.sourceURL {
          guard
            try localPublishSourceFileState(
              at: sourceURL, repositoryPath: prepared.file.repositoryPath)
              == prepared.expectedSourceState
          else {
            throw LocalPublishPreviewError.sourcePreviewOutdated(prepared.file.repositoryPath)
          }
        }
      }
    }

    // Keep the rollback payload on the repository volume. The journal and
    // its digests are stored separately in the app's private state directory.
    try validateLocalPublishTransactionDirectory(for: rootURL, create: true)
    let rollbackDirectory = rootURL.standardizedFileURL
      .appendingPathComponent(
        ".repopress-local-publish-rollback-\(UUID().uuidString)",
        isDirectory: true
      )
    try fileManager.createDirectory(at: rollbackDirectory, withIntermediateDirectories: true)

    var writtenPaths: [String] = []
    var transactionEntries: [LocalPublishTransactionEntry] = []
    var appliedStates: [LocalPublishFileState] = []
    let transactionURL = localPublishTransactionURL(for: rootURL)
    var transactionStarted = false
    do {
      // Prepare every backup before the first destination is changed, then
      // persist the journal. A process stop at any later point can restore all
      // paths, including files that did not exist before this publish.
      for (index, prepared) in preparedWrites.enumerated() {
        guard !isGitControlPath(prepared.file.repositoryPath) else {
          throw LocalPublishPreviewError.unsafePath(prepared.file.repositoryPath)
        }
        let destinationURL = prepared.destinationURL
        try validatePreviewBaseline(
          for: prepared.file,
          destinationURL: destinationURL,
          expectedBaseStates: previewBaseStates
        )
        let backupURL: URL?
        if fileManager.fileExists(atPath: destinationURL.path) {
          let candidate = rollbackDirectory.appendingPathComponent("\(index)-backup")
          try fileManager.copyItem(at: destinationURL, to: candidate)
          backupURL = candidate
        } else {
          backupURL = nil
        }
        let originalState: LocalPublishFileState
        if let backupURL {
          originalState = try localPublishFileState(at: backupURL, fileManager: fileManager)
        } else {
          originalState = .missing
        }
        let intendedState: LocalPublishFileState
        if prepared.file.operation == .delete {
          intendedState = .missing
        } else if let sourceState = prepared.expectedSourceState {
          intendedState = .fileDigest(sourceState.sha256)
        } else {
          intendedState = .fileDigest(
            Data(SHA256.hash(data: Data((prepared.file.content ?? "").utf8))))
        }
        transactionEntries.append(
          LocalPublishTransactionEntry(
            repositoryPath: prepared.file.repositoryPath.normalizedRelativePath(),
            backupFileName: backupURL?.lastPathComponent,
            originalState: originalState,
            intendedState: intendedState
          )
        )
      }
      try persistLocalPublishTransaction(
        LocalPublishTransaction(
          phase: .applying,
          rollbackDirectoryPath: rollbackDirectory.path,
          entries: transactionEntries
        ),
        at: transactionURL
      )
      transactionStarted = true

      for (index, prepared) in preparedWrites.enumerated() {
        let destinationURL =
          prepared.file.operation == .delete
          ? prepared.destinationURL
          : try safeDestinationURLForWrite(
            rootURL: rootURL,
            repositoryPath: prepared.file.repositoryPath
          )
        try validatePreviewBaseline(
          for: prepared.file,
          destinationURL: destinationURL,
          expectedBaseStates: previewBaseStates
        )
        guard
          try localPublishFileState(at: destinationURL, fileManager: fileManager)
            == transactionEntries[index].originalState
        else {
          throw LocalPublishPreviewError.rollbackConflict(prepared.file.repositoryPath)
        }
        try applyPreparedWrite(
          prepared,
          destinationURL: destinationURL,
          originalState: transactionEntries[index].originalState ?? .missing,
          rollbackDirectory: rollbackDirectory,
          beforeDestinationIsolation: beforeDestinationIsolation,
          afterDestinationIsolation: afterDestinationIsolation
        )
        let appliedState = try localPublishFileState(at: destinationURL, fileManager: fileManager)
        appliedStates.append(appliedState)
        writtenPaths.append(prepared.file.repositoryPath)
      }
      try validatePreservedImages()
      try persistLocalPublishTransaction(
        LocalPublishTransaction(
          phase: .committed,
          rollbackDirectoryPath: rollbackDirectory.path,
          entries: transactionEntries
        ),
        at: transactionURL
      )
    } catch {
      do {
        if fileManager.fileExists(atPath: transactionURL.path) || isSymbolicLink(transactionURL) {
          try recoverInterruptedTransactionWhileLocked(at: rootURL)
        } else if transactionStarted {
          // The journal vanished after applying began. Keep the original
          // backups for review instead of guessing which paths are ours.
          throw LocalPublishPreviewError.recoveryFailed(
            "事务日志缺失，回滚目录已保留：\(rollbackDirectory.path)")
        } else {
          try removeRollbackDirectoryIfPresent(rollbackDirectory)
        }
      } catch let rollbackError {
        throw LocalPublishPreviewError.rollbackFailed(
          original: error.localizedDescription,
          rollback: rollbackError.localizedDescription
        )
      }
      throw error
    }
    do {
      try cleanUpFinishedTransaction(at: transactionURL, rollbackDirectory: rollbackDirectory)
    } catch let cleanupError {
      throw LocalPublishPreviewError.recoveryFailed(
        "本地文件已写入，但事务清理失败：\(cleanupError.localizedDescription)。日志保留在 \(transactionURL.path)"
      )
    }
    return LocalPublishWriteResult(
      writtenPaths: writtenPaths,
      appliedStatesByRepositoryPath: Dictionary(
        uniqueKeysWithValues: zip(
          writtenPaths,
          appliedStates
        )
      )
    )
  }

  private func applyPreparedWrite(
    _ prepared: PreparedLocalPublishWrite,
    destinationURL: URL,
    originalState: LocalPublishFileState,
    rollbackDirectory: URL,
    beforeDestinationIsolation: ((URL) throws -> Void)?,
    afterDestinationIsolation: ((URL) throws -> Void)?
  ) throws {
    try beforeDestinationIsolation?(destinationURL)
    // Recovery already recognizes this prefix as evidence that must not be
    // deleted after an interruption or an unresolved concurrent save.
    let isolatedURL = rollbackDirectory.appendingPathComponent("recovery-current-\(UUID())")
    var hasIsolatedDestination = false
    do {
      if originalState != .missing {
        try moveRecoveryFileExclusively(from: destinationURL, to: isolatedURL)
        hasIsolatedDestination = true
        guard try localPublishFileState(at: isolatedURL, fileManager: fileManager) == originalState
        else { throw LocalPublishPreviewError.rollbackConflict(prepared.file.repositoryPath) }
      }
      try afterDestinationIsolation?(destinationURL)
      switch prepared.file.operation {
      case .delete:
        // The original is isolated. Never remove a replacement at its old path.
        guard try localPublishFileState(at: destinationURL, fileManager: fileManager) == .missing
        else { throw LocalPublishPreviewError.rollbackConflict(prepared.file.repositoryPath) }
      case .upsert:
        switch prepared.file.kind {
        case .markdown:
          let stagingURL = rollbackDirectory.appendingPathComponent("markdown-stage-\(UUID())")
          defer { try? fileManager.removeItem(at: stagingURL) }
          try Data((prepared.file.content ?? "").utf8).write(
            to: stagingURL, options: .withoutOverwriting)
          try moveRecoveryFileExclusively(from: stagingURL, to: destinationURL)
        case .image, .video:
          guard let sourceURL = prepared.sourceURL else {
            throw LocalPublishPreviewError.missingSource(prepared.file.repositoryPath)
          }
          try replaceBinaryFileAtomically(
            sourceURL: sourceURL,
            expectedSourceState: prepared.expectedSourceState,
            destinationURL: destinationURL,
            repositoryPath: prepared.file.repositoryPath,
            requiresMissingDestination: true
          )
        }
      }
      if hasIsolatedDestination {
        guard try localPublishFileState(at: isolatedURL, fileManager: fileManager) == originalState
        else { throw LocalPublishPreviewError.rollbackConflict(prepared.file.repositoryPath) }
        try fileManager.removeItem(at: isolatedURL)
      }
    } catch {
      if hasIsolatedDestination, fileManager.fileExists(atPath: isolatedURL.path) {
        // Restore only into an empty destination; preserve both versions when
        // another editor has created the path or changed the isolated original.
        do {
          try moveRecoveryFileExclusively(from: isolatedURL, to: destinationURL)
        } catch {
          throw LocalPublishPreviewError.recoveryFailed("并发修改已保留，需核对：\(isolatedURL.path)")
        }
      }
      throw error
    }
  }

  private func expectedBaseStates(
    for package: PublishPackage,
    preview: LocalPublishPreview
  ) throws -> [String: LocalPublishFileState] {
    guard preview.package == package else {
      throw LocalPublishPreviewError.invalidPreview("发布包已变化")
    }

    var result: [String: LocalPublishFileState] = [:]
    for file in package.files {
      let normalizedPath = file.repositoryPath.normalizedRelativePath()
      guard result[normalizedPath] == nil,
        let diff = preview.fileDiffs.first(where: {
          $0.path.normalizedRelativePath() == normalizedPath
        }),
        let baselineState = diff.baselineState
      else {
        throw LocalPublishPreviewError.invalidPreview(file.repositoryPath)
      }
      result[normalizedPath] = baselineState
    }
    return result
  }

  private func expectedSourceStates(
    for package: PublishPackage,
    preview: LocalPublishPreview
  ) throws -> [String: LocalPublishSourceFileState] {
    var result: [String: LocalPublishSourceFileState] = [:]
    for file in package.files where file.operation == .upsert && file.kind != .markdown {
      let normalizedPath = file.repositoryPath.normalizedRelativePath()
      guard result[normalizedPath] == nil,
        let diff = preview.fileDiffs.first(where: {
          $0.path.normalizedRelativePath() == normalizedPath
        }),
        let sourceState = diff.sourceState
      else {
        throw LocalPublishPreviewError.invalidPreview(file.repositoryPath)
      }
      result[normalizedPath] = sourceState
    }
    return result
  }

  private func validatePreviewBaseline(
    for file: PublishPackageFile,
    destinationURL: URL,
    expectedBaseStates: [String: LocalPublishFileState]?
  ) throws {
    guard let expectedBaseStates else { return }
    let normalizedPath = file.repositoryPath.normalizedRelativePath()
    guard let expectedState = expectedBaseStates[normalizedPath] else {
      throw LocalPublishPreviewError.invalidPreview(file.repositoryPath)
    }
    let currentState = try localPublishFileState(at: destinationURL, fileManager: fileManager)
    guard currentState == expectedState else {
      throw LocalPublishPreviewError.previewOutdated(file.repositoryPath)
    }
  }

}
