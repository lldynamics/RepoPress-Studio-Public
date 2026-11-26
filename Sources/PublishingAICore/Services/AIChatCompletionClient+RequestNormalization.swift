import Foundation

extension AIChatCompletionClient {
  func normalizedRequest(
    _ request: AIChatCompletionRequest,
    config: AIProviderConfig,
    purpose: AIProviderRequestPurpose,
    modelLimits: AIModelTokenLimits? = nil,
    transformMessages: (@Sendable ([AIChatMessage]) throws -> [AIChatMessage])? = nil
  ) throws -> AIChatCompletionRequest {
    let resolvedModel = config.requestModel(resolving: request.model)
    let advancedSettings = config.resolvedAdvancedSettings
    let appliesInteractiveOverrides = purpose == .interactiveChat
    let requestedTemperature =
      appliesInteractiveOverrides
      ? (advancedSettings.normalizedTemperature ?? request.temperature)
      : request.temperature
    let requestOptions = config.chatRequestOptions(
      temperature: requestedTemperature,
      purpose: purpose
    )
    let reasoningSupport = config.capabilitySupport(for: .reasoningControl)
    let isCapabilityProbe = purpose == .capabilityProbe
    let canSendTools =
      isCapabilityProbe
      || config.capabilitySupport(for: .toolCalling) == .supported
    let canSendStructuredOutput =
      isCapabilityProbe
      || config.capabilitySupport(for: .structuredOutput) == .supported
    let canSendVision =
      isCapabilityProbe
      || config.capabilitySupport(for: .visionInput) == .supported
    let canSendReasoning = reasoningSupport == .supported
    let safeRequestOptions =
      canSendReasoning
      ? requestOptions
      : AIProviderChatRequestOptions(
        temperature: requestOptions.temperature,
        thinking: nil,
        reasoningEffort: nil
      )
    let explicitThinking = canSendReasoning ? request.thinking : nil
    let explicitReasoningEffort =
      canSendReasoning
      ? request.reasoningEffort
      : AIKnownOpenAIChatCompatibility.documentedReasoningEffort(
        request.reasoningEffort, config: config, model: resolvedModel)
    let hasExplicitReasoningOptions = explicitThinking != nil || explicitReasoningEffort != nil
    let advancedReasoningPreference =
      !canSendReasoning
      ? AIProviderReasoningPreference.automatic
      : advancedSettings.reasoningPreference
    let reasoningOptions = normalizedReasoningOptions(
      explicitThinking: explicitThinking,
      explicitReasoningEffort: explicitReasoningEffort,
      fallback: safeRequestOptions,
      preference: appliesInteractiveOverrides
        ? advancedReasoningPreference
        : .automatic,
      config: config
    )
    let requestedMaximumOutputTokens =
      request.maximumOutputTokens
      ?? (appliesInteractiveOverrides
        ? advancedSettings.normalizedMaximumOutputTokens
        : nil)
      ?? (config.usesAnthropicAPI ? 4_096 : nil)
    let tokenBudget = AIChatRequestTokenBudget(
      model: resolvedModel,
      modelLimits: modelLimits
    )
    let additionalPromptTokens = tokenBudget.additionalPromptTokens(
      tools: canSendTools ? request.tools : nil,
      responseFormat: canSendStructuredOutput ? request.responseFormat : nil,
      toolChoice: canSendTools ? request.toolChoice : nil
    )
    var boundedRequest = tokenBudget.fit(
      messages: try sanitizedMessages(
        appliesInteractiveOverrides
          ? messages(
            request.messages,
            appendingSystemPrompt: advancedSettings.normalizedSystemPrompt
          )
          : request.messages,
        canSendTools: canSendTools,
        canSendVision: canSendVision
      ),
      requestedOutputTokens: requestedMaximumOutputTokens,
      additionalPromptTokens: additionalPromptTokens
    )
    if let transformMessages {
      let transformed = try sanitizedMessages(
        transformMessages(boundedRequest.messages),
        canSendTools: canSendTools,
        canSendVision: canSendVision
      )
      if transformed != boundedRequest.messages {
        boundedRequest = tokenBudget.fit(
          messages: transformed,
          requestedOutputTokens: boundedRequest.outputTokenBudget,
          additionalPromptTokens: additionalPromptTokens
        )
      }
    }
    guard boundedRequest.fitsContextWindow else {
      throw AIChatCompletionClientError.requestContextWindowExceeded(
        contextWindow: boundedRequest.contextWindow
      )
    }
    let resolvedReasoningEffort =
      hasExplicitReasoningOptions
      ? explicitReasoningEffort : reasoningOptions.reasoningEffort
    let compatibility = AIKnownOpenAIChatCompatibility.policy(
      config: config, model: resolvedModel, reasoningEffort: resolvedReasoningEffort
    )
    return AIChatCompletionRequest(
      model: resolvedModel,
      messages: boundedRequest.messages,
      temperature: compatibility.omitsTemperature ? nil : requestOptions.temperature,
      maximumOutputTokens: requestedMaximumOutputTokens != nil
        || modelLimits != nil
        ? boundedRequest.outputTokenBudget : nil,
      outputTokenParameter: compatibility.usesCompletionTokenLimit
        ? .maxCompletionTokens : .maxTokens,
      thinking: reasoningOptions.thinking,
      reasoningEffort: resolvedReasoningEffort,
      stream: request.stream,
      streamOptions: request.streamOptions,
      tools: canSendTools ? request.tools : nil,
      toolChoice: canSendTools ? request.toolChoice : nil,
      responseFormat: canSendStructuredOutput ? request.responseFormat : nil
    )
  }

