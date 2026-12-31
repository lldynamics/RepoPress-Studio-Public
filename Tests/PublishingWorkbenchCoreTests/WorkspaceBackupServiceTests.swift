import Foundation
import PublishingBackupCore
import PublishingDomainContracts
import XCTest

@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

final class WorkspaceBackupServiceTests: XCTestCase {
  func testPortableBackupOmitsBothAccessCheckCachesButPersistenceRetainsThem() throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "PortableAccessEvidence")
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = SiteProfile.defaultProfile
    let reflectedCredential = ["fixture", UUID().uuidString].joined(separator: "-")
    let check = RemoteRepositoryAccessCheck(
      provider: .github, repositoryName: "owner/site", defaultBranch: "main",
      canRead: true, canWrite: true, tokenScopeSummary: reflectedCredential, message: "ok")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [],
      remoteRepositoryAccessCheck: check,
      remoteRepositoryAccessCheckByProfileID: [profile.id: check])
    let persisted = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(snapshot))
    XCTAssertEqual(persisted.remoteRepositoryAccessCheck?.tokenScopeSummary, reflectedCredential)
    XCTAssertEqual(
      persisted.remoteRepositoryAccessCheckByProfileID[profile.id]?.tokenScopeSummary,
      reflectedCredential)
    let package = root.appendingPathComponent("portable.psworkspacebackup")
    let service = WorkspaceBackupService()
    _ = try service.createBackup(
      at: package, snapshot: snapshot, knowledgeRootURL: root.appendingPathComponent("Knowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    let portableBytes = try Data(
      contentsOf: package.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath))
    XCTAssertFalse(String(decoding: portableBytes, as: UTF8.self).contains(reflectedCredential))
    let portable = try XCTUnwrap(service.validatedBackup(at: package).snapshot)
    XCTAssertNil(portable.remoteRepositoryAccessCheck)
    XCTAssertTrue(portable.remoteRepositoryAccessCheckByProfileID.isEmpty)
  }

  func testRestoreClearsLegacyScalarAndMapPermissionCaches() throws {
    let profile = SiteProfile.defaultProfile
    let check = RemoteRepositoryAccessCheck(
      provider: .github, repositoryName: "owner/site", defaultBranch: "main",
      canRead: true, canWrite: true, message: "old remote evidence")
    let original = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [],
      remoteRepositoryAccessCheck: check)
    let encoded = try JSONEncoder.workbench.encode(original)
    for legacyKey in ["remoteRepositoryAccessCheck", "remoteRepositoryAccessCheckByProfileID"] {
      var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
      object.removeValue(forKey: legacyKey)
      let decoded = try JSONDecoder.workbench.decode(
        WorkbenchSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
      XCTAssertNotNil(decoded.remoteRepositoryAccessCheck)
      let restored = try WorkspaceBackupService().restoredSnapshot(
        decoded, references: [], attachmentRootURL: URL(fileURLWithPath: NSTemporaryDirectory()))
      XCTAssertNil(restored.remoteRepositoryAccessCheck)
      XCTAssertTrue(restored.remoteRepositoryAccessCheckByProfileID.isEmpty)
    }
  }

  @MainActor
  func testSelectiveRestoreConfirmationRejectsReplacedPackageAndCanPreviewAgain() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "BackupPreviewIdentity")
    defer { try? FileManager.default.removeItem(at: root) }
    let persistenceURL = root.appendingPathComponent("Live/workbench.json")
    try FileManager.default.createDirectory(
      at: persistenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let profile = store.activeProfile
    let original = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id,
      drafts: [ArticleDraft(siteProfileID: profile.id, title: "Reviewed", slug: "reviewed")],
      releaseRecords: [])
    let service = WorkspaceBackupService()
    let package = root.appendingPathComponent("backup.psworkspacebackup")
    _ = try service.createBackup(
      at: package, snapshot: original, knowledgeRootURL: root.appendingPathComponent("Knowledge"),
      applicationVersion: "1.0", selectedCategories: [.workbench])
    let reviewed = try await store.workspaceBackupSelectiveRestorePreview(from: package)
    var replacement = original
    replacement.drafts[0].title = "Not reviewed"
    _ = try service.createBackup(
      at: package, snapshot: replacement,
      knowledgeRootURL: root.appendingPathComponent("Knowledge"),
      applicationVersion: "99.0", selectedCategories: [.workbench])

    do {
      _ = try await store.prepareSelectiveWorkspaceBackupRestore(
        preview: reviewed, categories: [.workbench])
      XCTFail("A valid replacement package still requires a new preview and confirmation")
    } catch {
      XCTAssertEqual(error as? WorkspaceBackupError, .previewChanged)
    }
    let pending = WorkspaceBackupService.pendingRestoreURL(for: persistenceURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(
        atPath: persistenceURL.deletingLastPathComponent().path
      )
      .contains { $0.hasPrefix(".selective-restore-") })

    let refreshed = try await store.workspaceBackupSelectiveRestorePreview(from: package)
    _ = try await store.prepareSelectiveWorkspaceBackupRestore(
      preview: refreshed, categories: [.workbench])
    let staged = try service.validatedBackup(at: pending)
    XCTAssertEqual(staged.manifest.applicationVersion, "99.0")
    XCTAssertEqual(staged.manifest.files, refreshed.manifest.files)
    let pendingBytes = try Data(contentsOf: pending.appendingPathComponent("manifest.json"))
    do {
      _ = try await store.prepareSelectiveWorkspaceBackupRestore(
        preview: reviewed, categories: [.workbench])
      XCTFail("An existing pending restore must remain untouched")
    } catch {
      XCTAssertEqual(
        try Data(contentsOf: pending.appendingPathComponent("manifest.json")), pendingBytes)
    }
  }

  func testSelectiveRestoreBindsCompatibilityMetadataEvenWhenPayloadIsUnchanged() throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "BackupPreviewVersion")
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [])
    let package = root.appendingPathComponent("backup.psworkspacebackup")
    let service = WorkspaceBackupService()
    _ = try service.createBackup(
      at: package, snapshot: snapshot, knowledgeRootURL: root.appendingPathComponent("Knowledge"),
      applicationVersion: "1.0", selectedCategories: [.workbench])
    let reviewed = try service.inspectSelectiveRestore(
      at: package, currentApplicationVersion: "1.0")
    var replacement = reviewed.manifest
    replacement.applicationVersion = "99.0"
    try service.encodeManifest(replacement, to: package.appendingPathComponent("manifest.json"))
    let staging = root.appendingPathComponent("staged.psworkspacebackup")
    XCTAssertThrowsError(
      try service.stageSelectiveRestore(
        from: package, categories: [.workbench], to: staging,
        currentApplicationVersion: "1.0", expectedManifest: reviewed.manifest)
    ) { XCTAssertEqual($0 as? WorkspaceBackupError, .previewChanged) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
  }

  @MainActor
  func testConcurrentSelectiveRestoreKeepsExactlyOneReviewedPackage() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ConcurrentSelectiveRestore")
    defer { try? FileManager.default.removeItem(at: root) }
    let persistence = WorkbenchPersistence(
      fileURL: root.appendingPathComponent("Live/workbench.json"))
    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let service = WorkspaceBackupService()
    func preview(named title: String) async throws -> WorkspaceBackupSelectiveRestorePreview {
      let profile = store.activeProfile
      let backup = root.appendingPathComponent("\(title).psworkspacebackup")
      let snapshot = WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id,
        drafts: [ArticleDraft(siteProfileID: profile.id, title: title, slug: title)],
        releaseRecords: [])
      _ = try service.createBackup(
        at: backup, snapshot: snapshot, knowledgeRootURL: root.appendingPathComponent("Knowledge"),
        applicationVersion: "test", selectedCategories: [.workbench])
      return try await store.workspaceBackupSelectiveRestorePreview(from: backup)
    }
    let first = try await preview(named: "first")
    let second = try await preview(named: "second")
    XCTAssertEqual(
      store.dataManagement.workspaceRestoreDirectory.path,
      persistence.fileURL.deletingLastPathComponent().path)
    async let a = try? store.prepareSelectiveWorkspaceBackupRestore(
      preview: first, categories: [.workbench])
    async let b = try? store.prepareSelectiveWorkspaceBackupRestore(
      preview: second, categories: [.workbench])
    let successes = await [a, b].compactMap { $0 }
    XCTAssertEqual(successes.count, 1)
    let winner = try XCTUnwrap(successes.first)
    let pending = WorkspaceBackupService.pendingRestoreURL(for: persistence.fileURL)
    XCTAssertEqual(
      try service.inspectSelectiveRestore(at: pending).manifest.files, winner.manifest.files)
  }

  func testKnowledgeRestoreResetsSyncBaselineBeforeRemoteFetch() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceKnowledgeRestoreSync")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let knowledgeRootURL = rootURL.appendingPathComponent("KnowledgeLibrary", isDirectory: true)
    let sidecarURL = rootURL.appendingPathComponent("KnowledgeSync", isDirectory: true)
    let service = KnowledgeLibraryService(rootURL: knowledgeRootURL)
    let oldNote = try service.createNote(KnowledgeNote(title: "Old", markdown: "old"))
    let adapter = KnowledgeNoteCloudSyncAdapter(
      service: service, stateDirectoryURL: sidecarURL)
    try await adapter.savePersistentState(
      .init(
        engineState: Data([1]), boundAccountID: "account", initialFetchComplete: true,
        zoneEstablished: true))

    let backupURL = rootURL.appendingPathComponent("old-workspace.psworkspacebackup")
    _ = try WorkspaceBackupService().createBackup(
      at: backupURL,
      snapshot: WorkbenchSnapshot(
        profiles: [], activeProfileID: UUID(), drafts: [], releaseRecords: []),
      knowledgeRootURL: knowledgeRootURL,
      applicationVersion: "test",
      selectedCategories: [.knowledgeLibrary]
    )

    let oldChanges = try await adapter.localChanges()
    XCTAssertEqual(oldChanges.count, 1)
    await adapter.prepareForSend(oldChanges[0])
    try await adapter.markSent(
      id: oldNote.id, revision: oldChanges[0].revision, systemFields: Data([1]))

    let laterNote = try service.createNote(KnowledgeNote(title: "Later", markdown: "later"))
    let allChanges = try await adapter.localChanges()
    XCTAssertEqual(allChanges.count, 1)
    await adapter.prepareForSend(allChanges[0])
    try await adapter.markSent(
      id: laterNote.id, revision: allChanges[0].revision, systemFields: Data([2]))
    let remoteChanges = oldChanges + allChanges

    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    _ = try WorkspaceBackupService().stageRestore(
      from: backupURL, persistenceFileURL: persistenceURL)
    _ = try WorkspaceBackupService().applyPendingRestore(
      persistenceFileURL: persistenceURL,
      knowledgeRootURL: knowledgeRootURL,
      rssDatabaseURL: rootURL.appendingPathComponent("RSS/reader.sqlite"),
      attachmentRootURL: rootURL.appendingPathComponent("Attachments"),
      currentApplicationVersion: "test"
    )

    let restoredService = KnowledgeLibraryService(rootURL: knowledgeRootURL)
    let restoredAdapter = KnowledgeNoteCloudSyncAdapter(
      service: restoredService, stateDirectoryURL: sidecarURL)
    let restoredState = try await restoredAdapter.loadPersistentState()
    XCTAssertNil(restoredState.engineState)
    XCTAssertFalse(restoredState.initialFetchComplete)
    XCTAssertEqual(restoredState.boundAccountID, "account")
    XCTAssertTrue(restoredState.zoneEstablished)
    let beforeFetchChanges = try await restoredAdapter.localChanges()
    XCTAssertTrue(beforeFetchChanges.isEmpty)

    for change in remoteChanges {
      guard case .upsert(let remoteNote, let revision, _) = change else {
        return XCTFail("Expected note fixture")
      }
      _ = try await restoredAdapter.applyRemote(
        .note(remoteNote, sha256: revision, systemFields: Data([9])))
    }
    try await restoredAdapter.savePersistentState(
      .init(
        boundAccountID: restoredState.boundAccountID, initialFetchComplete: true,
        zoneEstablished: restoredState.zoneEstablished))
    XCTAssertEqual(try restoredService.note(documentID: laterNote.id)?.markdown, "later")
    let afterFetch = try await restoredAdapter.localChanges()
    XCTAssertFalse(
      afterFetch.contains { change in
        if case .tombstone(let id, _, _, _) = change { return id == laterNote.id }
        return false
      })
  }

  func testV4CategoryBackupStagesOnlySelectedCategoryAndRejectsFullRestore() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackupCategory")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []
    )
    let backupURL = rootURL.appendingPathComponent("partial.psworkspacebackup")
    let service = WorkspaceBackupService()
    let created = try service.createBackup(
      at: backupURL,
      snapshot: snapshot,
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test",
      selectedCategories: [.workbench]
    )
    let inspected = try service.inspectSelectiveRestore(at: backupURL)
    XCTAssertEqual(created.formatVersion, 4)
    XCTAssertEqual(inspected.availableCategories, [.workbench])
    XCTAssertEqual(inspected.categorySummaries.map(\.category), [.workbench])
    XCTAssertNil(inspected.backupPreview.knowledgeDocumentCount)
    XCTAssertNil(inspected.backupPreview.rssFeedCount)
    XCTAssertNil(inspected.backupPreview.rssArticleCount)

    let stagedURL = rootURL.appendingPathComponent("staged.psworkspacebackup")
    let staged = try service.stageSelectiveRestore(
      from: backupURL, categories: [.workbench], to: stagedURL
    )
    XCTAssertEqual(staged.preview.selectedCategories, [.workbench])
    XCTAssertEqual(try service.inspectBackup(at: staged.stagedPackageURL).formatVersion, 4)
    let persistenceURL = rootURL.appendingPathComponent("Live/workbench.json")
    let rssRootURL = rootURL.appendingPathComponent("Live/RSSReader")
    let rssMarkerURL = rssRootURL.appendingPathComponent("preserved.txt")
    try FileManager.default.createDirectory(at: rssRootURL, withIntermediateDirectories: true)
    try Data("keep rss".utf8).write(to: rssMarkerURL)
    _ = try service.stageRestore(from: stagedURL, persistenceFileURL: persistenceURL)
    let outcome = try service.applyPendingRestore(
      persistenceFileURL: persistenceURL,
      knowledgeRootURL: rootURL.appendingPathComponent("Live/KnowledgeLibrary"),
      rssDatabaseURL: rssRootURL.appendingPathComponent(RSSReaderBackupService.databaseFileName),
      attachmentRootURL: rootURL.appendingPathComponent("Live/ManagedAttachments"),
      currentApplicationVersion: "test"
    )
    XCTAssertNotNil(outcome)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: rssMarkerURL.path),
      "restoring workbench data must leave unselected RSS data untouched")

    let manifestURL = stagedURL.appendingPathComponent(WorkspaceBackupService.manifestFileName)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var manifest = try decoder.decode(
      WorkspaceBackupManifest.self, from: Data(contentsOf: manifestURL))
    manifest.selectedCategories = [.knowledgeLibrary]
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    XCTAssertThrowsError(try service.inspectBackup(at: stagedURL))
  }

  func testV4OperationHistoryRestoreLeavesWorkbenchAndRSSUntouched() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupHistoryOnly")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let profile = SiteProfile.defaultProfile
    let originalSnapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []
    )
    let persistenceURL = rootURL.appendingPathComponent("Live/workbench.json")
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    _ = try persistence.save(originalSnapshot)
    let originalWorkbenchData = try Data(contentsOf: persistenceURL)
    let ledger = WorkbenchOperationLedgerPersistence(fileURL: persistence.operationLedgerURL)
    let oldEvent = WorkbenchOperationEventRecord(kind: .siteImport, outcome: .failed)
    try ledger.save(
      WorkbenchOperationLedgerDocument(retentionPolicy: .forever, records: [oldEvent]))
    let originalRSSDirectory = rootURL.appendingPathComponent("Live/RSSReader")
    try FileManager.default.createDirectory(
      at: originalRSSDirectory, withIntermediateDirectories: true)
    let rssSentinel = originalRSSDirectory.appendingPathComponent("unchanged.txt")
    try Data("unchanged".utf8).write(to: rssSentinel)

    let newEvent = WorkbenchOperationEventRecord(kind: .workspaceBackupCreated, outcome: .succeeded)
    let packageURL = rootURL.appendingPathComponent("history.psworkspacebackup")
    let service = WorkspaceBackupService()
    _ = try service.createBackup(
      at: packageURL,
      snapshot: originalSnapshot,
      operationHistoryDocument: WorkbenchOperationLedgerDocument(
        retentionPolicy: .forever, records: [newEvent]
      ),
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test",
      selectedCategories: [.operationHistory]
    )
    XCTAssertThrowsError(try service.inspectArticlesForRestore(at: packageURL)) {
      guard case WorkspaceBackupError.missingFile(let path) = $0 else {
        return XCTFail("Unexpected error: \($0)")
      }
      XCTAssertEqual(path, WorkspaceBackupService.workbenchRelativePath)
    }
    _ = try service.stageRestore(from: packageURL, persistenceFileURL: persistenceURL)
    let result = try XCTUnwrap(
      service.applyPendingRestore(
        persistenceFileURL: persistenceURL,
        knowledgeRootURL: rootURL.appendingPathComponent("Live/KnowledgeLibrary"),
        rssDatabaseURL: originalRSSDirectory.appendingPathComponent("reader.sqlite"),
        attachmentRootURL: rootURL.appendingPathComponent("Live/ManagedAttachments"),
        currentApplicationVersion: "test"
      ))
    XCTAssertEqual(result.restoredPreview.components.count, WorkspaceBackupComponent.allCases.count)
    XCTAssertEqual(try Data(contentsOf: persistenceURL), originalWorkbenchData)
    XCTAssertTrue(FileManager.default.fileExists(atPath: rssSentinel.path))
    XCTAssertEqual(try ledger.loadWithRecovery().document.records.map(\.id), [newEvent.id])
  }

  func testCancellationAfterBackupCommitStillReturnsCommittedPreview() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackupCommit")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let destinationURL = rootURL.appendingPathComponent("committed.psworkspacebackup")
    let commitGate = WorkspaceBackupCommitGate()
    let service = WorkspaceBackupService(
      restoreMutationHook: { _ in },
      backupCommitHook: {
        commitGate.signalCommitted()
        commitGate.waitUntilTestReleasesCommit()
      }
    )
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    let worker = Task.detached {
      try service.createBackup(
        at: destinationURL,
        snapshot: snapshot,
        knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
        applicationVersion: "test"
      )
    }

    XCTAssertTrue(commitGate.waitForCommit(timeout: 2))
    worker.cancel()
    commitGate.releaseCommit()
    let result = await worker.result
    guard case .success(let preview) = result else {
      return XCTFail("committed backup must not be reclassified as cancellation")
    }
    XCTAssertEqual(preview.backupURL, destinationURL)
    XCTAssertTrue(FileManager.default.fileExists(atPath: destinationURL.path))
    XCTAssertEqual(
      try temporaryEntries(in: rootURL, prefix: ".committed.psworkspacebackup.creating-"), [])
  }

  func testCancelledBackupCleansTemporaryPackageAndDoesNotReplaceDestination() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackupCancel")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source-image.png")
    try Data(repeating: 0xD2, count: 4 * 1_024 * 1_024).write(to: sourceURL)
    let snapshot = makeCancellationSnapshot(sourceURL: sourceURL)
    let destinationURL = rootURL.appendingPathComponent("existing.psworkspacebackup")
    try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
    let sentinelURL = destinationURL.appendingPathComponent("sentinel.txt")
    try Data("preserve destination".utf8).write(to: sentinelURL)

    let copyGate = WorkspaceBackupCopyGate()
    let service = WorkspaceBackupService(
      fileManager: .default,
      restoreMutationHook: { _ in },
      fileCopyProgressHook: { _, copiedByteCount in
        if copiedByteCount > 0 {
          copyGate.signalCopyStarted()
          copyGate.waitUntilCancellationIsForwarded()
        }
      }
    )
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    let worker = Task.detached {
      try service.createBackup(
        at: destinationURL,
        snapshot: snapshot,
        knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
        applicationVersion: "test"
      )
    }

    XCTAssertTrue(copyGate.waitForCopyStart(timeout: 2))
    let cancellationStartedAt = Date()
    worker.cancel()
    copyGate.allowCancellationToProceed()
    let result = await worker.result
    guard case .failure(let error) = result else {
      return XCTFail("cancelled backup unexpectedly succeeded")
    }
    XCTAssertTrue(error is CancellationError)
    XCTAssertLessThan(Date().timeIntervalSince(cancellationStartedAt), 1)
    XCTAssertEqual(try Data(contentsOf: sentinelURL), Data("preserve destination".utf8))
    XCTAssertEqual(
      try temporaryEntries(in: rootURL, prefix: ".existing.psworkspacebackup.creating-"), [])
  }

  func testCancelledStageRestoreCleansTemporaryContentAndLeavesPendingDestination() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceStageCancel")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceFileURL = rootURL.appendingPathComponent("source-image.png")
    try Data(repeating: 0xE1, count: 4 * 1_024 * 1_024).write(to: sourceFileURL)
    let snapshot = makeCancellationSnapshot(sourceURL: sourceFileURL)
    let archiveURL = rootURL.appendingPathComponent("source.psworkspacebackup")
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("SourceKnowledgeLibrary"))
    _ = try WorkspaceBackupService().createBackup(
      at: archiveURL,
      snapshot: snapshot,
      knowledgeRootURL: rootURL.appendingPathComponent("SourceKnowledgeLibrary"),
      applicationVersion: "test"
    )
    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    let pendingURL = WorkspaceBackupService.pendingRestoreURL(for: persistenceURL)
    try FileManager.default.createDirectory(at: pendingURL, withIntermediateDirectories: true)
    let sentinelURL = pendingURL.appendingPathComponent("sentinel.txt")
    try Data("preserve pending".utf8).write(to: sentinelURL)

    let copyGate = WorkspaceBackupCopyGate()
    let service = WorkspaceBackupService(
      fileManager: .default,
      restoreMutationHook: { _ in },
      fileCopyProgressHook: { _, copiedByteCount in
        if copiedByteCount > 0 {
          copyGate.signalCopyStarted()
          copyGate.waitUntilCancellationIsForwarded()
        }
      }
    )
    let worker = Task.detached {
      try service.stageRestore(from: archiveURL, persistenceFileURL: persistenceURL)
    }

    XCTAssertTrue(copyGate.waitForCopyStart(timeout: 2))
    let cancellationStartedAt = Date()
    worker.cancel()
    copyGate.allowCancellationToProceed()
    let result = await worker.result
    guard case .failure(let error) = result else {
      return XCTFail("cancelled restore staging unexpectedly succeeded")
    }
    XCTAssertTrue(error is CancellationError)
    XCTAssertLessThan(Date().timeIntervalSince(cancellationStartedAt), 1)
    XCTAssertEqual(try Data(contentsOf: sentinelURL), Data("preserve pending".utf8))
    XCTAssertEqual(try temporaryEntries(in: rootURL, prefix: ".WorkspaceBackupPendingRestore-"), [])
  }

  @MainActor
  func testCancelledStoreBackupRecordsCancelledOperation() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceStoreCancel")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json"))
    let store = WorkbenchStore(
      persistence: persistence,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let destinationURL = rootURL.appendingPathComponent("cancelled.psworkspacebackup")
    let worker = Task { @MainActor in
      await store.createWorkspaceBackup(at: destinationURL, applicationVersion: "test")
    }
    worker.cancel()
    let preview = await worker.value
    XCTAssertNil(preview)
    _ = await store.operationHistory.flush()

    let event = try XCTUnwrap(
      store.operationHistory.records.first {
        $0.kind == .workspaceBackupCreated
      })
    XCTAssertEqual(event.outcome, .cancelled)
    XCTAssertFalse(FileManager.default.fileExists(atPath: destinationURL.path))
  }

  @MainActor
  func testStoreBackupFlushesOperationHistoryBeforeFreezingLedger() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupFlushLedger"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let knowledgeRootURL = rootURL.appendingPathComponent("KnowledgeLibrary")
    _ = try WorkbenchDataRootManifestStore().initializeNewRoot(at: rootURL, appVersion: "test")
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json")
    )
    let store = WorkbenchStore(
      persistence: persistence,
      knowledgeLibraryService: KnowledgeLibraryService(rootURL: knowledgeRootURL),
      knowledgeStartsAutomaticServices: false,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let record = WorkbenchOperationEventRecord(
      kind: .workspaceRestorePrepared,
      outcome: .succeeded
    )
    XCTAssertTrue(store.recordOperationEvent(record))

    let archiveURL = rootURL.appendingPathComponent("workspace.psworkspacebackup")
    let preview = await store.createWorkspaceBackup(
      at: archiveURL,
      applicationVersion: "test"
    )

    _ = try XCTUnwrap(preview, store.lastSaveStatus)
    let archivedDocument = try WorkbenchOperationLedgerPersistence.decodedDocument(
      from: Data(
        contentsOf: archiveURL.appendingPathComponent(
          WorkspaceBackupService.operationHistoryRelativePath
        )
      )
    )
    XCTAssertTrue(archivedDocument.records.contains { $0.id == record.id })
  }

  func testBackupIncludesWorkspaceStateAndDoesNotEmbedSourceAbsolutePaths() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackup")
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let sourceURL = rootURL.appendingPathComponent("source-image.png")
    try Data("image-bytes".utf8).write(to: sourceURL)
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.title = "完整备份测试"
    draft.bodyMarkdown = "# 正文"
    draft.attachments = [
      DraftAttachment(
        originalFilename: "source-image.png",
        relativePublishPath: "/images/source-image.png",
        repositoryPath: "static/images/source-image.png",
        sourceFilePath: sourceURL.path
      )
    ]
    let historicalDraft = ArticleDraft(
      id: draft.id,
      siteProfileID: profile.id,
      title: "历史版本",
      slug: "history",
      bodyMarkdown: "# 旧正文"
    )
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [draft],
      draftVersions: [
        DraftVersionSnapshot(draft: historicalDraft, reason: .manual)
      ],
      releaseRecords: [
        ReleaseRecord(title: "测试发布", summary: "已记录")
      ]
    )
    let archiveURL = rootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()

    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    let preview = try service.createBackup(
      at: archiveURL,
      snapshot: snapshot,
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    XCTAssertFalse(preview.includesAPIKeys)
    XCTAssertEqual(preview.profileCount, 1)
    XCTAssertEqual(preview.draftCount, 1)
    XCTAssertEqual(preview.draftVersionCount, 1)
    XCTAssertEqual(preview.releaseRecordCount, 1)
    XCTAssertEqual(preview.attachmentReferenceCount, 1)

    let workbenchData = try Data(
      contentsOf: archiveURL.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath)
    )
    let workbenchText = String(decoding: workbenchData, as: UTF8.self)
    XCTAssertFalse(workbenchText.contains(sourceURL.path))
    let archivedSnapshot = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: workbenchData
    )
    let archivedAttachmentPath = try XCTUnwrap(
      archivedSnapshot.drafts.first?.attachments.first?.sourceFilePath
    )
    XCTAssertTrue(archivedAttachmentPath.hasPrefix(WorkspaceBackupService.attachmentMarkerPrefix))

    let manifestData = try Data(
      contentsOf: archiveURL.appendingPathComponent(WorkspaceBackupService.manifestFileName)
    )
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let manifest = try decoder.decode(WorkspaceBackupManifest.self, from: manifestData)
    XCTAssertFalse(manifest.includesAPIKeys)
    XCTAssertEqual(manifest.fileCount, manifest.files.count)
    XCTAssertEqual(manifest.totalByteCount, preview.totalByteCount)
    XCTAssertTrue(
      manifest.files.contains { $0.relativePath.hasPrefix("knowledge.pslibrarybackup/") })

    let inspected = try service.inspectBackup(at: archiveURL)
    XCTAssertEqual(inspected, preview)
  }

  func testBackupRoundTripsRetiredFeatureArchivesAndMergesExistingArchives() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupRetiredArchives")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    let sourceArchivesURL = sourceRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let targetArchivesURL = targetRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    try FileManager.default.createDirectory(
      at: sourceArchivesURL, withIntermediateDirectories: true)
    try Data("archived-source".utf8).write(
      to: sourceArchivesURL.appendingPathComponent("source.json"))
    try FileManager.default.createDirectory(
      at: targetArchivesURL, withIntermediateDirectories: true)
    try Data("archived-existing".utf8).write(
      to: targetArchivesURL.appendingPathComponent("existing.json"))

    let profile = SiteProfile.defaultProfile
    let archiveURL = sourceRootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []),
      retiredFeatureArchiveDirectoryURL: sourceArchivesURL,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    let manifest = try decodedWorkspaceBackupManifest(at: archiveURL)
    XCTAssertEqual(manifest.formatVersion, WorkspaceBackupManifest.retiredArchivesFormatVersion)
    XCTAssertTrue(
      manifest.files.contains {
        $0.relativePath == WorkspaceBackupService.retiredFeatureArchivesRelativePrefix
          + "/source.json"
          && $0.component == .workbenchState
      })
    _ = try service.stageRestore(from: archiveURL, persistenceFileURL: targetPersistenceURL)
    _ = try service.applyPendingRestore(
      persistenceFileURL: targetPersistenceURL,
      knowledgeRootURL: targetRootURL.appendingPathComponent("KnowledgeLibrary"),
      rssDatabaseURL: targetRootURL.appendingPathComponent("RSSReader/reader.sqlite"),
      attachmentRootURL: targetRootURL.appendingPathComponent("ManagedAttachments"),
      currentApplicationVersion: "test"
    )

    XCTAssertEqual(
      try Data(contentsOf: targetArchivesURL.appendingPathComponent("source.json")),
      Data("archived-source".utf8)
    )
    XCTAssertEqual(
      try Data(contentsOf: targetArchivesURL.appendingPathComponent("existing.json")),
      Data("archived-existing".utf8)
    )
  }

  func testLegacyBackupDoesNotReplaceExistingRetiredFeatureArchives() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupLegacyRetiredArchives")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let targetArchivesURL = targetRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    try FileManager.default.createDirectory(
      at: targetArchivesURL, withIntermediateDirectories: true)
    try Data("keep legacy archive".utf8).write(
      to: targetArchivesURL.appendingPathComponent("legacy.json"))

    let profile = SiteProfile.defaultProfile
    let archiveURL = sourceRootURL.appendingPathComponent("legacy.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []),
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )
    _ = try service.stageRestore(from: archiveURL, persistenceFileURL: targetPersistenceURL)
    _ = try service.applyPendingRestore(
      persistenceFileURL: targetPersistenceURL,
      knowledgeRootURL: targetRootURL.appendingPathComponent("KnowledgeLibrary"),
      rssDatabaseURL: targetRootURL.appendingPathComponent("RSSReader/reader.sqlite"),
      attachmentRootURL: targetRootURL.appendingPathComponent("ManagedAttachments"),
      currentApplicationVersion: "test"
    )
    XCTAssertEqual(
      try Data(contentsOf: targetArchivesURL.appendingPathComponent("legacy.json")),
      Data("keep legacy archive".utf8)
    )
  }

  func testRetiredFeatureArchiveConflictFailsBeforeReplacingLiveWorkspace() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupRetiredArchiveConflict")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    let sourceArchivesURL = sourceRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let targetArchivesURL = targetRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    try FileManager.default.createDirectory(
      at: sourceArchivesURL, withIntermediateDirectories: true)
    try Data("backup bytes".utf8).write(
      to: sourceArchivesURL.appendingPathComponent("conflict.json"))
    try FileManager.default.createDirectory(
      at: targetArchivesURL, withIntermediateDirectories: true)
    try Data("live bytes".utf8).write(to: targetArchivesURL.appendingPathComponent("conflict.json"))

    let profile = SiteProfile.defaultProfile
    var originalDraft = ArticleDraft.empty(profile: profile)
    originalDraft.title = "original"
    _ = try WorkbenchPersistence(fileURL: targetPersistenceURL).save(
      WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [originalDraft],
        releaseRecords: [])
    )
    let archiveURL = sourceRootURL.appendingPathComponent("conflict.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []),
      retiredFeatureArchiveDirectoryURL: sourceArchivesURL,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )
    _ = try service.stageRestore(from: archiveURL, persistenceFileURL: targetPersistenceURL)
    XCTAssertThrowsError(
      try service.applyPendingRestore(
        persistenceFileURL: targetPersistenceURL,
        knowledgeRootURL: targetRootURL.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: targetRootURL.appendingPathComponent("RSSReader/reader.sqlite"),
        attachmentRootURL: targetRootURL.appendingPathComponent("ManagedAttachments"),
        currentApplicationVersion: "test"
      )
    ) { error in
      guard case WorkspaceBackupError.restoreFailed = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
    XCTAssertEqual(
      try Data(contentsOf: targetArchivesURL.appendingPathComponent("conflict.json")),
      Data("live bytes".utf8)
    )
    XCTAssertEqual(
      try WorkbenchPersistence(fileURL: targetPersistenceURL).load()?.drafts.first?.title,
      "original"
    )
  }

  func testTamperedRetiredFeatureArchiveIsRejectedBeforeRestore() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupRetiredArchiveTamper")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceArchivesURL = rootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    try FileManager.default.createDirectory(
      at: sourceArchivesURL, withIntermediateDirectories: true)
    try Data("original archive".utf8).write(
      to: sourceArchivesURL.appendingPathComponent("retired.json"))
    let profile = SiteProfile.defaultProfile
    let archiveURL = rootURL.appendingPathComponent("tampered.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []),
      retiredFeatureArchiveDirectoryURL: sourceArchivesURL,
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )
    let archivedURL = archiveURL.appendingPathComponent(
      WorkspaceBackupService.retiredFeatureArchivesRelativePrefix + "/retired.json"
    )
    try Data("tampered archive".utf8).write(to: archivedURL, options: .atomic)
    XCTAssertThrowsError(try service.inspectBackup(at: archiveURL)) { error in
      guard case WorkspaceBackupError.checksumMismatch = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testRetiredFeatureArchivePathRequiresExactPrefix() {
    let service = WorkspaceBackupService()
    XCTAssertEqual(
      service.component(
        for: WorkspaceBackupService.retiredFeatureArchivesRelativePrefix + "/archive.json"),
      .workbenchState
    )
    XCTAssertNil(
      service.component(for: WorkspaceBackupService.retiredFeatureArchivesRelativePrefix))
    XCTAssertNil(
      service.component(
        for: WorkspaceBackupService.retiredFeatureArchivesRelativePrefix + "-copy/archive.json"
      ))
  }

  func testInterruptedRetiredFeatureArchiveRestoreRollsBackMergedDirectory() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupRetiredArchiveRollback")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    let sourceArchivesURL = sourceRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let targetArchivesURL = targetRootURL.appendingPathComponent(
      "RetiredFeatureArchives", isDirectory: true)
    try FileManager.default.createDirectory(
      at: sourceArchivesURL, withIntermediateDirectories: true)
    try Data("backup archive".utf8).write(
      to: sourceArchivesURL.appendingPathComponent("backup.json"))
    try FileManager.default.createDirectory(
      at: targetArchivesURL, withIntermediateDirectories: true)
    try Data("original archive".utf8).write(
      to: targetArchivesURL.appendingPathComponent("original.json"))
    let profile = SiteProfile.defaultProfile
    let archiveURL = sourceRootURL.appendingPathComponent("rollback.psworkspacebackup")
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try WorkspaceBackupService().createBackup(
      at: archiveURL,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []),
      retiredFeatureArchiveDirectoryURL: sourceArchivesURL,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )
    _ = try WorkspaceBackupService().stageRestore(
      from: archiveURL, persistenceFileURL: targetPersistenceURL)
    let interrupted = WorkspaceBackupService { checkpoint in
      guard checkpoint == .newDataInstalled else { return }
      throw WorkspaceRestoreProcessInterruption()
    }
    XCTAssertThrowsError(
      try interrupted.applyPendingRestore(
        persistenceFileURL: targetPersistenceURL,
        knowledgeRootURL: targetRootURL.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: targetRootURL.appendingPathComponent("RSSReader/reader.sqlite"),
        attachmentRootURL: targetRootURL.appendingPathComponent("ManagedAttachments"),
        currentApplicationVersion: "test"
      ))
    XCTAssertEqual(
      WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
        persistenceFileURL: targetPersistenceURL,
        knowledgeRootURL: targetRootURL.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: targetRootURL.appendingPathComponent("RSSReader/reader.sqlite"),
        attachmentRootURL: targetRootURL.appendingPathComponent("ManagedAttachments")
      ),
      .rolledBack
    )
    XCTAssertEqual(
      try Data(contentsOf: targetArchivesURL.appendingPathComponent("original.json")),
      Data("original archive".utf8)
    )
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: targetArchivesURL.appendingPathComponent("backup.json").path))
  }

  func testTamperedWorkspaceBackupIsRejectedByChecksumValidation() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackupTamper")
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [ArticleDraft.empty(profile: profile)],
      releaseRecords: []
    )
    let archiveURL = rootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: snapshot,
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    let workbenchURL = archiveURL.appendingPathComponent(
      WorkspaceBackupService.workbenchRelativePath)
    let originalWorkbenchData = try Data(contentsOf: workbenchURL)
    var tamperedWorkbenchData = originalWorkbenchData
    tamperedWorkbenchData[tamperedWorkbenchData.index(before: tamperedWorkbenchData.endIndex)] ^=
      0x01
    try tamperedWorkbenchData.write(to: workbenchURL, options: .atomic)

    XCTAssertThrowsError(try service.inspectBackup(at: archiveURL)) { error in
      guard case WorkspaceBackupError.checksumMismatch = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testWorkspaceBackupRejectsManifestThatClaimsAPIKeys() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackupAPIKeys")
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let archiveURL = rootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: snapshot,
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    let manifestURL = archiveURL.appendingPathComponent(WorkspaceBackupService.manifestFileName)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var manifest = try decoder.decode(
      WorkspaceBackupManifest.self,
      from: Data(contentsOf: manifestURL)
    )
    manifest.includesAPIKeys = true
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: manifestURL, options: .atomic)

    XCTAssertThrowsError(try service.inspectBackup(at: archiveURL)) { error in
      guard case WorkspaceBackupError.apiKeysNotAllowed = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testWorkspaceBackupReportsApplicationVersionCompatibility() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupCompatibility")
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let archiveURL = rootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: rootURL.appendingPathComponent("KnowledgeLibrary"))
    let created = try service.createBackup(
      at: archiveURL,
      snapshot: snapshot,
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "1.4.0",
      currentApplicationVersion: "1.5.0"
    )
    XCTAssertEqual(created.compatibility, .createdByOlderApplication)

    let newer = try service.inspectBackup(at: archiveURL, currentApplicationVersion: "1.3.0")
    XCTAssertEqual(newer.compatibility, .createdByNewerApplication)
    let same = try service.inspectBackup(at: archiveURL, currentApplicationVersion: "1.4")
    XCTAssertEqual(same.compatibility, .compatible)
  }

  func testStagedRestoreInstallsSnapshotAndRewritesAttachmentPath() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceBackupRestore")
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let sourceRootURL = rootURL.appendingPathComponent("Source")
    let targetRootURL = rootURL.appendingPathComponent("Target")
    try FileManager.default.createDirectory(at: sourceRootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetRootURL, withIntermediateDirectories: true)

    let sourceAttachmentURL = sourceRootURL.appendingPathComponent("source.mov")
    try Data("video-bytes".utf8).write(to: sourceAttachmentURL)
    let profile = SiteProfile.defaultProfile
    var restoredDraft = ArticleDraft.empty(profile: profile)
    restoredDraft.title = "待恢复工作区"
    restoredDraft.attachments = [
      DraftAttachment(
        originalFilename: "source.mov",
        relativePublishPath: "/videos/source.mov",
        repositoryPath: "static/videos/source.mov",
        sourceFilePath: sourceAttachmentURL.path
      )
    ]
    let sourceSnapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [restoredDraft],
      releaseRecords: []
    )
    let archiveURL = sourceRootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archiveURL,
      snapshot: sourceSnapshot,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let oldSnapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [ArticleDraft.empty(profile: profile)],
      releaseRecords: []
    )
    let targetPersistence = WorkbenchPersistence(fileURL: targetPersistenceURL)
    _ = try targetPersistence.save(oldSnapshot)
    let oldDraftRecoveryData = Data("restore-before-draft-recovery".utf8)
    try oldDraftRecoveryData.write(to: targetPersistence.draftRecoveryJournalURL)
    let targetKnowledgeURL = targetRootURL.appendingPathComponent("KnowledgeLibrary")
    let targetAttachmentURL = targetRootURL.appendingPathComponent("ManagedAttachments")
    try FileManager.default.createDirectory(
      at: targetAttachmentURL, withIntermediateDirectories: true)
    try Data("old-attachment".utf8).write(
      to: targetAttachmentURL.appendingPathComponent("old.txt")
    )

    _ = try service.stageRestore(
      from: archiveURL,
      persistenceFileURL: targetPersistenceURL
    )
    let outcome = WorkspaceBackupService.applyPendingRestoreIfNeeded(
      persistenceFileURL: targetPersistenceURL,
      knowledgeRootURL: targetKnowledgeURL,
      attachmentRootURL: targetAttachmentURL
    )

    guard case .restored(let result) = outcome else {
      return XCTFail("workspace restore did not complete: \(outcome)")
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: result.recoveryURL.path))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: targetPersistence.draftRecoveryJournalURL.path)
    )
    XCTAssertEqual(
      try Data(contentsOf: result.recoveryURL.appendingPathComponent("draft-recovery.json")),
      oldDraftRecoveryData
    )
    let loaded = try XCTUnwrap(WorkbenchPersistence(fileURL: targetPersistenceURL).load())
    XCTAssertEqual(loaded.drafts.first?.title, "待恢复工作区")
    let restoredSourcePath = try XCTUnwrap(loaded.drafts.first?.attachments.first?.sourceFilePath)
    XCTAssertTrue(restoredSourcePath.hasPrefix(targetAttachmentURL.path))
    XCTAssertEqual(
      try Data(contentsOf: URL(fileURLWithPath: restoredSourcePath)), Data("video-bytes".utf8))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: targetKnowledgeURL.appendingPathComponent("library.sqlite").path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: WorkspaceBackupService.pendingRestoreURL(for: targetPersistenceURL).path
      )
    )
  }

  @MainActor
  func testRSSOnlyRestoreUpgradesInterruptedVersionNineHistoryWithoutRestartingIt() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "RSSLegacyRestore")
    let suite = "RSSLegacyRestore.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
    let source = root.appendingPathComponent("Source/reader.sqlite")
    let database = try populatedRSSDatabase(at: source, feedTitle: "History", articleID: "saved")
    let directory = try XCTUnwrap(URL(string: "https://example.com/"))
    var feed = try XCTUnwrap(database.feeds().first)
    feed.siteURL = directory
    try database.upsertFeed(feed)
    var job = RSSHistoryBackfillProgress(
      feedID: feed.id, feedURL: feed.url, directoryURL: directory)
    job.candidates = ["saved", "remaining"].map {
      RSSHistoryBackfillCandidate(url: directory.appendingPathComponent($0), title: $0)
    }
    job.pendingPages = []
    job.status = .fetching
    job.nextIndex = 1
    job.addedCount = 1
    job.fullTextSuccessCount = 1
    try database.saveHistoryBackfillProgress(job)
    // The previous schema lacks highlight offsets and the original job has no failure ledger.
    try database.withLock {
      try database.executeUnlocked(
        """
        ALTER TABLE rss_article_highlights DROP COLUMN source_offset;
        ALTER TABLE rss_article_highlights DROP COLUMN source_version;
        DROP TABLE rss_history_failures;
        UPDATE rss_history_jobs SET checkpoint_json = json_remove(
          checkpoint_json, '$.failureLedgerInitialized', '$.completedDiscoveryCount');
        PRAGMA user_version = 9;
        """)
    }
    let service = WorkspaceBackupService()
    let profile = SiteProfile.defaultProfile
    let archive = root.appendingPathComponent("RSS.psworkspacebackup")
    let live = root.appendingPathComponent("Live")
    let persistence = live.appendingPathComponent("workbench.json")
    let restored = live.appendingPathComponent("RSSReader/reader.sqlite")
    let backup = try service.createBackup(
      at: archive,
      snapshot: WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: []),
      knowledgeRootURL: root.appendingPathComponent("KnowledgeLibrary"),
      rssDatabaseURL: source, applicationVersion: "test", selectedCategories: [.rssReader])
    XCTAssertEqual(backup.rssArticleCount, 1)
    XCTAssertEqual(
      try service.inspectSelectiveRestore(at: archive).availableCategories, [.rssReader])
    let staged = try service.stageSelectiveRestore(
      from: archive, categories: [.rssReader],
      to: root.appendingPathComponent("staged.psworkspacebackup"))
    _ = try service.stageRestore(from: staged.stagedPackageURL, persistenceFileURL: persistence)
    let outcome = try service.applyPendingRestore(
      persistenceFileURL: persistence,
      knowledgeRootURL: live.appendingPathComponent("KnowledgeLibrary"),
      rssDatabaseURL: restored,
      attachmentRootURL: live.appendingPathComponent("ManagedAttachments"),
      currentApplicationVersion: "test")
    XCTAssertNotNil(outcome)
    let reader = RSSReaderStore(fileURL: restored, userDefaults: defaults)
    let installed = try XCTUnwrap(reader.database)
    XCTAssertEqual(
      try installed.scalarInt("PRAGMA user_version;"), RSSReaderDatabase.currentSchemaVersion)
    XCTAssertEqual(try installed.articles().map(\.id), ["saved"])
    XCTAssertEqual(try installed.scalarInt("SELECT COUNT(*) FROM rss_article_highlights;"), 1)
    XCTAssertNil(reader.historyBackfillProgress)
    XCTAssertFalse(reader.isHistoryBackfillRunning)
    try reader.loadHistoryBackfillProgress(feedID: feed.id)
    XCTAssertEqual(reader.historyBackfillProgress?.id, job.id)
    XCTAssertEqual(reader.historyBackfillProgress?.status, .paused)
    XCTAssertEqual(reader.historyBackfillProgress?.nextIndex, 1)
    XCTAssertEqual(reader.historyBackfillProgress?.candidates, job.candidates)
    XCTAssertEqual(try installed.historyBackfillProgress(feedID: feed.id)?.status, .fetching)
    XCTAssertEqual(
      try installed.scalarInt(
        "SELECT COUNT(*) FROM sqlite_master WHERE name='rss_history_failures';"), 0)

    let transport = RSSHistoryBackfillService(
      limits: .init(requestDelay: 0),
      downloadOperation: { url in
        if url.path == "/robots.txt" { throw RSSReaderError.httpStatus(404) }
        guard url.path == "/remaining" else {
          XCTFail("The completed item and the directory must not be fetched again")
          throw RSSReaderError.httpStatus(404)
        }
        let text = String(
          repeating:
            "<p>New article with a readable paragraph about local backups and restoring user notes.</p>",
          count: 20)
        return RSSArticlePageDownload(
          data: Data("<html><body><article>\(text)</article></body></html>".utf8),
          sourceURL: url, resolvedURL: url, mimeType: "text/html")
      }, waitOperation: { _ in })
    await reader.runHistoryBackfill(feedID: feed.id, directoryURL: directory, service: transport)
    let reopened = RSSReaderStore(fileURL: restored, userDefaults: defaults)
    try reopened.loadHistoryBackfillProgress(feedID: feed.id)
    let completed = try XCTUnwrap(reopened.historyBackfillProgress)
    XCTAssertEqual(completed.id, job.id)
    XCTAssertEqual(completed.status, .completed, completed.message)
    XCTAssertEqual(completed.nextIndex, 2)
    XCTAssertEqual(completed.addedCount, 2)
    XCTAssertEqual(completed.fullTextSuccessCount, 2)
    XCTAssertEqual(try reopened.database?.articles().count, 2)
    XCTAssertEqual(try database.scalarInt("PRAGMA user_version;"), 9)
    XCTAssertEqual(try database.historyBackfillProgress(feedID: feed.id)?.nextIndex, 1)
  }

  func testV2BackupIncludesInspectsAndRestoresRSSSnapshot() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupRSSV2"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceRootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetRootURL, withIntermediateDirectories: true)

    let sourceRSSURL =
      sourceRootURL
      .appendingPathComponent("RSSReader", isDirectory: true)
      .appendingPathComponent("reader.sqlite")
    let sourceDatabase = try populatedRSSDatabase(
      at: sourceRSSURL,
      feedTitle: "需要恢复的 RSS",
      articleID: "source-rss-article"
    )
    let sourceArticle = try XCTUnwrap(sourceDatabase.articles().first)
    let mediaRelativePath = "source-rss-article/cover.png"
    let mediaAsset = RSSMediaAsset(
      articleID: sourceArticle.id,
      remoteURL: try XCTUnwrap(URL(string: "https://cdn.example.com/cover.png")),
      relativePath: mediaRelativePath,
      contentType: "image/png",
      byteCount: 4
    )
    try sourceDatabase.upsertMediaAssets([mediaAsset])
    let sourceMediaURL = RSSReaderStore.mediaCacheDirectoryURL(for: sourceRSSURL)
      .appendingPathComponent(mediaRelativePath)
    try FileManager.default.createDirectory(
      at: sourceMediaURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: sourceMediaURL)
    let profile = SiteProfile.defaultProfile
    let sourceSnapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let archiveURL = sourceRootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()

    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    let created = try withExtendedLifetime(sourceDatabase) {
      try service.createBackup(
        at: archiveURL,
        snapshot: sourceSnapshot,
        knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: sourceRSSURL,
        applicationVersion: "test"
      )
    }

    XCTAssertEqual(created.formatVersion, 2)
    let inspected = try service.inspectSelectiveRestore(at: archiveURL).backupPreview
    XCTAssertEqual(inspected.knowledgeDocumentCount, 0)
    XCTAssertEqual(inspected.rssFeedCount, 1)
    XCTAssertEqual(inspected.rssArticleCount, 1)
    let rssComponent = try XCTUnwrap(
      created.components.first { $0.component == .rssReader }
    )
    XCTAssertEqual(rssComponent.fileCount, 2)
    XCTAssertGreaterThan(rssComponent.byteCount, 0)
    let archivedRSSURL = archiveURL.appendingPathComponent(
      WorkspaceBackupService.rssDatabaseRelativePath
    )
    XCTAssertTrue(FileManager.default.fileExists(atPath: archivedRSSURL.path))
    let archivedMediaURL = archiveURL.appendingPathComponent(
      "\(WorkspaceBackupService.rssMediaRelativePrefix)/\(mediaRelativePath)"
    )
    XCTAssertEqual(try Data(contentsOf: archivedMediaURL), Data([0x89, 0x50, 0x4E, 0x47]))
    let archivedRSS = try RSSReaderBackupService().inspectBackup(at: archivedRSSURL)
    XCTAssertEqual(archivedRSS.feedCount, 1)
    XCTAssertEqual(archivedRSS.articleCount, 1)
    XCTAssertEqual(archivedRSS.highlightCount, 1)
    XCTAssertEqual(archivedRSS.indexedArticleCount, 1)
    XCTAssertEqual(try service.inspectBackup(at: archiveURL), created)

    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    _ = try WorkbenchPersistence(fileURL: targetPersistenceURL).save(sourceSnapshot)
    let targetRSSURL =
      targetRootURL
      .appendingPathComponent("RSSReader", isDirectory: true)
      .appendingPathComponent("reader.sqlite")
    try writePopulatedRSSDatabase(
      at: targetRSSURL,
      feedTitle: "恢复前的 RSS",
      articleID: "old-rss-article"
    )
    let targetKnowledgeURL = targetRootURL.appendingPathComponent(
      "KnowledgeLibrary",
      isDirectory: true
    )
    let targetAttachmentURL = targetRootURL.appendingPathComponent(
      "ManagedAttachments",
      isDirectory: true
    )

    _ = try service.stageRestore(
      from: archiveURL,
      persistenceFileURL: targetPersistenceURL
    )
    let outcome = WorkspaceBackupService.applyPendingRestoreIfNeeded(
      persistenceFileURL: targetPersistenceURL,
      knowledgeRootURL: targetKnowledgeURL,
      rssDatabaseURL: targetRSSURL,
      attachmentRootURL: targetAttachmentURL
    )

    guard case .restored(let result) = outcome else {
      return XCTFail("workspace v2 restore did not complete: \(outcome)")
    }
    XCTAssertEqual(result.restoredPreview.formatVersion, 2)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: result.recoveryURL
          .appendingPathComponent("RSSReader/reader.sqlite")
          .path
      )
    )
    let restoredRSS = try RSSReaderBackupService().inspectBackup(at: targetRSSURL)
    XCTAssertEqual(restoredRSS, archivedRSS)
    let restoredDatabase = try RSSReaderDatabase(fileURL: targetRSSURL)
    XCTAssertEqual(try restoredDatabase.feeds().map(\.title), ["需要恢复的 RSS"])
    XCTAssertEqual(try restoredDatabase.articles().map(\.id), ["source-rss-article"])
    XCTAssertEqual(try restoredDatabase.highlights().map(\.note), ["RSS 备份恢复测试"])
    let restoredMediaURL = RSSReaderStore.mediaCacheDirectoryURL(for: targetRSSURL)
      .appendingPathComponent(mediaRelativePath)
    XCTAssertEqual(try Data(contentsOf: restoredMediaURL), Data([0x89, 0x50, 0x4E, 0x47]))
  }

  func testV3BackupRestoresOperationHistoryWithoutMixingTargetLedger() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupOperationHistoryV3"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceRootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetRootURL, withIntermediateDirectories: true)

    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let sourceRecord = WorkbenchOperationEventRecord(
      id: UUID(),
      kind: .knowledgeImport,
      outcome: .succeeded,
      occurredAt: Date(timeIntervalSince1970: 2_000)
    )
    let sourceHistory = WorkbenchOperationLedgerDocument(
      retentionPolicy: .forever,
      records: [sourceRecord]
    )
    let archiveURL = sourceRootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()

    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    let created = try service.createBackup(
      at: archiveURL,
      snapshot: snapshot,
      operationHistoryDocument: sourceHistory,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    XCTAssertEqual(created.formatVersion, 3)
    XCTAssertEqual(
      created.components.first { $0.component == .operationHistory }?.fileCount,
      1
    )
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: archiveURL.appendingPathComponent(
          WorkspaceBackupService.operationHistoryRelativePath
        ).path
      )
    )

    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let targetPersistence = WorkbenchPersistence(fileURL: targetPersistenceURL)
    _ = try targetPersistence.save(snapshot)
    let targetLedger = WorkbenchOperationLedgerPersistence(
      fileURL: targetPersistence.operationLedgerURL
    )
    let targetRecord = WorkbenchOperationEventRecord(
      id: UUID(),
      kind: .siteImport,
      outcome: .failed,
      occurredAt: Date(timeIntervalSince1970: 3_000)
    )
    try targetLedger.save(
      WorkbenchOperationLedgerDocument(retentionPolicy: .forever, records: [targetRecord])
    )

    _ = try service.stageRestore(
      from: archiveURL,
      persistenceFileURL: targetPersistenceURL
    )
    let outcome = WorkspaceBackupService.applyPendingRestoreIfNeeded(
      persistenceFileURL: targetPersistenceURL,
      knowledgeRootURL: targetRootURL.appendingPathComponent("KnowledgeLibrary"),
      attachmentRootURL: targetRootURL.appendingPathComponent("ManagedAttachments")
    )

    guard case .restored(let result) = outcome else {
      return XCTFail("workspace v3 restore did not complete: \(outcome)")
    }
    let restoredHistory = try targetLedger.loadWithRecovery().document
    XCTAssertEqual(restoredHistory.records.map(\.id), [sourceRecord.id])
    XCTAssertFalse(restoredHistory.records.contains { $0.id == targetRecord.id })
    XCTAssertEqual(
      try Data(contentsOf: targetLedger.fileURL),
      try Data(contentsOf: targetLedger.lastKnownGoodURL)
    )
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: result.recoveryURL.appendingPathComponent("operation-log.json").path
      )
    )
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: result.recoveryURL.appendingPathComponent(
          "operation-log-last-known-good.json"
        ).path
      )
    )
  }

  func testV1RestoreDoesNotTouchExistingRSSDatabase() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceBackupRSSV1"
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceRootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetRootURL, withIntermediateDirectories: true)

    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let archiveURL = sourceRootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    let created = try service.createBackup(
      at: archiveURL,
      snapshot: snapshot,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    XCTAssertEqual(created.formatVersion, WorkspaceBackupManifest.minimumSupportedFormatVersion)
    XCTAssertFalse(created.components.contains { $0.component == .rssReader })
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath:
          archiveURL
          .appendingPathComponent(WorkspaceBackupService.rssDatabaseRelativePath)
          .path
      )
    )
    XCTAssertEqual(try service.inspectBackup(at: archiveURL), created)

    let targetPersistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let targetPersistence = WorkbenchPersistence(fileURL: targetPersistenceURL)
    _ = try targetPersistence.save(snapshot)
    let targetLedger = WorkbenchOperationLedgerPersistence(
      fileURL: targetPersistence.operationLedgerURL
    )
    let preservedLedgerRecord = WorkbenchOperationEventRecord(
      kind: .siteImport, outcome: .succeeded
    )
    try targetLedger.save(
      WorkbenchOperationLedgerDocument(retentionPolicy: .forever, records: [preservedLedgerRecord])
    )
    let targetRSSURL =
      targetRootURL
      .appendingPathComponent("RSSReader", isDirectory: true)
      .appendingPathComponent("reader.sqlite")
    try writePopulatedRSSDatabase(
      at: targetRSSURL,
      feedTitle: "必须保留的 RSS",
      articleID: "preserved-rss-article"
    )
    let targetKnowledgeURL = targetRootURL.appendingPathComponent(
      "KnowledgeLibrary",
      isDirectory: true
    )
    let targetAttachmentURL = targetRootURL.appendingPathComponent(
      "ManagedAttachments",
      isDirectory: true
    )

    _ = try service.stageRestore(
      from: archiveURL,
      persistenceFileURL: targetPersistenceURL
    )
    let outcome = WorkspaceBackupService.applyPendingRestoreIfNeeded(
      persistenceFileURL: targetPersistenceURL,
      knowledgeRootURL: targetKnowledgeURL,
      rssDatabaseURL: targetRSSURL,
      attachmentRootURL: targetAttachmentURL
    )

    guard case .restored(let result) = outcome else {
      return XCTFail("workspace v1 restore did not complete: \(outcome)")
    }
    XCTAssertEqual(result.restoredPreview.formatVersion, 1)
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: result.recoveryURL.appendingPathComponent("RSSReader").path
      )
    )
    let preservedDatabase = try RSSReaderDatabase(fileURL: targetRSSURL)
    XCTAssertEqual(try preservedDatabase.feeds().map(\.title), ["必须保留的 RSS"])
    XCTAssertEqual(try preservedDatabase.articles().map(\.id), ["preserved-rss-article"])
    XCTAssertEqual(try preservedDatabase.highlights().map(\.note), ["RSS 备份恢复测试"])
    XCTAssertEqual(
      try targetLedger.loadWithRecovery().document.records.map(\.id),
      [preservedLedgerRecord.id])
    XCTAssertTrue(FileManager.default.fileExists(atPath: targetLedger.fileURL.path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: result.recoveryURL.appendingPathComponent("operation-log.json").path
      ))
  }

  func testInterruptedRestoreIsRolledBackIdempotentlyOnNextStartup() throws {
    let fixture = try makeRestoreTransactionFixture(prefix: "WorkspaceBackupInterrupted")
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let service = WorkspaceBackupService { checkpoint in
      guard checkpoint == .existingDataMoved else { return }
      throw WorkspaceRestoreProcessInterruption()
    }

    XCTAssertThrowsError(
      try service.applyPendingRestore(
        persistenceFileURL: fixture.persistenceURL,
        knowledgeRootURL: fixture.knowledgeURL,
        rssDatabaseURL: fixture.rssURL,
        attachmentRootURL: fixture.attachmentURL,
        currentApplicationVersion: "test"
      )
    ) { error in
      XCTAssertTrue(error is WorkspaceRestoreProcessInterruption)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalURL.path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: fixture.targetRootURL
          .appendingPathComponent(WorkspaceBackupService.restoreTransactionFileName)
          .path
      )
    )

    let recovery = WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
      persistenceFileURL: fixture.persistenceURL,
      knowledgeRootURL: fixture.knowledgeURL,
      rssDatabaseURL: fixture.rssURL,
      attachmentRootURL: fixture.attachmentURL
    )
    XCTAssertEqual(recovery, .rolledBack)
    try assertOriginalRestoreFixtureWasRecovered(fixture)
    XCTAssertEqual(
      WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
        persistenceFileURL: fixture.persistenceURL,
        knowledgeRootURL: fixture.knowledgeURL,
        rssDatabaseURL: fixture.rssURL,
        attachmentRootURL: fixture.attachmentURL
      ),
      .none
    )
  }

  func testRestoreFailureRollsDraftRecoveryJournalBackByteForByte() throws {
    let fixture = try makeRestoreTransactionFixture(prefix: "WorkspaceBackupRollback")
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let service = WorkspaceBackupService { checkpoint in
      guard checkpoint == .existingDataMoved else { return }
      throw InjectedRestoreFailure.expected
    }

    XCTAssertThrowsError(
      try service.applyPendingRestore(
        persistenceFileURL: fixture.persistenceURL,
        knowledgeRootURL: fixture.knowledgeURL,
        rssDatabaseURL: fixture.rssURL,
        attachmentRootURL: fixture.attachmentURL,
        currentApplicationVersion: "test"
      )
    ) { error in
      guard case WorkspaceBackupError.restoreFailed = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
    try assertOriginalRestoreFixtureWasRecovered(fixture)
    XCTAssertEqual(
      WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
        persistenceFileURL: fixture.persistenceURL,
        knowledgeRootURL: fixture.knowledgeURL,
        rssDatabaseURL: fixture.rssURL,
        attachmentRootURL: fixture.attachmentURL
      ),
      .none
    )
  }

  func testInterruptedAfterNewDataInstallStillRollsBackToOriginalWorkspace() throws {
    let fixture = try makeRestoreTransactionFixture(
      prefix: "WorkspaceBackupInterruptedAfterInstall"
    )
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    try KnowledgeNoteCloudRestoreBoundary.markRestoredLibrary(at: fixture.knowledgeURL)
    let previousRestoreID = try KnowledgeNoteCloudRestoreBoundary.restoreID(
      at: fixture.knowledgeURL)
    let service = WorkspaceBackupService { checkpoint in
      guard checkpoint == .newDataInstalled else { return }
      throw WorkspaceRestoreProcessInterruption()
    }

    XCTAssertThrowsError(
      try service.applyPendingRestore(
        persistenceFileURL: fixture.persistenceURL,
        knowledgeRootURL: fixture.knowledgeURL,
        rssDatabaseURL: fixture.rssURL,
        attachmentRootURL: fixture.attachmentURL,
        currentApplicationVersion: "test"
      )
    ) { error in
      XCTAssertTrue(error is WorkspaceRestoreProcessInterruption)
    }
    let installedSnapshot = try XCTUnwrap(
      WorkbenchPersistence(fileURL: fixture.persistenceURL).load()
    )
    XCTAssertEqual(installedSnapshot.drafts.first?.title, "transaction-restored")
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalURL.path))
    let installedRestoreID = try KnowledgeNoteCloudRestoreBoundary.restoreID(
      at: fixture.knowledgeURL)
    XCTAssertNotNil(installedRestoreID)
    XCTAssertNotEqual(installedRestoreID, previousRestoreID)

    XCTAssertEqual(
      WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
        persistenceFileURL: fixture.persistenceURL,
        knowledgeRootURL: fixture.knowledgeURL,
        rssDatabaseURL: fixture.rssURL,
        attachmentRootURL: fixture.attachmentURL
      ),
      .rolledBack
    )
    try assertOriginalRestoreFixtureWasRecovered(fixture)
    XCTAssertEqual(
      try KnowledgeNoteCloudRestoreBoundary.restoreID(at: fixture.knowledgeURL), previousRestoreID)
  }

  private func populatedRSSDatabase(
    at fileURL: URL,
    feedTitle: String,
    articleID: String
  ) throws -> RSSReaderDatabase {
    let database = try RSSReaderDatabase(fileURL: fileURL)
    let feed = RSSFeed(
      title: feedTitle,
      url: try XCTUnwrap(URL(string: "https://example.com/\(articleID).xml"))
    )
    let article = RSSArticle(
      id: articleID,
      feedID: feed.id,
      title: "RSS 备份文章",
      summaryHTML: "RSS 备份摘要",
      contentHTML: "RSS 备份正文",
      tags: ["资料库"]
    )
    try database.upsertFeed(feed)
    try database.upsertArticles([article])
    try database.saveHighlight(
      RSSArticleHighlight(
        articleID: article.id,
        text: "RSS 备份正文",
        note: "RSS 备份恢复测试",
        tags: ["资料库"]
      )
    )
    return database
  }

  private func writePopulatedRSSDatabase(
    at fileURL: URL,
    feedTitle: String,
    articleID: String
  ) throws {
    _ = try populatedRSSDatabase(
      at: fileURL,
      feedTitle: feedTitle,
      articleID: articleID
    )
  }

  func testPrepareArticleRestorePreservesSelectedContentAndCreatesIndependentAttachmentCopy()
    throws
  {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "WorkspaceArticleRestore")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceAttachmentURL = rootURL.appendingPathComponent("source.png")
    let attachmentBytes = Data("independent attachment bytes".utf8)
    try attachmentBytes.write(to: sourceAttachmentURL)

    let sourceProfile = SiteProfile.defaultProfile
    let targetProfileID = UUID()
    let coveredAttachment = DraftAttachment(
      originalFilename: "source.png",
      relativePublishPath: "/images/source.png",
      repositoryPath: "static/images/source.png",
      altText: "保留替代文本",
      caption: "保留说明",
      byteSize: Int64(attachmentBytes.count),
      sourceFilePath: sourceAttachmentURL.path,
      repositorySHA: "source-sha",
      remoteObjectKey: "remote/key",
      remoteURL: "https://example.invalid/source.png",
      remoteETag: "remote-etag"
    )
    let unresolvedAttachment = DraftAttachment(
      originalFilename: "missing.pdf",
      relativePublishPath: "/files/missing.pdf",
      repositoryPath: "static/files/missing.pdf",
      altText: "仍显示附件元数据",
      caption: "源文件缺失",
      byteSize: 42,
      sourceFilePath: nil,
      repositorySHA: "missing-sha",
      remoteObjectKey: "remote/missing",
      remoteURL: "https://example.invalid/missing.pdf",
      remoteETag: "missing-etag"
    )
    let sourceDraft = ArticleDraft(
      siteProfileID: sourceProfile.id,
      title: "仅恢复这一篇",
      date: Date(timeIntervalSince1970: 1_700_000_000),
      slug: "selected-article",
      tags: ["tag"],
      categories: ["category"],
      authors: ["author"],
      aliases: ["old-route"],
      pendingSlugRedirectPaths: ["/old-route/"],
      permalink: "/forced-route/",
      draft: false,
      visibility: .private,
      summary: "保留摘要",
      coverAttachmentID: coveredAttachment.id,
      bodyMarkdown: "![本地路径](/images/source.png)\n\n正文保持不变。",
      targetWordCount: 1800,
      attachments: [coveredAttachment, unresolvedAttachment],
      status: .published,
      repositoryPath: "content/selected-article.md",
      repositorySHA: "published-sha",
      repositoryImportFingerprint: "import-fingerprint",
      softwareGuideID: "guide-id",
      softwareGuideTemplateVersion: 7
    )
    let unselectedDraft = ArticleDraft(
      siteProfileID: sourceProfile.id,
      title: "不应恢复",
      bodyMarkdown: "Unselected"
    )
    let archiveURL = try createArticleRestoreBackup(
      at: rootURL.appendingPathComponent("source.psworkspacebackup"),
      profile: sourceProfile,
      drafts: [sourceDraft, unselectedDraft],
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
    )
    try FileManager.default.removeItem(at: sourceAttachmentURL)

    let service = WorkspaceBackupService()
    let preview = try service.inspectArticlesForRestore(at: archiveURL)
    XCTAssertEqual(preview.articles.map(\.id), [sourceDraft.id, unselectedDraft.id])
    XCTAssertEqual(preview.articles.first?.unresolvedAttachmentCount, 1)

    let attachmentRootURL = rootURL.appendingPathComponent("ManagedAttachments", isDirectory: true)
    let prepared = try service.prepareArticleRestore(
      preview: preview,
      selectedDraftIDs: [sourceDraft.id],
      editingProfileID: targetProfileID,
      attachmentRootURL: attachmentRootURL
    )
    defer {
      try? FileManager.default.removeItem(at: prepared.stagingURL)
      try? FileManager.default.removeItem(at: prepared.destinationURL)
    }
    XCTAssertEqual(prepared.drafts.count, 1)
    let restored = try XCTUnwrap(prepared.drafts.first)
    XCTAssertNotEqual(restored.id, sourceDraft.id)
    XCTAssertEqual(restored.siteProfileID, targetProfileID)
    XCTAssertEqual(restored.scope, .general)
    XCTAssertEqual(restored.status, .draft)
    XCTAssertTrue(restored.draft)
    XCTAssertEqual(restored.title, sourceDraft.title)
    XCTAssertEqual(restored.bodyMarkdown, sourceDraft.bodyMarkdown)
    XCTAssertEqual(restored.targetWordCount, sourceDraft.targetWordCount)
    XCTAssertEqual(restored.visibility, .private)
    XCTAssertEqual(restored.summary, sourceDraft.summary)
    XCTAssertEqual(restored.aliases, [])
    XCTAssertNil(restored.permalink)
    XCTAssertNil(restored.repositoryPath)
    XCTAssertNil(restored.repositorySHA)
    XCTAssertNil(restored.repositoryImportFingerprint)
    XCTAssertNil(restored.repositoryBinding)
    XCTAssertNil(restored.softwareGuideID)
    XCTAssertNil(restored.softwareGuideTemplateVersion)

    let restoredCovered = try XCTUnwrap(restored.attachments.first)
    let restoredUnresolved = try XCTUnwrap(restored.attachments.last)
    XCTAssertNotEqual(restoredCovered.id, coveredAttachment.id)
    XCTAssertEqual(restored.coverAttachmentID, restoredCovered.id)
    XCTAssertEqual(restoredCovered.relativePublishPath, coveredAttachment.relativePublishPath)
    XCTAssertEqual(restoredCovered.repositoryPath, coveredAttachment.repositoryPath)
    XCTAssertEqual(restoredCovered.altText, coveredAttachment.altText)
    XCTAssertEqual(restoredCovered.caption, coveredAttachment.caption)
    XCTAssertNil(restoredCovered.repositorySHA)
    XCTAssertNil(restoredCovered.remoteObjectKey)
    XCTAssertNil(restoredCovered.remoteURL)
    XCTAssertNil(restoredCovered.remoteETag)
    XCTAssertNil(restoredUnresolved.sourceFilePath)
    XCTAssertEqual(restoredUnresolved.altText, unresolvedAttachment.altText)
    XCTAssertEqual(restoredUnresolved.caption, unresolvedAttachment.caption)
    XCTAssertNil(restoredUnresolved.repositorySHA)
    XCTAssertNil(restoredUnresolved.remoteObjectKey)
    XCTAssertNil(restoredUnresolved.remoteURL)
    XCTAssertNil(restoredUnresolved.remoteETag)

    try FileManager.default.createDirectory(
      at: attachmentRootURL, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: prepared.stagingURL, to: prepared.destinationURL)
    let copiedURL = URL(fileURLWithPath: try XCTUnwrap(restoredCovered.sourceFilePath))
    XCTAssertTrue(copiedURL.path.hasPrefix(prepared.destinationURL.path))
    XCTAssertEqual(try Data(contentsOf: copiedURL), attachmentBytes)
  }

  func testPrepareArticleRestoreSharesOneCopiedFileForRepeatedArchiveAttachment() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceArticleRestoreShared")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceAttachmentURL = rootURL.appendingPathComponent("shared.mov")
    let attachmentBytes = Data("shared attachment".utf8)
    try attachmentBytes.write(to: sourceAttachmentURL)
    let profile = SiteProfile.defaultProfile
    let first = ArticleDraft(
      siteProfileID: profile.id,
      title: "第一篇",
      attachments: [
        DraftAttachment(
          originalFilename: "shared.mov",
          relativePublishPath: "/video/shared.mov",
          repositoryPath: "static/video/shared.mov",
          sourceFilePath: sourceAttachmentURL.path
        )
      ]
    )
    let second = ArticleDraft(
      siteProfileID: profile.id,
      title: "第二篇",
      attachments: [
        DraftAttachment(
          originalFilename: "shared.mov",
          relativePublishPath: "/video/shared.mov",
          repositoryPath: "static/video/shared.mov",
          sourceFilePath: sourceAttachmentURL.path
        )
      ]
    )
    let archiveURL = try createArticleRestoreBackup(
      at: rootURL.appendingPathComponent("source.psworkspacebackup"),
      profile: profile,
      drafts: [first, second],
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
    )
    let service = WorkspaceBackupService()
    let prepared = try service.prepareArticleRestore(
      preview: try service.inspectArticlesForRestore(at: archiveURL),
      selectedDraftIDs: [first.id, second.id],
      editingProfileID: UUID(),
      attachmentRootURL: rootURL.appendingPathComponent("ManagedAttachments")
    )
    defer {
      try? FileManager.default.removeItem(at: prepared.stagingURL)
      try? FileManager.default.removeItem(at: prepared.destinationURL)
    }

    let firstAttachment = try XCTUnwrap(prepared.drafts.first?.attachments.first)
    let secondAttachment = try XCTUnwrap(prepared.drafts.last?.attachments.first)
    XCTAssertNotEqual(firstAttachment.id, secondAttachment.id)
    XCTAssertEqual(firstAttachment.sourceFilePath, secondAttachment.sourceFilePath)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: prepared.stagingURL.path).count,
      1
    )
    try FileManager.default.createDirectory(
      at: prepared.destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: prepared.stagingURL, to: prepared.destinationURL)
    let destinationURL = URL(fileURLWithPath: try XCTUnwrap(firstAttachment.sourceFilePath))
    XCTAssertEqual(try Data(contentsOf: destinationURL), attachmentBytes)
  }

  func testPrepareArticleRestoreKeepsGeneralDraftLibraryFolder() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceArticleRestoreGeneralFolder")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let profile = SiteProfile.defaultProfile
    let source = ArticleDraft(
      siteProfileID: profile.id,
      scope: .general,
      generalDraftFolderName: "Research",
      title: "Foldered general draft"
    )
    let archiveURL = try createArticleRestoreBackup(
      at: rootURL.appendingPathComponent("source.psworkspacebackup"),
      profile: profile,
      drafts: [source],
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
    )
    let service = WorkspaceBackupService()
    let prepared = try service.prepareArticleRestore(
      preview: try service.inspectArticlesForRestore(at: archiveURL),
      selectedDraftIDs: [source.id],
      editingProfileID: UUID(),
      attachmentRootURL: rootURL.appendingPathComponent("ManagedAttachments")
    )
    defer {
      try? FileManager.default.removeItem(at: prepared.stagingURL)
      try? FileManager.default.removeItem(at: prepared.destinationURL)
    }

    XCTAssertEqual(prepared.drafts.first?.generalDraftFolderName, "Research")
    XCTAssertNil(prepared.drafts.first?.repositoryPath)
  }

  func testPrepareArticleRestoreRejectsEmptyUnknownAndChangedSelections() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceArticleRestoreSelection")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "可选文章")
    let archiveURL = try createArticleRestoreBackup(
      at: rootURL.appendingPathComponent("source.psworkspacebackup"),
      profile: profile,
      drafts: [draft],
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
    )
    let service = WorkspaceBackupService()
    let preview = try service.inspectArticlesForRestore(at: archiveURL)
    let attachmentRootURL = rootURL.appendingPathComponent("ManagedAttachments")

    assertArticleRestoreError(.invalidSelection) {
      _ = try service.prepareArticleRestore(
        preview: preview,
        selectedDraftIDs: [],
        editingProfileID: UUID(),
        attachmentRootURL: attachmentRootURL
      )
    }
    assertArticleRestoreError(.invalidSelection) {
      _ = try service.prepareArticleRestore(
        preview: preview,
        selectedDraftIDs: [UUID()],
        editingProfileID: UUID(),
        attachmentRootURL: attachmentRootURL
      )
    }

    let manifestURL = archiveURL.appendingPathComponent(WorkspaceBackupService.manifestFileName)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var manifest = try decoder.decode(
      WorkspaceBackupManifest.self, from: Data(contentsOf: manifestURL))
    manifest.createdAt = manifest.createdAt.addingTimeInterval(1)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    assertArticleRestoreError(.backupChanged) {
      _ = try service.prepareArticleRestore(
        preview: preview,
        selectedDraftIDs: [draft.id],
        editingProfileID: UUID(),
        attachmentRootURL: attachmentRootURL
      )
    }
  }

  func testPrepareArticleRestoreRejectsTamperedAttachmentArchive() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceArticleRestoreTamper")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceAttachmentURL = rootURL.appendingPathComponent("source.bin")
    try Data("original".utf8).write(to: sourceAttachmentURL)
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "校验附件",
      attachments: [
        DraftAttachment(
          originalFilename: "source.bin",
          relativePublishPath: "/files/source.bin",
          repositoryPath: "static/files/source.bin",
          sourceFilePath: sourceAttachmentURL.path
        )
      ]
    )
    let archiveURL = try createArticleRestoreBackup(
      at: rootURL.appendingPathComponent("source.psworkspacebackup"),
      profile: profile,
      drafts: [draft],
      knowledgeRootURL: rootURL.appendingPathComponent("KnowledgeLibrary")
    )
    let service = WorkspaceBackupService()
    let preview = try service.inspectArticlesForRestore(at: archiveURL)
    let manifest = try decodedWorkspaceBackupManifest(at: archiveURL)
    let attachmentPath = try XCTUnwrap(
      manifest.files.first {
        $0.component == .draftAttachments
      }?.relativePath)
    try Data("tampered".utf8).write(to: archiveURL.appendingPathComponent(attachmentPath))

    XCTAssertThrowsError(
      try service.prepareArticleRestore(
        preview: preview,
        selectedDraftIDs: [draft.id],
        editingProfileID: UUID(),
        attachmentRootURL: rootURL.appendingPathComponent("ManagedAttachments")
      )
    ) { error in
      guard case WorkspaceBackupError.checksumMismatch = error else {
        return XCTFail("unexpected error: \(error)")
      }
    }
  }

  func testCancelledArticleRestoreRemovesStagingWithoutChangingBackup() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "ArticleRestoreCancellation")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("large.bin")
    try Data(repeating: 42, count: 2 * 1_024 * 1_024).write(to: source)
    let snapshot = makeCancellationSnapshot(sourceURL: source)
    let archive = root.appendingPathComponent("backup.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: root.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: archive, snapshot: snapshot,
      knowledgeRootURL: root.appendingPathComponent("KnowledgeLibrary"), applicationVersion: "test"
    )
    let preview = try service.inspectArticlesForRestore(at: archive)
    let gate = WorkspaceBackupCopyGate()
    let cancellableService = WorkspaceBackupService(
      fileManager: .default, restoreMutationHook: { _ in },
      fileCopyProgressHook: { _, _ in
        gate.signalCopyStarted()
        gate.waitUntilCancellationIsForwarded()
      }
    )
    let worker = Task.detached {
      try cancellableService.prepareArticleRestore(
        preview: preview, selectedDraftIDs: Set(preview.articles.map(\.id)),
        editingProfileID: UUID(),
        attachmentRootURL: root.appendingPathComponent("ManagedAttachments")
      )
    }
    XCTAssertTrue(gate.waitForCopyStart(timeout: 5))
    worker.cancel()
    gate.allowCancellationToProceed()
    switch await worker.result {
    case .success: XCTFail("cancelled preparation unexpectedly succeeded")
    case .failure(let error): XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(try temporaryEntries(in: root, prefix: ".article-restore-"), [])
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("ManagedAttachments").path)
    )
    XCTAssertEqual(try service.inspectArticlesForRestore(at: archive).manifest, preview.manifest)
  }

  func testBackupCopyRejectsGrowingSourceAndRemovesPartialDestination() throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "BackupGrowingSource")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.bin")
    let destination = root.appendingPathComponent("copy.bin")
    try Data(repeating: 1, count: 1_048_576).write(to: source)
    let service = WorkspaceBackupService(
      fileManager: .default, restoreMutationHook: { _ in },
      fileCopyProgressHook: { _, _ in
        let handle = try? FileHandle(forWritingTo: source)
        defer { try? handle?.close() }
        _ = try? handle?.seekToEnd()
        try? handle?.write(contentsOf: Data([2]))
      }
    )
    XCTAssertThrowsError(
      try service.copyRegularFile(
        from: source, to: destination, relativePath: "attachments/source.bin",
        component: .draftAttachments
      ))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
  }

  private func initializeEmptyKnowledgeSource(at rootURL: URL) throws {
    _ = try KnowledgeDatabase(fileURL: rootURL.appendingPathComponent("library.sqlite"))
  }

  private func createArticleRestoreBackup(
    at archiveURL: URL,
    profile: SiteProfile,
    drafts: [ArticleDraft],
    knowledgeRootURL: URL
  ) throws -> URL {
    try initializeEmptyKnowledgeSource(at: knowledgeRootURL)
    _ = try WorkspaceBackupService().createBackup(
      at: archiveURL,
      snapshot: WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: drafts,
        releaseRecords: []
      ),
      knowledgeRootURL: knowledgeRootURL,
      applicationVersion: "test"
    )
    return archiveURL
  }

  private func decodedWorkspaceBackupManifest(at archiveURL: URL) throws -> WorkspaceBackupManifest
  {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(
      WorkspaceBackupManifest.self,
      from: Data(
        contentsOf: archiveURL.appendingPathComponent(WorkspaceBackupService.manifestFileName))
    )
  }

  private func assertArticleRestoreError(
    _ expected: WorkspaceBackupArticleRestoreError,
    operation: () throws -> Void
  ) {
    XCTAssertThrowsError(try operation()) { error in
      guard let actual = error as? WorkspaceBackupArticleRestoreError else {
        return XCTFail("unexpected error: \(error)")
      }
      switch (expected, actual) {
      case (.invalidSelection, .invalidSelection),
        (.backupChanged, .backupChanged),
        (.unavailable, .unavailable),
        (.persistenceFailed, .persistenceFailed):
        break
      default:
        XCTFail("unexpected article restore error: \(actual)")
      }
    }
  }

  private func makeRestoreTransactionFixture(
    prefix: String
  ) throws -> RestoreTransactionFixture {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: prefix)
    let sourceRootURL = rootURL.appendingPathComponent("Source", isDirectory: true)
    let targetRootURL = rootURL.appendingPathComponent("Target", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceRootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: targetRootURL, withIntermediateDirectories: true)

    let profile = SiteProfile.defaultProfile
    var restoredDraft = ArticleDraft.empty(profile: profile)
    restoredDraft.title = "transaction-restored"
    let restoredSnapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [restoredDraft],
      releaseRecords: []
    )
    let backupURL = sourceRootURL.appendingPathComponent("workspace.psworkspacebackup")
    let service = WorkspaceBackupService()
    try initializeEmptyKnowledgeSource(at: sourceRootURL.appendingPathComponent("KnowledgeLibrary"))
    _ = try service.createBackup(
      at: backupURL,
      snapshot: restoredSnapshot,
      knowledgeRootURL: sourceRootURL.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test"
    )

    var originalDraft = ArticleDraft.empty(profile: profile)
    originalDraft.title = "transaction-original"
    let originalSnapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [originalDraft],
      releaseRecords: []
    )
    let persistenceURL = targetRootURL.appendingPathComponent("workbench.json")
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    _ = try persistence.save(originalSnapshot)
    let journalData = Data("original-draft-recovery-journal".utf8)
    try journalData.write(to: persistence.draftRecoveryJournalURL)
    let operationLedger = WorkbenchOperationLedgerPersistence(
      fileURL: persistence.operationLedgerURL
    )
    try operationLedger.save(
      WorkbenchOperationLedgerDocument(
        retentionPolicy: .forever,
        records: [
          WorkbenchOperationEventRecord(kind: .siteImport, outcome: .succeeded)
        ]
      )
    )
    let operationLedgerData = try Data(contentsOf: operationLedger.fileURL)
    let operationLedgerLastKnownGoodData = try Data(contentsOf: operationLedger.lastKnownGoodURL)

    let knowledgeURL = targetRootURL.appendingPathComponent(
      "KnowledgeLibrary",
      isDirectory: true
    )
    _ = try KnowledgeDatabase(fileURL: knowledgeURL.appendingPathComponent("library.sqlite"))
    let attachmentURL = targetRootURL.appendingPathComponent(
      "ManagedAttachments",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: attachmentURL, withIntermediateDirectories: true)
    let attachmentData = Data("original-managed-attachment".utf8)
    try attachmentData.write(to: attachmentURL.appendingPathComponent("original.txt"))

    _ = try service.stageRestore(
      from: backupURL,
      persistenceFileURL: persistenceURL,
      currentApplicationVersion: "test"
    )
    return RestoreTransactionFixture(
      rootURL: rootURL,
      targetRootURL: targetRootURL,
      persistenceURL: persistenceURL,
      knowledgeURL: knowledgeURL,
      rssURL: targetRootURL.appendingPathComponent("RSSReader/reader.sqlite"),
      attachmentURL: attachmentURL,
      journalURL: persistence.draftRecoveryJournalURL,
      journalData: journalData,
      operationLedgerURL: operationLedger.fileURL,
      operationLedgerData: operationLedgerData,
      operationLedgerLastKnownGoodURL: operationLedger.lastKnownGoodURL,
      operationLedgerLastKnownGoodData: operationLedgerLastKnownGoodData,
      attachmentData: attachmentData
    )
  }

  private func assertOriginalRestoreFixtureWasRecovered(
    _ fixture: RestoreTransactionFixture
  ) throws {
    let snapshot = try XCTUnwrap(WorkbenchPersistence(fileURL: fixture.persistenceURL).load())
    XCTAssertEqual(snapshot.drafts.first?.title, "transaction-original")
    XCTAssertEqual(try Data(contentsOf: fixture.journalURL), fixture.journalData)
    XCTAssertEqual(
      try Data(contentsOf: fixture.operationLedgerURL),
      fixture.operationLedgerData
    )
    XCTAssertEqual(
      try Data(contentsOf: fixture.operationLedgerLastKnownGoodURL),
      fixture.operationLedgerLastKnownGoodData
    )
    XCTAssertEqual(
      try Data(contentsOf: fixture.attachmentURL.appendingPathComponent("original.txt")),
      fixture.attachmentData
    )
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: WorkspaceBackupService.pendingRestoreURL(for: fixture.persistenceURL).path
      )
    )
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: fixture.targetRootURL
          .appendingPathComponent(WorkspaceBackupService.restoreTransactionFileName)
          .path
      )
    )
  }

  private func makeCancellationSnapshot(sourceURL: URL) -> WorkbenchSnapshot {
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.attachments = [
      DraftAttachment(
        originalFilename: sourceURL.lastPathComponent,
        relativePublishPath: "/images/source-image.png",
        repositoryPath: "static/images/source-image.png",
        sourceFilePath: sourceURL.path
      )
    ]
    return WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [draft],
      releaseRecords: []
    )
  }

  private func temporaryEntries(in directoryURL: URL, prefix: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
      .filter { $0.hasPrefix(prefix) }
  }
}

