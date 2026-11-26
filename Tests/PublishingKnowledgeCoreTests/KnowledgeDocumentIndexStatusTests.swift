import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeDocumentIndexStatusTests: XCTestCase {
  func testStatusCountsOnlyCurrentRevision() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-index-status-\(UUID().uuidString)", isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let first = try service.createNote(KnowledgeNote(title: "A", markdown: "first body"))
    let oldRevision = try XCTUnwrap(try service.document(id: first.id)?.currentRevisionID)
    let updated = try service.updateNote(
      KnowledgeNote(
        id: first.id, title: first.title, createdAt: first.createdAt, updatedAt: Date(),
        markdown: "second body"
      )
    )

    let updatedDocument = try XCTUnwrap(try service.document(id: updated.id))
    let current = try service.documentIndexStatus(
      documentID: updated.id, revisionID: updatedDocument.currentRevisionID
    )
    let old = try service.documentIndexStatus(documentID: updated.id, revisionID: oldRevision)

    XCTAssertTrue(current.isCurrentRevision)
    XCTAssertGreaterThan(current.chunkCount, 0)
    XCTAssertTrue(current.hasStoredText)
    XCTAssertFalse(old.isCurrentRevision)
    XCTAssertEqual(old.chunkCount, 0)
    XCTAssertEqual(old.embeddingCount, 0)
    XCTAssertFalse(old.hasStoredText)
  }

  func testEmbeddingCountIncludesMultipleModelsOnlyForCurrentRevision() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-index-status-models-\(UUID().uuidString)", isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let note = try service.createNote(KnowledgeNote(title: "A", markdown: "body"))
    let document = try XCTUnwrap(try service.document(id: note.id))
    let database = try service.database()
    let chunkID = try database.withCachedStatement(
      "SELECT id FROM knowledge_chunks WHERE document_id = '\(note.id.uuidString)' LIMIT 1;"
    ) { statement -> String in
      guard sqlite3_step(statement) == SQLITE_ROW,
        let value = sqlite3_column_text(statement, 0)
      else { throw KnowledgeLibraryError.databaseIntegrity("missing test chunk") }
      return String(cString: value)
    }
    for model in ["model-a", "model-b"] {
      try database.execute(
        """
        INSERT INTO knowledge_chunk_embeddings
          (chunk_id, revision_id, model_id, dimension, vector, input_hash, encoding_version, created_at)
        VALUES ('\(chunkID)', '\(document.currentRevisionID.uuidString)', '\(model)', 1, X'00', '', 'test', 0);
        """
      )
    }

    let status = try service.documentIndexStatus(
      documentID: note.id, revisionID: document.currentRevisionID
    )

    XCTAssertEqual(status.embeddingCount, 2)
  }

  func testDirectoryAtNormalizedPathIsNotReportedAsSavedText() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-index-status-directory-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let note = try service.createNote(KnowledgeNote(title: "A", markdown: "body"))
    let database = try service.database()
    let revision = try XCTUnwrap(try database.currentRevision(documentID: note.id))
    let path = try XCTUnwrap(service.safeStorageFileURL(for: revision.normalizedStorageReference))
    try FileManager.default.removeItem(at: path)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    let status = try service.documentIndexStatus(documentID: note.id, revisionID: revision.id)
    XCTAssertFalse(status.hasStoredText)
  }

  func testMissingDocumentReportsFailureInsteadOfAnEmptyIndex() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-index-status-missing-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    XCTAssertThrowsError(try service.documentIndexStatus(documentID: UUID(), revisionID: UUID()))
  }

  func testOptedOutDocumentWithNoChunksReportsNoSemanticIndex() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-index-status-empty-\(UUID().uuidString)", isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let note = try service.createNote(KnowledgeNote(title: "A", markdown: "body"))
    try service.setAllowsLocalSemanticIndex(false, documentID: note.id)
    let database = try service.database()
    try database.execute(
      "DELETE FROM knowledge_chunks WHERE document_id = '\(note.id.uuidString)';")

    let document = try XCTUnwrap(try service.document(id: note.id))
    let status = try service.documentIndexStatus(
      documentID: note.id, revisionID: document.currentRevisionID
    )

    XCTAssertTrue(status.isCurrentRevision)
    XCTAssertFalse(status.allowsLocalSemanticIndex)
    XCTAssertEqual(status.chunkCount, 0)
    XCTAssertEqual(status.embeddingCount, 0)
    XCTAssertTrue(status.hasStoredText)
  }
}
