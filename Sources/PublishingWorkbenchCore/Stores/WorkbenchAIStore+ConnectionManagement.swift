import Foundation
import PublishingAICore

extension WorkbenchAIStore {
  // A manager selection is an explicit connection identity, never a site binding.
  private func settingsConnection(for id: UUID?) -> AIConnectionProfile? {
    if let id { return store.aiConnectionProfile(for: id) }
    return store.activeAIConnectionProfile
  }

  private func settingsLegacyProfile(for connection: AIConnectionProfile) -> SiteProfile? {
    guard connection.canUseLegacyCredentials else { return nil }
    let candidates = store.profiles.filter {
      $0.aiConnectionProfileID == connection.id
        && $0.aiProviderConfig.dataSharingConsentIdentifier
          == connection.config.dataSharingConsentIdentifier
    }
    if let active = candidates.first(where: { $0.id == store.activeProfileID }) {
      return active
    }
    // Only an unambiguous historical owner may supply a legacy credential.
    // Shared connections with multiple different site identities require a profile key.
    return candidates.count == 1 ? candidates.first : nil
  }

  func settingsAPIKey(for connection: AIConnectionProfile) throws -> String? {
    try settingsCredential(for: connection)?.value
  }

  func settingsCredential(
    for connection: AIConnectionProfile
  ) throws -> AICredentialStore.ResolvedToken? {
    let config = connection.config
    guard !config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    let consent = aiDataSharingConsentStore.presentation(for: config)
    guard consent.isGranted else {
      throw AIPublishingAssistantError.dataSharingConsentRequired(
        providerName: consent.providerName, destination: consent.destination)
    }
    guard config.requiresAPIKey else { return nil }
    guard
      let credential = try aiCredentialStore.resolvedToken(
        forConnectionProfileID: connection.id,
        legacyProfile: settingsLegacyProfile(for: connection),
        endpointIdentifier: config.dataSharingConsentIdentifier
      )
    else {
      throw AIPublishingAssistantError.missingAPIKey
    }
    return credential
  }

  public func refreshAIKeyAvailability() {
    invalidateChatCredentialAvailability()
    refreshAIKeyAvailability(for: store.activeProfile)
  }

  func refreshAIKeyAvailability(forConnectionProfileID connectionID: UUID) {
    invalidateChatCredentialAvailability(forConnectionProfileID: connectionID)
    if store.activeAIConnectionProfile.id == connectionID {
      refreshAIKeyAvailability(for: store.activeProfile)
    }
  }

  public func aiKeyAvailability(
    forConnectionProfileID connectionProfileID: UUID
  ) -> KeychainTokenAvailability {
    guard let connection = store.aiConnectionProfile(for: connectionProfileID) else {
      return KeychainTokenAvailability(hasToken: false)
    }
    return readAIKeyAvailability(
      for: connection, legacyProfile: settingsLegacyProfile(for: connection))
  }

  func refreshAIKeyAvailability(for profile: SiteProfile) {
    let connection = store.aiConnectionProfile(for: profile)
    aiTokenAvailability = readAIKeyAvailability(
      for: connection, legacyProfile: connection.canUseLegacyCredentials ? profile : nil)
  }

  @discardableResult
  public func saveAIAPIKey(
    _ token: String, forConnectionProfileID connectionID: UUID? = nil
  ) -> Bool {
    guard let connection = settingsConnection(for: connectionID) else { return false }
    guard !connection.config.isRetiredAccountConnection else {
      aiActionMessage = AIChatCompletionClientError.retiredAccountConnection.localizedDescription
      return false
    }
    guard !connection.config.normalizedBaseURL.isEmpty else {
      aiActionMessage = CoreL10n.text("API Base URL 尚未配置。")
      return false
    }
    aiModelBudgetSnapshots.removeValue(forKey: connection.id)
    do {
      let report = try aiCredentialStore.saveToken(
        token.trimmedForPublishing,
        forConnectionProfileID: connection.id,
        legacyProfile: settingsLegacyProfile(for: connection),
        endpointIdentifier: connection.config.dataSharingConsentIdentifier
      )
      cancelStreamingAuthorization(connectionID: connection.id, requiresCapturedCredential: true)
      cancelNonStreamingAuthorization(connectionID: connection.id, requiresCapturedCredential: true)
      refreshAIKeyAvailability(forConnectionProfileID: connection.id)
      aiActionMessage = CoreL10n.format(
        "AI API Key 已保存到 %@。",
        credentialStorageModeName(
          aiCredentialStore.storageMode(forConnectionProfileID: connection.id))
      )
      if report.hasWarnings {
        aiActionMessage = CoreL10n.text("AI API Key 已保存，但旧站点凭据清理失败。")
      }
      if store.activeAIConnectionProfile.id == connection.id {
        aiChatMessage = "AI API Key 已就绪，可以发送消息。"
      }
      return true
    } catch {
      refreshAIKeyAvailability(forConnectionProfileID: connection.id)
      aiActionMessage = aiCredentialFailureMessage(action: "保存", error: error)
      return false
    }
  }