private final class WorkspaceBackupCopyGate: Sendable {
  private let copyStarted = DispatchSemaphore(value: 0)
  private let cancellationForwarded = DispatchSemaphore(value: 0)

  func signalCopyStarted() {
    copyStarted.signal()
  }

  func waitForCopyStart(timeout: TimeInterval) -> Bool {
    copyStarted.wait(timeout: .now() + timeout) == .success
  }

  func waitUntilCancellationIsForwarded() {
    cancellationForwarded.wait()
  }

  func allowCancellationToProceed() {
    cancellationForwarded.signal()
  }
}

private final class WorkspaceBackupCommitGate: Sendable {
  private let committed = DispatchSemaphore(value: 0)
  private let release = DispatchSemaphore(value: 0)

  func signalCommitted() { committed.signal() }
  func waitForCommit(timeout: TimeInterval) -> Bool {
    committed.wait(timeout: .now() + timeout) == .success
  }
  func waitUntilTestReleasesCommit() { release.wait() }
  func releaseCommit() { release.signal() }
}

private enum InjectedRestoreFailure: Error {
  case expected
}

private struct RestoreTransactionFixture {
  var rootURL: URL
  var targetRootURL: URL
  var persistenceURL: URL
  var knowledgeURL: URL
  var rssURL: URL
  var attachmentURL: URL
  var journalURL: URL
  var journalData: Data
  var operationLedgerURL: URL
  var operationLedgerData: Data
  var operationLedgerLastKnownGoodURL: URL
  var operationLedgerLastKnownGoodData: Data
  var attachmentData: Data
}

