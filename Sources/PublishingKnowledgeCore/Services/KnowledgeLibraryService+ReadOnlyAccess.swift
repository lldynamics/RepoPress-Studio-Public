import Foundation

extension KnowledgeLibraryService {
  public func annotations(documentID: UUID) throws -> [KnowledgeAnnotation] {
    try database().annotations(documentID: documentID)
  }

  public func annotationsAsync(documentID: UUID) async throws -> [KnowledgeAnnotation] {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.annotations(documentID: documentID)
    }
  }

  /// Lexical lookup for remote AI excludes unapproved documents and does not
  /// trigger semantic-index creation or backfill.
  package func lexicalSearchForRemoteAI(
    query: String,
    limit: Int
  ) throws -> [KnowledgeSearchResult] {
    try lexicalSearchReadOnly(query: query, limit: limit, onlyRemoteAIAllowed: true)
  }

  /// Read-only lexical search that never triggers semantic-index backfill or
  /// background writes. Safe for headless CLI and MCP queries.
  public func lexicalSearchReadOnly(
    query: String,
    limit: Int,
    onlyRemoteAIAllowed: Bool = false
  ) throws -> [KnowledgeSearchResult] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, limit > 0 else { return [] }
    let database = try database()
    try Task.checkCancellation()
    return try database.search(
      query: trimmed,
      limit: limit,
      onlyRemoteAIAllowed: onlyRemoteAIAllowed
    )
  }

  /// The caller owns authorization; storage binds the lookup to both document
  /// and revision so a chunk from another version cannot be substituted.
  package func chunk(
    id: UUID,
    documentID: UUID,
    revisionID: UUID
  ) throws -> KnowledgeChunk? {
    try database().chunk(id: id, documentID: documentID, revisionID: revisionID)
  }
}
