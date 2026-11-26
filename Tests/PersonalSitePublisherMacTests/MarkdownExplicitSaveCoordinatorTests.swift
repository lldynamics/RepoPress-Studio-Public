import Foundation
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownExplicitSaveCoordinatorTests: XCTestCase {
  func testSaveCompletionIsPublishedOnlyAfterTheCheckpointFinishes() async {
    let draftID = UUID()
    let coordinator = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID)
    let started = expectation(description: "Saving started")
    var continuation: CheckedContinuation<Bool, Never>?
    var results: [Bool] = []
    coordinator.saveExplicitly(for: draftID) {
      await withCheckedContinuation {
        continuation = $0
        started.fulfill()
      }
    } completion: {
      results.append($0)
    }
    await fulfillment(of: [started], timeout: 2)
    XCTAssertTrue(results.isEmpty)
    continuation?.resume(returning: true)
    await coordinator.waitForExplicitSave()
    XCTAssertEqual(results, [true])
  }

  func testDraftSwitchRejectsOutgoingSaveFeedback() async {
    let draftID = UUID()
    let coordinator = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID)
    let started = expectation(description: "Saving started")
    let finished = expectation(description: "Outgoing checkpoint completed")
    var continuation: CheckedContinuation<Bool, Never>?
    var results: [Bool] = []
    coordinator.saveExplicitly(for: draftID) {
      let result = await withCheckedContinuation {
        continuation = $0
        started.fulfill()
      }
      finished.fulfill()
      return result
    } completion: {
      results.append($0)
    }
    await fulfillment(of: [started], timeout: 2)
    coordinator.activate(for: UUID())
    continuation?.resume(returning: true)
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertTrue(results.isEmpty)
  }

  func testPreflightRejectedSaveSuppressesEarlierSuccessfulCheckpointFeedback() async {
    let draftID = UUID()
    let coordinator = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID)
    let started = expectation(description: "First save started")
    let finished = expectation(description: "First save returned success after cancellation")
    var continuation: CheckedContinuation<Bool, Never>?
    var results: [Bool] = []
    coordinator.saveExplicitly(for: draftID) {
      let result = await withCheckedContinuation {
        continuation = $0
        started.fulfill()
      }
      XCTAssertTrue(Task.isCancelled)
      finished.fulfill()
      return result
    } completion: {
      results.append($0)
    }
    await fulfillment(of: [started], timeout: 2)

    // The next command fails its local preflight and never starts another save task.
    coordinator.cancelExplicitSave()
    continuation?.resume(returning: true)
    await fulfillment(of: [finished], timeout: 2)

    XCTAssertTrue(results.isEmpty)
  }

  func testOlderRequestCannotOverwriteReplacementSaveFeedback() async {
    let draftID = UUID()
    let coordinator = MacMarkdownEditorSessionSaveCoordinator(draftID: draftID)
    let started = expectation(description: "First save started")
    let finished = expectation(description: "First save completed late")
    var continuation: CheckedContinuation<Bool, Never>?
    var results: [Bool] = []
    coordinator.saveExplicitly(for: draftID) {
      let result = await withCheckedContinuation {
        continuation = $0
        started.fulfill()
      }
      finished.fulfill()
      return result
    } completion: {
      results.append($0)
    }
    await fulfillment(of: [started], timeout: 2)
    coordinator.saveExplicitly(for: draftID) {
      true
    } completion: {
      results.append($0)
    }
    await coordinator.waitForExplicitSave()
    continuation?.resume(returning: false)
    await fulfillment(of: [finished], timeout: 2)
    XCTAssertEqual(results, [true])
    coordinator.deactivate()
    coordinator.saveExplicitly(for: draftID) {
      XCTFail("Inactive editor")
      return false
    } completion: {
      _ in
      XCTFail("Inactive editor received feedback")
    }
  }
}
