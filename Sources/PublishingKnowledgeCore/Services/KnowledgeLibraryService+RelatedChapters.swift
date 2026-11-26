import Foundation

extension KnowledgeLibraryService {
  public func relatedChapters(
    documentID: UUID,
    anchorChunkID: UUID? = nil,
    limit: Int = 8
  ) throws -> [KnowledgeRelatedChapter] {
    try checkSearchCancellation()
    guard limit > 0 else { return [] }
    let database = try database()
    try checkSearchCancellation()
    let records = try database.semanticIndexRecords()
    try checkSearchCancellation()
    var documentRecords: [KnowledgeSemanticIndexRecord] = []
    for record in records {
      try checkSearchCancellation()
      if record.document.id == documentID {
        documentRecords.append(record)
      }
    }
    guard
      let anchor = anchorChunkID.flatMap({ chunkID in
        documentRecords.first { $0.chunk.id == chunkID }
      }) ?? documentRecords.first
    else { return [] }

    let anchorText: String
    if anchorChunkID != nil {
      anchorText = anchor.searchableText
    } else {
      anchorText =
        ([
          anchor.document.title,
          anchor.document.summary,
          anchor.document.authors.joined(separator: " "),
          anchor.document.tags.joined(separator: " "),
        ] + documentRecords.prefix(3).map(\.chunk.content))
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    var semanticScores: [UUID: Double] = [:]
    let queryVectors = semanticEmbeddingService.vectors(for: anchorText, role: .query)
    try checkSearchCancellation()
    for queryVector in queryVectors {
      try checkSearchCancellation()
      try ensureSemanticIndex(for: queryVector, database: database)
      try checkSearchCancellation()
      let matches = try database.semanticSearch(
        queryVector: queryVector,
        limit: min(max(records.count, limit * 12), 240),
        onlyRemoteAIAllowed: false
      )
      for match in matches {
        try checkSearchCancellation()
        semanticScores[match.chunk.id] = max(
          semanticScores[match.chunk.id, default: 0],
          match.score
        )
      }
    }

    return try KnowledgeRelatedChapterRankingService().recommendations(
      anchor: anchor,
      candidates: records,
      semanticScores: semanticScores,
      limit: limit,
      cancellationCheck: { try self.checkSearchCancellation() }
    )
  }

  public func relatedChaptersAsync(
    documentID: UUID,
    anchorChunkID: UUID? = nil,
    limit: Int = 8
  ) async throws -> [KnowledgeRelatedChapter] {
    try Task.checkCancellation()
    let service = self
    let task = Task.detached(priority: .utility) {
      try service.relatedChapters(
        documentID: documentID,
        anchorChunkID: anchorChunkID,
        limit: limit
      )
    }
    return try await withTaskCancellationHandler {
      let result = try await task.value
      try Task.checkCancellation()
      return result
    } onCancel: {
      task.cancel()
    }
  }
}
