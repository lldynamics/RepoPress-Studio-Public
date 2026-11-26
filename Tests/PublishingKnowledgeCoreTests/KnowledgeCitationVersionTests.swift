import Foundation
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class KnowledgeCitationVersionTests: XCTestCase {
  func testLegacyBacklinkAndCitationDecodeWithoutRevisionIdentity() throws {
    let backlink = KnowledgeBacklink(
      documentID: UUID(), chunkID: UUID(), targetKind: .articleDraft,
      targetID: "draft", targetTitle: "Draft")
    let citation = KnowledgeCitation(
      id: "old", documentID: backlink.documentID, chunkID: backlink.chunkID,
      title: "Old source", excerpt: "Saved text")
    func removingRevision<T: Encodable>(_ value: T) throws -> Data {
      let data = try JSONEncoder().encode(value)
      var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      object.removeValue(forKey: "revisionID")
      return try JSONSerialization.data(withJSONObject: object)
    }
    let restoredBacklink = try JSONDecoder().decode(
      KnowledgeBacklink.self, from: removingRevision(backlink))
    let restoredCitation = try JSONDecoder().decode(
      KnowledgeCitation.self, from: removingRevision(citation))
    XCTAssertNil(restoredBacklink.revisionID)
    XCTAssertNil(restoredCitation.revisionID)
    XCTAssertEqual(restoredBacklink.chunkID, backlink.chunkID)
    XCTAssertEqual(restoredCitation.excerpt, citation.excerpt)
  }

  func testSQLiteBacklinkKeepsPersistedChunkRevisionAcrossLocalUpdate() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    let documentID = UUID()
    let original = makeRecord(documentID: documentID, text: "Original source")
    try commit(original, into: database)
    // The database relationship, rather than this untrusted citation field,
    // must own the revision reported by a backlink. Also covers legacy nil.
    let citations = [
      KnowledgeCitation(
        id: "citation", documentID: documentID, revisionID: UUID(),
        chunkID: original.chunks[0].id, title: "Source", excerpt: "Original source")
    ]
    let target = KnowledgeBacklinkTarget(kind: .articleDraft, id: "draft", title: "Draft")
    try database.recordBacklinks(citations: citations, target: target)
    let updated = makeRecord(documentID: documentID, text: "Updated source")
    try commit(updated, into: database)

    let documentLinks = try database.backlinks(documentID: documentID)
    let articleLinks = try database.backlinks(targetKind: .articleDraft, targetID: "draft")
    XCTAssertEqual(documentLinks.count, 1)
    XCTAssertEqual(articleLinks.count, 1)
    XCTAssertEqual(documentLinks.first?.revisionID, original.revision.id)
    XCTAssertEqual(articleLinks.first?.revisionID, original.revision.id)
    XCTAssertEqual(articleLinks.first?.chunkExcerpt, "Original source")
    XCTAssertEqual(try database.currentRevision(documentID: documentID)?.id, updated.revision.id)
    XCTAssertNotEqual(articleLinks.first?.revisionID, updated.revision.id)
  }

  func testSnapshotRequiresMatchingRevisionRecordsRatherThanOnlyEqualIDs() {
    let original = makeRecord(documentID: UUID(), text: "Original")
    let document = original.document
    func snapshot(_ cited: UUID?, revisions: [KnowledgeDocumentRevision])
      -> KnowledgeCitationVersionSnapshot
    {
      .init(
        documentID: document.id, citedRevisionID: cited,
        document: document, revisions: revisions)
    }
    XCTAssertEqual(snapshot(nil, revisions: [original.revision]).state, .unknown)
    XCTAssertEqual(snapshot(document.currentRevisionID, revisions: []).state, .unknown)
    XCTAssertEqual(snapshot(UUID(), revisions: [original.revision]).state, .unknown)
    var foreignRevision = original.revision
    foreignRevision.documentID = UUID()
    XCTAssertEqual(
      snapshot(document.currentRevisionID, revisions: [foreignRevision]).state, .unknown)
    XCTAssertEqual(
      snapshot(document.currentRevisionID, revisions: [original.revision]).state, .current)
  }

  func testLocalComparisonReadsHistoricalVersionWithoutChangingSelectionAndRejectsStaleSnapshot()
    async throws
  {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    var note = try service.createNote(KnowledgeNote(title: "Source", markdown: "Original source"))
    let revisionID = try XCTUnwrap(service.revisions(documentID: note.id).first?.id)
    let reading = try service.createNote(
      KnowledgeNote(title: "Reading", markdown: "Keep selection"))
    note.markdown = "Updated source"
    note = try service.updateNote(note)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: reading.id)
    await store.selectedTextTask?.value
    let readingText = store.selectedDocumentText
    let snapshot = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: revisionID)
    XCTAssertEqual(snapshot.state, .different)
    let difference = try await store.citationRevisionDifference(snapshot: snapshot)
    XCTAssertTrue(difference.hasChanges)
    XCTAssertTrue(difference.previousExcerpt.contains("Original source"))
    XCTAssertTrue(difference.currentExcerpt.contains("Updated source"))
    XCTAssertEqual(store.selectedDocumentID, reading.id)
    XCTAssertEqual(store.selectedDocumentText, readingText)
    XCTAssertEqual(try service.note(documentID: note.id)?.markdown, "Updated source")

    note.markdown = "Third source"
    _ = try service.updateNote(note)
    do {
      _ = try await store.citationRevisionDifference(snapshot: snapshot)
      XCTFail("A changed current revision must invalidate the labeled comparison")
    } catch {
      guard let libraryError = error as? KnowledgeLibraryError, case .missingRevision = libraryError
      else { return XCTFail("Expected missingRevision, got \(error)") }
    }
  }

  func testArchivedDeletedAndMissingVersionsStayUnavailableOrUnknown() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let note = try service.createNote(KnowledgeNote(title: "Source", markdown: "Local source"))
    let revisionID = try XCTUnwrap(service.revisions(documentID: note.id).first?.id)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    let unknown = try await store.citationVersionSnapshot(documentID: note.id, revisionID: UUID())
    XCTAssertEqual(unknown.state, .unknown)
    try service.moveToRecycleBin(documentIDs: [note.id])
    let archived = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: revisionID)
    XCTAssertEqual(archived.state, .unavailable)
    do {
      _ = try await store.citationRevisionDifference(snapshot: archived)
      XCTFail("Archived documents must not be offered as a current local comparison")
    } catch {}
    _ = try service.deleteDocument(id: note.id)
    let deleted = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: revisionID)
    XCTAssertEqual(deleted.state, .unavailable)
    XCTAssertNil(deleted.citedRevision)
    XCTAssertNil(deleted.currentRevision)
  }

  func testSelectingHistoricalLegacyAndUnresolvedCitationsDoesNotInventCurrentSearchHit()
    async throws
  {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    var note = try service.createNote(KnowledgeNote(title: "Source", markdown: "Original source"))
    let originalRevisionID = try XCTUnwrap(service.revisions(documentID: note.id).first?.id)
    note.markdown = "Current source"
    _ = try service.updateNote(note)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: note.id)
    let currentRevisionID = try XCTUnwrap(store.documents.first?.currentRevisionID)
    for revisionID in [originalRevisionID, nil, currentRevisionID] {
      let citation = KnowledgeCitation(
        id: "saved", documentID: note.id, revisionID: revisionID,
        chunkID: UUID(), title: note.title, excerpt: "Original source")
      XCTAssertTrue(store.selectCitation(citation))
      XCTAssertEqual(store.selectedDocumentID, note.id)
      XCTAssertNil(store.selectedSearchResult)
      XCTAssertEqual(store.selectedResultQuery, "")
    }
    await store.selectedTextTask?.value
    XCTAssertEqual(store.selectedDocumentText, "Current source")
  }

  func testSelectingCitationCanReuseOnlyARealCurrentSearchResult() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let note = try service.createNote(
      KnowledgeNote(title: "Source", markdown: "Current source body"))
    let result = try XCTUnwrap(service.search(query: "Current source", limit: 5).first)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: note.id)
    store.searchResults = [result]
    let citation = KnowledgeCitation(
      id: "current", documentID: note.id, revisionID: result.chunk.revisionID,
      chunkID: result.chunk.id, title: note.title, excerpt: "Clipped citation")
    XCTAssertTrue(store.selectCitation(citation))
    XCTAssertEqual(store.selectedSearchResult?.chunk, result.chunk)
    XCTAssertNotEqual(store.selectedSearchResult?.chunk.content, citation.excerpt)
  }

  func testMissingHistoricalTextFailsComparisonWithoutChangingTheSource() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    var note = try service.createNote(KnowledgeNote(title: "Source", markdown: "Original source"))
    let original = try XCTUnwrap(service.revisions(documentID: note.id).first)
    note.markdown = "Current source"
    _ = try service.updateNote(note)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    let snapshot = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: original.id)
    try FileManager.default.removeItem(
      at: root.appendingPathComponent(original.normalizedStorageReference))
    do {
      _ = try await store.citationRevisionDifference(snapshot: snapshot)
      XCTFail("Missing saved text cannot be treated as a successful comparison")
    } catch {}
    XCTAssertEqual(try service.note(documentID: note.id)?.markdown, "Current source")
    XCTAssertNil(store.selectedSearchResult)
  }

  func testIndependentNoteArchiveInvalidatesSameRevisionAfterLibraryReload() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let note = try service.createNote(KnowledgeNote(title: "Source", markdown: "Local source"))
    let document = try XCTUnwrap(service.document(id: note.id))
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    await store.reload(selecting: note.id)
    let beforeGeneration = store.navigationRevision
    let current = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: document.currentRevisionID)
    XCTAssertEqual(current.state, .current)
    let database = try service.database()
    // This fixture models the portable note archive bit changing separately
    // from knowledge_documents.current_revision_id.
    try database.withLock {
      try database.executeUnlocked(
        "UPDATE knowledge_note_metadata SET is_archived = 1 WHERE document_id = '\(note.id.uuidString)';"
      )
    }
    await store.reload()
    XCTAssertGreaterThan(store.navigationRevision, beforeGeneration)
    XCTAssertEqual(try service.document(id: note.id)?.currentRevisionID, document.currentRevisionID)
    XCTAssertFalse(store.documents.contains { $0.id == note.id })
    let archived = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: document.currentRevisionID)
    XCTAssertEqual(archived.state, .unavailable)
    do {
      _ = try await store.citationRevisionDifference(snapshot: current)
      XCTFail("Even a previously valid same-revision snapshot must reject an archived note")
    } catch {}
    try database.withLock {
      try database.executeUnlocked(
        "UPDATE knowledge_note_metadata SET is_archived = 0 WHERE document_id = '\(note.id.uuidString)';"
      )
    }
    await store.reload()
    let restored = try await store.citationVersionSnapshot(
      documentID: note.id, revisionID: document.currentRevisionID)
    XCTAssertEqual(restored.state, .current)
    let batch = try await store.citationVersionSnapshots(
      documentID: note.id, revisionIDs: [document.currentRevisionID, nil, UUID()])
    XCTAssertEqual(batch.map(\.state), [.current, .unknown, .unknown])
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-citation-version-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeRecord(documentID: UUID, text: String) -> KnowledgeDatabaseImportRecord {
    let revision = KnowledgeDocumentRevision(
      documentID: documentID, originalContentHash: text, normalizedContentHash: text,
      parserVersion: 1, normalizedStorageReference: "normalized/\(UUID().uuidString).txt")
    let document = KnowledgeDocument(
      id: documentID, kind: .article, title: "Source", currentRevisionID: revision.id)
    let chunk = KnowledgeChunk(
      documentID: documentID, revisionID: revision.id, ordinal: 0, content: text,
      tokenEstimate: 5, contentHash: text)
    return .init(document: document, revision: revision, chunks: [chunk], embeddings: [])
  }

  private func commit(_ record: KnowledgeDatabaseImportRecord, into database: KnowledgeDatabase)
    throws
  {
    try database.commit(
      document: record.document, revision: record.revision,
      chunks: record.chunks, embeddings: [])
  }
}
