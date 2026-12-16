import AppKit
import Foundation
import PDFKit
import Vision
import os

private let knowledgePDFOCRLogger = Logger(subsystem: "com.repopress", category: "PDFOCR")

package struct KnowledgePDFOCRService: Sendable {
  package init() {}

  package func makeSession() -> Session { Session() }

  /// Requests are reused serially within one import, never across concurrent PDFs.
  package struct Session {
    fileprivate var request: VNRecognizeTextRequest?
    fileprivate var firstHandler: VNImageRequestHandler?

    package init() {}
  }

  func recognizeText(
    in page: PDFPage,
    pageNumber: Int,
    session: inout Session,
    execution: KnowledgeImportExecution? = nil,
    onRetry: () -> Void = {},
    perform: (VNImageRequestHandler, VNRecognizeTextRequest) throws -> Void = {
      try $0.perform([$1])
    }
  ) throws -> String {
    try Task.checkCancellation()
    var retry = false
    var failedRevision: Int?
    return try KnowledgePDFOCRRecoveryPolicy.perform(
      checkCancellation: {
        try Task.checkCancellation()
        try execution?.checkCancellation()
      },
      onRetry: {
        retry = true
        onRetry()
      },
      {
        try autoreleasepool {
          // Retry only the failed page, with a fresh request and a smaller image.
          let start = ProcessInfo.processInfo.systemUptime
          guard let image = try renderedImage(for: page, retry: retry) else {
            if retry { throw CocoaError(.fileReadCorruptFile) }
            return ""
          }
          // An empty page must not hold up the entire repair preview while Vision loads.
          // A smaller retry can lose fine marks, so it cannot establish that a page is blank.
          if !retry, KnowledgePDFOCRRenderingPolicy.isSolidWhite(image) { return "" }
          let rendered = ProcessInfo.processInfo.systemUptime
          defer {
            let renderMS = Int((rendered - start) * 1_000)
            let recognizeMS = Int((ProcessInfo.processInfo.systemUptime - rendered) * 1_000)
            knowledgePDFOCRLogger.debug(
              "OCR page=\(pageNumber) retry=\(retry) renderMS=\(renderMS) recognizeMS=\(recognizeMS)"
            )
          }
          let request = session.request ?? recognitionRequest(recoveringFrom: failedRevision)
          let handler = VNImageRequestHandler(cgImage: image, options: [:])
          try Task.checkCancellation()
          try execution?.checkCancellation()
          do {
            try perform(handler, request)
          } catch {
            failedRevision = request.revision
            session.request = nil
            throw error
          }
          try execution?.checkCancellation()
          try Task.checkCancellation()
          session.request = request
          if session.firstHandler == nil { session.firstHandler = handler }

          let observations = KnowledgeOCRReadingOrder.ordered(
            request.results ?? [],
            minimumLineTolerance: 0.02
          )
          return
            observations
            .compactMap { $0.topCandidates(1).first?.string.trimmedForPublishing.nilIfEmpty }
            .joined(separator: "\n")
        }
      }
    )
  }

  func recognitionRequest(
    recoveringFrom failedRevision: Int?,
    languages: (VNRecognizeTextRequest) throws -> [String] = {
      try $0.supportedRecognitionLanguages()
    }
  ) -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    var supportedLanguages: [String]?
    // Revision 3 may recognize the first page and leave subsequent requests
    // unable to load the model, even with a new handler. Pick the compatible
    // revision before the first page and retry a failed request on the default.
    if request.revision == VNRecognizeTextRequestRevision3,
      failedRevision != VNRecognizeTextRequestRevision2,
      VNRecognizeTextRequest.supportedRevisions.contains(VNRecognizeTextRequestRevision2)
    {
      request.revision = VNRecognizeTextRequestRevision2
      if let supported = try? languages(request), preferredLanguages.allSatisfy(supported.contains)
      {
        supportedLanguages = supported
      } else {
        request.revision = VNRecognizeTextRequestRevision3
      }
    }
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = false
    request.minimumTextHeight = 0.006

    if let supportedLanguages = supportedLanguages ?? (try? languages(request)) {
      let supportedPreferredLanguages = preferredLanguages.filter(supportedLanguages.contains)
      if !supportedPreferredLanguages.isEmpty {
        request.recognitionLanguages = supportedPreferredLanguages
      }
    }
    return request
  }

  private func renderedImage(for page: PDFPage, retry: Bool) throws -> CGImage? {
    try Task.checkCancellation()
    let bounds = page.bounds(for: .mediaBox)
    guard let targetSize = KnowledgePDFOCRRenderingPolicy.targetSize(for: bounds, retry: retry)
    else {
      return nil
    }
    let thumbnail = page.thumbnail(of: targetSize, for: .mediaBox)
    try Task.checkCancellation()
    var proposedRect = NSRect(origin: .zero, size: thumbnail.size)
    let image = thumbnail.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
    try Task.checkCancellation()
    return image
  }
}

