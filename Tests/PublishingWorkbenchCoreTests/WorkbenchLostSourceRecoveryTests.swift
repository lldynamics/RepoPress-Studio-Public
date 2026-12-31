import Foundation
import PublishingBackupCore
import PublishingDomainContracts
import XCTest

@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchLostSourceRecoveryTests: XCTestCase {
  func testLostDataRootRetainsBodyAndDoesNotCreateAnEmptyKnowledgeBackup() async throws {
    let fixture = try await makeFixture(withHistoricalAttachment: false)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try FileManager.default.removeItem(at: fixture.dataRoot)

    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("Missing previously saved primary data must block normal termination")
    }
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    XCTAssertFalse(fixture.store.isPreparingSafeTermination)
    let destination = fixture.root.appendingPathComponent("rescue.psworkspacebackup")
    do {
      _ = try await fixture.store.exportSafeTerminationRecovery(at: destination)
      XCTFail("A missing Knowledge source must not become an empty complete recovery package")
    } catch let KnowledgeLibraryBackupError.sourceUnavailable(reason) {
      XCTAssertTrue(reason.contains("library.sqlite"))
      XCTAssertFalse(fixture.store.isPreparingSafeTermination)
      XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    }
    XCTAssertEqual(
      fixture.store.draftBodyEditorBuffer(for: fixture.draftID).bodyMarkdown,
      "Latest synthetic in-memory body")
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: fixture.dataRoot.appendingPathComponent("KnowledgeLibrary/library.sqlite").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    guard case .failed = await fixture.store.prepareForSafeTermination() else {
      return XCTFail("Failed rescue must not turn the missing primary into a saved primary")
    }
    XCTAssertFalse(fixture.store.isPreparingSafeTermination)
  }

  func testMissingHistoricalAttachmentFailsRecoveryWithoutLeavingTheExitGuardBusy() async throws {
    let fixture = try await makeFixture(withHistoricalAttachment: true)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let historicalURL = fixture.dataRoot.appendingPathComponent("historical-only.png")
    try FileManager.default.removeItem(at: historicalURL)
    XCTAssertTrue(try XCTUnwrap(fixture.store.drafts.first).attachments.isEmpty)
    XCTAssertEqual(
      fixture.store.draftVersions.first?.draft.attachments.first?.sourceFilePath, historicalURL.path
    )
    do {
      _ = try await fixture.store.exportSafeTerminationRecovery(
        at: fixture.root.appendingPathComponent("historical-rescue.psworkspacebackup"))
      XCTFail("A missing historical attachment must not be silently discarded")
    } catch let WorkspaceBackupError.attachmentSourceUnavailable(reason) {
      XCTAssertTrue(reason.contains(historicalURL.path))
      XCTAssertFalse(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    XCTAssertFalse(fixture.store.isPreparingSafeTermination)
    XCTAssertFalse(fixture.store.validatePreparedSafeTermination())
    XCTAssertEqual(
      fixture.store.draftBodyEditorBuffer(for: fixture.draftID).bodyMarkdown,
      "Latest synthetic in-memory body")
    XCTAssertEqual(
      fixture.store.draftVersions.first?.draft.attachments.first?.sourceFilePath, historicalURL.path
    )
    let result = await fixture.store.prepareForSafeTermination()
    XCTAssertEqual(result, .saved)
    XCTAssertTrue(fixture.store.validatePreparedSafeTermination())
  }

  func testMissingLocalSourceDoesNotReplaceOrRetireLastVerifiedBackup() async throws {
    let fixture = try await makeFixture(withHistoricalAttachment: true)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let suite = "BackupIntegrity." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let destination = fixture.root.appendingPathComponent("backups", isDirectory: true)
    let scheduler = WorkspaceBackupScheduler(
      store: fixture.store, defaults: defaults, defaultDestinationFolderURL: destination)
    scheduler.setSelectedCategories([.workbench])
    await scheduler.performBackup(isAutomatic: true)
    let original = try XCTUnwrap(scheduler.recentBackups.first)
    let originalSettings = scheduler.settings
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: original.backupURL.path)
    let historicalURL = fixture.dataRoot.appendingPathComponent("historical-only.png")
    try FileManager.default.removeItem(at: historicalURL)
    await scheduler.performBackup(isAutomatic: true)
    XCTAssertEqual(scheduler.statusLevel, .error)
    XCTAssertTrue(scheduler.statusMessage?.contains("Synthetic historical article") == true)
    XCTAssertTrue(scheduler.statusMessage?.contains("historical-only.png") == true)
    XCTAssertFalse(try XCTUnwrap(scheduler.settings.lastError).contains(historicalURL.path))
    XCTAssertEqual(scheduler.settings.lastBackupAt, originalSettings.lastBackupAt)
    XCTAssertEqual(scheduler.settings.lastValidationAt, originalSettings.lastValidationAt)
    XCTAssertEqual(
      scheduler.settings.lastContentFingerprint, originalSettings.lastContentFingerprint)
    XCTAssertEqual(scheduler.latestBackup?.url, original.backupURL)
    XCTAssertEqual(fixture.store.operationHistory.records.first?.outcome, .failed)
    let manual = await fixture.store.createWorkspaceBackup(
      at: original.backupURL, selectedCategories: [.workbench])
    XCTAssertNil(manual)
    let verified = try WorkspaceBackupService().inspectBackup(at: original.backupURL)
    XCTAssertEqual(verified.manifestDigest, original.manifestDigest)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path).count, 1)
    try Data("Recovered bytes".utf8).write(to: historicalURL)
    await scheduler.performBackup(isAutomatic: true)
    XCTAssertEqual(scheduler.statusLevel, .success)
    XCTAssertNil(scheduler.settings.lastError)
    XCTAssertNotEqual(scheduler.latestBackup?.url, original.backupURL)
  }

  func testRemoteMetadataDoesNotBlockBackupAndMissingLocalFilesAreListedTogether() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.title = "Synthetic local source"
    draft.attachments = [
      DraftAttachment(
        originalFilename: "remote.jpg", relativePublishPath: "remote.jpg",
        repositoryPath: "static/remote.jpg", remoteURL: "https://example.test/remote.jpg")
    ]
    var snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    let package = root.appendingPathComponent("remote.psworkspacebackup")
    let preview = try WorkspaceBackupService().createBackup(
      at: package, snapshot: snapshot, knowledgeRootURL: root, applicationVersion: "test",
      selectedCategories: [.workbench])
    XCTAssertEqual(preview.unresolvedAttachmentCount, 1)
    for file in ["missing-one.png", "missing-two.png"] {
      draft.attachments.append(
        DraftAttachment(
          originalFilename: file, relativePublishPath: file, repositoryPath: "static/" + file,
          sourceFilePath: root.appendingPathComponent(file).path))
    }
    snapshot.drafts = [draft]
    snapshot.draftVersions = [DraftVersionSnapshot(draft: draft, reason: .manual)]
    XCTAssertThrowsError(try WorkspaceBackupService().prepareAttachmentSnapshot(snapshot)) {
      error in
      guard case WorkspaceBackupError.attachmentSourceUnavailable(let report) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertTrue(report.contains("2"))
      XCTAssertTrue(report.contains(draft.title))
      XCTAssertEqual(report.components(separatedBy: "missing-one.png").count, 2)
      XCTAssertEqual(report.components(separatedBy: "missing-two.png").count, 2)
      XCTAssertFalse(report.contains("remote.jpg"))
    }
  }

  func testManualBackupAllowsMissingHistoricalAttachmentWhenRequested() async throws {
    let fixture = try await makeFixture(withHistoricalAttachment: true)
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let historicalURL = fixture.dataRoot.appendingPathComponent("historical-only.png")
    try FileManager.default.removeItem(at: historicalURL)

    let destination = fixture.root.appendingPathComponent("manual.psworkspacebackup")
    let snapshot = fixture.store.persistenceStore.persistence.snapshot(from: fixture.store)
    let preview = try WorkspaceBackupService().createBackup(
      at: destination,
      snapshot: snapshot,
      knowledgeRootURL: fixture.dataRoot.appendingPathComponent("KnowledgeLibrary"),
      applicationVersion: "test",
      allowsMissingAttachmentSources: true
    )
    XCTAssertEqual(preview.unresolvedAttachmentCount, 1)
  }

  private struct Fixture {
    let root: URL
    let dataRoot: URL
    let store: WorkbenchStore
    let draftID: UUID
  }

  private func makeFixture(withHistoricalAttachment: Bool) async throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "lost-source-recovery-\(UUID().uuidString)", isDirectory: true)
    let dataRoot = root.appendingPathComponent("data", isDirectory: true)
    try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
    let knowledge = KnowledgeLibraryService(
      rootURL: dataRoot.appendingPathComponent("KnowledgeLibrary"))
    _ = try knowledge.createFolder(name: "Previously committed synthetic knowledge")
    let profile = SiteProfile.defaultProfile
    var draft = ArticleDraft.empty(profile: profile)
    draft.bodyMarkdown = "Previously persisted synthetic body"
    var versions: [DraftVersionSnapshot] = []
    if withHistoricalAttachment {
      let file = dataRoot.appendingPathComponent("historical-only.png")
      try Data("Synthetic attachment bytes".utf8).write(to: file)
      var history = draft
      history.title = "Synthetic historical article"
      history.attachments = [
        DraftAttachment(
          originalFilename: file.lastPathComponent,
          relativePublishPath: "historical-only.png",
          repositoryPath: "static/historical-only.png", sourceFilePath: file.path)
      ]
      versions = [DraftVersionSnapshot(draft: history, reason: .manual)]
    }
    let persistence = WorkbenchPersistence(
      fileURL: dataRoot.appendingPathComponent("workbench.json"))
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile], activeProfileID: profile.id, drafts: [draft],
        draftVersions: versions, releaseRecords: []))
    let store = makeSafeExitTestStore(persistence: persistence)
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    let staged = try XCTUnwrap(
      store.stageDraftBody(
        "Latest synthetic in-memory body", for: draft.id, baseRevision: buffer.revision))
    XCTAssertTrue(staged.wasAccepted)
    await store.waitForPendingSave()
    await store.waitForPendingSiteDraftFileWrites()
    await store.waitForPendingDraftWordCountRefreshes()
    _ = await store.flushOperationLogPersistence()
    return Fixture(root: root, dataRoot: dataRoot, store: store, draftID: draft.id)
  }
}
