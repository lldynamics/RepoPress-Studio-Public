import Foundation
import PublishingCoreSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingAICore

final class AISettingsFlowPresentationTests: XCTestCase {
  func testOnlyAPIAndLocalAreSelectableEvenWhileViewingALegacyAccount() {
    XCTAssertEqual(AIConnectionKind.primaryChoices(including: .apiKey), [.apiKey, .local])
    XCTAssertEqual(AIConnectionKind.primaryChoices(including: .local), [.apiKey, .local])
    XCTAssertEqual(
      AIConnectionKind.primaryChoices(including: .legacyAccount), [.apiKey, .local])
  }

  func testOfficialAndCompatibleProviderChoicesAreExplicitWithoutChangingConfig() {
    var config = AIProviderConfig(preset: .openAICompatible)
    config.applyPresetDefaults()
    XCTAssertEqual(
      AIProviderChoicePresentation.title(for: .openAICompatible, currentConfig: config),
      "OpenAI（官方服务）")
    let originalID = config.dataSharingConsentIdentifier
    config.baseURL = "https://gateway.example.invalid/v1"
    let customID = config.dataSharingConsentIdentifier
    XCTAssertNotEqual(customID, originalID)
    XCTAssertEqual(
      AIProviderChoicePresentation.title(for: .openAICompatible, currentConfig: config),
      "OpenAI 兼容接口（自定义地址）")
    XCTAssertEqual(config.dataSharingConsentIdentifier, customID)
    XCTAssertEqual(AIProviderChoicePresentation.title(for: .custom), "其他 OpenAI 兼容接口")
  }

  func testOfficialProvidersHideConnectionFieldsWhileCustomAndChangedGatewaysShowThem() {
    for preset in AIProviderPreset.allCases where preset != .codexAppServer {
      var config = AIProviderConfig(preset: preset)
      config.applyPresetDefaults()
      XCTAssertEqual(
        AIProviderFieldPresentation(config: config).showsConnectionFieldsByDefault,
        preset == .custom || preset == .local,
        "Unexpected default field visibility for \(preset)")
      config.baseURL = "https://gateway.example.com/v1"
      XCTAssertTrue(AIProviderFieldPresentation(config: config).showsConnectionFieldsByDefault)
    }
  }

  func testNondefaultCredentialRequirementRemainsVisibleForOfficialEndpoint() {
    var config = AIProviderConfig(preset: .deepSeek)
    config.applyPresetDefaults()
    config.requiresAPIKey = false
    XCTAssertTrue(AIProviderFieldPresentation(config: config).showsConnectionFieldsByDefault)
  }

  @MainActor
  func testFailedKeySavePreservesInputAndDoesNotContinue() {
    var input = "test-key-kept-on-failure"
    var continuations = 0
    let didSave = AIAPIKeySaveAction.perform(
      input: Binding(get: { input }, set: { input = $0 }), save: { false },
      continueSetup: { continuations += 1 })
    XCTAssertFalse(didSave)
    XCTAssertEqual(input, "test-key-kept-on-failure")
    XCTAssertEqual(continuations, 0)
  }

  @MainActor
  func testKeySaveConsumesInputOnlyOnSuccessAndContinuationIsExplicit() {
    var input = "  'test-key'  "
    var savedValues: [String] = []
    var continuations = 0
    let binding = Binding(get: { input }, set: { input = $0 })
    XCTAssertTrue(
      AIAPIKeySaveAction.perform(
        input: binding,
        save: {
          savedValues.append(input)
          return true
        },
        continueSetup: { continuations += 1 }))
    XCTAssertEqual(savedValues, ["test-key"])
    XCTAssertEqual(input, "")
    XCTAssertEqual(continuations, 1)
    input = "test-key-two"
    XCTAssertTrue(
      AIAPIKeySaveAction.perform(
        input: binding,
        save: {
          savedValues.append(input)
          return true
        }, continueSetup: nil))
    XCTAssertEqual(continuations, 1)
    XCTAssertEqual(input, "")
  }

