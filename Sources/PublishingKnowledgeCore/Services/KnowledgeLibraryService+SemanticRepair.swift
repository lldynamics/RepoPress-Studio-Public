import Foundation

extension KnowledgeLibraryService {
  func repairSemanticVectorsSynchronously() throws -> KnowledgeSemanticRepairReport {
    try repairSemanticVectorsSynchronously(matchingDocumentIDs: nil)
  }

  func repairSemanticVectorsSynchronously(
    documentIDs: Set<UUID>
  ) throws -> KnowledgeSemanticRepairReport {
    guard !documentIDs.isEmpty else {
      return KnowledgeSemanticRepairReport(
        scannedChunkCount: 0,
        regeneratedVectorCount: 0,
        modelIdentifiers: []
      )
    }
    return try repairSemanticVectorsSynchronously(matchingDocumentIDs: documentIDs)
  }

  private func repairSemanticVectorsSynchronously(
    matchingDocumentIDs documentIDs: Set<UUID>?
  ) throws -> KnowledgeSemanticRepairReport {
    try Task.checkCancellation()
    cancelSemanticBackfillTasks()
    semanticBackfillLock.lock()
    let generation = semanticBackfillGeneration
    semanticBackfillLock.unlock()

    let database = try database()
    let records =
      if let documentIDs {
        try database.semanticIndexRecords(documentIDs: documentIDs)
      } else {
        try database.semanticIndexRecords()
      }
    let rebuilt = try rebuiltSemanticEmbeddings(for: records)
    let preserved = try temporarilyUnavailableStoredModelIdentifiers(database)

    while !semanticBackfillLock.lock(before: Date(timeIntervalSinceNow: 0.02)) {
      try Task.checkCancellation()
    }
    defer { semanticBackfillLock.unlock() }
    guard semanticBackfillGeneration == generation, !Task.isCancelled else {
      throw CancellationError()
    }
    if let documentIDs {
      try database.replaceSemanticEmbeddings(
        documentIDs: documentIDs,
        embeddings: rebuilt.embeddings,
        preservingModelIdentifiers: preserved
      )
    } else {
      try database.replaceAllSemanticEmbeddings(
        rebuilt.embeddings,
        preservingModelIdentifiers: preserved
      )
    }
    backfilledSemanticModelIDs.removeAll()
    return KnowledgeSemanticRepairReport(
      scannedChunkCount: records.count,
      regeneratedVectorCount: rebuilt.embeddings.count,
      modelIdentifiers: Array(rebuilt.modelIdentifiers)
    )
  }

  func rebuiltSemanticEmbeddings(
    for records: [KnowledgeSemanticIndexRecord]
  ) throws -> (embeddings: [KnowledgeChunkEmbedding], modelIdentifiers: Set<String>) {
    var embeddings: [KnowledgeChunkEmbedding] = []
    var modelIdentifiers = Set<String>()
    for record in records {
      try Task.checkCancellation()
      let vectors = semanticEmbeddingService.vectors(for: record.searchableText, role: .passage)
      try Task.checkCancellation()
      for vector in vectors {
        modelIdentifiers.insert(vector.modelIdentifier)
        embeddings.append(
          KnowledgeChunkEmbedding(
            chunkID: record.chunk.id,
            revisionID: record.chunk.revisionID,
            vector: vector,
            inputHash: record.searchableTextHash
          ))
      }
    }
    try Task.checkCancellation()
    return (embeddings, modelIdentifiers)
  }

  func temporarilyUnavailableStoredModelIdentifiers(_ database: KnowledgeDatabase) throws -> Set<
    String
  > {
    Set(
      try database.semanticEmbeddingChunkIDsByModelIdentifier().keys.filter {
        semanticEmbeddingService.availability(forStoredModelIdentifier: $0)
          == .temporarilyUnavailable
      })
  }
}
