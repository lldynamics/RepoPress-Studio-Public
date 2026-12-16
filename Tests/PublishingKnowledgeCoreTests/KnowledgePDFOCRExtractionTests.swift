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

  @MainActor
  func testRepairUsesArchivedPDFAndPreservesPagesMetadataAndHistory() async throws {
    let (root, service, id, revision) = try await repairFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    let missing = try await store.missingPDFPages(documentID: id, revisionID: revision)
    XCTAssertEqual(missing, [2, 4, 5])
    let existing = try service.normalizedText(documentID: id)
    var recognized: [Int] = []
    let repair = try service.pdfRepairPreview(
      documentID: id, revisionID: revision, pages: [2, 5],
      extractor: extractor { page in
        let number = try XCTUnwrap(page.document).index(for: page) + 1
        recognized.append(number)
        if number == 5 { throw NSError(domain: "fixture", code: 1) }
        return "Recovered searchable text"
      })
    XCTAssertEqual(recognized, [2, 5])
    XCTAssertEqual(repair.stillMissing, [5])
    XCTAssertEqual(repair.recovered.map(\.locator), ["第 2 页（OCR）"])
    XCTAssertEqual(try service.normalizedText(documentID: id), existing)
    let candidate = try XCTUnwrap(repair.refresh.importPreview.candidates.first)
    XCTAssertEqual(candidate.sections.map(\.locator), ["第 1 页", "第 2 页（OCR）", "第 3 页（OCR）"])
    XCTAssertEqual(candidate.sections.last?.text, "已有正文\n\n另一段 🌍")
    _ = try service.updateMetadata(
      documentID: id, metadata: .init(kind: .pdf, title: "Retitled", tags: ["Preserve"]))
    let result = try await service.applySourceRefresh(repair.refresh)
    XCTAssertEqual(result.updatedCount, 1)
    let saved = try XCTUnwrap(service.document(id: id))
    XCTAssertEqual(saved.title, "Retitled")
    XCTAssertEqual(saved.tags, ["Preserve"])
    let current = try XCTUnwrap(saved.currentRevisionID)
    XCTAssertEqual(try service.missingPDFPages(documentID: id, revisionID: current), [4, 5])
    XCTAssertEqual(try service.revisions(documentID: id).count, 2)
    XCTAssertEqual(try service.normalizedText(documentID: id), candidate.normalizedText)
    do {
      _ = try await service.applySourceRefresh(repair.refresh)
      XCTFail("The preview was already superseded.")
    } catch KnowledgeLibraryError.staleImportPreview {}
    _ = try service.restoreRevision(documentID: id, revisionID: revision)
    XCTAssertEqual(try service.normalizedText(documentID: id), existing)
  }

  @MainActor
  func testRepairRejectsInvalidSelectionCancellationAndDamagedArchive() async throws {
    let (root, service, id, revision) = try await repairFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let blank = extractor { _ in "" }
    for pages: Set<Int> in [[], [1], [2, 3], [0], [6]] {
      XCTAssertThrowsError(
        try service.pdfRepairPreview(
          documentID: id, revisionID: revision, pages: pages, extractor: blank))
    }
    let empty = try service.pdfRepairPreview(
      documentID: id, revisionID: revision, pages: [2], extractor: blank)
    XCTAssertTrue(empty.recovered.isEmpty)
    XCTAssertEqual(empty.stillMissing, [2])
    XCTAssertEqual(empty.refresh.importPreview.importableCount, 0)
    let execution = KnowledgeImportExecution()
    execution.cancel()
    XCTAssertThrowsError(
      try service.pdfRepairPreview(
        documentID: id, revisionID: revision, pages: [4], extractor: blank, execution: execution)
    ) { XCTAssertTrue($0 is CancellationError) }
    let ref = try XCTUnwrap(service.revisions(documentID: id).first?.originalStorageReference)
    try Data("wrong original".utf8).write(to: root.appendingPathComponent(ref))
    XCTAssertThrowsError(try service.missingPDFPages(documentID: id, revisionID: revision))
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
  }

  @MainActor
  func testRepairCannotSaveAfterDocumentWasRecycled() async throws {
    let (root, service, id, revision) = try await repairFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let repair = try service.pdfRepairPreview(
      documentID: id, revisionID: revision, pages: [2], extractor: extractor { _ in "new text" })
    try service.moveToRecycleBin(documentIDs: [id])
    do {
      _ = try await service.applySourceRefresh(repair.refresh)
      XCTFail("Saving a repair must not revive a recycled document.")
    } catch KnowledgeLibraryError.staleImportPreview {}
    XCTAssertTrue(try XCTUnwrap(service.document(id: id)).isArchived)
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
  }

  @MainActor
  func testRepairLimitsCombinedTextIncludingPreviouslyIndexedPages() async throws {
    let (root, service, id, revision) = try await repairFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let atLimit = extractor { _ in String(repeating: "a", count: 16 * 1_024 * 1_024) }
    XCTAssertThrowsError(
      try service.pdfRepairPreview(
        documentID: id, revisionID: revision, pages: [2], extractor: atLimit)
    ) { error in
      guard case KnowledgeLibraryError.sourceLimitExceeded = error else {
        return XCTFail("Expected the merged text size limit.")
      }
    }
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
  }

  @MainActor
  func testRepairRejectsMissingIndexLocatorWithoutChangingSavedText() async throws {
    let (root, service, id, revision) = try await repairFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let before = try service.normalizedText(documentID: id)
    try service.database().execute("UPDATE knowledge_chunks SET locator = NULL WHERE ordinal = 0")
    XCTAssertThrowsError(try service.missingPDFPages(documentID: id, revisionID: revision)) {
      guard case KnowledgeLibraryError.sourceRefreshUnavailable = $0 else {
        return XCTFail("An unverified page boundary must block repair.")
      }
    }
    XCTAssertEqual(try service.normalizedText(documentID: id), before)
    XCTAssertEqual(try service.revisions(documentID: id).count, 1)
  }

  func testRepairRejectsAmbiguousOrReorderedPageMarkers() {
    for text in [
      "[第 1 页]\n\none\n\n[第 2 页]\n\nexample\n\n[第 3 页]\n\nthree",
      "[第 3 页]\n\nthree\n\n[第 1 页]\n\none",
      "[第 1 页]\n\none\n\n[第 3 页]",
    ] {
      XCTAssertThrowsError(
        try KnowledgeLibraryService.pdfSections(
          text: text, locators: ["第 1 页", "第 3 页"], pageCount: 3))
    }
  }

  @MainActor
  private func repairFixture() async throws -> (URL, KnowledgeLibraryService, UUID, UUID) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let service = KnowledgeLibraryService(rootURL: root, allowsCloudTransfers: false)
    let original = try blankPDF(pages: 5)
    let sections = [
      KnowledgeExtractedSection(locator: "第 1 页", text: String(repeating: "first ", count: 420)),
      KnowledgeExtractedSection(locator: "第 3 页（OCR）", text: "已有正文\n\n另一段 🌍"),
    ]
    let text = service.normalizedText(from: sections)
    let candidate = KnowledgeImportCandidate(
      kind: .pdf, title: "Scanned", sourceName: "scan.pdf", originalFilenameExtension: "pdf",
      originalData: original,
      originalContentHash: KnowledgeChunkingService.contentHash(for: original),
      normalizedText: text, normalizedContentHash: KnowledgeChunkingService.contentHash(for: text),
      sections: sections)
    let result = try await service.commit(.init(sourceName: "scan.pdf", candidates: [candidate]))
    let id = try XCTUnwrap(result.documentIDs.first)
    let revision = try XCTUnwrap(service.document(id: id)?.currentRevisionID)
    return (root, service, id, revision)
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
