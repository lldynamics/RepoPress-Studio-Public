import Foundation
import XCTest

@testable import PublishingAICore

final class AIChatOpenAICompatibilityTests: XCTestCase {
  func testBoundedUtilityCopyDisablesRecoveryWithoutChangingOriginalClient() {
    let original = mockClient()
    let bounded = original.disablingAutomaticRecovery()
    XCTAssertEqual(bounded.networkRecoveryPolicy.maximumAutomaticRetryCount, 0)
    XCTAssertEqual(bounded.networkRecoveryPolicy.automaticReplay, .never)
    XCTAssertEqual(bounded.networkRecoveryPolicy.nonInteractiveAutomaticReplay, .never)
    XCTAssertEqual(bounded.networkRecoveryPolicy.partialTextRecovery, .disabled)
    XCTAssertEqual(original.networkRecoveryPolicy, .default)
    XCTAssertEqual(
      bounded.networkRecoveryPolicy.firstByteTimeout,
      original.networkRecoveryPolicy.firstByteTimeout)
    XCTAssertEqual(
      bounded.networkRecoveryPolicy.resourceTimeout, original.networkRecoveryPolicy.resourceTimeout)
  }

  func testExactOModelsUseCompletionBudgetWithoutTemperature() throws {
    for model in [
      "o1", "o1-2024-12-17", "o3-mini", "o3-mini-2025-01-31",
      "o3", "o3-2025-04-16", "o4-mini", "o4-mini-2025-04-16",
    ] {
      let config = config(model: model)
      let prepared = try mockClient().prepareRequest(
        AIChatCompletionRequest(
          model: model, messages: [AIChatMessage(role: "user", content: "ping")],
          temperature: 0, maximumOutputTokens: 8),
        config: config, purpose: .connectionTest, mode: .nonStreaming)
      let payload = try object(prepared.encodedBody)
      XCTAssertEqual(payload["max_completion_tokens"] as? Int, 8, model)
      XCTAssertNil(payload["max_tokens"], model)
      XCTAssertNil(payload["temperature"], model)
      XCTAssertEqual(prepared.normalizedRequest.maximumOutputTokens, 8, model)
    }
  }

  func testUnknownAndGPTNamesRetainLegacyParametersIncludingExplicitNone() throws {
    for model in ["o3-future", "o3-2099-01-01", "o30", "gpt-5.2", "gpt-6.1-sol", "gpt-4.1-mini"] {
      let request = AIChatCompletionRequest(
        model: model, messages: [AIChatMessage(role: "user", content: "ping")],
        temperature: 0.3, maximumOutputTokens: 8, reasoningEffort: "none")
      let normalized = try mockClient().normalizedRequest(
        request, config: config(model: model), purpose: .connectionTest)
      XCTAssertEqual(normalized.temperature, 0.3, model)
      XCTAssertEqual(normalized.outputTokenParameter, .maxTokens, model)
      XCTAssertEqual(normalized.maximumOutputTokens, 8, model)
    }
  }

  func testOfficialOriginIsRequiredRatherThanPresetOrSimilarHost() throws {
    for baseURL in [
      "https://gateway.example/v1", "https://api.openai.com.evil.example/v1",
      "http://api.openai.com/v1", "https://api.openai.com:444/v1",
      "https://api.openai.com/v2", "https://api.openai.com/v1?token=synthetic",
      "https://synthetic@api.openai.com/v1", "https://api.openai.com/v1#synthetic",
    ] {
      let policy = AIKnownOpenAIChatCompatibility.policy(
        config: config(model: "o3", baseURL: baseURL), model: "o3")
      XCTAssertFalse(policy.usesCompletionTokenLimit, baseURL)
      XCTAssertFalse(policy.omitsTemperature, baseURL)
    }
    for baseURL in ["https://api.openai.com/v1", "https://API.OPENAI.COM:443/v1/"] {
      let policy = AIKnownOpenAIChatCompatibility.policy(
        config: config(model: "o3", baseURL: baseURL, preset: .custom), model: "o3")
      XCTAssertTrue(policy.usesCompletionTokenLimit, baseURL)
    }
  }

