import Foundation
import PublishingCoreSupport

struct KnowledgeRecycleBinDeletionResult: Sendable {
  let removedIDs: [UUID]
  let failedDocumentCount: Int
  let removedStoredFileCount: Int
  let failedStoredFileCount: Int
  let wasCancelled: Bool
}

extension KnowledgeLibraryService {
  public static func restoreComparisonDocumentCount(rootURL: URL) throws -> Int {
    let url = rootURL.appendingPathComponent(KnowledgeLibraryBackupService.databaseFileName)
    let database = try KnowledgeDatabase(readOnlyBackupURL: url)
    return try database.withLock {
      try database.scalarIntUnlocked("SELECT COUNT(*) FROM knowledge_documents;")
    }
  }

  public func exportDocuments(
    documentIDs: Set<UUID>,
    to destinationDirectory: URL
  ) async throws -> KnowledgeBatchExportReport {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.exportDocumentsSynchronously(
        documentIDs: documentIDs,
        to: destinationDirectory
      )
    }
  }

  public func createBackup(
    at destinationURL: URL,
    applicationVersion: String? = nil
  ) async throws -> KnowledgeLibraryBackupPreview {
    let service = self
    let resolvedVersion =
      applicationVersion
      ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "development"
    return try await performKnowledgeLibraryIO {
      try service.createBackupSynchronously(
        at: destinationURL,
        applicationVersion: resolvedVersion
      )
    }
  }

  package func createBackupSynchronously(
    at destinationURL: URL,
    applicationVersion: String
  ) throws -> KnowledgeLibraryBackupPreview {
    storageMutationLock.lock()
    defer { storageMutationLock.unlock() }
    let sourceURL = rootURL.appendingPathComponent(KnowledgeLibraryBackupService.databaseFileName)
    let source: KnowledgeDatabase
    do {
      source = try KnowledgeDatabase(readOnlyBackupURL: sourceURL)
    } catch {
      throw KnowledgeLibraryBackupError.sourceUnavailable(
        sourceURL.path + "\n" + error.localizedDescription)
    }
    return try KnowledgeLibraryBackupService(rootURL: rootURL, fileManager: fileManager)
      .createBackup(
        at: destinationURL,
        database: source,
        applicationVersion: applicationVersion
      )
  }

  public func inspectBackup(at backupURL: URL) async throws -> KnowledgeLibraryBackupPreview {
    let service = self
    return try await performKnowledgeLibraryIO {
      try KnowledgeLibraryBackupService(rootURL: service.rootURL, fileManager: service.fileManager)
        .inspectBackup(at: backupURL)
    }
  }

  package func inspectBackupSynchronously(at backupURL: URL) throws -> KnowledgeLibraryBackupPreview
  {
    try KnowledgeLibraryBackupService(rootURL: rootURL, fileManager: fileManager)
      .inspectBackup(at: backupURL)
  }

  package static func pendingRestoreURL(for rootURL: URL) -> URL {
    KnowledgeLibraryBackupService.pendingRestoreURL(for: rootURL)
  }

  public func stageRestore(
    from backupURL: URL, expectedPreview: KnowledgeLibraryBackupPreview? = nil,
    to stagingURL: URL? = nil
  ) async throws -> KnowledgeLibraryBackupPreview {
    let service = self
    return try await performKnowledgeLibraryIO {
      try KnowledgeLibraryBackupService(rootURL: service.rootURL, fileManager: service.fileManager)
        .stageRestore(from: backupURL, expectedPreview: expectedPreview, to: stagingURL)
    }
  }

  public func recycledDocuments() throws -> [KnowledgeRecycledDocument] {
    try database().recycledDocuments()
  }

  public func recycledDocumentsAsync() async throws -> [KnowledgeRecycledDocument] {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.recycledDocuments()
    }
  }

  public func moveToRecycleBin(documentIDs: Set<UUID>) throws {
    try database().moveToRecycleBin(documentIDs: documentIDs)
  }

  public func moveToRecycleBinAsync(documentIDs: Set<UUID>) async throws {
    _ = try await moveToRecycleBinAndGetDeletedAt(documentIDs: documentIDs)
  }

  func moveToRecycleBinAndGetDeletedAt(documentIDs: Set<UUID>) async throws -> Date {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.database().moveToRecycleBin(documentIDs: documentIDs)
    }
  }

  public func restoreFromRecycleBin(documentIDs: Set<UUID>, deletedAt: [UUID: Date] = [:]) throws {
    try database().restoreFromRecycleBin(documentIDs: documentIDs, deletedAt: deletedAt)
  }

  public func restoreFromRecycleBinAsync(documentIDs: Set<UUID>, deletedAt: [UUID: Date] = [:])
    async throws
  {
    let service = self
    try await performKnowledgeLibraryIO {
      try service.restoreFromRecycleBin(documentIDs: documentIDs, deletedAt: deletedAt)
    }
  }

  @discardableResult
  public func deleteDocument(id: UUID, ifRecycledAt date: Date? = nil) throws
    -> KnowledgeDocumentDeletionReport
  {
    storageMutationLock.lock()
    defer { storageMutationLock.unlock() }
    return try deleteDocumentAlreadyLocked(id: id, ifRecycledAt: date)
  }

  /// The caller holds storageMutationLock; keep conflict copies and deletion indivisible.
  func deleteDocumentAlreadyLocked(id: UUID, ifRecycledAt date: Date? = nil) throws
    -> KnowledgeDocumentDeletionReport
  {
    let outcome = try database().deleteDocument(id: id, ifRecycledAt: date)
    var removedStoredFileCount = 0
    var failedStoredFileCount = 0

    for reference in outcome.unreferencedStorageReferences {
      guard let fileURL = safeStorageFileURL(for: reference) else {
        failedStoredFileCount += 1
        continue
      }
      guard fileManager.fileExists(atPath: fileURL.path) else { continue }
      do {
        let values = try fileURL.resourceValues(
          forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
          failedStoredFileCount += 1
          continue
        }
        try fileManager.removeItem(at: fileURL)
        removedStoredFileCount += 1
      } catch {
        failedStoredFileCount += 1
      }
    }

    return KnowledgeDocumentDeletionReport(
      removedStoredFileCount: removedStoredFileCount,
      failedStoredFileCount: failedStoredFileCount
    )
  }

  public func deleteDocumentAsync(id: UUID, ifRecycledAt date: Date? = nil) async throws
    -> KnowledgeDocumentDeletionReport
  {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.deleteDocument(id: id, ifRecycledAt: date)
    }
  }

  func deleteRecycledDocumentsAsync(
    expectedDeletedAt: [UUID: Date]
  ) async throws -> KnowledgeRecycleBinDeletionResult {
    let service = self
    return try await performKnowledgeLibraryIO {
      var removedIDs: [UUID] = []
      var failedDocumentCount = 0
      var removedStoredFileCount = 0
      var failedStoredFileCount = 0
      for (id, deletedAt) in expectedDeletedAt {
        if Task.isCancelled {
          return KnowledgeRecycleBinDeletionResult(
            removedIDs: removedIDs,
            failedDocumentCount: failedDocumentCount,
            removedStoredFileCount: removedStoredFileCount,
            failedStoredFileCount: failedStoredFileCount,
            wasCancelled: true
          )
        }
        do {
          let report = try service.deleteDocument(id: id, ifRecycledAt: deletedAt)
          removedIDs.append(id)
          removedStoredFileCount += report.removedStoredFileCount
          failedStoredFileCount += report.failedStoredFileCount
        } catch {
          failedDocumentCount += 1
        }
      }
      return KnowledgeRecycleBinDeletionResult(
        removedIDs: removedIDs,
        failedDocumentCount: failedDocumentCount,
        removedStoredFileCount: removedStoredFileCount,
        failedStoredFileCount: failedStoredFileCount,
        wasCancelled: false
      )
    }
  }

  func safeStorageFileURL(for reference: String) -> URL? {
    let components = reference.split(separator: "/", omittingEmptySubsequences: false)
    guard !reference.hasPrefix("/"),
      !reference.contains("\\"),
      components.count >= 2,
      components.first == "blobs"
        || components.first == "captured"
        || components.first == "normalized"
        || components.first == "attachments",
      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      return nil
    }

    let candidateURL = rootURL.appendingPathComponent(reference).standardizedFileURL
    let resolvedRootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
    let rootPathPrefix =
      resolvedRootURL.path.hasSuffix("/")
      ? resolvedRootURL.path
      : resolvedRootURL.path + "/"

    // Resolve each existing component from the resolved root. Foundation may
    // leave an entire path unresolved when its final components do not exist;
    // that both rejects /private/tmp aliases and can miss an escaping symlink.
    var resolvedCandidateURL = resolvedRootURL
    var reachedMissingComponent = false
    for component in components {
      resolvedCandidateURL.appendPathComponent(String(component))
      if !reachedMissingComponent {
        do {
          let attributes = try fileManager.attributesOfItem(atPath: resolvedCandidateURL.path)
          if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            // A dangling link cannot be safely resolved, even if its target
            // might later be created inside the library.
            guard fileManager.fileExists(atPath: resolvedCandidateURL.path) else { return nil }
          }
          resolvedCandidateURL = resolvedCandidateURL.resolvingSymlinksInPath().standardizedFileURL
        } catch {
          guard let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError,
            underlying.domain == NSPOSIXErrorDomain,
            underlying.code == Int(POSIXErrorCode.ENOENT.rawValue)
          else { return nil }
          reachedMissingComponent = true
        }
      }
      guard
        resolvedCandidateURL.path == resolvedRootURL.path
          || resolvedCandidateURL.path.hasPrefix(rootPathPrefix)
      else { return nil }
    }
    guard resolvedCandidateURL.path.hasPrefix(rootPathPrefix) else { return nil }
    return candidateURL
  }

  func exportDocumentsSynchronously(
    documentIDs: Set<UUID>,
    to destinationDirectory: URL
  ) throws -> KnowledgeBatchExportReport {
    guard !documentIDs.isEmpty else {
      return KnowledgeBatchExportReport(
        exportedDocumentCount: 0,
        destinationDirectory: destinationDirectory
      )
    }
    storageMutationLock.lock()
    defer { storageMutationLock.unlock() }
    do {
      try fileManager.createDirectory(
        at: destinationDirectory,
        withIntermediateDirectories: true
      )
      let values = try destinationDirectory.resourceValues(
        forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
      )
      guard values.isDirectory == true, values.isSymbolicLink != true else {
        throw KnowledgeLibraryError.exportFailure("目标必须是普通文件夹。")
      }

      let selectedDocuments = try documents()
        .filter { documentIDs.contains($0.id) }
        .sorted { lhs, rhs in
          lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
      guard selectedDocuments.count == documentIDs.count else {
        throw KnowledgeLibraryError.missingDocument
      }
      let exportedAt = ISO8601DateFormatter().string(from: Date())
      for document in selectedDocuments {
        try Task.checkCancellation()
        let body = try normalizedText(documentID: document.id)
        let frontMatter = [
          "---",
          "id: \(jsonEncoded(document.id.uuidString))",
          "title: \(jsonEncoded(document.title))",
          "kind: \(jsonEncoded(document.kind.rawValue))",
          "authors: \(jsonEncoded(document.authors))",
          "language: \(document.language.map(jsonEncoded) ?? "null")",
          "tags: \(jsonEncoded(document.tags))",
          "source: \(document.sourceURL.map { jsonEncoded($0.absoluteString) } ?? "null")",
          "imported_at: \(jsonEncoded(ISO8601DateFormatter().string(from: document.importedAt)))",
          "exported_at: \(jsonEncoded(exportedAt))",
          "---",
          "",
        ].joined(separator: "\n")
        let baseName = "\(safeExportFilename(document.title))-\(document.id.uuidString)"
        let output = Data((frontMatter + body).utf8)
        var saved = false
        for attempt in 1...1_000 {
          let name = attempt == 1 ? baseName : "\(baseName)-\(attempt)"
          let url = destinationDirectory.appendingPathComponent(name + ".md")
          do {
            try output.write(to: url, options: .withoutOverwriting)
            saved = true
            break
          } catch let error as CocoaError where error.code == .fileWriteFileExists {
            continue
          }
        }
        guard saved else { throw CocoaError(.fileWriteFileExists) }
      }
      return KnowledgeBatchExportReport(
        exportedDocumentCount: selectedDocuments.count,
        destinationDirectory: destinationDirectory
      )
    } catch let error as KnowledgeLibraryError {
      throw error
    } catch {
      throw KnowledgeLibraryError.exportFailure(error.localizedDescription)
    }
  }

  func safeExportFilename(_ title: String) -> String {
    let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
      .union(.controlCharacters)
    let sanitized =
      title
      .components(separatedBy: forbidden)
      .joined(separator: "-")
      .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    return String((sanitized.nilIfEmpty ?? "未命名资料").prefix(100))
  }

  func jsonEncoded<T: Encodable>(_ value: T) -> String {
    guard let data = try? JSONEncoder().encode(value) else { return "null" }
    return String(decoding: data, as: UTF8.self)
  }
}
