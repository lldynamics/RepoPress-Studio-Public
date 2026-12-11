import Foundation
import PublishingCoreSupport
import SQLite3

extension KnowledgeDatabase {
  func backupInspectionUnlocked(
    validateIntegrity: Bool
  ) throws -> KnowledgePersistenceInspection {
    if validateIntegrity {
      try withCachedStatementUnlocked("PRAGMA quick_check;") { quickCheck in
        guard sqlite3_step(quickCheck) == SQLITE_ROW,
          text(quickCheck, 0)?.lowercased() == "ok"
        else {
          throw KnowledgeLibraryBackupError.databaseIntegrity(
            text(quickCheck, 0) ?? "PRAGMA quick_check 未通过"
          )
        }
      }

      try withCachedStatementUnlocked("PRAGMA foreign_key_check;") { foreignKeyCheck in
        let foreignKeyResult = sqlite3_step(foreignKeyCheck)
        guard foreignKeyResult == SQLITE_DONE else {
          let table = text(foreignKeyCheck, 0) ?? "未知数据表"
          throw KnowledgeLibraryBackupError.databaseIntegrity("外键约束无效：\(table)")
        }
      }
    }

    var references = Set<String>()
    try withCachedStatementUnlocked(
      """
      SELECT original_storage_ref
      FROM knowledge_revisions
      WHERE original_storage_ref IS NOT NULL AND original_storage_ref <> ''
      UNION
      SELECT captured_text_storage_ref
      FROM knowledge_revisions
      WHERE captured_text_storage_ref IS NOT NULL AND captured_text_storage_ref <> ''
      UNION
      SELECT normalized_storage_ref
      FROM knowledge_revisions
      WHERE normalized_storage_ref <> ''
      ;
      """
    ) { referenceStatement in
      while sqlite3_step(referenceStatement) == SQLITE_ROW {
        if let reference = text(referenceStatement, 0) {
          references.insert(reference)
        }
      }
      try checkStatementCompletion(referenceStatement)
    }
    // Backups made before schema v11 do not contain this table. They remain
    // valid restorable snapshots and simply cannot reference note attachments.
    if try tableExistsUnlocked("knowledge_note_attachments") {
      try withCachedStatementUnlocked(
        "SELECT storage_ref FROM knowledge_note_attachments WHERE storage_ref <> '';"
      ) { referenceStatement in
        while sqlite3_step(referenceStatement) == SQLITE_ROW {
          if let reference = text(referenceStatement, 0) {
            references.insert(reference)
          }
        }
        try checkStatementCompletion(referenceStatement)
      }
    }

    var titles: [String] = []
    try withCachedStatementUnlocked(
      """
      SELECT title FROM knowledge_documents
      ORDER BY updated_at DESC, title COLLATE NOCASE ASC
      LIMIT 5;
      """
    ) { titleStatement in
      while sqlite3_step(titleStatement) == SQLITE_ROW {
        if let title = text(titleStatement, 0) { titles.append(title) }
      }
      try checkStatementCompletion(titleStatement)
    }

    return KnowledgePersistenceInspection(
      userVersion: try scalarIntUnlocked("PRAGMA user_version;"),
      documentCount: try scalarIntUnlocked("SELECT COUNT(*) FROM knowledge_documents;"),
      folderCount: try scalarIntUnlocked("SELECT COUNT(*) FROM knowledge_folders;"),
      revisionCount: try scalarIntUnlocked("SELECT COUNT(*) FROM knowledge_revisions;"),
      chunkCount: try scalarIntUnlocked("SELECT COUNT(*) FROM knowledge_chunks;"),
      storageReferences: references,
      sampleTitles: titles
    )
  }

  func allStorageReferences() throws -> Set<String> {
    try withLock {
      var references = Set<String>()
      try withCachedStatementUnlocked(
        """
        SELECT original_storage_ref FROM knowledge_revisions
        WHERE original_storage_ref IS NOT NULL AND original_storage_ref <> ''
        UNION
        SELECT captured_text_storage_ref FROM knowledge_revisions
        WHERE captured_text_storage_ref IS NOT NULL AND captured_text_storage_ref <> ''
        UNION
        SELECT normalized_storage_ref FROM knowledge_revisions
        WHERE normalized_storage_ref <> ''
        ;
        """
      ) { statement in
        while sqlite3_step(statement) == SQLITE_ROW {
          if let reference = text(statement, 0) { references.insert(reference) }
        }
        try checkStatementCompletion(statement)
      }
      if try tableExistsUnlocked("knowledge_note_attachments") {
        try withCachedStatementUnlocked(
          "SELECT storage_ref FROM knowledge_note_attachments WHERE storage_ref <> '';"
        ) { statement in
          while sqlite3_step(statement) == SQLITE_ROW {
            if let reference = text(statement, 0) { references.insert(reference) }
          }
          try checkStatementCompletion(statement)
        }
      }
      return references
    }
  }

  func scalarIntUnlocked(_ sql: String) throws -> Int {
    try withCachedStatementUnlocked(sql) { statement in
      guard sqlite3_step(statement) == SQLITE_ROW else { throw databaseError() }
      return Int(sqlite3_column_int64(statement, 0))
    }
  }

  private func tableExistsUnlocked(_ name: String) throws -> Bool {
    try withCachedStatementUnlocked(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;"
    ) { statement in
      bind(name, at: 1, to: statement)
      let result = sqlite3_step(statement)
      guard result == SQLITE_ROW || result == SQLITE_DONE else { throw databaseError() }
      return result == SQLITE_ROW
    }
  }
}
