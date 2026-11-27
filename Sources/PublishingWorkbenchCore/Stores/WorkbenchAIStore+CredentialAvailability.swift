import Foundation
import PublishingAICore

struct AIChatCredentialAvailabilityKey: Hashable {
  let connectionID: UUID
  let legacySiteID: UUID?
}

struct AIChatCredentialAvailability {
  let config: AIProviderConfig
  let legacyConfig: AIProviderConfig?
  let availability: KeychainTokenAvailability
}

extension WorkbenchAIStore {
  func readAIKeyAvailability(
    for connection: AIConnectionProfile, legacyProfile: SiteProfile?
  ) -> KeychainTokenAvailability {
    let config = connection.config
    guard !config.isRetiredAccountConnection, config.requiresAPIKey,
      !config.normalizedBaseURL.isEmpty
    else { return KeychainTokenAvailability(hasToken: false) }

    do {
      return try aiCredentialStore.availability(
        forConnectionProfileID: connection.id,
        legacyProfile: legacyProfile,
        endpointIdentifier: config.dataSharingConsentIdentifier
      )
    } catch {
      return KeychainTokenAvailability(accessFailure: error)
    }
  }

  func chatKeyAvailability(forConnectionProfileID id: UUID) -> KeychainTokenAvailability {
    guard let connection = store.aiConnectionProfile(for: id) else {
      return KeychainTokenAvailability(hasToken: false)
    }
    return cachedChatKeyAvailability(for: connection, legacyProfile: nil)
  }

  func chatKeyAvailability(for draft: ArticleDraft) -> KeychainTokenAvailability {
    let profile = store.profile(for: draft)
    guard let id = profile.aiConnectionProfileID,
      let connection = store.aiConnectionProfile(for: id)
    else { return KeychainTokenAvailability(hasToken: false) }
    return cachedChatKeyAvailability(
      for: connection, legacyProfile: connection.canUseLegacyCredentials ? profile : nil)
  }

  private func cachedChatKeyAvailability(
    for connection: AIConnectionProfile, legacyProfile: SiteProfile?
  ) -> KeychainTokenAvailability {
    let key = AIChatCredentialAvailabilityKey(
      connectionID: connection.id, legacySiteID: legacyProfile?.id)
    let legacyConfig = legacyProfile?.aiProviderConfig
    if let cached = chatCredentialAvailabilityCache[key], cached.config == connection.config,
      cached.legacyConfig == legacyConfig
    {
      return cached.availability
    }
    let availability = readAIKeyAvailability(for: connection, legacyProfile: legacyProfile)
    chatCredentialAvailabilityCache[key] = AIChatCredentialAvailability(
      config: connection.config, legacyConfig: legacyConfig, availability: availability)
    return availability
  }

  func invalidateChatCredentialAvailability(forConnectionProfileID id: UUID? = nil) {
    if let id {
      chatCredentialAvailabilityCache = chatCredentialAvailabilityCache.filter {
        $0.key.connectionID != id
      }
    } else {
      chatCredentialAvailabilityCache.removeAll()
    }
    aiCredentialAvailabilityRevision &+= 1
  }
}

extension WorkbenchAIFeatureFacade {
  public func refreshKeyAvailability(forConnectionProfileID id: UUID) {
    store.aiStore.refreshAIKeyAvailability(forConnectionProfileID: id)
  }
}