  public func deleteAIAPIKey(forConnectionProfileID connectionID: UUID? = nil) {
    guard let connection = settingsConnection(for: connectionID) else { return }
    guard !connection.config.isRetiredAccountConnection else {
      aiActionMessage = AIChatCompletionClientError.retiredAccountConnection.localizedDescription
      return
    }
    aiModelBudgetSnapshots.removeValue(forKey: connection.id)
    do {
      try aiCredentialStore.deleteToken(
        forConnectionProfileID: connection.id,
        legacyProfiles: settingsLegacyProfile(for: connection).map { [$0] } ?? []
      )
      refreshAIKeyAvailability(forConnectionProfileID: connection.id)
      cancelStreamingAuthorization(connectionID: connection.id)
      cancelNonStreamingAuthorization(connectionID: connection.id)
      aiActionMessage = "AI API Key 已删除。"
      if store.activeAIConnectionProfile.id == connection.id {
        aiChatMessage = "AI API Key 已删除，请重新配置后再发送消息。"
      }
    } catch {
      refreshAIKeyAvailability(forConnectionProfileID: connection.id)
      aiActionMessage = aiCredentialFailureMessage(action: "删除", error: error)
    }
  }

  private func aiCredentialFailureMessage(action: String, error: Error) -> String {
    var message = "AI API Key \(action)失败：\(error.localizedDescription)"
    if let keychainError = error as? KeychainTokenStoreError,
      let recoveryHint = keychainError.recoveryHint
    {
      message += " \(recoveryHint)"
    }
    return message
  }

  public func testAIConnection(
    connectionProfileID: UUID? = nil,
    model: String? = nil,
    expectedConfig: AIProviderConfig? = nil,
    probeCapabilities: Set<AIProviderCapabilityProbeKind> = []
  ) async -> AIConnectionTestReport? {
    guard !Task.isCancelled,
      let connection = settingsConnection(for: connectionProfileID),
      expectedConfig == nil || connection.config == expectedConfig
    else { return nil }
    guard !connection.config.isRetiredAccountConnection else {
      aiActionMessage = AIChatCompletionClientError.retiredAccountConnection.localizedDescription
      return nil
    }
    let lane = AIGenerationLane.connectionTest
    let generation = beginAIRequest(lane, showsActionLoading: true)
    defer { finishAIRequest(lane, generation: generation) }
    let config = connection.config
    aiRequests[lane]?.authorization = AINonStreamingAuthorizationBinding(
      profileID: store.activeProfileID, connectionID: connection.id, config: config
    )
    aiRequests[lane]?.contextCheck = { [weak self] in
      guard let self else { return false }
      return self.settingsConnection(for: connectionProfileID)?.id == connection.id
        && self.settingsConnection(for: connectionProfileID)?.config == config
    }
    let configKey = AIProviderCapabilityCacheKey(config: config)
    let consent = aiDataSharingConsentStore.presentation(for: config)
    if !consent.isGranted {
      aiActionMessage = "请先明确同意向 \(consent.destination) 发送 AI 连接测试数据。"
      return nil
    }
    do {
      try checkAIRequest(lane, generation: generation)
      let token = try settingsAPIKey(for: connection)
      let report = try await awaitAIRequest(lane, generation: generation) { [self] in
        try await aiConnectionTestService.testConnection(
          config: config,
          apiKey: token,
          model: model,
          probeCapabilities: probeCapabilities
        )
      }
      try checkAIRequest(lane, generation: generation)
      guard settingsConnection(for: connectionProfileID)?.id == connection.id,
        settingsConnection(for: connectionProfileID)?.config == config
      else { return nil }
      let presentsReport = canPresentAIRequest(lane, generation: generation)

      if let capabilityProbeReport = report.capabilityProbeReport,
        let currentConnection = settingsConnection(for: connectionProfileID)
      {
        let hasNotDrifted =
          currentConnection.id == connection.id
          && currentConnection.config == config
          && AIProviderCapabilityCacheKey(config: currentConnection.config) == configKey
          && capabilityProbeReport.key == configKey
        if hasNotDrifted {
          let updatedConfig = capabilityProbeReport.applying(
            to: currentConnection.config,
            at: Date()
          )
          if updatedConfig != currentConnection.config {
            var updatedConnection = currentConnection
            updatedConnection.config = updatedConfig
            // Keep persistence and the legacy site-owned mirror on the
            // existing connection-profile update path. If identity drifted,
            // this branch is never reached and no evidence is written.
            _ = store.updateAIConnectionProfile(updatedConnection)
          }
        }
      }
      refreshAIKeyAvailability(forConnectionProfileID: connection.id)
      if presentsReport {
        aiActionMessage = report.headline
        aiChatMessage = "AI 连接正常，可以发送消息。"
      }
      return report
    } catch {
      guard !(error is CancellationError), canPresentAIRequest(lane, generation: generation) else {
        return nil
      }
      store.setAIActionFailureMessage(
        AIConnectionFailurePresentation(error: error).message
      )
      return nil
    }
  }

