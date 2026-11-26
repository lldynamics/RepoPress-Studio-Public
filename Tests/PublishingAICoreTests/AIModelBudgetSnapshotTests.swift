import Foundation
import XCTest

@testable import PublishingAICore

final class AIModelBudgetSnapshotTests: XCTestCase {
  private let config = AIProviderConfig(
    preset: .openAICompatible,
    baseURL: "https://gateway.example/v1",
    model: "catalog-model"
  )
  private let apiKey = "catalog-fixture-key"

  func testCacheOnlyLookupSharesCatalogAcrossModelsAndIsolatesProviderScope() async throws {
    let cache = AIModelDiscoveryCache()
    let transport = CatalogTransport(
      """
      {"data":[
        {"id":"catalog-model","context_length":1024,"max_input_tokens":256,"max_tokens":40},
        {"id":"another-model","max_tokens":70},
        {"id":"heuristic-model"},
        {"id":"invalid-limits","context_length":-1,"max_input_tokens":0,"max_tokens":0}
      ]}
      """)
    let discovery = AIModelDiscoveryService(transport: transport, cache: cache)
    _ = try await discovery.discoverModels(for: config, apiKey: apiKey)
    let reader = AIModelDiscoveryService(cache: cache) { _ in
      XCTFail("Cache-only lookup tried to create a transport")
      throw URLError(.unsupportedURL)
    }

    var taskConfig = config
    taskConfig.model = "another-model"
    let cached = await reader.cachedBudgetSnapshot(for: taskConfig, apiKey: " \(apiKey)\n")
    let snapshot = try XCTUnwrap(cached)
    XCTAssertTrue(snapshot.isCurrent(for: taskConfig))
    XCTAssertTrue(snapshot.matches(config: taskConfig, apiKey: apiKey))
    XCTAssertEqual(snapshot.limits(for: " catalog-model\n"), Self.limits())
    XCTAssertEqual(
      snapshot.limits(for: "another-model"), AIModelTokenLimits(maxOutputTokens: 70))
    XCTAssertNil(snapshot.limits(for: "Catalog-model"))
    XCTAssertNil(snapshot.limits(for: "heuristic-model"))
    XCTAssertNil(snapshot.limits(for: "invalid-limits"))
    let accountMiss = await reader.cachedBudgetSnapshot(for: config, apiKey: "other-fixture-key")
    let missingKey = await reader.cachedBudgetSnapshot(for: config, apiKey: nil)
    XCTAssertNil(accountMiss)
    XCTAssertNil(missingKey)
    XCTAssertFalse(snapshot.matches(config: taskConfig, apiKey: "other-fixture-key"))

    var otherEndpoint = config
    otherEndpoint.baseURL = "https://gateway.example/v2"
    var otherProxy = config
    otherProxy.advancedSettings = AIProviderAdvancedSettings(proxyURL: "http://proxy.example:8080")
    var otherPreset = config
    otherPreset.preset = .custom
    var anonymous = config
    anonymous.requiresAPIKey = false
    for changed in [otherEndpoint, otherProxy, otherPreset, anonymous] {
      let miss = await reader.cachedBudgetSnapshot(for: changed, apiKey: apiKey)
      XCTAssertNil(miss)
      XCTAssertFalse(snapshot.isCurrent(for: changed))
      XCTAssertFalse(snapshot.matches(config: changed, apiKey: apiKey))
    }

    _ = try await discovery.discoverModels(for: anonymous, apiKey: "ignored-fixture-key")
    let anonymousCatalog = await reader.cachedBudgetSnapshot(for: anonymous, apiKey: nil)
    let noKeySnapshot = try XCTUnwrap(anonymousCatalog)
    XCTAssertTrue(noKeySnapshot.matches(config: anonymous, apiKey: nil))
    XCTAssertFalse(noKeySnapshot.matches(config: anonymous, apiKey: apiKey))
    let credentialedMiss = await reader.cachedBudgetSnapshot(for: anonymous, apiKey: apiKey)
    XCTAssertNil(credentialedMiss)
    let networkRequests = await transport.requests
    XCTAssertEqual(networkRequests.count, 2)
    XCTAssertNil(networkRequests.last?.value(forHTTPHeaderField: "Authorization"))
  }

