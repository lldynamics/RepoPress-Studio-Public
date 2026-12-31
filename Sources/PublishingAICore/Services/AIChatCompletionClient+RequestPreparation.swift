import CryptoKit
import Foundation
import PublishingCoreSupport

extension AIChatCompletionClient {
  public func complete(
    request completionRequest: AIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?,
    purpose: AIProviderRequestPurpose = .utilityTask
  ) async throws -> AIChatCompletionResult {
    let modelBudget = await modelDiscoveryService.cachedBudgetSnapshot(for: config, apiKey: apiKey)
    let prepared = try prepareRequest(
      completionRequest,
      config: config,
      purpose: purpose,
      mode: .nonStreaming,
      modelBudget: modelBudget
    )
    return try await completePrepared(
      prepared,
      config: config,
      apiKey: apiKey
    )
  }

  /// Produces the exact normalized request and canonical body that a later
  /// transport call will use. This method never reads credentials or performs
  /// I/O, so privacy preview can inspect it safely.
  public func prepareRequest(
    _ completionRequest: AIChatCompletionRequest,
    config: AIProviderConfig,
    purpose: AIProviderRequestPurpose,
    mode: AIChatTransportMode,
    modelBudget: AIModelBudgetSnapshot? = nil,
    transformMessages: (@Sendable ([AIChatMessage]) throws -> [AIChatMessage])? = nil
  ) throws -> AIPreparedAIChatCompletionRequest {
    let url = try validatedRequestURL(config: config, apiKey: nil)
    if mode == .streaming,
      purpose != .capabilityProbe,
      config.capabilitySupport(for: .streamingResponse) != .supported
    {
      throw AIChatCompletionClientError.streamingUnsupported
    }
    let matchingModelBudget = modelBudget.flatMap {
      $0.matchesConfiguration(config) ? $0 : nil
    }
    let modelLimits = matchingModelBudget?.limits(
      for: config.requestModel(resolving: completionRequest.model)
    )
    var normalized = try normalizedRequest(
      completionRequest,
      config: config,
      purpose: purpose,
      modelLimits: modelLimits,
      transformMessages: transformMessages
    )
    switch mode {
    case .nonStreaming:
      normalized.stream = nil
      normalized.streamOptions = nil
    case .streaming:
      normalized.stream = true
      normalized.streamOptions = AIChatStreamOptions(includeUsage: true)
    }
    return AIPreparedAIChatCompletionRequest(
      normalizedRequest: normalized,
      endpointIdentity: config.capabilityEndpointIdentity,
      endpointURL: url,
      encodedBody: try canonicalEncodedBody(for: normalized, config: config),
      mode: mode,
      purpose: purpose,
      capabilitySupportSnapshot: capabilitySupportSnapshot(for: config),
      capabilityEvidenceSnapshot: config.capabilityProbeEvidence ?? [:],
      configurationFingerprint: try configurationFingerprint(for: config),
      modelBudget: modelLimits == nil ? nil : matchingModelBudget
    )
  }

