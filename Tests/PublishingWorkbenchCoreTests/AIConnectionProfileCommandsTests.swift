import Foundation
import Security
import XCTest

@testable import PublishingAICore
@testable import PublishingWorkbenchCore

@MainActor
final class AIConnectionProfileCommandsTests: XCTestCase {
  func testUpdatingUnknownConnectionReportsFailureWithoutMutation() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: testTokenStore(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let originalConnections = store.aiConnectionProfiles
    var unknown = store.activeAIConnectionProfile
    unknown.id = UUID()
    unknown.config.model = "must-not-be-applied"

    XCTAssertFalse(store.updateAIConnectionProfile(unknown))
    XCTAssertEqual(store.aiConnectionProfiles, originalConnections)
  }

  func testReconfigureAppliesOnlyWhenLiveConfigurationAndReferencingSitesMatch() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var connection = store.activeAIConnectionProfile
    connection.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    XCTAssertTrue(store.ai.saveAPIKey("must-be-invalidated"))
    var proposed = connection.config
    proposed.baseURL = "https://reconfigured.example/v1"

    XCTAssertTrue(
      store.reconfigureAIConnectionProfile(
        connection.id, expectedConfig: connection.config, proposedConfig: proposed,
        expectedReferencingSites: [store.activeProfileID: store.activeProfile.name]
      ))

