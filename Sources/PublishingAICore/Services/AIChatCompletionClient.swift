import Foundation
import PublishingCoreSupport
import os

private final class AIChatTransportCache: Sendable {
  private struct Entry: Sendable {
    let transport: AIChatTransport
    var lastAccess: UInt64
  }

  private struct State: Sendable {
    var entries: [String: Entry] = [:]
    var accessCounter: UInt64 = 0
  }

  private static let maximumEntryCount = 8

  private let state = OSAllocatedUnfairLock(initialState: State())

  func transport(
    proxyURL: String?,
    firstByteTimeout: TimeInterval,
    resourceTimeout: TimeInterval
  ) throws -> AIChatTransport {
    let normalizedProxy: CredentialSafeProxyConfiguration?
    let validatedProxyURL: String?
    if let proxyURL {
      let trimmed = proxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
      validatedProxyURL = trimmed.nilIfEmpty
      normalizedProxy =
        trimmed.isEmpty
        ? nil
        : try CredentialSafeURLSession.validatedProxyConfiguration(trimmed)
    } else {
      validatedProxyURL = nil
      normalizedProxy = nil
    }
    let proxyKey =
      normalizedProxy.map {
        "\($0.scheme)://\($0.host):\($0.port)"
      } ?? "direct"
    let key = "\(proxyKey)|first:\(firstByteTimeout)|resource:\(resourceTimeout)"

    return try state.withLock { state in
      state.accessCounter &+= 1
      if var entry = state.entries[key] {
        entry.lastAccess = state.accessCounter
        state.entries[key] = entry
        return entry.transport
      }

      let transport = try URLSessionAIChatTransport.makeValidated(
        firstByteTimeout: firstByteTimeout,
        resourceTimeout: resourceTimeout,
        proxyURL: validatedProxyURL
      )
      if state.entries.count >= Self.maximumEntryCount,
        let oldestKey = state.entries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key
      {
        state.entries.removeValue(forKey: oldestKey)
      }
      state.entries[key] = Entry(transport: transport, lastAccess: state.accessCounter)
      return transport
    }
  }
}

public struct AIChatCompletionClient: Sendable {
  static let maximumSSEEventByteCount = 2 * 1_024 * 1_024

  let transport: AIChatTransport?
  let encoder: SerializedJSONEncoder
  let decoder: SerializedJSONDecoder
  let modelDiscoveryService: AIModelDiscoveryService
  var networkRecoveryPolicy: AIChatNetworkRecoveryPolicy
  private let transportCache: AIChatTransportCache
  var nonStreamingRequestAuthorization: (@Sendable () async throws -> Void)?
  package var streamingRequestCancellation: AIChatStreamingRequestCancellation?
  var streamingRequestAuthorization: (@Sendable () async throws -> Void)?
  package var requestValidationDate: @Sendable () -> Date = { Date() }

  /// Revalidates live host authorization at every streaming send, including
  /// continuation requests. The original prepared request only seals a snapshot.
  package func authorizingStreamingRequests(
    _ authorization: @escaping @Sendable () async throws -> Void
  ) -> AIChatCompletionClient {
    var copy = self
    let previous = streamingRequestAuthorization
    copy.streamingRequestAuthorization = {
      try await previous?()
      try await authorization()
    }
    return copy
  }

  /// Request-scoped authorization is repeated at each actual non-streaming
  /// transport attempt, including retries.
  package func authorizingNonStreamingRequests(
    _ authorization: @escaping @Sendable () async throws -> Void
  ) -> AIChatCompletionClient {
    var copy = self
    let previous = nonStreamingRequestAuthorization
    copy.nonStreamingRequestAuthorization = {
      try await previous?()
      try await authorization()
    }
    return copy
  }

  func authorizeStreamingTransmission() async throws {
    do {
      try await streamingRequestAuthorization?()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // A revoked or changed host context is terminal, never a network retry.
      throw AIChatCompletionClientError.requestAuthorizationChanged
    }
    try Task.checkCancellation()
  }

