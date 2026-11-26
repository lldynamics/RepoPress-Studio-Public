import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeImportExecutionTests: XCTestCase {
  func testCancellationStopsFurtherWorkInOnlyItsOwnImport() throws {
    let first = KnowledgeImportExecution()
    let second = KnowledgeImportExecution()
    first.cancel()
    XCTAssertThrowsError(try first.checkCancellation()) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertNoThrow(try second.checkCancellation())
  }

  func testCancelledImportDoesNotDeliverNewProgress() {
    let progress = expectation(description: "Cancelled progress must be ignored")
    progress.isInverted = true
    let execution = KnowledgeImportExecution(progress: { _ in progress.fulfill() })
    execution.cancel()
    execution.report(
      .recognizingPDFPage(
        sourceName: "fixture.pdf", pageNumber: 2, pageCount: 4, isRetry: false
      ))
    wait(for: [progress], timeout: 0.05)
  }
}