    XCTAssertEqual(store.activeAIConnectionProfile.config, proposed)
    XCTAssertEqual(store.activeProfile.aiProviderConfig, proposed)
    XCTAssertNil(try tokenStore.aiToken(forConnectionProfileID: connection.id))
  }

  func testReconfigureRejectsStaleFullConfigWithoutRemovingCredential() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var connection = store.activeAIConnectionProfile
    connection.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    XCTAssertTrue(store.ai.saveAPIKey("must-survive-stale-config"))
    let expected = connection.config
    var proposed = expected
    proposed.baseURL = "https://must-not-apply.example/v1"
    connection.config.model = "concurrently-edited-model"
    XCTAssertTrue(store.updateAIConnectionProfile(connection))

    XCTAssertFalse(
      store.reconfigureAIConnectionProfile(
        connection.id, expectedConfig: expected, proposedConfig: proposed,
        expectedReferencingSites: [store.activeProfileID: store.activeProfile.name]
      ))

    XCTAssertEqual(store.activeAIConnectionProfile.config, connection.config)
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: connection.id), "must-survive-stale-config")
    XCTAssertTrue(store.ai.actionMessage?.contains("本次配置未更改") == true)
  }

  func testReconfigureRejectsChangedSiteNamesAndNewSiteReferences() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var connection = store.activeAIConnectionProfile
    connection.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    XCTAssertTrue(store.ai.saveAPIKey("must-survive-stale-sites"))
    var proposed = connection.config
    proposed.baseURL = "https://must-not-apply.example/v1"
    let originalSites = [store.activeProfileID: store.activeProfile.name]
    store.updateActiveProfile { $0.name = "Renamed after review" }
    XCTAssertFalse(
      store.reconfigureAIConnectionProfile(
        connection.id, expectedConfig: connection.config, proposedConfig: proposed,
        expectedReferencingSites: originalSites
      ))

    let renamedSites = [store.activeProfileID: store.activeProfile.name]
    _ = store.createProfile(named: "New referencing site")
    XCTAssertTrue(store.selectAIConnectionProfile(connection.id))
    XCTAssertFalse(
      store.reconfigureAIConnectionProfile(
        connection.id, expectedConfig: connection.config, proposedConfig: proposed,
        expectedReferencingSites: renamedSites
      ))
    XCTAssertEqual(store.aiConnectionProfile(for: connection.id)?.config, connection.config)
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: connection.id), "must-survive-stale-sites")
  }

  func testChangingConnectionDestinationDeletesSharedAPIKeyBeforeUpdate() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var initialConnection = store.activeAIConnectionProfile
    initialConnection.config = configuredTestProvider()
    store.updateAIConnectionProfile(initialConnection)
    let connectionID = store.activeAIConnectionProfile.id
    XCTAssertTrue(store.aiStore.saveAIAPIKey("destination-secret"))

    var connection = store.activeAIConnectionProfile
    connection.config.baseURL = "https://replacement.example/v1"
    XCTAssertTrue(store.updateAIConnectionProfile(connection))

    XCTAssertEqual(store.activeAIConnectionProfile.config.baseURL, "https://replacement.example/v1")
    XCTAssertNil(try tokenStore.aiToken(forConnectionProfileID: connectionID))
    XCTAssertFalse(store.aiTokenAvailability.hasToken)
    XCTAssertEqual(
      store.aiActionMessage,
      "服务商或 API 地址已更改，旧 API Key 已移除，请重新保存。"
    )
  }

  func testChangingConnectionPresetDeletesSharedAPIKeyEvenAtSameDestination() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var initialConnection = store.activeAIConnectionProfile
    initialConnection.config = AIProviderConfig(
      preset: .deepSeek,
      baseURL: AIProviderPreset.deepSeek.defaultBaseURL,
      model: AIProviderPreset.deepSeek.defaultModel,
      requiresAPIKey: true
    )
    store.updateAIConnectionProfile(initialConnection)
    let connectionID = store.activeAIConnectionProfile.id
    XCTAssertTrue(store.aiStore.saveAIAPIKey("preset-secret"))

    var connection = store.activeAIConnectionProfile
    connection.config.preset = .custom
    store.updateAIConnectionProfile(connection)

    XCTAssertEqual(store.activeAIConnectionProfile.config.preset, .custom)
    XCTAssertNil(try tokenStore.aiToken(forConnectionProfileID: connectionID))
  }

  func testChangingOnlyConnectionModelKeepsSharedAPIKey() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var initialConnection = store.activeAIConnectionProfile
    initialConnection.config = configuredTestProvider()
    store.updateAIConnectionProfile(initialConnection)
    let connectionID = store.activeAIConnectionProfile.id
    XCTAssertTrue(store.aiStore.saveAIAPIKey("model-secret"))

    var connection = store.activeAIConnectionProfile
    connection.config.model = "replacement-model"
    store.updateAIConnectionProfile(connection)

    XCTAssertEqual(store.activeAIConnectionProfile.config.model, "replacement-model")
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: connectionID),
      "model-secret"
    )
    XCTAssertTrue(store.aiTokenAvailability.hasToken)
  }

  func testLegacyInlineConfigEditUpdatesSelectedReusableConnection() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "AIConnectionProfileCommandsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: testTokenStore(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let connectionID = store.activeAIConnectionProfile.id
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://ai.example/v1",
      model: "test-model",
      requiresAPIKey: false
    )

    store.updateActiveProfile(profile)

    XCTAssertEqual(store.activeAIConnectionProfile.id, connectionID)
    XCTAssertEqual(store.activeAIConnectionProfile.config, profile.aiProviderConfig)
    XCTAssertEqual(
      store.aiConnectionProfiles.first(where: { $0.id == connectionID })?.config,
      profile.aiProviderConfig
    )
  }

  func testDeleteRequiresAnUnusedAlternativeConnectionProfile() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "AIConnectionProfileCommandsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let selectedID = store.activeAIConnectionProfile.id

    XCTAssertFalse(store.canDeleteAIConnectionProfile(selectedID))
    XCTAssertFalse(store.deleteAIConnectionProfile(selectedID))
    XCTAssertTrue(store.aiConnectionProfiles.contains { $0.id == selectedID })

    let unused = try XCTUnwrap(store.createAIConnectionProfile(named: "备用连接", preset: .custom))
    XCTAssertTrue(store.canDeleteAIConnectionProfile(unused.id))
    try tokenStore.saveAIToken("unused-secret", forConnectionProfileID: unused.id)
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: unused.id),
      "unused-secret"
    )

    XCTAssertTrue(store.deleteAIConnectionProfile(unused.id))
    XCTAssertFalse(store.aiConnectionProfiles.contains { $0.id == unused.id })
    XCTAssertNil(try tokenStore.aiToken(forConnectionProfileID: unused.id))
    XCTAssertEqual(store.activeAIConnectionProfile.id, selectedID)
    XCTAssertEqual(store.aiActionMessage, "AI 连接及其 API Key 已删除。")
  }

  func testDeleteKeepsConnectionMetadataWhenKeychainDeletionFails() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = KeychainTokenStore(
      service: "AIConnectionProfileCommandsTests.\(UUID().uuidString)",
      accountPrefix: "ai-connection-command-tests",
      inMemory: true,
      deletionStatusOverrideForTesting: { _ in errSecAuthFailed }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    let unused = try XCTUnwrap(store.createAIConnectionProfile(named: "删除失败连接", preset: .custom))
    try tokenStore.saveAIToken("must-survive", forConnectionProfileID: unused.id)

    XCTAssertFalse(store.deleteAIConnectionProfile(unused.id))

    XCTAssertTrue(store.aiConnectionProfiles.contains { $0.id == unused.id })
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: unused.id),
      "must-survive"
    )
    XCTAssertTrue(store.aiActionMessage?.contains("AI 连接未删除") == true)
    let keychainError = KeychainTokenStoreError.unhandledStatus(errSecAuthFailed)
    XCTAssertTrue(store.aiActionMessage?.contains(keychainError.localizedDescription) == true)
    XCTAssertTrue(
      store.aiActionMessage?.contains(try XCTUnwrap(keychainError.recoveryHint)) == true)
  }

  func testSelectingAnotherConnectionDeletesLegacySiteCredentialBeforeSwitch() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var initial = store.activeAIConnectionProfile
    initial.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(initial))
    var legacyProfile = store.activeProfile
    legacyProfile.aiConnectionProfileID = nil
    try tokenStore.saveAIToken("legacy-site-key", for: legacyProfile)

    var replacement = try XCTUnwrap(store.createAIConnectionProfile(named: "新连接", preset: .custom))
    replacement.config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://replacement.example/v1",
      model: "replacement-model",
      requiresAPIKey: true
    )
    XCTAssertTrue(store.updateAIConnectionProfile(replacement))
    XCTAssertTrue(store.selectAIConnectionProfile(replacement.id))

    XCTAssertEqual(store.activeAIConnectionProfile.id, replacement.id)
    XCTAssertNil(try tokenStore.aiToken(for: legacyProfile))
  }

  func testSelectingAnotherConnectionIsCancelledWhenLegacyCleanupFails() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStoreFailingLegacyDeletion()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var initial = store.activeAIConnectionProfile
    initial.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(initial))
    let initialConnectionID = store.activeAIConnectionProfile.id
    var legacyProfile = store.activeProfile
    legacyProfile.aiConnectionProfileID = nil
    try tokenStore.saveAIToken("legacy-site-key", for: legacyProfile)
    let replacement = try XCTUnwrap(store.createAIConnectionProfile(named: "新连接", preset: .custom))

    XCTAssertFalse(store.selectAIConnectionProfile(replacement.id))

    XCTAssertEqual(store.activeAIConnectionProfile.id, initialConnectionID)
    XCTAssertEqual(try tokenStore.aiToken(for: legacyProfile), "legacy-site-key")
    XCTAssertTrue(store.aiActionMessage?.contains("AI 连接未切换") == true)
  }

  func testConnectionEditKeepsSharedKeyWhenLegacyCleanupFails() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStoreFailingLegacyDeletion()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var initial = store.activeAIConnectionProfile
    initial.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(initial))
    let connectionID = store.activeAIConnectionProfile.id
    try tokenStore.saveAIToken("shared-key", forConnectionProfileID: connectionID)
    var legacyProfile = store.activeProfile
    legacyProfile.aiConnectionProfileID = nil
    try tokenStore.saveAIToken("legacy-site-key", for: legacyProfile)

    var updated = store.activeAIConnectionProfile
    updated.config.baseURL = "https://changed.example/v1"
    XCTAssertFalse(store.updateAIConnectionProfile(updated))

    XCTAssertEqual(store.activeAIConnectionProfile.config.baseURL, "https://initial.example/v1")
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: connectionID),
      "shared-key"
    )
  }

  func testChangingAPIConnectionToRetiredAccountKeepsSharedKeyAndConfig() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var connection = store.activeAIConnectionProfile
    connection.config = configuredTestProvider()
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    try tokenStore.saveAIToken("retained-key", forConnectionProfileID: connection.id)
    var retired = connection
    retired.config = AIProviderConfig(preset: .codexAppServer)

    XCTAssertFalse(store.updateAIConnectionProfile(retired))
    XCTAssertEqual(store.activeAIConnectionProfile.config, connection.config)
    XCTAssertEqual(try tokenStore.aiToken(forConnectionProfileID: connection.id), "retained-key")
  }

  func testChangingNonCodexInvalidOriginFailsClosedAndKeepsSharedKey() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tokenStore = testTokenStore()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      safeMode: true,
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )

    var invalid = store.activeAIConnectionProfile
    invalid.config = AIProviderConfig(
      preset: .custom,
      baseURL: "http://invalid-origin.example/v1",
      model: "invalid-origin-model",
      requiresAPIKey: false
    )
    XCTAssertTrue(store.updateAIConnectionProfile(invalid))
    let connectionID = invalid.id
    try tokenStore.saveAIToken("must-survive-invalid-origin", forConnectionProfileID: connectionID)

    var replacement = invalid
    replacement.config.baseURL = "https://replacement.example/v1"

    XCTAssertFalse(store.updateAIConnectionProfile(replacement))
    XCTAssertEqual(
      store.activeAIConnectionProfile.config.baseURL,
      "http://invalid-origin.example/v1"
    )
    XCTAssertEqual(
      try tokenStore.aiToken(forConnectionProfileID: connectionID),
      "must-survive-invalid-origin"
    )
  }

  func testConnectionDeletionFeedbackResolvesInEnglish() {
    let english = Locale(identifier: "en")
    XCTAssertEqual(
      CoreL10n.text("AI 连接及其 API Key 已删除。", locale: english),
      "The AI connection and its API key were deleted."
    )
    XCTAssertEqual(
      CoreL10n.format(
        "AI 连接未删除：关联的 API Key 删除失败。请检查 Keychain 权限后重试。%@",
        locale: english,
        arguments: ["Access denied"]
      ),
      "The AI connection was not deleted because its API key could not be removed. "
        + "Check Keychain access and try again. Access denied"
    )
  }

  private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "AIConnectionProfileCommandsTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func testTokenStore() -> KeychainTokenStore {
    KeychainTokenStore(
      service: "AIConnectionProfileCommandsTests.\(UUID().uuidString)",
      accountPrefix: "ai-connection-command-tests",
      inMemory: true
    )
  }

  private func testTokenStoreFailingLegacyDeletion() -> KeychainTokenStore {
    KeychainTokenStore(
      service: "AIConnectionProfileCommandsTests.\(UUID().uuidString)",
      accountPrefix: "ai-connection-command-tests",
      inMemory: true,
      deletionStatusOverrideForTesting: { account in
        account.contains("-origin-") ? errSecAuthFailed : nil
      }
    )
  }

  private func configuredTestProvider() -> AIProviderConfig {
    AIProviderConfig(
      preset: .custom,
      baseURL: "https://initial.example/v1",
      model: "initial-model",
      requiresAPIKey: true
    )
  }

}