  func testProviderPresetsDistinguishRetiredMetadataFromSelectableKinds() {
    XCTAssertEqual(AIConnectionKind(preset: .codexAppServer), .legacyAccount)
    XCTAssertEqual(AIConnectionKind(preset: .local), .local)
    XCTAssertEqual(AIConnectionKind(preset: .openAICompatible), .apiKey)
    XCTAssertEqual(AIConnectionKind(preset: .deepSeek), .apiKey)
    XCTAssertEqual(AIConnectionKind(preset: .openRouter), .apiKey)
    XCTAssertEqual(AIConnectionKind(preset: .custom), .apiKey)
  }

  func testWritingStyleDestinationUsesTheMergedAISubsection() {
    XCTAssertEqual(
      SettingsSubsection.section(for: .ai(.writingStyle)),
      .aiWritingStyle
    )
    XCTAssertEqual(SettingsSubsection.aiWritingStyle.tab, .ai)
    XCTAssertEqual(SettingsSubsection.aiSiteConnection.tab, .ai)
    XCTAssertEqual(SettingsSubsection.aiConnection.tab, .ai)
  }

  func testConnectionTestRequiresEndpointThenKeyThenConsent() {
    let consentRequired = AIDataSharingConsentPresentation(
      providerName: "Remote AI",
      destination: "api.example.com",
      destinationState: .remote,
      isGranted: false
    )
    let missingEndpoint = AIProviderConfig(
      preset: .custom,
      baseURL: "",
      model: "example-model",
      requiresAPIKey: true
    )
    let configured = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.example.com/v1",
      model: "example-model",
      requiresAPIKey: true
    )

    XCTAssertEqual(
      AIConnectionTestAvailability(
        config: missingEndpoint,
        tokenAvailability: KeychainTokenAvailability(hasToken: false),
        dataSharingConsent: consentRequired
      ),
      .missingBaseURL
    )
    XCTAssertEqual(
      AIConnectionTestAvailability(
        config: configured,
        tokenAvailability: KeychainTokenAvailability(hasToken: false),
        dataSharingConsent: consentRequired
      ),
      .missingAPIKey
    )
    XCTAssertEqual(
      AIConnectionTestAvailability(
        config: configured,
        tokenAvailability: KeychainTokenAvailability(hasToken: true),
        dataSharingConsent: consentRequired
      ),
      .consentRequired
    )

