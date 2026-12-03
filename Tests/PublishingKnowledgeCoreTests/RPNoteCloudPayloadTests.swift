import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class RPNoteCloudPayloadTests: XCTestCase {
  func testPersistentStateKeepsAttachmentBaselinesAndZoneRecoveryClearsThem() throws {
    var state = RPNoteCloudPersistentState(boundAccountID: "account", zoneEstablished: true)
    state.attachmentBaselines["att-x"] = .init(noteID: "n", sha256: "s", systemFields: Data([1]))
    let decoded = try JSONDecoder().decode(
      RPNoteCloudPersistentState.self, from: JSONEncoder().encode(state))
    XCTAssertEqual(decoded, state)
    let legacy = try JSONDecoder().decode(
      RPNoteCloudPersistentState.self, from: Data(#"{"initialFetchComplete":true}"#.utf8))
    XCTAssertTrue(legacy.attachmentBaselines.isEmpty)
    XCTAssertTrue(RPNoteCloudBootstrapPolicy.confirmZoneRecovery(state).attachmentBaselines.isEmpty)
    XCTAssertTrue(
      RPNoteCloudBootstrapPolicy.stateForConfirmedAccountChange("other").attachmentBaselines.isEmpty
    )
  }
}
