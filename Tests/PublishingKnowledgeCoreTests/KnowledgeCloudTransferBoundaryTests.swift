import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeCloudTransferBoundaryTests: XCTestCase {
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
