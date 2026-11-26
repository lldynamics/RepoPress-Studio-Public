import CoreGraphics
import Foundation
import PDFKit
import XCTest
import os

@testable import PublishingKnowledgeCore

final class KnowledgePDFOCRExtractionTests: XCTestCase {
  func testAllFailedPagesReportNativeCausesWithoutDescriptionsOrOriginalContent() throws {
    let secret = "/private/source-path secret OCR content"
    let extractor = extractor { _ in
      throw NSError(
        domain: "TextRecognition.CRImageReaderError", code: 1,
        userInfo: [NSLocalizedDescriptionKey: secret, "text": secret]
      )
    }
    XCTAssertThrowsError(try extract(extractor, pages: 2)) { error in
      guard let failure = error as? KnowledgePDFOCRExtractionFailure else {
        return XCTFail("Expected a diagnosable OCR failure, received \(error)")
      }
      XCTAssertEqual(failure.failedPageCount, 2)
      XCTAssertEqual(failure.diagnostics.count, 2)
      XCTAssertTrue(
        failure.diagnostics.allSatisfy {
          $0.contains("TextRecognition.CRImageReaderError/1")
        })
      XCTAssertFalse(failure.localizedDescription.contains(secret))
    }
  }

  func testPartialFailureKeepsRecognizedPagesAndBoundsDiagnosticDetails() throws {
    var page = 0
    let extractor = extractor { _ in
      page += 1
      if page == 1 { return "已识别的正文" }
      throw NSError(domain: "fixture.native", code: page)
    }
    let result = try extract(extractor, pages: 5)
    XCTAssertEqual(result.sections.map(\.text), ["已识别的正文"])
    XCTAssertEqual(result.sections.first?.locator, "第 1 页（OCR）")
    XCTAssertTrue(result.warnings.contains { $0.contains("4 页 OCR 处理失败") })
    let details = try XCTUnwrap(result.warnings.first { $0.contains("fixture.native/2") })
    XCTAssertTrue(details.contains("fixture.native/4"))
    XCTAssertFalse(details.contains("fixture.native/5"))
  }

  func testCancellationDuringRecognitionStopsBeforeNextPageAndDoesNotBecomeFailure() throws {
    let execution = KnowledgeImportExecution()
    var attempts = 0
    let extractor = extractor { _ in
      attempts += 1
      execution.cancel()
      throw NSError(domain: "fixture.native-cancel", code: 1)
    }
    XCTAssertThrowsError(try extract(extractor, pages: 3, execution: execution)) {
      XCTAssertTrue($0 is CancellationError)
    }
    XCTAssertEqual(attempts, 1)
  }

  func testCancellationRejectsTextReturnedByCurrentPage() throws {
    let execution = KnowledgeImportExecution()
    var attempts = 0
    let extractor = extractor { _ in
      attempts += 1
      execution.cancel()
      return "取消后返回的正文不能进入预览"
    }
    XCTAssertThrowsError(try extract(extractor, pages: 3, execution: execution)) {
      XCTAssertTrue($0 is CancellationError)
    }
    XCTAssertEqual(attempts, 1)
  }

  func testCancellationBeforeFirstPageDoesNotStartRecognition() throws {
    let execution = KnowledgeImportExecution()
    execution.cancel()
    let extractor = extractor { _ in
      XCTFail("Cancelled import must not start recognition")
      return "unexpected"
    }
    XCTAssertThrowsError(try extract(extractor, pages: 2, execution: execution)) {
      XCTAssertTrue($0 is CancellationError)
    }
  }

  func testPageProgressArrivesBeforeRecognitionIncludingFailedPages() throws {
    let observed = ProgressRecorder()
    let execution = KnowledgeImportExecution(progress: { observed.append($0) })
    var page = 0
    let extractor = extractor { _ in
      page += 1
      XCTAssertEqual(
        observed.values.last,
        .recognizingPDFPage(
          sourceName: "fixture.pdf", pageNumber: page, pageCount: 2, isRetry: false
        ))
      if page == 2 { throw NSError(domain: "fixture.native", code: 2) }
      return "可检索正文"
    }
    _ = try extract(extractor, pages: 2, execution: execution)
    XCTAssertEqual(observed.values.count, 2)
  }

  private func extractor(
    recognize: @escaping (PDFPage) throws -> String
  ) -> KnowledgeContentExtractionService {
    KnowledgeContentExtractionService(
      htmlExtractor: { _, _ in throw NSError(domain: "fixture.unexpected-html", code: 1) },
      pdfTextRecognizer: recognize
    )
  }

  private func extract(
    _ extractor: KnowledgeContentExtractionService,
    pages: Int,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeContentExtraction {
    try extractor.extract(
      data: blankPDF(pages: pages), sourceName: "fixture.pdf", fileExtension: "pdf",
      preferredKind: nil, options: KnowledgeImportOptions(), execution: execution
    )
  }

  private func blankPDF(pages: Int) throws -> Data {
    let data = NSMutableData()
    let consumer = try XCTUnwrap(CGDataConsumer(data: data))
    var mediaBox = CGRect(x: 0, y: 0, width: 100, height: 100)
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
    for _ in 0..<pages {
      context.beginPDFPage(nil)
      context.endPDFPage()
    }
    context.closePDF()
    return data as Data
  }
}

private final class ProgressRecorder: Sendable {
  private let stored = OSAllocatedUnfairLock(initialState: [KnowledgeImportProgress]())

  var values: [KnowledgeImportProgress] { stored.withLock { $0 } }

  func append(_ value: KnowledgeImportProgress) { stored.withLock { $0.append(value) } }
}
