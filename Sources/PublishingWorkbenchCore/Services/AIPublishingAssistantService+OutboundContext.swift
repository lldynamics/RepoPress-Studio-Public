import Foundation
import PublishingAICore

extension AIPublishingAssistantService {
  func outboundContextCounts(
    references: [AIContextReference],
    hasAutomaticKnowledge: Bool,
    includesImplicitArticleContext: Bool,
    conversationMessageCount: Int
  ) -> [AIOutboundPayloadContextCount] {
    var values: [AIOutboundPayloadContextCategory: Int] = [:]
    if conversationMessageCount > 0 {
      values[.conversationHistory] = conversationMessageCount
    }
    if includesImplicitArticleContext {
      values[.currentArticle, default: 0] += 1
      values[.siteProfile, default: 0] += 1
      values[.publishCheck, default: 0] += 1
    }
    for reference in references {
      let category: AIOutboundPayloadContextCategory
      switch reference.kind {
      case .currentSelection: category = .currentSelection
      case .currentArticle: category = .currentArticle
      case .specifiedArticle: category = .specifiedArticle
      case .siteProfile: category = .siteProfile
      case .knowledgeEntry: category = .knowledgeEntry
      case .rssArticle: category = .rssArticle
      case .publishCheck: category = .publishCheck
      }
      values[category, default: 0] += 1
    }
    if hasAutomaticKnowledge {
      values[.automaticKnowledge, default: 0] += 1
    }
    return AIOutboundPayloadContextCategory.allCases.compactMap { category in
      guard let count = values[category], count > 0 else { return nil }
      return AIOutboundPayloadContextCount(category: category, count: count)
    }
  }

  func outboundContextBindingValues(
    references: [AIContextReference],
    contextMode: AIPublishingChatContextMode,
    knowledgePolicy: KnowledgeRetrievalPolicy,
    reasoningLevel: AIChatReasoningLevel,
    modelGrade: AIChatModelGrade,
    includesImplicitArticleContext: Bool,
    transportVariant: AIOutboundPayloadTransportVariant,
    config: AIProviderConfig
  ) -> [String] {
    let advancedSettings = config.resolvedAdvancedSettings
    let temperature = advancedSettings.normalizedTemperature.map { String($0) } ?? ""
    let maximumOutputTokens =
      advancedSettings.normalizedMaximumOutputTokens.map {
        String($0)
      } ?? ""
    var values = [
      "context-mode:\(contextMode.rawValue)",
      "knowledge-policy:\(knowledgePolicy.rawValue)",
      "reasoning-level:\(reasoningLevel.rawValue)",
      "model-grade:\(modelGrade.rawValue)",
      "implicit-article:\(includesImplicitArticleContext)",
      "temperature:\(temperature)",
      "max-output:\(maximumOutputTokens)",
      "reasoning-preference:\(advancedSettings.reasoningPreference.rawValue)",
      "authorization-required:\(config.requiresAPIKey)",
      "transport-variant:\(transportVariant.rawValue)",
    ]
    values.append(
      contentsOf: references.map { reference in
        [
          reference.kind.rawValue,
          reference.resourceID ?? "",
          String(reference.characterCount),
          reference.sourceRange.map { "\($0.location):\($0.length)" } ?? "",
        ].joined(separator: "|")
      })
    return values
  }
}
