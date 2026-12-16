import AppKit
import CoreGraphics
import PDFKit
import Vision
import XCTest
@testable import PublishingKnowledgeCore

final class KnowledgePDFOCRRenderingPolicyTests: XCTestCase {
  func testTargetSizeCapsTheLongestEdgeAt1600Pixels() throws {
    let landscape = try XCTUnwrap(
      KnowledgePDFOCRRenderingPolicy.targetSize(
        for: CGRect(x: 0, y: 0, width: 4_000, height: 2_000)
      )
    )
    XCTAssertEqual(landscape.width, 1_600, accuracy: 0.001)
    XCTAssertEqual(landscape.height, 800, accuracy: 0.001)

    let portrait = try XCTUnwrap(
      KnowledgePDFOCRRenderingPolicy.targetSize(
        for: CGRect(x: 0, y: 0, width: 1_000, height: 5_000)
      )
    )
    XCTAssertEqual(portrait.width, 320, accuracy: 0.001)
    XCTAssertEqual(portrait.height, 1_600, accuracy: 0.001)
  }

  func testRetryUsesSmallerImageWithSameAspectRatio() {
    let bounds = CGRect(x: 0, y: 0, width: 4_000, height: 2_000)
    XCTAssertEqual(
      KnowledgePDFOCRRenderingPolicy.targetSize(for: bounds, retry: true),
      CGSize(width: 1_200, height: 600))
  }

  func testRecoveryUsesAFreshRequestAndPreservesSupportedLanguages() throws {
    let service = KnowledgePDFOCRService()
    let primary = service.recognitionRequest(recoveringFrom: nil)
    let recovery = service.recognitionRequest(recoveringFrom: primary.revision)
    XCTAssertFalse(recovery === primary)
    XCTAssertEqual(recovery.recognitionLevel, .accurate)
    let systemDefault = VNRecognizeTextRequest()
    let languages = ["zh-Hans", "zh-Hant", "en-US"]
    XCTAssertEqual(recovery.revision, systemDefault.revision)
    systemDefault.recognitionLevel = .accurate
    let defaultLanguages = try systemDefault.supportedRecognitionLanguages()
    XCTAssertEqual(recovery.recognitionLanguages, languages.filter(defaultLanguages.contains))
    if systemDefault.revision == VNRecognizeTextRequestRevision3,
      VNRecognizeTextRequest.supportedRevisions.contains(VNRecognizeTextRequestRevision2)
    {
      systemDefault.revision = VNRecognizeTextRequestRevision2
      let supported = try systemDefault.supportedRecognitionLanguages()
      if languages.allSatisfy(supported.contains) {
        XCTAssertEqual(primary.revision, VNRecognizeTextRequestRevision2)
        XCTAssertEqual(primary.recognitionLanguages, languages)
        return
      }
    }
    XCTAssertEqual(primary.revision, recovery.revision)
  }

  func testIncompleteLanguageSupportFallsBackToTheSystemRevision() {
    let request = KnowledgePDFOCRService().recognitionRequest(recoveringFrom: nil) { request in
      if request.revision == VNRecognizeTextRequestRevision2 { return ["en-US"] }
      return ["en-US", "zh-Hant", "zh-Hans"]
    }
    XCTAssertEqual(request.revision, VNRecognizeTextRequest.defaultRevision)
    if request.revision == VNRecognizeTextRequestRevision3 {
      XCTAssertEqual(request.recognitionLanguages, ["zh-Hans", "zh-Hant", "en-US"])
    }
  }

  func testBlankPageSkipsVisionButTinyMarkNearLastEdgeStillReachesIt() throws {
    let bytes = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: 481, height: 280)
    let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
    let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &bounds, nil))
    context.beginPDFPage(nil)
    context.endPDFPage()
    context.beginPDFPage(nil)
    context.setFillColor(gray: 0.96, alpha: 1)
    context.fill(CGRect(x: 480, y: 0, width: 1, height: 1))
    context.endPDFPage()
    context.closePDF()

    let document = try XCTUnwrap(PDFDocument(data: bytes as Data))
    let service = KnowledgePDFOCRService()
    var session = service.makeSession()
    var submitted: [Int] = []
    for index in 0..<2 {
      let text = try service.recognizeText(
        in: XCTUnwrap(document.page(at: index)), pageNumber: index + 1, session: &session,
        perform: { _, _ in submitted.append(index + 1) })
      XCTAssertEqual(text, "")
    }
    XCTAssertEqual(submitted, [2])
  }

  func testNativeFailureDiscardsTheRequestAndReusesOnlyTheSuccessfulRetry() throws {
    let service = KnowledgePDFOCRService()
    var session = service.makeSession()
    let page = InvalidatablePDFPage()
    var attempts: [VNRecognizeTextRequest] = []
    var retries = 0
    for number in 1...2 {
      _ = try service.recognizeText(
        in: page, pageNumber: number, session: &session, onRetry: { retries += 1 },
        perform: { _, request in
          attempts.append(request)
          if attempts.count == 1 {
            throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
          }
        })
    }
    XCTAssertEqual(retries, 1)
    XCTAssertEqual(attempts.count, 3)
    guard attempts.count == 3 else { return }
    XCTAssertFalse(attempts[0] === attempts[1])
    XCTAssertTrue(attempts[1] === attempts[2])
    XCTAssertEqual(attempts[1].revision, VNRecognizeTextRequest.defaultRevision)
  }

  func testEmptyRenderOnRetryRetainsTheInitialFailure() throws {
    let service = KnowledgePDFOCRService()
    var session = service.makeSession()
    let page = InvalidatablePDFPage()
    let failure = NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
    XCTAssertThrowsError(
      try service.recognizeText(
        in: page, pageNumber: 1, session: &session, onRetry: { page.hasBounds = false },
        perform: { _, _ in throw failure })
    ) { error in
      guard let pair = error as? KnowledgePDFOCRRecoveryFailure else {
        return XCTFail("Expected both the native and retry errors.")
      }
      XCTAssertEqual(pair.initialError as NSError, failure)
      XCTAssertEqual((pair.retryError as? CocoaError)?.code, .fileReadCorruptFile)
    }
    let noText = try service.recognizeText(
      in: page, pageNumber: 2, session: &session,
      perform: { _, _ in XCTFail("A page without bounds cannot be recognized.") })
    XCTAssertEqual(noText, "")
  }

  func testTargetSizeRejectsEmptyPageBounds() {
    XCTAssertNil(
      KnowledgePDFOCRRenderingPolicy.targetSize(
        for: CGRect(x: 0, y: 0, width: 0, height: 800)
      )
    )
  }
}

private final class InvalidatablePDFPage: PDFPage {
  var hasBounds = true

  // Retry tests need a visible mark so both attempts reach the recognition handler.
  override func thumbnail(of size: NSSize, for box: PDFDisplayBox) -> NSImage {
    NSImage(size: size, flipped: false) { rect in
      NSColor.white.setFill()
      rect.fill()
      NSColor.black.setFill()
      CGRect(x: 18, y: 18, width: 2, height: 10).fill()
      return true
    }
  }

  override func bounds(for box: PDFDisplayBox) -> CGRect {
    hasBounds ? super.bounds(for: box) : .zero
  }
}
