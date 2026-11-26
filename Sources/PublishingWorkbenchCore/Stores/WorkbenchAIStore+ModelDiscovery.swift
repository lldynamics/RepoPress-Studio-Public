import Foundation
import PublishingAICore

extension WorkbenchAIStore {
  /// Resolves the credential only after the UI's request is proven to still
  /// target the selected connection profile. In particular, an unapplied Base
  /// URL cannot cause a key saved for the old endpoint to leave the process.
  public func discoverAIModels(
    forConnectionProfileID connectionProfileID: UUID,
    requestedConfig: AIProviderConfig,
    forceRefresh: Bool = true
  ) async throws -> [AIModelDescriptor] {
    try await discoverAIModels(
      forConnectionProfileID: connectionProfileID,
      requestedConfig: requestedConfig,
      service: AIModelDiscoveryService(),
      forceRefresh: forceRefresh
    )
  }

  /// Injectable overload used by Core tests to prove identity rejection
  /// without creating a real URLSession or contacting a provider.
  func discoverAIModels(
    forConnectionProfileID connectionProfileID: UUID,
    requestedConfig: AIProviderConfig,
    service: AIModelDiscoveryService,
    forceRefresh: Bool = true
  ) async throws -> [AIModelDescriptor] {
    guard let currentConnection = store.aiConnectionProfile(for: connectionProfileID),
      currentConnection.config.dataSharingConsentIdentifier
        == requestedConfig.dataSharingConsentIdentifier
    else {
      throw AIModelDiscoveryError.configurationChanged
    }

    // The settings view deliberately reconstructs this request from its
    // editable fields and therefore does not carry advanced settings such as
    // the profile's proxy URL. Keep the requested config only as an identity
    // claim; all transport-sensitive values must come from the applied
    // connection profile that also owns the credential.
    let boundConfig = currentConnection.config
    guard !boundConfig.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    let lane = AIGenerationLane.modelDiscovery(connectionProfileID)
    // Model lists own their view state. Discovery must not take presentation
    // away from an article action, writing-style extraction or connection test.
    let generation = beginAIRequest(lane, updatesPresentation: false)
    defer { finishAIRequest(lane, generation: generation) }
    aiRequests[lane]?.authorization = AINonStreamingAuthorizationBinding(
      profileID: store.activeProfileID, connectionID: connectionProfileID, config: boundConfig
    )
    guard aiDataSharingConsentStore.presentation(for: boundConfig).isGranted else {
      throw AIModelDiscoveryError.authorizationChanged
    }
    let credential = try settingsCredential(for: currentConnection)
    let apiKey = credential?.value
    try Task.checkCancellation()
    let models: [AIModelDescriptor]
    let budget: AIModelBudgetSnapshot?
    do {
      (models, budget) = try await awaitAIRequest(lane, generation: generation) {
        let models = try await service.discoverModels(
          for: boundConfig,
          apiKey: apiKey,
          forceRefresh: forceRefresh
        )
        let budget = await service.cachedBudgetSnapshot(for: boundConfig, apiKey: apiKey)
        return (models, budget)
      }
    } catch {
      // Preserve the established actionable drift error when a config edit
      // cancels discovery; source switches and explicit cancellation stay
      // cancellation errors and cannot publish a late model list.
      guard store.aiConnectionProfile(for: connectionProfileID)?.config == boundConfig else {
        throw AIModelDiscoveryError.configurationChanged
      }
      throw error
    }
    try checkAIRequest(lane, generation: generation)
    guard let latestConnection = store.aiConnectionProfile(for: connectionProfileID),
      latestConnection.config.dataSharingConsentIdentifier
        == boundConfig.dataSharingConsentIdentifier,
      latestConnection.config == boundConfig
    else {
      throw AIModelDiscoveryError.configurationChanged
    }
    guard aiDataSharingConsentStore.presentation(for: boundConfig).isGranted else {
      throw AIModelDiscoveryError.authorizationChanged
    }
    do {
      guard try settingsCredential(for: latestConnection) == credential else {
        throw AIModelDiscoveryError.authorizationChanged
      }
    } catch {
      aiModelBudgetSnapshots.removeValue(forKey: connectionProfileID)
      throw AIModelDiscoveryError.authorizationChanged
    }
    publishModelBudget(budget, connection: latestConnection, credential: credential)
    return models
  }
}
