import Combine
import Darwin
import Foundation
import PublishingBackupCore
import PublishingCoreSupport
import PublishingDomainContracts
import SQLite3
import XCTest
import os

@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchSafeTerminationTests: XCTestCase {
  func testExternalConflictTerminatesWithLocalRecoveryAndRestoresPendingDraft() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-conflict")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let draft = try await fixture.addDraft(slug: "conflict", body: "Original body")
    let documentURL = try fixture.documentURL(for: draft)
    let externalDocument = "---\ntitle: conflict\nslug: conflict\n---\n\nExternal body\n"
    try externalDocument.write(to: documentURL, atomically: true, encoding: .utf8)

    var localDraft = try XCTUnwrap(fixture.store.drafts.first { $0.id == draft.id })
    localDraft.bodyMarkdown = "Local body that must survive exit"
    fixture.store.updateDraft(localDraft)

    let result = await fixture.store.prepareForSafeTermination()

    XCTAssertEqual(result, .savedLocally(pendingProjectFileCount: 1))
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    XCTAssertEqual(try String(contentsOf: documentURL, encoding: .utf8), externalDocument)
    XCTAssertFalse(fixture.store.flushPendingChanges())
    XCTAssertEqual(try String(contentsOf: documentURL, encoding: .utf8), externalDocument)

    let restarted = makeSafeExitTestStore(persistence: fixture.persistence)
    await restarted.waitForPendingSave()
    XCTAssertEqual(
      restarted.drafts.first(where: { $0.id == draft.id })?.bodyMarkdown,
      "Local body that must survive exit"
    )
    XCTAssertEqual(restarted.siteDraftFileSaveFailureGroups.count, 1)
    let repeatedExit = await restarted.prepareForSafeTermination()
    XCTAssertEqual(repeatedExit, .savedLocally(pendingProjectFileCount: 1))
    XCTAssertTrue(restarted.validatePreparedSafeTermination())
    XCTAssertEqual(
      try String(contentsOf: documentURL, encoding: .utf8),
      externalDocument
    )
  }

  func testInstalledRecoverySnapshotPendingRelaunchSkipsOverwriteAndPassesTermination()
    async throws
  {
    let fixture = try await makeFixture(prefix: "safe-termination-installed-snapshot")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    fixture.store.createDraft()
    XCTAssertTrue(fixture.store.flushPendingChanges())

    let recoverySourceURL = fixture.baseURL.appendingPathComponent("recovery-source.json")
    let snapshot = fixture.persistence.snapshot(from: fixture.store)
    try JSONEncoder.workbench.encode(snapshot).write(to: recoverySourceURL)

    _ = try fixture.store.persistenceStore.installRecoverySnapshot(from: recoverySourceURL)
    XCTAssertTrue(fixture.store.persistenceStore.hasInstalledRecoverySnapshotPendingRelaunch)
    let installedData = try Data(contentsOf: fixture.persistence.fileURL)

    fixture.store.createDraft()
    let result = await fixture.store.prepareForSafeTermination()
    XCTAssertEqual(result, .saved)
    XCTAssertNil(fixture.store.preparedSafeTerminationFailure())
    XCTAssertEqual(try Data(contentsOf: fixture.persistence.fileURL), installedData)
  }

  func testCustomPersistenceDerivesIsolatedSiblingPathsAndEphemeralDefaults() throws {
    let baseURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "custom-persistence-isolation-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: baseURL) }
    try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)

    let persistence = WorkbenchPersistence(
      fileURL: baseURL.appendingPathComponent("workbench.json"))
    let store = WorkbenchStore(
      persistence: persistence,
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let standardizedRoot = baseURL.standardizedFileURL
    XCTAssertEqual(
      store.managedAttachmentFileStore.rootDirectoryURL.deletingLastPathComponent()
        .standardizedFileURL,
      standardizedRoot)
    XCTAssertEqual(
      store.rssReaderFileURL?.deletingLastPathComponent().deletingLastPathComponent()
        .standardizedFileURL,
      standardizedRoot)
    XCTAssertEqual(
      store.workspaceBackupDirectoryURL?.deletingLastPathComponent().standardizedFileURL,
      standardizedRoot)
    XCTAssertEqual(
      store.knowledge.service.rootURL.deletingLastPathComponent().standardizedFileURL,
      standardizedRoot)
    XCTAssertFalse(store.knowledge.allowsCloudTransfers)
  }

  func testPrimarySnapshotFailurePreventsSafeTermination() async throws {
    let baseURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "safe-termination-primary-failure-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: baseURL) }
    try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
    let blockedParent = baseURL.appendingPathComponent("blocked-parent")
    try Data("not a directory".utf8).write(to: blockedParent)
    let persistence = WorkbenchPersistence(
      fileURL: blockedParent.appendingPathComponent("workbench.json"))
    let store = makeSafeExitTestStore(persistence: persistence)
    store.createDraft()

    let result = await store.prepareForSafeTermination()

    guard case .failed = result else {
      return XCTFail("Primary snapshot failure must prevent termination: \(result)")
    }
  }

  func testSafeTerminationSavesEditThatSupersedesInitialCheckpoint() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-checkpoint-edit")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let store = fixture.store
    store.createGeneralDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    await store.waitForPendingSave()

    let lockURL = fixture.persistence.fileURL.deletingPathExtension().appendingPathExtension(
      "store.lock")
    let descriptor = Darwin.open(lockURL.path, O_RDWR | O_CLOEXEC)
    guard descriptor >= 0 else { return XCTFail("Could not open the workspace writer lock") }
    defer { Darwin.close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      return XCTFail("Could not acquire the workspace writer lock")
    }
    let releaseLock = DispatchSemaphore(value: 0)
    // The timeout releases the lock even if a regression blocks MainActor on a synchronous save.
    let unlockTask = Task {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          let releasedByTest = releaseLock.wait(timeout: .now() + 5) == .success
          flock(descriptor, LOCK_UN)
          continuation.resume(returning: releasedByTest)
        }
      }
    }
    let checkpointStarted = expectation(description: "Initial background checkpoint started")
    let observation = store.persistenceStore.$status
      .filter { $0 == "正在后台保存…" }
      .prefix(1)
      .sink { _ in checkpointStarted.fulfill() }
    defer { observation.cancel() }

    let termination = Task { await store.prepareForSafeTermination() }
    await fulfillment(of: [checkpointStarted], timeout: 3)
    XCTAssertTrue(store.isPreparingSafeTermination)
    let body = "Typed during the initial exit checkpoint"
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    let stage = store.stageDraftBody(body, for: draft.id, baseRevision: buffer.revision)
    XCTAssertEqual(stage?.wasAccepted, true)
    releaseLock.signal()
    let releasedByTest = await unlockTask.value
    let result = await termination.value

    XCTAssertTrue(releasedByTest)
    XCTAssertEqual(result, .saved)
    XCTAssertTrue(store.validatePreparedSafeTermination())
    let primary = try fixture.persistence.loadPrimarySnapshot()
    XCTAssertEqual(primary.drafts.first { $0.id == draft.id }?.bodyMarkdown, body)
  }

  func testFormatFifteenDefaultsDeferredProjectWritesAndSixteenRoundTripsThem() throws {
    var profile = SiteProfile.defaultProfile
    profile.name = "Schema test"
    var draft = ArticleDraft.empty(profile: profile)
    draft.slug = "pending"
    draft.recordProjectFile(
      profile: profile, repositoryPath: "content/posts/pending.md", renderedContentDigest: "abc")
    let failure = SiteDraftFileSaveFailure(
      draftID: draft.id,
      profile: profile,
      repositoryPath: "content/posts/pending.md",
      error: SiteDraftFileStoreError.projectFileChangedExternally("content/posts/pending.md")
    )
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [draft],
      releaseRecords: [],
      deferredProjectFileWrites: [failure]
    )

    let roundTripped = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(snapshot))
    XCTAssertEqual(roundTripped.formatVersion, WorkbenchSnapshot.currentFormatVersion)
    XCTAssertEqual(roundTripped.deferredProjectFileWrites, [failure])

    var legacyObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(snapshot)) as? [String: Any])
    legacyObject["formatVersion"] = 15
    legacyObject.removeValue(forKey: "deferredProjectFileWrites")
    let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
    let migrated = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: legacyData)
    XCTAssertEqual(migrated.formatVersion, WorkbenchSnapshot.currentFormatVersion)
    XCTAssertTrue(migrated.deferredProjectFileWrites.isEmpty)
  }

  func testFinalQuitProofRejectsAnEditMadeDuringConfirmation() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-final-edit")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let draft = try await fixture.addDraft(slug: "late-edit", body: "Saved body")
    let result = await fixture.store.prepareForSafeTermination()
    XCTAssertEqual(result, .saved)
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let buffer = fixture.store.draftBodyEditorBuffer(for: draft.id)
    _ = fixture.store.stageDraftBody(
      "Typed while confirming", for: draft.id, baseRevision: buffer.revision)
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    let repeated = await fixture.store.prepareForSafeTermination()
    XCTAssertEqual(repeated, .saved)
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let saved = try XCTUnwrap(fixture.persistence.load())
    XCTAssertEqual(saved.drafts.first { $0.id == draft.id }?.bodyMarkdown, "Typed while confirming")
  }

  func testFinalQuitProofHandlesMultiDraftSessionsAndProfileMaps() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-multi-session")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let firstProfileID = fixture.store.activeProfileID
    let firstDraft = try await fixture.addDraft(slug: "first", body: "First saved body")

    let secondProfile = fixture.store.createProfile(named: "Second safe-exit profile")
    fixture.store.updateActiveProfile {
      $0.localRepositoryRootPath = fixture.repositoryURL.path
      $0.markdownPathPattern = "content/posts/{slug}.md"
    }
    let secondDraft = try await fixture.addDraft(slug: "second", body: "Second saved body")

    fixture.store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: false,
        intervalMinutes: 20,
        fetchBeforeScan: false,
        autoImportRemoteArticles: true
      ),
      for: firstProfileID
    )
    fixture.store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: false,
        intervalMinutes: 45,
        fetchBeforeScan: true,
        autoImportRemoteArticles: false
      ),
      for: secondProfile.id
    )
    fixture.store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: false, intervalMinutes: 20),
      for: firstProfileID
    )
    fixture.store.updateDeploymentPollingSettings(
      DeploymentPollingSettings(isEnabled: false, intervalMinutes: 45),
      for: secondProfile.id
    )
    fixture.store.updateMarkdownEditorSessionState(
      MarkdownEditorSessionState(
        selectedRange: NSRange(location: 1, length: 3),
        editorScrollProgress: 0.25,
        isFindReplacePresented: true,
        findQuery: "first",
        replacementText: "primary"
      ),
      for: firstDraft.id,
      bodyUTF16Count: firstDraft.bodyMarkdown.utf16.count
    )
    fixture.store.updateMarkdownEditorSessionState(
      MarkdownEditorSessionState(
        selectedRange: NSRange(location: 2, length: 2),
        editorScrollProgress: 0.75,
        isFindReplacePresented: true,
        findQuery: "second",
        replacementText: "secondary",
        isFindCaseSensitive: true
      ),
      for: secondDraft.id,
      bodyUTF16Count: secondDraft.bodyMarkdown.utf16.count
    )
    await fixture.store.waitForPendingSave()

    _ = await fixture.store.prepareForSafeTermination()
    let prepared = try XCTUnwrap(fixture.persistence.load())
    XCTAssertEqual(Set(prepared.drafts.map(\.id)), Set([firstDraft.id, secondDraft.id]))
    XCTAssertEqual(
      Set(prepared.markdownEditorSessionStates.keys),
      Set([firstDraft.id, secondDraft.id])
    )
    XCTAssertEqual(
      Set(prepared.repositoryAutoSyncSettingsByProfileID.keys),
      Set([firstProfileID, secondProfile.id])
    )
    XCTAssertEqual(
      Set(prepared.deploymentPollingSettingsByProfileID.keys),
      Set([firstProfileID, secondProfile.id])
    )
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    _ = await fixture.store.prepareForSafeTermination()
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())

    fixture.store.updateMarkdownEditorSessionState(
      MarkdownEditorSessionState(
        selectedRange: NSRange(location: 0, length: 0),
        editorScrollProgress: 1,
        isFindReplacePresented: true,
        findQuery: "changed while confirming",
        replacementText: "secondary",
        isFindCaseSensitive: true
      ),
      for: secondDraft.id,
      bodyUTF16Count: secondDraft.bodyMarkdown.utf16.count
    )
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())

    _ = await fixture.store.prepareForSafeTermination()
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let buffer = fixture.store.draftBodyEditorBuffer(for: firstDraft.id)
    _ = fixture.store.stageDraftBody(
      "First body changed while confirming",
      for: firstDraft.id,
      baseRevision: buffer.revision
    )
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
  }

  func testFinalQuitProofAcceptsUUIDMapReorderingButRejectsChangedDiskBody() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-json-order")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    for index in 0..<3 {
      if index > 0 { fixture.store.createDraft() }
      let draft = try await fixture.addDraft(slug: "order-\(index)", body: "Saved body \(index)")
      fixture.store.updateMarkdownEditorSessionState(
        MarkdownEditorSessionState(findQuery: "query-\(index)"),
        for: draft.id, bodyUTF16Count: draft.bodyMarkdown.utf16.count
      )
    }
    _ = await fixture.store.prepareForSafeTermination()
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self,
      from: Data(contentsOf: fixture.persistence.fileURL))
    let database = try WorkbenchRecordDatabase(
      url: fixture.persistence.recordStoreDirectoryURL
        .appendingPathComponent(manifest.storeID.uuidString).appendingPathComponent(
          "records.sqlite"))
    var rows = try database.records()
    let envelopeIndex = try XCTUnwrap(rows.firstIndex { $0.collection == "workspace" })
    let original = rows[envelopeIndex].data
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
    let pairs = try XCTUnwrap(object["markdownEditorSessionStates"] as? [Any])
    XCTAssertEqual(pairs.count, 6)
    object["markdownEditorSessionStates"] = stride(from: pairs.count - 2, through: 0, by: -2)
      .flatMap { [pairs[$0], pairs[$0 + 1]] }
    let reordered = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    XCTAssertNotEqual(original, reordered)
    let envelope = rows[envelopeIndex]
    rows[envelopeIndex] = WorkbenchStorageRecord(
      collection: envelope.collection,
      id: envelope.id, position: envelope.position, data: reordered)
    _ = try database.replace(with: rows)
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())

    let externalWriter = WorkbenchPersistence(fileURL: fixture.persistence.fileURL)
    var changed = try XCTUnwrap(externalWriter.load())
    changed.drafts[0].bodyMarkdown = "Disk content changed during confirmation"
    _ = try externalWriter.save(changed)
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
  }

  func testMissingProjectStillAllowsExitAfterSavingLocalDraft() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-missing-project")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let draft = try await fixture.addDraft(slug: "missing", body: "Original")
    fixture.store.updateActiveProfile {
      $0.localRepositoryRootPath = fixture.baseURL.appendingPathComponent("missing").path
    }
    var changed = draft
    changed.bodyMarkdown = "Waiting for the disk"
    fixture.store.updateDraft(changed)
    let result = await fixture.store.prepareForSafeTermination()
    XCTAssertEqual(result, .savedLocally(pendingProjectFileCount: 1))
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
  }

  func testRecoveryExportPreservesCurrentBodyWhenPrimarySnapshotCannotBeWritten() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-export")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let retiredFeatureArchivesURL = fixture.persistence.retiredFeatureArchiveDirectoryURL
    try FileManager.default.createDirectory(
      at: retiredFeatureArchivesURL, withIntermediateDirectories: true)
    try Data("retained recovery archive".utf8).write(
      to: retiredFeatureArchivesURL.appendingPathComponent("retired.json")
    )
    fixture.store.createDraft()
    let draft = try XCTUnwrap(fixture.store.selectedDraft)
    let buffer = fixture.store.draftBodyEditorBuffer(for: draft.id)
    _ = fixture.store.stageDraftBody(
      "Recovery package current body", for: draft.id, baseRevision: buffer.revision)
    await fixture.store.waitForPendingSave()
    try FileManager.default.removeItem(at: fixture.persistence.fileURL)
    try FileManager.default.createDirectory(
      at: fixture.persistence.fileURL, withIntermediateDirectories: true)
    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("A directory at the primary snapshot path must prevent normal exit")
    }
    let destination = fixture.baseURL.appendingPathComponent("Emergency.psworkspacebackup")
    let exported = try await fixture.store.exportSafeTerminationRecovery(at: destination)
    XCTAssertEqual(exported, destination)
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let preview = try WorkspaceBackupService().inspectBackup(at: exported)
    XCTAssertEqual(preview.unresolvedAttachmentCount, 0)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: exported.appendingPathComponent(
          WorkspaceBackupService.retiredFeatureArchivesRelativePrefix + "/retired.json"
        ).path))
    let recovered = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from:
        Data(
          contentsOf: exported.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath))
    )
    XCTAssertEqual(
      recovered.drafts.first { $0.id == draft.id }?.bodyMarkdown, "Recovery package current body")
  }

  func testLedgerWriteFailureBlocksNormalExitButRecoveryPackageRetainsEvent() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-ledger-failure")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    _ = await fixture.store.flushOperationLogPersistence()
    let ledgerURL = fixture.persistence.operationLedgerURL
    if FileManager.default.fileExists(atPath: ledgerURL.path) {
      try FileManager.default.removeItem(at: ledgerURL)
    }
    try FileManager.default.createDirectory(at: ledgerURL, withIntermediateDirectories: true)
    let event = WorkbenchOperationEventRecord(
      kind: .workspaceBackupCreated, outcome: .failed, actor: .user)
    _ = fixture.store.recordOperationEvent(event)
    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("A failed ledger write must block normal exit")
    }
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    let exported = try await fixture.store.exportSafeTerminationRecovery(
      at: fixture.baseURL.appendingPathComponent("LedgerRecovery.psworkspacebackup"))
    let ledger = try WorkbenchOperationLedgerPersistence.decodedDocument(
      from:
        Data(
          contentsOf: exported.appendingPathComponent(
            WorkspaceBackupService.operationHistoryRelativePath)))
    XCTAssertTrue(ledger.records.contains { $0.id == event.id })
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
  }

  func testSafeTerminationDrainsLedgerMutationsAcceptedWhileFirstFlushIsBlocked() async throws {
    let ledgerDirectory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "safe-termination-ledger-race")
    defer { try? FileManager.default.removeItem(at: ledgerDirectory) }
    let ledgerURL = ledgerDirectory.appendingPathComponent("operation-log.json")
    let gate = LedgerSaveGate()
    let ledgerPersistence = WorkbenchOperationLedgerPersistence(
      fileURL: ledgerURL,
      hooks: .init(beforeSave: { gate.beforeSave() }))
    let fixture = try await makeFixture(
      prefix: "safe-termination-ledger-race-fixture",
      operationLedgerPersistence: ledgerPersistence)
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }

    gate.arm()
    let first = WorkbenchOperationEventRecord(kind: .siteImport, outcome: .succeeded)
    let second = WorkbenchOperationEventRecord(kind: .workspaceBackupCreated, outcome: .succeeded)
    XCTAssertTrue(fixture.store.recordOperationEvent(first))

    await fixture.store.waitForPendingSiteDraftFileWrites()
    await fixture.store.waitForPendingDraftWordCountRefreshes()
    let mutationTask = Task { @MainActor in
      let reached = await gate.waitForFirstSave()
      XCTAssertTrue(reached, "The first ledger write did not reach the gate.")
      XCTAssertTrue(fixture.store.recordOperationEvent(second))
      gate.releaseFirstSave()
    }
    let result = await fixture.store.prepareForSafeTermination()
    await mutationTask.value
    XCTAssertEqual(result, .saved)
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let durable = try WorkbenchOperationLedgerPersistence.decodedDocument(
      from: Data(contentsOf: ledgerURL))
    XCTAssertEqual(Set(durable.records.map(\.id)), Set([first.id, second.id]))
  }

  func testSafeTerminationBlocksWhenMutationAcceptedDuringFlushCannotBeWritten() async throws {
    let ledgerDirectory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "safe-termination-ledger-race-failure")
    defer { try? FileManager.default.removeItem(at: ledgerDirectory) }
    let ledgerURL = ledgerDirectory.appendingPathComponent("operation-log.json")
    let gate = LedgerSaveGate(failSecondSaveAt: ledgerURL)
    let ledgerPersistence = WorkbenchOperationLedgerPersistence(
      fileURL: ledgerURL,
      hooks: .init(beforeSave: { gate.beforeSave() }))
    let fixture = try await makeFixture(
      prefix: "safe-termination-ledger-race-failure-fixture",
      operationLedgerPersistence: ledgerPersistence)
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }

    gate.arm()
    let first = WorkbenchOperationEventRecord(kind: .siteImport, outcome: .succeeded)
    let second = WorkbenchOperationEventRecord(kind: .workspaceBackupCreated, outcome: .succeeded)
    XCTAssertTrue(fixture.store.recordOperationEvent(first))
    await fixture.store.waitForPendingSiteDraftFileWrites()
    await fixture.store.waitForPendingDraftWordCountRefreshes()
    let mutationTask = Task { @MainActor in
      let reached = await gate.waitForFirstSave()
      XCTAssertTrue(reached, "The first ledger write did not reach the gate.")
      XCTAssertTrue(fixture.store.recordOperationEvent(second))
      gate.releaseFirstSave()
    }
    let result = await fixture.store.prepareForSafeTermination()
    await mutationTask.value
    guard case .failed = result else {
      return XCTFail("A failed write of the latest ledger mutation must block exit")
    }
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
  }

  func testLedgerFlushReturnsFrozenPrefixWhenNewMutationIsAcceptedWhileWriteIsBlocked() async throws
  {
    let ledgerDirectory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "safe-termination-ledger-flush-prefix")
    defer { try? FileManager.default.removeItem(at: ledgerDirectory) }
    let gate = LedgerSaveGate()
    let persistence = WorkbenchOperationLedgerPersistence(
      fileURL: ledgerDirectory.appendingPathComponent("operation-log.json"),
      hooks: .init(beforeSave: { gate.beforeSave() }))
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let history = WorkbenchOperationHistoryStore(persistence: persistence, now: { now })
    let first = WorkbenchOperationEventRecord(
      kind: .siteImport, outcome: .succeeded, occurredAt: now.addingTimeInterval(-1))
    let second = WorkbenchOperationEventRecord(
      kind: .workspaceBackupCreated, outcome: .succeeded, occurredAt: now)

    gate.arm()
    XCTAssertTrue(history.record(first))
    let mutationTask = Task { @MainActor in
      let reached = await gate.waitForFirstSave()
      XCTAssertTrue(reached, "The first ledger write did not reach the gate.")
      _ = history.record(second)
      gate.releaseFirstSave()
    }

    let frozenResult = await history.flush()
    await mutationTask.value
    let frozen = try XCTUnwrap(frozenResult)
    XCTAssertEqual(frozen.records.map(\.id), [first.id])
    XCTAssertEqual(history.records.map(\.id), [second.id, first.id])
    let latestResult = await history.flush()
    let latest = try XCTUnwrap(latestResult)
    XCTAssertEqual(latest.records.map(\.id), [second.id, first.id])
  }

  func testLedgerFlushUntilCurrentDrainsMutationAcceptedWhileWriteIsBlocked() async throws {
    let ledgerDirectory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "safe-termination-ledger-flush-current")
    defer { try? FileManager.default.removeItem(at: ledgerDirectory) }
    let gate = LedgerSaveGate()
    let persistence = WorkbenchOperationLedgerPersistence(
      fileURL: ledgerDirectory.appendingPathComponent("operation-log.json"),
      hooks: .init(beforeSave: { gate.beforeSave() }))
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let history = WorkbenchOperationHistoryStore(persistence: persistence, now: { now })
    let first = WorkbenchOperationEventRecord(
      kind: .siteImport, outcome: .succeeded, occurredAt: now.addingTimeInterval(-1))
    let second = WorkbenchOperationEventRecord(
      kind: .workspaceBackupCreated, outcome: .succeeded, occurredAt: now)

    gate.arm()
    XCTAssertTrue(history.record(first))
    let mutationTask = Task { @MainActor in
      let reached = await gate.waitForFirstSave()
      XCTAssertTrue(reached, "The first ledger write did not reach the gate.")
      _ = history.record(second)
      gate.releaseFirstSave()
    }

    let drained = await history.flushUntilCurrent()
    await mutationTask.value
    let document = try XCTUnwrap(drained)
    XCTAssertEqual(document.records.map(\.id), [second.id, first.id])
    let durable = try WorkbenchOperationLedgerPersistence.decodedDocument(
      from: Data(contentsOf: persistence.fileURL), now: now)
    XCTAssertEqual(durable.records.map(\.id), [second.id, first.id])
  }

  func testJournalWriteFailureCannotBeMistakenForSuccessfulExit() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-journal-failure")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    let draft = try XCTUnwrap(fixture.store.selectedDraft)
    let journalURL = fixture.persistence.draftRecoveryJournalURL
    if FileManager.default.fileExists(atPath: journalURL.path) {
      try FileManager.default.removeItem(at: journalURL)
    }
    try FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)
    let buffer = fixture.store.draftBodyEditorBuffer(for: draft.id)
    _ = fixture.store.stageDraftBody(
      "Unpersisted journal text", for: draft.id, baseRevision: buffer.revision)
    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("A failed recovery journal write must block normal exit")
    }
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    XCTAssertEqual(
      fixture.store.drafts.first { $0.id == draft.id }?.bodyMarkdown, "Unpersisted journal text")
  }

  func testRecoveryPackageWithUnresolvedAttachmentDoesNotPermitExit() async throws {
    let fixture = try await makeFixture(prefix: "safe-termination-missing-attachment")
    defer { try? FileManager.default.removeItem(at: fixture.baseURL) }
    var draft = try XCTUnwrap(fixture.store.selectedDraft)
    draft.attachments = [
      DraftAttachment(
        originalFilename: "missing.pdf", relativePublishPath: "/missing.pdf",
        repositoryPath: "static/missing.pdf")
    ]
    fixture.store.updateDraft(draft)
    do {
      _ = try await fixture.store.exportSafeTerminationRecovery(
        at: fixture.baseURL.appendingPathComponent("Incomplete.psworkspacebackup"))
      XCTFail("Missing attachments must prevent a verified recovery exit")
    } catch {
      XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    }
  }

  @MainActor
  private struct Fixture {
    let baseURL: URL
    let repositoryURL: URL
    let persistence: WorkbenchPersistence
    let store: WorkbenchStore

    func documentURL(for draft: ArticleDraft) throws -> URL {
      repositoryURL.appendingPathComponent(try XCTUnwrap(draft.repositoryPath))
    }

    func addDraft(slug: String, body: String) async throws -> ArticleDraft {
      if store.selectedDraft == nil { store.createDraft() }
      var draft = try XCTUnwrap(store.selectedDraft)
      draft.slug = slug
      draft.title = slug
      draft.bodyMarkdown = body
      store.updateDraft(draft)
      let didWrite = await store.writeSiteDraftToProject(draftID: draft.id)
      XCTAssertTrue(didWrite)
      await store.waitForPendingSiteDraftFileWrites()
      return try XCTUnwrap(store.drafts.first { $0.id == draft.id })
    }
  }

  private func makeFixture(
    prefix: String,
    operationLedgerPersistence: WorkbenchOperationLedgerPersistence? = nil
  ) async throws -> Fixture {
    let baseURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "\(prefix)-\(UUID().uuidString)")
    let repositoryURL = baseURL.appendingPathComponent("repository")
    try FileManager.default.createDirectory(
      at: repositoryURL.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let persistence = WorkbenchPersistence(
      fileURL: baseURL.appendingPathComponent("app-data/workbench.json"))
    _ = try KnowledgeDatabase(
      fileURL: baseURL.appendingPathComponent("app-data/KnowledgeLibrary/library.sqlite"))
    let store = makeSafeExitTestStore(
      persistence: persistence, operationLedgerPersistence: operationLedgerPersistence)
    store.updateActiveProfile {
      $0.localRepositoryRootPath = repositoryURL.path
      $0.markdownPathPattern = "content/posts/{slug}.md"
    }
    await store.waitForPendingSave()
    return Fixture(
      baseURL: baseURL,
      repositoryURL: repositoryURL,
      persistence: persistence,
      store: store
    )
  }
}

