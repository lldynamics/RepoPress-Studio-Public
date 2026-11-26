import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class CandidateWorkspaceIsolationTests: XCTestCase {
  private let bundleID = "com.jinfang.PersonalSitePublisherMac.exitrescue.isolation-test"

  func testOrdinaryBundleDoesNotEnableCandidateStorage() throws {
    XCTAssertNil(try CandidateWorkspaceIsolation.validatedRoot(bundleID: "production", info: [:]))
  }

  func testCandidateWithoutRootOrMarkerNeverFallsBack() throws {
    XCTAssertThrowsError(
      try CandidateWorkspaceIsolation.validatedRoot(bundleID: bundleID, info: [:]))
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    try FileManager.default.removeItem(
      at: root.appendingPathComponent(CandidateWorkspaceIsolation.markerName))
    XCTAssertThrowsError(try validate(root))
  }

  func testPersistentRootValidationDoesNotResetExistingState() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let file = root.appendingPathComponent("workbench.json")
    let body = Data("synthetic draft sentinel".utf8)
    try body.write(to: file)
    XCTAssertEqual(try validate(root), root)
    XCTAssertEqual(try validate(root), root)
    XCTAssertEqual(try Data(contentsOf: file), body)
  }

  func testWrongIdentityAndSymbolicLinksAreRejected() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    XCTAssertThrowsError(
      try CandidateWorkspaceIsolation.validatedRoot(
        bundleID: "production", info: [CandidateWorkspaceIsolation.rootKey: root.path]))
    XCTAssertThrowsError(
      try CandidateWorkspaceIsolation.validatedRoot(
        bundleID: bundleID + ".other", info: [CandidateWorkspaceIsolation.rootKey: root.path]))
    let outside = root.deletingLastPathComponent().appendingPathComponent("outside")
    try Data("untouched".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("escape"), withDestinationURL: outside)
    XCTAssertThrowsError(try validate(root))
    XCTAssertEqual(try Data(contentsOf: outside), Data("untouched".utf8))
  }

  func testBackgroundTransferSuppressionPreservesSessionAndEditorPreferences() throws {
    let name = "CandidateIsolationTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(true, forKey: "knowledgeNoteICloudSyncEnabled")
    defaults.set(true, forKey: "knowledgeNoteICloudAutoBackupEnabled")
    defaults.set("foreign destination", forKey: "workspaceBackupScheduleV1")
    defaults.set("keep", forKey: "editor-state")
    CandidateWorkspaceIsolation.disableBackgroundTransfers(defaults: defaults)
    XCTAssertFalse(defaults.bool(forKey: "knowledgeNoteICloudSyncEnabled"))
    XCTAssertFalse(defaults.bool(forKey: "knowledgeNoteICloudAutoBackupEnabled"))
    XCTAssertNil(defaults.object(forKey: "workspaceBackupScheduleV1"))
    XCTAssertEqual(defaults.string(forKey: "editor-state"), "keep")
  }

  func testPermissiveWorkspaceIsRejected() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    XCTAssertThrowsError(try validate(root))
  }

  func testPermissiveMarkerIsRejected() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644],
      ofItemAtPath: root.appendingPathComponent(CandidateWorkspaceIsolation.markerName).path)
    XCTAssertThrowsError(try validate(root))
  }

  func testHardlinkedMarkerIsRejected() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    try FileManager.default.linkItem(
      at: root.appendingPathComponent(CandidateWorkspaceIsolation.markerName),
      to: root.deletingLastPathComponent().appendingPathComponent("marker-alias"))
    XCTAssertThrowsError(try validate(root))
  }

  func testNestedHardlinkIsRejectedAndOutsideContentUnchanged() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let outside = root.deletingLastPathComponent().appendingPathComponent("outside")
    let body = Data("synthetic outside sentinel".utf8)
    try body.write(to: outside)
    let nested = root.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.linkItem(at: outside, to: nested.appendingPathComponent("alias"))
    XCTAssertThrowsError(try validate(root))
    XCTAssertEqual(try Data(contentsOf: outside), body)
  }

  @MainActor
  func testLegacyProbeNeverRunsForCandidatesAndPreservesLiveDecision() {
    var calls = 0
    let probe: @MainActor () -> Bool = {
      calls += 1
      return true
    }
    XCTAssertFalse(CandidateWorkspaceIsolation.legacyAvailable(probe, isCandidate: true))
    XCTAssertEqual(calls, 0)
    XCTAssertTrue(CandidateWorkspaceIsolation.legacyAvailable(probe, isCandidate: false))
    XCTAssertEqual(calls, 1)
    XCTAssertFalse(CandidateWorkspaceIsolation.legacyAvailable({ false }, isCandidate: false))
  }

  func testBackgroundServicePolicyDeniesCandidatesAndSafeMode() {
    for candidate in [true, false] {
      for safeMode in [true, false] {
        XCTAssertEqual(
          CandidateWorkspaceIsolation.allowsBackgroundServices(
            isSafeMode: safeMode, isCandidate: candidate), !candidate && !safeMode)
      }
    }
  }

  private func validate(_ root: URL) throws -> URL? {
    try CandidateWorkspaceIsolation.validatedRoot(
      bundleID: bundleID, info: [CandidateWorkspaceIsolation.rootKey: root.path])
  }

  private func fixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
      .appendingPathComponent("synthetic-workspace", isDirectory: true)
      .standardizedFileURL
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let marker = ["bundleIdentifier": bundleID, "purpose": "synthetic-exit-acceptance-v1"]
    try JSONSerialization.data(withJSONObject: marker).write(
      to: root.appendingPathComponent(CandidateWorkspaceIsolation.markerName))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600],
      ofItemAtPath: root.appendingPathComponent(CandidateWorkspaceIsolation.markerName).path)
    return root
  }
}
