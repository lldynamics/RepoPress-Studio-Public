import Foundation
import XCTest

@testable import PublishingAICore

final class AIChatSurfaceOperationOwnershipPolicyTests: XCTestCase {
  func testInspectorWithoutLocalTaskCannotCancelWindowOperation() {
    XCTAssertFalse(
      AIChatSurfaceOperationOwnershipPolicy.canCancelLocalOperation(
        localTaskExists: false,
        ownerToken: nil
      )
    )
    XCTAssertTrue(
      AIChatSurfaceOperationOwnershipPolicy.canCancelLocalOperation(
        localTaskExists: true,
        ownerToken: UUID()
      )
    )
    XCTAssertFalse(
      AIChatSurfaceOperationOwnershipPolicy.canStartLocalOperation(
        localTaskExists: false,
        globalOperationRunning: true
      )
    )
  }

}
