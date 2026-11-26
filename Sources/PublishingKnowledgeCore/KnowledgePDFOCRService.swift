import AppKit
import Foundation
import PDFKit
import Vision
import os

private let knowledgePDFOCRLogger = Logger(subsystem: "com.repopress", category: "PDFOCR")

package struct KnowledgePDFOCRService: Sendable {
  package init() {}

  package func makeSession() -> Session { Session() }

  /// Scoped to one PDF import so Vision's first successful recognition stays
  /// alive while later pages are processed in separate autorelease pools.
  package struct Session {
    private var firstRequest: VNRecognizeTextRequest?
    private var firstHandler: VNImageRequestHandler?

    package init() {}

    fileprivate mutating func retainFirstRecognition(
      request: VNRecognizeTextRequest,
      handler: VNImageRequestHandler
    ) {
      guard firstRequest == nil else { return }
      firstRequest = request
      firstHandler = handler
    }
  }

  func recognizeText(
    in page: PDFPage,
    session: inout Session,
    execution: KnowledgeImportExecution? = nil,
    onRetry: () -> Void = {}
  ) throws -> String {
    try Task.checkCancellation()
    guard let image = try renderedImage(for: page) else { return "" }
    try Task.checkCancellation()
    return try KnowledgePDFOCRRecoveryPolicy.perform(
      checkCancellation: {
        try Task.checkCancellation()
        try execution?.checkCancellation()
      },
      onRetry: onRetry,
      {
        // A failed Vision request is not reused. Keep the rendered input identical
        // and drain failed request/handler intermediates before the single retry.
        try autoreleasepool {
          let request = recognitionRequest()
          let handler = VNImageRequestHandler(cgImage: image, options: [:])
          try Task.checkCancellation()
          try execution?.checkCancellation()
          try handler.perform([request])
          try execution?.checkCancellation()
          session.retainFirstRecognition(request: request, handler: handler)
          try Task.checkCancellation()

          let observations = (request.results ?? []).sorted { lhs, rhs in
            let verticalDistance = abs(lhs.boundingBox.maxY - rhs.boundingBox.maxY)
            if verticalDistance > 0.02 {
              return lhs.boundingBox.maxY > rhs.boundingBox.maxY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
          }
          return
            observations
            .compactMap { $0.topCandidates(1).first?.string.trimmedForPublishing.nilIfEmpty }
            .joined(separator: "\n")
        }
      }
    )
  }

  private func recognitionRequest() -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.automaticallyDetectsLanguage = false
    request.minimumTextHeight = 0.006

    let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US"]
    if let supportedLanguages = try? request.supportedRecognitionLanguages() {
      let supportedPreferredLanguages = preferredLanguages.filter(supportedLanguages.contains)
      if !supportedPreferredLanguages.isEmpty {
        request.recognitionLanguages = supportedPreferredLanguages
      }
    }
    return request
  }

  private func renderedImage(for page: PDFPage) throws -> CGImage? {
    try Task.checkCancellation()
    let bounds = page.bounds(for: .mediaBox)
    guard let targetSize = KnowledgePDFOCRRenderingPolicy.targetSize(for: bounds) else {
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

  static func targetSize(for bounds: CGRect) -> CGSize? {
    guard bounds.width > 0, bounds.height > 0 else { return nil }

    let scale = min(3, maximumDimension / max(bounds.width, bounds.height))
    return CGSize(
      width: max(1, bounds.width * scale),
      height: max(1, bounds.height * scale)
    )
  }
}
