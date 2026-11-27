import Foundation
import SQLite3

extension KnowledgeDatabase {
  static let maxSQLiteParameterBatchSize = 850

  func batchedDocumentIDGroups(_ documentIDs: Set<UUID>?) -> [Set<UUID>?] {
    guard let documentIDs else { return [nil] }
    guard documentIDs.count > Self.maxSQLiteParameterBatchSize else { return [documentIDs] }
    let sorted = documentIDs.sorted { $0.uuidString < $1.uuidString }
    return stride(from: 0, to: sorted.count, by: Self.maxSQLiteParameterBatchSize).map { start in
      let end = min(start + Self.maxSQLiteParameterBatchSize, sorted.count)
      return Set(sorted[start..<end])
    }
  }

  func fetchBatchedSemanticSearchResults(
    winners: [KnowledgeSemanticTopKCandidate],
    index: KnowledgeSemanticVectorFlatIndex,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    var byChunkID: [UUID: KnowledgeSearchResult] = [:]
    for group in batchedDocumentIDGroups(documentIDs) {
      let chunkResults = try fetchSemanticSearchResultsSingleBatch(
        winners: winners,
        index: index,
        onlyRemoteAIAllowed: onlyRemoteAIAllowed,
        documentIDs: group
      )
      for result in chunkResults { byChunkID[result.chunk.id] = result }
    }
    var output: [KnowledgeSearchResult] = []
    output.reserveCapacity(byChunkID.count)
    for winner in winners {
      try Task.checkCancellation()
      if let result = byChunkID[index.entries[winner.row].chunkID] {
        output.append(result)
      }
    }
    return output
  }

  func searchBatchedFTS(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    var merged: [KnowledgeSearchResult] = []
    for group in batchedDocumentIDGroups(documentIDs) {
      merged.append(
        contentsOf: try searchFTSSingleBatch(
          query: query, limit: limit, onlyRemoteAIAllowed: onlyRemoteAIAllowed, documentIDs: group
        )
      )
    }
    return Array(merged.sorted { $0.score < $1.score }.prefix(limit))
  }

  func searchBatchedLike(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    var merged: [KnowledgeSearchResult] = []
    for group in batchedDocumentIDGroups(documentIDs) {
      merged.append(
        contentsOf: try searchLikeSingleBatch(
          query: query, limit: limit, onlyRemoteAIAllowed: onlyRemoteAIAllowed, documentIDs: group
        )
      )
    }
    merged.sort { lhs, rhs in
      if lhs.score != rhs.score { return lhs.score < rhs.score }
      if lhs.document.updatedAt != rhs.document.updatedAt {
        return lhs.document.updatedAt > rhs.document.updatedAt
      }
      return lhs.chunk.ordinal < rhs.chunk.ordinal
    }
    return Array(merged.prefix(limit))
  }

  func deleteBatchedSemanticEmbeddingsUnlocked(
    documentIDs: Set<UUID>,
    preservingModelIdentifiers: Set<String>
  ) throws {
    let sorted = documentIDs.sorted { $0.uuidString < $1.uuidString }
    for start in stride(from: 0, to: sorted.count, by: Self.maxSQLiteParameterBatchSize) {
      let end = min(start + Self.maxSQLiteParameterBatchSize, sorted.count)
      try deleteSemanticEmbeddingsSingleBatchUnlocked(
        documentIDs: Array(sorted[start..<end]),
        preservingModelIdentifiers: preservingModelIdentifiers
      )
    }
  }

