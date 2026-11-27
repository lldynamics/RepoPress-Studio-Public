import Darwin
import Foundation
import PublishingBackupCore
import PublishingKnowledgeCore

extension WorkspaceBackupService {
  func applyPendingRestore(
    persistenceFileURL: URL,
    knowledgeRootURL: URL,
    rssDatabaseURL: URL,
    attachmentRootURL: URL,
    currentApplicationVersion: String?
  ) throws -> WorkspaceBackupRestoreStartupResult? {
    try Task.checkCancellation()
    let runtimePaths = RestoreRuntimePaths(
      persistenceFileURL: persistenceFileURL,
      knowledgeRootURL: knowledgeRootURL,
      rssDatabaseURL: rssDatabaseURL,
      attachmentRootURL: attachmentRootURL
    )
    guard try restoreParentExists(paths: runtimePaths) else { return nil }
    _ = try rollbackInterruptedRestoreIfNeeded(paths: runtimePaths)
    let pendingURL = Self.pendingRestoreURL(for: persistenceFileURL)
    let rootFS = try WorkspaceRestoreFileSystem(
      rootURL: persistenceFileURL.deletingLastPathComponent())
    guard try rootFS.validate(pendingURL, expecting: .directory, recursive: true) else {
      return nil
    }

    let validated = try validatedBackup(
      at: pendingURL,
      currentApplicationVersion: currentApplicationVersion
    )
    let selectedCategories = Set(availableCategories(in: validated.manifest))
    var restoreKinds = Set<RestoreItemKind>()
    if selectedCategories.contains(.knowledgeLibrary) { restoreKinds.insert(.knowledgeLibrary) }
    if selectedCategories.contains(.rssReader) { restoreKinds.insert(.rssReader) }
    if selectedCategories.contains(.workbench) { restoreKinds.insert(.managedAttachments) }
    let restoreFS = try restoreFileSystem(paths: runtimePaths, kinds: restoreKinds)
    let includesWorkbench = selectedCategories.contains(.workbench)
    let includesKnowledge = selectedCategories.contains(.knowledgeLibrary)
    let includesOperationHistory = selectedCategories.contains(.operationHistory)
    let retiredFeatureArchiveRecords = validated.manifest.files.filter {
      $0.component == .workbenchState
        && $0.relativePath.hasPrefix(Self.retiredFeatureArchivesRelativePrefix + "/")
    }
    let includesRetiredFeatureArchives = !retiredFeatureArchiveRecords.isEmpty
    try Task.checkCancellation()
    let parentURL = persistenceFileURL.deletingLastPathComponent()
    let transactionID = UUID()
    let stagingURL = restoreStagingURL(transactionID: transactionID, parentURL: parentURL)
    try restoreFS.createDirectory(at: stagingURL, exclusive: true)
    var preserveStagingForSimulatedInterruption = false
    defer {
      if !preserveStagingForSimulatedInterruption {
        try? restoreFS.remove(stagingURL)
      }
    }

    var hasStagedWorkbench = false
    if includesWorkbench {
      guard let snapshot = validated.snapshot else {
        throw WorkspaceBackupError.missingFile(Self.workbenchRelativePath)
      }
      let restoredSnapshot = try restoredSnapshot(
        snapshot,
        references: validated.manifest.attachmentReferences,
        attachmentRootURL: attachmentRootURL
      ).removingLocalGitExecutionPermissions()
      try WorkbenchSnapshotSemanticValidator.validate(restoredSnapshot)
      let data = try encodedWorkbenchSnapshot(restoredSnapshot)
      guard Int64(data.count) <= limits.maximumWorkbenchByteCount else {
        throw WorkspaceBackupError.fileTooLarge(
          path: Self.workbenchRelativePath,
          maximumByteCount: limits.maximumWorkbenchByteCount
        )
      }
      try restoreFS.write(data, to: stagingURL.appendingPathComponent("workbench.json"))
      try restoreFS.write(data, to: stagingURL.appendingPathComponent("last-known-good.json"))
      hasStagedWorkbench = true
    }

    var hasStagedOperationHistory = false
    if includesOperationHistory && validated.manifest.formatVersion >= 3 {
      let pendingFS = try WorkspaceRestoreFileSystem(rootURL: pendingURL)
      let data = try verifiedPayloadData(
        relativePath: Self.operationHistoryRelativePath, under: pendingURL,
        fileSystem: pendingFS, manifest: validated.manifest,
        maximumByteCount: WorkbenchOperationLedgerPersistence.maximumLedgerByteCount)
      _ = try WorkbenchOperationLedgerPersistence.decodedDocument(from: data)
      try restoreFS.write(data, to: stagingURL.appendingPathComponent("operation-log.json"))
      try restoreFS.write(
        data, to: stagingURL.appendingPathComponent("operation-log-last-known-good.json"))
      hasStagedOperationHistory = true
    }

    let stagedKnowledgeURL = stagingURL.appendingPathComponent(
      Self.knowledgePackageName, isDirectory: true)
    for record in validated.manifest.files where includesKnowledge && record.relativePath.hasPrefix(
      Self.knowledgePackageName + "/"
    ) {
      try Task.checkCancellation()
      let relativePath = String(
        record.relativePath.dropFirst(Self.knowledgePackageName.count + 1)
      )
      let destination = stagedKnowledgeURL.appendingPathComponent(relativePath)
      let copiedRecord = try copyRegularFile(
        from: pendingURL.appendingPathComponent(record.relativePath),
        to: destination,
        relativePath: record.relativePath,
        component: record.component, restoreFileSystem: restoreFS
      )
      guard copiedRecord == record else {
        throw WorkspaceBackupError.checksumMismatch(record.relativePath)
      }
    }
    if includesKnowledge { do {
      _ = try KnowledgeLibraryService(
        rootURL: stagedKnowledgeURL,
        fileManager: fileManager
      ).inspectBackupSynchronously(at: stagedKnowledgeURL)
    } catch {
      throw WorkspaceBackupError.knowledgeLibraryInvalid(error.localizedDescription)
    } }
    if includesKnowledge {
      try KnowledgeNoteCloudRestoreBoundary.markRestoredLibrary(at: stagedKnowledgeURL) {
        data, url in
        try restoreFS.write(data, to: url)
      }
    }

    let stagedRSSDirectoryURL = stagingURL.appendingPathComponent(
      "RSSReader",
      isDirectory: true
    )
    let stagedRSSDatabaseURL = stagedRSSDirectoryURL.appendingPathComponent(
      RSSReaderBackupService.databaseFileName
    )
    let includesRSS = selectedCategories.contains(.rssReader) && validated.manifest.files.contains {
      $0.relativePath == Self.rssDatabaseRelativePath && $0.component == .rssReader
    }
    if includesRSS {
      try Task.checkCancellation()
      guard let rssRecord = validated.manifest.files.first(where: {
        $0.relativePath == Self.rssDatabaseRelativePath && $0.component == .rssReader
      }) else {
        throw WorkspaceBackupError.missingFile(Self.rssDatabaseRelativePath)
      }
      let copiedRecord = try copyRegularFile(
        from: pendingURL.appendingPathComponent(Self.rssDatabaseRelativePath),
        to: stagedRSSDatabaseURL,
        relativePath: Self.rssDatabaseRelativePath,
        component: .rssReader, restoreFileSystem: restoreFS
      )
      guard copiedRecord == rssRecord else {
        throw WorkspaceBackupError.checksumMismatch(Self.rssDatabaseRelativePath)
      }
      do {
        _ = try RSSReaderBackupService(fileManager: fileManager).inspectBackup(
          at: stagedRSSDatabaseURL
        )
      } catch {
        throw WorkspaceBackupError.rssReaderInvalid(error.localizedDescription)
      }
      for record in validated.manifest.files where record.relativePath.hasPrefix(
        Self.rssMediaRelativePrefix + "/"
      ) {
        try Task.checkCancellation()
        let relativePath = String(
          record.relativePath.dropFirst(Self.rssMediaRelativePrefix.count + 1)
        )
        let destinationURL = stagedRSSDirectoryURL
          .appendingPathComponent("RSSMedia", isDirectory: true)
          .appendingPathComponent(relativePath)
        let copiedRecord = try copyRegularFile(
          from: pendingURL.appendingPathComponent(record.relativePath),
          to: destinationURL,
          relativePath: record.relativePath,
          component: .rssReader, restoreFileSystem: restoreFS
        )
        guard copiedRecord == record else {
          throw WorkspaceBackupError.checksumMismatch(record.relativePath)
        }
      }
    }

    let stagedAttachmentsURL = stagingURL.appendingPathComponent(
      "ManagedAttachments",
      isDirectory: true
    )
    if includesWorkbench {
      try restoreFS.createDirectory(at: stagedAttachmentsURL)
    }
    for reference in includesWorkbench ? validated.manifest.attachmentReferences : [] {
      try Task.checkCancellation()
      let destination = stagedAttachmentsURL.appendingPathComponent(
        reference.restoredRelativePath
      )
      let record = validated.manifest.files.first {
        $0.relativePath == reference.archiveRelativePath
      }
      guard let record else {
        throw WorkspaceBackupError.invalidAttachmentReference(reference.marker)
      }
      let copiedRecord = try copyRegularFile(
        from: pendingURL.appendingPathComponent(record.relativePath),
        to: destination,
        relativePath: record.relativePath,
        component: record.component, restoreFileSystem: restoreFS
      )
      guard copiedRecord == record else {
        throw WorkspaceBackupError.checksumMismatch(record.relativePath)
      }
    }

    let persistence = WorkbenchPersistence(fileURL: persistenceFileURL)
    let stagedRetiredFeatureArchivesURL = stagingURL.appendingPathComponent(
      "RetiredFeatureArchives",
      isDirectory: true
    )
    if includesRetiredFeatureArchives {
      try prepareMergedRetiredFeatureArchives(
        records: retiredFeatureArchiveRecords,
        backupURL: pendingURL,
        existingDirectoryURL: persistence.retiredFeatureArchiveDirectoryURL,
        stagingDirectoryURL: stagedRetiredFeatureArchivesURL, restoreFileSystem: restoreFS
      )
    }

    let transaction = makeRestoreTransaction(
      transactionID: transactionID,
      selectedCategories: selectedCategories,
      includesRetiredFeatureArchives: includesRetiredFeatureArchives,
      paths: runtimePaths
    )
    let recoveryRoot = restoreRecoveryRootURL(
      transactionID: transactionID,
      parentURL: parentURL
    )
    try restoreFS.createDirectory(at: recoveryRoot, exclusive: true)
    try encodeManifest(
      validated.manifest,
      to: recoveryRoot.appendingPathComponent("restored-manifest.json"),
      restoreFileSystem: restoreFS
    )
    do {
      try preflightRestoreTransaction(
        transaction, paths: runtimePaths, fileSystem: restoreFS, restoringOriginals: false)
      try writeRestoreTransaction(transaction, paths: runtimePaths, fileSystem: restoreFS)
    } catch {
      do {
        try restoreFS.remove(recoveryRoot)
      } catch let cleanupError {
        throw WorkspaceBackupError.restoreFailed(
          "恢复事务写入失败：\(error.localizedDescription)；恢复目录清理失败：\(cleanupError.localizedDescription)"
        )
      }
      throw error
    }

    do {
      try Task.checkCancellation()
      try restoreMutationHook(.transactionRecorded)
      let pendingRecoveryURL = restorePendingRecoveryURL(recoveryRoot: recoveryRoot)
      try restoreFS.move(from: pendingURL, to: pendingRecoveryURL)
      try restoreMutationHook(.pendingRestoreMoved)

      for item in transaction.items where item.existedBefore {
        try Task.checkCancellation()
        let itemPaths = restoreItemPaths(
          for: item.kind,
          runtimePaths: runtimePaths,
          recoveryRoot: recoveryRoot
        )
        try restoreFS.move(from: itemPaths.currentURL, to: itemPaths.recoveryURL)
      }
      try restoreMutationHook(.existingDataMoved)
      try Task.checkCancellation()

      if hasStagedWorkbench {
        try restoreFS.move(
          from: stagingURL.appendingPathComponent("workbench.json"), to: persistenceFileURL)
        try restoreFS.move(
          from: stagingURL.appendingPathComponent("last-known-good.json"),
          to: persistence.lastKnownGoodURL)
      }
      if hasStagedOperationHistory {
        let ledger = WorkbenchOperationLedgerPersistence(fileURL: persistence.operationLedgerURL)
        try restoreFS.move(
          from: stagingURL.appendingPathComponent("operation-log.json"), to: ledger.fileURL)
        try restoreFS.move(
          from: stagingURL.appendingPathComponent("operation-log-last-known-good.json"),
          to: ledger.lastKnownGoodURL)
      }

      if includesKnowledge { try restoreFS.move(from: stagedKnowledgeURL, to: knowledgeRootURL) }
      if includesRSS {
        try restoreFS.move(
          from: stagedRSSDirectoryURL, to: rssDatabaseURL.deletingLastPathComponent())
      }
      if includesWorkbench { try restoreFS.move(from: stagedAttachmentsURL, to: attachmentRootURL) }
      if includesRetiredFeatureArchives {
        try restoreFS.move(
          from: stagedRetiredFeatureArchivesURL, to: persistence.retiredFeatureArchiveDirectoryURL)
      }
      try restoreMutationHook(.newDataInstalled)

      try restoreFS.remove(recoveryRoot.appendingPathComponent("restored-manifest.json"))
      try restoreFS.remove(stagingURL)
      try restoreFS.remove(restoreTransactionURL(for: persistenceFileURL))
      return WorkspaceBackupRestoreStartupResult(
        restoredPreview: validated.preview,
        recoveryURL: recoveryRoot
      )
    } catch let interruption as WorkspaceRestoreProcessInterruption {
      preserveStagingForSimulatedInterruption = true
      throw interruption
    } catch let restoreError {
      do {
        try rollbackRestoreTransaction(transaction, paths: runtimePaths, fileSystem: restoreFS)
      } catch let rollbackError {
        throw WorkspaceBackupError.restoreFailed(
          "\(restoreError.localizedDescription); \(rollbackError.localizedDescription)"
        )
      }
      throw WorkspaceBackupError.restoreFailed(restoreError.localizedDescription)
    }
  }

