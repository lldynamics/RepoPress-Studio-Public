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
    let documentRecords = try database.semanticIndexRecords(documentIDs: [documentID])
    try checkSearchCancellation()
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
    var candidatesByChunkID: [UUID: KnowledgeSemanticIndexRecord] = [:]
    for record in documentRecords {
      candidatesByChunkID[record.chunk.id] = record
    }

    let queryVectors = semanticEmbeddingService.vectors(for: anchorText, role: .query)
    try checkSearchCancellation()
    let semanticCandidateLimit = min(max(limit * 24, 128), 240)
    for queryVector in queryVectors {
      try checkSearchCancellation()
      try ensureSemanticIndex(for: queryVector, database: database)
      try checkSearchCancellation()
      let matches = try database.semanticSearch(
        queryVector: queryVector,
        limit: semanticCandidateLimit,
        onlyRemoteAIAllowed: false
      )
      for match in matches {
        try checkSearchCancellation()
        semanticScores[match.chunk.id] = max(
          semanticScores[match.chunk.id, default: 0],
          match.score
        )
        candidatesByChunkID[match.chunk.id] = KnowledgeSemanticIndexRecord(
          document: match.document,
          chunk: match.chunk
        )
      }
    }

    let metadataCandidateDocumentIDs = try relatedMetadataCandidateDocumentIDs(
      for: anchor.document,
      database: database
    )
    if !metadataCandidateDocumentIDs.isEmpty {
      let metadataRecords = try database.semanticIndexRecords(
        documentIDs: metadataCandidateDocumentIDs
      )
      for record in metadataRecords {
        try checkSearchCancellation()
        candidatesByChunkID[record.chunk.id] = record
      }
    }

    return try KnowledgeRelatedChapterRankingService().recommendations(
      anchor: anchor,
      candidates: Array(candidatesByChunkID.values),
      semanticScores: semanticScores,
      limit: limit,
      cancellationCheck: { try self.checkSearchCancellation() }
    )
  }

  private func relatedMetadataCandidateDocumentIDs(
    for anchorDocument: KnowledgeDocument,
    database: KnowledgeDatabase
  ) throws -> Set<UUID> {
    let collectionService = KnowledgeSmartCollectionService()
    let anchorAuthors = Set(
      anchorDocument.authors.map(Self.normalizedRelatedKey).filter { !$0.isEmpty })
    let anchorTags = Set(anchorDocument.tags.map(Self.normalizedRelatedKey).filter { !$0.isEmpty })
    let anchorDomain = collectionService.sourceDomain(for: anchorDocument)
    guard !anchorAuthors.isEmpty || !anchorTags.isEmpty || anchorDomain != nil else { return [] }

    let documents = try database.documents()
    var matchedIDs = Set<UUID>()
    for document in documents
    where document.id != anchorDocument.id && document.allowsLocalSemanticIndex {
      try checkSearchCancellation()
      let sharesAuthor =
        !anchorAuthors.isEmpty
        && document.authors.contains { anchorAuthors.contains(Self.normalizedRelatedKey($0)) }
      let sharesTag =
        !anchorTags.isEmpty
        && document.tags.contains { anchorTags.contains(Self.normalizedRelatedKey($0)) }
      let sharesDomain =
        anchorDomain != nil && collectionService.sourceDomain(for: document) == anchorDomain
      if sharesAuthor || sharesTag || sharesDomain {
        matchedIDs.insert(document.id)
      }
    }
    return matchedIDs
  }

  private static func normalizedRelatedKey(_ value: String) -> String {
    value
      .folding(
        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current
      )
      .lowercased()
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