  func aiChatAvailableAPIKey(for profile: SiteProfile) throws -> String? {
    let connection = store.aiConnectionProfile(for: profile)
    let config = connection.config
    guard !config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    let consent = aiDataSharingConsentStore.presentation(for: config)
    guard consent.isGranted else {
      throw AIPublishingAssistantError.dataSharingConsentRequired(
        providerName: consent.providerName,
        destination: consent.destination
      )
    }
    guard config.requiresAPIKey else { return nil }
    guard
      let token = try aiCredentialStore.token(
        forConnectionProfileID: connection.id,
        legacyProfile: connection.canUseLegacyCredentials ? profile : nil,
        endpointIdentifier: config.dataSharingConsentIdentifier
      )?.nilIfEmpty
    else {
      throw AIPublishingAssistantError.missingAPIKey
    }
    return token
  }

  /// The final credential lookup must still refer to the connection that was
  /// approved for this payload. This prevents a changed endpoint from using a
  /// credential resolved under an earlier configuration.
  func aiChatAvailableAPIKey(
    for profile: SiteProfile,
    matching expectedConfig: AIProviderConfig,
    connectionProfileID expectedConnectionID: UUID
  ) throws -> String? {
    guard let currentProfile = store.profiles.first(where: { $0.id == profile.id }),
      currentProfile.aiConnectionProfileID == expectedConnectionID,
      let connection = store.aiConnectionProfile(for: expectedConnectionID)
    else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    let currentConfig = AIOutboundPayloadPrivacyService().sanitizedProviderConfig(connection.config)
    guard currentConfig == expectedConfig else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
    guard !connection.config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    let consent = aiDataSharingConsentStore.presentation(for: connection.config)
    guard consent.isGranted else {
      throw AIPublishingAssistantError.dataSharingConsentRequired(
        providerName: consent.providerName,
        destination: consent.destination
      )
    }
    guard connection.config.requiresAPIKey else { return nil }
    guard
      let token = try aiCredentialStore.token(
        forConnectionProfileID: expectedConnectionID,
        legacyProfile: connection.canUseLegacyCredentials ? currentProfile : nil,
        endpointIdentifier: connection.config.dataSharingConsentIdentifier
      )?.nilIfEmpty
    else {
      throw AIPublishingAssistantError.missingAPIKey
    }
    return token
  }

  func aiChatAvailableAPIKey(for connection: AIConnectionProfile) throws -> String? {
    let config = connection.config
    guard !config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    let consent = aiDataSharingConsentStore.presentation(for: config)
    guard consent.isGranted else {
      throw AIPublishingAssistantError.dataSharingConsentRequired(
        providerName: consent.providerName,
        destination: consent.destination
      )
    }
    guard config.requiresAPIKey else { return nil }
    guard
      let token = try aiCredentialStore.token(
        forConnectionProfileID: connection.id,
        endpointIdentifier: config.dataSharingConsentIdentifier
      )?.nilIfEmpty
    else {
      throw AIPublishingAssistantError.missingAPIKey
    }
    return token
  }

}
