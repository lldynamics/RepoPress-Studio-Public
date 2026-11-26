import Foundation
import XCTest

@testable import PublishingAICore

final class AIRetiredAccountConnectionTests: XCTestCase {
  func testSavedAccountProfileRoundTripsWithoutConversionOrFieldChanges() throws {
    let payload = Data(
      #"{"id":"11111111-2222-3333-4444-555555555555","name":"Saved account","allowsLegacyCredentialFallback":true,"config":{"preset":"codexAppServer","baseURL":"http://127.0.0.1/__repopress_codex_app_server__","model":"saved-model","requiresAPIKey":false,"advancedSettings":{"systemPrompt":"saved prompt","reasoningPreference":"high","reasoningEffortOverride":"xhigh","fallbackProfileID":"22222222-3333-4444-5555-666666666666"}}}"#
        .utf8)
    let profile = try JSONDecoder().decode(AIConnectionProfile.self, from: payload)
    let encoded = try JSONEncoder().encode(profile)
    let decodedAgain = try JSONDecoder().decode(AIConnectionProfile.self, from: encoded)

    XCTAssertEqual(decodedAgain, profile)
    XCTAssertEqual(profile.config.preset.rawValue, "codexAppServer")
    XCTAssertEqual(profile.config.baseURL, "http://127.0.0.1/__repopress_codex_app_server__")
    XCTAssertEqual(profile.config.model, "saved-model")
    XCTAssertFalse(profile.config.requiresAPIKey)
    XCTAssertEqual(profile.config.advancedSettings?.reasoningEffortOverride, "xhigh")
    XCTAssertTrue(profile.config.usesCodexAppServer)
    XCTAssertFalse(AIProviderPreset.allCases.contains(.codexAppServer))
    XCTAssertFalse(AIConnectionProfile.templates.contains { $0.config.isRetiredAccountConnection })
    XCTAssertNil(AIProviderSetupGuide.guide(for: profile.config))
  }

  func testHistoricalSentinelsRemainUnconvertedAndCannotBecomeLocal() throws {
    for endpoint in [
      "codex-app-server://chatgpt",
      AIProviderPreset.codexAppServer.defaultBaseURL,
    ] {
      let config = AIProviderConfig(
        preset: .custom, baseURL: endpoint, model: "saved-model", requiresAPIKey: false)
      let restored = try JSONDecoder().decode(
        AIProviderConfig.self, from: JSONEncoder().encode(config))
      XCTAssertEqual(restored, config)
      XCTAssertEqual(restored.preset, .custom)
      XCTAssertTrue(restored.isRetiredAccountConnection)
      XCTAssertFalse(restored.usesCodexAppServer)
      XCTAssertFalse(restored.isLocalEndpoint)
      XCTAssertNil(restored.chatCompletionsURL)
      XCTAssertEqual(
        AIConnectionEndpointValidation.validate(config: restored), .retiredAccountConnection)
      XCTAssertNil(
        restored.applyingDetectedLocalEngine(
          baseURL: "http://127.0.0.1:11434/v1", model: "local-model"))
    }
  }

  func testEveryRequestEntryPointRejectsRetiredProfilesBeforeTransport() async throws {
    let transport = RetiredConnectionRecordingTransport()
    let client = AIChatCompletionClient(transport: transport)
    let discovery = AIModelDiscoveryService(transport: transport)
    let request = AIChatCompletionRequest(
      model: "saved-model", messages: [AIChatMessage(role: "user", content: "synthetic")],
      maximumOutputTokens: 8)
    let local = AIProviderConfig(
      preset: .local, baseURL: "http://127.0.0.1:11434/v1", model: "local-model",
      requiresAPIKey: false)
    let preparedComplete = try client.prepareRequest(
      request, config: local, purpose: .connectionTest, mode: .nonStreaming)
    let preparedStream = try client.prepareRequest(
      request, config: local, purpose: .interactiveChat, mode: .streaming)

    for config in retiredConfigurations {
      for mode in [AIChatTransportMode.nonStreaming, .streaming] {
        XCTAssertThrowsError(
          try client.prepareRequest(
            request, config: config, purpose: .connectionTest, mode: mode)
        ) { error in
          XCTAssertEqual(error as? AIChatCompletionClientError, .retiredAccountConnection)
        }
      }
      await expectRetired {
        _ = try await client.complete(request: request, config: config, apiKey: "synthetic-key")
      }
      await expectRetired {
        _ = try await client.stream(request: request, config: config, apiKey: "synthetic-key")
      }
      await expectRetired {
        _ = try await client.completePrepared(
          preparedComplete, config: config, apiKey: "synthetic-key")
      }
      await expectRetired {
        _ = try await client.streamPrepared(
          preparedStream, config: config, apiKey: "synthetic-key")
      }
      await expectRetired {
        _ = try await AIConnectionTestService(client: client).testConnection(
          config: config, apiKey: "synthetic-key")
      }
      await expectRetired {
        _ = try await AIProviderCapabilityProbeService(client: client).probe(
          config: config, apiKey: "synthetic-key", capabilities: [.chat, .streamingResponse])
      }
      XCTAssertNil(discovery.modelsEndpointURL(for: config))
      do {
        _ = try await discovery.discoverModels(for: config, apiKey: "synthetic-key")
        XCTFail("Retired profile must not discover models")
      } catch {
        XCTAssertEqual(error as? AIModelDiscoveryError, .unsupportedProvider)
      }
    }
    let calls = await transport.callCount
    XCTAssertEqual(calls, 0)
  }

