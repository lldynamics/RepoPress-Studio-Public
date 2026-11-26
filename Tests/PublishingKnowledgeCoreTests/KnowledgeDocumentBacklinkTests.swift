import Foundation
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class KnowledgeDocumentBacklinkTests: XCTestCase {
  private let target = KnowledgeBacklinkTarget(kind: .articleDraft, id: "draft", title: "Draft")

  func testClippedQuoteSelectsLaterChunkAndRemainsOnCapturedRevision() throws {
    try withLibrary { service, database in
      let original = record(texts: ["Opening section", "Before 中文引用片段\n第二行 after"])
      try commit(original, to: database)
      let newer = record(documentID: original.document.id, texts: ["Newer 中文引用片段"])
      try commit(newer, to: database)
      try service.recordDocumentBacklink(
        documentID: original.document.id, revisionID: original.revision.id,
        quotedExcerpt: "中文引用片段\r\n第二行", target: target)
      let link = try XCTUnwrap(service.backlinks(documentID: original.document.id).first)
      XCTAssertEqual(link.chunkID, original.chunks[1].id)
      XCTAssertEqual(link.revisionID, original.revision.id)
      XCTAssertEqual(
        try service.document(id: original.document.id)?.currentRevisionID, newer.revision.id)
    }
  }

  func testMetadataAndUnmatchedQuoteFallbackUsesOrdinalThenStableID() throws {
    try withLibrary { service, database in
      var source = record(texts: ["Last inserted first", "Stable first", "Later ordinal"])
      source.chunks[0].ordinal = 0
      source.chunks[0].id = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
      source.chunks[1].ordinal = 0
      source.chunks[1].id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
      try commit(source, to: database)
      for quote in [nil, "", "  ", "No matching text"] as [String?] {
        try service.recordDocumentBacklink(
          documentID: source.document.id, revisionID: source.revision.id,
          quotedExcerpt: quote, target: target)
      }
      let links = try service.backlinks(documentID: source.document.id)
      XCTAssertEqual(links.count, 1)
      XCTAssertEqual(links.first?.chunkID, source.chunks[1].id)
    }
  }

  func testInvalidMissingCrossDocumentArchivedAndDeletedSourcesCannotWrite() throws {
    try withLibrary { service, database in
      let first = record(texts: ["Shared text"])
      let second = record(texts: ["Shared text"])
      try commit(first, to: database)
      try commit(second, to: database)
      for pair in [
        (first.document.id, second.revision.id), (first.document.id, UUID()),
        (UUID(), first.revision.id),
      ] {
        XCTAssertThrowsError(
          try service.recordDocumentBacklink(
            documentID: pair.0, revisionID: pair.1, quotedExcerpt: "Shared text", target: target))
      }
      try service.moveToRecycleBin(documentIDs: [first.document.id])
      XCTAssertThrowsError(
        try service.recordDocumentBacklink(
          documentID: first.document.id, revisionID: first.revision.id,
          quotedExcerpt: nil, target: target))
      _ = try service.deleteDocument(id: first.document.id)
      XCTAssertThrowsError(
        try service.recordDocumentBacklink(
          documentID: first.document.id, revisionID: first.revision.id,
          quotedExcerpt: nil, target: target))
      XCTAssertTrue(try service.backlinks(targetKind: target.kind, targetID: target.id).isEmpty)
    }
  }

  func testIndependentNoteArchiveAndMissingChunksCannotWrite() throws {
    try withLibrary { service, database in
      let note = try service.createNote(KnowledgeNote(title: "Note", markdown: "Body"))
      let revision = try XCTUnwrap(service.revisions(documentID: note.id).first)
      try database.execute(
        "UPDATE knowledge_note_metadata SET is_archived = 1 WHERE document_id = '\(note.id.uuidString)';"
      )
      XCTAssertThrowsError(
        try service.recordDocumentBacklink(
          documentID: note.id, revisionID: revision.id, quotedExcerpt: nil, target: target))
      var empty = record(texts: [])
      empty.document.title = "No chunks"
      try commit(empty, to: database)
      XCTAssertThrowsError(
        try service.recordDocumentBacklink(
          documentID: empty.document.id, revisionID: empty.revision.id,
          quotedExcerpt: nil, target: target))
      XCTAssertTrue(try service.backlinks(targetKind: target.kind, targetID: target.id).isEmpty)
    }
  }

  func testStoreFailureRetryAndRepeatRefreshRealInspectorAndArticleGroups() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("backlink-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let database = try service.database()
    let source = record(texts: ["Opening", "Exact clipped quote in later section"])
    try commit(source, to: database)
    let draftID = UUID()
    let draftTarget = KnowledgeBacklinkTarget(
      kind: .articleDraft, id: draftID.uuidString, title: "Draft")
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: source.document.id)
    store.loadArticleBacklinks(for: draftID)
    await store.articleBacklinksTask?.value
    try database.execute(
      """
      CREATE TRIGGER reject_backlink BEFORE INSERT ON knowledge_backlinks
      BEGIN SELECT RAISE(ABORT, 'injected backlink failure'); END;
      """)
    let failed = await store.recordDocumentBacklink(
      documentID: source.document.id, revisionID: source.revision.id,
      quotedExcerpt: "Exact clipped quote", target: draftTarget)
    XCTAssertFalse(failed.isRecorded)
    XCTAssertNotNil(store.lastError)
    XCTAssertTrue(store.backlinks.isEmpty)
    XCTAssertTrue(try service.backlinks(documentID: source.document.id).isEmpty)
    try database.execute("DROP TRIGGER reject_backlink;")
    for _ in 0..<2 {
      let result = await store.recordDocumentBacklink(
        documentID: source.document.id, revisionID: source.revision.id,
        quotedExcerpt: "Exact clipped quote", target: draftTarget)
      XCTAssertTrue(result.isRecorded)
      await store.articleBacklinksTask?.value
    }
    XCTAssertEqual(store.backlinks.count, 1)
    XCTAssertEqual(store.backlinks.first?.chunkID, source.chunks[1].id)
    XCTAssertEqual(store.articleBacklinks.count, 1)
    XCTAssertEqual(store.backlinkGroups.count, 1)
    XCTAssertEqual(try service.backlinks(documentID: source.document.id).count, 1)
  }

  func testOlderInsightsAndConcurrentWriterSnapshotsCannotOverwriteFreshBacklinks() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "backlink-race-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let source = record(texts: ["Opening", "Later quote"])
    try commit(source, to: service.database())
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: source.document.id)
    await store.documentInsightsTask?.value

    // Pause the old inspector snapshot after its SQL completes. A successful
    // write must keep its fresh backlinks while allowing revisions to load.
    let insightsGate = BacklinkPublicationGate()
    store.beforeBacklinksProjectionPublication = { await insightsGate.pauseFirst() }
    store.loadDocumentInsights(documentID: source.document.id)
    await insightsGate.waitUntilPaused()
    let oldInsights = store.documentInsightsTask
    let first = await store.recordDocumentBacklink(
      documentID: source.document.id, revisionID: source.revision.id,
      quotedExcerpt: "Opening", target: target)
    XCTAssertTrue(first.isRecorded)
    insightsGate.resume()
    await oldInsights?.value
    XCTAssertEqual(store.backlinks.count, 1)
    XCTAssertEqual(store.revisions.first?.id, source.revision.id)

    // Pause writer A after reading one backlink, then let B commit and publish
    // both. A must not replace B's newer projection when it resumes.
    let writerGate = BacklinkPublicationGate()
    store.beforeBacklinksProjectionPublication = { await writerGate.pauseFirst() }
    let olderWriter = Task {
      await store.recordDocumentBacklink(
        documentID: source.document.id, revisionID: source.revision.id,
        quotedExcerpt: "Opening", target: target)
    }
    await writerGate.waitUntilPaused()
    let second = await store.recordDocumentBacklink(
      documentID: source.document.id, revisionID: source.revision.id,
      quotedExcerpt: "Later quote", target: target)
    XCTAssertTrue(second.isRecorded)
    writerGate.resume()
    let olderResult = await olderWriter.value
    XCTAssertTrue(olderResult.isRecorded)
    XCTAssertEqual(store.backlinks.count, 2)
    XCTAssertEqual(store.backlinkGroups.first?.backlinks.count, 2)
    store.beforeBacklinksProjectionPublication = nil
  }

  private func withLibrary(_ body: (KnowledgeLibraryService, KnowledgeDatabase) throws -> Void)
    throws
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("backlink-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    try body(service, service.database())
  }

  private func record(documentID: UUID = UUID(), texts: [String]) -> KnowledgeDatabaseImportRecord {
    let revision = KnowledgeDocumentRevision(
      documentID: documentID, originalContentHash: UUID().uuidString,
      normalizedContentHash: UUID().uuidString, parserVersion: 1,
      normalizedStorageReference: "normalized/\(UUID()).txt")
    let document = KnowledgeDocument(
      id: documentID, kind: .article, title: "Synthetic source", currentRevisionID: revision.id)
    let chunks = texts.enumerated().map { ordinal, text in
      KnowledgeChunk(
        documentID: documentID, revisionID: revision.id, ordinal: ordinal,
        content: text, tokenEstimate: 5, contentHash: text)
    }
    return .init(document: document, revision: revision, chunks: chunks, embeddings: [])
  }

  private func commit(_ record: KnowledgeDatabaseImportRecord, to database: KnowledgeDatabase)
    throws
  {
    try database.commit(
      document: record.document, revision: record.revision,
      chunks: record.chunks, embeddings: [])
  }
}

@MainActor
private final class BacklinkPublicationGate {
  private var hasPaused = false
  private var continuation: CheckedContinuation<Void, Never>?
  private var ready: CheckedContinuation<Void, Never>?

  func pauseFirst() async {
    guard !hasPaused else { return }
    hasPaused = true
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      ready?.resume()
      ready = nil
    }
  }

  func waitUntilPaused() async {
    guard continuation == nil else { return }
    await withCheckedContinuation { ready = $0 }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}
