import Foundation
import XCTest

@testable import PublishingAICore
@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchRetiredAccountConnectionTests: XCTestCase {
  func testSwitchingRetiredConnectionWithStaleHTTPSInlineConfigPreservesLegacyKey() throws {
    let directory = try temporaryDirectoryURL(prefix: "RetiredAccountStaleInline")
    defer { try? FileManager.default.removeItem(at: directory) }
    let suiteName = "WorkbenchRetiredAccountConnectionTests.StaleInline.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tokenStore = KeychainTokenStore.inMemoryAI()
    let retired = AIConnectionProfile(
      name: "Retired account", config: AIProviderConfig(preset: .codexAppServer)
    )
    let replacement = AIConnectionProfile.template(named: "Local", preset: .local)
    let staleAPIConfig = AIProviderConfig(
      preset: .custom, baseURL: "https://retained.example.test/v1",
      model: "previous-api-model", requiresAPIKey: true
    )
    let profile = SiteProfile(
      name: "Site", aiConnectionProfileID: retired.id, aiProviderConfig: staleAPIConfig
    )
    var legacyProfile = profile
    legacyProfile.aiConnectionProfileID = nil
    try tokenStore.saveAIToken("retained-legacy-token", for: legacyProfile)
    try tokenStore.saveAIToken("retained-shared-token", forConnectionProfileID: retired.id)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(
        WorkbenchSnapshotLoadResult(
          snapshot: WorkbenchSnapshot(
            profiles: [profile], aiConnectionProfiles: [retired, replacement],
            activeProfileID: profile.id, drafts: [ArticleDraft.empty(profile: profile)],
            releaseRecords: []
          ))
      ),
      safeMode: true, knowledgeStartsAutomaticServices: false,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
    XCTAssertEqual(store.activeProfile.aiProviderConfig, staleAPIConfig)
    XCTAssertEqual(store.activeAIConnectionProfile.config, retired.config)

    XCTAssertTrue(store.selectAIConnectionProfile(replacement.id))
    XCTAssertFalse(store.selectAIConnectionProfile(retired.id))

    XCTAssertEqual(store.activeProfile.aiConnectionProfileID, replacement.id)
    XCTAssertEqual(try tokenStore.aiToken(for: legacyProfile), "retained-legacy-token")
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: retired.id), "retained-shared-token")
    XCTAssertEqual(store.aiConnectionProfile(for: retired.id), retired)
  }

  func testRetiredProfilesStayReadOnlyAndRejectRequestsWithoutTouchingCredentials() async throws {
    for preset in [AIProviderPreset.codexAppServer, .custom] {
      let directory = try temporaryDirectoryURL(prefix: "RetiredAccountConnection")
      defer { try? FileManager.default.removeItem(at: directory) }
      let suiteName = "WorkbenchRetiredAccountConnectionTests.\(UUID().uuidString)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
      defer { defaults.removePersistentDomain(forName: suiteName) }
      let tokenStore = KeychainTokenStore.inMemoryAI()
      let credentialURL = directory.appendingPathComponent("credentials.json")
      let credentialStore = AICredentialStore(
        keychainTokenStore: tokenStore,
        localFileURL: credentialURL,
        userDefaults: defaults,
        defaultMode: .localFile
      )
      let config = AIProviderConfig(
        preset: preset,
        baseURL: AIProviderPreset.codexAppServer.defaultBaseURL,
        model: "preserved-account-model",
        requiresAPIKey: true,
        advancedSettings: AIProviderAdvancedSettings(systemPrompt: "preserve preferences")
      )
      let connection = AIConnectionProfile(name: "Legacy account", config: config)
      let profile = SiteProfile(
        name: "Site", aiConnectionProfileID: connection.id, aiProviderConfig: config
      )
      try credentialStore.saveToken("retained-file-token", forConnectionProfileID: connection.id)
      try tokenStore.saveAIToken("retained-keychain-token", forConnectionProfileID: connection.id)
      let originalCredentials = try Data(contentsOf: credentialURL)
      let consentStore = AIDataSharingConsentStore(defaults: defaults)
      defaults.set("retained-binding", forKey: "AIDataSharingConsent.codexAccountBindingDigest.v1")
      let originalPreferences = defaults.dictionaryRepresentation() as NSDictionary
      let store = WorkbenchStore(
        persistence: WorkbenchPersistence(
          fileURL: directory.appendingPathComponent("workbench.json")),
        initialSnapshotSource: .preloaded(
          WorkbenchSnapshotLoadResult(
            snapshot: WorkbenchSnapshot(
              profiles: [profile], aiConnectionProfiles: [connection],
              activeProfileID: profile.id, drafts: [ArticleDraft.empty(profile: profile)],
              releaseRecords: []
            ))
        ),
        safeMode: true, knowledgeStartsAutomaticServices: false,
        keychainTokenStore: tokenStore, aiCredentialStore: credentialStore,
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
        aiDataSharingConsentStore: consentStore
      )

      let profilesBeforeCreation = store.aiConnectionProfiles
      let unsavedBeforeCreation = store.hasUnsavedChanges
      XCTAssertNil(
        store.createAIConnectionProfile(named: "Disabled account", preset: .codexAppServer))
      XCTAssertEqual(store.aiConnectionProfiles, profilesBeforeCreation)
      XCTAssertEqual(store.hasUnsavedChanges, unsavedBeforeCreation)
      XCTAssertFalse(
        FileManager.default.fileExists(
          atPath: directory.appendingPathComponent("workbench.json").path
        ))
      XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, originalPreferences)

      XCTAssertEqual(store.activeAIConnectionProfile.config, config)
      XCTAssertFalse(
        store.aiStore.aiKeyAvailability(forConnectionProfileID: connection.id).hasToken)
      XCTAssertThrowsError(try store.aiStore.settingsAPIKey(for: connection)) { error in
        XCTAssertEqual(error as? AIChatCompletionClientError, .retiredAccountConnection)
      }
      XCTAssertThrowsError(try store.aiStore.aiChatAvailableAPIKey(for: store.activeProfile)) {
        error in
        XCTAssertEqual(error as? AIChatCompletionClientError, .retiredAccountConnection)
      }
      XCTAssertThrowsError(try store.aiStore.aiChatAvailableAPIKey(for: connection)) { error in
        XCTAssertEqual(error as? AIChatCompletionClientError, .retiredAccountConnection)
      }
      let report = await store.aiStore.testAIConnection(connectionProfileID: connection.id)
      XCTAssertNil(report)
      do {
        _ = try await store.aiStore.discoverAIModels(
          forConnectionProfileID: connection.id, requestedConfig: config
        )
        XCTFail("Retired profiles cannot discover models")
      } catch {
        XCTAssertEqual(error as? AIChatCompletionClientError, .retiredAccountConnection)
      }
      XCTAssertFalse(
        store.aiStore.saveAIAPIKey("replacement", forConnectionProfileID: connection.id))
      store.aiStore.deleteAIAPIKey(forConnectionProfileID: connection.id)
      store.aiStore.setAICredentialStorageMode(.keychain, connectionProfileID: connection.id)
      store.aiStore.grantAIDataSharingConsent(for: config, enablingRemoteAI: true)
      store.aiStore.revokeAIDataSharingConsent(connectionProfileID: connection.id)
      var edited = connection
      edited.name = "Changed"
      edited.config = AIProviderConfig(preset: .local)
      XCTAssertFalse(store.updateAIConnectionProfile(edited))
      store.updateActiveProfile { $0.aiProviderConfig = edited.config }
      XCTAssertEqual(store.activeAIConnectionProfile.config, config)
      XCTAssertFalse(store.deleteAIConnectionProfile(connection.id))
      XCTAssertNil(store.duplicateAIConnectionProfile(connection.id))
      XCTAssertEqual(try Data(contentsOf: credentialURL), originalCredentials)
      XCTAssertEqual(
        try tokenStore.aiToken(forConnectionProfileID: connection.id), "retained-keychain-token")
      XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, originalPreferences)

      let replacement = try XCTUnwrap(
        store.createAIConnectionProfile(named: "Local", preset: .local))
      XCTAssertTrue(store.selectAIConnectionProfile(replacement.id))
      XCTAssertEqual(store.aiConnectionProfile(for: connection.id)?.config, config)
      XCTAssertFalse(store.canDeleteAIConnectionProfile(connection.id))
      XCTAssertFalse(store.deleteAIConnectionProfile(connection.id))
      XCTAssertEqual(try Data(contentsOf: credentialURL), originalCredentials)
      XCTAssertEqual(
        try tokenStore.aiToken(forConnectionProfileID: connection.id), "retained-keychain-token")
    }
  }
}
