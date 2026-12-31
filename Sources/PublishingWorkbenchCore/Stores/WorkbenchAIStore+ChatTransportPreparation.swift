import Foundation
import PublishingAICore

extension WorkbenchAIStore {
  func aiChatRequest(
    for draft: ArticleDraft,
    conversationIdentity: AIChatConversationIdentity,
    transportConfig: AIProviderConfig,
    transportVariant: AIOutboundPayloadTransportVariant? = nil,
    initialRequest: AIPublishingChatRequest? = nil,
    originatingWindowID: UUID? = nil
  ) async throws -> AIAuthorizedPublishingChatAttempt {
    let privacyService = AIOutboundPayloadPrivacyService()
    guard
      let conversation = aiConversations.first(where: {
        $0.id == conversationIdentity.conversationID && $0.draftID == draft.id
      })
    else { throw AIOutboundPayloadConfirmationError.drifted }
    let history = AIChatHistoryAccess(conversation)
    try requireChatHistoryAccess(history, config: transportConfig)
    let resolvedInitialRequest: AIPublishingChatRequest
    if let initialRequest {
      resolvedInitialRequest = initialRequest
    } else {
      resolvedInitialRequest = await assembledAIChatRequest(
        for: draft,
        conversationIdentity: conversationIdentity,
        privacyService: privacyService,
        knowledgeContextAssembly: .derive,
        originatingWindowID: originatingWindowID
      )
    }
    guard !resolvedInitialRequest.draft.isPrivate || transportConfig.isLocalEndpoint else {
      throw PrivateRemoteAIError.privateDraftRequiresLocalModel
    }
    try requirePermittedChatReferences(
      resolvedInitialRequest.explicitContextReferences, config: transportConfig)
    let initialConnectionID = try aiChatConnectionProfileID(
      for: resolvedInitialRequest.profile,
      matching: transportConfig
    )
    let modelBudget = modelBudgetForPreview(
      connectionID: initialConnectionID, siteID: resolvedInitialRequest.profile.id,
      config: transportConfig
    )
    let initialTransport = try aiPublishingAssistantService.prepareTransport(
      for: resolvedInitialRequest,
      config: transportConfig,
      privacyService: privacyService,
      modelBudget: modelBudget,
      transportVariant: transportVariant
    )

    let outcome = await AIOutboundPayloadApprovalBroker.shared.requestApproval(
      for: initialTransport.payload.preview,
      scopeID: conversationIdentity.conversationID
    )
    guard case .confirmed(let confirmation) = outcome else {
      throw AIOutboundPayloadConfirmationError.cancelled
    }
    guard !Task.isCancelled else {
      throw CancellationError()
    }

    try await requireValidAIKnowledgeAuthorization(
      resolvedInitialRequest.knowledgeContext?.authorizationBindings ?? [],
      policy: resolvedInitialRequest.knowledgePolicy
    )

    let refreshedRequest = await assembledAIChatRequest(
      for: draft,
      conversationIdentity: conversationIdentity,
      privacyService: privacyService,
      knowledgeContextAssembly: .frozenKnowledge(resolvedInitialRequest.knowledgeContext),
      originatingWindowID: originatingWindowID
    )
    let refreshedConfig = privacyService.sanitizedProviderConfig(
      store.aiProviderConfig(for: refreshedRequest.profile)
    )
    guard refreshedConfig == transportConfig else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    guard !refreshedRequest.draft.isPrivate || refreshedConfig.isLocalEndpoint else {
      throw PrivateRemoteAIError.privateDraftRequiresLocalModel
    }
    try requirePermittedChatReferences(
      resolvedInitialRequest.explicitContextReferences, config: refreshedConfig)
    try requirePermittedChatReferences(
      refreshedRequest.explicitContextReferences, config: refreshedConfig)
    let connectionProfileID = try aiChatConnectionProfileID(
      for: refreshedRequest.profile,
      matching: refreshedConfig
    )
    guard connectionProfileID == initialConnectionID else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    try requireChatHistoryAccess(history, config: refreshedConfig)
    let refreshedTransport = try aiPublishingAssistantService.prepareTransport(
      for: refreshedRequest,
      config: refreshedConfig,
      privacyService: privacyService,
      modelBudget: modelBudget,
      transportVariant: transportVariant,
      now: initialTransport.payload.preview.createdAt,
      nonce: initialTransport.payload.preview.nonce
    )
    try privacyService.validate(
      confirmation: confirmation,
      prepared: refreshedTransport.payload
    )
    let authorizedTransport = refreshedTransport.bindingAuthorizationDeadline(
      refreshedTransport.payload.preview.expiresAt
    )
    return AIAuthorizedPublishingChatAttempt(
      transport: authorizedTransport,
      authorization: AIOutboundPayloadTransportAuthorization(
        confirmation: confirmation,
        prepared: authorizedTransport.payload,
        privacyService: privacyService
      ),
      historyAccess: history,
      knowledgeAuthorizationBindings: resolvedInitialRequest.knowledgeContext?.authorizationBindings
        ?? [],
      knowledgePolicy: resolvedInitialRequest.knowledgePolicy,
      providerConfig: refreshedConfig,
      connectionProfileID: connectionProfileID
    )
  }