  func testCompatibleGatewayAndDeepSeekKeepTheirOwnNormalization() throws {
    let gateway = try mockClient().normalizedRequest(
      AIChatCompletionRequest(
        model: "o3", messages: [AIChatMessage(role: "user", content: "ping")],
        temperature: 0, maximumOutputTokens: 8),
      config: config(model: "o3", baseURL: "https://gateway.example/v1"),
      purpose: .connectionTest)
    XCTAssertEqual(gateway.temperature, 0)
    XCTAssertEqual(gateway.outputTokenParameter, .maxTokens)
    let deepSeek = try mockClient().normalizedRequest(
      AIChatCompletionRequest(
        model: "deepseek-chat", messages: [AIChatMessage(role: "user", content: "ping")],
        temperature: 0, maximumOutputTokens: 8),
      config: config(
        model: "deepseek-chat", baseURL: "https://api.deepseek.com", preset: .deepSeek),
      purpose: .connectionTest)
    XCTAssertNil(deepSeek.temperature)
    XCTAssertEqual(deepSeek.outputTokenParameter, .maxTokens)
    XCTAssertEqual(deepSeek.maximumOutputTokens, 8)
  }

  func testBothTokenWireKeysDecodeIntoTheSharedBudgetAndRoundTrip() throws {
    for parameter in [AIChatCompletionRequest.OutputTokenParameter.maxTokens, .maxCompletionTokens]
    {
      let request = AIChatCompletionRequest(
        model: "fixture", messages: [AIChatMessage(role: "user", content: "ping")],
        temperature: 0.2, maximumOutputTokens: 8, outputTokenParameter: parameter,
        reasoningEffort: "low", stream: true, streamOptions: AIChatStreamOptions(includeUsage: true)
      )
      let encoded = try JSONEncoder().encode(request)
      XCTAssertEqual(try JSONDecoder().decode(AIChatCompletionRequest.self, from: encoded), request)
      let payload = try object(encoded)
      XCTAssertEqual(payload[parameter.rawValue] as? Int, 8)
      XCTAssertNil(payload[parameter == .maxTokens ? "max_completion_tokens" : "max_tokens"])
      XCTAssertNil(payload["outputTokenParameter"])
      XCTAssertEqual(payload["reasoning_effort"] as? String, "low")
      XCTAssertEqual(payload["stream"] as? Bool, true)
    }
  }

  func testAbsentBudgetDoesNotInventEitherTokenKey() throws {
    let normalized = try mockClient().normalizedRequest(
      AIChatCompletionRequest(
        model: "o3", messages: [AIChatMessage(role: "user", content: "ping")]),
      config: config(model: "o3"), purpose: .connectionTest)
    let payload = try object(JSONEncoder().encode(normalized))
    XCTAssertNil(payload["max_tokens"])
    XCTAssertNil(payload["max_completion_tokens"])
    XCTAssertNil(normalized.maximumOutputTokens)
  }

