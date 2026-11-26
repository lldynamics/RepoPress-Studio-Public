import Foundation

@MainActor
extension KnowledgeStore {
  public func documentIndexStatus(
    documentID: UUID,
    revisionID: UUID
  ) async throws -> KnowledgeDocumentIndexStatus {
    try await service.documentIndexStatusAsync(documentID: documentID, revisionID: revisionID)
  }
}
