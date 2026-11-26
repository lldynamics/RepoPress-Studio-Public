import Foundation
import PublishingAICore
import XCTest

final class AIProviderRequestPurposeTests: XCTestCase {
  func testRequestPurposesPreserveExplicitOrderAndRawValues() {
    let purposes: [AIProviderRequestPurpose] = [
      .interactiveChat,
      .utilityTask,
      .connectionTest,
      .capabilityProbe,
    ]

    XCTAssertEqual(
      purposes.map(\.rawValue),
      [
        "interactive_chat",
        "utility_task",
        "connection_test",
        "capability_probe",
      ]
    )
    XCTAssertEqual(purposes.count, 4)
  }

  func testRequestPurposesRoundTripThroughCanonicalJSON() throws {
    let purposes: [AIProviderRequestPurpose] = [
      .interactiveChat,
      .utilityTask,
      .connectionTest,
      .capabilityProbe,
    ]
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    for purpose in purposes {
      let encoded = try encoder.encode(purpose)
      XCTAssertEqual(
        String(decoding: encoded, as: UTF8.self),
        "\"\(purpose.rawValue)\"",
        purpose.rawValue
      )
      XCTAssertEqual(
        try decoder.decode(AIProviderRequestPurpose.self, from: encoded),
        purpose
      )
    }
  }

  func testDeepSeekNoninteractivePurposesKeepTheirConservativeWireOptions() throws {
    let config = AIProviderConfig(
      preset: .deepSeek,
      baseURL: AIProviderPreset.deepSeek.defaultBaseURL,
      model: AIProviderPreset.deepSeek.defaultModel,
      requiresAPIKey: false,
      advancedSettings: AIProviderAdvancedSettings(
        systemPrompt: "Interactive preference.",
        temperature: 0.8,
        maximumOutputTokens: 1_234,
        reasoningPreference: .high
      )
    )
    let completion = AIChatCompletionRequest(
      model: config.model,
      messages: [AIChatMessage(role: "user", content: "Reply only OK.")],
      temperature: 0.2,
      maximumOutputTokens: 8
    )
    let client = AIChatCompletionClient()
    let purposes: [AIProviderRequestPurpose] = [.utilityTask, .connectionTest, .capabilityProbe]

    for purpose in purposes {
      let prepared = try client.prepareRequest(
        completion, config: config, purpose: purpose, mode: .nonStreaming)
      let payload = try XCTUnwrap(
        JSONSerialization.jsonObject(with: prepared.encodedBody) as? [String: Any])
      let thinking = try XCTUnwrap(payload["thinking"] as? [String: Any])
      XCTAssertEqual(prepared.purpose, purpose)
      XCTAssertEqual(thinking["type"] as? String, "disabled", purpose.rawValue)
      XCTAssertNil(payload["reasoning_effort"], purpose.rawValue)
      XCTAssertNil(payload["temperature"], purpose.rawValue)
      XCTAssertEqual(payload["max_tokens"] as? Int, 8, purpose.rawValue)
      XCTAssertEqual(prepared.normalizedRequest.messages, completion.messages, purpose.rawValue)
    }
  }

  func testConversationReasoningLevelsDoNotSupplyOptionsForOtherProviders() {
    var config = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: AIProviderPreset.openAICompatible.defaultBaseURL,
      model: AIProviderPreset.openAICompatible.defaultModel
    )

    for preference in AIProviderReasoningPreference.allCases {
      config.advancedSettings = AIProviderAdvancedSettings(reasoningPreference: preference)
      for level in AIChatReasoningLevel.allCases {
        XCTAssertNil(level.requestOptions(for: config), "\(preference.rawValue)/\(level.rawValue)")
      }
    }
  }

  func testUnknownRequestPurposeRawValueFailsDecoding() {
    XCTAssertThrowsError(
      try JSONDecoder().decode(
        AIProviderRequestPurpose.self,
        from: Data("\"future_request_purpose\"".utf8)
      )
    )
  }
}
