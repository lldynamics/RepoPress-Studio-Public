import Foundation
import SQLite3

extension KnowledgeDatabase {
  func documentIndexStatus(
    documentID: UUID,
    revisionID: UUID,
    hasStoredText: Bool
  ) throws -> KnowledgeDocumentIndexStatus {
    try withCancellableLock {
      try withCancellationProgressHandler {
        let sql = """
          SELECT d.current_revision_id, d.allows_local_semantic_index,
                 (SELECT COUNT(*) FROM knowledge_chunks c
                  WHERE c.document_id = d.id AND c.revision_id = ?),
                 (SELECT COUNT(*) FROM knowledge_chunk_embeddings e
                  JOIN knowledge_chunks c ON c.id = e.chunk_id
                  WHERE c.document_id = d.id AND c.revision_id = ?
                    AND e.revision_id = ?)
          FROM knowledge_documents d
          WHERE d.id = ? LIMIT 1;
          """
        return try withCachedStatementUnlocked(sql) { statement in
          bind(revisionID.uuidString, at: 1, to: statement)
          bind(revisionID.uuidString, at: 2, to: statement)
          bind(revisionID.uuidString, at: 3, to: statement)
          bind(documentID.uuidString, at: 4, to: statement)
          let stepResult = sqlite3_step(statement)
          if stepResult == SQLITE_DONE { throw KnowledgeLibraryError.missingDocument }
          guard stepResult == SQLITE_ROW else { throw databaseError() }
          let currentRevisionID = try requiredUUID(
            statement, 0, field: "knowledge_documents.current_revision_id"
          )
          let isCurrent = currentRevisionID == revisionID
          return KnowledgeDocumentIndexStatus(
            documentID: documentID,
            revisionID: revisionID,
            isCurrentRevision: isCurrent,
            allowsLocalSemanticIndex: sqlite3_column_int(statement, 1) != 0,
            hasStoredText: isCurrent && hasStoredText,
            chunkCount: isCurrent ? Int(sqlite3_column_int64(statement, 2)) : 0,
            embeddingCount: isCurrent ? Int(sqlite3_column_int64(statement, 3)) : 0
          )
        }
      }
    }
  }
}