final class WorkspaceExchangeCodecTests: XCTestCase {
  private func fixture() throws -> Data {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Fixtures/portable-workspace-v1.json")
    return try Data(contentsOf: url)
  }

  func testDecodesGoldenFixtureAndMatchesCanonicalHash() throws {
    let data = try fixture()
    let package = try WorkspaceExchangeCodec.decode(data)
    XCTAssertEqual(
      package.manifest.payloadSHA256,
      "58bb2856281f5f4fab30858bd7c451a34d8f8655809f3851741d9ec62e12f3d7")
    XCTAssertEqual(package.manifest.itemCounts, .init(profiles: 1, drafts: 1, attachments: 1))
    XCTAssertEqual(
      package.payload.drafts.first?.attachments.first?.relativePublishPath, "images/cover.png")
  }

  func testRejectsUnknownKeysNullAndTampering() throws {
    let original = try fixture()
    var unknown = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
    unknown["unexpected"] = true
    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.decode(JSONSerialization.data(withJSONObject: unknown)))

    var withNull = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
    var payload = try XCTUnwrap(withNull["payload"] as? [String: Any])
    var drafts = try XCTUnwrap(payload["drafts"] as? [[String: Any]])
    drafts[0]["coverAttachmentID"] = NSNull()
    payload["drafts"] = drafts
    withNull["payload"] = payload
    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.decode(JSONSerialization.data(withJSONObject: withNull)))

    let tampered = String(decoding: original, as: UTF8.self).replacingOccurrences(
      of: "一像素示例图", with: "篡改")
    XCTAssertThrowsError(try WorkspaceExchangeCodec.decode(Data(tampered.utf8)))
  }

  func testRoundTripProducesValidPackage() throws {
    let decoded = try WorkspaceExchangeCodec.decode(fixture())
    let encoded = try WorkspaceExchangeCodec.encode(
      decoded.payload, createdAt: decoded.manifest.createdAt)
    let roundTrip = try WorkspaceExchangeCodec.decode(encoded)
    XCTAssertEqual(roundTrip.payload, decoded.payload)
    XCTAssertEqual(roundTrip.manifest.payloadSHA256, decoded.manifest.payloadSHA256)
  }

  func testExchangeRejectsUnicodeControlCharactersWithoutRejectingValidPaths() throws {
    for path in ["images/cover.png", "图片/封面 🖼.png"] {
      XCTAssertTrue(WorkspaceExchangeCodec.isSafeRelativePublishPath(path), path)
    }
    let decoded = try WorkspaceExchangeCodec.decode(fixture())
    for character in ["\u{0000}", "\t", "\u{007F}", "\u{0085}", "\u{202E}"] {
      XCTAssertFalse(
        WorkspaceExchangeCodec.isSafeRelativePublishPath("images/co\(character)ver.png"))
      var payload = decoded.payload
      payload.profiles[0].name = "site\(character)name"
      XCTAssertThrowsError(try WorkspaceExchangeCodec.encode(payload))
    }
  }

  func testCustomWordGoalSurvivesExchangeEncodingAndImport() throws {
    let decoded = try WorkspaceExchangeCodec.decode(WorkspaceExchangeImportFixture.data())
    XCTAssertNil(decoded.payload.drafts.first?.targetWordCount)
    var payload = decoded.payload
    payload.drafts[0].targetWordCount = 2300
    let encoded = try WorkspaceExchangeCodec.encode(
      payload, createdAt: decoded.manifest.createdAt)
    let roundTrip = try WorkspaceExchangeCodec.decode(encoded)
    XCTAssertEqual(roundTrip.payload.drafts.first?.targetWordCount, 2300)

    let temporaryRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkspaceExchangeWordGoal-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    let sourceProfileID = try XCTUnwrap(roundTrip.payload.profiles.first?.id)
    let destinationProfileID = UUID()
    let imported = try WorkspaceExchangeTransferService.prepareImport(
      package: roundTrip,
      profileMappings: [sourceProfileID: .existing(destinationProfileID)],
      activeProfileID: destinationProfileID,
      attachmentStore: ManagedAttachmentFileStore(
        rootDirectoryURL: temporaryRoot.appendingPathComponent("managed")),
      temporaryDirectory: temporaryRoot
    )
    XCTAssertEqual(imported.drafts.first?.targetWordCount, 2300)
  }

  func testImportPreparationAssignsNewIDsAndStagesAttachmentBytes() throws {
    let package = try WorkspaceExchangeCodec.decode(WorkspaceExchangeImportFixture.data())
    let temporaryRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkspaceExchangeCodecTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: temporaryRoot) }
    try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
    let attachmentStore = ManagedAttachmentFileStore(
      rootDirectoryURL: temporaryRoot.appendingPathComponent("managed"))
    let destinationProfileID = UUID()
    let sourceProfileID = try XCTUnwrap(package.payload.profiles.first?.id)
    let imported = try WorkspaceExchangeTransferService.prepareImport(
      package: package,
      profileMappings: [sourceProfileID: .existing(destinationProfileID)],
      activeProfileID: destinationProfileID,
      attachmentStore: attachmentStore,
      temporaryDirectory: temporaryRoot
    )
    let sourceDraft = try XCTUnwrap(package.payload.drafts.first)
    let importedDraft = try XCTUnwrap(imported.drafts.first)
    let sourceAttachment = try XCTUnwrap(sourceDraft.attachments.first)
    let importedAttachment = try XCTUnwrap(importedDraft.attachments.first)
    XCTAssertNotEqual(importedDraft.id, sourceDraft.id)
    XCTAssertNotEqual(importedAttachment.id, sourceAttachment.id)
    XCTAssertEqual(importedDraft.scope, .site(destinationProfileID))
    XCTAssertEqual(importedAttachment.relativePublishPath, sourceAttachment.relativePublishPath)
    let localPath = try XCTUnwrap(importedAttachment.sourceFilePath)
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: localPath)), sourceAttachment.bytes)
  }

  func testRejectsCaseInsensitiveDuplicateAttachmentPublishPaths() throws {
    let decoded = try WorkspaceExchangeCodec.decode(fixture())
    var payload = decoded.payload
    var draft = try XCTUnwrap(payload.drafts.first)
    var duplicate = try XCTUnwrap(draft.attachments.first)
    duplicate.id = UUID()
    duplicate.role = "inline"
    duplicate.relativePublishPath = duplicate.relativePublishPath.uppercased()
    draft.attachments.append(duplicate)
    payload.drafts[0] = draft
    XCTAssertThrowsError(try WorkspaceExchangeCodec.encode(payload))
  }

  func testRejectsNonCanonicalISO8601Dates() throws {
    let data = try fixture()
    var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var manifest = try XCTUnwrap(root["manifest"] as? [String: Any])
    manifest["createdAt"] = "2026-9-23T04:00:00Z"
    root["manifest"] = manifest
    XCTAssertThrowsError(
      try WorkspaceExchangeCodec.decode(JSONSerialization.data(withJSONObject: root)))
  }

  @MainActor
  func testWorkbenchStoreImportPersistsNewDraftAndAttachment() async throws {
    let data = try WorkspaceExchangeImportFixture.data()
    let package = try WorkspaceExchangeCodec.decode(data)
    let sourceProfileID = try XCTUnwrap(package.payload.profiles.first?.id)
    let sourceDraft = try XCTUnwrap(package.payload.drafts.first)
    let sourceAttachment = try XCTUnwrap(sourceDraft.attachments.first)
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceExchangeStoreImport")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    let attachmentRoot = rootURL.appendingPathComponent("ManagedAttachments", isDirectory: true)
    let attachmentStore = ManagedAttachmentFileStore(rootDirectoryURL: attachmentRoot)

    do {
      let store = WorkbenchStore(
        persistence: WorkbenchPersistence(fileURL: persistenceURL),
        knowledgeLibraryService: KnowledgeLibraryService(
          rootURL: rootURL.appendingPathComponent("KnowledgeLibrary")),
        managedAttachmentFileStore: attachmentStore, keychainTokenStore: .inMemoryAI(),
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
      )
      let preview = try await store.previewWorkspaceExchange(data: data)
      let importedCount = try await store.importWorkspaceExchange(
        preview,
        profileMappings: [sourceProfileID: .importAsNewProfile]
      )
      XCTAssertEqual(importedCount, 1)
      let importedDraft = try XCTUnwrap(store.drafts.first { $0.title == sourceDraft.title })
      XCTAssertNotEqual(importedDraft.id, sourceDraft.id)
      XCTAssertEqual(importedDraft.bodyMarkdown, sourceDraft.bodyMarkdown)
      let importedAttachment = try XCTUnwrap(importedDraft.attachments.first)
      XCTAssertNotEqual(importedAttachment.id, sourceAttachment.id)
      XCTAssertEqual(importedAttachment.relativePublishPath, sourceAttachment.relativePublishPath)
      let localPath = try XCTUnwrap(importedAttachment.sourceFilePath)
      XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: localPath)), sourceAttachment.bytes)
    }

    let reopenedStore = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: rootURL.appendingPathComponent("KnowledgeLibrary")),
      managedAttachmentFileStore: attachmentStore, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let reopenedDraft = try XCTUnwrap(reopenedStore.drafts.first { $0.title == sourceDraft.title })
    XCTAssertEqual(reopenedDraft.bodyMarkdown, sourceDraft.bodyMarkdown)
    let reopenedAttachment = try XCTUnwrap(reopenedDraft.attachments.first)
    let reopenedPath = try XCTUnwrap(reopenedAttachment.sourceFilePath)
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: reopenedPath)), sourceAttachment.bytes)
  }
}

