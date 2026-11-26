import Foundation
import SQLite3

/// Application schemas use explicit FTS writes, never SQL triggers or views.
/// Inspect this before reading backup content or migrating a supplied database.
enum SQLiteSchemaBoundary {
  static func validate(_ handle: OpaquePointer?) throws {
    var statement: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        handle,
        "SELECT 1 FROM sqlite_schema WHERE lower(type) IN ('trigger', 'view') LIMIT 1;",
        -1, &statement, nil
      ) == SQLITE_OK
    else {
      throw failure(handle)
    }
    defer { sqlite3_finalize(statement) }
    switch sqlite3_step(statement) {
    case SQLITE_DONE: return
    case SQLITE_ROW:
      throw NSError(
        domain: "SQLiteSchemaBoundary", code: Int(SQLITE_SCHEMA),
        userInfo: [
          NSLocalizedDescriptionKey: "SQLite schema contains unsupported triggers or views."
        ]
      )
    default: throw failure(handle)
    }
  }

  private static func failure(_ handle: OpaquePointer?) -> Error {
    NSError(
      domain: "SQLiteSchemaBoundary", code: Int(sqlite3_errcode(handle)),
      userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(handle))]
    )
  }
}
