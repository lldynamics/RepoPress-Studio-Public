import Foundation
import XCTest

@testable import PublishingWorkbenchCore

final class AIModelTaskRoutingTests: XCTestCase {
  func testOfficialLunaPreservesShortDraftAndOutputAcrossWritingTasks() async throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "测试草稿", slug: "short-fixture", bodyMarkdown: "晨光照在窗台上。")
    let original = draft
    let config = AIProviderConfig(
      preset: .openAICompatible, baseURL: "https://api.openai.com/v1",
      model: "gpt-4.1-mini-2025-04-14", requiresAPIKey: false)
    for kind in [AIPublishingActionKind.polishSelection, .titleSummaryTags, .publishingReadiness] {
      let reply = kind == .titleSummaryTags ? "摘要：晨光。\n标签：清晨，窗台" : "保留合成短文。"
      let transport = try fixtureTransport(reply)
      let service = AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport))
      let result = try await service.perform(
        AIPublishingActionRequest(
          kind: kind, draft: draft, profile: profile,
          selectedText: kind == .polishSelection ? draft.bodyMarkdown : nil),
        config: config, apiKey: nil)
      XCTAssertEqual(result.content, reply)
      XCTAssertEqual(result.model, "gpt-6-luna")
      let sent = await transport.capturedRequest()
      try assertLunaRequest(sent, containing: draft.bodyMarkdown)
      XCTAssertEqual(draft, original)
    }

    let response = "摘要：清晨的阳光照进房间，给窗台染上一层暖色。\n标签：清晨，窗台，光线"
    let transport = try fixtureTransport(response)
    let batch = AIBatchMaintenanceService()
    let routed = AIChatModelCatalog.config(for: .batchMetadataRepair, baseConfig: config)
    let messages = batch.messages(
      operation: .metadata, draft: draft, profile: profile, relatedDrafts: [])
    let reply = try await AIChatCompletionClient(transport: transport).complete(
      request: .init(model: routed.normalizedModel, messages: messages, temperature: 0.2),
      config: routed, apiKey: nil)
    let sent = await transport.capturedRequest()
    try assertLunaRequest(sent, containing: "不要输出标题或 Slug 建议")
    let suggestion = try XCTUnwrap(batch.suggestion(operation: .metadata, text: reply.content))
    XCTAssertTrue(try XCTUnwrap(suggestion.summary).contains("清晨"))
    XCTAssertTrue(suggestion.tags.contains("窗台"))
    XCTAssertEqual(draft, original)
    XCTAssertEqual(config.model, "gpt-4.1-mini-2025-04-14")
  }

  func testSavedChatSelectionUsesLunaWithoutAlteringTheDraftOrConnection() async throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "对话样例", bodyMarkdown: "青山。")
    let config = AIProviderConfig(
      preset: .openAICompatible, baseURL: "https://api.openai.com:443/v1/",
      model: "gpt-6-luna", requiresAPIKey: false)
    let transport = try fixtureTransport("合成回复")
    let request = AIPublishingChatRequest(
      draft: draft, profile: profile, messages: [.init(role: .user, content: "简短检查")],
      modelGrade: .custom, selectedModel: "gpt-4.1-2025-04-14")
    let reply = try await AIPublishingAssistantService(
      client: AIChatCompletionClient(transport: transport)
    )
    .reply(to: request, config: config, apiKey: nil)
    XCTAssertEqual(reply.content, "合成回复")
    let sent = await transport.capturedRequest()
    try assertLunaRequest(sent, containing: "简短检查")
    XCTAssertEqual(request.selectedModel, "gpt-4.1-2025-04-14")
    XCTAssertEqual(request.draft.bodyMarkdown, "青山。")
  }

  func testLunaCostsRequireOfficialEndpointAndApplyLongInputRatePerRequest() throws {
    var config = AIProviderConfig(
      preset: .openAICompatible, baseURL: "https://api.openai.com/v1", model: "gpt-6-luna")
    func estimate(_ input: Int) -> Double? {
      AIUsageLedgerService.estimatedCostUSD(
        modelID: config.model, promptTokens: input, completionTokens: 1000, config: config)
    }
    XCTAssertEqual(try XCTUnwrap(estimate(272_000)), 0.0277, accuracy: 0.00000001)
    XCTAssertEqual(try XCTUnwrap(estimate(272_001)), 0.0551502, accuracy: 0.00000001)
    config.baseURL = "https://gateway.example/v1"
    XCTAssertNil(estimate(1000))
    XCTAssertEqual(
      AIUsageLedgerService.estimatedCostUSD(
        modelID: "gpt-4.1-mini", promptTokens: 1_000_000, completionTokens: 0), 0.4)
  }

  func testLunaLedgerAndBatchUseTheConnectionAndPerRequestPricing() throws {
    let official = AIConnectionProfile.template(named: "Fixture", preset: .openAICompatible)
    var gateway = AIConnectionProfile.template(named: "Gateway", preset: .openAICompatible)
    gateway.config.baseURL = "https://gateway.example/v1"
    let conversations = [official, gateway].map { connection in
      AIConversation(
        scope: .general, connectionProfileID: connection.id,
        messages: [
          .init(
            role: .assistant, content: "示例", model: "gpt-6-luna",
            tokenUsage: .init(promptTokens: 1000, completionTokens: 100, totalTokens: 1100))
        ])
    }
    let ledger = AIUsageLedgerService()
    let summary = ledger.summarize(conversations: conversations, connections: [official, gateway])
    XCTAssertEqual(summary.allTime.requestCount, 2)
    XCTAssertEqual(summary.allTime.estimatedCostUSD, 0.00015, accuracy: 0.00000001)
    XCTAssertEqual(ledger.summarize(conversations: conversations).allTime.estimatedCostUSD, 0)

    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "短文", bodyMarkdown: "晨光。")
    let descriptor = AIModelDescriptor(
      id: official.config.model, inputPricePerMillionUSD: 0.10, outputPricePerMillionUSD: 0.50)
    let estimate = AIBatchMaintenanceCostEstimator().estimate(
      drafts: Array(repeating: draft, count: 1_050), operation: .metadata,
      profile: profile, modelID: descriptor.id, descriptor: descriptor, config: official.config)
    XCTAssertGreaterThan(estimate.estimatedInputTokens, 272_000)
    let prompt = Double(estimate.estimatedInputTokens) * 0.10
    XCTAssertEqual(
      try XCTUnwrap(estimate.estimatedCostUSDLow),
      (prompt + Double(estimate.estimatedOutputTokensLow) * 0.50) / 1_000_000, accuracy: 1e-9)
    XCTAssertEqual(
      try XCTUnwrap(estimate.estimatedCostUSDHigh),
      (prompt + Double(estimate.estimatedOutputTokensHigh) * 0.50) / 1_000_000, accuracy: 1e-9)
    let longRequest = AIUsageLedgerService.estimatedCostUSD(
      modelID: descriptor.id, promptTokens: 272_001, completionTokens: 1000,
      descriptor: descriptor, config: official.config)
    XCTAssertEqual(try XCTUnwrap(longRequest), 0.0551502, accuracy: 1e-9)
    XCTAssertFalse(
      AIBatchMaintenanceCostEstimator().estimate(
        drafts: [draft], operation: .metadata, profile: profile,
        modelID: gateway.config.model, config: gateway.config
      ).hasPricingMetadata)
  }

  private func fixtureTransport(_ text: String) throws -> RecordingAIChatTransport {
    RecordingAIChatTransport(
      data: try JSONSerialization.data(withJSONObject: [
        "model": "gpt-6-luna", "choices": [["message": ["role": "assistant", "content": text]]],
      ]), statusCode: 200)
  }

  private func assertLunaRequest(_ request: URLRequest?, containing text: String) throws {
    let sent = try XCTUnwrap(request)
    XCTAssertEqual(sent.url?.host, "api.openai.com")
    XCTAssertEqual(sent.url?.path, "/v1/chat/completions")
    let data = try XCTUnwrap(sent.httpBody)
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(body["model"] as? String, "gpt-6-luna")
    XCTAssertEqual(body["reasoning_effort"] as? String, "none")
    XCTAssertEqual(body["max_completion_tokens"] as? Int, 2_048)
    XCTAssertNil(body["max_tokens"])
    let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
    let prompt = messages.compactMap { $0["content"] as? String }.joined()
    XCTAssertTrue(prompt.contains(text))
  }

  func testPublishingReviewSendsTheSelectedModelForCustomModelsAndGateways() async throws {
    let configurations = [
      AIProviderConfig(
        preset: .openAICompatible,
        baseURL: "https://api.openai.com/v1",
        model: "selected-review-model",
        requiresAPIKey: false
      ),
      AIProviderConfig(
        preset: .openAICompatible,
        baseURL: "https://gateway.example.com/v1",
        model: "gpt-4.1-mini",
        requiresAPIKey: false
      ),
    ]
    for config in configurations {
      let transport = RecordingAIChatTransport(
        data: Data(#"{"choices":[{"message":{"role":"assistant","content":"审稿完成。"}}]}"#.utf8),
        statusCode: 200
      )
      let service = AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport))
      let profile = SiteProfile.defaultProfile
      let draft = ArticleDraft(
        siteProfileID: profile.id,
        title: "模型选择回归",
        bodyMarkdown: "已有证据的文章正文。"
      )

      _ = try await service.perform(
        AIPublishingActionRequest(kind: .publishingReadiness, draft: draft, profile: profile),
        config: config,
        apiKey: nil
      )

      let request = await transport.capturedRequest()
      let capturedRequest = try XCTUnwrap(request)
      let payload = try XCTUnwrap(
        JSONSerialization.jsonObject(with: XCTUnwrap(capturedRequest.httpBody)) as? [String: Any]
      )
      XCTAssertEqual(payload["model"] as? String, config.model)
      XCTAssertEqual(capturedRequest.url?.host, URL(string: config.baseURL)?.host)
    }
  }
}
