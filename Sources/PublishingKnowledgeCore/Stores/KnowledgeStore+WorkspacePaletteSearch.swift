import Foundation

@MainActor
extension KnowledgeStore {
  /// Keeps command-palette lookup independent from the library browser's
  /// search text, collection, sort, and current selection.
  public func workspacePaletteSearch(
    query: String,
    limit: Int = 12
  ) async throws -> [KnowledgeSearchResult] {
    try await service.workspacePaletteSearch(query: query, limit: limit)
  }

  /// Runs hybrid FTS5 and local semantic search without altering the
  /// Knowledge Library browser's visible query or filter state.
  public func hybridRelatedSearch(
    query: String,
    limit: Int = 12, documentIDs: Set<UUID>? = nil
  ) async throws -> [KnowledgeSearchResult] {
    try await service.searchAsync(query: query, limit: limit, documentIDs: documentIDs)
  }
}
