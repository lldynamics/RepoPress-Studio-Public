import Foundation
import XCTest

@testable import PublishingAICore
@testable import PublishingCoreSupport

final class AIConnectionTestServiceTests: XCTestCase {
  func testToolOnlyResponseCannotProveTextGeneration() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(
        #"""
        {"choices":[{"message":{"role":"assistant","content":"  ","tool_calls":[
          {"id":"call-1","type":"function","function":{"name":"ping","arguments":"{}"}}
        ]}}]}
        """#.utf8),
      statusCode: 200)
    let client = AIChatCompletionClient(transport: transport)
    let config = AIProviderConfig(
      preset: .custom, baseURL: "https://example.com/v1", model: "fixture",
      requiresAPIKey: false)
    let service = AIConnectionTestService(client: client)

    await assertThrowsErrorAsync(
      try await service.testConnection(config: config, apiKey: nil, probeCapabilities: [.chat])
    ) { error in
      XCTAssertEqual(error as? AIChatCompletionClientError, .emptyContent)
    }
    let countAfterTest = await transport.capturedRequestCount()
    XCTAssertEqual(countAfterTest, 1)
    let result = try await client.complete(
      request: AIChatCompletionRequest(model: "fixture", messages: []),
      config: config, apiKey: nil, purpose: .interactiveChat)
    XCTAssertEqual(result.toolCalls.count, 1)

    let probe = try await AIProviderCapabilityProbeService(client: client).probe(
      config: config, apiKey: nil, capabilities: [.chat])
    XCTAssertNotEqual(probe.results[.chat]?.outcome, .supported)
  }

  func testQuotaClassificationSurvivesCredentialRedactionAndLongMessages() async throws {
    for detail in ["token=secret", "token=secret " + String(repeating: "x", count: 32_000)] {
      let data = try JSONSerialization.data(
        withJSONObject: ["error": ["message": detail, "type": "insufficient_quota"]],
        options: .sortedKeys)
      let transport = RecordingAIChatTransport(data: data, statusCode: 429)
      let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
      let config = AIProviderConfig(
        preset: .custom, baseURL: "https://example.com/v1", model: "fixture",
        requiresAPIKey: true)

      await assertThrowsErrorAsync(
        try await service.testConnection(config: config, apiKey: "secret")
      ) { error in
        guard case .httpStatus(429, let body, _) = error as? AIChatCompletionClientError else {
          return XCTFail("Expected HTTP status")
        }
        XCTAssertFalse(body.contains("secret"))
        XCTAssertEqual(AIConnectionFailurePresentation(error: error).category, "余额或配额")
        XCTAssertTrue(error.localizedDescription.contains("账户余额或配额不足"))
      }
    }
  }

  func testBlankModelRejectsBeforeUsingEvenAMockedTransport() async {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let service = AIConnectionTestService(client: AIChatCompletionClient(transport: transport))
    do {
      _ = try await service.testConnection(
        config: AIProviderConfig(
          preset: .openAICompatible, baseURL: "https://api.openai.com/v1",
          model: "  \n", requiresAPIKey: true),
        apiKey: "synthetic-test-key")
      XCTFail("Blank model must not be silently defaulted")
    } catch {
      XCTAssertEqual(error as? AIConnectionTestError, .missingModel)
    }
    let requests = await transport.capturedRequestCount()
    XCTAssertEqual(requests, 0)
  }

  func testConnectionUsesOpenAICompatiblePingRequest() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(
        """
        {
          "model": "deepseek-test",
          "choices": [
            {
              "message": {"role":"assistant","content":"OK"}
            }
          ]
        }
        """.utf8),
      statusCode: 200
    )
    let service = AIConnectionTestService(
      client: AIChatCompletionClient(transport: transport)
    )
    let config = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: "https://api.openai.com/v1",
      model: "gpt-4.1-mini",
      requiresAPIKey: true
    )

    let report = try await service.testConnection(config: config, apiKey: "secret")

    XCTAssertEqual(report.providerName, "开放AI兼容接口")
    XCTAssertEqual(report.model, "deepseek-test")
    XCTAssertEqual(report.requestedModel, "gpt-6-luna")
    XCTAssertEqual(report.endpoint.absoluteString, "https://api.openai.com/v1/chat/completions")
    XCTAssertEqual(report.responsePreview, "OK")

    let requestFromTransport = await transport.capturedRequest()
    let capturedRequest = try XCTUnwrap(requestFromTransport)
    XCTAssertEqual(
      capturedRequest.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
    XCTAssertEqual(capturedRequest.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
    let body = try XCTUnwrap(capturedRequest.httpBody)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(payload["model"] as? String, "gpt-6-luna")
    XCTAssertNil(payload["temperature"])
    XCTAssertEqual(payload["max_completion_tokens"] as? Int, 8)
    XCTAssertNil(payload["max_tokens"])
    XCTAssertEqual(payload["reasoning_effort"] as? String, "none")
    let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 1)
    XCTAssertEqual(messages.first?["role"] as? String, "user")
    XCTAssertEqual(messages.first?["content"] as? String, "Reply only OK.")
  }

  func testConnectionCanSelectCapabilityProbesAndKeepsReportEvidenceSeparate() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(
        """
        {
          "model": "fixture-model",
          "choices": [
            { "message": {"role":"assistant","content":"OK"} }
          ]
        }
        """.utf8),
      statusCode: 200
    )
    let cache = AIProviderCapabilityProbeCache()
    let service = AIConnectionTestService(
      client: AIChatCompletionClient(transport: transport),
      capabilityProbeService: AIProviderCapabilityProbeService(
        client: AIChatCompletionClient(transport: transport),
        cache: cache,
        ttl: 60,
        now: { Date(timeIntervalSince1970: 100) }
      )
    )
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://example.com/v1",
      model: "fixture-model",
      requiresAPIKey: false
    )

    let report = try await service.testConnection(
      config: config,
      apiKey: nil,
      probeCapabilities: [.chat],
      forceRefresh: true
    )

    XCTAssertTrue(report.hasCapabilityEvidence)
    XCTAssertEqual(report.capabilityProbeReport?.results[.chat]?.outcome, .supported)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
  }

  func testConnectionRequiresAPIKeyWhenConfigured() async {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let service = AIConnectionTestService(
      client: AIChatCompletionClient(transport: transport)
    )

    await assertThrowsErrorAsync(
      try await service.testConnection(
        config: AIProviderConfig(
          preset: .custom,
          baseURL: "https://api.openai.com/v1",
          model: "gpt-4.1-mini",
          requiresAPIKey: true
        ),
        apiKey: " "
      )
    ) { error in
      XCTAssertEqual(error as? AIConnectionTestError, .missingAPIKey)
    }
  }

  func testEmptyBaseURLHasExplicitConfigurationMessage() async {
    let service = AIConnectionTestService(
      client: AIChatCompletionClient(
        transport: RecordingAIChatTransport(data: Data(), statusCode: 200)
      )
    )
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "",
      model: "",
      requiresAPIKey: true
    )

    let presentation = AISettingsConnectionPresentationService.presentation(
      config: config,
      tokenAvailability: KeychainTokenAvailability(hasToken: false),
      report: nil
    )
    XCTAssertEqual(presentation.title, "AI 服务尚未配置")
    XCTAssertEqual(presentation.message, "API Base URL 尚未配置。")
    XCTAssertFalse(presentation.message.hasSuffix(":"))

    await assertThrowsErrorAsync(
      try await service.testConnection(config: config, apiKey: nil)
    ) { error in
      XCTAssertEqual(error as? AIConnectionTestError, .missingBaseURL)
      XCTAssertEqual(error.localizedDescription, "API Base URL 尚未配置。")
    }
  }

  func testAISettingsConnectionPresentationMatchesMobileReadinessStates() throws {
    let remoteConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.com/v1",
      model: "gpt-4.1-mini",
      requiresAPIKey: true
    )

    let missingToken = AISettingsConnectionPresentationService.presentation(
      config: remoteConfig,
      tokenAvailability: KeychainTokenAvailability(hasToken: false),
      report: nil
    )

    XCTAssertEqual(missingToken.title, "AI API Key 未就绪")
    XCTAssertEqual(missingToken.level, .warning)
    XCTAssertEqual(missingToken.systemImage, "key")
    XCTAssertTrue(missingToken.footnote.contains("开放AI兼容接口"))

    let untestedRemote = AISettingsConnectionPresentationService.presentation(
      config: remoteConfig,
      tokenAvailability: KeychainTokenAvailability(hasToken: true),
      report: nil
    )

    XCTAssertEqual(untestedRemote.title, "AI 连接尚未测试")
    XCTAssertEqual(untestedRemote.level, .info)
    XCTAssertEqual(untestedRemote.systemImage, "network")

    let localConfig = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "llama3.1",
      requiresAPIKey: false
    )
    let untestedLocal = AISettingsConnectionPresentationService.presentation(
      config: localConfig,
      tokenAvailability: KeychainTokenAvailability(hasToken: false),
      report: nil
    )

    XCTAssertEqual(untestedLocal.level, .info)
    XCTAssertTrue(untestedLocal.footnote.contains("本地模型默认不需要 API Key"))
    XCTAssertTrue(untestedLocal.footnote.contains("开放AI兼容接口"))

    let report = AIConnectionTestReport(
      providerName: "开放AI兼容接口",
      model: "deepseek-test",
      endpoint: try XCTUnwrap(URL(string: "https://api.openai.com/v1/chat/completions")),
      responsePreview: "OK"
    )
    let success = AISettingsConnectionPresentationService.presentation(
      config: remoteConfig,
      tokenAvailability: KeychainTokenAvailability(hasToken: true),
      report: report
    )

    XCTAssertEqual(success.title, "开放AI兼容接口 连接正常")
    XCTAssertEqual(success.level, .success)
    XCTAssertEqual(success.systemImage, "checkmark.circle")
    XCTAssertTrue(success.message.contains("deepseek-test"))
  }
}
