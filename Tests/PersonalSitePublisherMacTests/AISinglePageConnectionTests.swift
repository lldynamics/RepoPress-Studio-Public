import PublishingAICore
import PublishingCoreSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class AISinglePageConnectionTests: XCTestCase {
  func testUnconfiguredProviderTemplatesDoNotAppearConfigured() {
    for preset in [AIProviderPreset.openAICompatible, .gemini, .deepSeek, .anthropic] {
      let profile = AIConnectionProfile.template(named: "Synthetic", preset: preset)
      XCTAssertEqual(
        AIConnectionConfigurationPresentation.state(
          for: profile.config, availability: .init(hasToken: false)),
        .missingCredential)
    }
  }

  func testSavedRemoteConfigurationDoesNotRequirePriorNetworkVerification() {
    let original = config()
    XCTAssertNil(original.capabilityProbeEvidence)
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(
        for: original, availability: .init(hasToken: true)),
      .configured)
    XCTAssertEqual(original, config(), "Classification must not change config or authorization")
  }

  func testLocalAndKeylessConnectionsDoNotInspectCredentials() {
    let local = AIConnectionProfile.template(named: "Synthetic local", preset: .local)
    var keylessConfig = config()
    keylessConfig.requiresAPIKey = false
    let keyless = AIConnectionProfile(name: "Synthetic keyless", config: keylessConfig)
    var reads: [UUID] = []
    let states = AIConnectionConfigurationPresentation.states(for: [local, keyless]) {
      reads.append($0)
      return .init(hasToken: false)
    }
    XCTAssertTrue(reads.isEmpty)
    XCTAssertEqual(states[local.id], .configured)
    XCTAssertEqual(states[keyless.id], .configured)
  }

  func testIncompleteAndInaccessibleCredentialsRemainDistinguishable() {
    let config = config()
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(for: config, availability: nil),
      .credentialStatusUnknown)
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(
        for: config, availability: .init(hasToken: false)), .missingCredential)
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(
        for: config, availability: .init(hasToken: false, accessFailureMessage: "Synthetic locked")),
      .credentialAccessFailed)
  }

  func testInvalidAddressAndMissingModelRemainRepairableWithoutRequests() {
    var invalid = config()
    invalid.baseURL = "http://remote.example.invalid/v1"
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(
        for: invalid, availability: .init(hasToken: true)), .invalidEndpoint)
    invalid.baseURL = ""
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(for: invalid, availability: nil), .missingEndpoint
    )
    var missingModel = config()
    missingModel.model = "  "
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(
        for: missingModel, availability: .init(hasToken: true)), .missingModel)
    let retired = AIProviderConfig(preset: .codexAppServer)
    XCTAssertEqual(
      AIConnectionConfigurationPresentation.state(
        for: retired, availability: .init(hasToken: true)), .retired)
  }

  func testConfiguredInventoryPreservesAllProfilesAndDoesNotFabricateReadyEntries() {
    let saved = AIConnectionProfile(name: "Saved", config: config())
    let empty = AIConnectionProfile.template(named: "New", preset: .custom)
    let unused = AIConnectionProfile.template(named: "Unused Gemini", preset: .gemini)
    let original = [saved, empty, unused]
    var inspected: [UUID] = []
    let states = AIConnectionConfigurationPresentation.states(for: original) { id in
      inspected.append(id)
      return .init(hasToken: id == saved.id)
    }
    XCTAssertEqual(original.filter { states[$0.id]?.isConfigured == true }, [saved])
    XCTAssertEqual(original.filter { states[$0.id]?.isConfigured == false }, [empty, unused])
    XCTAssertEqual(Set(inspected), [saved.id, unused.id])
    XCTAssertEqual(states.count, original.count)
    XCTAssertEqual(empty.config.baseURL, "")
    XCTAssertEqual(empty.config.model, "")
  }

  @MainActor
  func testConnectionCardsRespectDeferredSelectionAndRejectUnknownIDs() {
    let first = AIConnectionProfile(name: "First", config: config())
    let second = AIConnectionProfile(name: "Second", config: config())
    var current = first.id
    var requested: [UUID] = []
    let grid = AIConnectionSelectionGrid(
      profiles: [first, second],
      selection: Binding(get: { current }, set: { requested.append($0) }))
    XCTAssertTrue(requested.isEmpty)
    grid.selectConnection(first.id)
    grid.selectConnection(UUID())
    XCTAssertTrue(requested.isEmpty)
    grid.selectConnection(second.id)
    XCTAssertEqual(requested, [second.id])
    XCTAssertEqual(grid.selection.wrappedValue, first.id)
    current = second.id
    XCTAssertEqual(grid.selection.wrappedValue, second.id)
  }

  func testAliasChangesOnlyDisplayNameAndRejectsEmptyNames() throws {
    let original = AIConnectionProfile(
      name: "Original", config: config(), allowsLegacyCredentialFallback: false)
    let renamed = try XCTUnwrap(
      AIConnectionManagementPresentation.renamed(original, to: "  Work API  "))
    XCTAssertEqual(renamed.name, "Work API")
    XCTAssertEqual(renamed.id, original.id)
    XCTAssertEqual(renamed.config, original.config)
    XCTAssertEqual(renamed.allowsLegacyCredentialFallback, original.allowsLegacyCredentialFallback)
    XCTAssertNil(AIConnectionManagementPresentation.renamed(original, to: "  "))
  }

  func testDeletionReviewRejectsChangedTargetStorageAndUsage() {
    let original = AIConnectionProfile(name: "Original", config: config())
    let review = AIConnectionDeletionReview(connection: original, storageMode: "keychain")
    XCTAssertTrue(
      review.matches(
        selectedID: original.id, connection: original, storageMode: "keychain", canDelete: true))
    XCTAssertFalse(
      review.matches(
        selectedID: UUID(), connection: original, storageMode: "keychain", canDelete: true))
    XCTAssertFalse(
      review.matches(
        selectedID: original.id, connection: nil, storageMode: "keychain", canDelete: true))
    XCTAssertFalse(
      review.matches(
        selectedID: original.id, connection: original, storageMode: "session", canDelete: true))
    XCTAssertFalse(
      review.matches(
        selectedID: original.id, connection: original, storageMode: "keychain", canDelete: false))
    var changed = original
    changed.config.baseURL = "https://changed.example.invalid/v1"
    XCTAssertFalse(
      review.matches(
        selectedID: original.id, connection: changed, storageMode: "keychain", canDelete: true))
    changed = original
    changed.name = "Renamed in another window"
    XCTAssertFalse(
      review.matches(
        selectedID: original.id, connection: changed, storageMode: "keychain", canDelete: true))
  }

  func testDeletionExplanationIncludesSiteAndConversationReferences() {
    let blocked = AIConnectionManagementPresentation.deletionRestriction(
      isRetired: false, connectionCount: 5, siteNames: ["Site A"], conversationCount: 2)
    XCTAssertTrue(blocked?.contains("Site A") == true)
    XCTAssertTrue(blocked?.contains("2") == true)
    XCTAssertTrue(blocked?.contains("已归档") == true)
    XCTAssertNotNil(
      AIConnectionManagementPresentation.deletionRestriction(
        isRetired: false, connectionCount: 1, siteNames: [], conversationCount: 0))
    XCTAssertNil(
      AIConnectionManagementPresentation.deletionRestriction(
        isRetired: false, connectionCount: 2, siteNames: [], conversationCount: 0))
  }

  func testCredentialFeedbackIsEmptyUntilAnExplicitOperationAndCannotCrossConnections() {
    let unopened: AIConnectionScopedFeedback? = nil
    XCTAssertNil(unopened?.message(for: "first"))
    let first = AIConnectionScopedFeedback(
      identity: "first", message: "Synthetic operation failed")
    XCTAssertEqual(first.message(for: "first"), "Synthetic operation failed")
    XCTAssertNil(first.message(for: "second"))
    XCTAssertNil(first.message(for: "first-new-endpoint"))
    let saved = AIConnectionScopedFeedback(identity: "first", message: nil)
    XCTAssertNil(saved.message(for: "first"))
  }

  func testDraftSwitchCannotFollowAChangedOrMissingConnection() {
    let target = UUID()
    let request = AIConnectionDraftSwitch(sourceIdentity: "original", targetID: target)
    XCTAssertTrue(request.matches(sourceIdentity: "original", availableIDs: [target]))
    XCTAssertFalse(request.matches(sourceIdentity: "changed", availableIDs: [target]))
    XCTAssertFalse(request.matches(sourceIdentity: "original", availableIDs: []))
  }

  func testAutomaticDiscoveryIntentIsOneShotAndBoundToTheEndpoint() {
    let id = UUID()
    let intent = AIAutomaticModelDiscoveryIntent(connectionID: id, config: config())
    var state = AIAutomaticModelDiscoveryState()
    XCTAssertFalse(state.consume(nil, identity: intent.identity, isReady: true))
    XCTAssertFalse(state.consume(intent, identity: intent.identity, isReady: false))
    XCTAssertFalse(state.consume(intent, identity: "another", isReady: true))
    XCTAssertTrue(state.consume(intent, identity: intent.identity, isReady: true))
    XCTAssertFalse(state.consume(intent, identity: intent.identity, isReady: true))
    let next = AIAutomaticModelDiscoveryIntent(connectionID: id, config: config())
    XCTAssertTrue(state.consume(next, identity: next.identity, isReady: true))
  }

  func testReviewRequiresRemoteDestinationAndNeverRepresentsAnExistingGrantAsMissing() {
    XCTAssertNotNil(AIConnectionConsentRequest.make(identity: "one", presentation: remote()))
    XCTAssertNil(
      AIConnectionConsentRequest.make(identity: "one", presentation: remote(granted: true)))
    XCTAssertNil(
      AIConnectionConsentRequest.make(
        identity: "local",
        presentation: .init(
          providerName: "Local", destination: "localhost", destinationState: .local,
          isGranted: true)))
    XCTAssertNil(
      AIConnectionConsentRequest.make(
        identity: "empty",
        presentation: .init(
          providerName: "Custom", destination: "", destinationState: .unconfigured,
          isGranted: false)))
  }

  func testReviewCannotAuthorizeAnotherConnectionOrChangedDestination() throws {
    let presentation = remote()
    let request = try XCTUnwrap(
      AIConnectionConsentRequest.make(identity: "one", presentation: presentation))
    XCTAssertTrue(request.matches(identity: "one", presentation: presentation))
    XCTAssertFalse(request.matches(identity: "two", presentation: presentation))
    XCTAssertFalse(
      request.matches(identity: "one", presentation: remote(destination: "second.example.com")))
    XCTAssertFalse(request.matches(identity: "one", presentation: remote(granted: true)))
  }

  func testModelChangesKeepReviewIdentityWhileConnectionAndEndpointChangesDoNot() {
    let connection = AIConnectionProfile(name: "Synthetic", config: config())
    let identity = AIConnectionConsentRequest.contextIdentity(for: connection)
    var changed = connection
    changed.config.model = "second-model"
    XCTAssertEqual(AIConnectionConsentRequest.contextIdentity(for: changed), identity)
    changed.config.baseURL = "https://api.example.com/another-path"
    XCTAssertNotEqual(AIConnectionConsentRequest.contextIdentity(for: changed), identity)
    changed = connection
    changed.id = UUID()
    XCTAssertNotEqual(AIConnectionConsentRequest.contextIdentity(for: changed), identity)
  }

  func testEndpointConsentSurvivesModelSwitchAndReloadButNotAnotherService() throws {
    let suite = "AISinglePageConnectionTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = AIDataSharingConsentStore(defaults: defaults)
    let original = config()
    XCTAssertFalse(store.presentation(for: original).isGranted)
    XCTAssertTrue(store.grant(for: original))
    var changed = original
    changed.model = "another-model"
    let reloaded = AIDataSharingConsentStore(defaults: defaults)
    XCTAssertTrue(reloaded.presentation(for: changed).isGranted)
    XCTAssertNil(
      AIConnectionConsentRequest.make(
        identity: "same", presentation: reloaded.presentation(for: changed)))
    changed.baseURL = "https://other.example.com/v1"
    XCTAssertFalse(reloaded.presentation(for: changed).isGranted)
    changed = original
    changed.baseURL = "https://api.example.com/v2"
    XCTAssertFalse(reloaded.presentation(for: changed).isGranted)
    reloaded.revoke(for: original)
    XCTAssertFalse(reloaded.presentation(for: original).isGranted)
  }

  @MainActor
  func testSavingOnlyOffersReviewAndFailedSavePreservesInput() {
    var input = "synthetic-key"
    var request: AIConnectionConsentRequest?
    let binding = Binding(get: { input }, set: { input = $0 })
    XCTAssertFalse(
      AIAPIKeySaveAction.perform(
        input: binding, save: { false },
        continueSetup: {
          XCTFail("A failed save must not open a consent review")
        }))
    XCTAssertEqual(input, "synthetic-key")
    XCTAssertTrue(
      AIAPIKeySaveAction.perform(
        input: binding, save: { true },
        continueSetup: {
          request = AIConnectionConsentRequest.make(
            identity: "synthetic", presentation: self.remote())
        }))
    XCTAssertEqual(input, "")
    XCTAssertNotNil(request)
    XCTAssertFalse(request?.presentation.isGranted ?? true)
  }

  private func config() -> AIProviderConfig {
    AIProviderConfig(
      preset: .custom, baseURL: "https://api.example.com/v1",
      model: "synthetic-model", requiresAPIKey: true)
  }

  private func remote(destination: String = "api.example.com", granted: Bool = false)
    -> AIDataSharingConsentPresentation
  {
    .init(
      providerName: "Synthetic provider", destination: destination, destinationState: .remote,
      isRemoteAIEnabled: granted, isGranted: granted)
  }
}
