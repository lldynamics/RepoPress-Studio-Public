import CryptoKit
import Foundation
import PublishingCoreSupport

public struct AIProviderConfig: Codable, Hashable, Sendable {
  public var preset: AIProviderPreset
  public var baseURL: String
  public var model: String
  public var requiresAPIKey: Bool
  public var advancedSettings: AIProviderAdvancedSettings?
  /// Endpoint/model-bound probe evidence. This contains no credential or
  /// response body and is ignored whenever its cache key no longer matches
  /// this config.
  public var capabilityProbeEvidence:
    [AIProviderCapabilityProbeKind: AIProviderCapabilityProbeEvidence]?

  public init(
    preset: AIProviderPreset = .custom,
    baseURL: String = "",
    model: String = "",
    requiresAPIKey: Bool = true,
    advancedSettings: AIProviderAdvancedSettings? = nil,
    capabilityProbeEvidence: [AIProviderCapabilityProbeKind: AIProviderCapabilityProbeEvidence]? =
      nil
  ) {
    self.preset = preset
    self.baseURL = baseURL
    self.model = model
    self.requiresAPIKey = requiresAPIKey
    self.advancedSettings = advancedSettings
    self.capabilityProbeEvidence = capabilityProbeEvidence
  }

  public var resolvedAdvancedSettings: AIProviderAdvancedSettings {
    advancedSettings ?? AIProviderAdvancedSettings()
  }

  /// Applies a discovery result without carrying a remote profile's proxy or
  /// future fallback destination into a connection presented as local.
  public func applyingDetectedLocalEngine(baseURL: String, model: String) -> Self? {
    let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !isRetiredAccountConnection,
      let url = URL(string: baseURL),
      LocalAIEngineDiscoveryService.isStrictLoopbackURL(url),
      !trimmedModel.isEmpty
    else { return nil }

    var updated = self
    updated.preset = .local
    updated.baseURL = baseURL
    updated.model = trimmedModel
    updated.requiresAPIKey = false
    updated.capabilityProbeEvidence = nil
    if var settings = updated.advancedSettings {
      settings.proxyURL = nil
      settings.fallbackProfileID = nil
      updated.advancedSettings = settings
    }
    return updated
  }

