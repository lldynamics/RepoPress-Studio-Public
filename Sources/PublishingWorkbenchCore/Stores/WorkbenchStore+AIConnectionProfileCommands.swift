import Foundation

extension WorkbenchStore {
  public func aiConnectionProfile(for id: UUID) -> AIConnectionProfile? {
    aiConnectionProfiles.first { $0.id == id }
  }

  /// Resolves the reusable connection selected by a site, falling back to the
  /// legacy inline config while an older snapshot is being migrated.
  public func aiConnectionProfile(for siteProfile: SiteProfile) -> AIConnectionProfile {
    if let connectionID = siteProfile.aiConnectionProfileID,
      let connection = aiConnectionProfiles.first(where: { $0.id == connectionID })
    {
      return connection
    }
    return AIConnectionProfile(
      id: siteProfile.aiConnectionProfileID ?? UUID(),
      name: siteProfile.aiProviderConfig.normalizedDisplayName,
      config: siteProfile.aiProviderConfig
    )
  }

  public func aiProviderConfig(for siteProfile: SiteProfile) -> AIProviderConfig {
    aiConnectionProfile(for: siteProfile).config
  }

  public var activeAIConnectionProfile: AIConnectionProfile {
    aiConnectionProfile(for: activeProfile)
  }

  @discardableResult
  public func createAIConnectionProfile(
    named name: String,
    preset: AIProviderPreset
  ) -> AIConnectionProfile? {
    guard preset != .codexAppServer else {
      setAIActionMessage(AIChatCompletionClientError.retiredAccountConnection.localizedDescription)
      return nil
    }
    let profile = AIConnectionProfile.template(named: name, preset: preset)
    aiConnectionProfiles.append(profile)
    aiCredentialStore.initializeStorageModes(forConnectionProfileIDs: [profile.id])
    aiCredentialStore.bindEndpoint(
      profile.config.dataSharingConsentIdentifier,
      forConnectionProfileID: profile.id
    )
    save()
    return profile
  }

  /// Copies a shared connection without changing any site's selection or reading credentials.
  @discardableResult
  public func duplicateAIConnectionProfile(_ connectionID: UUID) -> AIConnectionProfile? {
    guard let original = aiConnectionProfile(for: connectionID),
      !original.config.isRetiredAccountConnection,
      aiConnectionProfiles.count < 64
    else { return nil }
    var config = original.config
    config.capabilityProbeEvidence = nil
    let copy = AIConnectionProfile(
      name: CoreL10n.format("%@ 副本", original.name),
      config: config,
      allowsLegacyCredentialFallback: false
    )
    aiConnectionProfiles.append(copy)
    aiCredentialStore.setStorageMode(
      aiCredentialStore.storageMode(forConnectionProfileID: original.id),
      forConnectionProfileID: copy.id
    )
    save()
    return copy
  }

  /// Copies only settings and atomically binds the current site to the new
  /// profile. Existing shared or legacy credentials are never read or changed.
  @discardableResult
  public func duplicateAIConnectionProfileForActiveSite(_ connectionID: UUID)
    -> AIConnectionProfile?
  {
    guard activeProfile.aiConnectionProfileID == connectionID,
      let original = aiConnectionProfile(for: connectionID),
      !original.config.isRetiredAccountConnection
    else {
      setAIActionMessage(CoreL10n.text("当前站点的 AI 连接已变化，请重新选择后再复制。"))
      return nil
    }
    guard aiConnectionProfiles.count < 64 else {
      setAIActionMessage(CoreL10n.text("AI 连接档案已达上限，请先删除未使用的档案。"))
      return nil
    }
    var config = original.config
    config.capabilityProbeEvidence = nil
    let copy = AIConnectionProfile(
      name: CoreL10n.format("%@ · %@", original.name, activeProfile.name),
      config: config,
      allowsLegacyCredentialFallback: false
    )
    let previousConnections = aiConnectionProfiles
    aiConnectionProfiles.append(copy)
    var site = activeProfile
    site.aiConnectionProfileID = copy.id
    site.aiProviderConfig = copy.config
    guard commitActiveProfileSynchronously(site) else {
      aiConnectionProfiles = previousConnections
      setAIActionMessage(CoreL10n.text("AI 连接副本未能保存，当前站点仍使用原连接。"))
      return nil
    }
    aiCredentialStore.setStorageMode(
      aiCredentialStore.storageMode(forConnectionProfileID: original.id),
      forConnectionProfileID: copy.id
    )
    aiStore.cancelNonStreamingAuthorization(profileID: site.id)
    aiStore.refreshAIKeyAvailability(forConnectionProfileID: copy.id)
    setAIActionMessage(
      copy.config.requiresAPIKey
        ? CoreL10n.text("已为当前站点复制配置，请为副本单独保存 API Key。")
        : CoreL10n.text("已为当前站点复制配置，其他站点仍使用原连接。")
    )
    return copy
  }

