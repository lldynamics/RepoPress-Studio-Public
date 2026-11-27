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