  func testPersistedConsentBindingsCredentialsAndPreferencesRemainUntouched() throws {
    let suiteName = "AIRetiredAccountConnectionTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(["codexAppServer|chatgpt"], forKey: AIDataSharingConsentStore.defaultStorageKey)
    defaults.set(true, forKey: AIDataSharingConsentStore.defaultRemoteAIEnabledStorageKey)
    defaults.set(
      "synthetic-old-binding", forKey: "AIDataSharingConsent.codexAccountBindingDigest.v1")
    defaults.set(Data("synthetic-credential".utf8), forKey: "fixture.savedCredential")
    defaults.set(
      ["profile": "saved-account", "model": "saved-model"], forKey: "fixture.preferences")
    let before = try XCTUnwrap(defaults.persistentDomain(forName: suiteName)) as NSDictionary
    let store = AIDataSharingConsentStore(defaults: defaults)

    for config in retiredConfigurations {
      let presentation = store.presentation(for: config)
      XCTAssertFalse(presentation.isGranted)
      XCTAssertFalse(presentation.requiresAccountReauthorization)
      XCTAssertFalse(store.grant(for: config))
      store.revoke(for: config)
    }
    let after = try XCTUnwrap(defaults.persistentDomain(forName: suiteName)) as NSDictionary
    XCTAssertEqual(after, before)
  }

  func testSavedSupportedEvidenceCannotReactivateRetiredCapabilities() {
    let now = Date(timeIntervalSince1970: 100)
    for var config in retiredConfigurations {
      let key = AIProviderCapabilityCacheKey(config: config)
      config.capabilityProbeEvidence = Dictionary(
        uniqueKeysWithValues:
          AIProviderCapabilityProbeKind.allCases.map {
            (
              $0,
              AIProviderCapabilityProbeEvidence(
                key: key, capability: $0, outcome: .supported, observedAt: now,
                expiresAt: now.addingTimeInterval(60))
            )
          })
      for capability in AIProviderCapability.allCases {
        XCTAssertEqual(config.capabilitySupport(for: capability, at: now), .unsupported)
      }
      for capability in AIProviderProtocolCapability.allCases {
        XCTAssertEqual(config.capabilitySupport(for: capability, at: now), .unsupported)
      }
    }
  }

  private var retiredConfigurations: [AIProviderConfig] {
    [
      AIProviderConfig(preset: .codexAppServer),
      AIProviderConfig(
        preset: .codexAppServer, baseURL: "http://127.0.0.1:11434/v1",
        model: "saved-model", requiresAPIKey: false),
      AIProviderConfig(
        preset: .codexAppServer, baseURL: "https://example.invalid/v1",
        model: "saved-model", requiresAPIKey: true),
      AIProviderConfig(
        preset: .custom, baseURL: "codex-app-server://chatgpt",
        model: "saved-model", requiresAPIKey: false),
      AIProviderConfig(
        preset: .custom, baseURL: AIProviderPreset.codexAppServer.defaultBaseURL,
        model: "saved-model", requiresAPIKey: false),
    ]
  }

  private func expectRetired(_ operation: () async throws -> Void) async {
    do {
      try await operation()
      XCTFail("Retired profile must fail before a request")
    } catch {
      XCTAssertEqual(error as? AIChatCompletionClientError, .retiredAccountConnection)
    }
  }
}

private actor RetiredConnectionRecordingTransport: AIChatStreamingTransport,
  AIModelDiscoveryTransport
{
  private(set) var callCount = 0

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    callCount += 1
    throw URLError(.unsupportedURL)
  }

  func lines(for request: URLRequest) async throws -> (
    AsyncThrowingStream<String, Error>, URLResponse
  ) {
    callCount += 1
    throw URLError(.unsupportedURL)
  }
}
