import PublishingAICore
import PublishingCoreSupport

extension SettingsView {
  static func settingsDestination(
    for healthDestination: SettingsConfigurationHealthDestination
  ) -> SettingsDestination {
    switch healthDestination {
    case .repository:
      return .token(.repository)
    case .defaultRules:
      return .rules(.paths)
    case .repositoryToken:
      return .token(.repository)
    case .aiKey:
      return .ai(.connection)
    }
  }

  static func shouldOpenAIKeyConnection(
    for config: AIProviderConfig,
    tokenAvailability: KeychainTokenAvailability
  ) -> Bool {
    !config.isRetiredAccountConnection
      && config.requiresAPIKey
      && !tokenAvailability.hasToken
  }
}
