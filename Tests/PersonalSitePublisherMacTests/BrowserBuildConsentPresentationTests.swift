import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class BrowserBuildConsentPresentationTests: XCTestCase {
  func testRevokedReviewDeclinesAndNextReviewRequiresItsOwnApproval() async throws {
    _ = NSApplication.shared
    let prompt = BrowserWorkbenchBuildPrompt()
    let firstReady = expectation(description: "First consent view presented")
    var staleApproval: (() -> Void)?
    let first = Task {
      await prompt.review { _, approve in
        staleApproval = approve
        firstReady.fulfill()
        return Text("First review")
      }
    }
    await fulfillment(of: [firstReady], timeout: 3)
    first.cancel()
    let firstResult = await first.value
    XCTAssertFalse(firstResult)
    staleApproval?()

    let secondReady = expectation(description: "Second consent view presented")
    var approval: (() -> Void)?
    let second = Task {
      await BrowserWorkbenchBuildPrompt().review { _, approve in
        approval = approve
        secondReady.fulfill()
        return Text("Second review")
      }
    }
    await fulfillment(of: [secondReady], timeout: 3)
    try XCTUnwrap(approval)()
    let secondResult = await second.value
    XCTAssertTrue(secondResult)
  }
}
