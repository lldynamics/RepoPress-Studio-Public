import Foundation
import PublishingCoreSupport
import SQLite3

extension KnowledgeDatabase {
  func removeTags(_ tags: [String], documentIDs: Set<UUID>) throws {
    guard !tags.isEmpty, !documentIDs.isEmpty else { return }
    try withLock {
      try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
      do {
        let selectSQL = """
          SELECT tags_json FROM knowledge_documents
          WHERE id = ? AND is_archived = 0 LIMIT 1;
          """
        let updateSQL = """
          UPDATE knowledge_documents SET tags_json = ?, updated_at = ? WHERE id = ?;
          """
        let now = Date().timeIntervalSince1970
        var changedIDs = Set<UUID>()
        for documentID in documentIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
          let filtered = try withCachedStatementUnlocked(selectSQL) { selectStatement in
            bind(documentID.uuidString, at: 1, to: selectStatement)
            guard sqlite3_step(selectStatement) == SQLITE_ROW else {
              throw KnowledgeLibraryError.missingDocument
            }
            let existing = try decodeStringArrayJSON(
              text(selectStatement, 0),
              field: "knowledge_documents.tags_json"
            )
            let remaining = existing.filter { existingTag in
              !tags.contains { removedTag in
                existingTag.compare(removedTag, options: [.caseInsensitive, .diacriticInsensitive])
                  == .orderedSame
              }
            }
            return (existing, remaining)
          }
          guard filtered.0 != filtered.1 else { continue }
          changedIDs.insert(documentID)
          try withCachedStatementUnlocked(updateSQL) { updateStatement in
            bind(json(filtered.1), at: 1, to: updateStatement)
            sqlite3_bind_double(updateStatement, 2, now)
            bind(documentID.uuidString, at: 3, to: updateStatement)
            guard sqlite3_step(updateStatement) == SQLITE_DONE else { throw databaseError() }
          }
        }
        if !changedIDs.isEmpty {
          try deleteSemanticEmbeddingsUnlocked(documentIDs: changedIDs)
        }
        try executeUnlocked("COMMIT;")
      } catch {
        try rethrowAfterRollbackUnlocked(error)
      }
    }
  }

  func setCorpusRole(_ role: KnowledgeCorpusRole, documentIDs: Set<UUID>) throws {
    guard !documentIDs.isEmpty else { return }
    try withLock {
      try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
      do {
        let now = Date().timeIntervalSince1970
        let updateSQL: String =
          role.allowsRemoteAIUse
          ? """
          UPDATE knowledge_documents
          SET allows_ai_use = 1, allows_local_semantic_index = 1, updated_at = ?
          WHERE id = ? AND is_archived = 0;
          """
          : """
          UPDATE knowledge_documents
          SET allows_ai_use = 0, updated_at = ?
          WHERE id = ? AND is_archived = 0;
          """
        let pinSQL =
          role.isPinnedToAI
          ? "INSERT OR IGNORE INTO knowledge_pinned_documents (document_id) VALUES (?);"
          : "DELETE FROM knowledge_pinned_documents WHERE document_id = ?;"
        for documentID in documentIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
          try withCachedStatementUnlocked(updateSQL) { statement in
            sqlite3_bind_double(statement, 1, now)
            bind(documentID.uuidString, at: 2, to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
            guard sqlite3_changes(handle) == 1 else { throw KnowledgeLibraryError.missingDocument }
          }
          try withCachedStatementUnlocked(pinSQL) { statement in
            bind(documentID.uuidString, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
          }
        }
        invalidateSemanticFlatVectorIndexesUnlocked()
        try executeUnlocked("COMMIT;")
      } catch {
        try rethrowAfterRollbackUnlocked(error)
      }
    }
  }

  func setPinned(_ pinned: Bool, documentID: UUID) throws {
    try withLock {
      try preservingSemanticIndexForMetadataWriteUnlocked {
        try setPinnedUnlocked(pinned, documentID: documentID)
      }
    }
  }

  func setPinnedUnlocked(_ pinned: Bool, documentID: UUID) throws {
    let sql =
      pinned
      ? "INSERT OR IGNORE INTO knowledge_pinned_documents (document_id) VALUES (?);"
      : "DELETE FROM knowledge_pinned_documents WHERE document_id = ?;"
    let requiresDocumentExistenceCheck = try withCachedStatementUnlocked(sql) { statement in
      bind(documentID.uuidString, at: 1, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
      return pinned && sqlite3_changes(handle) == 0
    }
    if requiresDocumentExistenceCheck {
      let documentSQL = "SELECT 1 FROM knowledge_documents WHERE id = ? LIMIT 1;"
      try withCachedStatementUnlocked(documentSQL) { documentStatement in
        bind(documentID.uuidString, at: 1, to: documentStatement)
        guard sqlite3_step(documentStatement) == SQLITE_ROW else {
          throw KnowledgeLibraryError.missingDocument
        }
      }
    }
  }

  func annotations(documentID: UUID) throws -> [KnowledgeAnnotation] {
    try withLock {
      let sql = """
        SELECT id, document_id, revision_id, chunk_id, locator,
               highlighted_text, note, created_at, updated_at
        FROM knowledge_annotations
        WHERE document_id = ?
        ORDER BY updated_at DESC, created_at DESC;
        """
      return try withCachedStatementUnlocked(sql) { statement in
        bind(documentID.uuidString, at: 1, to: statement)
        var output: [KnowledgeAnnotation] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          output.append(try decodeAnnotation(statement))
        }
        try checkStatementCompletion(statement)
        return output
      }
    }
  }

  func saveAnnotation(_ annotation: KnowledgeAnnotation, requiringCurrentRevision: Bool = false)
    throws
  {
    try withLock {
      try preservingSemanticIndexForMetadataWriteUnlocked {
        guard
          try rowExistsUnlocked(
            "SELECT 1 FROM knowledge_documents WHERE id = ? LIMIT 1;",
            values: [annotation.documentID.uuidString]
          )
        else {
          throw KnowledgeLibraryError.missingDocument
        }
        if requiringCurrentRevision {
          guard let revision = annotation.revisionID,
            try rowExistsUnlocked(
              "SELECT 1 FROM knowledge_documents WHERE id = ? AND is_archived = 0 AND current_revision_id = ? LIMIT 1;",
              values: [annotation.documentID.uuidString, revision.uuidString])
          else { throw KnowledgeLibraryError.missingRevision }
        }
        if let revisionID = annotation.revisionID {
          guard
            try rowExistsUnlocked(
              "SELECT 1 FROM knowledge_revisions WHERE id = ? AND document_id = ? LIMIT 1;",
              values: [revisionID.uuidString, annotation.documentID.uuidString]
            )
          else {
            throw KnowledgeLibraryError.missingRevision
          }
        }
        if let chunkID = annotation.chunkID {
          var sql = "SELECT 1 FROM knowledge_chunks WHERE id = ? AND document_id = ?"
          var values = [chunkID.uuidString, annotation.documentID.uuidString]
          if let revisionID = annotation.revisionID {
            sql += " AND revision_id = ?"
            values.append(revisionID.uuidString)
          }
          sql += " LIMIT 1;"
          guard try rowExistsUnlocked(sql, values: values) else {
            throw KnowledgeLibraryError.invalidMetadata("标注位置不属于这条资料。")
          }
        }
        let sql = """
          INSERT INTO knowledge_annotations (
            id, document_id, revision_id, chunk_id, locator,
            highlighted_text, note, created_at, updated_at
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(id) DO UPDATE SET
            revision_id = excluded.revision_id,
            chunk_id = excluded.chunk_id,
            locator = excluded.locator,
            highlighted_text = excluded.highlighted_text,
            note = excluded.note,
            updated_at = excluded.updated_at
          WHERE knowledge_annotations.document_id = excluded.document_id;
          """
        try withCachedStatementUnlocked(sql) { statement in
          bind(annotation.id.uuidString, at: 1, to: statement)
          bind(annotation.documentID.uuidString, at: 2, to: statement)
          bindOptional(annotation.revisionID?.uuidString, at: 3, to: statement)
          bindOptional(annotation.chunkID?.uuidString, at: 4, to: statement)
          bindOptional(annotation.locator, at: 5, to: statement)
          bind(annotation.highlightedText, at: 6, to: statement)
          bind(annotation.note, at: 7, to: statement)
          sqlite3_bind_double(statement, 8, annotation.createdAt.timeIntervalSince1970)
          sqlite3_bind_double(statement, 9, annotation.updatedAt.timeIntervalSince1970)
          guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
          guard sqlite3_changes(handle) == 1 else {
            throw KnowledgeLibraryError.invalidMetadata("标注标识与资料不匹配。")
          }
        }
      }
    }
  }

  func deleteAnnotation(id: UUID) throws {
    try withLock {
      try preservingSemanticIndexForMetadataWriteUnlocked {
        let sql = "DELETE FROM knowledge_annotations WHERE id = ?;"
        try withCachedStatementUnlocked(sql) { statement in
          bind(id.uuidString, at: 1, to: statement)
          guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
          guard sqlite3_changes(handle) == 1 else { throw KnowledgeLibraryError.missingDocument }
        }
      }
    }
  }

  func backlinks(documentID: UUID) throws -> [KnowledgeBacklink] {
    try withLock {
      let sql = """
        SELECT b.id, b.cited_document_id, b.chunk_id, b.target_kind, b.target_id,
               b.target_title, b.target_location, b.created_at,
               COALESCE(c.locator, c.heading_path), c.content, c.revision_id
        FROM knowledge_backlinks b
        JOIN knowledge_chunks c ON c.id = b.chunk_id AND c.document_id = b.cited_document_id
        WHERE b.cited_document_id = ?
        ORDER BY b.created_at DESC, b.target_title COLLATE NOCASE ASC, c.ordinal ASC;
        """
      return try withCachedStatementUnlocked(sql) { statement in
        bind(documentID.uuidString, at: 1, to: statement)
        var output: [KnowledgeBacklink] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          output.append(try decodeBacklink(statement))
        }
        try checkStatementCompletion(statement)
        return output
      }
    }
  }

  func backlinks(
    targetKind: KnowledgeBacklinkTargetKind,
    targetID: String
  ) throws -> [KnowledgeBacklink] {
    try withLock {
      let sql = """
        SELECT b.id, b.cited_document_id, b.chunk_id, b.target_kind, b.target_id,
               b.target_title, b.target_location, b.created_at,
               COALESCE(c.locator, c.heading_path), c.content, c.revision_id
        FROM knowledge_backlinks b
        JOIN knowledge_chunks c ON c.id = b.chunk_id AND c.document_id = b.cited_document_id
        WHERE b.target_kind = ? AND b.target_id = ?
        ORDER BY b.created_at DESC, b.target_title COLLATE NOCASE ASC, c.ordinal ASC;
        """
      return try withCachedStatementUnlocked(sql) { statement in
        bind(targetKind.rawValue, at: 1, to: statement)
        bind(targetID, at: 2, to: statement)
        var output: [KnowledgeBacklink] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          output.append(try decodeBacklink(statement))
        }
        try checkStatementCompletion(statement)
        return output
      }
    }
  }

  func recordBacklinks(
    citations: [KnowledgeCitation],
    target: KnowledgeBacklinkTarget
  ) throws {
    guard !citations.isEmpty else { return }
    try withLock {
      try preservingSemanticIndexForMetadataWriteUnlocked {
        try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
          for citation in citations {
            guard
              try rowExistsUnlocked(
                "SELECT 1 FROM knowledge_chunks WHERE id = ? AND document_id = ? LIMIT 1;",
                values: [citation.chunkID.uuidString, citation.documentID.uuidString]
              )
            else {
              throw KnowledgeLibraryError.invalidMetadata("引用片段不属于指定资料。")
            }
          }
          try upsertBacklinksUnlocked(
            references: citations.map { ($0.documentID, $0.chunkID) }, target: target)
          try executeUnlocked("COMMIT;")
        } catch {
          try rethrowAfterRollbackUnlocked(error)
        }
      }
    }
  }

  /// Resolves and persists against one captured revision under the same SQLite write transaction.
  func recordDocumentBacklink(
    documentID: UUID, revisionID: UUID, quotedExcerpt: String?, target: KnowledgeBacklinkTarget
  ) throws {
    try withLock {
      try preservingSemanticIndexForMetadataWriteUnlocked {
        try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
          let chunkID = try documentBacklinkChunkUnlocked(
            documentID: documentID, revisionID: revisionID, quotedExcerpt: quotedExcerpt)
          try upsertBacklinksUnlocked(references: [(documentID, chunkID)], target: target)
          try executeUnlocked("COMMIT;")
        } catch {
          try rethrowAfterRollbackUnlocked(error)
        }
      }
    }
  }

  private func documentBacklinkChunkUnlocked(
    documentID: UUID, revisionID: UUID, quotedExcerpt: String?
  ) throws -> UUID {
    let sql = """
      SELECT c.id
      FROM knowledge_chunks c
      JOIN knowledge_revisions r ON r.id = c.revision_id AND r.document_id = c.document_id
      JOIN knowledge_documents d ON d.id = c.document_id
      WHERE c.document_id = ? AND c.revision_id = ? AND d.is_archived = 0
        AND NOT EXISTS (
          SELECT 1 FROM knowledge_note_metadata m
          WHERE m.document_id = d.id AND m.is_archived = 1
        )
      ORDER BY CASE WHEN ? <> '' AND instr(c.content, ?) > 0 THEN 0 ELSE 1 END,
               c.ordinal ASC, c.id ASC
      LIMIT 1;
      """
    return try withCachedStatementUnlocked(sql) { statement in
      let quote = KnowledgeChunkingService.normalizedText(quotedExcerpt ?? "")
      bind(documentID.uuidString, at: 1, to: statement)
      bind(revisionID.uuidString, at: 2, to: statement)
      bind(quote, at: 3, to: statement)
      bind(quote, at: 4, to: statement)
      let result = sqlite3_step(statement)
      if result == SQLITE_ROW {
        return try requiredUUID(statement, 0, field: "knowledge_chunks.id")
      }
      guard result == SQLITE_DONE else { throw databaseError() }
      throw KnowledgeLibraryError.missingRevision
    }
  }

  private func upsertBacklinksUnlocked(
    references: [(documentID: UUID, chunkID: UUID)], target: KnowledgeBacklinkTarget
  ) throws {
    let sql = """
      INSERT INTO knowledge_backlinks (
        id, cited_document_id, chunk_id, target_kind, target_id,
        target_title, target_location, created_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(cited_document_id, chunk_id, target_kind, target_id)
      DO UPDATE SET
        target_title = excluded.target_title,
        target_location = excluded.target_location,
        created_at = excluded.created_at;
      """
    let now = Date().timeIntervalSince1970
    try withCachedStatementUnlocked(sql) { statement in
      for reference in references {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        bind(UUID().uuidString, at: 1, to: statement)
        bind(reference.documentID.uuidString, at: 2, to: statement)
        bind(reference.chunkID.uuidString, at: 3, to: statement)
        bind(target.kind.rawValue, at: 4, to: statement)
        bind(target.id, at: 5, to: statement)
        bind(target.title, at: 6, to: statement)
        bindOptional(target.location, at: 7, to: statement)
        sqlite3_bind_double(statement, 8, now)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
      }
    }
  }
}