  @discardableResult
  public func reconfigureAIConnectionProfile(
    _ connectionID: UUID,
    expectedConfig: AIProviderConfig,
    proposedConfig: AIProviderConfig,
    expectedReferencingSites: [UUID: String]
  ) -> Bool {
    guard var connection = aiConnectionProfile(for: connectionID),
      connection.config == expectedConfig,
      Dictionary(
        uniqueKeysWithValues: profiles.filter { $0.aiConnectionProfileID == connectionID }
          .map { ($0.id, $0.name) }
      ) == expectedReferencingSites
    else {
      setAIActionMessage(CoreL10n.text("AI 连接或使用它的站点已变化，本次配置未更改，请重新检查后再应用。"))
      return false
    }
    connection.config = proposedConfig
    return updateAIConnectionProfile(connection)
  }

  @discardableResult
  public func updateAIConnectionProfile(_ connection: AIConnectionProfile) -> Bool {
    guard let index = aiConnectionProfiles.firstIndex(where: { $0.id == connection.id }) else {
      return false
    }
    guard !aiConnectionProfiles[index].config.isRetiredAccountConnection,
      !connection.config.isRetiredAccountConnection
    else {
      setAIActionMessage(AIChatCompletionClientError.retiredAccountConnection.localizedDescription)
      return false
    }
    var normalized = connection
    normalized.allowsLegacyCredentialFallback =
      aiConnectionProfiles[index].allowsLegacyCredentialFallback
    normalized.name =
      normalized.name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      ?? normalized.config.normalizedDisplayName
    if AIProviderCapabilityCacheKey(config: aiConnectionProfiles[index].config)
      != AIProviderCapabilityCacheKey(config: normalized.config)
    {
      // The cache key is intentionally endpoint/model/preset bound. Remove
      // old persisted evidence as well, so the UI cannot display an old probe
      // while the new connection is waiting for fresh evidence.
      normalized.config.capabilityProbeEvidence = nil
    }
    guard
      invalidateAIConnectionProfileCredentialsIfNeeded(
        from: aiConnectionProfiles[index].config,
        to: normalized.config,
        connectionProfileID: normalized.id
      )
    else { return false }
    if aiConnectionProfiles[index].config != normalized.config {
      aiStore.cancelStreamingAuthorization(connectionID: normalized.id)
      aiStore.cancelNonStreamingAuthorization(connectionID: normalized.id)
    }
    aiConnectionProfiles[index] = normalized

    var updatedSites = profiles
    for siteIndex in updatedSites.indices
    where updatedSites[siteIndex].aiConnectionProfileID == normalized.id {
      // Keep the old inline field synchronized for compatibility with older
      // exports and code paths that do not have a WorkbenchStore resolver.
      updatedSites[siteIndex].aiProviderConfig = normalized.config
    }
    setProfiles(updatedSites)
    save()
    aiStore.refreshAIKeyAvailability(forConnectionProfileID: normalized.id)
    return true
  }

  @discardableResult
  public func selectAIConnectionProfile(
    _ connectionID: UUID, forProfileID profileID: UUID? = nil
  ) -> Bool {
    guard
      let profileIndex = profiles.firstIndex(where: { $0.id == (profileID ?? activeProfileID) }),
      let connection = aiConnectionProfiles.first(where: { $0.id == connectionID })
    else {
      return false
    }
    let previousProfile = profiles[profileIndex]
    let previousConnection = aiConnectionProfile(for: previousProfile)
    guard previousProfile.aiConnectionProfileID != connectionID else { return true }
    guard !connection.config.isRetiredAccountConnection else {
      setAIActionMessage(AIChatCompletionClientError.retiredAccountConnection.localizedDescription)
      return false
    }
    if !previousConnection.config.isRetiredAccountConnection,
      previousConnection.canUseLegacyCredentials,
      previousProfile.aiProviderConfig.chatCompletionsURL != nil
    {
      defer {
        aiStore.invalidateChatCredentialAvailability(forConnectionProfileID: previousConnection.id)
      }
      do {
        try aiCredentialStore.deleteLegacyTokenIfKeychainIsSelected(
          for: previousProfile, connectionProfileID: previousConnection.id
        )
      } catch KeychainTokenStoreError.invalidCredentialOrigin(_) {
        // No origin-bound legacy credential can exist for an address that the
        // Keychain store would never have accepted.
      } catch {
        setAIActionMessage(
          CoreL10n.format(
            "AI 连接未切换：旧版 API Key 清理失败。%@",
            error.localizedDescription
          ))
        return false
      }
    }
    var updatedProfile = previousProfile
    updatedProfile.aiConnectionProfileID = connection.id
    updatedProfile.aiProviderConfig = connection.config
    aiStore.cancelNonStreamingAuthorization(profileID: previousProfile.id)
    aiStore.cancelArticleStreamingAuthorization(profileID: previousProfile.id)
    var updatedProfiles = profiles
    updatedProfiles[profileIndex] = updatedProfile
    setProfiles(updatedProfiles)
    save()
    if previousProfile.id == activeProfileID {
      aiStore.refreshAIKeyAvailability(forConnectionProfileID: connection.id)
    }
    return true
  }

