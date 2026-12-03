import Foundation
import PublishingAICore

extension AIPublishingAssistantService {
  func prepareDirectArticleChatRequest(
    _ request: AIPublishingChatRequest,
    config: AIProviderConfig,
    apiKey: String?,
    mode: AIChatTransportMode
  ) async throws -> AIPreparedAIChatCompletionRequest {
    let modelBudget = await client.cachedModelBudgetSnapshot(for: config, apiKey: apiKey)
    return try prepareArticleChatRequest(
      request, config: config, mode: mode, modelBudget: modelBudget)
  }

  private func prepareArticleChatRequest(
    _ request: AIPublishingChatRequest,
    config: AIProviderConfig,
    mode: AIChatTransportMode,
    modelBudget: AIModelBudgetSnapshot?
  ) throws -> AIPreparedAIChatCompletionRequest {
    let completion = chatCompletionRequest(
      for: request, taskConfig: config, modelBudget: modelBudget)
    let prepared = try client.prepareRequest(
      completion.request,
      config: config,
      purpose: .interactiveChat,
      mode: mode,
      modelBudget: modelBudget,
      transformMessages: Self.transportMessageSanitizer
    )
    try verifyRequiredArticleContext(
      completion.requiredArticleContext, in: prepared, config: config, modelBudget: modelBudget)
    return prepared
  }

  // A body window must retain its omission notice and a protected edit must
  // retain the full source. Normalization can clip or drop either message.
  func verifyRequiredArticleContext(
    _ context: AIChatMessage?,
    in prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig,
    modelBudget: AIModelBudgetSnapshot?
  ) throws {
    guard let context, !prepared.normalizedRequest.messages.contains(context) else { return }
    let budget = client.requestTokenBudget(for: config, modelBudget: modelBudget)
    throw AIChatCompletionClientError.requestContextWindowExceeded(
      contextWindow: budget.contextWindow)
  }

  /// Builds and privacy-binds the final article chat transport. The client
  /// performs provider normalization first, then the privacy transform
  /// redacts normalized messages before canonical encoding.
  func prepareTransport(
    for rawRequest: AIPublishingChatRequest,
    config: AIProviderConfig,
    privacyService: AIOutboundPayloadPrivacyService,
    modelBudget: AIModelBudgetSnapshot? = nil,
    transportVariant: AIOutboundPayloadTransportVariant? = nil,
    contextCounts: [AIOutboundPayloadContextCount] = [],
    contextBindingValues: [String] = [],
    now: Date = Date(),
    nonce: UUID = UUID()
  ) throws -> AIPreparedPublishingChatTransport {
    let request = redactingForProtectedEditIfNeeded(rawRequest, privacyService: privacyService)
    let taskConfig = try resolvedChatTaskConfig(
      for: request, config: privacyService.sanitizedProviderConfig(config))
    let variant = transportVariant ?? preferredTransportVariant(for: taskConfig)
    let preparedRequest = try prepareArticleChatRequest(
      request,
      config: taskConfig,
      mode: variant == .stream ? .streaming : .nonStreaming,
      modelBudget: modelBudget
    )
    let payload = privacyService.prepare(
      preparedRequest: preparedRequest,
      taskConfig: taskConfig,
      redactionMap: request.outboundRedactionState?.map,
      contextCounts: contextCounts.isEmpty
        ? outboundContextCounts(
          references: request.explicitContextReferences,
          hasAutomaticKnowledge: request.knowledgeContext?.citations.isEmpty == false,
          includesImplicitArticleContext: request.contextMode == .site,
          conversationMessageCount: request.messages.suffix(12).count
        )
        : contextCounts,
      contextBindingValues: contextBindingValues.isEmpty
        ? outboundContextBindingValues(
          references: request.explicitContextReferences,
          contextMode: request.contextMode,
          knowledgePolicy: request.knowledgePolicy,
          reasoningLevel: request.reasoningLevel,
          modelGrade: request.modelGrade,
          includesImplicitArticleContext: request.contextMode == .site,
          transportVariant: variant,
          config: taskConfig
        )
        : contextBindingValues,
      now: now,
      nonce: nonce
    )
    return AIPreparedPublishingChatTransport(
      taskConfig: taskConfig,
      preparedRequest: preparedRequest,
      payload: payload,
      publishingRequest: request
    )
  }

