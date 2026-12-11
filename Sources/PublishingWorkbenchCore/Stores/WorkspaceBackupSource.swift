import Darwin
import Foundation
import PublishingBackupCore
import PublishingCoreSupport
import PublishingKnowledgeCore

/// The scheduler can request a backup without owning or inspecting the workbench root.
@MainActor
protocol WorkspaceBackupSource: AnyObject {
  var isAvailable: Bool { get }
  var lastSaveStatus: String { get }

  func estimatedBackupBytes(
    categories: Set<WorkspaceBackupCategory>
  ) async throws -> Int64

  func createBackup(
    at destinationURL: URL,
    applicationVersion: String,
    limits: WorkspaceBackupService.Limits,
    actor: WorkbenchOperationLogActor,
    selectedCategories: Set<WorkspaceBackupCategory>
  ) async -> WorkspaceBackupPreview?
}

/// The adapter alone knows how a workbench snapshot and its auxiliary data are stored.
/// Its root reference stays weak, preserving the scheduler's former lifetime behavior.
@MainActor
final class WorkbenchBackupSourceAdapter: WorkspaceBackupSource {
  private weak var store: WorkbenchStore?

  init(store: WorkbenchStore) {
    self.store = store
  }

  var isAvailable: Bool { store != nil }
  var lastSaveStatus: String { store?.lastSaveStatus ?? "" }

  func createBackup(
    at destinationURL: URL,
    applicationVersion: String,
    limits: WorkspaceBackupService.Limits,
    actor: WorkbenchOperationLogActor,
    selectedCategories: Set<WorkspaceBackupCategory>
  ) async -> WorkspaceBackupPreview? {
    guard let store else { return nil }
    return await store.createWorkspaceBackup(
      at: destinationURL,
      applicationVersion: applicationVersion,
      limits: limits,
      actor: actor,
      selectedCategories: selectedCategories
    )
  }

  func estimatedBackupBytes(
    categories: Set<WorkspaceBackupCategory>
  ) async throws -> Int64 {
    guard let store else {
      throw WorkspaceBackupError.sourceUnavailable(
        CoreL10n.text("自动备份暂不可用：工作区尚未准备完成")
      )
    }
    // Freeze value snapshots and paths on the main actor. Encoding and disk traversal
    // must not hold the UI actor, especially for large libraries on external disks.
    let snapshot =
      categories.contains(.workbench)
      ? store.persistenceStore.persistence.snapshot(from: store) : nil
    let retiredURL = store.persistenceStore.persistence.retiredFeatureArchiveDirectoryURL
    let knowledgeURL = categories.contains(.knowledgeLibrary) ? store.knowledge.rootURL : nil
    let rssURL = categories.contains(.rssReader) ? store.rssReaderFileURL : nil
    let history = categories.contains(.operationHistory) ? store.operationHistory.document : nil
    let worker = Task.detached(priority: .utility) {
      try Self.estimate(
        snapshot: snapshot, retiredURL: retiredURL, knowledgeURL: knowledgeURL,
        rssURL: rssURL, history: history, fileManager: FileManager())
    }
    return try await withTaskCancellationHandler {
      let result = try await worker.value
      try Task.checkCancellation()
      return result
    } onCancel: {
      worker.cancel()
    }
  }

  nonisolated static func estimate(
    snapshot: WorkbenchSnapshot?, retiredURL: URL, knowledgeURL: URL?, rssURL: URL?,
    history: WorkbenchOperationLedgerDocument?, fileManager: FileManager
  ) throws -> Int64 {
    try Task.checkCancellation()
    var total: Int64 = 0
    if let snapshot {
      total = Int64(try JSONEncoder().encode(snapshot).count)
      var countedAttachmentPaths = Set<String>()
      let attachments =
        snapshot.drafts.flatMap(\.attachments)
        + snapshot.recycledDrafts.flatMap { $0.draft.attachments }
        + snapshot.draftVersions.flatMap { $0.draft.attachments }
      for attachment in attachments {
        try Task.checkCancellation()
        guard let sourcePath = attachment.sourceFilePath else { continue }
        let sourceURL = URL(fileURLWithPath: sourcePath)
        guard countedAttachmentPaths.insert(sourceURL.standardizedFileURL.path).inserted else {
          continue
        }
        total = try addingEstimate(total, estimatedSize(at: sourceURL, fileManager: fileManager))
      }
      total = try addingEstimate(
        total,
        estimatedSize(
          at: retiredURL,
          fileManager: fileManager
        )
      )
    }
    if let knowledgeURL {
      let size = try estimatedSize(at: knowledgeURL, fileManager: fileManager)
      total = try addingEstimate(total, size)
    }
    if let rssURL {
      var databaseSize = try estimatedSize(at: rssURL, fileManager: fileManager)
      databaseSize = try addingEstimate(
        databaseSize,
        estimatedSize(at: URL(fileURLWithPath: rssURL.path + "-wal"), fileManager: fileManager)
      )
      databaseSize = try addingEstimate(
        databaseSize,
        estimatedSize(at: URL(fileURLWithPath: rssURL.path + "-shm"), fileManager: fileManager)
      )
      total = try addingEstimate(total, databaseSize)
      total = try addingEstimate(
        total,
        estimatedSize(
          at: RSSReaderStore.mediaCacheDirectoryURL(for: rssURL), fileManager: fileManager)
      )
    }
    if let history {
      let history = try WorkbenchOperationLedgerPersistence.encodedDocument(history)
      total = try addingEstimate(total, Int64(history.count))
    }
    return total
  }

