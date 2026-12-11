import XCTest

@testable import PublishingAICore

final class AIDataSharingConsentStoreTests: XCTestCase {
  private var suiteName: String!
  private var defaults: UserDefaults!

  override func setUp() {
    super.setUp()
    suiteName = "AIDataSharingConsentStoreTests.\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suiteName)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
    defaults = nil
    suiteName = nil
    super.tearDown()
  }

  func testRemoteProviderRequiresExplicitConsentAndCanBeRevoked() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )

    XCTAssertEqual(config.dataSharingDestination, "api.custom-ai.com")
    XCTAssertFalse(store.presentation(for: config).isGranted)

    store.grant(for: config)
    XCTAssertTrue(store.presentation(for: config).isGranted)

    store.revoke(for: config)
    XCTAssertFalse(store.presentation(for: config).isGranted)
  }

  func testFreshInstallWithoutGrantStartsWithRemoteMasterDisabled() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )

    XCTAssertFalse(store.isRemoteAIEnabled)
    let presentation = store.presentation(for: config)
    XCTAssertFalse(presentation.isGranted)
    XCTAssertFalse(presentation.hasDestinationGrant)
    XCTAssertFalse(presentation.isRemoteAIEnabled)
  }

  func testExistingDestinationGrantMakesMissingRemoteMasterKeyEnabled() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )
    defaults.set(
      [config.dataSharingConsentIdentifier], forKey: AIDataSharingConsentStore.defaultStorageKey)

    XCTAssertTrue(store.isRemoteAIEnabled)
    XCTAssertTrue(store.presentation(for: config).isGranted)
  }

  func testRevokingLastLegacyGrantDoesNotDisableRemoteMasterSwitch() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )
    defaults.set(
      [config.dataSharingConsentIdentifier],
      forKey: AIDataSharingConsentStore.defaultStorageKey
    )
    XCTAssertTrue(store.isRemoteAIEnabled)

    store.revoke(for: config)

    XCTAssertTrue(store.isRemoteAIEnabled)
    XCTAssertFalse(store.presentation(for: config).isGranted)
  }

  func testRemoteMasterOffBlocksTransportEligibilityButPreservesGrantAndRestoresIt() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let remote = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )
    let local = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "llama3.1",
      requiresAPIKey: false
    )
    XCTAssertTrue(store.grant(for: remote))
    XCTAssertTrue(store.presentation(for: remote).isGranted)

    store.setRemoteAIEnabled(false)
    let disabledRemotePresentation = store.presentation(for: remote)
    XCTAssertFalse(disabledRemotePresentation.isGranted)
    XCTAssertFalse(disabledRemotePresentation.isRemoteAIEnabled)
    XCTAssertTrue(disabledRemotePresentation.hasDestinationGrant)
    XCTAssertTrue(store.presentation(for: local).isGranted)

    store.setRemoteAIEnabled(true)
    XCTAssertTrue(store.presentation(for: remote).isGranted)
  }

  func testRemoteMasterOffWithoutDestinationGrantHasNoRetainedGrant() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let remote = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )

    store.setRemoteAIEnabled(false)

    let presentation = store.presentation(for: remote)
    XCTAssertFalse(presentation.isGranted)
    XCTAssertFalse(presentation.hasDestinationGrant)
    XCTAssertFalse(presentation.isRemoteAIEnabled)
  }

  func testDestinationGrantCannotReenableExplicitlyDisabledRemoteMaster() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )
    store.setRemoteAIEnabled(false)
    XCTAssertTrue(store.grant(for: config))
    XCTAssertFalse(store.presentation(for: config).isGranted)
    store.setRemoteAIEnabled(true)
    XCTAssertTrue(store.presentation(for: config).isGranted)
  }

  func testConsentDoesNotCarryAcrossRemoteDestinations() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let customAI = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.custom-ai.com/v1",
      model: "custom-model",
      requiresAPIKey: true
    )
    let openAI = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.com/v1",
      model: "gpt-4.1-mini",
      requiresAPIKey: true
    )

    store.grant(for: customAI)

    XCTAssertTrue(store.presentation(for: customAI).isGranted)
    XCTAssertFalse(store.presentation(for: openAI).isGranted)
  }

  func testLoopbackProviderDoesNotRequireThirdPartyConsent() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "llama3.1",
      requiresAPIKey: false
    )

    let presentation = store.presentation(for: config)
    XCTAssertEqual(presentation.destinationState, .local)
    XCTAssertFalse(presentation.requiresConsent)
    XCTAssertTrue(presentation.isGranted)
  }

  func testRetiredAccountConnectionCannotGrantConsentOrMutateLegacyPreferences() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(preset: .codexAppServer)
    let oldBindingKey = "AIDataSharingConsent.codexAccountBindingDigest.v1"
    defaults.set("retained-account-digest", forKey: oldBindingKey)
    defaults.set(
      [config.dataSharingConsentIdentifier],
      forKey: AIDataSharingConsentStore.defaultStorageKey
    )
    store.setRemoteAIEnabled(true)
    let before = defaults.dictionaryRepresentation() as NSDictionary

    XCTAssertFalse(store.presentation(for: config).isGranted)
    XCTAssertFalse(store.grant(for: config))
    store.revoke(for: config)

    XCTAssertFalse(store.presentation(for: config).isGranted)
    XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before)
  }

  func testEmptyDestinationIsUnconfiguredInsteadOfLocalOrGranted() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "",
      model: "",
      requiresAPIKey: true
    )

    let presentation = store.presentation(for: config)

    XCTAssertEqual(presentation.destination, "")
    XCTAssertEqual(presentation.destinationState, .unconfigured)
    XCTAssertFalse(presentation.requiresConsent)
    XCTAssertFalse(presentation.isGranted)
    XCTAssertFalse(store.grant(for: config))
  }

  func testLoopbackEndpointRequiringAPIKeyIsClassifiedAsRemoteAndRequiresConsent() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://localhost:8443/v1",
      model: "proxy-model",
      requiresAPIKey: true
    )

    let before = store.presentation(for: config)
    XCTAssertEqual(before.destinationState, .remote)
    XCTAssertTrue(before.requiresConsent)
    XCTAssertFalse(before.isGranted)

    XCTAssertTrue(store.grant(for: config))
    XCTAssertTrue(store.presentation(for: config).isGranted)
  }

  func testConcurrentGrantsAndPresentationsRemainConsistent() {
    let store = AIDataSharingConsentStore(defaults: defaults)
    let configs = (0..<8).map { index in
      AIProviderConfig(
        preset: .custom,
        baseURL: "https://provider-\(index).example.com/v1",
        model: "model-\(index)",
        requiresAPIKey: true
      )
    }
    DispatchQueue.concurrentPerform(iterations: configs.count) { index in
      _ = store.grant(for: configs[index])
      _ = store.presentation(for: configs[index])
    }
    XCTAssertTrue(store.isRemoteAIEnabled)
    for config in configs {
      XCTAssertTrue(store.presentation(for: config).isGranted)
    }
  }
}