  func searchFTSSingleBatch(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    let idClause = documentIDClause(documentIDs)
    let sql = """
      SELECT d.id, d.kind, d.title, d.authors_json, d.language, d.summary,
             d.tags_json, d.source_url, d.source_name, d.folder_id,
             d.source_byte_count, d.allows_ai_use, d.allows_local_semantic_index,
             d.is_archived,
             d.imported_at, d.updated_at, d.current_revision_id,
             c.id, c.document_id, c.revision_id, c.ordinal, c.heading_path,
             c.locator, c.content, c.token_estimate, c.content_hash, c.visual_anchor_json,
             bm25(knowledge_chunks_fts, 0.0, 0.0, 5.0, 3.0, 2.0, 1.0)
      FROM knowledge_chunks_fts
      JOIN knowledge_chunks c ON c.id = knowledge_chunks_fts.chunk_id
      JOIN knowledge_documents d ON d.id = c.document_id
      WHERE knowledge_chunks_fts MATCH ?
        AND c.revision_id = d.current_revision_id
        AND d.is_archived = 0
        AND (d.kind <> 'note' OR NOT EXISTS (
          SELECT 1 FROM knowledge_note_metadata m
          WHERE m.document_id = d.id AND m.is_archived = 1
        ))
        AND (? = 0 OR d.allows_ai_use = 1)
        \(idClause.sql)
      ORDER BY bm25(knowledge_chunks_fts, 0.0, 0.0, 5.0, 3.0, 2.0, 1.0) ASC
      LIMIT ?;
      """
    return try withCachedStatementUnlocked(sql) { statement in
      var index: Int32 = 1
      bind(ftsQuery(query), at: index, to: statement)
      index += 1
      sqlite3_bind_int(statement, index, onlyRemoteAIAllowed ? 1 : 0)
      index += 1
      for id in idClause.ids {
        bind(id.uuidString, at: index, to: statement)
        index += 1
      }
      sqlite3_bind_int64(statement, index, sqlite3_int64(limit))
      return try collectSearchResults(statement)
    }
  }

  func searchLike(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    if let documentIDs, documentIDs.count > Self.maxSQLiteParameterBatchSize {
      return try searchBatchedLike(
        query: query, limit: limit, onlyRemoteAIAllowed: onlyRemoteAIAllowed,
        documentIDs: documentIDs)
    }
    return try searchLikeSingleBatch(
      query: query, limit: limit, onlyRemoteAIAllowed: onlyRemoteAIAllowed,
      documentIDs: documentIDs)
  }

  func searchLikeSingleBatch(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    let idClause = documentIDClause(documentIDs)
    let sql = """
      SELECT d.id, d.kind, d.title, d.authors_json, d.language, d.summary,
             d.tags_json, d.source_url, d.source_name, d.folder_id,
             d.source_byte_count, d.allows_ai_use, d.allows_local_semantic_index,
             d.is_archived,
             d.imported_at, d.updated_at, d.current_revision_id,
             c.id, c.document_id, c.revision_id, c.ordinal, c.heading_path,
             c.locator, c.content, c.token_estimate, c.content_hash, c.visual_anchor_json,
             CASE
               WHEN d.title LIKE ? ESCAPE '\\' THEN -3.0
               WHEN c.heading_path LIKE ? ESCAPE '\\' THEN -2.0
               ELSE -1.0
             END
      FROM knowledge_chunks c
      JOIN knowledge_documents d ON d.id = c.document_id
      WHERE c.revision_id = d.current_revision_id
        AND d.is_archived = 0
        AND (d.kind <> 'note' OR NOT EXISTS (
          SELECT 1 FROM knowledge_note_metadata m
          WHERE m.document_id = d.id AND m.is_archived = 1
        ))
        AND (? = 0 OR d.allows_ai_use = 1)
        AND (d.title LIKE ? ESCAPE '\\'
          OR c.heading_path LIKE ? ESCAPE '\\'
          OR c.content LIKE ? ESCAPE '\\')
        \(idClause.sql)
      ORDER BY 28 ASC, d.updated_at DESC, c.ordinal ASC
      LIMIT ?;
      """
    return try withCachedStatementUnlocked(sql) { statement in
      let like = "%\(escapedLike(query))%"
      var index: Int32 = 1
      bind(like, at: index, to: statement)
      index += 1
      bind(like, at: index, to: statement)
      index += 1
      sqlite3_bind_int(statement, index, onlyRemoteAIAllowed ? 1 : 0)
      index += 1
      bind(like, at: index, to: statement)
      index += 1
      bind(like, at: index, to: statement)
      index += 1
      bind(like, at: index, to: statement)
      index += 1
      for id in idClause.ids {
        bind(id.uuidString, at: index, to: statement)
        index += 1
      }
      sqlite3_bind_int64(statement, index, sqlite3_int64(limit))
      return try collectSearchResults(statement)
    }
  }
}