    let consentGranted = AIDataSharingConsentPresentation(
      providerName: "Remote AI",
      destination: "api.example.com",
      destinationState: .remote,
      isGranted: true
    )
    let ready = AIConnectionTestAvailability(
      config: configured,
      tokenAvailability: KeychainTokenAvailability(hasToken: true),
      dataSharingConsent: consentGranted
    )
    XCTAssertEqual(ready, .ready)
    XCTAssertTrue(ready.isEnabled)
  }

  func testLocalConnectionCanBeTestedWithoutAPIKeyOrRemoteConsent() {
    let localConfig = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "qwen2.5",
      requiresAPIKey: false
    )
    let localConsent = AIDataSharingConsentPresentation(
      providerName: "Local",
      destination: "127.0.0.1:11434",
      destinationState: .local,
      isGranted: true
    )

    XCTAssertEqual(
      AIConnectionTestAvailability(
        config: localConfig,
        tokenAvailability: KeychainTokenAvailability(hasToken: false),
        dataSharingConsent: localConsent
      ),
      .ready
    )
  }

  func testInvalidURLAndHTTPAPIKeyBlockConnectionTestingBeforeAnyRequest() {
    let consent = AIDataSharingConsentPresentation(
      providerName: "Remote AI",
      destination: "api.example.com",
      destinationState: .remote,
      isGranted: true
    )
    let malformed = AIProviderConfig(
      preset: .custom,
      baseURL: "not a valid URL",
      model: "model",
      requiresAPIKey: false
    )
    let credentialedHTTP = AIProviderConfig(
      preset: .custom,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "model",
      requiresAPIKey: true
    )

    XCTAssertEqual(
      AIConnectionTestAvailability(
        config: malformed,
        tokenAvailability: KeychainTokenAvailability(hasToken: false),
        dataSharingConsent: consent
      ),
      .invalidEndpoint(.invalidURL)
    )
    XCTAssertEqual(
      AIConnectionTestAvailability(
        config: credentialedHTTP,
        tokenAvailability: KeychainTokenAvailability(hasToken: true),
        dataSharingConsent: consent
      ),
      .invalidEndpoint(.insecureCredentialURL)
    )
  }

  func testLegacyAccountHasNoSettingsConnectionTestRegardlessOfCredentialOrConsentState() {
    var config = AIProviderConfig(preset: .codexAppServer)
    config.applyPresetDefaults()
    // Credential and consent values are fixture inputs; no credential store is accessed.
    for granted in [false, true] {
      let availability = AIConnectionTestAvailability(
        config: config,
        tokenAvailability: KeychainTokenAvailability(hasToken: granted),
        dataSharingConsent: AIDataSharingConsentPresentation(
          providerName: "Legacy account", destination: "Codex / ChatGPT",
          destinationState: .remote, isGranted: granted))
      XCTAssertEqual(availability, .legacyAccount)
      XCTAssertFalse(availability.isEnabled)
      XCTAssertEqual(availability.message, AIConnectionEntryPresentation.legacyMessage)
    }
  }

  func testLegacySetupCannotReportTestingOrReadiness() {
    for isTesting in [false, true] {
      let presentation = AIConnectionSetupPresentation.make(
        config: AIProviderConfig(preset: .codexAppServer),
        tokenAvailability: .init(hasToken: true),
        dataSharingConsent: AIDataSharingConsentPresentation(
          providerName: "Legacy", destination: "Codex / ChatGPT",
          destinationState: .remote, isGranted: true),
        report: nil, isTesting: isTesting)
      XCTAssertEqual(presentation.nextStep, .legacyAccount)
      XCTAssertEqual(presentation.title, AIConnectionEntryPresentation.legacyTitle)
      XCTAssertEqual(presentation.message, AIConnectionEntryPresentation.legacyMessage)
      XCTAssertNil(presentation.guide)
    }
  }

  func testLegacyAccountCandidateRemainsVisibleOnlyWhenAlreadyBoundToThatSite() {
    let legacy = AIConnectionProfile(
      name: "Old account", config: AIProviderConfig(preset: .codexAppServer))
    let otherLegacy = AIConnectionProfile(
      name: "Another old account", config: AIProviderConfig(preset: .codexAppServer))
    let api = AIConnectionProfile(name: "API", config: AIProviderConfig(preset: .deepSeek))
    let local = AIConnectionProfile(name: "Local", config: AIProviderConfig(preset: .local))
    let all = [legacy, otherLegacy, api, local]
    let existingBinding = AIConnectionEntryPresentation.siteCandidates(
      from: all, currentID: legacy.id)
    XCTAssertEqual(existingBinding.map(\.id), [legacy.id, api.id, local.id])
    let newBinding = AIConnectionEntryPresentation.siteCandidates(from: all, currentID: api.id)
    XCTAssertEqual(newBinding.map(\.id), [api.id, local.id])
    XCTAssertFalse(AIConnectionEntryPresentation.canBindToSite(legacy))
    XCTAssertFalse(AIConnectionEntryPresentation.canBindToSite(otherLegacy))
    XCTAssertTrue(AIConnectionEntryPresentation.canBindToSite(api))
    XCTAssertTrue(AIConnectionEntryPresentation.canBindToSite(local))
    XCTAssertEqual(all.count, 4)
  }

  func testLegacyPresentationPreservesIdentityStoredConfigurationAndCredentialFallback() throws {
    var config = AIProviderConfig(preset: .codexAppServer)
    config.applyPresetDefaults()
    config.model = "saved-account-model"
    config.requiresAPIKey = false
    let profile = AIConnectionProfile(
      name: "Saved account", config: config, allowsLegacyCredentialFallback: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let before = try encoder.encode(profile)
    let presentation = AIConnectionEntryPresentation(config: profile.config)
    XCTAssertTrue(presentation.isLegacyAccount)
    XCTAssertTrue(AIConnectionEntryPresentation.profileTitle(profile).contains(profile.name))
    XCTAssertTrue(AIConnectionEntryPresentation.profileTitle(profile).contains("旧版"))
    XCTAssertEqual(try encoder.encode(profile), before)
    XCTAssertEqual(try JSONDecoder().decode(AIConnectionProfile.self, from: before), profile)
    XCTAssertEqual(profile.config, config)
    XCTAssertTrue(profile.canUseLegacyCredentials)
    XCTAssertTrue(AIConnectionProfile.advancedTemplates.isEmpty)
  }

  func testEveryExistingAPIProviderAndLocalConnectionRemainNonLegacy() {
    for preset in AIProviderPreset.allCases where preset != .codexAppServer {
      let config = AIProviderConfig(preset: preset)
      XCTAssertFalse(AIConnectionEntryPresentation(config: config).isLegacyAccount, preset.rawValue)
      let profile = AIConnectionProfile(name: preset.rawValue, config: config)
      XCTAssertTrue(AIConnectionEntryPresentation.canBindToSite(profile), preset.rawValue)
      XCTAssertEqual(AIConnectionEntryPresentation.profileTitle(profile), profile.name)
    }
  }

  func testFirstSendConfirmationOnlyAppearsForUngrantedRemoteDestination() {
    XCTAssertTrue(
      AIChatDataSharingConsentPolicy.requiresConfirmation(
        AIDataSharingConsentPresentation(
          providerName: "ChatGPT",
          destination: "Codex / ChatGPT",
          destinationState: .remote,
          isGranted: false
        )
      )
    )
    XCTAssertFalse(
      AIChatDataSharingConsentPolicy.requiresConfirmation(
        AIDataSharingConsentPresentation(
          providerName: "ChatGPT",
          destination: "Codex / ChatGPT",
          destinationState: .remote,
          isGranted: true
        )
      )
    )
    XCTAssertFalse(
      AIChatDataSharingConsentPolicy.requiresConfirmation(
        AIDataSharingConsentPresentation(
          providerName: "Local",
          destination: "127.0.0.1:11434",
          destinationState: .local,
          isGranted: true
        )
      )
    )
  }

  func testKeychainFeedbackKeepsCredentialFailuresVisibleWithoutEchoingConnectionTests() {
    let failure = AIKeychainActionFeedback(message: "AI API Key 保存失败：访问被拒绝")
    XCTAssertEqual(failure?.message, "AI API Key 保存失败：访问被拒绝")
    XCTAssertEqual(failure?.isError, true)
    XCTAssertEqual(
      AIKeychainActionFeedback(message: "AI API Key 已保存到本地配置文件。")?.isError,
      false
    )
    XCTAssertNil(AIKeychainActionFeedback(message: "AI 连接测试失败：网络不可用"))
  }

  @MainActor
  func testAPIKeyConfigurationNavigationTargetsConnectionSection() {
    XCTAssertEqual(
      SettingsView.settingsDestination(for: .aiKey),
      .ai(.connection)
    )
  }

  @MainActor
  func testOnlyAPIKeyConnectionsNeedCredentialNavigation() {
    let codexConfig = AIProviderConfig(preset: .codexAppServer)
    let apiConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.example.com/v1",
      model: "example-model",
      requiresAPIKey: true
    )

    XCTAssertFalse(
      SettingsView.shouldOpenAIKeyConnection(
        for: codexConfig,
        tokenAvailability: KeychainTokenAvailability(hasToken: false)
      )
    )
    XCTAssertTrue(
      SettingsView.shouldOpenAIKeyConnection(
        for: apiConfig,
        tokenAvailability: KeychainTokenAvailability(hasToken: false)
      )
    )
  }

}
