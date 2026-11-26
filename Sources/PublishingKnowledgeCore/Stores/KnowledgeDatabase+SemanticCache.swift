import SQLite3

extension KnowledgeDatabase {
  func invalidateSemanticFlatVectorIndexesUnlocked() {
    semanticFlatVectorIndexes.removeAll()
    semanticFlatVectorIndexChangeToken = Int64(sqlite3_total_changes(handle))
  }

  /// Only wrap writes confined to folder labels, annotations, backlinks, or pins.
  /// These tables do not change vectors, candidate eligibility, or tie-breaking.
  /// Advance a current local token only on success; a prior unknown write or a
  /// failed transaction must still force conservative invalidation. External
  /// commits remain independently observable through data_version. Callers hold
  /// the database lock for the complete write, including transaction commit.
  func preservingSemanticIndexForMetadataWriteUnlocked<Value>(
    _ operation: () throws -> Value
  ) rethrows -> Value {
    let wasCurrent = semanticFlatVectorIndexChangeToken == Int64(sqlite3_total_changes(handle))
    let result = try operation()
    if wasCurrent {
      semanticFlatVectorIndexChangeToken = Int64(sqlite3_total_changes(handle))
    }
    return result
  }

  /// total_changes observes this connection, including rolled-back writes;
  /// data_version observes commits from other connections. Never advance the
  /// external token after scanning: a concurrent commit must invalidate the next
  /// search even if it arrived while the snapshot was being built.
  func refreshSemanticFlatVectorIndexChangesUnlocked() throws {
    let currentChangeToken = Int64(sqlite3_total_changes(handle))
    let currentDataVersion = try scalarIntUnlocked("PRAGMA data_version;")
    if currentChangeToken != semanticFlatVectorIndexChangeToken
      || currentDataVersion != semanticFlatVectorIndexDataVersion
    {
      semanticFlatVectorIndexes.removeAll()
      semanticFlatVectorIndexChangeToken = currentChangeToken
      semanticFlatVectorIndexDataVersion = currentDataVersion
    }
  }
}