@MainActor
func makeSafeExitTestStore(
  persistence: WorkbenchPersistence,
  operationLedgerPersistence: WorkbenchOperationLedgerPersistence? = nil
) -> WorkbenchStore {
  let root = persistence.fileURL.deletingLastPathComponent()
  let defaults = UserDefaults(suiteName: "RepoPress.Tests.SafeExit.\(UUID().uuidString)")!
  let aiKeychain = KeychainTokenStore(
    service: "RepoPress.Tests.SafeExit.\(UUID().uuidString)", accountPrefix: "test", inMemory: true)
  return WorkbenchStore(
    persistence: persistence,
    operationLedgerPersistence: operationLedgerPersistence,
    safeMode: true,
    freshWorkspaceSeedPolicy: .blank,
    knowledgeLibraryService: KnowledgeLibraryService(
      rootURL: root.appendingPathComponent("KnowledgeLibrary")),
    knowledgeStartsAutomaticServices: false,
    managedAttachmentFileStore: ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("ManagedAttachments")),
    rssReaderFileURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
    workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
    keychainTokenStore: aiKeychain,
    aiCredentialStore: AICredentialStore(
      keychainTokenStore: aiKeychain,
      localFileURL: root.appendingPathComponent("ai-credentials.json"), userDefaults: defaults),
    repositoryTokenStore: KeychainTokenStore(
      service: "RepoPress.Tests.SafeExit.Repository", accountPrefix: "test", inMemory: true),
    deploymentTokenStore: KeychainTokenStore(
      service: "RepoPress.Tests.SafeExit.Deployment", accountPrefix: "test", inMemory: true),
    aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
}