  struct RestoreRuntimePaths: Sendable {
    var persistenceFileURL: URL
    var knowledgeRootURL: URL
    var rssDatabaseURL: URL
    var attachmentRootURL: URL
  }

  enum RestoreItemKind: String, Codable, CaseIterable, Hashable, Sendable {
    case workbench
    case documentRecords
    case lastKnownGood
    case draftRecoveryJournal
    case operationLedger
    case operationLedgerLastKnownGood
    case knowledgeLibrary
    case rssReader
    case managedAttachments
    case pendingKnowledgeRestore
    case retiredFeatureArchives
  }

  struct RestoreTransactionItem: Codable, Hashable, Sendable {
    var kind: RestoreItemKind
    var existedBefore: Bool
  }

  struct RestoreTransaction: Codable, Hashable, Sendable {
    static let currentFormatVersion = 5

    var formatVersion: Int
    var transactionID: UUID
    var includesRSS: Bool
    var items: [RestoreTransactionItem]
    var selectedCategories: Set<WorkspaceBackupCategory>?
    var includesRetiredFeatureArchives: Bool?
  }

  struct RestoreItemPaths {
    var currentURL: URL
    var recoveryURL: URL
  }

  func makeRestoreTransaction(
    transactionID: UUID,
    selectedCategories: Set<WorkspaceBackupCategory>,
    includesRetiredFeatureArchives: Bool,
    paths: RestoreRuntimePaths
  ) -> RestoreTransaction {
    var kinds = [RestoreItemKind]()
    if selectedCategories.contains(.workbench) {
      kinds.append(contentsOf: [
        .workbench, .documentRecords, .lastKnownGood,
        .draftRecoveryJournal, .managedAttachments,
      ])
      if includesRetiredFeatureArchives { kinds.append(.retiredFeatureArchives) }
    }
    if selectedCategories.contains(.operationHistory) {
      kinds.append(contentsOf: [.operationLedger, .operationLedgerLastKnownGood])
    }
    if selectedCategories.contains(.knowledgeLibrary) {
      kinds.append(contentsOf: [.knowledgeLibrary, .pendingKnowledgeRestore])
    }
    if selectedCategories.contains(.rssReader) { kinds.append(.rssReader) }
    let recoveryRoot = restoreRecoveryRootURL(
      transactionID: transactionID,
      parentURL: paths.persistenceFileURL.deletingLastPathComponent()
    )
    let items = kinds.map { kind in
      let itemPaths = restoreItemPaths(
        for: kind,
        runtimePaths: paths,
        recoveryRoot: recoveryRoot
      )
      var info = stat()
      return RestoreTransactionItem(
        kind: kind,
        existedBefore: Darwin.lstat(itemPaths.currentURL.path, &info) == 0
      )
    }
    let transactionFormatVersion =
      includesRetiredFeatureArchives
      ? RestoreTransaction.currentFormatVersion
      : WorkspaceBackupManifest.categorySelectionFormatVersion
    return RestoreTransaction(
      formatVersion: transactionFormatVersion,
      transactionID: transactionID,
      includesRSS: selectedCategories.contains(.rssReader),
      items: items,
      selectedCategories: selectedCategories,
      includesRetiredFeatureArchives: includesRetiredFeatureArchives ? true : nil
    )
  }

