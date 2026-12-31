import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeCloudTransferBoundaryTests: XCTestCase {
  func testOptInsAndSnapshotHistoryAreBoundToBothWorkspaceIdentityAndLocation() {
    let name = "CloudTransferBoundaryTests.\(UUID().uuidString)"
    let defaults = KnowledgeNoteSnapshotPreferences(suiteName: name)
    defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    let sync = "knowledgeNoteICloudSyncEnabled"
    let backup = "knowledgeNoteICloudAutoBackupEnabled"
    let url = "knowledgeNoteICloudSnapshotLastURL"
    let lastAttempt = "knowledgeNoteICloudSnapshotLastAttemptAt"
    defaults.set(true, forKey: sync)
    defaults.set(true, forKey: backup)
    let id = UUID()
    let a = URL(fileURLWithPath: "/synthetic/A")
    let first = defaults.scoped(to: a, workspaceID: id)
    XCTAssertTrue(first.needsCloudPreferenceReview)
    XCTAssertFalse(first.bool(forKey: sync))
    XCTAssertFalse(first.bool(forKey: backup))
    first.set(true, forKey: sync)
    first.set(false, forKey: backup)
    first.set("/synthetic/private", forKey: url)
    first.set(42.0, forKey: lastAttempt)
    let reopened = defaults.scoped(to: a, workspaceID: id)
    XCTAssertFalse(reopened.needsCloudPreferenceReview)
    XCTAssertTrue(reopened.bool(forKey: sync))
    XCTAssertFalse(reopened.bool(forKey: backup))
    XCTAssertEqual(reopened.string(forKey: url), "/synthetic/private")
    XCTAssertEqual(reopened.double(forKey: lastAttempt), 42)
    XCTAssertTrue(defaults.bool(forKey: backup))
    for other in [
      defaults.scoped(to: a, workspaceID: UUID()),
      defaults.scoped(to: URL(fileURLWithPath: "/synthetic/B"), workspaceID: id),
      defaults.scoped(to: a, workspaceID: nil),
    ] {
      XCTAssertFalse(other.bool(forKey: sync))
      XCTAssertFalse(other.bool(forKey: backup))
      XCTAssertNil(other.string(forKey: url))
      XCTAssertEqual(other.double(forKey: lastAttempt), 0)
      XCTAssertTrue(other.needsCloudPreferenceReview)
    }
  }

  func testManualSnapshotDeniesBeforeProviderAccess() throws {
    let service = KnowledgeLibraryService(
      rootURL: URL(fileURLWithPath: "/unused-synthetic"), allowsCloudTransfers: false)
    var calls = 0
    XCTAssertThrowsError(
      try KnowledgeNoteSnapshotBackupService.createICloudSnapshot(
        RPNotePackage(notes: []), service: service,
        directoryProvider: {
          calls += 1
          throw CocoaError(.fileNoSuchFile)
        })
    ) { error in
      XCTAssertEqual((error as NSError).code, CocoaError.featureUnsupported.rawValue)
    }
    XCTAssertEqual(calls, 0)
  }

  func testAutomaticSnapshotDeniesEvenWhenPreferenceEnabled() async throws {
    let name = "CloudTransferBoundaryTests.\(UUID().uuidString)"
    let preferences = KnowledgeNoteSnapshotPreferences(suiteName: name)
    defer { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
    preferences.set(true, forKey: "knowledgeNoteICloudAutoBackupEnabled")
    preferences.set("/unused-synthetic-old-snapshot", forKey: "knowledgeNoteICloudSnapshotLastURL")
    let backup = KnowledgeNoteAutomaticSnapshotBackup(
      preferences: preferences,
      now: {
        XCTFail("Clock must not be accessed")
        return Date()
      },
      directoryProvider: {
        XCTFail("No cloud directory access")
        throw CocoaError(.featureUnsupported)
      },
      snapshotReader: { _ in
        XCTFail("No snapshot reads")
        return .unknown
      },
      uploadStatusReader: { _ in
        XCTFail("No upload queries")
        return .unavailable
      })
    let service = KnowledgeLibraryService(
      rootURL: URL(fileURLWithPath: "/unused-synthetic"), allowsCloudTransfers: false)
    let result = try await backup.createSnapshotIfDue(service: service)
    XCTAssertNil(result)
    XCTAssertEqual(preferences.double(forKey: "knowledgeNoteICloudSnapshotLastAttemptAt"), 0)
  }

  func testProductionDefaultPreservesProviderBehavior() throws {
    let service = KnowledgeLibraryService(rootURL: URL(fileURLWithPath: "/unused-synthetic"))
    XCTAssertTrue(service.allowsCloudTransfers)
    var calls = 0
    XCTAssertThrowsError(
      try KnowledgeNoteSnapshotBackupService.createICloudSnapshot(
        RPNotePackage(notes: []), service: service,
        directoryProvider: {
          calls += 1
          throw CocoaError(.fileNoSuchFile)
        })
    ) { error in
      XCTAssertEqual((error as NSError).code, CocoaError.fileNoSuchFile.rawValue)
    }
    XCTAssertEqual(calls, 1)
  }

  @MainActor
  func testSyncEntrypointsStayDisabledWithoutStartingAutomaticServices() async throws {
    let service = KnowledgeLibraryService(
      rootURL: URL(fileURLWithPath: "/unused-synthetic"), allowsCloudTransfers: false)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    XCTAssertNil(store.startupReloadTask)
    await store.startNoteCloudSync()
    await store.confirmNoteCloudAccountChangeAndStart()
    await store.confirmNoteCloudZoneRecoveryAndStart()
    await store.refreshNoteCloudSync()
    XCTAssertEqual(store.noteCloudSyncStatus, .disabled)
  }
}