extension AIModelDiscoveryServiceTests {
  @MainActor
  func testStoreRejectsUnappliedEndpointBeforeReadingCredentialOrTransport() async throws {
    let store = try makeStore(prefix: "AIModelDiscoveryIdentityTests")
    let connection = store.activeAIConnectionProfile
    var requestedConfig = connection.config
    requestedConfig.baseURL = "https://different.example/v1"
    let endpoint = URL(string: "https://different.example/v1/models")!
    let transport = ModelDiscoveryStubTransport(
      data: Data(#"{"data":[]}"#.utf8),
      response: httpResponse(url: endpoint)
    )
    let service = AIModelDiscoveryService(transport: transport)

    do {
      _ = try await store.aiStore.discoverAIModels(
        forConnectionProfileID: connection.id,
        requestedConfig: requestedConfig,
        service: service
      )
      XCTFail("Expected credential destination mismatch")
    } catch let error as AIModelDiscoveryError {
      XCTAssertEqual(error, .configurationChanged)
      XCTAssertNil(transport.lastRequest)
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  @MainActor
  func testStoreUsesAppliedProxyWhenRequestedConfigOmitsAdvancedSettings() async throws {
    let store = try makeStore(prefix: "AIModelDiscoveryProxyBindingTests")
    var connection = store.activeAIConnectionProfile
    let expectedProxy = "socks5://127.0.0.1:1080"
    connection.config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://models.example/v1",
      model: "gpt-test",
      requiresAPIKey: false,
      advancedSettings: AIProviderAdvancedSettings(proxyURL: expectedProxy)
    )
    guard store.updateAIConnectionProfile(connection) else {
      XCTFail("The isolated fixture must apply the proxy configuration")
      return
    }
    store.aiStore.grantAIDataSharingConsent(for: connection.config, enablingRemoteAI: true)

    var requestedConfig = connection.config
    requestedConfig.advancedSettings = nil
    let endpoint = URL(string: "https://models.example/v1/models")!
    let transport = ModelDiscoveryStubTransport(
      data: Data(#"{"data":[{"id":"proxy-model"}]}"#.utf8),
      response: httpResponse(url: endpoint)
    )
    let service = AIModelDiscoveryService(
      cache: AIModelDiscoveryCache(),
      defaultTransportFactory: { proxyURL in
        guard proxyURL == expectedProxy else {
          throw ModelDiscoveryStubError.invalidProxyConfiguration
        }
        return transport
      }
    )

    let models = try await store.aiStore.discoverAIModels(
      forConnectionProfileID: connection.id,
      requestedConfig: requestedConfig,
      service: service
    )

    XCTAssertEqual(models.map(\.id), ["proxy-model"])
    XCTAssertNotNil(transport.lastRequest)
  }

  @MainActor
  func testStoreRejectsResultWhenAppliedProxyChangesDuringRequest() async throws {
    let store = try makeStore(prefix: "AIModelDiscoveryProxyDriftTests")
    var connection = store.activeAIConnectionProfile
    let initialProxy = "socks5://127.0.0.1:1080"
    connection.config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://models.example/v1",
      model: "gpt-test",
      requiresAPIKey: false,
      advancedSettings: AIProviderAdvancedSettings(proxyURL: initialProxy)
    )
    guard store.updateAIConnectionProfile(connection) else {
      XCTFail("The isolated fixture must apply the initial proxy configuration")
      return
    }
    store.aiStore.grantAIDataSharingConsent(for: connection.config, enablingRemoteAI: true)

    var requestedConfig = connection.config
    requestedConfig.advancedSettings = nil
    let endpoint = URL(string: "https://models.example/v1/models")!
    let barrier = ModelDiscoveryRequestBarrier()
    let transport = BlockingModelDiscoveryStubTransport(
      barrier: barrier,
      data: Data(#"{"data":[{"id":"stale-proxy-result"}]}"#.utf8),
      response: httpResponse(url: endpoint)
    )
    let service = AIModelDiscoveryService(
      transport: transport,
      cache: AIModelDiscoveryCache()
    )

    let requestTask = Task {
      try await store.aiStore.discoverAIModels(
        forConnectionProfileID: connection.id,
        requestedConfig: requestedConfig,
        service: service
      )
    }
    await barrier.waitUntilEntered()

    var changedConnection = store.activeAIConnectionProfile
    changedConnection.config.advancedSettings = AIProviderAdvancedSettings(
      proxyURL: "socks5://127.0.0.1:1081"
    )
    guard store.updateAIConnectionProfile(changedConnection) else {
      await barrier.release()
      XCTFail("The isolated fixture must apply the changed proxy configuration")
      return
    }
    await barrier.release()

    do {
      _ = try await requestTask.value
      XCTFail("Expected applied proxy drift rejection")
    } catch let error as AIModelDiscoveryError {
      XCTAssertEqual(error, .configurationChanged)
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  @MainActor
  private func makeStore(prefix: String) throws -> WorkbenchStore {
    let suiteName = "PersonalSitePublisherMac.Tests.\(prefix).\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    addTeardownBlock {
      UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }
    let tokenStore = KeychainTokenStore(
      service: suiteName,
      accountPrefix: "ai-model-discovery-tests",
      inMemory: true
    )
    let credentialStore = AICredentialStore(keychainTokenStore: tokenStore)
    return WorkbenchStore(
      persistence: try TestWorkbenchFactory.persistence(prefix: prefix),
      keychainTokenStore: tokenStore,
      aiCredentialStore: credentialStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
  }
}

private final class BlockingModelDiscoveryStubTransport: @unchecked Sendable,
  AIModelDiscoveryTransport
{
  private let barrier: ModelDiscoveryRequestBarrier
  private let dataValue: Data
  private let response: URLResponse

  init(barrier: ModelDiscoveryRequestBarrier, data: Data, response: URLResponse) {
    self.barrier = barrier
    dataValue = data
    self.response = response
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    await barrier.waitForRelease()
    return (dataValue, response)
  }
}

private actor ModelDiscoveryRequestBarrier {
  private var hasEntered = false
  private var isReleased = false
  private var enteredContinuation: CheckedContinuation<Void, Never>?
  private var releaseContinuation: CheckedContinuation<Void, Never>?

  func waitForRelease() async {
    hasEntered = true
    enteredContinuation?.resume()
    enteredContinuation = nil
    guard !isReleased else { return }
    await withCheckedContinuation { continuation in
      releaseContinuation = continuation
    }
  }

  func waitUntilEntered() async {
    guard !hasEntered else { return }
    await withCheckedContinuation { continuation in
      enteredContinuation = continuation
    }
  }

  func release() {
    isReleased = true
    releaseContinuation?.resume()
    releaseContinuation = nil
  }
}
