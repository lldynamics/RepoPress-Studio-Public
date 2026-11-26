import Foundation
import SQLite3

extension KnowledgeDatabase {
  func sharedImportReceipt(inboxID: UUID) throws -> KnowledgeSharedImportReceipt? {
    try withLock {
      try withCachedStatementUnlocked(
        "SELECT payload_json FROM knowledge_shared_import_receipts WHERE inbox_id = ?;"
      ) { statement in
        bind(inboxID.uuidString, at: 1, to: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW else {
          guard result == SQLITE_DONE else { throw databaseError() }
          return nil
        }
        guard let value = text(statement, 0) else { throw databaseError() }
        return try JSONDecoder().decode(
          KnowledgeSharedImportReceipt.self, from: Data(value.utf8))
      }
    }
  }

  func insertSharedImportReceiptUnlocked(_ receipt: KnowledgeSharedImportReceipt) throws {
    let payload = try JSONEncoder().encode(receipt)
    try withCachedStatementUnlocked(
      "INSERT INTO knowledge_shared_import_receipts (inbox_id, payload_json) VALUES (?, ?);"
    ) { statement in
      bind(receipt.identity.inboxID.uuidString, at: 1, to: statement)
      bind(String(decoding: payload, as: UTF8.self), at: 2, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
    }
  }
}