  public func completePrepared(
    _ prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIChatCompletionResult {
    guard !config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    guard prepared.mode == .nonStreaming else {
      throw AIChatCompletionClientError.preparedRequestModeMismatch
    }
    try validatePrepared(prepared, against: config, apiKey: apiKey)
    try prepared.consume()
    return try await sendCompletePrepared(
      prepared: prepared,
      config: config,
      apiKey: apiKey
    )
  }

  func sendCompletePrepared(
    prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIChatCompletionResult {
    try validatePrepared(prepared, against: config, apiKey: apiKey)
    var completedRetryCount = 0
    while true {
      try Task.checkCancellation()
      do {
        return try await sendCompletePreparedAttempt(
          prepared: prepared,
          config: config,
          apiKey: apiKey
        )
      } catch let attemptError as AIChatNonStreamingAttemptError {
        guard case .beforeResponse(let normalizedError) = attemptError,
          !Task.isCancelled,
          allowsNonStreamingAutomaticReplay(for: prepared.purpose),
          shouldAutomaticallyRetry(
            normalizedError,
            completedRetryCount: completedRetryCount
          )
        else {
          switch attemptError {
          case .beforeResponse(let error), .afterResponse(let error):
            throw error
          }
        }

        let delay = automaticRetryDelay(
          for: normalizedError,
          completedRetryCount: completedRetryCount
        )
        completedRetryCount += 1
        try await sleep(seconds: delay)
      }
    }
  }

  private func sendCompletePreparedAttempt(
    prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) async throws -> AIChatCompletionResult {
    try validatePrepared(prepared, against: config, apiKey: apiKey)
    let url = try validatedRequestURL(config: config, apiKey: apiKey)
    guard url == prepared.endpointURL else {
      throw AIChatCompletionClientError.preparedRequestConfigurationMismatch
    }

    let preparedRequest = try makeURLRequest(
      from: prepared,
      config: config,
      apiKey: apiKey
    )

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await performWithTimeout(
        seconds: networkRecoveryPolicy.resourceTimeout,
        timeoutError: .resourceTimedOut(networkRecoveryPolicy.resourceTimeout)
      ) {
        try await performPreparedDataTransport(
          prepared: prepared,
          config: config,
          apiKey: apiKey,
          request: preparedRequest
        )
      }
      try BoundedHTTPResponseLoader.validate(
        data,
        response: response,
        maximumByteCount: URLSessionAIChatTransport.maximumResponseByteCount
      )
    } catch let error as HTTPResponseLimitError {
      throw AIChatNonStreamingAttemptError.afterResponse(
        .responseTooLarge(maximumBytes: error.maximumByteCount)
      )
    } catch {
      if error is CancellationError || Task.isCancelled {
        throw CancellationError()
      }
      throw AIChatNonStreamingAttemptError.beforeResponse(
        Self.normalizedTransportError(error, policy: networkRecoveryPolicy)
      )
    }
    guard let httpResponse = response as? HTTPURLResponse else {
      throw AIChatNonStreamingAttemptError.afterResponse(.invalidResponse)
    }
    guard (200..<300).contains(httpResponse.statusCode) else {
      // The response is already byte-bounded. Read allowlisted identifiers
      // before redacting or truncating prose can invalidate the JSON.
      let status = httpResponse.statusCode
      let diagnosesParameters =
        prepared.purpose == .connectionTest && [400, 405, 422].contains(status)
      let diagnosticBody =
        status == 429 || diagnosesParameters
        ? AIProviderHTTPErrorIdentifiers(data: data).diagnosticBody(status: status)
        : nil
      let body =
        diagnosticBody
        ?? HTTPErrorResponseSanitizer.sanitize(
          data: data, sensitiveValues: [apiKey].compactMap { $0 })
      throw AIChatNonStreamingAttemptError.beforeResponse(
        httpError(statusResponse: httpResponse, body: body)
      )
    }

    do {
      if config.usesAnthropicAPI {
        let payload = try decoder.decode(AnthropicMessagesResponse.self, from: data)
        return try payload.result(using: encoder)
      }

      let payload = try decoder.decode(AIChatCompletionResponse.self, from: data)
      guard let choice = payload.choices.first else {
        throw AIChatCompletionClientError.emptyContent
      }
      let content = choice.message.contentText
      let toolCalls = choice.message.toolCalls ?? []
      let finishReason = AIChatFinishReason(providerValue: choice.finishReason)
      guard content.nilIfEmpty != nil || !toolCalls.isEmpty else {
        throw finishReason?.isTruncated == true
          ? AIChatCompletionClientError.outputLimitReachedBeforeContent
          : AIChatCompletionClientError.emptyContent
      }
      return AIChatCompletionResult(
        content: content,
        toolCalls: toolCalls,
        rawModel: payload.model,
        tokenUsage: payload.usage?.tokenUsage,
        finishReason: finishReason
      )
    } catch let error as AIChatCompletionClientError {
      throw AIChatNonStreamingAttemptError.afterResponse(error)
    } catch {
      throw AIChatNonStreamingAttemptError.afterResponse(.invalidResponse)
    }
  }

  private func canonicalEncodedBody(
    for request: AIChatCompletionRequest,
    config: AIProviderConfig
  ) throws -> Data {
    if config.usesAnthropicAPI {
      return try encoder.encode(makeAnthropicMessagesRequest(from: request))
    }
    return try encoder.encode(request)
  }

  private func performPreparedDataTransport(
    prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?,
    request: URLRequest
  ) async throws -> (Data, URLResponse) {
    // Revalidate immediately before crossing into the transport. The request
    // may have been waiting for task scheduling or a timeout race after the
    // initial validation/one-shot consumption above.
    try validatePrepared(prepared, against: config, apiKey: apiKey)
    let selectedTransport = try transport(for: config)
    do {
      try await nonStreamingRequestAuthorization?()
    } catch {
      // A revoked request must never enter network recovery/replay.
      throw CancellationError()
    }
    try Task.checkCancellation()
    try validatePrepared(prepared, against: config, apiKey: apiKey)
    return try await selectedTransport.data(for: request)
  }
  func httpError(
    statusResponse: HTTPURLResponse,
    body: String
  ) -> AIChatCompletionClientError {
    .httpStatus(
      statusResponse.statusCode,
      body,
      retryAfterSeconds: Self.retryAfterInterval(
        from: statusResponse.value(forHTTPHeaderField: "Retry-After")
      )
    )
  }

  static func retryAfterInterval(
    from headerValue: String?,
    now: Date = Date()
  ) -> TimeInterval? {
    guard let value = headerValue?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else {
      return nil
    }
    // Preserve raw positive metadata here: unusable hints must remain distinct
    // from missing hints. Error presentation and retry scheduling validate them
    // through AIRetryAfterPolicy before treating them as a duration.
    if let seconds = TimeInterval(value), seconds >= 0 {
      return seconds
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
    guard let date = formatter.date(from: value) else { return nil }
    return max(0, date.timeIntervalSince(now))
  }

  func validatedRequestURL(config: AIProviderConfig, apiKey: String?) throws -> URL {
    guard !config.isRetiredAccountConnection else {
      throw AIChatCompletionClientError.retiredAccountConnection
    }
    guard let url = config.chatCompletionsURL else {
      throw AIChatCompletionClientError.invalidBaseURL(config.normalizedBaseURL)
    }
    guard
      CredentialedEndpointPolicy.isAllowedAIRequestURL(
        url,
        hasCredential: apiKey?.nilIfEmpty != nil
      )
    else {
      throw AIChatCompletionClientError.insecureCredentialURL
    }
    return url
  }

  private func configurationFingerprint(for config: AIProviderConfig) throws -> String {
    let data = try encoder.encode(config)
    return SHA256.hash(data: data)
      .map { String(format: "%02x", $0) }
      .joined()
  }

  private func capabilitySupportSnapshot(
    for config: AIProviderConfig
  ) -> [AIProviderCapabilityProbeKind: AIProviderCapabilitySupport] {
    Dictionary(
      uniqueKeysWithValues: AIProviderCapabilityProbeKind.allCases.map { kind in
        let support: AIProviderCapabilitySupport
        switch kind {
        case .chat:
          support = config.capabilitySupport(for: .chat)
        case .streamingResponse:
          support = config.capabilitySupport(for: .streamingResponse)
        case .toolCalling:
          support = config.capabilitySupport(for: .toolCalling)
        case .structuredOutput:
          support = config.capabilitySupport(for: .structuredOutput)
        case .visionInput:
          support = config.capabilitySupport(for: .visionInput)
        }
        return (kind, support)
      })
  }

  func makeURLRequest(
    from prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig,
    apiKey: String?
  ) throws -> URLRequest {
    let url = try validatedRequestURL(config: config, apiKey: apiKey)
    guard url == prepared.endpointURL else {
      throw AIChatCompletionClientError.preparedRequestConfigurationMismatch
    }
    var request = URLRequest(url: prepared.endpointURL)
    request.timeoutInterval = networkRecoveryPolicy.firstByteTimeout
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if config.usesAnthropicAPI {
      if let apiKey = apiKey?.nilIfEmpty {
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
      }
      request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    } else if let apiKey = apiKey?.nilIfEmpty {
      request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }
    request.httpBody = prepared.encodedBody
    return request
  }

  func makeNonStreamingVariant(
    from prepared: AIPreparedAIChatCompletionRequest,
    config: AIProviderConfig
  ) throws -> AIPreparedAIChatCompletionRequest {
    var normalized = prepared.normalizedRequest
    normalized.stream = nil
    normalized.streamOptions = nil
    return AIPreparedAIChatCompletionRequest(
      normalizedRequest: normalized,
      endpointIdentity: prepared.endpointIdentity,
      endpointURL: prepared.endpointURL,
      encodedBody: try canonicalEncodedBody(for: normalized, config: config),
      mode: .nonStreaming,
      purpose: prepared.purpose,
      capabilitySupportSnapshot: prepared.capabilitySupportSnapshot,
      capabilityEvidenceSnapshot: prepared.capabilityEvidenceSnapshot,
      configurationFingerprint: prepared.configurationFingerprint,
      modelBudget: prepared.modelBudget,
      authorizationExpiresAt: prepared.authorizationExpiresAt
    )
  }

  /// Creates a fresh, independently consumable streaming request for a
  /// bounded plain-text continuation. The original request remains consumed;
  /// this request carries the same configuration/capability snapshots and,
  /// importantly, the same authorization deadline.
  func makePartialTextContinuationPrepared(
    from prepared: AIPreparedAIChatCompletionRequest,
    checkpoint: String,
    config: AIProviderConfig
  ) throws -> AIPreparedAIChatCompletionRequest {
    guard !checkpoint.isEmpty else {
      throw AIChatCompletionClientError.emptyContent
    }

    var normalized = prepared.normalizedRequest
    let continuationInstruction = AIChatMessage(
      role: "user",
      content:
        "Continue directly from the assistant checkpoint above. Do not repeat any text already shown; write only the missing continuation."
    )
    let tokenBudget = AIChatRequestTokenBudget(
      model: normalized.model, config: config,
      modelLimits: prepared.modelBudget?.limits(for: normalized.model)
    )
    let initialOutputBudget = tokenBudget.fit(
      messages: [],
      requestedOutputTokens: normalized.maximumOutputTokens
    ).outputTokenBudget
    let continuationOverhead = tokenBudget.tokenCount(of: [
      AIChatMessage(role: "assistant", content: ""),
      continuationInstruction,
    ])
    let promptOverhead =
      tokenBudget.requiredPromptTokens(for: normalized.messages)
      + continuationOverhead
    let minimumCheckpoint = String(checkpoint.suffix(1))
    let minimumCheckpointCost = tokenBudget.tokenizer.tokenCount(minimumCheckpoint)
    let contextAfterMargin = tokenBudget.contextWindow - tokenBudget.safetyMargin
    guard
      min(tokenBudget.promptTokenLimit, contextAfterMargin - 1) - promptOverhead
        >= minimumCheckpointCost
    else {
      throw AIChatCompletionClientError.requestContextWindowExceeded(
        contextWindow: tokenBudget.contextWindow
      )
    }
    let continuationOutputBudget = min(
      initialOutputBudget, contextAfterMargin - promptOverhead - minimumCheckpointCost)
    let boundedCheckpoint = tokenBudget.fitTextSuffix(
      checkpoint,
      maximumTokens: min(
        tokenBudget.promptTokenLimit,
        contextAfterMargin - continuationOutputBudget
      ) - promptOverhead
    )
    let checkpointText =
      boundedCheckpoint.isEmpty || boundedCheckpoint == "…"
      ? minimumCheckpoint : boundedCheckpoint
    let continuationMessages = [
      AIChatMessage(role: "assistant", content: checkpointText),
      continuationInstruction,
    ]
    let continuationTokens = tokenBudget.tokenCount(of: continuationMessages)
    let boundedOriginal = tokenBudget.fit(
      messages: normalized.messages,
      requestedOutputTokens: continuationOutputBudget,
      additionalPromptTokens: continuationTokens
    )
    guard boundedOriginal.fitsContextWindow else {
      throw AIChatCompletionClientError.requestContextWindowExceeded(
        contextWindow: boundedOriginal.contextWindow
      )
    }
    normalized.messages = boundedOriginal.messages + continuationMessages
    normalized.maximumOutputTokens = boundedOriginal.outputTokenBudget
    // A continuation is explicitly plain-text recovery. Never carry the
    // original tool protocol into this new request, even if the first stream
    // happened not to emit a tool delta.
    normalized.tools = nil
    normalized.toolChoice = nil
    normalized.responseFormat = nil
    normalized.stream = true
    normalized.streamOptions = AIChatStreamOptions(includeUsage: true)

    return AIPreparedAIChatCompletionRequest(
      normalizedRequest: normalized,
      endpointIdentity: prepared.endpointIdentity,
      endpointURL: prepared.endpointURL,
      encodedBody: try canonicalEncodedBody(for: normalized, config: config),
      mode: .streaming,
      purpose: prepared.purpose,
      capabilitySupportSnapshot: prepared.capabilitySupportSnapshot,
      capabilityEvidenceSnapshot: prepared.capabilityEvidenceSnapshot,
      configurationFingerprint: prepared.configurationFingerprint,
      modelBudget: prepared.modelBudget,
      authorizationExpiresAt: prepared.authorizationExpiresAt
    )
  }

  func allowsAutomaticReplay(for purpose: AIProviderRequestPurpose) -> Bool {
    switch purpose {
    case .interactiveChat:
      return networkRecoveryPolicy.automaticReplay == .beforeContent
    case .utilityTask, .connectionTest, .capabilityProbe:
      return networkRecoveryPolicy.nonInteractiveAutomaticReplay == .beforeContent
    }
  }

  private func allowsNonStreamingAutomaticReplay(
    for purpose: AIProviderRequestPurpose
  ) -> Bool {
    switch purpose {
    case .connectionTest, .capabilityProbe:
      return networkRecoveryPolicy.nonInteractiveAutomaticReplay == .beforeContent
    case .interactiveChat, .utilityTask:
      return false
    }
  }

  func validatePrepared(
    _ prepared: AIPreparedAIChatCompletionRequest,
    against config: AIProviderConfig,
    apiKey: String?
  ) throws {
    let url = try validatedRequestURL(config: config, apiKey: apiKey)
    guard prepared.endpointIdentity == config.capabilityEndpointIdentity,
      prepared.endpointURL == url,
      prepared.configurationFingerprint == (try configurationFingerprint(for: config)),
      prepared.modelBudget?.matches(config: config, apiKey: apiKey) != false
    else {
      throw AIChatCompletionClientError.preparedRequestConfigurationMismatch
    }

    guard
      prepared.purpose == .capabilityProbe
        || prepared.capabilitySupportSnapshot == capabilitySupportSnapshot(for: config)
    else {
      throw AIChatCompletionClientError.preparedRequestConfigurationMismatch
    }
    guard prepared.capabilityEvidenceSnapshot == (config.capabilityProbeEvidence ?? [:]) else {
      throw AIChatCompletionClientError.preparedRequestConfigurationMismatch
    }
    let now = requestValidationDate()
    if let authorizationExpiresAt = prepared.authorizationExpiresAt,
      now >= authorizationExpiresAt
    {
      throw AIChatCompletionClientError.preparedRequestAuthorizationExpired
    }
    if prepared.purpose != .capabilityProbe {
      for evidence in prepared.capabilityEvidenceSnapshot.values {
        guard
          evidence.isCurrent(
            at: now,
            schemaVersion: evidence.key.probeSchemaVersion
          )
        else {
          throw AIChatCompletionClientError.preparedRequestCapabilityExpired
        }
      }
    }
  }

}