  public var normalizedBaseURL: String {
    baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public var normalizedModel: String {
    resolvedOpenAISelection(model.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Stable identity for capability evidence. Only scheme, host, port and
  /// path participate; user info, query, fragment and any secret-like URL
  /// material are intentionally discarded.
  public var capabilityEndpointIdentity: String {
    guard let components = URLComponents(string: normalizedBaseURL),
      let scheme = components.scheme?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
      !scheme.isEmpty,
      !rawHost.isEmpty
    else {
      return normalizedBaseURL.lowercased()
    }

    let host = rawHost.lowercased()
    let renderedHost =
      host.contains(":") && !host.hasPrefix("[")
      ? "[\(host)]"
      : host
    let port =
      components.port
      ?? ((scheme == "https" || scheme == "wss")
        ? 443 : (scheme == "http" || scheme == "ws" ? 80 : nil))
    let portPart = port.map { ":\($0)" } ?? ""
    let path = normalizedCapabilityPath(components.path)
    return "\(scheme)://\(renderedHost)\(portPart)\(path)"
  }

  public var capabilityCacheKey: AIProviderCapabilityCacheKey {
    AIProviderCapabilityCacheKey(config: self)
  }

  public var normalizedDisplayName: String {
    preset.displayName
  }

  public var normalizedRequestModel: String {
    requestModel(resolving: normalizedModel)
  }

  /// Read-only marker for persisted profiles whose account connection is retired.
  public var isRetiredAccountConnection: Bool {
    if preset == .codexAppServer { return true }
    let endpoint = normalizedBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return URL(string: endpoint)?.scheme?.lowercased() == "codex-app-server"
      || endpoint.lowercased() == AIProviderPreset.codexAppServer.defaultBaseURL.lowercased()
  }

  /// Legacy source compatibility marker; this does not enable a transport.
  public var usesCodexAppServer: Bool { preset == .codexAppServer }

  public var dataSharingDestination: String {
    if usesCodexAppServer {
      return CoreL10n.text("Codex / ChatGPT")
    }
    let resolvedBaseURL = normalizedBaseURL
    if resolvedBaseURL.isEmpty {
      return ""
    }
    guard let url = URL(string: resolvedBaseURL),
      let host = url.host?.lowercased()
    else {
      return resolvedBaseURL
    }
    if let port = url.port {
      return "\(host):\(port)"
    }
    return host
  }

  public var isLocalEndpoint: Bool {
    // A retired account profile must never become eligible for local HTTP.
    guard !isRetiredAccountConnection, let rawHost = URL(string: normalizedBaseURL)?.host else {
      return false
    }
    let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
    if host == "localhost" || host == "::1" { return true }
    let octets = host.split(separator: ".", omittingEmptySubsequences: false)
    return octets.count == 4 && octets[0] == "127" && octets.allSatisfy { UInt8($0) != nil }
  }

  public var dataSharingConsentIdentifier: String {
    if usesCodexAppServer {
      return "codexAppServer|chatgpt"
    }
    guard let components = URLComponents(string: normalizedBaseURL),
      let scheme = components.scheme?.lowercased(),
      let host = components.host?.lowercased()
    else {
      return "\(preset.rawValue)|\(normalizedBaseURL.lowercased())"
    }
    let port = components.port.map(String.init) ?? ""
    let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let base = "\(preset.rawValue)|\(scheme)|\(host)|\(port)|\(path)"
    guard let query = components.percentEncodedQuery else { return base }
    let digest = SHA256.hash(data: Data(query.utf8)).map { String(format: "%02x", $0) }.joined()
    return base + "|query-sha256:" + digest
  }

  public var usesDeepSeekAPI: Bool {
    switch preset {
    case .deepSeek:
      return true
    case .codexAppServer, .openAICompatible, .anthropic, .gemini, .siliconFlow, .moonshot, .zhipu,
      .openRouter, .local, .custom:
      let rawBaseURL = normalizedBaseURL.lowercased()
      if let host = URL(string: rawBaseURL)?.host?.lowercased() {
        return host == "api.deepseek.com"
      }
      return rawBaseURL.contains("api.deepseek.com")
    }
  }

  public var usesAnthropicAPI: Bool {
    switch preset {
    case .anthropic:
      return true
    case .codexAppServer, .openAICompatible, .deepSeek, .gemini, .siliconFlow, .moonshot, .zhipu,
      .openRouter, .local, .custom:
      let rawBaseURL = normalizedBaseURL.lowercased()
      if let host = URL(string: rawBaseURL)?.host?.lowercased() {
        return host == "api.anthropic.com"
      }
      return rawBaseURL.contains("api.anthropic.com")
    }
  }

  public var supportsImageInput: Bool {
    capabilitySupport(for: .visionInput) == .supported
  }

  public mutating func applyPresetDefaults() {
    baseURL = preset.defaultBaseURL
    model = preset.defaultModel
    requiresAPIKey = preset != .local && preset != .codexAppServer
  }

  public var chatCompletionsURL: URL? {
    guard !isRetiredAccountConnection else { return nil }
    let trimmed = normalizedBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let baseURL = URL(string: trimmed), baseURL.scheme != nil, baseURL.host != nil else {
      return nil
    }
    guard !requiresAPIKey || baseURL.scheme?.lowercased() == "https" else {
      return nil
    }
    let path = usesAnthropicAPI ? "/messages" : "/chat/completions"
    return URL(string: trimmed + path)
  }

  public func requestModel(resolving candidate: String? = nil) -> String {
    let model = (candidate ?? normalizedModel)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard usesDeepSeekAPI else {
      return resolvedOpenAISelection(model)
    }

    switch model {
    case "deepseek-chat":
      return AIProviderPreset.deepSeek.defaultModel
    case "deepseek-reasoner":
      return AIProviderPreset.deepSeekHighQualityModel
    default:
      return model
    }
  }

  public func chatRequestOptions(
    temperature: Double?,
    purpose: AIProviderRequestPurpose
  ) -> AIProviderChatRequestOptions {
    guard usesDeepSeekAPI else {
      return AIProviderChatRequestOptions(
        temperature: temperature,
        thinking: nil,
        reasoningEffort: nil
      )
    }

    switch purpose {
    case .interactiveChat:
      return AIProviderChatRequestOptions(
        temperature: nil,
        thinking: AIProviderThinkingOption(type: "enabled"),
        reasoningEffort: "high"
      )
    case .utilityTask, .connectionTest, .capabilityProbe:
      return AIProviderChatRequestOptions(
        temperature: nil,
        thinking: AIProviderThinkingOption(type: "disabled"),
        reasoningEffort: nil
      )
    }
  }

  public func capabilityEvidence(
    for capability: AIProviderCapability,
    at date: Date = Date()
  ) -> AIProviderCapabilityProbeEvidence? {
    guard let kind = AIProviderCapabilityProbeKind(capability: capability) else {
      return nil
    }
    return currentCapabilityEvidence(for: kind, at: date)
  }

  public func capabilitySupport(
    for capability: AIProviderCapability,
    at date: Date = Date()
  ) -> AIProviderCapabilitySupport {
    guard !isRetiredAccountConnection else { return .unsupported }
    guard let kind = AIProviderCapabilityProbeKind(capability: capability) else {
      return staticCapabilitySupport(for: capability)
    }
    return capabilitySupport(
      for: kind,
      staticSupport: staticCapabilitySupport(for: capability),
      at: date
    )
  }

  public func capabilitySupport(
    for capability: AIProviderProtocolCapability,
    at date: Date = Date()
  ) -> AIProviderCapabilitySupport {
    guard !isRetiredAccountConnection else { return .unsupported }
    let kind: AIProviderCapabilityProbeKind =
      capability == .toolCalling
      ? .toolCalling
      : .structuredOutput
    return capabilitySupport(
      for: kind,
      staticSupport: staticCapabilitySupport(for: capability),
      at: date
    )
  }

  public func capabilityEvidence(
    for capability: AIProviderProtocolCapability,
    at date: Date = Date()
  ) -> AIProviderCapabilityProbeEvidence? {
    let kind: AIProviderCapabilityProbeKind =
      capability == .toolCalling
      ? .toolCalling
      : .structuredOutput
    return currentCapabilityEvidence(for: kind, at: date)
  }

  public func capabilityEvidenceState(
    for capability: AIProviderCapability,
    at date: Date = Date()
  ) -> AIProviderCapabilityEvidenceState {
    guard let kind = AIProviderCapabilityProbeKind(capability: capability) else {
      return staticCapabilitySupport(for: capability) == .unknown ? .unknown : .staticInference
    }
    return capabilityEvidenceState(
      for: kind, staticSupport: staticCapabilitySupport(for: capability), at: date)
  }

  public func capabilityEvidenceState(
    for capability: AIProviderProtocolCapability,
    at date: Date = Date()
  ) -> AIProviderCapabilityEvidenceState {
    let kind: AIProviderCapabilityProbeKind =
      capability == .toolCalling
      ? .toolCalling
      : .structuredOutput
    return capabilityEvidenceState(
      for: kind,
      staticSupport: staticCapabilitySupport(for: capability),
      at: date
    )
  }

  private func normalizedCapabilityPath(_ value: String) -> String {
    let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return trimmed.isEmpty ? "/" : "/\(trimmed)"
  }

  private func currentCapabilityEvidence(
    for kind: AIProviderCapabilityProbeKind,
    at date: Date
  ) -> AIProviderCapabilityProbeEvidence? {
    guard let evidence = capabilityProbeEvidence?[kind],
      evidence.key == AIProviderCapabilityCacheKey(config: self),
      evidence.key.probeSchemaVersion == AIProviderCapabilityCacheKey.currentProbeSchemaVersion,
      date >= evidence.observedAt,
      date < evidence.expiresAt
    else {
      return nil
    }
    return evidence
  }

  private func capabilityEvidenceState(
    for kind: AIProviderCapabilityProbeKind,
    staticSupport: AIProviderCapabilitySupport,
    at date: Date
  ) -> AIProviderCapabilityEvidenceState {
    guard let evidence = capabilityProbeEvidence?[kind],
      evidence.key == AIProviderCapabilityCacheKey(config: self)
    else {
      return staticSupport == .unknown ? .unknown : .staticInference
    }
    return evidence.isCurrent(at: date) ? .probed : .expired
  }

  private func capabilitySupport(
    for kind: AIProviderCapabilityProbeKind,
    staticSupport: AIProviderCapabilitySupport,
    at date: Date
  ) -> AIProviderCapabilitySupport {
    guard let evidence = capabilityProbeEvidence?[kind] else {
      return staticSupport
    }
    guard evidence.key == AIProviderCapabilityCacheKey(config: self) else {
      // Evidence from a different endpoint/model/schema is not reusable. A
      // trusted preset may still use its static contract; custom endpoints
      // remain unknown through their static support value.
      return staticSupport
    }
    return evidence.isCurrent(at: date) ? evidence.support : .unknown
  }

  private func staticCapabilitySupport(
    for capability: AIProviderCapability
  ) -> AIProviderCapabilitySupport {
    if usesOfficialLuna(normalizedModel) {
      switch capability {
      case .visionInput, .reasoningControl: return .supported
      default: break
      }
    }
    switch capability {
    case .chat, .streamingResponse:
      guard chatCompletionsURL != nil, !normalizedModel.isEmpty else {
        return .unknown
      }
      return preset.capabilitySupport(for: capability)

    case .visionInput:
      if usesDeepSeekAPI {
        return .unsupported
      }
      return preset.capabilitySupport(for: capability)

    case .reasoningControl:
      if usesDeepSeekAPI {
        return .supported
      }
      return preset.capabilitySupport(for: capability)

    case .localService:
      if isLocalEndpoint {
        return .supported
      }
      if hasResolvedRemoteEndpoint {
        return .unsupported
      }
      return preset.capabilitySupport(for: capability)

    case .modelDiscovery:
      if preset == .local {
        if isLocalEndpoint {
          return .supported
        }
        return hasResolvedRemoteEndpoint ? .unsupported : .unknown
      }
      return preset.capabilitySupport(for: capability)
    }
  }

  private func staticCapabilitySupport(
    for capability: AIProviderProtocolCapability
  ) -> AIProviderCapabilitySupport {
    guard chatCompletionsURL != nil, !normalizedModel.isEmpty else {
      return .unknown
    }
    if usesOfficialLuna(normalizedModel) { return .supported }
    guard preset != .custom, preset != .local else {
      return .unknown
    }
    if capability == .toolCalling,
      preset == .deepSeek,
      !hasStaticallyKnownDeepSeekToolCallingModel
    {
      return .unknown
    }
    return preset.capabilitySupport(for: capability)
  }

  private var hasResolvedRemoteEndpoint: Bool {
    guard let host = URL(string: normalizedBaseURL)?.host, !host.isEmpty else {
      return false
    }
    return !isLocalEndpoint
  }

  private var hasStaticallyKnownDeepSeekToolCallingModel: Bool {
    [
      AIProviderPreset.deepSeek.defaultModel,
      AIProviderPreset.deepSeekHighQualityModel,
      "deepseek-chat",
      "deepseek-reasoner",
    ].contains(normalizedModel)
  }
}