  func authorizedGeneralAIChatAttempt(
    for conversation: AIConversation,
    transportConfig: AIProviderConfig,
    transportVariant: AIOutboundPayloadTransportVariant? = nil,
    retry: AIGeneralChatRetryAttempt? = nil
  ) async throws -> AIAuthorizedGeneralChatAttempt {
    let privacyService = AIOutboundPayloadPrivacyService()
    let history = AIChatHistoryAccess(conversation)
    try requireChatHistoryAccess(history, config: transportConfig)
    let resolvedInitialRequest = await assembledGeneralAIChatRequest(
      for: conversation, privacyService: privacyService, retry: retry
    )
    let references = conversation.messages.last { $0.role == .user }?.contextReferences ?? []
    try requirePermittedChatReferences(references, config: transportConfig)
    let initialConnectionID = conversation.connectionProfileID
    let modelBudget = modelBudgetForPreview(
      connectionID: initialConnectionID, config: transportConfig
    )
    let initialTransport = try aiPublishingAssistantService.prepareTransport(
      for: resolvedInitialRequest,
      config: transportConfig,
      privacyService: privacyService,
      modelBudget: modelBudget,
      transportVariant: transportVariant
    )
    let outcome = await AIOutboundPayloadApprovalBroker.shared.requestApproval(
      for: initialTransport.payload.preview,
      scopeID: conversation.id
    )
    guard case .confirmed(let confirmation) = outcome else {
      throw AIOutboundPayloadConfirmationError.cancelled
    }
    guard !Task.isCancelled else {
      throw CancellationError()
    }
    try await requireValidAIKnowledgeAuthorization(
      resolvedInitialRequest.context.knowledgeContext?.authorizationBindings ?? [],
      policy: resolvedInitialRequest.context.knowledgePolicy
    )
    guard
      let refreshedConversation = aiConversations.first(where: {
        $0.id == conversation.id && $0.scope == .general && !$0.isArchived
      }),
      let connectionProfileID = refreshedConversation.connectionProfileID,
      connectionProfileID == initialConnectionID,
      let refreshedConnection = store.aiConnectionProfile(for: connectionProfileID)
    else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    let refreshedRequest = await assembledGeneralAIChatRequest(
      for: refreshedConversation,
      privacyService: privacyService,
      knowledgeContextAssembly: .frozenKnowledge(
        resolvedInitialRequest.context.knowledgeContext
      ),
      retry: retry
    )
    let refreshedConfig = privacyService.sanitizedProviderConfig(refreshedConnection.config)
    try requirePermittedChatReferences(references, config: refreshedConfig)
    try requirePermittedChatReferences(
      refreshedRequest.context.explicitContextReferences, config: refreshedConfig)
    guard refreshedConfig == transportConfig else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    try requireChatHistoryAccess(history, config: refreshedConfig)
    let refreshedTransport = try aiPublishingAssistantService.prepareTransport(
      for: refreshedRequest,
      config: refreshedConfig,
      privacyService: privacyService,
      modelBudget: modelBudget,
      transportVariant: transportVariant,
      now: initialTransport.payload.preview.createdAt,
      nonce: initialTransport.payload.preview.nonce
    )
    try privacyService.validate(
      confirmation: confirmation,
      prepared: refreshedTransport.payload
    )
    let authorizedTransport = refreshedTransport.bindingAuthorizationDeadline(
      refreshedTransport.payload.preview.expiresAt
    )
    return AIAuthorizedGeneralChatAttempt(
      transport: authorizedTransport,
      authorization: AIOutboundPayloadTransportAuthorization(
        confirmation: confirmation,
        prepared: authorizedTransport.payload,
        privacyService: privacyService
      ),
      historyAccess: history,
      knowledgeAuthorizationBindings: resolvedInitialRequest.context.knowledgeContext?
        .authorizationBindings ?? [],
      knowledgePolicy: resolvedInitialRequest.context.knowledgePolicy,
      providerConfig: refreshedConfig,
      connectionProfileID: connectionProfileID
    )
  }
}
