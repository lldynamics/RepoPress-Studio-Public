import PublishingCoreSupport

public enum AIChatReasoningLevel: String, CaseIterable, Codable, Identifiable, Sendable {
  case quick
  case standard
  case deep

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .quick:
      return CoreL10n.text("快速")
    case .standard:
      return CoreL10n.text("标准")
    case .deep:
      return CoreL10n.text("深度")
    }
  }

  /// Supplies the conversation's thinking options for automatic DeepSeek connections.
  /// Fixed choices are applied through the connection during request normalization.
  public func requestOptions(for config: AIProviderConfig) -> AIProviderChatRequestOptions? {
    guard config.usesDeepSeekAPI,
      config.resolvedAdvancedSettings.reasoningPreference == .automatic
    else { return nil }
    switch self {
    case .quick:
      return AIProviderChatRequestOptions(
        temperature: nil,
        thinking: AIProviderThinkingOption(type: "disabled"),
        reasoningEffort: nil
      )
    case .standard:
      return AIProviderChatRequestOptions(
        temperature: nil,
        thinking: AIProviderThinkingOption(type: "enabled"),
        reasoningEffort: nil
      )
    case .deep:
      return AIProviderChatRequestOptions(
        temperature: nil,
        thinking: AIProviderThinkingOption(type: "enabled"),
        reasoningEffort: "high"
      )
    }
  }
}