final class WorkspaceExchangePathConflictTests: XCTestCase {
  private let articleDate = Date(timeIntervalSince1970: 1_700_000_000)

  func testBackgroundReviewExcludesSkippedSlugsAndRechecksDestination() async throws {
    let profile = SiteProfile(name: "Target")
    let source = UUID()
    let first = portableDraft(sourceProfileID: source, slug: "shared")
    let second = portableDraft(sourceProfileID: source, slug: "shared")
    let exchange = package(profiles: [portableProfile(id: source)], drafts: [first, second])
    let local = ArticleDraft(
      siteProfileID: profile.id, title: "Existing", date: articleDate, slug: "taken")
    let mapping: [UUID: WorkspaceExchangeProfileMapping] = [source: .existing(profile.id)]
    let slugs = [first.id: "bad/slug", second.id: "taken"]
    let clean = try await WorkspaceExchangePathConflictService.previewConflicts(
      package: exchange, profileMappings: mapping, slugOverrides: slugs,
      skippedDraftIDs: [first.id], existingProfiles: [profile], existingDrafts: [])
    XCTAssertTrue(clean.isEmpty)
    let changed = try await WorkspaceExchangePathConflictService.previewConflicts(
      package: exchange, profileMappings: mapping, slugOverrides: slugs,
      skippedDraftIDs: [first.id], existingProfiles: [profile], existingDrafts: [local])
    XCTAssertEqual(changed.map(\.sourceDraftID), [second.id])
    XCTAssertEqual(changed.first?.path, profile.markdownPath(for: local))
    do {
      _ = try await WorkspaceExchangePathConflictService.previewConflicts(
        package: exchange, profileMappings: mapping, slugOverrides: slugs, skippedDraftIDs: [],
        existingProfiles: [profile], existingDrafts: [local])
      XCTFail("Restoring a skipped draft must also restore slug validation")
    } catch WorkspaceExchangeError.invalidSlug(let slug) {
      XCTAssertEqual(slug, "bad/slug")
    }
  }

