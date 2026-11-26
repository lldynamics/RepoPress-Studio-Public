import Foundation
import PublishingBackupCore

extension WorkspaceBackupService {
  func restoreParentExists(paths: RestoreRuntimePaths) throws -> Bool {
    do {
      _ = try fileManager.attributesOfItem(
        atPath: paths.persistenceFileURL.deletingLastPathComponent().path)
      return true
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      return false
    }
  }

  func restoreFileSystem(
    paths: RestoreRuntimePaths, kinds: Set<RestoreItemKind>
  ) throws -> WorkspaceRestoreFileSystem {
    var additionalRoots = [URL]()
    if kinds.contains(.knowledgeLibrary) || kinds.contains(.pendingKnowledgeRestore) {
      additionalRoots.append(paths.knowledgeRootURL)
      additionalRoots.append(
        restoreItemPaths(
          for: .pendingKnowledgeRestore, runtimePaths: paths,
          recoveryRoot: paths.persistenceFileURL.deletingLastPathComponent()
        ).currentURL)
    }
    if kinds.contains(.rssReader) {
      additionalRoots.append(
        paths.rssDatabaseURL.deletingLastPathComponent())
    }
    if kinds.contains(.managedAttachments) {
      additionalRoots.append(paths.attachmentRootURL)
    }
    return try WorkspaceRestoreFileSystem(
      rootURL: paths.persistenceFileURL.deletingLastPathComponent(),
      additionalRoots: additionalRoots)
  }

  /// Validate the entire plan before removing any current item. Package bytes
  /// may be corrupt: safe rollback of the originals never depends on accepting
  /// the replacement database or its manifest again.
  func preflightRestoreTransaction(
    _ transaction: RestoreTransaction, paths: RestoreRuntimePaths,
    fileSystem fs: WorkspaceRestoreFileSystem, restoringOriginals: Bool = true
  ) throws {
    try validateRestoreTransaction(transaction)
    let parent = paths.persistenceFileURL.deletingLastPathComponent()
    let recovery = restoreRecoveryRootURL(
      transactionID: transaction.transactionID, parentURL: parent)
    let recoveryExists = try fs.validate(recovery, expecting: .directory)
    guard restoringOriginals || recoveryExists else { throw CocoaError(.fileNoSuchFile) }
    _ = try fs.validate(
      recovery.appendingPathComponent("restored-manifest.json"), expecting: .file)
    _ = try fs.validate(
      restoreStagingURL(transactionID: transaction.transactionID, parentURL: parent),
      expecting: .directory, recursive: true)
    let pending = Self.pendingRestoreURL(for: paths.persistenceFileURL)
    let pendingRecovery = restorePendingRecoveryURL(recoveryRoot: recovery)
    let pendingExists = try fs.validate(pending, expecting: .directory, recursive: true)
    let pendingRecoveryExists = try fs.validate(
      pendingRecovery, expecting: .directory, recursive: true)
    guard pendingExists != pendingRecoveryExists else { throw CocoaError(.fileReadCorruptFile) }
    if pendingRecoveryExists {
      try fs.validateMove(from: pendingRecovery, to: pending)
    } else if !restoringOriginals {
      try fs.validateMove(from: pending, to: pendingRecovery)
    }

    for item in transaction.items {
      let itemPaths = restoreItemPaths(for: item.kind, runtimePaths: paths, recoveryRoot: recovery)
      let directory: Bool
      switch item.kind {
      case .documentRecords, .knowledgeLibrary, .rssReader, .managedAttachments,
        .pendingKnowledgeRestore, .retiredFeatureArchives:
        directory = true
      default: directory = false
      }
      let kind: WorkspaceRestoreFileSystem.Kind = directory ? .directory : .file
      let currentExists = try fs.validate(
        itemPaths.currentURL, expecting: kind, recursive: directory)
      let recoveryExists = try fs.validate(
        itemPaths.recoveryURL, expecting: kind, recursive: directory)
      guard !recoveryExists || item.existedBefore,
        !item.existedBefore || currentExists || recoveryExists
      else { throw CocoaError(.fileReadCorruptFile) }
      if !restoringOriginals {
        let stagedName: String?
        switch item.kind {
        case .knowledgeLibrary: stagedName = Self.knowledgePackageName
        case .rssReader: stagedName = "RSSReader"
        case .managedAttachments: stagedName = "ManagedAttachments"
        case .retiredFeatureArchives: stagedName = "RetiredFeatureArchives"
        default: stagedName = nil
        }
        if let stagedName {
          let staged = restoreStagingURL(
            transactionID: transaction.transactionID, parentURL: parent
          )
          .appendingPathComponent(stagedName)
          try fs.validateMove(from: staged, to: itemPaths.currentURL)
        }
      }
      if recoveryExists {
        try fs.validateMove(from: itemPaths.recoveryURL, to: itemPaths.currentURL)
      } else if !restoringOriginals && currentExists && item.existedBefore {
        try fs.validateMove(from: itemPaths.currentURL, to: itemPaths.recoveryURL)
      }
    }
  }

}