  func testConnectionPingUsesOneUserMessageAndEightTokensInOneMockSend() async throws {
    let transport = CompatibilityMockTransport(status: 200, body: Self.successBody)
    let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
    _ = try await service.testConnection(config: config(model: "o3"), apiKey: nil)
    let requests = await transport.requests
    XCTAssertEqual(requests.count, 1)
    let payload = try object(XCTUnwrap(requests.first?.httpBody))
    let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 1)
    XCTAssertEqual(messages.first?["role"] as? String, "user")
    XCTAssertEqual(messages.first?["content"] as? String, "Reply only OK.")
    XCTAssertEqual(payload["max_completion_tokens"] as? Int, 8)
    XCTAssertNil(payload["temperature"])
    XCTAssertNil(payload["reasoning_effort"])
  }

  func testHTTP400IsNotRetriedAndOnlySafeIdentifiersArePresented() async throws {
    let body = """
      {"error":{"code":"unsupported_parameter","param":"max_tokens",
      "message":"sk-synthetic-private https://private.example/?key=sk-synthetic-private"}}
      """
    let transport = CompatibilityMockTransport(status: 400, body: body)
    let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
    do {
      _ = try await service.testConnection(config: config(model: "o3"), apiKey: nil)
      XCTFail("Synthetic HTTP 400 must fail")
    } catch {
      let failure = AIConnectionFailurePresentation(error: error)
      XCTAssertEqual(failure.httpStatus, 400)
      XCTAssertTrue(failure.message.contains("unsupported_parameter"))
      XCTAssertTrue(failure.message.contains("max_tokens"))
      XCTAssertFalse(failure.message.contains("sk-synthetic-private"))
      XCTAssertFalse(failure.message.contains("private.example"))
    }
    let count = await transport.requests.count
    XCTAssertEqual(count, 1)
  }

  func testEmptyTextIsDistinctFromAuthenticationAndDoesNotRetryOrRaiseBudget() async throws {
    let cases: [(String, AIChatCompletionClientError)] = [
      ("stop", .emptyContent), ("length", .outputLimitReachedBeforeContent),
    ]
    for (reason, expectedError) in cases {
      let transport = CompatibilityMockTransport(
        status: 200,
        body: "{\"choices\":[{\"message\":{\"content\":\"\"},\"finish_reason\":\"\(reason)\"}]}")
      let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
      do {
        _ = try await service.testConnection(config: config(model: "o3"), apiKey: nil)
        XCTFail("No visible text must not be reported as connection success")
      } catch {
        XCTAssertEqual(error as? AIChatCompletionClientError, expectedError)
        let empty = AIConnectionFailurePresentation(error: error)
        let authentication = AIConnectionFailurePresentation(
          error: AIChatCompletionClientError.httpStatus(401, "synthetic", retryAfterSeconds: nil))
        XCTAssertNil(empty.httpStatus)
        XCTAssertNotEqual(empty.category, authentication.category)
        if expectedError == .emptyContent {
          XCTAssertTrue(empty.summary.contains("可能") || empty.summary.contains("may"))
        } else {
          XCTAssertEqual(empty.summary, expectedError.localizedDescription)
        }
      }
      let requests = await transport.requests
      XCTAssertEqual(requests.count, 1)
      XCTAssertEqual(
        try object(XCTUnwrap(requests.first?.httpBody))["max_completion_tokens"] as? Int, 8)
    }
  }

  func testArbitraryStructuredIdentifiersAndProseAreNeverEchoed() {
    let bodies = [
      "{\"error\":{\"code\":\"sk-synthetic-secret\",\"param\":\"https://private.example\",\"message\":\"temperature unsupported_parameter\"}}",
      "{\"error\":{\"code\":\"unsupported_parameter sk-synthetic-secret\",\"param\":\"max_tokens?key=secret\"}}",
      "{\"error\":{\"code\":[\"unsupported_parameter\"],\"param\":{\"temperature\":true}}}",
      "sk-synthetic-secret unsupported_parameter max_tokens https://private.example",
    ]
    for body in bodies {
      let failure = AIConnectionFailurePresentation(
        error: AIChatCompletionClientError.httpStatus(400, body, retryAfterSeconds: nil))
      for forbidden in [
        "sk-synthetic", "private.example", "unsupported_parameter", "max_tokens", "temperature",
      ] {
        XCTAssertFalse(failure.message.contains(forbidden), forbidden)
      }
    }
  }

  func testSafeTemperatureMetadataNeverChangesAuthenticationClassification() {
    let body = "{\"error\":{\"code\":\"unsupported_parameter\",\"param\":\"temperature\"}}"
    let parameter = AIConnectionFailurePresentation(
      error: AIChatCompletionClientError.httpStatus(400, body, retryAfterSeconds: nil))
    XCTAssertTrue(parameter.message.contains("unsupported_parameter"))
    XCTAssertTrue(parameter.message.contains("temperature"))
    let authentication = AIConnectionFailurePresentation(
      error: AIChatCompletionClientError.httpStatus(401, body, retryAfterSeconds: nil))
    XCTAssertFalse(authentication.message.contains("temperature"))
    XCTAssertFalse(authentication.message.contains("unsupported_parameter"))
    XCTAssertNotEqual(parameter.category, authentication.category)
  }

  func testDiscoveryExcludesOnlyDocumentedResponsesOnlyIDsOnOfficialOrigin() throws {
    let payload = Data(
      "{\"data\":[{\"id\":\"o3-pro\"},{\"id\":\"o3-pro-2025-06-10\"},{\"id\":\"o3-pro-future\"},{\"id\":\"future-model\"}]}"
        .utf8)
    let service = AIModelDiscoveryService(
      transport: CompatibilityMockTransport(status: 200, body: "{}"))
    let models = service.parseModels(from: payload, config: config(model: "o3"))
    for id in ["o3-pro", "o3-pro-2025-06-10"] {
      XCTAssertFalse(models.contains { $0.id == id })
    }
    for id in ["o3-pro-future", "future-model"] {
      let model = try XCTUnwrap(models.first { $0.id == id })
      XCTAssertTrue(model.isChat)
      XCTAssertEqual(model.metadataSource, .heuristic)
    }
    let gateway = service.parseModels(
      from: payload, config: config(model: "o3", baseURL: "https://gateway.example/v1"))
    XCTAssertEqual(gateway.count, 4)
    XCTAssertTrue(gateway.allSatisfy { $0.isChat && $0.metadataSource == .heuristic })
    XCTAssertTrue(service.parseModels(from: payload).allSatisfy { $0.isChat })
  }

  func testTerraUsesCompletionTokensAndSamplingFollowsExplicitReasoning() throws {
    for effort: String? in [nil, "medium", "high", "none"] {
      let prepared = try mockClient().prepareRequest(
        AIChatCompletionRequest(
          model: "gpt-6.1-terra", messages: [AIChatMessage(role: "user", content: "fixture")],
          temperature: 0.3, maximumOutputTokens: 8, reasoningEffort: effort),
        config: config(model: "gpt-6.1-terra"), purpose: .connectionTest, mode: .nonStreaming)
      let payload = try object(prepared.encodedBody)
      XCTAssertEqual(payload["max_completion_tokens"] as? Int, 8)
      XCTAssertNil(payload["max_tokens"])
      XCTAssertEqual(payload["reasoning_effort"] as? String, effort)
      if effort == "none" {
        XCTAssertEqual(payload["temperature"] as? Double, 0.3)
      } else {
        XCTAssertNil(payload["temperature"])
      }
    }
  }

  func testTerraConnectionProbeUsesOneEightTokenNonReasoningRequest() async throws {
    let transport = CompatibilityMockTransport(status: 200, body: Self.successBody)
    let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
    _ = try await service.testConnection(config: config(model: "gpt-6.1-terra"), apiKey: nil)
    let requests = await transport.requests
    XCTAssertEqual(requests.count, 1)
    let payload = try object(XCTUnwrap(requests.first?.httpBody))
    XCTAssertEqual(payload["max_completion_tokens"] as? Int, 8)
    XCTAssertNil(payload["max_tokens"])
    XCTAssertNil(payload["temperature"])
    XCTAssertEqual(payload["reasoning_effort"] as? String, "none")
    XCTAssertEqual((payload["messages"] as? [[String: Any]])?.count, 1)
  }

  func testTerraGatewayAndUnknownSnapshotPreserveTheirExistingWireFormat() throws {
    for current in [
      config(model: "gpt-6.1-terra", baseURL: "https://gateway.example/v1"),
      config(model: "gpt-6.1-terra-2099-01-01"),
    ] {
      let normalized = try mockClient().normalizedRequest(
        AIChatCompletionRequest(
          model: current.model, messages: [AIChatMessage(role: "user", content: "fixture")],
          temperature: 0, maximumOutputTokens: 8), config: current, purpose: .connectionTest)
      let payload = try object(JSONEncoder().encode(normalized))
      XCTAssertEqual(payload["max_tokens"] as? Int, 8)
      XCTAssertNil(payload["max_completion_tokens"])
      XCTAssertNil(payload["reasoning_effort"])
      XCTAssertEqual(payload["temperature"] as? Int, 0)
    }
  }

  func testReportedTerraMaxTokensRejectionRemainsSafeAndDoesNotRetry() async throws {
    // Synthetic structured equivalent of the user's confirmed screenshot;
    // the screenshot itself, credentials and real transport are not used.
    let transport = CompatibilityMockTransport(
      status: 400,
      body:
        "{\"error\":{\"code\":\"unsupported_parameter\",\"param\":\"max_tokens\",\"message\":\"Synthetic rejected parameter\"}}"
    )
    let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
    do {
      _ = try await service.testConnection(config: config(model: "gpt-6.1-terra"), apiKey: nil)
      XCTFail("Synthetic rejection must remain a failure")
    } catch {
      let failure = AIConnectionFailurePresentation(error: error)
      XCTAssertEqual(failure.httpStatus, 400)
      XCTAssertTrue(failure.message.contains("unsupported_parameter"))
      XCTAssertTrue(failure.message.contains("max_tokens"))
      XCTAssertFalse(failure.message.contains("Synthetic rejected parameter"))
    }
    let requests = await transport.requests
    XCTAssertEqual(requests.count, 1)
    let sent = try object(XCTUnwrap(requests.first?.httpBody))
    XCTAssertEqual(sent["max_completion_tokens"] as? Int, 8)
    XCTAssertNil(sent["max_tokens"])
  }

  private func config(
    model: String, baseURL: String = "https://api.openai.com/v1",
    preset: AIProviderPreset = .openAICompatible
  ) -> AIProviderConfig {
    AIProviderConfig(preset: preset, baseURL: baseURL, model: model, requiresAPIKey: false)
  }

  private func mockClient() -> AIChatCompletionClient {
    AIChatCompletionClient(
      transport: CompatibilityMockTransport(status: 200, body: Self.successBody))
  }

  private func object(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private static let successBody =
    "{\"model\":\"fixture\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"OK\"}}]}"
}

/// This actor only returns fixture bytes. It never creates a URLSession, reads
/// credentials, starts a CLI, or performs network I/O.
private actor CompatibilityMockTransport: AIChatTransport, AIModelDiscoveryTransport {
  let status: Int
  let body: Data
  private(set) var requests: [URLRequest] = []

  init(status: Int, body: String) {
    self.status = status
    self.body = Data(body.utf8)
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    guard let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw URLError(.badServerResponse) }
    return (body, response)
  }
}