  func testSameSlugOnAnotherSiteDoesNotWarn() throws {
    let siteA = SiteProfile(name: "A")
    let siteB = SiteProfile(name: "B")
    let sourceID = UUID()
    let incoming = portableDraft(sourceProfileID: sourceID, slug: "shared")
    let existing = ArticleDraft(
      siteProfileID: siteA.id, title: "Existing", date: articleDate, slug: "shared")

    let conflicts = try WorkspaceExchangePathConflictService.conflicts(
      package: package(profiles: [portableProfile(id: sourceID)], drafts: [incoming]),
      profileMappings: [sourceID: .existing(siteB.id)],
      existingProfiles: [siteA, siteB],
      existingDrafts: [existing]
    )

    XCTAssertTrue(conflicts.isEmpty)
  }

  func testMappedPublishPathConflictCanBeResolvedWithNewSlug() throws {
    let target = SiteProfile(name: "Target")
    let sourceID = UUID()
    let incoming = portableDraft(sourceProfileID: sourceID, slug: "shared")
    let existing = ArticleDraft(
      siteProfileID: target.id, title: "Existing", date: articleDate, slug: "shared")
    let exchange = package(profiles: [portableProfile(id: sourceID)], drafts: [incoming])
    let mapping: [UUID: WorkspaceExchangeProfileMapping] = [sourceID: .existing(target.id)]

    let conflicts = try WorkspaceExchangePathConflictService.conflicts(
      package: exchange,
      profileMappings: mapping,
      existingProfiles: [target],
      existingDrafts: [existing]
    )
    XCTAssertEqual(conflicts.map(\.sourceDraftID), [incoming.id])
    XCTAssertEqual(conflicts.first?.path, target.markdownPath(for: existing))

    let resolved = try WorkspaceExchangePathConflictService.conflicts(
      package: exchange,
      profileMappings: mapping,
      slugOverrides: [incoming.id: "shared-imported"],
      existingProfiles: [target],
      existingDrafts: [existing]
    )
    XCTAssertTrue(resolved.isEmpty)
  }

