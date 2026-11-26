import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgePDFOCRRecoveryTests: XCTestCase {
  func testSuccessfulRecognitionDoesNotRetry() throws {
    var attempts = 0
    let text = try KnowledgePDFOCRRecoveryPolicy.perform {
      attempts += 1
      return "知识管理 阅读笔记"
    }

    XCTAssertEqual(text, "知识管理 阅读笔记")
    XCTAssertEqual(attempts, 1)
  }

  func testInitialNativeCodeOneFailureGetsOneRecoveryAttempt() throws {
    let initialError = nativeError(code: 1)
    var attempts = 0
    let text = try KnowledgePDFOCRRecoveryPolicy.perform {
      attempts += 1
      if attempts == 1 { throw initialError }
      return "知識管理 閱讀筆記"
    }

    XCTAssertEqual(text, "知識管理 閱讀筆記")
    XCTAssertEqual(attempts, 2)
  }

  func testPersistentNativeFailureStopsAfterTwoAttemptsAndPreservesBothErrors() throws {
    let initialError = nativeError(code: 1, marker: "initial")
    let retryError = nativeError(code: 1, marker: "retry")
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform { () throws -> String in
        attempts += 1
        throw attempts == 1 ? initialError : retryError
      }
    ) { error in
      guard let failure = error as? KnowledgePDFOCRRecoveryFailure else {
        return XCTFail("Expected both OCR errors, received \(error)")
      }
      XCTAssertTrue((failure.initialError as NSError) === initialError)
      XCTAssertTrue((failure.retryError as NSError) === retryError)
      XCTAssertEqual(
        KnowledgePDFOCRRecoveryPolicy.diagnosticSummary(for: failure),
        "TextRecognition.CRImageReaderError/1; TextRecognition.CRImageReaderError/1"
      )
    }
    XCTAssertEqual(attempts, 2)
  }

  func testDifferentRecoveryFailurePreservesInitialAndFinalCauses() {
    let initialError = nativeError(code: 1)
    let retryError = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform { () throws -> String in
        attempts += 1
        throw attempts == 1 ? initialError : retryError
      }
    ) { error in
      guard let failure = error as? KnowledgePDFOCRRecoveryFailure else {
        return XCTFail("Expected both OCR errors, received \(error)")
      }
      XCTAssertTrue((failure.initialError as NSError) === initialError)
      XCTAssertTrue((failure.retryError as NSError) === retryError)
    }
    XCTAssertEqual(attempts, 2)
  }

  func testNativeCodeNineIsNotRetriedOrReplaced() {
    assertNoRetry(for: nativeError(code: 9))
  }

  func testOtherDomainsWithCodeOneAreNotRetriedOrReplaced() {
    assertNoRetry(for: NSError(domain: NSCocoaErrorDomain, code: 1))
  }

  func testUnderlyingNativeCodeOneDoesNotBroadenRecoveryToOtherErrors() {
    assertNoRetry(
      for: NSError(
        domain: NSCocoaErrorDomain,
        code: NSFileReadNoPermissionError,
        userInfo: [NSUnderlyingErrorKey: nativeError(code: 1)]
      )
    )
  }

  func testEmptySuccessfulRecognitionDoesNotRetry() throws {
    var attempts = 0
    let text = try KnowledgePDFOCRRecoveryPolicy.perform {
      attempts += 1
      return ""
    }

    XCTAssertEqual(text, "")
    XCTAssertEqual(attempts, 1)
  }

  func testRetryProgressPrecedesTheSingleFreshAttempt() throws {
    var events: [String] = []
    let text = try KnowledgePDFOCRRecoveryPolicy.perform(
      onRetry: { events.append("retry") },
      {
        events.append("attempt")
        if events.count == 1 { throw nativeError(code: 1) }
        return "已恢复"
      })
    XCTAssertEqual(text, "已恢复")
    XCTAssertEqual(events, ["attempt", "retry", "attempt"])
  }

  func testCancellationFromRetryProgressPreventsFreshAttempt() {
    var cancelled = false
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform(
        checkCancellation: { if cancelled { throw CancellationError() } },
        onRetry: { cancelled = true }
      ) { () throws -> String in
        attempts += 1
        throw nativeError(code: 1)
      }
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(attempts, 1)
  }

  func testCancellationBeforeRecognitionDoesNotMakeAnyAttempt() {
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform(
        checkCancellation: { throw CancellationError() }
      ) {
        attempts += 1
        return "unexpected"
      }
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(attempts, 0)
  }

  func testCancellationDuringFailedAttemptPreventsRecovery() async throws {
    let error = nativeError(code: 1)
    let task = Task.detached {
      var attempts = 0
      do {
        _ = try KnowledgePDFOCRRecoveryPolicy.perform { () throws -> String in
          attempts += 1
          withUnsafeCurrentTask { $0?.cancel() }
          throw error
        }
        XCTFail("Cancelled recognition must throw")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
      return attempts
    }

    let attempts = await task.value
    XCTAssertEqual(attempts, 1)
  }

  func testCancellationAfterSuccessfulAttemptDoesNotReturnText() {
    var isCancelled = false
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform(
        checkCancellation: { if isCancelled { throw CancellationError() } }
      ) {
        attempts += 1
        isCancelled = true
        return "must not be returned"
      }
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(attempts, 1)
  }

  func testCancellationFromRecoveryIsNotWrappedAsOCRFailure() {
    let initialError = nativeError(code: 1)
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform { () throws -> String in
        attempts += 1
        if attempts == 1 { throw initialError }
        throw CancellationError()
      }
    ) { XCTAssertTrue($0 is CancellationError) }
    XCTAssertEqual(attempts, 2)
  }

  private func nativeError(code: Int, marker: String = "fixture") -> NSError {
    NSError(
      domain: "TextRecognition.CRImageReaderError",
      code: code,
      userInfo: ["fixture": marker]
    )
  }

  private func assertNoRetry(
    for expectedError: NSError, file: StaticString = #filePath, line: UInt = #line
  ) {
    var attempts = 0
    XCTAssertThrowsError(
      try KnowledgePDFOCRRecoveryPolicy.perform { () throws -> String in
        attempts += 1
        throw expectedError
      },
      file: file,
      line: line
    ) { XCTAssertTrue(($0 as NSError) === expectedError, file: file, line: line) }
    XCTAssertEqual(attempts, 1, file: file, line: line)
  }
}
