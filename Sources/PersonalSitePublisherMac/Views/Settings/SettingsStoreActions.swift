import PublishingWorkbenchCore

@MainActor
struct SettingsStoreActions {
  let store: WorkbenchStore

  func checkRepositoryTokenAccess() async {
    await store.checkRepositoryTokenAccess()
  }

  func updatePrivacySettings(_ settings: PrivacyProtectionSettings) {
    store.updatePrivacySettings(settings)
  }

}

extension SettingsView {
  var tabsNeedingAttention: Set<SettingsTab> {
    Set(SettingsTab.visibleTabs.filter(tabNeedsAttention))
  }

  func tabNeedsAttention(_ tab: SettingsTab) -> Bool {
    switch tab {
    case .token:
      let profile = store.activeProfile
      let isRepoReady = profile.localRepositoryRootURL != nil
      let isRulesReady =
        !profile.markdownPathPattern.trimmedForPublishing.isEmpty
        && !profile.imagePathPattern.trimmedForPublishing.isEmpty
        && !profile.publicImagePathPattern.trimmedForPublishing.isEmpty
        && !profile.dateFormat.trimmedForPublishing.isEmpty
      let accessState = store.repositoryTokenAvailability.accessState
      let hasRemoteTarget =
        !store.activeProfile.repoOwner.trimmedForPublishing.isEmpty
        && !store.activeProfile.repoName.trimmedForPublishing.isEmpty
      return !isRepoReady || !isRulesReady
        || accessState == .accessFailed || (hasRemoteTarget && accessState != .available)
    case .ai:
      let config = store.aiProviderConfig(for: store.activeProfile)
      // Retired profiles cannot become ready through the API settings route.
      // the sidebar cannot safely infer a live account from Keychain state.
      guard !config.isRetiredAccountConnection else { return false }
      let missingConnectionValue =
        config.normalizedBaseURL.isEmpty || config.normalizedModel.isEmpty
      let missingAPIKey = Self.shouldOpenAIKeyConnection(
        for: config,
        tokenAvailability: store.ai.tokenAvailability
      )
      return missingConnectionValue || missingAPIKey
    default:
      return false
    }
  }
}