  func sanitizedMessages(
    _ messages: [AIChatMessage],
    canSendTools: Bool,
    canSendVision: Bool
  ) throws -> [AIChatMessage] {
    if !canSendTools,
      messages.contains(where: hasToolProtocolHistory)
    {
      throw AIChatCompletionClientError.unsupportedToolHistory
    }

    return try messages.compactMap { message in
      var sanitized = message
      if !canSendVision,
        case .parts(let parts)? = sanitized.content
      {
        let textParts = parts.filter { $0.type != .imageURL }
        if textParts.isEmpty, parts.contains(where: { $0.type == .imageURL }) {
          throw AIChatCompletionClientError.imageContentRequiresVisionCapability
        }
        sanitized.content = textParts.isEmpty ? nil : .parts(textParts)
      }
      return sanitized
    }
  }

  private func hasToolProtocolHistory(_ message: AIChatMessage) -> Bool {
    message.role.lowercased() == "tool"
      || message.toolCalls != nil
      || message.toolCallID?.nilIfEmpty != nil
  }

  private func messages(
    _ messages: [AIChatMessage],
    appendingSystemPrompt systemPrompt: String
  ) -> [AIChatMessage] {
    guard !systemPrompt.isEmpty else { return messages }
    var updated = messages
    if let index = updated.firstIndex(where: { $0.role == "system" }),
      case .text(let existingPrompt)? = updated[index].content
    {
      updated[index].content = .text(
        [existingPrompt.trimmedForPublishing, systemPrompt]
          .filter { !$0.isEmpty }
          .joined(separator: "\n\n")
      )
    } else {
      updated.insert(AIChatMessage(role: "system", content: systemPrompt), at: 0)
    }
    return updated
  }

  private func normalizedReasoningOptions(
    explicitThinking: AIProviderThinkingOption?,
    explicitReasoningEffort: String?,
    fallback: AIProviderChatRequestOptions,
    preference: AIProviderReasoningPreference,
    config: AIProviderConfig
  ) -> AIProviderChatRequestOptions {
    if explicitThinking != nil || explicitReasoningEffort != nil {
      return AIProviderChatRequestOptions(
        temperature: fallback.temperature,
        thinking: explicitThinking ?? fallback.thinking,
        reasoningEffort: explicitReasoningEffort
      )
    }

    switch preference {
    case .automatic:
      return fallback
    case .disabled:
      return AIProviderChatRequestOptions(
        temperature: fallback.temperature,
        thinking: config.usesDeepSeekAPI
          ? AIProviderThinkingOption(type: "disabled")
          : nil,
        reasoningEffort: nil
      )
    case .low, .medium, .high:
      return AIProviderChatRequestOptions(
        temperature: fallback.temperature,
        thinking: config.usesDeepSeekAPI
          ? AIProviderThinkingOption(type: "enabled")
          : nil,
        reasoningEffort: preference.rawValue
      )
    }
  }
}

/// An exact, reviewed provider contract, not an inference from a model-name prefix.
/// Unknown names and compatible gateways retain their existing wire parameters.
/// Evidence: OpenAI Chat create reference, reasoning/model guides, reviewed 2026-11-02.
enum AIKnownOpenAIChatCompatibility {
  struct Policy: Equatable {
    var usesCompletionTokenLimit = false
    var omitsTemperature = false
  }

  static func isOfficialEndpoint(_ config: AIProviderConfig) -> Bool {
    guard !config.isRetiredAccountConnection, !config.usesAnthropicAPI,
      let url = URLComponents(string: config.normalizedBaseURL),
      url.scheme?.lowercased() == "https",
      url.host?.lowercased() == "api.openai.com",
      url.port == nil || url.port == 443,
      url.path == "/v1" || url.path == "/v1/",
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
    else { return false }
    return true
  }

  static func policy(
    config: AIProviderConfig, model: String, reasoningEffort: String? = nil
  ) -> Policy {
    guard isOfficialEndpoint(config) else { return Policy() }
    if model == "gpt-6.1-terra" {
      // The documented default is medium. Sampling is only supported with none.
      return Policy(
        usesCompletionTokenLimit: true, omitsTemperature: reasoningEffort != "none")
    }
    // Exact aliases and published snapshots only; this does not promise availability.
    let alwaysReasoning: Set<String> = [
      "o1", "o1-2024-12-17", "o3-mini", "o3-mini-2025-01-31",
      "o3", "o3-2025-04-16", "o4-mini", "o4-mini-2025-04-16",
    ]
    if alwaysReasoning.contains(model) {
      return Policy(usesCompletionTokenLimit: true, omitsTemperature: true)
    }
    return Policy()
  }

  static func documentedReasoningEffort(
    _ value: String?, config: AIProviderConfig, model: String
  ) -> String? {
    guard isOfficialEndpoint(config), model == "gpt-6.1-terra", let value,
      ["none", "low", "medium", "high", "xhigh", "max"].contains(value)
    else { return nil }
    return value
  }

  static func connectionProbeReasoningEffort(config: AIProviderConfig, model: String) -> String? {
    documentedReasoningEffort("none", config: config, model: model)
  }

  static func isKnownResponsesOnly(config: AIProviderConfig, model: String) -> Bool {
    isOfficialEndpoint(config) && ["o3-pro", "o3-pro-2025-06-10"].contains(model)
  }
}