  public init(
    transport: AIChatTransport? = nil,
    encoder: JSONEncoder = JSONEncoder(),
    decoder: JSONDecoder = JSONDecoder(),
    networkRecoveryPolicy: AIChatNetworkRecoveryPolicy = .default,
    modelDiscoveryService: AIModelDiscoveryService = AIModelDiscoveryService()
  ) {
    // Do not allocate an idle URLSession here. A default transport is created
    // only for a request, after its profile proxy has been strictly validated.
    self.transport = transport
    encoder.outputFormatting.insert(.sortedKeys)
    self.encoder = SerializedJSONEncoder(encoder)
    self.decoder = SerializedJSONDecoder(decoder)
    self.modelDiscoveryService = modelDiscoveryService
    self.networkRecoveryPolicy = networkRecoveryPolicy
    self.transportCache = AIChatTransportCache()
  }

  public func stream(
    request completionRequest: AIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?,
    purpose: AIProviderRequestPurpose = .interactiveChat
  ) async throws -> AsyncThrowingStream<AIChatStreamUpdate, Error> {
    // Reject an insecure credential URL before checking streaming capabilities.
    _ = try validatedRequestURL(config: config, apiKey: apiKey)
    let modelBudget = await modelDiscoveryService.cachedBudgetSnapshot(for: config, apiKey: apiKey)
    let prepared = try prepareRequest(
      completionRequest,
      config: config,
      purpose: purpose,
      mode: .streaming,
      modelBudget: modelBudget
    )
    return try await streamPrepared(prepared, config: config, apiKey: apiKey)
  }

  /// Keep pre-content retry policy while preventing checkpoint continuation.
  package func disablingPartialTextRecovery() -> AIChatCompletionClient {
    var copy = self
    copy.networkRecoveryPolicy.partialTextRecovery = .disabled
    return copy
  }

  /// A session with its own explicit request budget must never replay a transmission.
  package func disablingAutomaticRecovery() -> AIChatCompletionClient {
    var copy = disablingPartialTextRecovery()
    copy.networkRecoveryPolicy.maximumAutomaticRetryCount = 0
    copy.networkRecoveryPolicy.automaticReplay = .never
    copy.networkRecoveryPolicy.nonInteractiveAutomaticReplay = .never
    return copy
  }

  /// Returns the caller-provided transport unchanged, or creates one bound to
  /// the selected profile's proxy. Keeping the factory at the request boundary
  /// prevents a client shared by multiple profiles from accidentally reusing a
  /// session configured for another profile. A malformed proxy fails before a
  /// request can fall back to a direct connection.
  func transport(for config: AIProviderConfig) throws -> AIChatTransport {
    if let transport {
      return transport
    }
    // A local connection must not relay article text through a proxy left on
    // a formerly remote profile or added later in advanced settings.
    if config.isLocalEndpoint,
      config.resolvedAdvancedSettings.normalizedProxyURL != nil
    {
      throw AIChatCompletionClientError.invalidProxyURL
    }
    do {
      return try transportCache.transport(
        proxyURL: config.resolvedAdvancedSettings.proxyURL,
        firstByteTimeout: networkRecoveryPolicy.firstByteTimeout,
        resourceTimeout: networkRecoveryPolicy.resourceTimeout
      )
    } catch {
      throw AIChatCompletionClientError.invalidProxyURL
    }
  }

  func shouldAutomaticallyRetry(
    _ error: AIChatCompletionClientError,
    completedRetryCount: Int
  ) -> Bool {
    guard completedRetryCount < networkRecoveryPolicy.maximumAutomaticRetryCount,
      error.isAutomaticallyRetryable, !error.hasUnusableRetryAfter
    else {
      return false
    }
    if let retryAfter = error.retryAfterSeconds {
      return retryAfter <= networkRecoveryPolicy.maximumAutomaticRetryAfterDelay
    }
    return true
  }

  func automaticRetryDelay(
    for error: AIChatCompletionClientError,
    completedRetryCount: Int
  ) -> TimeInterval {
    if let retryAfter = error.retryAfterSeconds {
      return retryAfter
    }
    return networkRecoveryPolicy.automaticRetryBaseDelay
      * pow(2, Double(completedRetryCount))
  }
}