  func rollbackInterruptedRestoreIfNeeded(
    paths: RestoreRuntimePaths, fileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws -> Bool {
    guard try restoreParentExists(paths: paths) else { return false }
    let journalFS =
      try fileSystem
      ?? WorkspaceRestoreFileSystem(
        rootURL: paths.persistenceFileURL.deletingLastPathComponent())
    let transactionURL = restoreTransactionURL(for: paths.persistenceFileURL)
    guard try journalFS.validate(transactionURL, expecting: .file) else { return false }
    let transaction = try readRestoreTransaction(at: transactionURL, fileSystem: journalFS)
    let fs =
      try fileSystem ?? restoreFileSystem(paths: paths, kinds: Set(transaction.items.map(\.kind)))
    try rollbackRestoreTransaction(transaction, paths: paths, fileSystem: fs)
    return true
  }

  func rollbackRestoreTransaction(
    _ transaction: RestoreTransaction, paths: RestoreRuntimePaths,
    fileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws {
    let fs =
      try fileSystem ?? restoreFileSystem(paths: paths, kinds: Set(transaction.items.map(\.kind)))
    try preflightRestoreTransaction(transaction, paths: paths, fileSystem: fs)
    let parent = paths.persistenceFileURL.deletingLastPathComponent()
    let recovery = restoreRecoveryRootURL(
      transactionID: transaction.transactionID, parentURL: parent)
    for item in transaction.items.reversed() {
      let itemPaths = restoreItemPaths(for: item.kind, runtimePaths: paths, recoveryRoot: recovery)
      if try fs.kind(at: itemPaths.recoveryURL) != nil {
        try fs.remove(itemPaths.currentURL)
        try fs.move(from: itemPaths.recoveryURL, to: itemPaths.currentURL)
      } else if !item.existedBefore {
        try fs.remove(itemPaths.currentURL)
      }
    }
    let pending = Self.pendingRestoreURL(for: paths.persistenceFileURL)
    let pendingRecovery = restorePendingRecoveryURL(recoveryRoot: recovery)
    if try fs.kind(at: pendingRecovery) != nil {
      try fs.move(from: pendingRecovery, to: pending)
    }
    try fs.remove(recovery.appendingPathComponent("restored-manifest.json"))
    try fs.remove(restoreStagingURL(transactionID: transaction.transactionID, parentURL: parent))
    if try fs.kind(at: recovery) != nil, try fs.isEmptyDirectory(recovery) {
      try fs.remove(recovery)
    }
    try fs.remove(restoreTransactionURL(for: paths.persistenceFileURL))
  }

  func writeRestoreTransaction(
    _ transaction: RestoreTransaction, paths: RestoreRuntimePaths,
    fileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws {
    try validateRestoreTransaction(transaction)
    let fs =
      try fileSystem ?? restoreFileSystem(paths: paths, kinds: Set(transaction.items.map(\.kind)))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try fs.writeAtomically(
      encoder.encode(transaction), to: restoreTransactionURL(for: paths.persistenceFileURL))
  }

  func readRestoreTransaction(
    at transactionURL: URL, fileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws -> RestoreTransaction {
    let fs =
      try fileSystem
      ?? WorkspaceRestoreFileSystem(
        rootURL: transactionURL.deletingLastPathComponent())
    let transaction = try JSONDecoder().decode(
      RestoreTransaction.self, from: fs.read(transactionURL, maximumByteCount: 1_048_576))
    try validateRestoreTransaction(transaction)
    return transaction
  }

  func validateRestoreTransaction(_ transaction: RestoreTransaction) throws {
    guard (1...RestoreTransaction.currentFormatVersion).contains(transaction.formatVersion) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var expectedKinds = Set<RestoreItemKind>()
    if transaction.formatVersion >= 4 {
      guard let categories = transaction.selectedCategories, !categories.isEmpty else {
        throw CocoaError(.fileReadCorruptFile)
      }
      if categories.contains(.workbench) {
        expectedKinds.formUnion([
          .workbench, .documentRecords, .lastKnownGood,
          .draftRecoveryJournal, .managedAttachments,
        ])
        if transaction.formatVersion >= 5 {
          guard let includesRetiredFeatureArchives = transaction.includesRetiredFeatureArchives
          else {
            throw CocoaError(.fileReadCorruptFile)
          }
          if includesRetiredFeatureArchives { expectedKinds.insert(.retiredFeatureArchives) }
        }
      }
      if categories.contains(.operationHistory) {
        expectedKinds.formUnion([.operationLedger, .operationLedgerLastKnownGood])
      }
      if categories.contains(.knowledgeLibrary) {
        expectedKinds.formUnion([.knowledgeLibrary, .pendingKnowledgeRestore])
      }
      if categories.contains(.rssReader) { expectedKinds.insert(.rssReader) }
      guard transaction.includesRSS == categories.contains(.rssReader) else {
        throw CocoaError(.fileReadCorruptFile)
      }
    } else {
      expectedKinds = Set(RestoreItemKind.allCases)
      expectedKinds.remove(.retiredFeatureArchives)
      if transaction.formatVersion < 3 { expectedKinds.remove(.documentRecords) }
      if transaction.formatVersion == 1 {
        expectedKinds.remove(.operationLedger)
        expectedKinds.remove(.operationLedgerLastKnownGood)
      }
      if !transaction.includesRSS { expectedKinds.remove(.rssReader) }
    }
    let actualKinds = transaction.items.map(\.kind)
    guard actualKinds.count == Set(actualKinds).count,
          Set(actualKinds) == expectedKinds else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }

  func restoreItemPaths(
    for kind: RestoreItemKind,
    runtimePaths: RestoreRuntimePaths,
    recoveryRoot: URL
  ) -> RestoreItemPaths {
    let persistence = WorkbenchPersistence(fileURL: runtimePaths.persistenceFileURL)
    switch kind {
    case .workbench:
      return RestoreItemPaths(
        currentURL: runtimePaths.persistenceFileURL,
        recoveryURL: recoveryRoot.appendingPathComponent("workbench.json")
      )
    case .documentRecords:
      return RestoreItemPaths(
        currentURL: persistence.recordStoreDirectoryURL,
        recoveryURL: recoveryRoot.appendingPathComponent(
          persistence.recordStoreDirectoryURL.lastPathComponent)
      )
    case .lastKnownGood:
      return RestoreItemPaths(
        currentURL: persistence.lastKnownGoodURL,
        recoveryURL: recoveryRoot.appendingPathComponent("last-known-good.json")
      )
    case .draftRecoveryJournal:
      return RestoreItemPaths(
        currentURL: persistence.draftRecoveryJournalURL,
        recoveryURL: recoveryRoot.appendingPathComponent("draft-recovery.json")
      )
    case .operationLedger:
      return RestoreItemPaths(
        currentURL: persistence.operationLedgerURL,
        recoveryURL: recoveryRoot.appendingPathComponent("operation-log.json")
      )
    case .operationLedgerLastKnownGood:
      let ledgerPersistence = WorkbenchOperationLedgerPersistence(
        fileURL: persistence.operationLedgerURL
      )
      return RestoreItemPaths(
        currentURL: ledgerPersistence.lastKnownGoodURL,
        recoveryURL: recoveryRoot.appendingPathComponent("operation-log-last-known-good.json")
      )
    case .knowledgeLibrary:
      return RestoreItemPaths(
        currentURL: runtimePaths.knowledgeRootURL,
        recoveryURL: recoveryRoot.appendingPathComponent("KnowledgeLibrary")
      )
    case .rssReader:
      return RestoreItemPaths(
        currentURL: runtimePaths.rssDatabaseURL.deletingLastPathComponent(),
        recoveryURL: recoveryRoot.appendingPathComponent("RSSReader")
      )
    case .managedAttachments:
      return RestoreItemPaths(
        currentURL: runtimePaths.attachmentRootURL,
        recoveryURL: recoveryRoot.appendingPathComponent("ManagedAttachments")
      )
    case .pendingKnowledgeRestore:
      return RestoreItemPaths(
        currentURL: KnowledgeLibraryService.pendingRestoreURL(
          for: runtimePaths.knowledgeRootURL
        ),
        recoveryURL: recoveryRoot.appendingPathComponent(
          "superseded-knowledge-pending.pslibrarybackup"
        )
      )
    case .retiredFeatureArchives:
      return RestoreItemPaths(
        currentURL: persistence.retiredFeatureArchiveDirectoryURL,
        recoveryURL: recoveryRoot.appendingPathComponent(
          "RetiredFeatureArchives", isDirectory: true)
      )
    }
  }

}
