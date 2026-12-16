import Foundation
import SQLite3

extension KnowledgeDatabase {
  func invalidateSemanticFlatVectorIndexesUnlocked() {
    semanticFlatVectorIndexes.removeAll()
    semanticFlatVectorIndexChangeToken = Int64(sqlite3_total_changes(handle))
  }

  /// Evicts only the specified model snapshots while keeping untouched models
  /// warm when this connection's change token was already synchronized.
  func invalidateSemanticFlatVectorIndexesUnlocked(modelIdentifiers: Set<String>) {
    guard !modelIdentifiers.isEmpty else { return }
    semanticFlatVectorIndexes.remove(modelIdentifiers: modelIdentifiers)
  }

  /// Evicts all model snapshots except those explicitly preserved by a scoped
  /// embedding replacement (for example, keeping a ready local model warm while
  /// another provider's vectors are rebuilt).
  func invalidateSemanticFlatVectorIndexesUnlocked(
    preservingModelIdentifiers preserved: Set<String>
  ) {
    semanticFlatVectorIndexes.removeAll(exceptModelIdentifiers: preserved)
  }

  func preservingUntouchedSemanticModelsUnlocked<Value>(
    evictingModels modelIdentifiers: Set<String>,
    _ operation: () throws -> Value
  ) rethrows -> Value {
    try preservingSemanticIndexForMetadataWriteUnlocked {
      invalidateSemanticFlatVectorIndexesUnlocked(modelIdentifiers: modelIdentifiers)
      return try operation()
    }
  }

  func preservingSemanticModelsUnlocked<Value>(
    preservingModelIdentifiers preserved: Set<String>,
    evictingModels modelIdentifiers: Set<String>,
    _ operation: () throws -> Value
  ) rethrows -> Value {
    let retained = preserved.subtracting(modelIdentifiers)
    guard !retained.isEmpty else {
      invalidateSemanticFlatVectorIndexesUnlocked()
      return try operation()
    }
    return try preservingSemanticIndexForMetadataWriteUnlocked {
      invalidateSemanticFlatVectorIndexesUnlocked(preservingModelIdentifiers: retained)
      return try operation()
    }
  }

  func upsertSemanticEmbeddings(_ embeddings: [KnowledgeChunkEmbedding]) throws {
    guard !embeddings.isEmpty else { return }
    try Task.checkCancellation()
    let models = Set(embeddings.map(\.vector.modelIdentifier))
    try withCancellableLock {
      try preservingUntouchedSemanticModelsUnlocked(evictingModels: models) {
        try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
          try upsertSemanticEmbeddingsUnlocked(embeddings, invalidateAllModels: false)
          try executeUnlocked("COMMIT;")
        } catch {
          try rethrowAfterRollbackUnlocked(error)
        }
      }
    }
  }

  func replaceSemanticEmbeddings(
    documentIDs: Set<UUID>,
    embeddings: [KnowledgeChunkEmbedding],
    preservingModelIdentifiers: Set<String> = []
  ) throws {
    guard !documentIDs.isEmpty else { return }
    try Task.checkCancellation()
    let updatedModels = Set(embeddings.map(\.vector.modelIdentifier))
    try withCancellableLock {
      try preservingSemanticModelsUnlocked(
        preservingModelIdentifiers: preservingModelIdentifiers, evictingModels: updatedModels
      ) {
        try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
          try deleteSemanticEmbeddingsUnlocked(
            documentIDs: documentIDs, preservingModelIdentifiers: preservingModelIdentifiers,
            invalidateAllModels: false)
          try Task.checkCancellation()
          try upsertSemanticEmbeddingsUnlocked(embeddings, invalidateAllModels: false)
          try Task.checkCancellation()
          try executeUnlocked("COMMIT;")
        } catch {
          try rethrowAfterRollbackUnlocked(error)
        }
      }
    }
  }

  func replaceAllSemanticEmbeddings(
    _ embeddings: [KnowledgeChunkEmbedding],
    preservingModelIdentifiers: Set<String> = []
  ) throws {
    try Task.checkCancellation()
    let updatedModels = Set(embeddings.map(\.vector.modelIdentifier))
    try withCancellableLock {
      try preservingSemanticModelsUnlocked(
        preservingModelIdentifiers: preservingModelIdentifiers, evictingModels: updatedModels
      ) {
        try executeUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
          if preservingModelIdentifiers.isEmpty {
            try executeUnlocked("DELETE FROM knowledge_chunk_embeddings;")
          } else {
            let placeholders = Array(repeating: "?", count: preservingModelIdentifiers.count)
              .joined(
                separator: ", ")
            try withUncachedStatementUnlocked(
              "DELETE FROM knowledge_chunk_embeddings WHERE model_id NOT IN (\(placeholders));"
            ) { statement in
              for (offset, identifier) in preservingModelIdentifiers.sorted().enumerated() {
                bind(identifier, at: Int32(offset + 1), to: statement)
              }
              guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseError() }
            }
          }
          try Task.checkCancellation()
          try upsertSemanticEmbeddingsUnlocked(embeddings, invalidateAllModels: false)
          try Task.checkCancellation()
          try executeUnlocked("COMMIT;")
        } catch {
          try rethrowAfterRollbackUnlocked(error)
        }
      }
    }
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