  nonisolated private static func estimatedSize(at root: URL, fileManager: FileManager) throws
    -> Int64
  {
    guard fileManager.fileExists(atPath: root.path) else { return 0 }
    let values = try root.resourceValues(forKeys: [
      .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
    ])
    if values.isRegularFile == true { return Int64(values.fileSize ?? 0) }
    guard values.isDirectory == true,
      let enumerator = fileManager.enumerator(
        at: root,
        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
      )
    else { return 0 }
    var size: Int64 = 0
    for case let fileURL as URL in enumerator {
      try Task.checkCancellation()
      let fileValues = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      if fileValues.isRegularFile == true {
        size = try addingEstimate(size, Int64(fileValues.fileSize ?? 0))
      }
    }
    return size
  }

  nonisolated private static func addingEstimate(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
    let addition = lhs.addingReportingOverflow(rhs)
    guard !addition.overflow else {
      throw WorkspaceBackupError.backupTooLarge(
        maximumByteCount: WorkspaceBackupScheduler.selectedDiskBackupMaximumByteCount)
    }
    return addition.partialValue
  }
}

extension WorkspaceBackupScheduler {
  enum BackupPathState {
    case available
    case missing
    case unavailable
  }

  func evaluatedCloudUploadStatus(forBackupPath path: String?) async
    -> WorkspaceBackupCloudUploadStatus
  {
    guard let path else { return .noBackup }
    return await evaluatedCloudUploadStatus(for: URL(fileURLWithPath: path))
  }

  func cloudUploadStatus(for packageURL: URL) -> WorkspaceBackupCloudUploadStatus {
    if let cloudUploadStatusReader {
      switch Self.backupPathState(at: packageURL) {
      case .missing: return .noBackup
      case .unavailable: return .backupUnavailable
      case .available: return cloudUploadStatusReader(packageURL)
      }
    }
    return Self.evaluateCloudUploadStatus(
      for: packageURL,
      isICloudDestination: isICloudDestination,
      destinationFolderURL: resolvedDestinationFolderURL(),
      fileManager: fileManagerDependency.value
    )
  }

  nonisolated static func confirmedCloudUploadStatus(
    isUbiquitousPackage: Bool,
    declaredFileUploadStates: [Bool?],
    uploadErrorDescriptions: [String] = []
  ) -> WorkspaceBackupCloudUploadStatus {
    guard isUbiquitousPackage else { return .iCloudFileUnrecognized }
    if let error = uploadErrorDescriptions.first { return .uploadFailed(error) }
    guard !declaredFileUploadStates.isEmpty,
      declaredFileUploadStates.allSatisfy({ $0 == true })
    else {
      return .waitingForUpload
    }
    return .uploadConfirmed
  }

  func evaluatedCloudUploadStatus(for packageURL: URL) async -> WorkspaceBackupCloudUploadStatus {
    if cloudUploadStatusReader != nil {
      return cloudUploadStatus(for: packageURL)
    }
    let isICloud = isICloudDestination
    let destinationFolder = resolvedDestinationFolderURL()
    let dependency = fileManagerDependency
    return await Task.detached(priority: .utility) {
      Self.evaluateCloudUploadStatus(
        for: packageURL,
        isICloudDestination: isICloud,
        destinationFolderURL: destinationFolder,
        fileManager: dependency.value
      )
    }.value
  }

  nonisolated static func backupPathState(at url: URL) -> BackupPathState {
    var metadata = stat()
    let result = url.path.withCString { lstat($0, &metadata) }
    if result == 0 {
      return (metadata.st_mode & S_IFMT) == S_IFDIR ? .available : .unavailable
    }
    guard errno == ENOENT else { return .unavailable }
    var parentMetadata = stat()
    let parent = url.deletingLastPathComponent()
    let parentResult = parent.path.withCString { lstat($0, &parentMetadata) }
    return parentResult == 0 && (parentMetadata.st_mode & S_IFMT) == S_IFDIR
      ? .missing : .unavailable
  }
}