  /// Builds a general-chat transport using the same exact preparation path.
  func prepareTransport(
    for request: AIChatRequest,
    config: AIProviderConfig,
    privacyService: AIOutboundPayloadPrivacyService,
    modelBudget: AIModelBudgetSnapshot? = nil,
    transportVariant: AIOutboundPayloadTransportVariant? = nil,
    contextCounts: [AIOutboundPayloadContextCount] = [],
    contextBindingValues: [String] = [],
    now: Date = Date(),
    nonce: UUID = UUID()
  ) throws -> AIPreparedPublishingChatTransport {
    let taskConfig = try resolvedChatTaskConfig(
      for: request, config: privacyService.sanitizedProviderConfig(config))
    let variant = transportVariant ?? preferredTransportVariant(for: taskConfig)
    let completion = chatCompletionRequest(for: request, taskConfig: taskConfig)
    let preparedRequest = try client.prepareRequest(
      completion,
      config: taskConfig,
      purpose: .interactiveChat,
      mode: variant == .stream ? .streaming : .nonStreaming,
      modelBudget: modelBudget,
      transformMessages: Self.transportMessageSanitizer
    )
    let payload = privacyService.prepare(
      preparedRequest: preparedRequest,
      taskConfig: taskConfig,
      contextCounts: contextCounts.isEmpty
        ? outboundContextCounts(
          references: request.context.explicitContextReferences,
          hasAutomaticKnowledge: request.context.knowledgeContext?.citations.isEmpty == false,
          includesImplicitArticleContext: false,
          conversationMessageCount: request.messages.suffix(12).count
        )
        : contextCounts,
      contextBindingValues: contextBindingValues.isEmpty
        ? outboundContextBindingValues(
          references: request.context.explicitContextReferences,
          contextMode: request.context.mode,
          knowledgePolicy: request.context.knowledgePolicy,
          reasoningLevel: request.reasoningLevel,
          modelGrade: request.modelGrade,
          includesImplicitArticleContext: false,
          transportVariant: variant,
          config: taskConfig
        )
        : contextBindingValues,
      now: now,
      nonce: nonce
    )
    return AIPreparedPublishingChatTransport(
      taskConfig: taskConfig,
      preparedRequest: preparedRequest,
      payload: payload,
      generalRequest: request
    )
  }

  /// Prepares an already-assembled native agent round. This exact-body path
  /// never rebuilds high-level article context or normalizes messages twice.
  func prepareTransport(
    completion: AIChatCompletionRequest,
    taskConfig: AIProviderConfig,
    privacyService: AIOutboundPayloadPrivacyService,
    modelBudget: AIModelBudgetSnapshot? = nil,
    contextCounts: [AIOutboundPayloadContextCount] = [],
    contextBindingValues: [String] = [],
    now: Date = Date(),
    nonce: UUID = UUID()
  ) throws -> AIPreparedPublishingChatTransport {
    let sanitizedTaskConfig = privacyService.sanitizedProviderConfig(taskConfig)
    let preparedRequest = try client.prepareRequest(
      completion,
      config: sanitizedTaskConfig,
      purpose: .interactiveChat,
      mode: .nonStreaming,
      modelBudget: modelBudget,
      transformMessages: Self.transportMessageSanitizer
    )
    let payload = privacyService.prepare(
      preparedRequest: preparedRequest,
      taskConfig: sanitizedTaskConfig,
      contextCounts: contextCounts,
      contextBindingValues: contextBindingValues,
      now: now,
      nonce: nonce
    )
    return AIPreparedPublishingChatTransport(
      taskConfig: sanitizedTaskConfig,
      preparedRequest: preparedRequest,
      payload: payload
    )
  }
}
