import Foundation
import PublishingAICore
import PublishingCoreSupport

/// A task-resolved, privacy-bound transport. The request and its prepared
/// client seal are intentionally exposed to Core callers so an authorization gate
/// and a later agent round can reuse the exact normalized body without a
/// second normalization pass.
public struct AIPreparedPublishingChatTransport: Sendable {
  public let taskConfig: AIProviderConfig
  public let preparedRequest: AIPreparedAIChatCompletionRequest
  public let payload: AIPreparedOutboundPayload
  public let publishingRequest: AIPublishingChatRequest?
  public let generalRequest: AIChatRequest?

  init(
    taskConfig: AIProviderConfig,
    preparedRequest: AIPreparedAIChatCompletionRequest,
    payload: AIPreparedOutboundPayload,
    publishingRequest: AIPublishingChatRequest? = nil,
    generalRequest: AIChatRequest? = nil
  ) {
    self.taskConfig = taskConfig
    self.preparedRequest = preparedRequest
    self.payload = payload
    self.publishingRequest = publishingRequest
    self.generalRequest = generalRequest
  }

  func bindingAuthorizationDeadline(
    _ deadline: Date
  ) -> AIPreparedPublishingChatTransport {
    let boundRequest = preparedRequest.bindingAuthorizationDeadline(deadline)
    return AIPreparedPublishingChatTransport(
      taskConfig: taskConfig,
      preparedRequest: boundRequest,
      payload: payload.withPreparedRequest(boundRequest),
      publishingRequest: publishingRequest,
      generalRequest: generalRequest
    )
  }
}

public struct AIPublishingAssistantService: Sendable {
  let client: AIChatCompletionClient

  /// The transport message scan is stateless. Keep this adapter capture-free so
  /// the provider's `@Sendable` transform does not carry a privacy-service
  /// instance across the concurrency boundary.
  static let transportMessageSanitizer: @Sendable ([AIChatMessage]) throws -> [AIChatMessage] = {
    messages in
    AIOutboundPayloadPrivacyService().sanitizedMessagesForTransport(messages)
  }

  public init(client: AIChatCompletionClient = AIChatCompletionClient()) {
    self.client = client
  }