private final class LedgerSaveGate: Sendable {
  private struct State {
    var armed = false
    var saveCount = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let firstSaveStarted = DispatchSemaphore(value: 0)
  private let releaseFirst = DispatchSemaphore(value: 0)
  private let failSecondSaveAt: URL?

  init(failSecondSaveAt: URL? = nil) {
    self.failSecondSaveAt = failSecondSaveAt
  }

  func arm() {
    state.withLock { $0.armed = true }
  }

  func beforeSave() {
    let currentSave: Int? = state.withLock {
      guard $0.armed else { return nil }
      $0.saveCount += 1
      return $0.saveCount
    }
    guard let currentSave else { return }

    if currentSave == 1 {
      firstSaveStarted.signal()
      _ = releaseFirst.wait(timeout: .now() + 5)
    } else if currentSave == 2, let failSecondSaveAt {
      try? FileManager.default.removeItem(at: failSecondSaveAt)
      try? FileManager.default.createDirectory(
        at: failSecondSaveAt, withIntermediateDirectories: true)
    }
  }

  func waitForFirstSave(timeout: TimeInterval = 5) async -> Bool {
    await Task.detached { [self] in
      waitForFirstSaveSynchronously(timeout: timeout)
    }.value
  }

  private func waitForFirstSaveSynchronously(timeout: TimeInterval) -> Bool {
    firstSaveStarted.wait(timeout: .now() + timeout) == .success
  }