  func testSnapshotSharesExpirationEvictionAndClearWithCatalog() async throws {
    let cache = AIModelDiscoveryCache(ttl: 10, maximumEntryCount: 2)
    let start = Date(timeIntervalSince1970: 10_000)
    let first = AIModelCatalogIdentity(config: config, apiKey: apiKey)
    let second = AIModelCatalogIdentity(config: config, apiKey: "second-fixture-key")
    let third = AIModelCatalogIdentity(config: config, apiKey: "third-fixture-key")
    let models = [Self.descriptor(output: 40)]
    for identity in [first, second] {
      _ = try await cache.refreshCatalog(for: identity, now: start) { (models, true) }
    }

    let lateRead = start.addingTimeInterval(9)
    let cached = await cache.budgetSnapshot(for: first, now: lateRead)
    let snapshot = try XCTUnwrap(cached)
    let expires = start.addingTimeInterval(10)
    XCTAssertEqual(snapshot.expiresAt, expires)
    XCTAssertTrue(snapshot.isCurrent(for: config, now: lateRead))
    XCTAssertFalse(snapshot.isCurrent(for: config, now: expires))
    XCTAssertTrue(snapshot.matches(config: config, apiKey: apiKey))
    _ = try await cache.refreshCatalog(for: third, now: lateRead) { (models, true) }
    let evicted = await cache.budgetSnapshot(for: second, now: lateRead)
    let expired = await cache.budgetSnapshot(for: first, now: expires)
    XCTAssertNil(evicted)
    XCTAssertNil(expired)
    let gate = InsertionGate()
    let pending = Task {
      try await cache.refreshCatalog(for: first, now: expires) {
        await gate.waitOnce()
        return (models, true)
      }
    }
    await gate.waitUntilEntered()
    await cache.removeAll()
    await gate.release()
    _ = try await pending.value
    let superseded = await cache.budgetSnapshot(for: first, now: expires)
    let cleared = await cache.budgetSnapshot(for: third, now: expires)
    XCTAssertNil(superseded)
    XCTAssertNil(cleared)
  }