  @discardableResult
  public func deleteAIConnectionProfile(_ connectionID: UUID) -> Bool {
    guard aiConnectionProfile(for: connectionID)?.config.isRetiredAccountConnection != true else {
      setAIActionMessage(AIChatCompletionClientError.retiredAccountConnection.localizedDescription)
      return false
    }
    guard canDeleteAIConnectionProfile(connectionID) else {
      if aiConversations.contains(where: {
        $0.scope == .general && $0.connectionProfileID == connectionID
      }) {
        setAIActionMessage(
          CoreL10n.text("AI 连接仍被通用对话绑定，请先为这些对话重新绑定后再删除。")
        )
      }
      return false
    }

    defer { aiStore.invalidateChatCredentialAvailability(forConnectionProfileID: connectionID) }
    aiStore.aiModelBudgetSnapshots.removeValue(forKey: connectionID)
    do {
      try aiCredentialStore.deleteToken(forConnectionProfileID: connectionID)
    } catch {
      var message = CoreL10n.format(
        "AI 连接未删除：当前保存位置中的 API Key 删除失败。%@",
        error.localizedDescription
      )
      if let keychainError = error as? KeychainTokenStoreError,
        let recoveryHint = keychainError.recoveryHint
      {
        message += " " + recoveryHint
      }
      setAIActionMessage(message)
      return false
    }

    aiConnectionProfiles.removeAll { $0.id == connectionID }
    aiCredentialStore.removeStorageMode(forConnectionProfileID: connectionID)
    aiStore.cancelNonStreamingAuthorization(connectionID: connectionID)
    save()
    setAIActionMessage(CoreL10n.text("AI 连接及其 API Key 已删除。"))
    return true
  }

  public func canDeleteAIConnectionProfile(_ connectionID: UUID) -> Bool {
    aiConnectionProfile(for: connectionID)?.config.isRetiredAccountConnection == false
      && aiConnectionProfiles.count > 1
      && !profiles.contains(where: { $0.aiConnectionProfileID == connectionID })
      && !aiConversations.contains {
        $0.scope == .general && $0.connectionProfileID == connectionID
      }
  }

  /// API credentials are bound to a provider and destination. Model-only
  /// changes keep the same boundary, while a preset, scheme, host, port or path
  /// change must remove the old credential before the new config is committed.
  @discardableResult
  func invalidateAIConnectionProfileCredentialsIfNeeded(
    from previousConfig: AIProviderConfig,
    to updatedConfig: AIProviderConfig,
    connectionProfileID: UUID
  ) -> Bool {
    guard !previousConfig.isRetiredAccountConnection,
      !updatedConfig.isRetiredAccountConnection
    else {
      setAIActionMessage(AIChatCompletionClientError.retiredAccountConnection.localizedDescription)
      return false
    }
    guard
      previousConfig.dataSharingConsentIdentifier
        != updatedConfig.dataSharingConsentIdentifier
    else {
      aiStore.invalidateModelBudgetForConfig(updatedConfig, connectionID: connectionProfileID)
      return true
    }

    aiStore.aiModelBudgetSnapshots.removeValue(forKey: connectionProfileID)
    let isActiveConnection = activeAIConnectionProfile.id == connectionProfileID
    defer {
      aiStore.invalidateChatCredentialAvailability(forConnectionProfileID: connectionProfileID)
    }
    do {
      let legacyProfiles =
        aiConnectionProfile(for: connectionProfileID)?.canUseLegacyCredentials == false
        ? []
        : profiles.filter {
          $0.aiConnectionProfileID == connectionProfileID
            && $0.aiProviderConfig.chatCompletionsURL != nil
        }
      try aiCredentialStore.invalidateTokenAcrossStorageModes(
        forConnectionProfileID: connectionProfileID,
        legacyProfiles: legacyProfiles
      )
      aiCredentialStore.bindEndpoint(
        updatedConfig.dataSharingConsentIdentifier,
        forConnectionProfileID: connectionProfileID
      )
      if isActiveConnection {
        aiStore.refreshAIKeyAvailability(for: activeProfile)
        setAIActionMessage(CoreL10n.text("服务商或 API 地址已更改，旧 API Key 已移除，请重新保存。"))
        setAIChatMessage(CoreL10n.text("服务商或 API 地址已更改，请重新保存 API Key 后再发送消息。"))
      }
      return true
    } catch {
      if isActiveConnection {
        setAITokenAvailability(KeychainTokenAvailability(accessFailure: error))
      }
      setAIActionMessage(
        CoreL10n.format(
          "API 地址未更改：当前保存位置中的旧 API Key 删除失败。%@",
          error.localizedDescription
        ))
      setAIChatMessage(CoreL10n.text("为防止旧 API Key 发送到新地址，本次 AI 连接修改已取消。"))
      return false
    }
  }
}
