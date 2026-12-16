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
      JOIN knowledge_chunks c ON c.rowid = knowledge_chunks_fts.rowid AND c.id = knowledge_chunks_fts.chunk_id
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
    return try withStatementUnlocked(sql, cached: idClause.ids.isEmpty) { statement in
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

  func searchWithCJKFallback(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>? = nil
  ) throws -> [KnowledgeSearchResult] {
    try Task.checkCancellation()
    let trimmed = query.trimmedForPublishing
    guard !trimmed.isEmpty, limit > 0 else { return [] }
    if let documentIDs, documentIDs.isEmpty { return [] }

    return try withCancellableLock {
      try withCancellationProgressHandler {
        let ftsResults = try searchFTS(
          query: trimmed,
          limit: limit,
          onlyRemoteAIAllowed: onlyRemoteAIAllowed,
          documentIDs: documentIDs
        )
        if !ftsResults.isEmpty {
          if let narrowed = try preferredMixedCJKSearchResults(
            ftsResults: ftsResults,
            query: trimmed,
            limit: limit,
            onlyRemoteAIAllowed: onlyRemoteAIAllowed,
            documentIDs: documentIDs
          ) {
            return narrowed
          }
          return ftsResults
        }
        try Task.checkCancellation()
        return try searchLike(
          query: trimmed,
          limit: limit,
          onlyRemoteAIAllowed: onlyRemoteAIAllowed,
          documentIDs: documentIDs
        )
      }
    }
  }

  func preferredMixedCJKSearchResults(
    ftsResults: [KnowledgeSearchResult],
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult]? {
    let terms = likeSearchTerms(for: query)
    guard terms.count > 1, containsCJKScalar(query) else { return nil }
    let exactFTS = ftsResults.filter { resultMatchesAllTerms($0, terms: terms) }
    if !exactFTS.isEmpty { return exactFTS }
    do {
      try Task.checkCancellation()
      let likeResults = try searchLike(
        query: query,
        limit: limit,
        onlyRemoteAIAllowed: onlyRemoteAIAllowed,
        documentIDs: documentIDs
      )
      return likeResults.isEmpty ? nil : likeResults
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return nil
    }
  }

  func stripContextFieldPrefixes(_ query: String) -> String {
    let prefixes = ["标题：", "摘要：", "标签：", "章节：", "当前段落：", "正文上下文："]
    let lines = query.components(separatedBy: .newlines).map { rawLine -> String in
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      for prefix in prefixes where trimmed.hasPrefix(prefix) {
        return String(trimmed.dropFirst(prefix.count))
      }
      return trimmed
    }
    let cleaned = lines.filter { !$0.isEmpty }.joined(separator: " ")
    return cleaned.isEmpty ? query : cleaned
  }

  func likeSearchTerms(for query: String) -> [String] {
    let cleaned = stripContextFieldPrefixes(query)
    var seen = Set<String>()
    var terms: [String] = []
    for raw in cleaned.components(separatedBy: .whitespacesAndNewlines) {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      let key = trimmed.lowercased()
      if seen.insert(key).inserted {
        terms.append(trimmed)
        if terms.count >= 8 { break }
      }
    }
    return terms.isEmpty ? [cleaned] : terms
  }

  private func containsCJKScalar(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      (0x2E80...0x9FFF).contains(scalar.value)
        || (0xF900...0xFAFF).contains(scalar.value)
        || (0x3400...0x4DBF).contains(scalar.value)
    }
  }

  private func resultMatchesAllTerms(_ result: KnowledgeSearchResult, terms: [String]) -> Bool {
    let haystack = [
      result.document.title,
      result.document.summary,
      result.document.authors.joined(separator: " "),
      result.document.tags.joined(separator: " "),
      result.chunk.headingPath ?? "",
      result.chunk.content,
    ].joined(separator: "\n")
    return terms.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
  }

  func searchLikeSingleBatch(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool,
    documentIDs: Set<UUID>?
  ) throws -> [KnowledgeSearchResult] {
    let idClause = documentIDClause(documentIDs)
    let terms = likeSearchTerms(for: query)
    let termClauses = terms.map { _ in
      """
      (d.title LIKE ? ESCAPE '\\'
        OR d.authors_json LIKE ? ESCAPE '\\'
        OR d.summary LIKE ? ESCAPE '\\'
        OR d.tags_json LIKE ? ESCAPE '\\'
        OR c.heading_path LIKE ? ESCAPE '\\'
        OR c.content LIKE ? ESCAPE '\\')
      """
    }.joined(separator: " AND ")
    let sql = """
      SELECT d.id, d.kind, d.title, d.authors_json, d.language, d.summary,
             d.tags_json, d.source_url, d.source_name, d.folder_id,
             d.source_byte_count, d.allows_ai_use, d.allows_local_semantic_index,
             d.is_archived,
             d.imported_at, d.updated_at, d.current_revision_id,
             c.id, c.document_id, c.revision_id, c.ordinal, c.heading_path,
             c.locator, c.content, c.token_estimate, c.content_hash, c.visual_anchor_json,
             CASE
               WHEN d.title LIKE ? ESCAPE '\\' THEN -4.0
               WHEN d.tags_json LIKE ? ESCAPE '\\' OR d.summary LIKE ? ESCAPE '\\' THEN -3.0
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
        AND \(termClauses)
        \(idClause.sql)
      ORDER BY 28 ASC, d.updated_at DESC, c.ordinal ASC
      LIMIT ?;
      """
    return try withStatementUnlocked(sql, cached: idClause.ids.isEmpty && terms.count == 1) {
      statement in
      let primaryLike = "%\(escapedLike(terms[0]))%"
      var index: Int32 = 1
      for _ in 0..<4 {
        bind(primaryLike, at: index, to: statement)
        index += 1
      }
      sqlite3_bind_int(statement, index, onlyRemoteAIAllowed ? 1 : 0)
      index += 1
      for term in terms {
        let like = "%\(escapedLike(term))%"
        for _ in 0..<6 {
          bind(like, at: index, to: statement)
          index += 1
        }
      }
      for id in idClause.ids {
        bind(id.uuidString, at: index, to: statement)
        index += 1
      }
      sqlite3_bind_int64(statement, index, sqlite3_int64(limit))
      return try collectSearchResults(statement)
    }
  }

  func semanticIndexRecords(
    documentIDs: Set<UUID>
  ) throws -> [KnowledgeSemanticIndexRecord] {
    guard !documentIDs.isEmpty else { return [] }
    try Task.checkCancellation()
    var output: [KnowledgeSemanticIndexRecord] = []
    for group in batchedDocumentIDGroups(documentIDs) {
      guard let group, !group.isEmpty else { continue }
      let batch = try withCancellableLock {
        try withCancellationProgressHandler {
          let idClause = documentIDClause(group)
          let sql = """
            SELECT d.id, d.kind, d.title, d.authors_json, d.language, d.summary,
                   d.tags_json, d.source_url, d.source_name, d.folder_id,
                   d.source_byte_count, d.allows_ai_use, d.allows_local_semantic_index,
                   d.is_archived, d.imported_at, d.updated_at, d.current_revision_id,
                   c.id, c.document_id, c.revision_id, c.ordinal, c.heading_path,
                   c.locator, c.content, c.token_estimate, c.content_hash, c.visual_anchor_json
            FROM knowledge_chunks c
            JOIN knowledge_documents d ON d.id = c.document_id
            WHERE c.revision_id = d.current_revision_id
              AND d.is_archived = 0
              AND (d.kind <> 'note' OR NOT EXISTS (
                SELECT 1 FROM knowledge_note_metadata m
                WHERE m.document_id = d.id AND m.is_archived = 1
              ))
              AND d.allows_local_semantic_index = 1
              \(idClause.sql)
            ORDER BY d.updated_at DESC, c.ordinal ASC;
            """
          return try withStatementUnlocked(sql, cached: false) { statement in
            for (offset, id) in idClause.ids.enumerated() {
              bind(id.uuidString, at: Int32(offset + 1), to: statement)
            }
            var records: [KnowledgeSemanticIndexRecord] = []
            while sqlite3_step(statement) == SQLITE_ROW {
              try Task.checkCancellation()
              records.append(
                KnowledgeSemanticIndexRecord(
                  document: try decodeDocument(statement, offset: 0),
                  chunk: try decodeChunk(statement, offset: 17)
                ))
            }
            try Task.checkCancellation()
            try checkStatementCompletion(statement)
            return records
          }
        }
      }
      output.append(contentsOf: batch)
    }
    return output
  }
}