  public func perform(
    _ request: AIPublishingActionRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIPublishingActionResult {
    if config.requiresAPIKey && apiKey?.nilIfEmpty == nil {
      throw AIPublishingAssistantError.missingAPIKey
    }
    let kind = request.convergence?.canonicalActionKind ?? request.kind
    let taskConfig = AIChatModelCatalog.config(for: kind.aiModelTaskKind, baseConfig: config)
    let modelBudget = await client.cachedModelBudgetSnapshot(for: taskConfig, apiKey: apiKey)
    let budget = AIPublishingPromptBudget(
      client: client, config: taskConfig, purpose: .utilityTask, modelBudget: modelBudget)

    let completion = AIChatCompletionRequest(
      model: taskConfig.normalizedModel,
      messages: [
        AIChatMessage(role: "system", content: actionSystemPrompt),
        AIChatMessage(role: "user", content: prompt(for: request, budget: budget)),
      ],
      temperature: 0.3
    )
    let prepared = try client.prepareRequest(
      completion,
      config: taskConfig,
      purpose: .utilityTask,
      mode: .nonStreaming,
      modelBudget: modelBudget,
      transformMessages: Self.transportMessageSanitizer
    )
    try verifyRequiredArticleContext(
      request.usesArticleBodyInPrompt ? completion.messages.last : nil,
      in: prepared,
      config: taskConfig,
      modelBudget: modelBudget
    )
    let result = try await client.completePrepared(prepared, config: taskConfig, apiKey: apiKey)
    return AIPublishingActionResult(
      kind: kind,
      content: result.content,
      providerName: taskConfig.normalizedDisplayName,
      model: result.rawModel?.nilIfEmpty ?? taskConfig.normalizedModel,
      tokenUsage: result.tokenUsage,
      knowledgeCitations: request.sendsKnowledgeContext
        ? request.knowledgeContext?.citations ?? [] : [],
      isTruncated: result.isTruncated
    )
  }

  public func reply(
    to rawRequest: AIPublishingChatRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIPublishingChatMessage {
    let privacy = AIOutboundPayloadPrivacyService()
    let request = redactingForProtectedEditIfNeeded(rawRequest, privacyService: privacy)
    let taskConfig = privacy.sanitizedProviderConfig(
      try chatTaskConfig(for: request, config: config, apiKey: apiKey))
    let prepared = try await prepareDirectArticleChatRequest(
      request, config: taskConfig, apiKey: apiKey, mode: .nonStreaming)
    let result = try await client.completePrepared(prepared, config: taskConfig, apiKey: apiKey)
    let message = AIPublishingChatMessage(
      role: .assistant,
      content: result.content,
      model: result.rawModel?.nilIfEmpty ?? taskConfig.normalizedModel,
      tokenUsage: result.tokenUsage,
      contextMode: request.contextMode,
      knowledgeCitations: request.knowledgeContext?.citations ?? [],
      isTruncated: result.isTruncated
    )
    return preparingProtectedEdit(in: message, request: request)
  }

  public func streamReply(
    to rawRequest: AIPublishingChatRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIPublishingChatReplyStream {
    let privacy = AIOutboundPayloadPrivacyService()
    let request = redactingForProtectedEditIfNeeded(rawRequest, privacyService: privacy)
    let taskConfig = privacy.sanitizedProviderConfig(
      try chatTaskConfig(for: request, config: config, apiKey: apiKey))
    let prepared = try await prepareDirectArticleChatRequest(
      request, config: taskConfig, apiKey: apiKey, mode: .streaming)
    let updates = try await streamingClient(for: request).streamPrepared(
      prepared, config: taskConfig, apiKey: apiKey)
    return AIPublishingChatReplyStream(
      initialMessage: AIPublishingChatMessage(
        role: .assistant,
        content: "",
        model: taskConfig.normalizedModel,
        contextMode: request.contextMode,
        knowledgeCitations: request.knowledgeContext?.citations ?? [],
        allowsDraftAppend: false
      ),
      updates: updates
    )
  }

  /// Sends a draft-independent request. This path intentionally has no
  /// `ArticleDraft` or `SiteProfile` parameter, so a general conversation can
  /// only transmit the context envelope assembled by the caller.
  public func reply(
    to request: AIChatRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIPublishingChatMessage {
    let taskConfig = AIOutboundPayloadPrivacyService().sanitizedProviderConfig(
      try chatTaskConfig(for: request, config: config, apiKey: apiKey))
    let modelBudget = await client.cachedModelBudgetSnapshot(for: taskConfig, apiKey: apiKey)
    let prepared = try client.prepareRequest(
      chatCompletionRequest(for: request, taskConfig: taskConfig),
      config: taskConfig,
      purpose: .interactiveChat,
      mode: .nonStreaming,
      modelBudget: modelBudget,
      transformMessages: Self.transportMessageSanitizer
    )
    let result = try await client.completePrepared(prepared, config: taskConfig, apiKey: apiKey)
    return AIPublishingChatMessage(
      role: .assistant,
      content: result.content,
      model: result.rawModel?.nilIfEmpty ?? taskConfig.normalizedModel,
      tokenUsage: result.tokenUsage,
      contextMode: request.context.mode,
      knowledgeCitations: request.context.knowledgeContext?.citations ?? [],
      isTruncated: result.isTruncated
    )
  }

  public func streamReply(
    to request: AIChatRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIPublishingChatReplyStream {
    let taskConfig = AIOutboundPayloadPrivacyService().sanitizedProviderConfig(
      try chatTaskConfig(for: request, config: config, apiKey: apiKey))
    let modelBudget = await client.cachedModelBudgetSnapshot(for: taskConfig, apiKey: apiKey)
    let prepared = try client.prepareRequest(
      chatCompletionRequest(for: request, taskConfig: taskConfig),
      config: taskConfig,
      purpose: .interactiveChat,
      mode: .streaming,
      modelBudget: modelBudget,
      transformMessages: Self.transportMessageSanitizer
    )
    let updates = try await client.streamPrepared(prepared, config: taskConfig, apiKey: apiKey)
    return AIPublishingChatReplyStream(
      initialMessage: AIPublishingChatMessage(
        role: .assistant,
        content: "",
        model: taskConfig.normalizedModel,
        contextMode: request.context.mode,
        knowledgeCitations: request.context.knowledgeContext?.citations ?? [],
        allowsDraftAppend: false
      ),
      updates: updates
    )
  }

  func completePrepared(
    _ transport: AIPreparedPublishingChatTransport,
    apiKey: String?
  ) async throws -> AIPublishingChatMessage {
    let result = try await completePreparedResult(transport, apiKey: apiKey)
    let contextMode =
      transport.publishingRequest?.contextMode
      ?? transport.generalRequest?.context.mode
      ?? .general
    return AIPublishingChatMessage(
      role: .assistant,
      content: result.content,
      model: result.rawModel?.nilIfEmpty ?? transport.taskConfig.normalizedModel,
      tokenUsage: result.tokenUsage,
      contextMode: contextMode,
      knowledgeCitations: transport.publishingRequest?.knowledgeContext?.citations
        ?? transport.generalRequest?.context.knowledgeContext?.citations
        ?? [],
      isTruncated: result.isTruncated
    )
  }

  /// Low-level result wrapper used by the agent loop when tool calls and the
  /// provider's raw model need to be inspected before a user-facing message
  /// is created.
  func completePreparedResult(
    _ transport: AIPreparedPublishingChatTransport,
    apiKey: String?
  ) async throws -> AIChatCompletionResult {
    try await client.completePrepared(
      transport.preparedRequest,
      config: transport.taskConfig,
      apiKey: apiKey
    )
  }

  func streamPrepared(
    _ transport: AIPreparedPublishingChatTransport,
    apiKey: String?
  ) async throws -> AIPublishingChatReplyStream {
    let updates = try await streamingClient(for: transport.publishingRequest).streamPrepared(
      transport.preparedRequest,
      config: transport.taskConfig,
      apiKey: apiKey
    )
    let contextMode =
      transport.publishingRequest?.contextMode
      ?? transport.generalRequest?.context.mode
      ?? .general
    return AIPublishingChatReplyStream(
      initialMessage: AIPublishingChatMessage(
        role: .assistant,
        content: "",
        model: transport.taskConfig.normalizedModel,
        contextMode: contextMode,
        knowledgeCitations: transport.publishingRequest?.knowledgeContext?.citations
          ?? transport.generalRequest?.context.knowledgeContext?.citations
          ?? [],
        allowsDraftAppend: false
      ),
      updates: updates
    )
  }

  private func chatTaskConfig(
    for request: AIPublishingChatRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) throws -> AIProviderConfig {
    if config.requiresAPIKey && apiKey?.nilIfEmpty == nil {
      throw AIPublishingAssistantError.missingAPIKey
    }
    guard let latestUserMessage = request.messages.last(where: { $0.role == .user }),
      latestUserMessage.content.nilIfEmpty != nil || !latestUserMessage.imageAttachments.isEmpty
    else {
      throw AIPublishingAssistantError.emptyChatMessage
    }
    if request.messages.contains(where: { !$0.imageAttachments.isEmpty }),
      !config.supportsImageInput
    {
      throw AIPublishingAssistantError.unsupportedImageAttachments(config.normalizedDisplayName)
    }

    var taskConfig = config
    let currentModel = request.selectedModel?.nilIfEmpty ?? config.normalizedModel
    taskConfig.model = AIChatModelCatalog.model(
      for: request.modelGrade,
      config: config,
      currentModel: currentModel
    )
    return taskConfig
  }

  /// Resolves the final task model without reading credentials. Preview and
  /// agent callers use this before authorization so capability selection and model
  /// binding are identical to the eventual interactive request.
  func resolvedChatTaskConfig(
    for request: AIPublishingChatRequest,
    config: AIProviderConfig
  ) throws -> AIProviderConfig {
    guard let latestUserMessage = request.messages.last(where: { $0.role == .user }),
      latestUserMessage.content.nilIfEmpty != nil || !latestUserMessage.imageAttachments.isEmpty
    else {
      throw AIPublishingAssistantError.emptyChatMessage
    }
    if request.messages.contains(where: { !$0.imageAttachments.isEmpty }),
      !config.supportsImageInput
    {
      throw AIPublishingAssistantError.unsupportedImageAttachments(config.normalizedDisplayName)
    }
    var taskConfig = config
    let currentModel = request.selectedModel?.nilIfEmpty ?? config.normalizedModel
    taskConfig.model = AIChatModelCatalog.model(
      for: request.modelGrade,
      config: config,
      currentModel: currentModel
    )
    return taskConfig
  }

  func resolvedChatTaskConfig(
    for request: AIChatRequest,
    config: AIProviderConfig
  ) throws -> AIProviderConfig {
    guard let latestUserMessage = request.messages.last(where: { $0.role == .user }),
      latestUserMessage.content.nilIfEmpty != nil || !latestUserMessage.imageAttachments.isEmpty
    else {
      throw AIPublishingAssistantError.emptyChatMessage
    }
    if request.messages.contains(where: { !$0.imageAttachments.isEmpty }),
      !config.supportsImageInput
    {
      throw AIPublishingAssistantError.unsupportedImageAttachments(config.normalizedDisplayName)
    }
    var taskConfig = config
    let currentModel = request.selectedModel?.nilIfEmpty ?? config.normalizedModel
    taskConfig.model = AIChatModelCatalog.model(
      for: request.modelGrade,
      config: config,
      currentModel: currentModel
    )
    return taskConfig
  }

  func preferredTransportVariant(
    for config: AIProviderConfig
  ) -> AIOutboundPayloadTransportVariant {
    config.capabilitySupport(for: .streamingResponse) == .supported ? .stream : .complete
  }

  func chatCompletionRequest(
    for request: AIPublishingChatRequest,
    taskConfig: AIProviderConfig,
    modelBudget: AIModelBudgetSnapshot?
  ) -> (request: AIChatCompletionRequest, requiredArticleContext: AIChatMessage?) {
    let reasoningOptions = request.reasoningLevel.requestOptions(for: taskConfig)
    let budget = AIPublishingPromptBudget(
      client: client, config: taskConfig, purpose: .interactiveChat, modelBudget: modelBudget)
    let rendered = renderedChatMessages(for: request, budget: budget)
    let completion = AIChatCompletionRequest(
      model: taskConfig.normalizedModel,
      messages: rendered.messages,
      temperature: 0.4,
      thinking: reasoningOptions?.thinking,
      reasoningEffort: reasoningOptions?.reasoningEffort
    )
    return (completion, rendered.requiredArticleContext)
  }

  func chatCompletionRequest(
    for request: AIChatRequest,
    taskConfig: AIProviderConfig
  ) -> AIChatCompletionRequest {
    let reasoningOptions = request.reasoningLevel.requestOptions(for: taskConfig)
    return AIChatCompletionRequest(
      model: taskConfig.normalizedModel,
      messages: chatMessages(for: request),
      temperature: 0.4,
      thinking: reasoningOptions?.thinking,
      reasoningEffort: reasoningOptions?.reasoningEffort
    )
  }

  private func chatTaskConfig(
    for request: AIChatRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) throws -> AIProviderConfig {
    if config.requiresAPIKey && apiKey?.nilIfEmpty == nil {
      throw AIPublishingAssistantError.missingAPIKey
    }
    guard let latestUserMessage = request.messages.last(where: { $0.role == .user }),
      latestUserMessage.content.nilIfEmpty != nil || !latestUserMessage.imageAttachments.isEmpty
    else {
      throw AIPublishingAssistantError.emptyChatMessage
    }
    if request.messages.contains(where: { !$0.imageAttachments.isEmpty }),
      !config.supportsImageInput
    {
      throw AIPublishingAssistantError.unsupportedImageAttachments(config.normalizedDisplayName)
    }

    var taskConfig = config
    let currentModel = request.selectedModel?.nilIfEmpty ?? config.normalizedModel
    taskConfig.model = AIChatModelCatalog.model(
      for: request.modelGrade,
      config: config,
      currentModel: currentModel
    )
    return taskConfig
  }

  var actionSystemPrompt: String {
    "你是 RepoPress Studio 的发布上下文助手。你不做泛聊天，只围绕当前文章、站点结构、front matter、SEO、公开风险、图片和发布说明给建议。只输出给用户的最终答复，不得展示思考、推理、权衡、草稿或内部决策过程；信息不足时直接、简短地说明。"
  }

}

public enum AIPublishingAssistantError: LocalizedError, Equatable {
  case dataSharingConsentRequired(providerName: String, destination: String)
  case missingAPIKey
  case emptyChatMessage
  case unsupportedImageAttachments(String)
  case emptyMetadataSuggestion

  public var errorDescription: String? {
    switch self {
    case .dataSharingConsentRequired(let providerName, let destination):
      return CoreL10n.format("发送前，请先在“设置 → AI 写作”中同意将内容发送给 %@（%@）处理。", providerName, destination)
    case .missingAPIKey:
      return CoreL10n.text("请先在 Settings 的 AI 页保存 API Key。")
    case .emptyChatMessage:
      return CoreL10n.text("请先输入要发送给 AI 的内容。")
    case .unsupportedImageAttachments(let providerName):
      return CoreL10n.format("%@ 当前接口不支持图片输入，请切换到支持视觉输入的模型。", providerName)
    case .emptyMetadataSuggestion:
      return CoreL10n.text("AI 没有返回可应用的元数据建议。")
    }
  }
}
