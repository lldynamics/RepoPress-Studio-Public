import Foundation
import PublishingCoreSupport

public struct AIProviderChatRequestOptions: Hashable, Sendable {
  public var temperature: Double?
  public var thinking: AIProviderThinkingOption?
  public var reasoningEffort: String?

  public init(
    temperature: Double?,
    thinking: AIProviderThinkingOption?,
    reasoningEffort: String?
  ) {
    self.temperature = temperature
    self.thinking = thinking
    self.reasoningEffort = reasoningEffort
  }
}

public enum AIChatModelGrade: String, CaseIterable, Codable, Identifiable, Sendable {
  case fast
  case standard
  case highQuality
  case custom

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .fast:
      return CoreL10n.text("快速")
    case .standard:
      return CoreL10n.text("标准")
    case .highQuality:
      return CoreL10n.text("高质量")
    case .custom:
      return CoreL10n.text("自定义")
    }
  }
}

public enum AIModelTaskKind: String, CaseIterable, Codable, Identifiable, Sendable {
  case chat
  case articleContextChat
  case textEditing
  case metadataRepair
  case titleRewrite
  case articleStructure
  case articleRelations
  case imageAltCaption
  case publishCopy
  case prePublishReview
  case batchMetadataRepair

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .chat:
      return CoreL10n.text("普通对话")
    case .articleContextChat:
      return CoreL10n.text("文章上下文对话")
    case .textEditing:
      return CoreL10n.text("正文润色")
    case .metadataRepair:
      return CoreL10n.text("当前文章 metadata 修复")
    case .titleRewrite:
      return CoreL10n.text("标题 SEO 重写")
    case .articleStructure:
      return CoreL10n.text("文章结构检查")
    case .articleRelations:
      return CoreL10n.text("站内关联建议")
    case .imageAltCaption:
      return CoreL10n.text("图片 alt / caption")
    case .publishCopy:
      return CoreL10n.text("发布文案生成")
    case .prePublishReview:
      return CoreL10n.text("发布前审稿")
    case .batchMetadataRepair:
      return CoreL10n.text("批量旧文 metadata 修复")
    }
  }

  public var preferredGrade: AIChatModelGrade {
    switch self {
    case .chat, .articleContextChat, .textEditing, .metadataRepair, .titleRewrite,
      .articleStructure, .articleRelations, .imageAltCaption, .publishCopy:
      return .standard
    case .prePublishReview:
      return .highQuality
    case .batchMetadataRepair:
      return .fast
    }
  }
}

public enum AIChatModelCatalog {
  public static func modelCandidates(
    activeModel: String,
    config: AIProviderConfig
  ) -> [String] {
    uniqueModels([
      config.resolvedOpenAISelection(activeModel.trimmedForPublishing),
      model(for: .fast, config: config, currentModel: activeModel),
      model(for: .standard, config: config, currentModel: activeModel),
      model(for: .highQuality, config: config, currentModel: activeModel),
      config.normalizedModel,
    ])
  }

  public static func config(
    for task: AIModelTaskKind,
    baseConfig: AIProviderConfig,
    currentModel: String? = nil
  ) -> AIProviderConfig {
    var config = baseConfig
    config.model = model(
      for: task.preferredGrade,
      config: baseConfig,
      currentModel: currentModel ?? baseConfig.normalizedModel
    )
    return config
  }

  public static func model(
    for grade: AIChatModelGrade,
    config: AIProviderConfig,
    currentModel: String
  ) -> String {
    let trimmedCurrentModel = config.resolvedOpenAISelection(currentModel.trimmedForPublishing)
    guard !config.normalizedModel.isEmpty || !trimmedCurrentModel.isEmpty else {
      return ""
    }
    let standardModel = defaultModel(for: config)
    switch grade {
    case .fast:
      guard usesBundledGradeModels(config) else { return standardModel }
      return fastModel(for: config, fallback: standardModel)
    case .standard:
      return standardModel
    case .highQuality:
      guard usesBundledGradeModels(config) else { return standardModel }
      return highQualityModel(for: config, fallback: standardModel)
    case .custom:
      return trimmedCurrentModel.isEmpty ? standardModel : trimmedCurrentModel
    }
  }