  func testTwoImportedDraftsAtSamePathBothRequireResolution() throws {
    let sourceID = UUID()
    let first = portableDraft(sourceProfileID: sourceID, slug: "duplicate")
    let second = portableDraft(sourceProfileID: sourceID, slug: "duplicate")
    let exchange = package(profiles: [portableProfile(id: sourceID)], drafts: [first, second])

    let conflicts = try WorkspaceExchangePathConflictService.conflicts(
      package: exchange,
      profileMappings: [sourceID: .importAsNewProfile],
      existingProfiles: [],
      existingDrafts: []
    )
    XCTAssertEqual(Set(conflicts.map(\.sourceDraftID)), Set([first.id, second.id]))

    let resolved = try WorkspaceExchangePathConflictService.conflicts(
      package: exchange,
      profileMappings: [sourceID: .importAsNewProfile],
      slugOverrides: [second.id: "duplicate-imported"],
      existingProfiles: [],
      existingDrafts: []
    )
    XCTAssertTrue(resolved.isEmpty)
  }

  func testInvalidOverrideCannotBypassTargetSlugRule() throws {
    let target = SiteProfile(name: "Target")
    let sourceID = UUID()
    let incoming = portableDraft(sourceProfileID: sourceID, slug: "shared")

    XCTAssertThrowsError(
      try WorkspaceExchangePathConflictService.conflicts(
        package: package(profiles: [portableProfile(id: sourceID)], drafts: [incoming]),
        profileMappings: [sourceID: .existing(target.id)],
        slugOverrides: [incoming.id: "../escape"],
        existingProfiles: [target],
        existingDrafts: []
      )
    ) { error in
      guard case WorkspaceExchangeError.invalidSlug = error else {
        return XCTFail("Expected invalidSlug, got \(error)")
      }
    }
  }

