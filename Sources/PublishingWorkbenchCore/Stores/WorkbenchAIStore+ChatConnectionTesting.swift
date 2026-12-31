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

public struct AIChatQuickSetupTarget: Hashable, Sendable {
  let scope: AIChatConnectionTestScope
  public let connection: AIConnectionProfile
  public let sites: [UUID: String]
  public let storageMode: AICredentialStorageMode

  public var canChooseProvider: Bool { connection.config == AIProviderConfig() }

  static func isPresetEndpoint(_ config: AIProviderConfig) -> Bool {
    AIProviderPreset.allCases.contains(config.preset)
      && config.preset != .custom && config.preset != .local
      && config.requiresAPIKey && config.baseURL == config.preset.defaultBaseURL
      && config.advancedSettings == nil && config.capabilityProbeEvidence == nil
  }

  func accepts(_ config: AIProviderConfig) -> Bool {
    guard !config.normalizedModel.isEmpty, config.chatCompletionsURL != nil else { return false }
    if !canChooseProvider {
      var original = connection.config
      original.model = config.model
      return original == config
    }
    if config.isLocalEndpoint {
      return AIProviderConfig().applyingDetectedLocalEngine(
        baseURL: config.baseURL, model: config.model) == config
    }
    return Self.isPresetEndpoint(config)
  }
}

public enum AIChatQuickSetupOutcome: Sendable {
  case connected, interrupted, probeFailed, saveFailed
}

extension WorkbenchAIStore {
  func chatQuickSetupTarget(for scope: AIChatConnectionTestScope) -> AIChatQuickSetupTarget? {
    guard !store.isRecoveryWriteProtected,
      let selection = chatConnectionTestSelection(for: scope),
      (selection.site == nil) == (aiChatContextMode == .general),
      selection.selectedModel.isEmpty
    else { return nil }
    let connection = selection.connection
    let isBlank = connection.config == AIProviderConfig()
    guard isBlank || AIChatQuickSetupTarget.isPresetEndpoint(connection.config) else { return nil }
    let owners = store.profiles.filter { $0.aiConnectionProfileID == connection.id }
    // A shared, previously configured profile can have different legacy keys per site.
    guard owners.count <= 1 || isBlank else { return nil }
    return AIChatQuickSetupTarget(
      scope: scope, connection: connection,
      sites: Dictionary(uniqueKeysWithValues: owners.map { ($0.id, $0.name) }),
      storageMode: aiCredentialStorageMode(forConnectionProfileID: connection.id))
  }

  private func quickSetupStillAvailable(_ target: AIChatQuickSetupTarget) -> Bool {
    guard chatQuickSetupTarget(for: target.scope) == target else { return false }
    let availability = aiKeyAvailability(forConnectionProfileID: target.connection.id)
    return !availability.hasToken && availability.accessFailureMessage == nil
  }

  /// Probe a staged preset without persisting a key, changing a site binding or
  /// borrowing the current conversation's prompt, attachments or credentials.
  func setUpChatConnection(
    target: AIChatQuickSetupTarget, config: AIProviderConfig, apiKey: String,
    allowSharing: Bool, enableRemoteAI: Bool
  ) async -> AIChatQuickSetupOutcome {
    let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let lane = AIGenerationLane.connectionTest
    guard !Task.isCancelled, aiRequests[lane] == nil, target.accepts(config),
      quickSetupStillAvailable(target)
    else { return .interrupted }
    if config.requiresAPIKey {
      guard !key.isEmpty, allowSharing, isRemoteAIEnabled || enableRemoteAI else {
        return .interrupted
      }
      grantAIDataSharingConsent(for: config, enablingRemoteAI: enableRemoteAI)
    } else if !key.isEmpty {
      return .interrupted
    }
    guard aiDataSharingConsentStore.presentation(for: config).isGranted else { return .interrupted }

    // End the probe before saving, since changing a connection cancels its old requests.
    do {
      let generation = beginAIRequest(lane, updatesPresentation: false)
      defer { finishAIRequest(lane, generation: generation) }
      let siteID: UUID?
      switch target.scope {
      case .article(_, _, let id, _): siteID = id
      case .general, .newGeneral: siteID = nil
      }
      aiRequests[lane]?.authorization = AINonStreamingAuthorizationBinding(
        profileID: siteID, connectionID: target.connection.id, config: config)
      aiRequests[lane]?.contextCheck = { [weak self] in
        guard let self else { return false }
        return self.chatQuickSetupTarget(for: target.scope) == target
          && self.aiDataSharingConsentStore.presentation(for: config).isGranted
      }
      let authorize: @Sendable () async throws -> Void = { [weak self] in
        guard let self else { throw CancellationError() }
        try await self.checkAIRequest(lane, generation: generation)
      }
      _ = try await awaitAIRequest(lane, generation: generation) { [self] in
        try await aiConnectionTestService.testChatConnection(
          config: config, apiKey: config.requiresAPIKey ? key : nil,
          model: config.normalizedModel, authorizeTransmission: authorize)
      }
    } catch is CancellationError {
      return .interrupted
    } catch {
      return .probeFailed
    }

    guard !Task.isCancelled, quickSetupStillAvailable(target) else { return .interrupted }
    var updated = target.connection
    if updated.name == updated.config.normalizedDisplayName {
      updated.name = config.normalizedDisplayName
    }
    updated.config = config
    if updated != target.connection, !store.updateAIConnectionProfile(updated) {
      return .saveFailed
    }
    if config.requiresAPIKey, !saveAIAPIKey(key, forConnectionProfileID: updated.id) {
      if updated != target.connection, store.aiConnectionProfile(for: updated.id) == updated {
        _ = store.updateAIConnectionProfile(target.connection)
      }
      return .saveFailed
    }
    aiChatMessage = "AI 连接正常，可以发送消息。"
    return .connected
  }
}