/// Recovery for the specific native failure seen on initial Chinese recognition.
/// Code 1 is not proof of a transient error, so recovery is limited to one fresh
/// request for the same page; persistent failures remain failures with both causes.
enum KnowledgePDFOCRRecoveryPolicy {
  static func perform<Output>(
    checkCancellation: () throws -> Void = { try Task.checkCancellation() },
    onRetry: () -> Void = {},
    _ recognize: () throws -> Output
  ) throws -> Output {
    try checkCancellation()
    let initialError: any Error
    do {
      let result = try recognize()
      try checkCancellation()
      return result
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try checkCancellation()
      let nativeError = error as NSError
      guard nativeError.domain == "TextRecognition.CRImageReaderError", nativeError.code == 1 else {
        throw error
      }
      initialError = error
    }

    knowledgePDFOCRLogger.info("Retrying a PDF page after a Vision text recognition error.")
    try checkCancellation()
    onRetry()
    try checkCancellation()
    do {
      let result = try recognize()
      try checkCancellation()
      return result
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try checkCancellation()
      let failure = KnowledgePDFOCRRecoveryFailure(initialError: initialError, retryError: error)
      let diagnostic = diagnosticSummary(for: failure)
      knowledgePDFOCRLogger.error("PDF OCR retry failed: \(diagnostic, privacy: .private)")
      throw failure
    }
  }

  static func diagnosticSummary(for error: any Error) -> String {
    if let failure = error as? KnowledgePDFOCRRecoveryFailure {
      return
        "\(diagnosticSummary(for: failure.initialError)); \(diagnosticSummary(for: failure.retryError))"
    }
    let nativeError = error as NSError
    return "\(nativeError.domain)/\(nativeError.code)"
  }
}

struct KnowledgePDFOCRRecoveryFailure: Error {
  let initialError: any Error
  let retryError: any Error
}

enum KnowledgePDFOCRRenderingPolicy {
  static let maximumDimension: CGFloat = 1_600

  /// Check every pixel of the same bitmap we would send to Vision. Row padding is
  /// unspecified. Even a single nonwhite pixel or an unfamiliar format needs OCR.
  static func isSolidWhite(_ image: CGImage) -> Bool {
    let stride = image.bytesPerRow
    guard image.colorSpace?.model == .rgb, image.bitsPerComponent == 8,
      image.bitsPerPixel == 32, image.width > 0, image.height > 0,
      image.width <= stride / 4, let data = image.dataProvider?.data,
      image.height <= CFDataGetLength(data) / stride
    else { return false }
    let rowBytes = image.width * 4
    return withExtendedLifetime(data) {
      guard let pixels = CFDataGetBytePtr(data) else { return false }
      for y in 0..<image.height {
        let row = pixels.advanced(by: y * stride)
        // The first byte must be white and every following byte must equal its predecessor.
        if row[0] != 255 || memcmp(row, row.advanced(by: 1), rowBytes - 1) != 0 { return false }
      }
      return true
    }
  }

  static func targetSize(for bounds: CGRect, retry: Bool = false) -> CGSize? {
    guard bounds.width > 0, bounds.height > 0 else { return nil }

    let edge = retry ? maximumDimension * 0.75 : maximumDimension
    let scale = min(3, edge / max(bounds.width, bounds.height))
    return CGSize(
      width: max(1, bounds.width * scale),
      height: max(1, bounds.height * scale)
    )
  }
}

/// Strictly transitive reading-order clustering for Vision text boxes.
/// Sorts strictly by `maxY` descending first, then groups observations on the
/// same visual line and sorts each line strictly by `minX` ascending.
enum KnowledgeOCRReadingOrder {
  static func ordered<Item>(
    _ items: [Item],
    minimumLineTolerance: CGFloat = 0.012,
    boundingBox: (Item) -> CGRect
  ) -> [Item] {
    guard items.count > 1 else { return items }
    let byTop = items.sorted { lhs, rhs in
      let lhsBox = boundingBox(lhs)
      let rhsBox = boundingBox(rhs)
      if lhsBox.maxY != rhsBox.maxY { return lhsBox.maxY > rhsBox.maxY }
      return lhsBox.minX < rhsBox.minX
    }
    var lines: [(anchorY: CGFloat, tolerance: CGFloat, items: [Item])] = []
    for item in byTop {
      let box = boundingBox(item)
      let itemTolerance = max(minimumLineTolerance, box.height * 0.45)
      if let lastIndex = lines.indices.last,
        abs(box.maxY - lines[lastIndex].anchorY) <= max(lines[lastIndex].tolerance, itemTolerance)
      {
        lines[lastIndex].items.append(item)
      } else {
        lines.append((anchorY: box.maxY, tolerance: itemTolerance, items: [item]))
      }
    }
    return lines.flatMap { line in
      line.items.sorted { lhs, rhs in
        let lhsBox = boundingBox(lhs)
        let rhsBox = boundingBox(rhs)
        if lhsBox.minX != rhsBox.minX { return lhsBox.minX < rhsBox.minX }
        return lhsBox.maxY > rhsBox.maxY
      }
    }
  }

  static func ordered(
    _ observations: [VNRecognizedTextObservation],
    minimumLineTolerance: CGFloat = 0.012
  ) -> [VNRecognizedTextObservation] {
    ordered(observations, minimumLineTolerance: minimumLineTolerance, boundingBox: \.boundingBox)
  }
}