  @MainActor
  func testImportRechecksCurrentDraftsAfterPreview() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkspaceExchangePathRecheck")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let target = try XCTUnwrap(store.profiles.first)
    let sourceID = UUID()
    let incoming = portableDraft(sourceProfileID: sourceID, slug: "shared")
    let exchange = package(profiles: [portableProfile(id: sourceID)], drafts: [incoming])
    let data = try WorkspaceExchangeCodec.encode(exchange.payload, createdAt: articleDate)
    let preview = try await store.previewWorkspaceExchange(data: data)

    let existing = ArticleDraft(
      siteProfileID: target.id, title: "Created after preview", date: articleDate, slug: "shared")
    store.publishingStore.drafts.append(existing)
    let draftIDsBeforeImport = Set(store.drafts.map(\.id))

    do {
      _ = try await store.importWorkspaceExchange(
        preview,
        profileMappings: [sourceID: .existing(target.id)]
      )
      XCTFail("Import must reject a path occupied after preview")
    } catch WorkspaceExchangeError.duplicatePublishPath(let path) {
      XCTAssertEqual(path, target.markdownPath(for: existing))
    }
    XCTAssertEqual(Set(store.drafts.map(\.id)), draftIDsBeforeImport)
  }

  private func package(
    profiles: [WorkspaceExchangeProfile],
    drafts: [WorkspaceExchangeDraft]
  ) -> WorkspaceExchangePackage {
    let payload = WorkspaceExchangePayload(profiles: profiles, drafts: drafts)
    return WorkspaceExchangePackage(
      manifest: WorkspaceExchangeManifest(
        createdAt: articleDate,
        payloadSHA256: "",
        itemCounts: WorkspaceExchangeCodec.itemCounts(for: payload)
      ),
      payload: payload
    )
  }

  private func portableProfile(id: UUID) -> WorkspaceExchangeProfile {
    WorkspaceExchangeProfile(
      id: id,
      name: "Source",
      siteKind: "zola",
      repoOwner: "owner",
      repoName: "repo",
      branch: "main"
    )
  }

  private func portableDraft(sourceProfileID: UUID, slug: String) -> WorkspaceExchangeDraft {
    WorkspaceExchangeDraft(
      id: UUID(),
      scope: "site",
      sourceProfileID: sourceProfileID,
      title: "Incoming",
      date: articleDate,
      slug: slug,
      tags: [],
      categories: [],
      authors: [],
      visibility: "public",
      summary: "",
      bodyMarkdown: "Body",
      createdAt: articleDate,
      updatedAt: articleDate,
      attachments: []
    )
  }
}

/// New helper controls are separate from the original-API security regressions,
/// which can also be compiled against the vulnerable implementation.
final class WorkspaceRestoreFileSystemTests: XCTestCase {
  func testPartialJournalWriteNeverPublishesFinalMarkerOrBlocksPublicRecovery() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "WorkspaceRestoreAtomicJournal-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let sentinel = root.appendingPathComponent("sentinel.txt")
    try Data("preserve".utf8).write(to: sentinel)
    let journal = root.appendingPathComponent(".WorkspaceBackupRestoreTransaction.json")
    let fs = try WorkspaceRestoreFileSystem(rootURL: root)

    XCTAssertThrowsError(
      try fs.writeAtomically(Data("{\"formatVersion\":4}".utf8), to: journal) { handle, data in
        try handle.write(contentsOf: Data(data.prefix(3)))
        throw CocoaError(.fileWriteOutOfSpace)
      })

    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["sentinel.txt"])
    XCTAssertEqual(
      WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
        persistenceFileURL: root.appendingPathComponent("workbench.json"),
        knowledgeRootURL: root.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
        attachmentRootURL: root.appendingPathComponent("ManagedAttachments")),
      .none)
    XCTAssertEqual(try Data(contentsOf: sentinel), Data("preserve".utf8))
  }

  func testMissingExternalScopePreflightsWithoutCreationAndDoesNotAuthorizeSiblings() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "WorkspaceRestoreScopedParents-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let live = root.appendingPathComponent("Live")
    let outside = root.appendingPathComponent("Outside")
    let source = live.appendingPathComponent("Staged")
    let missingParent = outside.appendingPathComponent("Missing/Nested")
    let configured = missingParent.appendingPathComponent("RSSReader")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("preserve".utf8).write(to: source.appendingPathComponent("sentinel.txt"))
    let fs = try WorkspaceRestoreFileSystem(rootURL: live, additionalRoots: [configured])

    XCTAssertNoThrow(try fs.validateMove(from: source, to: configured))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: outside.appendingPathComponent("Missing").path))
    XCTAssertThrowsError(
      try fs.write(Data("unsafe".utf8), to: outside.appendingPathComponent("sibling.txt")))
    try fs.move(from: source, to: configured)

    XCTAssertEqual(
      try Data(contentsOf: configured.appendingPathComponent("sentinel.txt")), Data("preserve".utf8)
    )
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: outside.appendingPathComponent("sibling.txt").path))
  }

  func testMutationRejectsRecoveryParentReplacedAfterPreflight() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "WorkspaceRestoreParentSwap-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let live = root.appendingPathComponent("Live")
    let recovery = live.appendingPathComponent("Recovery")
    let outside = root.appendingPathComponent("Outside")
    for directory in [
      recovery.appendingPathComponent("RSSReader"), outside.appendingPathComponent("RSSReader"),
    ] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("preserve".utf8).write(to: directory.appendingPathComponent("sentinel.txt"))
    }
    let fs = try WorkspaceRestoreFileSystem(rootURL: live)
    XCTAssertTrue(try fs.validate(recovery, expecting: .directory, recursive: true))
    try FileManager.default.moveItem(at: recovery, to: live.appendingPathComponent("HeldRecovery"))
    try FileManager.default.createSymbolicLink(at: recovery, withDestinationURL: outside)

    XCTAssertThrowsError(
      try fs.move(
        from: recovery.appendingPathComponent("RSSReader"),
        to: live.appendingPathComponent("RSSReader")))
    XCTAssertEqual(
      try Data(contentsOf: outside.appendingPathComponent("RSSReader/sentinel.txt")),
      Data("preserve".utf8))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: live.appendingPathComponent("RSSReader").path))
  }

  func testRemovalAndCreationRejectAnIntermediateSymbolicLink() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "WorkspaceRestoreLinkedParent-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let live = root.appendingPathComponent("Live")
    let outside = root.appendingPathComponent("Outside")
    try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let sentinel = outside.appendingPathComponent("sentinel.txt")
    try Data("preserve".utf8).write(to: sentinel)
    let link = live.appendingPathComponent("Linked")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    let fs = try WorkspaceRestoreFileSystem(rootURL: live)

    XCTAssertThrowsError(try fs.remove(link.appendingPathComponent("sentinel.txt")))
    XCTAssertThrowsError(
      try fs.write(Data("unsafe".utf8), to: link.appendingPathComponent("new.txt")))
    XCTAssertEqual(try Data(contentsOf: sentinel), Data("preserve".utf8))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: outside.appendingPathComponent("new.txt").path))
  }
}

