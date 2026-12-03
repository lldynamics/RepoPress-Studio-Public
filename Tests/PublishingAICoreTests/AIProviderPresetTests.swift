import Foundation
import XCTest

@testable import PublishingAICore

final class AIProviderPresetTests: XCTestCase {
  func testNewPresetsHaveCorrectDefaults() {
    let presets: [AIProviderPreset] = [
      .anthropic,
      .gemini,
      .siliconFlow,
      .moonshot,
      .zhipu,
    ]

    for preset in presets {
      var config = AIProviderConfig(preset: preset)
      config.applyPresetDefaults()

      XCTAssertFalse(config.baseURL.isEmpty, "Preset \(preset) should have a default baseURL")
      XCTAssertFalse(config.model.isEmpty, "Preset \(preset) should have a default model")
      XCTAssertTrue(config.requiresAPIKey, "Preset \(preset) should require API key")
      XCTAssertNotNil(
        config.chatCompletionsURL, "Preset \(preset) should produce a valid chat completions URL")
    }
  }

  func testAnthropicAPIIdentification() {
    let anthropicConfig = AIProviderConfig(
      preset: .anthropic,
      baseURL: "https://api.anthropic.com/v1",
      model: "claude-sonnet-4-6",
      requiresAPIKey: true
    )
    XCTAssertTrue(anthropicConfig.usesAnthropicAPI)
    XCTAssertFalse(anthropicConfig.usesDeepSeekAPI)

    let customAnthropicConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.anthropic.com/v1",
      model: "claude-sonnet-4-6",
      requiresAPIKey: true
    )
    XCTAssertTrue(customAnthropicConfig.usesAnthropicAPI)
  }

  func testAnthropicPresetUsesActiveBaselineAndConservativeCompatibilityCapabilities() {
    XCTAssertEqual(AIProviderPreset.anthropic.defaultModel, "claude-sonnet-4-6")
    XCTAssertEqual(
      AIProviderPreset.anthropic.capabilitySupport(for: .reasoningControl),
      .unknown
    )
    XCTAssertEqual(
      AIProviderPreset.anthropic.capabilitySupport(for: .structuredOutput),
      .unknown
    )
  }

  func testAdvancedSettingsProxySerialization() throws {
    let settings = AIProviderAdvancedSettings(
      systemPrompt: "You are a helpful writing assistant.",
      temperature: 0.8,
      maximumOutputTokens: 2048,
      proxyURL: "http://127.0.0.1:7890"
    )

    let encoded = try JSONEncoder().encode(settings)
    let decoded = try JSONDecoder().decode(AIProviderAdvancedSettings.self, from: encoded)

    XCTAssertEqual(decoded.proxyURL, "http://127.0.0.1:7890")
    XCTAssertEqual(decoded.temperature, 0.8)
    XCTAssertEqual(decoded.maximumOutputTokens, 2048)
  }

  func testWritingStylePresetsHaveNonEmptyDefaults() {
    for preset in AIWritingStylePreset.allCases where preset != .custom {
      let config = AIWritingStyleConfig(preset: preset)
      XCTAssertFalse(config.tone.isEmpty, "Preset \(preset) should have a default tone")
      XCTAssertFalse(config.audience.isEmpty, "Preset \(preset) should have a default audience")
      XCTAssertFalse(
        config.summaryGuidance.isEmpty, "Preset \(preset) should have summary guidance")
      XCTAssertFalse(config.tagGuidance.isEmpty, "Preset \(preset) should have tag guidance")
      XCTAssertFalse(config.seoGuidance.isEmpty, "Preset \(preset) should have SEO guidance")
    }
  }

  func testIsLocalEndpointCoversExtendedLoopbackAndRejectsRemoteAndRetired() {
    let localURLs = [
      "http://127.0.0.1:11434/v1",
      "http://127.0.0.2:11434/v1",
      "http://localhost:1234/v1",
      "http://[::1]:8080/v1",
    ]
    for url in localURLs {
      let config = AIProviderConfig(preset: .local, baseURL: url, model: "llama3")
      XCTAssertTrue(config.isLocalEndpoint, "Expected \(url) to be treated as local")
    }

    let nonLocalURLs = [
      "http://127.0.0.256:11434/v1",
      "https://api.openai.com/v1",
      "http://192.168.1.10:11434/v1",
    ]
    for url in nonLocalURLs {
      let config = AIProviderConfig(preset: .custom, baseURL: url, model: "gpt-4o")
      XCTAssertFalse(config.isLocalEndpoint, "Expected \(url) not to be treated as local")
    }

    let retiredLocalHost = AIProviderConfig(
      preset: .codexAppServer,
      baseURL: "http://127.0.0.2:11434/v1",
      model: "codex"
    )
    XCTAssertFalse(retiredLocalHost.isLocalEndpoint)
  }
}
