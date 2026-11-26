import Foundation
import PublishingAICore
import PublishingKnowledgeCore
import PublishingWorkbenchCore

enum AIChatConnectionStatusPresentation {
  static func readiness(
    for config: AIProviderConfig,
    activeModel: String? = nil,
    hasToken: Bool,
    hasDraft: Bool
  ) -> AIChatConnectionReadiness {
    guard hasDraft else { return .noDraft }
    guard !config.isRetiredAccountConnection else { return .retiredAccount }
    guard !config.normalizedBaseURL.isEmpty else { return .missingEndpoint }
    let model =
      activeModel?.trimmingCharacters(in: .whitespacesAndNewlines)
      .nilIfEmpty ?? config.normalizedModel
    guard !model.isEmpty else { return .missingModel }
    guard !config.requiresAPIKey || hasToken else { return .missingAPIKey }
    return .ready
  }

  static func shortProviderName(for config: AIProviderConfig) -> String {
    switch config.preset {
    case .codexAppServer:
      return AIConnectionEntryPresentation.legacyTitle
    case .local:
      return "Local"
    case .custom:
      return "Custom"
    case .deepSeek:
      return "DeepSeek"
    case .anthropic:
      return "Claude"
    case .gemini:
      return "Gemini"
    case .siliconFlow:
      return "SiliconFlow"
    case .moonshot:
      return "Moonshot"
    case .zhipu:
      return "GLM"
    case .openRouter:
      return "OpenRouter"
    case .openAICompatible:
      return "OpenAI"
    }
  }

  static func summary(
    for config: AIProviderConfig,
    activeModel: String?,
    hasDraft: Bool
  ) -> String {
    guard hasDraft else { return String(localized: "选择模型") }
    let model = activeModel?.nilIfEmpty ?? String(localized: "未选择")
    return shortProviderName(for: config) + ": " + model
  }
}

enum AIChatConnectionBlockerPresentation {
  static func shouldShowDetail(
    title: String,
    detail: String
  ) -> Bool {
    title != detail
  }
}

enum AIChatInspectorHeaderPresentation {
  static func conversationTitle(_ title: String?) -> String {
    title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      ?? String(localized: "新对话")
  }

  static func contextTitle(for mode: AIPublishingChatContextMode) -> String {
    switch mode {
    case .site:
      return String(localized: "写作草稿")
    case .general:
      return String(localized: "通用聊天")
    }
  }

  static func contextSummary(
    mode: AIPublishingChatContextMode,
    draftTitle: String?,
    selectedReferences: [AIContextReference]
  ) -> AIChatContextSummaryPresentation {
    let referencesSummary = AIChatContextReferencePresentation.summary(
      for: selectedReferences
    )

    switch mode {
    case .site:
      guard let draftTitle else {
        return AIChatContextSummaryPresentation(
          title: String(localized: "未选择写作草稿"),
          detail: String(localized: "选择写作草稿后，可在这里结合草稿内容提问。")
        )
      }
      let articleTitle =
        draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        ?? String(localized: "未命名草稿")
      let detail =
        selectedReferences.isEmpty
        ? String(
          format: String(localized: "正在使用：%@；默认包含站点和发布工作台上下文。"),
          articleTitle
        )
        : String(
          format: String(localized: "正在使用：%@；%@"),
          articleTitle,
          referencesSummary
        )
      return AIChatContextSummaryPresentation(
        title: String(format: String(localized: "写作草稿：%@"), articleTitle),
        detail: detail
      )

    case .general:
      let detail =
        selectedReferences.isEmpty
        ? String(localized: "不读取当前文章正文、仓库状态或发布检查。")
        : String(
          format: String(localized: "不读取当前文章正文；%@"),
          referencesSummary
        )
      return AIChatContextSummaryPresentation(
        title: String(localized: "通用聊天"),
        detail: detail
      )
    }
  }

  static func providerTitle(for config: AIProviderConfig) -> String {
    switch config.preset {
    case .codexAppServer, .openAICompatible, .deepSeek, .anthropic, .gemini, .siliconFlow,
      .moonshot, .zhipu, .openRouter, .local:
      return config.preset.localizedDisplayName
    case .custom:
      return String(localized: "自定义 API")
    }
  }

  static func modelSummary(
    for config: AIProviderConfig,
    activeModel: String?
  ) -> String {
    let provider = providerTitle(for: config)
    if config.isRetiredAccountConnection { return AIConnectionEntryPresentation.legacyTitle }
    guard let activeModel = activeModel?.nilIfEmpty else { return provider }
    return "\(provider) · \(activeModel)"
  }

  static func compactModelTitle(
    for config: AIProviderConfig,
    activeModel: String?
  ) -> String {
    guard
      let model = activeModel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    else {
      return String(localized: "选择模型")
    }
    if config.isRetiredAccountConnection { return AIConnectionEntryPresentation.legacyTitle }
    return model
  }

  static func supportsSelectableReasoningLevel(
    config: AIProviderConfig,
    hasDraft: Bool
  ) -> Bool {
    hasDraft && config.usesDeepSeekAPI
      && config.resolvedAdvancedSettings.reasoningPreference == .automatic
  }

  static func modelGradeCandidates(
    for config: AIProviderConfig,
    currentModel: String
  ) -> [AIChatInspectorModelGradeCandidate] {
    [
      (.fast, String(localized: "快速")),
      (.standard, String(localized: "标准")),
      (.highQuality, String(localized: "高质量")),
    ].map { grade, title in
      AIChatInspectorModelGradeCandidate(
        grade: grade,
        title: title,
        model: AIChatModelCatalog.model(
          for: grade,
          config: config,
          currentModel: currentModel
        )
      )
    }
  }

  static func showsCustomModelInput(
    selection: AIChatModelSelectionPresentation?
  ) -> Bool {
    selection?.canEditCustomModel == true
  }
}

/// Describes the outbound context at the Composer's single context control.
/// Full reference names remain in the selected reference chips and menu.
enum AIChatInspectorDensityPresentation {
  static func compactContextSummary(
    mode: AIPublishingChatContextMode,
    draftTitle: String?,
    explicitReferenceCount: Int,
    knowledgeTitle: String,
    agentTitle: String
  ) -> String {
    let boundary: String
    switch mode {
    case .site:
      boundary =
        AIChatInspectorHeaderPresentation.contextSummary(
          mode: mode, draftTitle: draftTitle, selectedReferences: []
        ).title
    case .general:
      boundary = "通用聊天：不读取当前文章"
    }

    let references = explicitReferenceCount > 0 ? "\(explicitReferenceCount) 项手动引用" : nil
    return
      ([boundary, references, "资料库：\(knowledgeTitle)"]
      .compactMap { $0 })
      .joined(separator: " · ")
  }

}
