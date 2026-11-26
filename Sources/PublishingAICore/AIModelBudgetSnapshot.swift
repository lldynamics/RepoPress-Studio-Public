import CryptoKit
import Foundation
import PublishingCoreSupport

/// An immutable set of provider-advertised limits from a completed catalog request.
public struct AIModelBudgetSnapshot: Hashable, Sendable {
  public let expiresAt: Date
  private let identity: AIModelCatalogIdentity
  private let limitsByModel: [Data: AIModelTokenLimits]

  init(models: [AIModelDescriptor], identity: AIModelCatalogIdentity, expiresAt: Date) {
    self.identity = identity
    self.expiresAt = expiresAt
    limitsByModel = models.reduce(into: [:]) { limits, model in
      guard let id = model.id.nilIfEmpty, let modelLimits = AIModelTokenLimits(descriptor: model)
      else { return }
      limits[Data(id.utf8)] = modelLimits
    }
  }

  public func limits(for model: String) -> AIModelTokenLimits? {
    limitsByModel[Data(model.trimmedForPublishing.utf8)]
  }

  /// A prepared request keeps its original limits even after the catalog expires.
  public func matches(config: AIProviderConfig, apiKey: String?) -> Bool {
    identity == AIModelCatalogIdentity(config: config, apiKey: apiKey)
  }

  public func isCurrent(for config: AIProviderConfig, now: Date = Date()) -> Bool {
    now < expiresAt && matchesConfiguration(config)
  }

  func matchesConfiguration(_ config: AIProviderConfig) -> Bool {
    identity.scope == AIModelCatalogIdentity.Scope(config: config)
  }
}

struct AIModelCatalogIdentity: Hashable, Sendable {
  struct Scope: Hashable, Sendable {
    let preset: AIProviderPreset
    let endpoint: String
    let consentIdentifier: String
    let proxyURL: String?
    let requiresAPIKey: Bool

    init(config: AIProviderConfig) {
      preset = config.preset
      endpoint = config.normalizedBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      consentIdentifier = config.dataSharingConsentIdentifier
      proxyURL = config.resolvedAdvancedSettings.normalizedProxyURL
      requiresAPIKey = config.requiresAPIKey
    }
  }

  private static let credentialDigestKey = SymmetricKey(size: .bits256)

  let scope: Scope
  private let credentialDigest: Data?

  init(config: AIProviderConfig, apiKey: String?) {
    scope = Scope(config: config)
    credentialDigest = apiKey?.nilIfEmpty.map {
      Data(HMAC<SHA256>.authenticationCode(for: Data($0.utf8), using: Self.credentialDigestKey))
    }
  }
}