  func releaseFirstSave() {
    releaseFirst.signal()
  }
}

/// Regression coverage for the exit-only RSS rescue policy.  These tests keep
/// the RSS source synthetic and exercise the same package verifier used by the
/// AppKit quit path.
@MainActor
final class WorkbenchExitRecoveryRSSTests: XCTestCase {
  func testMissingRSSRescueKeepsCurrentBodyAndLedgerAndMarksRSSOmitted() async throws {
    let fixture = try makeFixture(rss: .missing)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    await fixture.store.waitForPendingSave()
    fixture.store.createDraft()
    var draft = try XCTUnwrap(fixture.store.selectedDraft)
    draft.slug = "rescue"
    draft.title = "rescue"
    draft.summary = "rescue metadata"
    draft.tags = ["preserved"]
    draft.assignToGeneralDraft(editingProfileID: fixture.store.activeProfile.id)
    draft.bodyMarkdown = "latest body"
    fixture.store.updateDraft(draft)
    await fixture.store.waitForPendingSave()
    let external = WorkbenchPersistence(fileURL: fixture.persistence.fileURL)
    var changed = try XCTUnwrap(external.load())
    changed.drafts[0].title = "external persistence CAS edit"
    _ = try external.save(changed)
    draft.bodyMarkdown = "latest body after conflict"
    fixture.store.updateDraft(draft)
    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("The original CAS conflict must still block normal exit")
    }
    let orphan = ArticleDraft(
      siteProfileID: fixture.store.activeProfileID,
      title: "recovery-only", slug: "recovery-only", bodyMarkdown: "old")
    fixture.store.draftRecoveryRecords[orphan.id] = DraftRecoveryRecord(
      draft: orphan, recoveredBodyMarkdown: "independent recovery body")
    let event = WorkbenchOperationEventRecord(kind: .workspaceBackupCreated, outcome: .succeeded)
    _ = fixture.store.recordOperationEvent(event)