  func testCancelledRefreshCannotOverwriteNewerCatalogSnapshot() async throws {
    let gate = InsertionGate()
    let cache = AIModelDiscoveryCache(insertionBarrier: { await gate.waitOnce() })
    let older = AIModelDiscoveryService(
      transport: CatalogTransport(#"{"data":[{"id":"catalog-model","max_tokens":20}]}"#),
      cache: cache
    )
    let newer = AIModelDiscoveryService(
      transport: CatalogTransport(#"{"data":[{"id":"catalog-model","max_tokens":80}]}"#),
      cache: cache
    )
    let config = self.config
    let apiKey = self.apiKey
    let pending = Task { try await older.discoverModels(for: config, apiKey: apiKey) }
    await gate.waitUntilEntered()
    do {
      _ = try await newer.discoverModels(for: config, apiKey: apiKey)
    } catch {
      pending.cancel()
      await gate.release()
      throw error
    }
    pending.cancel()
    await gate.release()
    do {
      _ = try await pending.value
      XCTFail("Expected cancelled discovery")
    } catch is CancellationError {}
    let snapshot = await newer.cachedBudgetSnapshot(for: config, apiKey: apiKey)
    XCTAssertEqual(snapshot?.limits(for: config.model)?.maxOutputTokens, 80)
  }

  func testLateOlderRefreshDoesNotRepopulateEvictedNewerCatalog() async throws {
    let gate = InsertionGate()
    let cache = AIModelDiscoveryCache(maximumEntryCount: 1)
    let identity = AIModelCatalogIdentity(config: config, apiKey: apiKey)
    let other = AIModelCatalogIdentity(config: config, apiKey: "another-fixture-key")
    let older = Task {
      try await cache.refreshCatalog(for: identity) {
        await gate.waitOnce()
        return ([Self.descriptor(output: 20)], true)
      }
    }
    await gate.waitUntilEntered()
    do {
      _ = try await cache.refreshCatalog(for: identity) { ([Self.descriptor(output: 70)], true) }
      _ = try await cache.refreshCatalog(for: other) { ([Self.descriptor(output: 90)], true) }
    } catch {
      older.cancel()
      await gate.release()
      throw error
    }
    await gate.release()
    _ = try await older.value
    let evicted = await cache.budgetSnapshot(for: identity)
    let replacement = await cache.budgetSnapshot(for: other)
    XCTAssertNil(evicted)
    XCTAssertEqual(replacement?.limits(for: config.model)?.maxOutputTokens, 90)
  }

  func testCancelledRefreshPreservesPreviouslyPublishedCatalog() async throws {
    let gate = InsertionGate()
    let cache = AIModelDiscoveryCache()
    let identity = AIModelCatalogIdentity(config: config, apiKey: apiKey)
    _ = try await cache.refreshCatalog(for: identity) { ([Self.descriptor(output: 40)], true) }
    let refresh = Task {
      try await cache.refreshCatalog(for: identity) {
        await gate.waitOnce()
        return ([Self.descriptor(output: 70)], true)
      }
    }
    await gate.waitUntilEntered()
    refresh.cancel()
    await gate.release()
    do {
      _ = try await refresh.value
      XCTFail("Expected cancelled discovery")
    } catch is CancellationError {}
    let snapshot = await cache.budgetSnapshot(for: identity)
    XCTAssertEqual(snapshot?.limits(for: config.model)?.maxOutputTokens, 40)
  }

  func testPreparedCredentialMismatchDoesNotConsumeAndOriginalWireBodyRemainsFrozen() async throws {
    let cache = AIModelDiscoveryCache()
    let transport = CatalogTransport(
      #"{"choices":[{"message":{"content":"completed"}}]}"#)
    let discovery = AIModelDiscoveryService(transport: transport, cache: cache)
    let client = AIChatCompletionClient(transport: transport, modelDiscoveryService: discovery)
    let identity = AIModelCatalogIdentity(config: config, apiKey: apiKey)
    _ = try await cache.refreshCatalog(for: identity) { ([Self.descriptor(output: 40)], true) }
    let cached = await discovery.cachedBudgetSnapshot(for: config, apiKey: apiKey)
    let snapshot = try XCTUnwrap(cached)
    let request = Self.request(model: " catalog-model ", output: 500)
    let original = try client.prepareRequest(
      request, config: config, purpose: .utilityTask, mode: .nonStreaming, modelBudget: snapshot
    )
    let prepared = original.bindingAuthorizationDeadline(Date().addingTimeInterval(300))
    XCTAssertEqual(prepared.modelBudget, snapshot)
    XCTAssertEqual(prepared.normalizedRequest.maximumOutputTokens, 40)
    XCTAssertEqual(try Self.payload(prepared.encodedBody)["max_tokens"] as? Int, 40)

    await cache.removeAll()
    _ = try await cache.refreshCatalog(for: identity) { ([Self.descriptor(output: 12)], true) }
    do {
      _ = try await client.completePrepared(prepared, config: config, apiKey: "rotated-fixture-key")
      XCTFail("Expected a credential mismatch")
    } catch let error as AIChatCompletionClientError {
      XCTAssertEqual(error, .preparedRequestConfigurationMismatch)
    }
    let beforeCompletion = await transport.requests
    XCTAssertTrue(beforeCompletion.isEmpty)
    _ = try await client.completePrepared(prepared, config: config, apiKey: apiKey)
    _ = try await client.complete(request: request, config: config, apiKey: apiKey)
    let requests = await transport.requests
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests.first?.httpBody, prepared.encodedBody)
    XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer \(apiKey)")
    let freshBody = try XCTUnwrap(requests.last?.httpBody)
    XCTAssertEqual(try Self.payload(freshBody)["max_tokens"] as? Int, 12)
  }

  func testPreparedAndContinuationUseFrozenContextAndInputLimitsAfterExpiration() throws {
    let client = AIChatCompletionClient(transport: CatalogTransport())
    let expired = AIModelBudgetSnapshot(
      models: [Self.descriptor(output: 40)],
      identity: AIModelCatalogIdentity(config: config, apiKey: apiKey),
      expiresAt: Date(timeIntervalSince1970: 10)
    )
    let original = try client.prepareRequest(
      Self.request(model: config.model), config: config, purpose: .capabilityProbe,
      mode: .streaming, modelBudget: expired
    )
    XCTAssertFalse(expired.isCurrent(for: config))
    XCTAssertNoThrow(try client.validatePrepared(original, against: config, apiKey: apiKey))
    let fallback = try client.makeNonStreamingVariant(from: original, config: config)
    XCTAssertEqual(fallback.modelBudget, expired)
    XCTAssertEqual(fallback.normalizedRequest.maximumOutputTokens, 40)

    let unbounded = String(repeating: "previous content ", count: 500) + "latest excerpt"
    let continuation = try client.makePartialTextContinuationPrepared(
      from: original, checkpoint: unbounded, config: config)
    let normalized = continuation.normalizedRequest
    let budget = AIChatRequestTokenBudget(model: config.model, modelLimits: Self.limits())
    XCTAssertEqual(continuation.modelBudget, expired)
    XCTAssertEqual(normalized.maximumOutputTokens, 40)
    XCTAssertLessThanOrEqual(budget.tokenCount(of: normalized.messages), 256)
    let assistant = try XCTUnwrap(normalized.messages.last { $0.role == "assistant" })
    guard case .text(let checkpoint)? = assistant.content else {
      return XCTFail("Expected a plain-text continuation checkpoint")
    }
    XCTAssertNotEqual(checkpoint, unbounded)
    XCTAssertTrue(checkpoint.hasSuffix("latest excerpt"))
    XCTAssertThrowsError(
      try client.validatePrepared(continuation, against: config, apiKey: "rotated-fixture-key")
    )
  }

  func testContinuationGivesBackOutputToFitMandatoryMessagesAndCheckpoint() throws {
    let client = AIChatCompletionClient(transport: CatalogTransport())
    let limits = AIModelTokenLimits(contextWindow: 350)
    let snapshot = AIModelBudgetSnapshot(
      models: [
        AIModelDescriptor(id: config.model, contextWindow: 350, metadataSource: .provider)
      ],
      identity: AIModelCatalogIdentity(config: config, apiKey: apiKey),
      expiresAt: Date().addingTimeInterval(60)
    )
    let original = try client.prepareRequest(
      Self.request(model: config.model, output: 500), config: config, purpose: .capabilityProbe,
      mode: .streaming, modelBudget: snapshot
    )
    let continuation = try client.makePartialTextContinuationPrepared(
      from: original, checkpoint: "already displayed", config: config
    )
    let originalMaximum = try XCTUnwrap(original.normalizedRequest.maximumOutputTokens)
    let continuationMaximum = try XCTUnwrap(continuation.normalizedRequest.maximumOutputTokens)
    XCTAssertLessThan(continuationMaximum, originalMaximum)
    XCTAssertEqual(
      continuation.normalizedRequest.messages.map(\.role), ["user", "assistant", "user"])
    let planner = AIChatRequestTokenBudget(model: config.model, modelLimits: limits)
    XCTAssertLessThanOrEqual(
      planner.tokenCount(of: continuation.normalizedRequest.messages)
        + continuationMaximum + planner.safetyMargin,
      350
    )
  }

  func testCompatibleAndAnthropicTokenLimitsAreEncodedInProviderWireFields() async throws {
    let transport = CatalogTransport(
      """
      {"data":[
        {"id":"o3","context_length":1024,"max_tokens":45},
        {"id":"context-only","context_length":512},
        {"id":"claude-test","context_length":512,"max_input_tokens":100,"max_tokens":7000},
        {"id":"claude-large","context_length":30000,"max_tokens":7000}
      ]}
      """)
    let discovery = AIModelDiscoveryService(transport: transport, cache: AIModelDiscoveryCache())
    let client = AIChatCompletionClient(transport: transport, modelDiscoveryService: discovery)
    let openAI = AIProviderConfig(
      preset: .openAICompatible, baseURL: "https://api.openai.com/v1", model: "o3")
    _ = try await discovery.discoverModels(for: openAI, apiKey: apiKey)
    let openAIBudget = await discovery.cachedBudgetSnapshot(for: openAI, apiKey: apiKey)
    let compatible = try client.prepareRequest(
      Self.request(model: "o3"), config: openAI, purpose: .utilityTask,
      mode: .nonStreaming, modelBudget: try XCTUnwrap(openAIBudget)
    )
    let compatibleBody = try Self.payload(compatible.encodedBody)
    XCTAssertEqual(compatibleBody["max_completion_tokens"] as? Int, 45)
    XCTAssertNil(compatibleBody["max_tokens"])
    let contextOnly = try client.prepareRequest(
      Self.request(model: "context-only"), config: openAI, purpose: .utilityTask,
      mode: .nonStreaming, modelBudget: openAIBudget
    )
    let contextOnlyMax = try XCTUnwrap(
      Self.payload(contextOnly.encodedBody)["max_tokens"] as? Int)
    let contextOnlyPlanner = AIChatRequestTokenBudget(
      model: "context-only", modelLimits: openAIBudget?.limits(for: "context-only"))
    XCTAssertLessThanOrEqual(
      contextOnlyPlanner.tokenCount(of: contextOnly.normalizedRequest.messages)
        + contextOnlyMax + contextOnlyPlanner.safetyMargin,
      512
    )
    let unmatched = try client.prepareRequest(
      Self.request(model: "o3"), config: config, purpose: .utilityTask,
      mode: .nonStreaming, modelBudget: openAIBudget
    )
    XCTAssertNil(unmatched.modelBudget)
    XCTAssertNil(unmatched.normalizedRequest.maximumOutputTokens)

    let anthropic = AIProviderConfig(
      preset: .anthropic, baseURL: "https://api.anthropic.com/v1", model: "claude-test")
    _ = try await discovery.discoverModels(for: anthropic, apiKey: apiKey)
    let nativeBudget = await discovery.cachedBudgetSnapshot(for: anthropic, apiKey: apiKey)
    let native = try client.prepareRequest(
      Self.request(model: "claude-test"), config: anthropic, purpose: .utilityTask,
      mode: .nonStreaming, modelBudget: try XCTUnwrap(nativeBudget)
    )
    let nativeBody = try Self.payload(native.encodedBody)
    let nativeMax = try XCTUnwrap(nativeBody["max_tokens"] as? Int)
    let limits = try XCTUnwrap(nativeBudget?.limits(for: "claude-test"))
    let planner = AIChatRequestTokenBudget(model: "claude-test", modelLimits: limits)
    XCTAssertEqual(nativeMax, native.normalizedRequest.maximumOutputTokens)
    XCTAssertLessThanOrEqual(
      planner.tokenCount(of: native.normalizedRequest.messages) + nativeMax + planner.safetyMargin,
      512
    )
    let larger = try client.prepareRequest(
      Self.request(model: "claude-large"), config: anthropic, purpose: .utilityTask,
      mode: .nonStreaming, modelBudget: nativeBudget
    )
    XCTAssertEqual(try Self.payload(larger.encodedBody)["max_tokens"] as? Int, 4_096)
  }

  func testTransformedTransportMessagesRemainWithinDiscoveredInputBudget() throws {
    let client = AIChatCompletionClient(transport: CatalogTransport())
    let snapshot = AIModelBudgetSnapshot(
      models: [Self.descriptor(output: 40)],
      identity: AIModelCatalogIdentity(config: config, apiKey: apiKey),
      expiresAt: Date().addingTimeInterval(60)
    )
    let prepared = try client.prepareRequest(
      Self.request(model: config.model), config: config, purpose: .utilityTask,
      mode: .nonStreaming, modelBudget: snapshot
    ) { _ in
      [AIChatMessage(role: "user", content: String(repeating: "replacement ", count: 600))]
    }
    let budget = AIChatRequestTokenBudget(model: config.model, modelLimits: Self.limits())
    XCTAssertLessThanOrEqual(budget.tokenCount(of: prepared.normalizedRequest.messages), 256)
    XCTAssertEqual(prepared.normalizedRequest.maximumOutputTokens, 40)
  }

  func testPromptPlannerUsesFrozenMatchingSnapshotAndRejectsForeignScope() throws {
    let client = AIChatCompletionClient(transport: CatalogTransport())
    let snapshot = AIModelBudgetSnapshot(
      models: [Self.descriptor(output: 40)],
      identity: AIModelCatalogIdentity(config: config, apiKey: apiKey),
      expiresAt: Date(timeIntervalSince1970: 0)
    )
    let planner = client.requestTokenBudget(for: config, modelBudget: snapshot)
    XCTAssertEqual(planner.contextWindow, Self.limits().contextWindow)
    XCTAssertEqual(planner.promptTokenLimit, 256)
    XCTAssertEqual(planner.fit(messages: []).outputTokenBudget, 40)
    var other = config
    other.baseURL = "https://other-fixture.example/v1"
    XCTAssertNil(client.requestTokenBudget(for: other, modelBudget: snapshot).modelLimits)
    XCTAssertNil(
      client.requestTokenBudget(for: config, model: "another-model", modelBudget: snapshot)
        .modelLimits)
  }

  func testClientPromptBudgetLookupReadsCacheWithoutModelDiscoveryRequest() async throws {
    let cache = AIModelDiscoveryCache()
    let transport = CatalogTransport()
    let discovery = AIModelDiscoveryService(transport: transport, cache: cache)
    let client = AIChatCompletionClient(transport: transport, modelDiscoveryService: discovery)
    let identity = AIModelCatalogIdentity(config: config, apiKey: apiKey)
    _ = try await cache.refreshCatalog(for: identity) { ([Self.descriptor(output: 40)], true) }
    let snapshot = await client.cachedModelBudgetSnapshot(for: config, apiKey: apiKey)
    XCTAssertEqual(snapshot?.limits(for: config.model)?.maxOutputTokens, 40)
    let other = await client.cachedModelBudgetSnapshot(for: config, apiKey: "different-fixture-key")
    XCTAssertNil(other)
    let requests = await transport.requests
    XCTAssertTrue(requests.isEmpty)
  }

  private static func limits() -> AIModelTokenLimits {
    AIModelTokenLimits(contextWindow: 1_024, maxInputTokens: 256, maxOutputTokens: 40)
  }

  private static func descriptor(output: Int) -> AIModelDescriptor {
    AIModelDescriptor(
      id: "catalog-model", contextWindow: 1_024, maxInputTokens: 256,
      maxOutputTokens: output, metadataSource: .provider
    )
  }

  private static func request(model: String, output: Int? = nil) -> AIChatCompletionRequest {
    AIChatCompletionRequest(
      model: model, messages: [AIChatMessage(role: "user", content: "fixture input")],
      maximumOutputTokens: output
    )
  }

  private static func payload(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
}

private actor CatalogTransport: AIModelDiscoveryTransport, AIChatTransport {
  private let responseBody: Data
  private(set) var requests: [URLRequest] = []

  init(_ body: String = "") {
    responseBody = Data(body.utf8)
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    let url = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    )
    return (responseBody, response)
  }
}

private actor InsertionGate {
  private var isBlocked = false
  private var entered: CheckedContinuation<Void, Never>?
  private var releaseInsertion: CheckedContinuation<Void, Never>?

  func waitOnce() async {
    guard !isBlocked else { return }
    isBlocked = true
    entered?.resume()
    entered = nil
    await withCheckedContinuation { releaseInsertion = $0 }
  }

  func waitUntilEntered() async {
    guard !isBlocked else { return }
    await withCheckedContinuation { entered = $0 }
  }

  func release() {
    releaseInsertion?.resume()
    releaseInsertion = nil
  }
}
