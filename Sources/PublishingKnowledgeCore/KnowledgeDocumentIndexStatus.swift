import Foundation

/// A bounded, read-only view of storage and indexing for one document revision.
/// Counts are restricted to the document's current revision.
public struct KnowledgeDocumentIndexStatus: Hashable, Sendable {
  public let documentID: UUID
  public let revisionID: UUID
  public let isCurrentRevision: Bool
  public let allowsLocalSemanticIndex: Bool
  public let hasStoredText: Bool
  public let chunkCount: Int
  public let embeddingCount: Int

  public init(
    documentID: UUID,
    revisionID: UUID,
    isCurrentRevision: Bool,
    allowsLocalSemanticIndex: Bool,
    hasStoredText: Bool,
    chunkCount: Int,
    embeddingCount: Int
  ) {
    self.documentID = documentID
    self.revisionID = revisionID
    self.isCurrentRevision = isCurrentRevision
    self.allowsLocalSemanticIndex = allowsLocalSemanticIndex
    self.hasStoredText = hasStoredText
    self.chunkCount = max(0, chunkCount)
    self.embeddingCount = max(0, embeddingCount)
  }
}