final class WorkspaceRestoreSecurityTests: XCTestCase {
  func testForgedJournalCannotFollowRecoveryParentOutsideSelectedRoot() throws {
    for linkParent in [true, false] {
      let fixture = try Fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let outsideRecovery =
        linkParent
        ? fixture.outside.appendingPathComponent(fixture.recovery.lastPathComponent)
        : fixture.outside
      try writeSentinel("outside", in: outsideRecovery.appendingPathComponent("RSSReader"))
      if linkParent {
        try FileManager.default.createSymbolicLink(
          at: fixture.recovery.deletingLastPathComponent(), withDestinationURL: fixture.outside)
      } else {
        try FileManager.default.createDirectory(
          at: fixture.recovery.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
          at: fixture.recovery, withDestinationURL: fixture.outside)
      }
      try fixture.writeRSSJournal()

      guard case .failed = recover(fixture) else { return XCTFail("Unsafe recovery must fail") }
      XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "live")
      XCTAssertEqual(
        try sentinel(in: outsideRecovery.appendingPathComponent("RSSReader")), "outside")
      XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.journal.path))
    }
  }

  func testForgedJournalCannotUseSymbolicJournalOrRecoveryComponent() throws {
    for linkJournal in [true, false] {
      let fixture = try Fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      try FileManager.default.createDirectory(
        at: fixture.recovery, withIntermediateDirectories: true)
      try writeSentinel("outside", in: fixture.outside.appendingPathComponent("RSSReader"))
      if linkJournal {
        try writeSentinel("recovery", in: fixture.recovery.appendingPathComponent("RSSReader"))
        try fixture.writeRSSJournal()
        let outsideJournal = fixture.outside.appendingPathComponent("supplied.json")
        try FileManager.default.moveItem(at: fixture.journal, to: outsideJournal)
        try FileManager.default.createSymbolicLink(
          at: fixture.journal, withDestinationURL: outsideJournal)
      } else {
        try FileManager.default.createSymbolicLink(
          at: fixture.recovery.appendingPathComponent("RSSReader"),
          withDestinationURL: fixture.outside.appendingPathComponent("RSSReader"))
        try fixture.writeRSSJournal()
      }

      guard case .failed = recover(fixture) else { return XCTFail("Symbolic artifacts must fail") }
      XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "live")
      XCTAssertEqual(
        try sentinel(in: fixture.outside.appendingPathComponent("RSSReader")), "outside")
    }
  }

  func testLaterInvalidRecoveryItemIsRejectedBeforeAnyLiveItemIsRemoved() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try writeSentinel("original RSS", in: fixture.recovery.appendingPathComponent("RSSReader"))
    try FileManager.default.createDirectory(
      at: fixture.recovery.appendingPathComponent("superseded-knowledge-pending.pslibrarybackup"),
      withIntermediateDirectories: true)
    // Old rollback visits RSS first, then discovers this unexpected artifact
    // for an item that did not exist before. Preflight must discover it first.
    try fixture.writeJournal(
      categories: ["knowledgeLibrary", "rssReader"],
      items: [
        ["kind": "knowledgeLibrary", "existedBefore": false],
        ["kind": "pendingKnowledgeRestore", "existedBefore": false],
        ["kind": "rssReader", "existedBefore": true],
      ])

    guard case .failed = recover(fixture) else { return XCTFail("Invalid complete plan must fail") }
    XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "live")
    XCTAssertEqual(
      try sentinel(in: fixture.recovery.appendingPathComponent("RSSReader")), "original RSS")
  }

  func testCorruptPendingPackageStillAllowsSafeIdempotentRollback() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try writeSentinel("original", in: fixture.recovery.appendingPathComponent("RSSReader"))
    let source = fixture.recovery.appendingPathComponent("source.psworkspacebackup")
    try FileManager.default.moveItem(at: fixture.pending, to: source)
    try fixture.writeRSSJournal()

    XCTAssertEqual(recover(fixture), .rolledBack)
    XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "original")
    XCTAssertEqual(
      try Data(contentsOf: fixture.pending.appendingPathComponent("manifest.json")),
      Data("corrupt pending package".utf8))
    XCTAssertEqual(recover(fixture), .none)
  }

  func testCleanupInterruptedAfterRecoveryDirectoryRemovalFinishesIdempotently() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try fixture.writeRSSJournal()

    XCTAssertEqual(recover(fixture), .rolledBack)
    XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "live")
    XCTAssertEqual(recover(fixture), .none)
  }

  func testLegacyJournalVersionsRemainSafelyRecoverable() throws {
    for version in 1...5 {
      let fixture = try Fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      try writeSentinel("original", in: fixture.recovery.appendingPathComponent("RSSReader"))
      var kinds = [
        "workbench", "documentRecords", "lastKnownGood", "draftRecoveryJournal",
        "operationLedger", "operationLedgerLastKnownGood", "knowledgeLibrary",
        "rssReader", "managedAttachments", "pendingKnowledgeRestore",
      ]
      if version < 3 { kinds.removeAll { $0 == "documentRecords" } }
      if version == 1 {
        kinds.removeAll { $0 == "operationLedger" || $0 == "operationLedgerLastKnownGood" }
      }
      if version >= 4 { kinds = ["rssReader"] }
      try fixture.writeJournal(
        categories: ["rssReader"],
        items: kinds.map { ["kind": $0, "existedBefore": $0 == "rssReader"] },
        formatVersion: version)

      XCTAssertEqual(recover(fixture), .rolledBack, "journal v\(version)")
      XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "original")
      XCTAssertEqual(recover(fixture), .none)
    }
  }

  func testExplicitExternalComponentParentRemainsSupportedOnSameVolume() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let externalRSS = fixture.outside.appendingPathComponent("RSSReader")
    try writeSentinel("replacement", in: externalRSS)
    try writeSentinel("original external", in: fixture.recovery.appendingPathComponent("RSSReader"))
    try fixture.writeRSSJournal()

    let outcome = WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
      persistenceFileURL: fixture.persistence,
      knowledgeRootURL: fixture.root.appendingPathComponent("Unused/Missing/KnowledgeLibrary"),
      rssDatabaseURL: externalRSS.appendingPathComponent("reader.sqlite"),
      attachmentRootURL: fixture.root.appendingPathComponent("Unused/Missing/ManagedAttachments"))
    XCTAssertEqual(outcome, .rolledBack)
    XCTAssertEqual(try sentinel(in: externalRSS), "original external")
    XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "live")
  }

  func testEveryRestoreCheckpointRollsBackOrdinaryWorkspace() throws {
    for checkpoint in [
      WorkspaceBackupRestoreMutationCheckpoint.transactionRecorded,
      .pendingRestoreMoved, .existingDataMoved, .newDataInstalled,
    ] {
      let fixture = try Fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let original = try prepareOrdinaryRestore(fixture)
      let service = WorkspaceBackupService { reached in
        if reached == checkpoint { throw WorkspaceRestoreProcessInterruption() }
      }
      XCTAssertThrowsError(
        try service.applyPendingRestore(
          persistenceFileURL: fixture.persistence,
          knowledgeRootURL: fixture.live.appendingPathComponent("KnowledgeLibrary"),
          rssDatabaseURL: fixture.rssDirectory.appendingPathComponent("reader.sqlite"),
          attachmentRootURL: fixture.live.appendingPathComponent("ManagedAttachments"),
          currentApplicationVersion: "test"))

      XCTAssertEqual(recover(fixture), .rolledBack)
      XCTAssertEqual(try Data(contentsOf: fixture.persistence), original)
      XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.pending.path))
      XCTAssertEqual(recover(fixture), .none)
    }
  }

  func testRecoveryCreatesMissingNestedComponentParentsWithinAndOutsideWorkspace() throws {
    for external in [false, true] {
      let fixture = try Fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let target = (external ? fixture.outside : fixture.live)
        .appendingPathComponent("Missing/Nested/RSSReader")
      try writeSentinel("original", in: fixture.recovery.appendingPathComponent("RSSReader"))
      try fixture.writeRSSJournal()

      XCTAssertEqual(
        WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
          persistenceFileURL: fixture.persistence,
          knowledgeRootURL: fixture.live.appendingPathComponent("KnowledgeLibrary"),
          rssDatabaseURL: target.appendingPathComponent("reader.sqlite"),
          attachmentRootURL: fixture.live.appendingPathComponent("ManagedAttachments")),
        .rolledBack)
      XCTAssertEqual(try sentinel(in: target), "original")
      XCTAssertEqual(try sentinel(in: fixture.rssDirectory), "live")
    }
  }

  func testNormalRestoreCreatesMissingNestedAttachmentParentsWithinAndOutsideWorkspace() throws {
    for external in [false, true] {
      let fixture = try Fixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      _ = try prepareOrdinaryRestore(fixture)
      let target = (external ? fixture.outside : fixture.live)
        .appendingPathComponent("Missing/Nested/ManagedAttachments")

      let outcome = WorkspaceBackupService.applyPendingRestoreIfNeeded(
        persistenceFileURL: fixture.persistence,
        knowledgeRootURL: fixture.live.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: fixture.rssDirectory.appendingPathComponent("reader.sqlite"),
        attachmentRootURL: target, currentApplicationVersion: "test")
      guard case .restored = outcome else {
        return XCTFail("Missing parents must be created safely: \(outcome)")
      }
      XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
      XCTAssertEqual(
        try WorkbenchPersistence(fileURL: fixture.persistence).load()?.drafts.first?.title,
        "restored")
    }
  }

  func testNormalRestoreRejectsRecoveryParentLinkBeforeMovingCurrentWorkspace() throws {
    let fixture = try Fixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let original = try prepareOrdinaryRestore(fixture)
    try FileManager.default.createSymbolicLink(
      at: fixture.recovery.deletingLastPathComponent(), withDestinationURL: fixture.outside)

    XCTAssertThrowsError(
      try WorkspaceBackupService().applyPendingRestore(
        persistenceFileURL: fixture.persistence,
        knowledgeRootURL: fixture.live.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: fixture.rssDirectory.appendingPathComponent("reader.sqlite"),
        attachmentRootURL: fixture.live.appendingPathComponent("ManagedAttachments"),
        currentApplicationVersion: "test"))
    XCTAssertEqual(try Data(contentsOf: fixture.persistence), original)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.outside.path), [])
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.pending.path))
  }

  private struct Fixture {
    let root: URL
    let live: URL
    let outside: URL
    let persistence: URL
    let rssDirectory: URL
    let pending: URL
    let journal: URL
    let recovery: URL
    let transactionID = UUID()

    init() throws {
      root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "WorkspaceRestoreSecurity-\(UUID().uuidString)")
      live = root.appendingPathComponent("Live")
      outside = root.appendingPathComponent("Outside")
      persistence = live.appendingPathComponent("workbench.json")
      rssDirectory = live.appendingPathComponent("RSSReader")
      pending = WorkspaceBackupService.pendingRestoreURL(for: persistence)
      journal = live.appendingPathComponent(".WorkspaceBackupRestoreTransaction.json")
      recovery = live.appendingPathComponent("WorkspaceBackupRecovery")
        .appendingPathComponent("BeforeRestore-\(transactionID.uuidString.lowercased())")
      try FileManager.default.createDirectory(at: rssDirectory, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
      try Data("live".utf8).write(to: rssDirectory.appendingPathComponent("sentinel.txt"))
      try Data("corrupt pending package".utf8).write(
        to: pending.appendingPathComponent("manifest.json"))
    }

    func writeRSSJournal() throws {
      try writeJournal(
        categories: ["rssReader"], items: [["kind": "rssReader", "existedBefore": true]])
    }

    func writeJournal(
      categories: [String], items: [[String: Any]], formatVersion: Int = 4
    ) throws {
      let object: [String: Any] = [
        "formatVersion": formatVersion, "transactionID": transactionID.uuidString,
        "includesRSS": categories.contains("rssReader"),
        "selectedCategories": categories, "items": items,
      ]
      try JSONSerialization.data(withJSONObject: object).write(to: journal)
    }
  }

  private func recover(_ fixture: Fixture) -> WorkspaceBackupRestoreRecoveryOutcome {
    WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
      persistenceFileURL: fixture.persistence,
      knowledgeRootURL: fixture.live.appendingPathComponent("KnowledgeLibrary"),
      rssDatabaseURL: fixture.rssDirectory.appendingPathComponent("reader.sqlite"),
      attachmentRootURL: fixture.live.appendingPathComponent("ManagedAttachments"))
  }

  private func writeSentinel(_ value: String, in directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(value.utf8).write(to: directory.appendingPathComponent("sentinel.txt"))
  }

  private func sentinel(in directory: URL) throws -> String {
    String(
      decoding: try Data(contentsOf: directory.appendingPathComponent("sentinel.txt")),
      as: UTF8.self)
  }

  private func prepareOrdinaryRestore(_ fixture: Fixture) throws -> Data {
    try FileManager.default.removeItem(at: fixture.pending)
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.title = "original"
    let original = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    _ = try WorkbenchPersistence(fileURL: fixture.persistence).save(original)
    let before = try Data(contentsOf: fixture.persistence)
    draft.title = "restored"
    let replacement = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    let backup = fixture.root.appendingPathComponent("ordinary.psworkspacebackup")
    let service = WorkspaceBackupService()
    _ = try service.createBackup(
      at: backup, snapshot: replacement,
      knowledgeRootURL: fixture.root.appendingPathComponent("UnusedKnowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    _ = try service.stageRestore(from: backup, persistenceFileURL: fixture.persistence)
    return before
  }
}

/// Tiny limits make the ordering contract observable without costly payloads.
final class WorkspaceBackupValidationBudgetTests: XCTestCase {
  func testDeclaredTotalLimitPrecedesPayloadAccessAcrossFormats() throws {
    for version in 1...6 {
      let fixture = try Fixture()
      defer { fixture.remove() }
      let records = fixture.records([6, 6])
      try fixture.writeManifest(records, total: 12, version: version)
      let service = WorkspaceBackupService(
        limits: .init(maximumSingleFileByteCount: 10, maximumTotalByteCount: 10))
      XCTAssertThrowsError(try service.inspectBackup(at: fixture.package)) { error in
        XCTAssertEqual(error as? WorkspaceBackupError, .backupTooLarge(maximumByteCount: 10))
      }
    }
  }

  func testFileCountLimitPrecedesPayloadAccess() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.writeManifest(fixture.records([0, 0]), total: 0)
    let service = WorkspaceBackupService(limits: .init(maximumFileCount: 1))
    XCTAssertThrowsError(try service.inspectBackup(at: fixture.package)) { error in
      XCTAssertEqual(error as? WorkspaceBackupError, .tooManyFiles(maximumCount: 1))
    }
  }

  func testNegativeAndOversizedRecordsFailBeforePayloadAccess() throws {
    for size: Int64 in [-1, 11] {
      let fixture = try Fixture()
      defer { fixture.remove() }
      try fixture.writeManifest(fixture.records([size]), total: size)
      let service = WorkspaceBackupService(limits: .init(maximumSingleFileByteCount: 10))
      XCTAssertThrowsError(try service.inspectBackup(at: fixture.package)) { error in
        XCTAssertEqual(
          error as? WorkspaceBackupError,
          .fileTooLarge(path: WorkspaceBackupService.workbenchRelativePath, maximumByteCount: 10))
      }
    }
  }

  func testInconsistentTotalFailsBeforePayloadAccess() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.writeManifest(fixture.records([1]), total: 0)
    XCTAssertThrowsError(try WorkspaceBackupService().inspectBackup(at: fixture.package)) { error in
      guard case WorkspaceBackupError.invalidManifest = error else {
        return XCTFail("Expected total validation before payload access: \(error)")
      }
    }
  }

  func testAggregateOverflowIsRejectedBeforeCategorySummaries() throws {
    for version in [1, 4, 6] {
      let fixture = try Fixture()
      defer { fixture.remove() }
      try fixture.writeManifest(
        fixture.records([Int64.max, 1]), total: Int64.max, version: version)
      let service = WorkspaceBackupService(
        limits: .init(maximumSingleFileByteCount: Int64.max, maximumTotalByteCount: Int64.max))
      XCTAssertThrowsError(try service.inspectBackup(at: fixture.package)) { error in
        XCTAssertEqual(error as? WorkspaceBackupError, .backupTooLarge(maximumByteCount: Int64.max))
      }
    }
  }

  func testExactLimitWorkbenchPackageStillInspectsAndStages() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [])
    let created = try WorkspaceBackupService().createBackup(
      at: fixture.package, snapshot: snapshot,
      knowledgeRootURL: fixture.root.appendingPathComponent("UnusedKnowledge"),
      applicationVersion: "test", selectedCategories: [.workbench])
    let service = WorkspaceBackupService(
      limits: .init(
        maximumFileCount: created.fileCount,
        maximumSingleFileByteCount: created.totalByteCount,
        maximumTotalByteCount: created.totalByteCount))
    XCTAssertEqual(
      try service.inspectBackup(at: fixture.package).totalByteCount, created.totalByteCount)
    let persistence = fixture.root.appendingPathComponent("Target/workbench.json")
    XCTAssertEqual(
      try service.stageRestore(from: fixture.package, persistenceFileURL: persistence).fileCount,
      created.fileCount)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: WorkspaceBackupService.pendingRestoreURL(for: persistence).path))
  }

  func testHashBudgetChargesIdenticalPayloadsSeparately() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let first = try fixture.writePayload(Data("data".utf8))
    let secondPath = "attachments/alias.bin"
    try FileManager.default.copyItem(
      at: fixture.package.appendingPathComponent(first.relativePath),
      to: fixture.package.appendingPathComponent(secondPath))
    var second = first
    second.relativePath = secondPath
    second.sha256 = second.sha256.uppercased()
    let service = WorkspaceBackupService(
      limits: .init(maximumSingleFileByteCount: 4, maximumTotalByteCount: 8))
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    var remaining: Int64 = 8
    for record in [first, second] {
      try service.validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining)
    }
    XCTAssertEqual(remaining, 0)
    XCTAssertThrowsError(
      try service.validateBackupPayload(
        first, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining)
    ) { error in
      XCTAssertEqual(error as? WorkspaceBackupError, .backupTooLarge(maximumByteCount: 8))
    }
  }

  func testUnsupportedLinkedPayloadIsDistinguishedFromMissingPayload() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let record = try fixture.writePayload(Data("data".utf8))
    let file = fixture.package.appendingPathComponent(record.relativePath)
    try FileManager.default.linkItem(
      at: file, to: fixture.package.appendingPathComponent("other.bin"))
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    let service = WorkspaceBackupService()
    var remaining: Int64 = 4
    XCTAssertThrowsError(
      try service.validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining)
    ) {
      XCTAssertEqual($0 as? WorkspaceBackupError, .invalidPath(record.relativePath))
    }
    try FileManager.default.removeItem(at: file)
    XCTAssertThrowsError(
      try service.validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining)
    ) {
      XCTAssertEqual($0 as? WorkspaceBackupError, .missingFile(record.relativePath))
    }
    XCTAssertEqual(remaining, 4)
  }

  func testGrowingPayloadStopsAtDeclaredSizeAfterDescriptorInspection() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let record = try fixture.writePayload(Data("data".utf8))
    let service = WorkspaceBackupService()
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    var remaining: Int64 = 4
    var progress = [Int64]()
    XCTAssertThrowsError(
      try service.validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining
      ) { count in
        progress.append(count)
        let output = try FileHandle(
          forWritingTo: fixture.package.appendingPathComponent(record.relativePath))
        defer { try? output.close() }
        try output.seekToEnd()
        try output.write(contentsOf: Data("growth".utf8))
      }
    ) { error in
      XCTAssertEqual(error as? WorkspaceBackupError, .fileSizeMismatch(record.relativePath))
    }
    XCTAssertEqual(progress, [4])
    XCTAssertEqual(remaining, 0)
  }

  func testShrinkingPayloadFailsBeforeReturningDigest() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let record = try fixture.writePayload(Data(repeating: 7, count: 2 * 1_048_576))
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    var remaining = record.byteCount
    var progress = [Int64]()
    XCTAssertThrowsError(
      try WorkspaceBackupService().validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining
      ) { count in
        progress.append(count)
        let output = try FileHandle(
          forWritingTo: fixture.package.appendingPathComponent(record.relativePath))
        defer { try? output.close() }
        try output.truncate(atOffset: UInt64(count))
      }
    ) { error in
      XCTAssertEqual(error as? WorkspaceBackupError, .fileSizeMismatch(record.relativePath))
    }
    XCTAssertEqual(progress, [1_048_576])
    XCTAssertEqual(remaining, 1_048_576)
  }

  func testActualSizeMismatchIsRejectedBeforeHashing() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    var record = try fixture.writePayload(Data("large".utf8))
    record.byteCount = 4
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    var remaining: Int64 = 4
    var read = false
    XCTAssertThrowsError(
      try WorkspaceBackupService().validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining
      ) { _ in read = true }
    ) { error in
      XCTAssertEqual(error as? WorkspaceBackupError, .fileSizeMismatch(record.relativePath))
    }
    XCTAssertFalse(read)
    XCTAssertEqual(remaining, 4)
  }

  func testSameSizeTamperingRetainsChecksumError() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    var record = try fixture.writePayload(Data("data".utf8))
    record.sha256 = String(repeating: "0", count: 64)
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    var remaining: Int64 = 4
    XCTAssertThrowsError(
      try WorkspaceBackupService().validateBackupPayload(
        record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining)
    ) { error in
      XCTAssertEqual(error as? WorkspaceBackupError, .checksumMismatch(record.relativePath))
    }
    XCTAssertEqual(remaining, 0)
  }

  func testSymlinkedAncestorAndFinalFileAreRejectedWithoutHashing() throws {
    for linkAncestor in [true, false] {
      let fixture = try Fixture()
      defer { fixture.remove() }
      let outside = fixture.root.appendingPathComponent("Outside")
      try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
      let outsideFile = outside.appendingPathComponent("data.bin")
      try Data("data".utf8).write(to: outsideFile)
      let attachments = fixture.package.appendingPathComponent("attachments")
      if linkAncestor {
        try FileManager.default.createSymbolicLink(at: attachments, withDestinationURL: outside)
      } else {
        try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
          at: attachments.appendingPathComponent("data.bin"), withDestinationURL: outsideFile)
      }
      let record = WorkspaceBackupFileRecord(
        relativePath: "attachments/data.bin", component: .draftAttachments, byteCount: 4,
        sha256: String(repeating: "0", count: 64))
      let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
      var remaining: Int64 = 4
      var read = false
      XCTAssertThrowsError(
        try WorkspaceBackupService().validateBackupPayload(
          record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining
        ) { _ in read = true })
      XCTAssertFalse(read)
      XCTAssertEqual(remaining, 4)
      XCTAssertEqual(try Data(contentsOf: outsideFile), Data("data".utf8))
    }
  }

  func testZeroLengthPayloadIsValidAndCancellationIsPreserved() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let record = try fixture.writePayload(Data())
    let fs = try WorkspaceRestoreFileSystem(rootURL: fixture.package)
    let service = WorkspaceBackupService()
    var remaining: Int64 = 0
    try service.validateBackupPayload(
      record, under: fixture.package, fileSystem: fs, remainingByteCount: &remaining)
    XCTAssertEqual(remaining, 0)
    let package = fixture.package
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      let fileSystem = try WorkspaceRestoreFileSystem(rootURL: package)
      var budget: Int64 = 0
      try service.validateBackupPayload(
        record, under: package, fileSystem: fileSystem, remainingByteCount: &budget)
    }
    do {
      try await task.value
      XCTFail("Cancelled validation must stop")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
  }

  func testMakeRestoreTransactionDetectsDanglingSymlinkWithLstat() throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "DanglingSymlinkTx")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let liveDir = rootURL.appendingPathComponent("Live", isDirectory: true)
    try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)

    let persistenceURL = liveDir.appendingPathComponent("workbench.json")
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    let missingTarget = rootURL.appendingPathComponent("nonexistent-target.json")
    try FileManager.default.createSymbolicLink(
      at: persistence.operationLedgerURL, withDestinationURL: missingTarget)

    let service = WorkspaceBackupService()
    let tx = service.makeRestoreTransaction(
      transactionID: UUID(),
      selectedCategories: [.workbench, .operationHistory],
      includesRetiredFeatureArchives: false,
      paths: WorkspaceBackupService.RestoreRuntimePaths(
        persistenceFileURL: persistenceURL,
        knowledgeRootURL: liveDir.appendingPathComponent("KnowledgeLibrary"),
        rssDatabaseURL: liveDir.appendingPathComponent("RSSReader/reader.sqlite"),
        attachmentRootURL: liveDir.appendingPathComponent("ManagedAttachments")
      )
    )
    let ledgerItem = try XCTUnwrap(tx.items.first { $0.kind == .operationLedger })
    XCTAssertTrue(ledgerItem.existedBefore)
    let workbenchItem = try XCTUnwrap(tx.items.first { $0.kind == .workbench })
    XCTAssertFalse(workbenchItem.existedBefore)
  }

  private struct Fixture {
    let root: URL
    let package: URL

    init() throws {
      root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "BackupValidationBudget")
      package = root.appendingPathComponent("input.psworkspacebackup")
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func writePayload(_ data: Data) throws -> WorkspaceBackupFileRecord {
      let path = "attachments/data.bin"
      let url = package.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url)
      return try WorkspaceBackupService().fileRecord(
        relativePath: path, component: .draftAttachments, under: package)
    }

    func records(_ sizes: [Int64]) -> [WorkspaceBackupFileRecord] {
      sizes.enumerated().map { index, size in
        WorkspaceBackupFileRecord(
          relativePath: index == 0
            ? WorkspaceBackupService.workbenchRelativePath : "attachments/\(index)",
          component: index == 0 ? .workbenchState : .draftAttachments,
          byteCount: size, sha256: String(repeating: "0", count: 64))
      }
    }

    func writeManifest(
      _ records: [WorkspaceBackupFileRecord], total: Int64, version: Int = 1
    ) throws {
      let manifest = WorkspaceBackupManifest(
        formatVersion: version, applicationVersion: "test", profileCount: 0, draftCount: 0,
        draftVersionCount: 0, releaseRecordCount: 0, attachmentReferenceCount: 0,
        unresolvedAttachmentCount: 0, components: [], fileCount: records.count,
        totalByteCount: total, attachmentReferences: [], files: records,
        selectedCategories: version >= 4 ? [.workbench] : nil,
        categorySummaries: version >= 4
          ? [.init(category: .workbench, fileCount: records.count, byteCount: total)] : nil)
      try WorkspaceBackupService().encodeManifest(
        manifest, to: package.appendingPathComponent(WorkspaceBackupService.manifestFileName))
    }
  }
}
