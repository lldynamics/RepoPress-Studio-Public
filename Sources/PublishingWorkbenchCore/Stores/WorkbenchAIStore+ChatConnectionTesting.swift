import Foundation
import PublishingAICore

public enum AIChatConnectionTestScope: Hashable, Sendable {
  case article(
    draftID: UUID, draftScope: ArticleDraftScope, siteProfileID: UUID, conversationID: UUID?)
  case general(conversationID: UUID, followsActiveConversation: Bool)
  case newGeneral
}

private struct AIChatConnectionTestSelection {
  let connection: AIConnectionProfile
  let site: SiteProfile?
  let grade: AIChatModelGrade
  let selectedModel: String

  var requestModel: String {
    let config = connection.config
    let model = AIChatModelSelectionPresentationService.presentation(
      grade: grade, selectedModel: selectedModel, config: config
    ).activeModel
    return config.requestModel(resolving: model)
  }
}

extension WorkbenchAIStore {
  private func chatConnectionTestSelection(
    for scope: AIChatConnectionTestScope
  ) -> AIChatConnectionTestSelection? {
    switch scope {
    case .article(let draftID, let draftScope, let siteProfileID, let conversationID):
      guard aiChatContextMode != .general, let draft = store.draft(for: draftID),
        draft.scope == draftScope,
        draft.isGeneralDraft || draft.scope.siteProfileID == siteProfileID,
        activeAIChatConversationID(for: draftID) == conversationID
      else { return nil }
      let site = store.profile(for: draft)
      guard site.id == siteProfileID, let id = site.aiConnectionProfileID,
        let connection = store.aiConnectionProfile(for: id)
      else { return nil }
      let state = aiChatSessionState(for: draftID)
      return AIChatConnectionTestSelection(
        connection: connection, site: site, grade: state?.modelGrade ?? .standard,
        selectedModel: state?.selectedModel ?? "")
    case .general(let conversationID, let followsActiveConversation):
      guard !followsActiveConversation || activeGeneralAIChatConversationID == conversationID,
        let conversation = generalAIChatConversation(
          withID: conversationID, includingArchived: false),
        let id = conversation.connectionProfileID,
        let connection = store.aiConnectionProfile(for: id)
      else { return nil }
      return AIChatConnectionTestSelection(
        connection: connection, site: nil, grade: conversation.modelGrade,
        selectedModel: conversation.selectedModel)
    case .newGeneral:
      guard activeGeneralAIChatConversationID == nil,
        let connection = store.aiConnectionProfile(for: store.activeAIConnectionProfile.id)
      else { return nil }
      return AIChatConnectionTestSelection(
        connection: connection, site: nil, grade: aiChatModelGrade,
        selectedModel: aiChatSelectedModel)
    }
  }

  func testChatConnection(
    scope: AIChatConnectionTestScope,
    connectionProfileID: UUID,
    model: String,
    expectedConfig: AIProviderConfig
  ) async -> AIConnectionTestReport? {
    guard !Task.isCancelled, let selection = chatConnectionTestSelection(for: scope),
      selection.connection.id == connectionProfileID,
      selection.connection.config == expectedConfig, selection.requestModel == model
    else { return nil }
    guard !expectedConfig.isRetiredAccountConnection else {
      aiActionMessage = AIChatCompletionClientError.retiredAccountConnection.localizedDescription
      return nil
    }
    let lane = AIGenerationLane.connectionTest
    let generation = beginAIRequest(lane, showsActionLoading: true)
    defer { finishAIRequest(lane, generation: generation) }
    aiRequests[lane]?.authorization = AINonStreamingAuthorizationBinding(
      profileID: selection.site?.id,
      connectionID: connectionProfileID, config: expectedConfig)
    let legacyEndpoint = selection.site?.aiProviderConfig.dataSharingConsentIdentifier
    aiRequests[lane]?.contextCheck = { [weak self] in
      guard let current = self?.chatConnectionTestSelection(for: scope) else { return false }
      return current.connection.id == connectionProfileID
        && current.connection.config == expectedConfig
        && current.site?.aiProviderConfig.dataSharingConsentIdentifier == legacyEndpoint
        && current.requestModel == model
    }
    let consent = aiDataSharingConsentStore.presentation(for: expectedConfig)
    guard consent.isGranted else {
      aiActionMessage = "请先明确同意向 \(consent.destination) 发送 AI 连接测试数据。"
      return nil
    }

    do {
      let apiKey = try checkedChatConnectionTestAPIKey(
        scope: scope, lane: lane, generation: generation)
      let authorize: @Sendable () async throws -> Void = { [weak self] in
        guard let self,
          try await self.checkedChatConnectionTestAPIKey(
            scope: scope, lane: lane, generation: generation
          ) == apiKey
        else { throw CancellationError() }
      }
      let report = try await awaitAIRequest(lane, generation: generation) { [self] in
        try await aiConnectionTestService.testChatConnection(
          config: expectedConfig, apiKey: apiKey, model: model, authorizeTransmission: authorize)
      }
      guard
        try checkedChatConnectionTestAPIKey(scope: scope, lane: lane, generation: generation)
          == apiKey
      else { return nil }
      if canPresentAIRequest(lane, generation: generation) {
        aiActionMessage = report.headline
        aiChatMessage = "AI 连接正常，可以发送消息。"
      }
      refreshAIKeyAvailability(forConnectionProfileID: connectionProfileID)
      return report
    } catch {
      guard !(error is CancellationError), canPresentAIRequest(lane, generation: generation) else {
        return nil
      }
      store.setAIActionFailureMessage(AIConnectionFailurePresentation(error: error).message)
      return nil
    }
  }

  private func checkedChatConnectionTestAPIKey(
    scope: AIChatConnectionTestScope,
    lane: AIGenerationLane,
    generation: UInt64
  ) throws -> String? {
    try checkAIRequest(lane, generation: generation)
    guard let selection = chatConnectionTestSelection(for: scope) else { throw CancellationError() }
    if let site = selection.site {
      return try aiChatAvailableAPIKey(for: site)
    }
    return try aiChatAvailableAPIKey(for: selection.connection)
  }
}