    let package = try await fixture.store.exportSafeTerminationRecovery(
      at: fixture.root.appendingPathComponent("rescue.psworkspacebackup"))
    let preview = try WorkspaceBackupService().inspectBackup(at: package)
    XCTAssertEqual(preview.unresolvedAttachmentCount, 0)
    XCTAssertTrue(fixture.store.safeTerminationRecoveryOmittedRSS)
    let snapshot = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self,
      from: Data(
        contentsOf: package.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath)))
    let recovered = try XCTUnwrap(snapshot.drafts.first(where: { $0.id == draft.id }))
    XCTAssertEqual(recovered.bodyMarkdown, "latest body after conflict")
    XCTAssertEqual(recovered.title, "rescue")
    XCTAssertEqual(recovered.summary, "rescue metadata")
    XCTAssertEqual(recovered.tags, ["preserved"])
    XCTAssertTrue(snapshot.drafts.contains { $0.bodyMarkdown == "independent recovery body" })
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("A later Quit must retry the original CAS and clear the rescue proof")
    }
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    let ledger = try WorkbenchOperationLedgerPersistence.decodedDocument(
      from: Data(
        contentsOf:
          package.appendingPathComponent(WorkspaceBackupService.operationHistoryRelativePath)))
    XCTAssertTrue(ledger.records.contains(where: { $0.id == event.id }))
    let manifest = try decodeManifest(at: package)
    XCTAssertFalse(Set(manifest.selectedCategories ?? []).contains(.rssReader))
    XCTAssertTrue(Set(manifest.selectedCategories ?? []).contains(.operationHistory))
  }

  func testValidRSSIsIncludedAndOmissionFlagIsFalse() async throws {
    let fixture = try makeFixture(rss: .valid)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let package = try await fixture.store.exportSafeTerminationRecovery(
      at: fixture.root.appendingPathComponent("rss.psworkspacebackup"))
    XCTAssertFalse(fixture.store.safeTerminationRecoveryOmittedRSS)
    let manifest = try decodeManifest(at: package)
    XCTAssertTrue(Set(manifest.selectedCategories ?? []).contains(.rssReader))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: package.appendingPathComponent(
          WorkspaceBackupService.rssDatabaseRelativePath
        ).path))
    let restoredDatabase = try RSSReaderDatabase(
      fileURL: package.appendingPathComponent(
        WorkspaceBackupService.rssDatabaseRelativePath))
    let article = try XCTUnwrap(try restoredDatabase.article(id: "article"))
    XCTAssertEqual(article.title, "Article")
    XCTAssertEqual(article.contentHTML, "body")
  }

  func testOrdinaryBackupStillRejectsMissingRSSSource() throws {
    let fixture = try makeFixture(rss: .missing)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let snapshot = fixture.persistence.snapshot(from: fixture.store)
    XCTAssertThrowsError(
      try WorkspaceBackupService().createBackup(
        at: fixture.root.appendingPathComponent("ordinary.psworkspacebackup"),
        snapshot: snapshot,
        operationHistoryDocument: WorkbenchOperationLedgerDocument(
          retentionPolicy: .forever, records: []),
        knowledgeRootURL: fixture.root.appendingPathComponent("Knowledge"),
        rssDatabaseURL: fixture.rssURL,
        applicationVersion: "test"))
  }

  func testRSSResiduesAreNeverTreatedAsMissing() throws {
    for residue in [
      "reader.sqlite-wal", "reader.sqlite-shm", "reader.sqlite-journal", "reader.json", "RSSMedia",
    ] {
      let fixture = try makeFixture(rss: .residue(residue))
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      XCTAssertThrowsError(try ExitRecoveryRSSPolicy.categories(rssDatabaseURL: fixture.rssURL))
    }
  }

  func testCorruptFutureAndSymlinkRSSAreRejected() async throws {
    for kind in [RSSFixture.invalid, .future, .symlink] {
      let fixture = try makeFixture(rss: kind)
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      do {
        _ = try await fixture.store.exportSafeTerminationRecovery(
          at: fixture.root.appendingPathComponent("invalid.psworkspacebackup"))
        XCTFail("invalid RSS source must block rescue export")
      } catch {
        XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
      }
    }
  }

  func testUnreadableRSSDirectoryIsRejectedAndPermissionsAreRestored() async throws {
    let fixture = try makeFixture(rss: .unreadable)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: fixture.rssURL.deletingLastPathComponent().path)
      try? FileManager.default.removeItem(at: fixture.root)
    }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0], ofItemAtPath: fixture.rssURL.deletingLastPathComponent().path)
    do {
      _ = try await fixture.store.exportSafeTerminationRecovery(
        at: fixture.root.appendingPathComponent("unreadable.psworkspacebackup"))
      XCTFail("unreadable RSS source must block rescue export")
    } catch {
      XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
      XCTAssertFalse(fixture.store.safeTerminationRecoveryOmittedRSS)
    }
  }

  func testOmittedRSSRestorePreservesExistingBytesAndMetadata() async throws {
    let source = try makeFixture(rss: .missing)
    let target = try makeFixture(rss: .valid, initializeKnowledgeSource: false)
    defer {
      try? FileManager.default.removeItem(at: source.root)
      try? FileManager.default.removeItem(at: target.root)
    }
    source.store.createDraft()
    var sourceDraft = try XCTUnwrap(source.store.selectedDraft)
    sourceDraft.title = "restored metadata"
    sourceDraft.summary = "restored summary"
    sourceDraft.bodyMarkdown = "restored body"
    source.store.updateDraft(sourceDraft)
    let sourcePackage = try await source.store.exportSafeTerminationRecovery(
      at: source.root.appendingPathComponent("rescue.psworkspacebackup"))
    let rssBytes = try Data(contentsOf: target.rssURL)
    let rssAttributes = try FileManager.default.attributesOfItem(atPath: target.rssURL.path)
    let persistenceURL = target.root.appendingPathComponent("restore-data/workbench.json")
    _ = try WorkbenchPersistence(fileURL: persistenceURL).save(
      WorkbenchSnapshot(
        profiles: [SiteProfile.defaultProfile], activeProfileID: SiteProfile.defaultProfile.id,
        drafts: [], releaseRecords: []))
    _ = try WorkspaceBackupService().stageRestore(
      from: sourcePackage, persistenceFileURL: persistenceURL)
    let outcome = WorkspaceBackupService.applyPendingRestoreIfNeeded(
      persistenceFileURL: persistenceURL,
      knowledgeRootURL: target.root.appendingPathComponent("Knowledge"),
      rssDatabaseURL: target.rssURL,
      attachmentRootURL: target.root.appendingPathComponent("Attachments"))
    guard case .restored = outcome else { return XCTFail("rescue restore failed: \(outcome)") }
    let restored = try WorkbenchPersistence(fileURL: persistenceURL).loadPrimarySnapshot()
    let restoredDraft = try XCTUnwrap(restored.drafts.first { $0.id == sourceDraft.id })
    XCTAssertEqual(restoredDraft.title, sourceDraft.title)
    XCTAssertEqual(restoredDraft.summary, sourceDraft.summary)
    XCTAssertEqual(restoredDraft.bodyMarkdown, sourceDraft.bodyMarkdown)
    XCTAssertEqual(try Data(contentsOf: target.rssURL), rssBytes)
    let afterAttributes = try FileManager.default.attributesOfItem(atPath: target.rssURL.path)
    XCTAssertEqual(
      afterAttributes[.modificationDate] as? Date, rssAttributes[.modificationDate] as? Date)
  }

  func testInstalledPackageTamperIsRejectedByExitExport() async throws {
    let fixture = try makeFixture(rss: .missing)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let destination = fixture.root.appendingPathComponent("tampered.psworkspacebackup")
    let service = WorkspaceBackupService(
      fileManager: .default,
      restoreMutationHook: { _ in },
      backupCommitHook: {
        let payload = destination.appendingPathComponent(
          WorkspaceBackupService.workbenchRelativePath)
        try? Data("tampered".utf8).write(to: payload)
      })
    do {
      _ = try await fixture.store.exportSafeTerminationRecovery(
        at: destination, backupService: service)
      XCTFail("Installed package tampering must fail closed")
    } catch {
      XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    }
  }

  func testFinalExitRejectsRecoveryPackageDeletedAfterExport() async throws {
    try await assertFinalRecoveryPackageChangeIsRejected { package in
      try FileManager.default.removeItem(at: package)
    }
  }

  func testFinalExitRejectsRecoveryPayloadCorruptedAfterExport() async throws {
    try await assertFinalRecoveryPackageChangeIsRejected { package in
      try Data("corrupted after export".utf8).write(
        to: package.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath))
    }
  }

  func testFinalExitRejectsRecoveryManifestRemovedAfterExport() async throws {
    try await assertFinalRecoveryPackageChangeIsRejected { package in
      try FileManager.default.removeItem(
        at: package.appendingPathComponent(WorkspaceBackupService.manifestFileName))
    }
  }

  func testFinalExitRejectsReplacementWithAnotherValidRecoveryPackage() async throws {
    let original = try makeFixture(rss: .missing)
    let replacement = try makeFixture(rss: .missing)
    defer {
      try? FileManager.default.removeItem(at: original.root)
      try? FileManager.default.removeItem(at: replacement.root)
    }
    original.store.createDraft()
    replacement.store.createDraft()
    let package = try await original.store.exportSafeTerminationRecovery(
      at: original.root.appendingPathComponent("original.psworkspacebackup"))
    XCTAssertTrue(original.store.validatePreparedSafeTermination())
    let other = try await replacement.store.exportSafeTerminationRecovery(
      at: replacement.root.appendingPathComponent("other.psworkspacebackup"))
    try FileManager.default.removeItem(at: package)
    try FileManager.default.copyItem(at: other, to: package)
    _ = try WorkspaceBackupService().inspectBackup(at: package)
    XCTAssertEqual(original.store.preparedSafeTerminationFailure(), .recoveryPackageChanged)
    XCTAssertNotNil(original.store.selectedDraft)
  }

  private func assertFinalRecoveryPackageChangeIsRejected(
    _ mutate: (URL) throws -> Void
  ) async throws {
    let fixture = try makeFixture(rss: .missing)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.store.createDraft()
    let package = try await fixture.store.exportSafeTerminationRecovery(
      at: fixture.root.appendingPathComponent("final-proof.psworkspacebackup"))
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let draft = try XCTUnwrap(fixture.store.selectedDraft)
    try mutate(package)
    let failure = fixture.store.preparedSafeTerminationFailure()
    switch failure {
    case .recoveryPackageUnavailable, .recoveryPackageChanged: break
    default:
      XCTFail(
        "Package validation must not be reported as content changes: \(String(describing: failure))"
      )
    }
    XCTAssertEqual(fixture.store.selectedDraft, draft)
  }

  func testMissingRSSDoesNotExcuseUnresolvedDraftAttachments() async throws {
    let fixture = try makeFixture(rss: .missing)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.store.createDraft()
    var draft = try XCTUnwrap(fixture.store.selectedDraft)
    draft.attachments = [
      DraftAttachment(
        originalFilename: "unavailable.pdf", relativePublishPath: "/unavailable.pdf",
        repositoryPath: "static/unavailable.pdf")
    ]
    fixture.store.updateDraft(draft)
    do {
      _ = try await fixture.store.exportSafeTerminationRecovery(
        at: fixture.root.appendingPathComponent("attachments.psworkspacebackup"))
      XCTFail("Omitting RSS must not permit exit with missing draft attachments")
    } catch {
      XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    }
  }

  func testPreparedExitProofIsInvalidatedByNewBodyAndEvent() async throws {
    let fixture = try makeFixture(rss: .missing)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    fixture.store.createDraft()
    let draft = try XCTUnwrap(fixture.store.selectedDraft)
    let package = try await fixture.store.exportSafeTerminationRecovery(
      at: fixture.root.appendingPathComponent("proof.psworkspacebackup"))
    XCTAssertEqual(package.lastPathComponent, "proof.psworkspacebackup")
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    let buffer = fixture.store.draftBodyEditorBuffer(for: draft.id)
    _ = fixture.store.stageDraftBody("new body", for: draft.id, baseRevision: buffer.revision)
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    _ = try await fixture.store.exportSafeTerminationRecovery(
      at: fixture.root.appendingPathComponent("proof-2.psworkspacebackup"))
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
    _ = fixture.store.recordOperationEvent(
      WorkbenchOperationEventRecord(kind: .siteImport, outcome: .succeeded))
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
  }

  private enum RSSFixture {
    case missing, valid, invalid, future, symlink, unreadable
    case residue(String)
  }

  private struct Fixture {
    let root: URL
    let rssURL: URL
    let store: WorkbenchStore
    let persistence: WorkbenchPersistence
  }

  private func makeFixture(
    rss kind: RSSFixture, initializeKnowledgeSource: Bool = true
  ) throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "exit-rss-\(UUID().uuidString)")
    let rssDirectory = root.appendingPathComponent("RSSReader")
    try FileManager.default.createDirectory(at: rssDirectory, withIntermediateDirectories: true)
    let rssURL = rssDirectory.appendingPathComponent("reader.sqlite")
    switch kind {
    case .missing: break
    case .valid:
      let database = try RSSReaderDatabase(fileURL: rssURL)
      let feed = RSSFeed(title: "Synthetic", url: URL(string: "https://example.com/feed")!)
      try database.upsertFeed(feed)
      try database.upsertArticles([
        RSSArticle(id: "article", feedID: feed.id, title: "Article", contentHTML: "body")
      ])
    case .invalid: try Data("not sqlite".utf8).write(to: rssURL)
    case .future:
      var handle: OpaquePointer?
      XCTAssertEqual(sqlite3_open(rssURL.path, &handle), SQLITE_OK)
      XCTAssertEqual(sqlite3_exec(handle, "PRAGMA user_version = 999;", nil, nil, nil), SQLITE_OK)
      sqlite3_close(handle)
    case .symlink:
      try Data("target".utf8).write(to: root.appendingPathComponent("target.sqlite"))
      try FileManager.default.createSymbolicLink(
        at: rssURL, withDestinationURL: root.appendingPathComponent("target.sqlite"))
    case .unreadable: break
    case .residue(let name):
      try Data("residue".utf8).write(to: rssDirectory.appendingPathComponent(name))
    }
    if initializeKnowledgeSource {
      _ = try KnowledgeDatabase(fileURL: root.appendingPathComponent("Knowledge/library.sqlite"))
    }
    let persistence = WorkbenchPersistence(
      fileURL: root.appendingPathComponent("app-data/workbench.json"))
    let defaults = UserDefaults(suiteName: "ExitRSS.\(UUID().uuidString)")!
    let aiKeychain = KeychainTokenStore(
      service: "ExitRSS.\(UUID().uuidString)", accountPrefix: "test", inMemory: true)
    let store = WorkbenchStore(
      persistence: persistence, safeMode: true, freshWorkspaceSeedPolicy: .blank,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("Knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Attachments")),
      rssReaderFileURL: rssURL,
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: aiKeychain,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeychain,
        localFileURL: root.appendingPathComponent("app-data/ai-credentials.json"),
        userDefaults: defaults),
      repositoryTokenStore: KeychainTokenStore(
        service: "ExitRSSRepo.\(UUID().uuidString)", accountPrefix: "test", inMemory: true),
      deploymentTokenStore: KeychainTokenStore(
        service: "ExitRSSDeploy.\(UUID().uuidString)", accountPrefix: "test", inMemory: true),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    return Fixture(root: root, rssURL: rssURL, store: store, persistence: persistence)
  }

  private func decodeManifest(at package: URL) throws -> WorkspaceBackupManifest {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(
      WorkspaceBackupManifest.self,
      from: Data(
        contentsOf: package.appendingPathComponent(WorkspaceBackupService.manifestFileName)))
  }
}
