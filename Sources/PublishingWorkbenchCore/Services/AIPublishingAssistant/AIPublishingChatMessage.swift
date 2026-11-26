import Foundation
import PublishingAICore
import PublishingKnowledgeCore

public struct AIPublishingChatMessage: Identifiable, Codable, Hashable, Sendable {
  public var id: UUID
  public var role: AIPublishingChatRole
  public var content: String
  public var model: String?
  public var tokenUsage: AIChatTokenUsage?
  public var contextMode: AIPublishingChatContextMode
  public var imageAttachments: [AIChatImageAttachment]
  public var contextReferences: [AIContextReference]
  public var knowledgeCitations: [KnowledgeCitation]
  public var toolRuns: [WorkbenchAIAgentToolRunRecord]
  public var reviewDecisions: [AIPublishingChatReviewDecision]
  public var automationPlan: WorkbenchAutomationPlan?
  public var structuredEditPayload: AIPublishingChatStructuredEditPayload?
  public var translationDraftPlan: AITranslationDraftPlan?
  public var followUpSuggestions: [AIChatFollowUpSuggestion]
  public var allowsDraftAppend: Bool
  /// The provider stopped at an output or context limit.
  public var isTruncated: Bool
  public var createdAt: Date

  public init(
    id: UUID = UUID(),
    role: AIPublishingChatRole,
    content: String,
    model: String? = nil,
    tokenUsage: AIChatTokenUsage? = nil,
    contextMode: AIPublishingChatContextMode = .site,
    imageAttachments: [AIChatImageAttachment] = [],
    contextReferences: [AIContextReference] = [],
    knowledgeCitations: [KnowledgeCitation] = [],
    toolRuns: [WorkbenchAIAgentToolRunRecord] = [],
    reviewDecisions: [AIPublishingChatReviewDecision] = [],
    automationPlan: WorkbenchAutomationPlan? = nil,
    structuredEditPayload: AIPublishingChatStructuredEditPayload? = nil,
    translationDraftPlan: AITranslationDraftPlan? = nil,
    followUpSuggestions: [AIChatFollowUpSuggestion] = [],
    allowsDraftAppend: Bool = true,
    isTruncated: Bool = false,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.role = role
    self.content = content
    self.model = model
    self.tokenUsage = tokenUsage
    self.contextMode = contextMode
    self.imageAttachments = imageAttachments
    self.contextReferences = contextReferences
    self.knowledgeCitations = knowledgeCitations
    self.toolRuns = toolRuns
    self.reviewDecisions = reviewDecisions
    self.automationPlan = automationPlan
    self.structuredEditPayload = structuredEditPayload
    self.translationDraftPlan = translationDraftPlan
    self.followUpSuggestions = followUpSuggestions
    self.allowsDraftAppend = allowsDraftAppend
    self.isTruncated = isTruncated
    self.createdAt = createdAt
    self = blockingTruncatedApplications
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case role
    case content
    case model
    case tokenUsage
    case contextMode
    case imageAttachments
    case contextReferences
    case knowledgeCitations
    case toolRuns
    case reviewDecisions
    case automationPlan
    case structuredEditPayload
    case translationDraftPlan
    case followUpSuggestions
    case allowsDraftAppend
    case isTruncated
    case createdAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
    role = try container.decode(AIPublishingChatRole.self, forKey: .role)
    content = try container.decode(String.self, forKey: .content)
    model = try container.decodeIfPresent(String.self, forKey: .model)
    tokenUsage = try container.decodeIfPresent(AIChatTokenUsage.self, forKey: .tokenUsage)
    contextMode =
      try container.decodeIfPresent(AIPublishingChatContextMode.self, forKey: .contextMode) ?? .site
    imageAttachments =
      try container.decodeIfPresent([AIChatImageAttachment].self, forKey: .imageAttachments) ?? []
    contextReferences =
      try container.decodeIfPresent([AIContextReference].self, forKey: .contextReferences) ?? []
    knowledgeCitations =
      try container.decodeIfPresent([KnowledgeCitation].self, forKey: .knowledgeCitations) ?? []
    toolRuns =
      try container.decodeIfPresent([WorkbenchAIAgentToolRunRecord].self, forKey: .toolRuns) ?? []
    reviewDecisions =
      try container.decodeIfPresent(
        [AIPublishingChatReviewDecision].self,
        forKey: .reviewDecisions
      ) ?? []
    automationPlan = try container.decodeIfPresent(
      WorkbenchAutomationPlan.self, forKey: .automationPlan)
    structuredEditPayload =
      try container.decodeIfPresent(
        AIPublishingChatStructuredEditPayload.self,
        forKey: .structuredEditPayload
      )
    translationDraftPlan =
      try container.decodeIfPresent(
        AITranslationDraftPlan.self,
        forKey: .translationDraftPlan
      )
    followUpSuggestions =
      try container.decodeIfPresent(
        [AIChatFollowUpSuggestion].self,
        forKey: .followUpSuggestions
      ) ?? []
    allowsDraftAppend = try container.decodeIfPresent(Bool.self, forKey: .allowsDraftAppend) ?? true
    isTruncated = try container.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? false
    createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    self = blockingTruncatedApplications
  }

  var blockingTruncatedApplications: Self {
    guard isTruncated else { return self }
    var message = self
    message.allowsDraftAppend = false
    message.automationPlan = nil
    message.structuredEditPayload = nil
    message.translationDraftPlan = nil
    message.followUpSuggestions = []
    return message
  }
}