  /// A provider label is not proof that an arbitrary endpoint serves that
  /// provider's bundled models. Preserve explicit model choices and custom
  /// gateways; only the bundled endpoint/model pairs participate in grading.
  private static func usesBundledGradeModels(_ config: AIProviderConfig) -> Bool {
    switch config.preset {
    case .codexAppServer, .openRouter, .local, .custom:
      return false
    default:
      break
    }
    let presetConfig = AIProviderConfig(
      preset: config.preset,
      baseURL: config.preset.defaultBaseURL,
      model: config.preset.defaultModel
    )
    guard config.capabilityEndpointIdentity == presetConfig.capabilityEndpointIdentity else {
      return false
    }
    return [
      config.preset.defaultModel,
      highQualityModel(for: presetConfig, fallback: presetConfig.normalizedModel),
    ].contains(config.normalizedRequestModel)
  }

  private static func defaultModel(for config: AIProviderConfig) -> String {
    config.normalizedModel
  }

  private static func fastModel(for config: AIProviderConfig, fallback: String) -> String {
    switch config.preset {
    case .codexAppServer:
      return fallback
    case .deepSeek:
      return AIProviderPreset.deepSeek.defaultModel
    case .openAICompatible:
      return AIProviderPreset.openAICompatible.defaultModel
    case .anthropic:
      return AIProviderPreset.anthropic.defaultModel
    case .gemini:
      return AIProviderPreset.gemini.defaultModel
    case .siliconFlow:
      return AIProviderPreset.siliconFlow.defaultModel
    case .moonshot:
      return AIProviderPreset.moonshot.defaultModel
    case .zhipu:
      return AIProviderPreset.zhipu.defaultModel
    case .local:
      return AIProviderPreset.local.defaultModel
    case .openRouter, .custom:
      return fallback
    }
  }

  private static func highQualityModel(for config: AIProviderConfig, fallback: String) -> String {
    switch config.preset {
    case .codexAppServer:
      return fallback
    case .deepSeek:
      return AIProviderPreset.deepSeekHighQualityModel
    case .openAICompatible:
      // Review changes the task instructions, not the model or the reasoning tier.
      return fallback
    case .anthropic:
      return "claude-sonnet-4-6"
    case .gemini:
      // Do not route review tasks to a retired Pro model. Users can select a
      // current model from their connection's discovered catalog explicitly.
      return fallback
    case .siliconFlow:
      return "deepseek-ai/DeepSeek-R1"
    case .moonshot:
      return "moonshot-v1-32k"
    case .zhipu:
      return "glm-4-plus"
    case .openRouter, .local, .custom:
      return fallback
    }
  }

  private static func uniqueModels(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    for value in values {
      let model = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !model.isEmpty, !seen.contains(model) else {
        continue
      }
      seen.insert(model)
      result.append(model)
    }
    return result
  }
}

public struct AIChatModelSelectionPresentation: Equatable, Sendable {
  public var activeModel: String
  public var defaultModel: String
  public var modelCandidates: [String]
  public var canEditCustomModel: Bool

  public init(
    activeModel: String,
    defaultModel: String,
    modelCandidates: [String],
    canEditCustomModel: Bool
  ) {
    self.activeModel = activeModel
    self.defaultModel = defaultModel
    self.modelCandidates = modelCandidates
    self.canEditCustomModel = canEditCustomModel
  }
}

public enum AIChatModelSelectionPresentationService {
  public static func presentation(
    grade: AIChatModelGrade,
    selectedModel: String,
    config: AIProviderConfig
  ) -> AIChatModelSelectionPresentation {
    let activeModel = AIChatModelCatalog.model(
      for: grade,
      config: config,
      currentModel: grade == .custom ? selectedModel : config.normalizedModel
    )
    let defaultModel = AIChatModelCatalog.model(
      for: .standard,
      config: config,
      currentModel: config.normalizedModel
    )
    return AIChatModelSelectionPresentation(
      activeModel: activeModel,
      defaultModel: defaultModel,
      modelCandidates: AIChatModelCatalog.modelCandidates(
        activeModel: activeModel,
        config: config
      ),
      canEditCustomModel: grade == .custom
    )
  }
}
