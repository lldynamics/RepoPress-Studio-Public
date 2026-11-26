import Foundation
import PublishingKnowledgeCore

public struct AIPublishingActionResult: Hashable, Sendable {
  public var kind: AIPublishingActionKind
  public var content: String
  public var providerName: String
  public var model: String
  public var tokenUsage: AIChatTokenUsage?
  public var knowledgeCitations: [KnowledgeCitation]
  public var isTruncated: Bool
  public internal(set) var metadataSuggestionReviewID: UUID?

  public init(
    kind: AIPublishingActionKind,
    content: String,
    providerName: String = "",
    model: String = "",
    tokenUsage: AIChatTokenUsage? = nil,
    knowledgeCitations: [KnowledgeCitation] = [],
    isTruncated: Bool = false
  ) {
    self.kind = kind
    self.content = content
    self.providerName = providerName
    self.model = model
    self.tokenUsage = tokenUsage
    self.knowledgeCitations = knowledgeCitations
    self.isTruncated = isTruncated
    self.metadataSuggestionReviewID = nil
  }
}
