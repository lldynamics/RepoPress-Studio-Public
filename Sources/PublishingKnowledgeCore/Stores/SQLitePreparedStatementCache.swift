import Foundation
import SQLite3

/// A lightweight, lock-coordinated prepared statement cache for SQLite connections.
/// Reuses precompiled `sqlite3_stmt` instances across query invocations,
/// eliminating query parsing and bytecode compilation overhead.
package final class SQLitePreparedStatementCache: @unchecked Sendable {
  private let capacity: Int
  private var statements: [String: OpaquePointer] = [:]
  private var insertionOrder: [String] = []
  private var activeStatements: Set<OpaquePointer> = []
  private var uncachedStatements: Set<OpaquePointer> = []

  package init(capacity: Int = 64) {
    self.capacity = max(8, capacity)
  }

  deinit {
    finalizeAll()
  }

  /// Prepares an uncached one-off statement that the caller must finalize.
  package func prepareUncached(
    for sql: String,
    database: OpaquePointer?
  ) throws -> OpaquePointer {
    try prepareStatement(for: sql, database: database)
  }

  /// Retrieves a reusable prepared statement from the cache (resetting bindings),
  /// or compiles a new one using `sqlite3_prepare_v2` and inserts it into the cache.
  /// Active statements are never evicted or reused re-entrantly while checked out.
  package func statement(
    for sql: String,
    database: OpaquePointer?
  ) throws -> OpaquePointer {
    if let cached = statements[sql] {
      if !activeStatements.contains(cached) {
        sqlite3_reset(cached)
        sqlite3_clear_bindings(cached)
        activeStatements.insert(cached)
        return cached
      }
      let uncached = try prepareStatement(for: sql, database: database)
      uncachedStatements.insert(uncached)
      return uncached
    }

    let statement = try prepareStatement(for: sql, database: database)

    if statements.count >= capacity {
      if let evictIndex = insertionOrder.firstIndex(where: { key in
        statements[key].map { !activeStatements.contains($0) } ?? true
      }) {
        let oldestSQL = insertionOrder.remove(at: evictIndex)
        if let evicted = statements.removeValue(forKey: oldestSQL) {
          sqlite3_finalize(evicted)
        }
      } else {
        uncachedStatements.insert(statement)
        return statement
      }
    }

    statements[sql] = statement
    insertionOrder.append(sql)
    activeStatements.insert(statement)
    return statement
  }

  /// Resets a cached statement after execution, or finalizes an overflow/re-entrant statement.
  package func reset(_ statement: OpaquePointer?) {
    guard let statement else { return }
    if uncachedStatements.remove(statement) != nil {
      sqlite3_finalize(statement)
      return
    }
    activeStatements.remove(statement)
    sqlite3_reset(statement)
    sqlite3_clear_bindings(statement)
  }

  /// Finalizes and discards all cached statements. Must be called before closing the database handle.
  package func finalizeAll() {
    for (_, statement) in statements {
      sqlite3_finalize(statement)
    }
    for statement in uncachedStatements {
      sqlite3_finalize(statement)
    }
    statements.removeAll(keepingCapacity: false)
    insertionOrder.removeAll(keepingCapacity: false)
    activeStatements.removeAll(keepingCapacity: false)
    uncachedStatements.removeAll(keepingCapacity: false)
  }

  private func prepareStatement(
    for sql: String,
    database: OpaquePointer?
  ) throws -> OpaquePointer {
    guard let database else {
      throw KnowledgeLibraryError.database("数据库尚未打开")
    }
    var newStatement: OpaquePointer?
    guard sqlite3_prepare_v2(database, sql, -1, &newStatement, nil) == SQLITE_OK,
      let statement = newStatement
    else {
      let message = String(cString: sqlite3_errmsg(database))
      throw KnowledgeLibraryError.database(message)
    }
    return statement
  }
}
