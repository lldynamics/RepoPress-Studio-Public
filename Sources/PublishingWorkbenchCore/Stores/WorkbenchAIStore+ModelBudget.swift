import Foundation
import PublishingAICore

struct WorkbenchAIModelBudgetEntry {
  let budget: AIModelBudgetSnapshot
  let legacySiteID: UUID?
  let consentIdentifier: String
  let isLocalEndpoint: Bool
  let publishedAt: Date
}

extension WorkbenchAIStore {
  func publishModelBudget(
    _ budget: AIModelBudgetSnapshot?,
    connection: AIConnectionProfile,
    credential: AICredentialStore.ResolvedToken?
  ) {
    aiModelBudgetSnapshots.removeValue(forKey: connection.id)
    let now = Date()
    guard let budget, budget.isCurrent(for: connection.config, now: now) else { return }

    if aiModelBudgetSnapshots.count >= 16,
      let oldest = aiModelBudgetSnapshots.min(by: { $0.value.publishedAt < $1.value.publishedAt })
    {
      aiModelBudgetSnapshots.removeValue(forKey: oldest.key)
    }
    let legacySiteID: UUID?
    if case .legacySite(let siteID) = credential?.source {
      legacySiteID = siteID
    } else {
      legacySiteID = nil
    }
    aiModelBudgetSnapshots[connection.id] = WorkbenchAIModelBudgetEntry(
      budget: budget,
      legacySiteID: legacySiteID,
      consentIdentifier: connection.config.dataSharingConsentIdentifier,
      isLocalEndpoint: connection.config.isLocalEndpoint,
      publishedAt: now
    )
  }

  /// Selects approved discovery evidence without consulting credential storage.
  /// A legacy Keychain fallback is available only to its owning site.
  func modelBudgetForPreview(
    connectionID: UUID?,
    siteID: UUID? = nil,
    config: AIProviderConfig,
    now: Date = Date()
  ) -> AIModelBudgetSnapshot? {
    guard let connectionID, let entry = aiModelBudgetSnapshots[connectionID] else { return nil }
    guard entry.budget.isCurrent(for: config, now: now),
      entry.legacySiteID == nil || entry.legacySiteID == siteID,
      aiDataSharingConsentStore.presentation(for: config).isGranted
    else { return nil }
    return entry.budget
  }

  func invalidateModelBudgetForConfig(_ config: AIProviderConfig, connectionID: UUID) {
    if aiModelBudgetSnapshots[connectionID]?.budget.isCurrent(for: config) == false {
      aiModelBudgetSnapshots.removeValue(forKey: connectionID)
    }
  }

  func invalidateLegacyModelBudget(connectionID: UUID?, siteID: UUID) {
    if let connectionID, aiModelBudgetSnapshots[connectionID]?.legacySiteID == siteID {
      aiModelBudgetSnapshots.removeValue(forKey: connectionID)
    }
  }

  func validateModelBudgetCredential(
    for transport: AIPreparedPublishingChatTransport,
    connectionID: UUID?,
    apiKey: String?
  ) throws {
    guard let budget = transport.preparedRequest.modelBudget else { return }
    guard
      modelBudgetMatchesCredential(
        budget, connectionID: connectionID, config: transport.taskConfig, apiKey: apiKey
      )
    else {
      throw AIOutboundPayloadConfirmationError.drifted
    }
  }

  func modelBudgetMatchesCredential(
    _ budget: AIModelBudgetSnapshot,
    connectionID: UUID?,
    config: AIProviderConfig,
    apiKey: String?
  ) -> Bool {
    guard !budget.matches(config: config, apiKey: apiKey) else { return true }
    if let connectionID, aiModelBudgetSnapshots[connectionID]?.budget == budget {
      aiModelBudgetSnapshots.removeValue(forKey: connectionID)
    }
    return false
  }
}
