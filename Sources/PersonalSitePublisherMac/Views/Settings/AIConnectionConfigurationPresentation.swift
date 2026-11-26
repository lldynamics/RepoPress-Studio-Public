import Foundation
import PublishingAICore
import PublishingCoreSupport

enum AIConnectionConfigurationState: Equatable {
  case configured
  case missingEndpoint
  case invalidEndpoint
  case missingModel
  case missingCredential
  case credentialStatusUnknown
  case credentialAccessFailed
  case retired

  var isConfigured: Bool { self == .configured }

  var title: String {
    switch self {
    case .configured: String(localized: "配置完整")
    case .missingEndpoint: String(localized: "待填写服务地址")
    case .invalidEndpoint: String(localized: "服务地址需检查")
    case .missingModel: String(localized: "待选择模型")
    case .missingCredential: String(localized: "待填写 API Key")
    case .credentialStatusUnknown: String(localized: "凭据状态待检查")
    case .credentialAccessFailed: String(localized: "凭据暂不可访问")
    case .retired: String(localized: "连接方式已停用")
    }
  }
}

/// Configuration completeness is not a network test or permission to send data.
/// Authorization and transient connection-test errors never erase a saved configuration.
enum AIConnectionConfigurationPresentation {
  static func state(
    for config: AIProviderConfig, availability: KeychainTokenAvailability?
  ) -> AIConnectionConfigurationState {
    if config.isRetiredAccountConnection { return .retired }
    if config.normalizedBaseURL.isEmpty { return .missingEndpoint }
    if !AIConnectionEndpointValidation.validate(config: config).isUsable {
      return .invalidEndpoint
    }
    if config.requiresAPIKey {
      guard let availability else { return .credentialStatusUnknown }
      if availability.accessFailureMessage != nil { return .credentialAccessFailed }
      if !availability.hasToken { return .missingCredential }
    }
    if config.normalizedModel.isEmpty { return .missingModel }
    return .configured
  }

  static func states(
    for profiles: [AIConnectionProfile],
    credentialAvailability: (UUID) -> KeychainTokenAvailability
  ) -> [UUID: AIConnectionConfigurationState] {
    Dictionary(
      uniqueKeysWithValues: profiles.map { profile in
        let needsStatus =
          profile.config.requiresAPIKey
          && AIConnectionEndpointValidation.validate(config: profile.config).isUsable
        return (
          profile.id,
          state(
            for: profile.config,
            availability: needsStatus ? credentialAvailability(profile.id) : nil)
        )
      })
  }
}
