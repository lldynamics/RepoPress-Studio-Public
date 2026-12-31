import AppKit
import Foundation
import LocalAuthentication
import PublishingAICore
import PublishingBackupCore
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingTestSupport
import Security
import SwiftUI
import XCTest
import os

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class SettingsScopePresentationTests: XCTestCase {
  func testOneAIPageKeepsSharedConnectionsAndSitePreferencesDistinct() {
    XCTAssertFalse(SettingsTab.ai.isSiteScoped)
    XCTAssertFalse(SettingsTab.ai.showsSiteSwitcher)
    XCTAssertEqual(SettingsTab.ai.scopePresentation, .sharedConnection)
    XCTAssertEqual(SettingsTab.ai.title, "AI 与写作")
    XCTAssertEqual(SettingsTab.ai.scopePresentation.badgeTitle, "连接全局共享")
    XCTAssertTrue(SettingsTab.ai.scopePresentation.accessibilityDescription.contains("所有引用"))
    XCTAssertTrue(SettingsTab.ai.scopePresentation.accessibilityDescription.contains("当前站点"))
    XCTAssertEqual(SettingsDestination.ai(.writingStyle).tab, .ai)
    XCTAssertEqual(SettingsDestination.ai(.credentials).tab, .ai)
    XCTAssertEqual(SettingsTab.tab(forRequestedID: "siteAI"), .ai)
    XCTAssertEqual(
      SettingsSubsection.sections(for: .ai),
      [.aiConnection, .aiAdvanced, .aiSiteConnection, .aiWritingStyle]
    )
    for tab in SettingsTab.allCases where tab != .ai {
      XCTAssertEqual(tab.showsSiteSwitcher, tab.isSiteScoped)
    }
  }

  func testConnectionUsageListsOnlyReferencingSiteNamesOnceInProfileOrder() {
    let connectionID = UUID()
    var first = SiteProfile.defaultProfile
    first.name = "中文站"
    first.aiConnectionProfileID = connectionID

    var second = SiteProfile.defaultProfile
    second.id = UUID()
    second.name = "英文站"
    second.aiConnectionProfileID = connectionID

    var duplicateName = SiteProfile.defaultProfile
    duplicateName.id = UUID()
    duplicateName.name = "中文站"
    duplicateName.aiConnectionProfileID = connectionID

    var unrelated = SiteProfile.defaultProfile
    unrelated.id = UUID()
    unrelated.name = "未引用站点"

    let presentation = AIConnectionUsagePresentation(
      connectionProfileID: connectionID,
      siteProfiles: [first, second, duplicateName, unrelated]
    )

    XCTAssertEqual(presentation.referencedSiteNames, ["中文站", "英文站", "中文站"])
    XCTAssertEqual(presentation.referencedSitesDescription, "引用站点：中文站、英文站、中文站")
  }
}

@MainActor
final class SettingsAttentionStateTests: XCTestCase {
  func testRepositoryAndEachRequiredRuleControlConfigurationAttention() throws {
    let fixture = try Fixture()
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    var profile = fixture.store.activeProfile
    profile.localRepositoryRootPath = ""
    profile.repoOwner = ""
    profile.repoName = ""
    fixture.store.updateActiveProfile(profile)
    XCTAssertTrue(fixture.view.tabNeedsAttention(.token))
    XCTAssertTrue(fixture.view.tabsNeedingAttention.contains(.token))

    profile.localRepositoryRootPath = fixture.root.path
    profile.markdownPathPattern = "posts/{slug}.md"
    profile.imagePathPattern = "images/{filename}"
    profile.publicImagePathPattern = "/images/{filename}"
    profile.dateFormat = "yyyy-MM-dd"
    fixture.store.updateActiveProfile(profile)
    XCTAssertFalse(fixture.view.tabNeedsAttention(.token))
    for keyPath in [
      \SiteProfile.markdownPathPattern, \SiteProfile.imagePathPattern,
      \SiteProfile.publicImagePathPattern, \SiteProfile.dateFormat,
    ] {
      var invalid = profile
      invalid[keyPath: keyPath] = "  \n"
      fixture.store.updateActiveProfile(invalid)
      XCTAssertTrue(fixture.view.tabNeedsAttention(.token))
    }
  }

  func testRemoteTargetAndCredentialAvailabilityControlTokenAttention() throws {
    let fixture = try Fixture()
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    var profile = fixture.store.activeProfile
    profile.localRepositoryRootPath = fixture.root.path
    profile.markdownPathPattern = "posts/{slug}.md"
    profile.imagePathPattern = "images/{filename}"
    profile.publicImagePathPattern = "/images/{filename}"
    profile.dateFormat = "yyyy-MM-dd"
    profile.repoOwner = ""
    profile.repoName = ""
    fixture.store.updateActiveProfile(profile)
    fixture.store.setRepositoryTokenAvailability(.init(hasToken: false))
    XCTAssertFalse(fixture.view.tabNeedsAttention(.token))

    profile.repoOwner = "owner"
    profile.repoName = "repo"
    fixture.store.updateActiveProfile(profile)
    fixture.store.setRepositoryTokenAvailability(.init(hasToken: false))
    XCTAssertTrue(fixture.view.tabNeedsAttention(.token))
    fixture.store.setRepositoryTokenAvailability(.init(hasToken: true))
    XCTAssertFalse(fixture.view.tabNeedsAttention(.token))
    profile.repoOwner = " "
    fixture.store.updateActiveProfile(profile)
    fixture.store.setRepositoryTokenAvailability(
      .init(hasToken: false, accessFailureMessage: "denied"))
    XCTAssertTrue(fixture.view.tabNeedsAttention(.token))
  }

  func testAIConfigurationCredentialsAndRetiredConnectionCannotBypassReadiness() throws {
    let fixture = try Fixture()
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    var profile = fixture.store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom, baseURL: " ", model: "model", requiresAPIKey: false)
    fixture.store.updateActiveProfile(profile)
    fixture.store.setAITokenAvailability(.init(hasToken: false))
    XCTAssertTrue(fixture.view.tabNeedsAttention(.ai))

    profile.aiProviderConfig.baseURL = "https://example.invalid/v1"
    profile.aiProviderConfig.model = " "
    fixture.store.updateActiveProfile(profile)
    XCTAssertTrue(fixture.view.tabNeedsAttention(.ai))
    profile.aiProviderConfig.model = "model"
    fixture.store.updateActiveProfile(profile)
    XCTAssertFalse(fixture.view.tabNeedsAttention(.ai))

    profile.aiProviderConfig.requiresAPIKey = true
    fixture.store.updateActiveProfile(profile)
    fixture.store.setAITokenAvailability(.init(hasToken: false))
    XCTAssertTrue(fixture.view.tabNeedsAttention(.ai))
    fixture.store.setAITokenAvailability(.init(hasToken: true))
    XCTAssertFalse(fixture.view.tabNeedsAttention(.ai))

    let currentAPIConfig = fixture.store.aiProviderConfig(for: fixture.store.activeProfile)
    profile.aiProviderConfig = AIProviderConfig(
      preset: .codexAppServer, baseURL: "", model: "", requiresAPIKey: true)
    fixture.store.updateActiveProfile(profile)
    fixture.store.setAITokenAvailability(.init(hasToken: false))
    // A retired account value cannot replace the current API connection or
    // bypass the API connection's missing-credential attention state.
    XCTAssertEqual(
      fixture.store.aiProviderConfig(for: fixture.store.activeProfile), currentAPIConfig)
    XCTAssertTrue(fixture.view.tabNeedsAttention(.ai))
    XCTAssertFalse(fixture.view.tabNeedsAttention(.appearance))
  }

  @MainActor
  private final class Fixture {
    let root: URL
    let defaults: UserDefaults
    let suiteName: String
    let store: WorkbenchStore
    let view: SettingsView

    init(aiKeys: KeychainTokenStore = .inMemoryAI()) throws {
      let temporaryRoot = TestTemporaryDirectory.rootURL
      root = temporaryRoot.appendingPathComponent("SettingsAttentionState-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      suiteName = "SettingsAttentionState.\(UUID().uuidString)"
      defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
      let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
      let knowledge = KnowledgeLibraryService(rootURL: root.appendingPathComponent("knowledge"))
      let attachments = ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments"))
      let rss = root.appendingPathComponent("rss.json")
      let backups = root.appendingPathComponent("backups")
      store = WorkbenchStore(
        persistence: persistence, safeMode: true, knowledgeLibraryService: knowledge,
        knowledgeStartsAutomaticServices: false, managedAttachmentFileStore: attachments,
        rssReaderFileURL: rss, workspaceBackupDirectoryURL: backups, keychainTokenStore: aiKeys,
        aiCredentialStore: AICredentialStore(
          keychainTokenStore: aiKeys, localFileURL: root.appendingPathComponent("credentials.json"),
          userDefaults: defaults),
        repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
        aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
        newArticleFrontMatterPreset: { "" })
      let coordinator = WorkbenchLaunchCoordinator(
        persistence: persistence, knowledgeLibraryService: knowledge, rssReaderFileURL: rss,
        managedAttachmentFileStore: attachments, workspaceBackupDirectoryURL: backups,
        sessionRecovery: WorkbenchSessionRecovery(defaults: defaults))
      view = SettingsView(
        store: store, launchCoordinator: coordinator, initialRoute: .tab(.token))
    }

    func tearDown() {
      defaults.removePersistentDomain(forName: suiteName)
      XCTAssertNoThrow(try FileManager.default.removeItem(at: root))
    }
  }

  @MainActor
  func testRepositoryMenuSelectionSurvivesThePickerTakingKeyStatus() async throws {
    let fixture = try Fixture()
    defer { fixture.tearDown() }
    var commands = PublishingConsoleCommands(store: fixture.store)
    let session = WorkspaceWindowSession(selectedSection: .writing)
    let other = WorkspaceWindowSession(selectedSection: .writing)
    session.setKeyWindow(true) { _, _ in }
    fixture.store.selectSection(.writing)
    commands.repositoryPicker = {
      session.setKeyWindow(false) { _, _ in }
      return nil
    }
    await commands.chooseSiteRepository(in: session).value
    session.setKeyWindow(true) { section, _ in fixture.store.selectSection(section) }
    XCTAssertEqual(session.selectedSection, .sync)
    XCTAssertEqual(fixture.store.selectedSection, .sync)
    XCTAssertEqual(other.selectedSection, .writing)
    fixture.store.selectSection(.writing)
    await commands.chooseSiteRepository().value
    XCTAssertEqual(fixture.store.selectedSection, .sync)
    await fixture.store.waitForPendingSave()
  }

  func testFiveSavedConnectionsRemainIndependentAfterSelectionAndModelChanges() throws {
    let fixture = try Fixture()
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    let presets: [AIProviderPreset] = [
      .openAICompatible, .deepSeek, .anthropic, .gemini, .openRouter,
    ]
    let connections = try presets.enumerated().map { index, preset in
      let connection = try XCTUnwrap(
        fixture.store.createAIConnectionProfile(named: "Synthetic \(index)", preset: preset))
      XCTAssertTrue(
        fixture.store.ai.saveAPIKey(
          "synthetic-credential-\(index)", connectionProfileID: connection.id))
      return connection
    }
    for connection in connections {
      XCTAssertTrue(fixture.store.selectAIConnectionProfile(connection.id))
      for saved in connections {
        XCTAssertTrue(fixture.store.ai.keyAvailability(forConnectionProfileID: saved.id).hasToken)
      }
    }
    var changed = connections[0]
    changed.config.model = "synthetic-new-model"
    XCTAssertTrue(fixture.store.updateAIConnectionProfile(changed))
    for saved in connections {
      XCTAssertTrue(fixture.store.ai.keyAvailability(forConnectionProfileID: saved.id).hasToken)
    }
  }

  func testSharedConnectionAliasPreservesKeysConsentAndIndependentSiteBindings() throws {
    let fixture = try Fixture()
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    let store = fixture.store
    let shared = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Shared", preset: .openAICompatible))
    let alternate = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Alternate", preset: .deepSeek))
    XCTAssertTrue(store.ai.saveAPIKey("synthetic-shared", connectionProfileID: shared.id))
    XCTAssertTrue(store.ai.saveAPIKey("synthetic-alternate", connectionProfileID: alternate.id))
    store.ai.grantDataSharingConsent(for: shared.config, enablingRemoteAI: true)
    let conversation = try XCTUnwrap(
      store.ai.startNewGeneralChatConversation(connectionProfileID: shared.id))
    var first = store.activeProfile
    first.aiConnectionProfileID = shared.id
    first.aiProviderConfig = shared.config
    var second = first
    second.id = UUID()
    second.name = "Second synthetic site"
    store.setProfiles([first, second])
    XCTAssertTrue(store.selectAIConnectionProfile(alternate.id, forProfileID: second.id))
    let renamed = try XCTUnwrap(
      AIConnectionManagementPresentation.renamed(shared, to: "OpenAI Work"))
    XCTAssertTrue(store.updateAIConnectionProfile(renamed))
    XCTAssertEqual(store.aiConnectionProfile(for: shared.id)?.name, "OpenAI Work")
    XCTAssertEqual(store.profiles.first { $0.id == first.id }?.aiConnectionProfileID, shared.id)
    XCTAssertEqual(store.profiles.first { $0.id == second.id }?.aiConnectionProfileID, alternate.id)
    XCTAssertEqual(
      store.aiConversations.first { $0.id == conversation.id }?.connectionProfileID, shared.id)
    XCTAssertTrue(store.ai.keyAvailability(forConnectionProfileID: shared.id).hasToken)
    XCTAssertTrue(store.ai.keyAvailability(forConnectionProfileID: alternate.id).hasToken)
    XCTAssertTrue(store.ai.dataSharingConsent(for: shared.config).isGranted)
    XCTAssertEqual(store.aiConnectionProfile(for: shared.id)?.config, shared.config)
    XCTAssertTrue(store.selectAIConnectionProfile(shared.id, forProfileID: second.id))
    XCTAssertEqual(store.profiles.filter { $0.aiConnectionProfileID == shared.id }.count, 2)
    XCTAssertFalse(store.canDeleteAIConnectionProfile(shared.id))
  }

  func testDeletingUnusedSyntheticConnectionPreservesOtherConnectionsAndKey() throws {
    let fixture = try Fixture()
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    let store = fixture.store
    let unused = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Disposable", preset: .deepSeek))
    let retained = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Retained", preset: .openAICompatible))
    XCTAssertTrue(store.ai.saveAPIKey("synthetic-unused", connectionProfileID: unused.id))
    XCTAssertTrue(store.ai.saveAPIKey("synthetic-retained", connectionProfileID: retained.id))
    let sites = store.profiles
    XCTAssertTrue(store.canDeleteAIConnectionProfile(unused.id))
    XCTAssertTrue(store.deleteAIConnectionProfile(unused.id))
    XCTAssertNil(store.aiConnectionProfile(for: unused.id))
    XCTAssertNotNil(store.aiConnectionProfile(for: retained.id))
    XCTAssertTrue(store.ai.keyAvailability(forConnectionProfileID: retained.id).hasToken)
    XCTAssertEqual(store.profiles, sites)
  }

  func testSyntheticDeletionFailureRetainsTheConnectionAndCredential() throws {
    let keys = KeychainTokenStore(
      service: "SettingsDeletionFailure.synthetic", accountPrefix: "synthetic",
      inMemory: true, deletionStatusOverrideForTesting: { _ in -25293 })
    let fixture = try Fixture(aiKeys: keys)
    addTeardownBlock { @MainActor in
      await fixture.store.waitForPendingSave()
      fixture.tearDown()
    }
    let store = fixture.store
    let unused = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Disposable", preset: .openAICompatible))
    XCTAssertTrue(
      store.ai.saveAPIKey("synthetic-retained-on-failure", connectionProfileID: unused.id))
    XCTAssertFalse(store.deleteAIConnectionProfile(unused.id))
    XCTAssertEqual(store.aiConnectionProfile(for: unused.id), unused)
    XCTAssertTrue(store.ai.keyAvailability(forConnectionProfileID: unused.id).hasToken)
  }

  @MainActor
  func testSinglePageMountAndLayoutNeverSendsRequestsOrChangesSettings() async throws {
    var actions: [String] = []
    let config = AIProviderConfig(
      preset: .custom, baseURL: "https://api.example.com/v1",
      model: "synthetic-model", requiresAPIKey: true)
    let first = AIConnectionProfile(name: "Synthetic OpenAI", config: config)
    let others = [AIProviderPreset.deepSeek, .anthropic, .gemini, .openRouter].map {
      AIConnectionProfile.template(named: "Synthetic " + $0.rawValue, preset: $0)
    }
    let site = SiteProfile(
      name: "Synthetic site", aiConnectionProfileID: first.id, aiProviderConfig: first.config)
    for (width, isDark) in [(620.0, false), (620.0, true), (860.0, false), (860.0, true)] {
      let consent = AIDataSharingConsentPresentation(
        providerName: "Synthetic provider", destination: "api.example.com",
        destinationState: .remote, isRemoteAIEnabled: width == 860, isGranted: width == 860)
      let rootView = AISettingsView(
        activeProfileBinding: .constant(site), connectionProfiles: [first] + others,
        referencingSiteProfiles: [site], activeConnectionProfileID: first.id,
        selectedConnectionProfileID: .constant(first.id),
        updateConnectionProfile: { _ in
          actions.append("update")
          return true
        },
        renameConnectionProfile: { _, _ in
          actions.append("rename")
          return true
        },
        reconfigureConnectionProfile: { _, _, _, _ in
          actions.append("reconfigure")
          return true
        },
        createConnectionProfile: { _, _ in
          actions.append("create")
          return nil
        },
        connectionConfigurationStates: {
          AIConnectionConfigurationPresentation.states(for: [first] + others) { id in
            .init(hasToken: id == first.id && width == 860)
          }
        },
        currentActionMessage: { nil },
        deleteConnectionProfile: { _ in
          actions.append("delete")
          return true
        },
        deletableConnectionProfiles: others, credentialStorageMode: .keychain,
        tokenAvailability: .init(hasToken: width == 860), isActionRunning: false,
        actionMessage: "服务商或 API 地址已更改，旧 API Key 已移除，请重新保存。",
        dataSharingConsent: consent, shouldFocusAPIKey: false, healthNavigationRequestID: UUID(),
        navigationDestination: nil, navigationRequestID: UUID(), selectedSubsection: .aiConnection,
        saveAPIKey: { _ in
          actions.append("saveKey")
          return true
        },
        deleteAPIKey: { actions.append("deleteKey") },
        refreshKeyAvailability: { actions.append("readKey") },
        setCredentialStorageMode: { _ in actions.append("storage") },
        testConnection: { _ in
          actions.append("test")
          return nil
        },
        discoverModels: { _, _ in
          actions.append("models")
          return []
        },
        setRemoteAIEnabled: { _ in actions.append("remote") },
        grantDataSharingConsent: { actions.append("grant") },
        revokeDataSharingConsent: { actions.append("revoke") }, siteSections: EmptyView(),
        connectionDeletionRestriction: AIConnectionManagementPresentation.deletionRestriction(
          isRetired: false, connectionCount: 5, siteNames: [site.name], conversationCount: 0)
      )
      .frame(width: width, height: 1000)
      .environment(\.colorScheme, isDark ? .dark : .light)
      let host = NSHostingView(rootView: rootView)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: 1000),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.layoutIfNeeded()
      for _ in 0..<5 {
        try await Task.sleep(for: .milliseconds(50))
        window.displayIfNeeded()
        host.displayIfNeeded()
      }
      XCTAssertTrue(
        actions.isEmpty,
        "Mounting the form must not read credentials, grant, save, or send: \(actions)")
      if let output = ProcessInfo.processInfo.environment[
        "REPOPRESS_AI_SETTINGS_SNAPSHOT_DIRECTORY"]
      {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let outputURL = URL(fileURLWithPath: output)
        try png.write(
          to: outputURL.appendingPathComponent(
            "ai-settings-\(Int(width))-\(isDark ? "dark" : "light").png"))
        if (width == 620 && isDark) || (width == 860 && !isDark) {
          try png.write(to: outputURL.appendingPathComponent("ai-settings-\(Int(width)).png"))
        }
      }
      window.contentView = nil
      window.close()
    }
  }
}

@MainActor
final class SettingsInteractiveCoverageTests: XCTestCase {
  func testSettingsAIAndRSSTabsExerciseInteractiveFlows() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let root = TestTemporaryDirectory.rootURL.appendingPathComponent(
      "SettingsInteractiveAI-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let suiteName = "SettingsInteractiveAI.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)

    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    let knowledge = KnowledgeLibraryService(rootURL: root.appendingPathComponent("knowledge"))
    let attachments = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("attachments"))
    let rssFileURL = root.appendingPathComponent("rss.sqlite")
    let backups = root.appendingPathComponent("backups")
    let transport = SettingsMockAITransport()
    let client = AIChatCompletionClient(transport: transport)
    let aiKeys = KeychainTokenStore.inMemoryAI()

    let store = WorkbenchStore(
      persistence: persistence,
      safeMode: true,
      knowledgeLibraryService: knowledge,
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: attachments,
      rssReaderFileURL: rssFileURL,
      workspaceBackupDirectoryURL: backups,
      keychainTokenStore: aiKeys,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeys,
        localFileURL: root.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiConnectionTestService: AIConnectionTestService(client: client),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" }
    )
    let rssStore = RSSReaderStore(fileURL: rssFileURL, userDefaults: defaults)
    let coordinator = WorkbenchLaunchCoordinator(
      persistence: persistence,
      knowledgeLibraryService: knowledge,
      rssReaderFileURL: rssFileURL,
      managedAttachmentFileStore: attachments,
      workspaceBackupDirectoryURL: backups,
      sessionRecovery: WorkbenchSessionRecovery(defaults: defaults)
    )

    addTeardownBlock { @MainActor in
      await store.waitForPendingSave()
      defaults.removePersistentDomain(forName: suiteName)
      do {
        try FileManager.default.removeItem(at: root)
      } catch {}
    }

    var primary = store.activeAIConnectionProfile
    primary.name = "Primary OpenAI"
    primary.config = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: AIProviderPreset.openAICompatible.defaultBaseURL,
      model: AIProviderPreset.openAICompatible.defaultModel,
      requiresAPIKey: true
    )
    XCTAssertTrue(store.updateAIConnectionProfile(primary))
    let secondary = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Secondary DeepSeek", preset: .deepSeek))
    var secondaryUpdated = secondary
    secondaryUpdated.config.requiresAPIKey = true
    XCTAssertTrue(store.updateAIConnectionProfile(secondaryUpdated))
    XCTAssertTrue(store.ai.saveAPIKey("sk-secondary-seeded", connectionProfileID: secondary.id))

    var site1 = store.activeProfile
    site1.name = "Primary Site"
    site1.aiConnectionProfileID = primary.id
    site1.aiProviderConfig = primary.config
    var site2 = site1
    site2.id = UUID()
    site2.name = "Secondary Site"
    store.setProfiles([site1, site2])

    let publicDraft = ArticleDraft(
      siteProfileID: site1.id,
      title: "Writing Exemplar",
      slug: "writing-exemplar",
      draft: false,
      visibility: .public,
      bodyMarkdown: "Structured technical prose for AI writing style extraction.",
      status: .published
    )
    store.setDrafts([publicDraft])

    let rawSettingsView = SettingsView(
      store: store,
      rssStore: rssStore,
      launchCoordinator: coordinator,
      initialRoute: .tab(.ai)
    )
    _ = rawSettingsView.tabsNeedingAttention
    let settingsView = rawSettingsView.defaultAppStorage(defaults)

    let ui = EditorAccessibilityFixture(settingsView, width: 920, height: 1100)
    defer { ui.tearDown() }

    try await ui.wait { ui.element(identifier: "settings-ai-create-connection") != nil }

    // Expand provider advanced connection options.
    if ui.element(identifier: "settings-ai-provider-advanced") != nil {
      try ui.press(identifier: "settings-ai-provider-advanced")
    }

    // Create an incomplete connection, toggle incomplete/configured list, then cancel & delete it.
    let initialCount = store.aiConnectionProfiles.count
    try ui.press(identifier: "settings-ai-create-connection")
    try await ui.wait { store.aiConnectionProfiles.count == initialCount + 1 }
    if ui.element(identifier: "settings-ai-manage-incomplete-connections") != nil {
      try ui.press(identifier: "settings-ai-manage-incomplete-connections")
      try await ui.wait {
        ui.element(identifier: "settings-ai-show-configured-connections") != nil
      }
      try ui.press(identifier: "settings-ai-show-configured-connections")
      try await ui.wait {
        ui.element(identifier: "settings-ai-manage-incomplete-connections") != nil
      }
    }

    if let deleteButton = ui.element(identifier: "settings-ai-delete-selected-connection"),
      deleteButton.isAccessibilityEnabled()
    {
      try ui.press(identifier: "settings-ai-delete-selected-connection")
      if let cancelButton = try await waitForDialogButton(named: "取消", in: ui) {
        XCTAssertTrue(pressButton(cancelButton))
      }
      try await Task.sleep(for: .milliseconds(80))
      try ui.press(identifier: "settings-ai-delete-selected-connection")
      if let confirmDelete = try await waitForDialogButton(prefix: "删除“", in: ui) {
        XCTAssertTrue(pressButton(confirmDelete))
      }
      try await ui.wait { store.aiConnectionProfiles.count == initialCount }
    }

    // Rename alias via Save button.
    let aliasField = try XCTUnwrap(ui.element(identifier: "settings-ai-connection-alias"))
    try aliasField.enterText("Renamed OpenAI")
    try await ui.wait {
      ui.element(identifier: "settings-ai-save-alias")?.isAccessibilityEnabled() == true
    }
    try ui.press(identifier: "settings-ai-save-alias")
    try await ui.wait {
      store.aiConnectionProfile(for: primary.id)?.name == "Renamed OpenAI"
    }

    // Toggle API key visibility and exercise unsaved-key switch confirmation (save & switch).
    try ui.press(identifier: "settings-ai-key-visibility")
    let keyField = try XCTUnwrap(ui.element(identifier: "settings-ai-key-input"))
    try keyField.enterText("fixture-unsaved-save-on-switch")
    try await ui.wait {
      ui.element(identifier: "settings-ai-connection-card-\(secondary.id.uuidString)") != nil
    }
    try ui.press(identifier: "settings-ai-connection-card-\(secondary.id.uuidString)")
    if let saveAndSwitch = try await waitForDialogButton(named: "保存后切换", in: ui) {
      XCTAssertTrue(pressButton(saveAndSwitch))
    }
    try await ui.wait { store.ai.keyAvailability(forConnectionProfileID: primary.id).hasToken }

    // Unsaved-key switch confirmation (discard & switch back).
    let keyFieldSecond = try XCTUnwrap(ui.element(identifier: "settings-ai-key-input"))
    try keyFieldSecond.enterText("fixture-unsaved-discard-switch")
    try ui.press(identifier: "settings-ai-connection-card-\(primary.id.uuidString)")
    if let discardAndSwitch = try await waitForDialogButton(named: "不保存并切换", in: ui) {
      XCTAssertTrue(pressButton(discardAndSwitch))
    }
    try await ui.wait {
      ui.element(identifier: "settings-ai-key-input") != nil
    }

    // Enter API key + Save & Continue -> triggers consent confirmation sheet.
    let keyFieldPrimary = try XCTUnwrap(ui.element(identifier: "settings-ai-key-input"))
    try keyFieldPrimary.enterText("fixture-primary-consent-flow")
    try await ui.wait {
      ui.element(identifier: "settings-ai-key-save-continue")?.isAccessibilityEnabled() == true
    }
    try ui.press(identifier: "settings-ai-key-save-continue")
    try await ui.wait {
      ui.element(identifier: "settings-ai-consent-confirmation", includePopovers: true) != nil
    }
    if let cancelConsent = ui.element(label: "暂不启用", includePopovers: true) {
      XCTAssertTrue(pressButton(cancelConsent))
      try await ui.wait {
        ui.element(identifier: "settings-ai-consent-confirmation", includePopovers: true) == nil
      }
    }

    // Review consent again and confirm -> grants consent & enables remote AI.
    try ui.press(identifier: "settings-ai-review-consent")
    try await ui.wait {
      ui.element(identifier: "settings-ai-consent-confirm", includePopovers: true) != nil
    }
    try ui.press(identifier: "settings-ai-consent-confirm", includePopovers: true)
    try await ui.wait { store.ai.dataSharingConsent(for: primary.config).isGranted }

    // Expand "数据发送与隐私", toggle master switch, and revoke consent.
    try ui.press(identifier: "settings-ai-privacy")
    try await ui.wait { ui.element(identifier: "settings-ai-remote-master-switch") != nil }
    try ui.press(identifier: "settings-ai-remote-master-switch")
    try ui.press(identifier: "settings-ai-remote-master-switch")
    try await ui.wait { store.ai.dataSharingConsent(for: primary.config).isGranted }
    try ui.press(identifier: "settings-ai-revoke-consent")
    try await ui.wait {
      ui.element(identifier: "settings-ai-revoke-consent-confirm", includePopovers: true) != nil
    }
    let confirmRevocation = try XCTUnwrap(
      ui.element(identifier: "settings-ai-revoke-consent-confirm", includePopovers: true))
    XCTAssertTrue(pressButton(confirmRevocation))
    try await ui.wait { !store.ai.dataSharingConsent(for: primary.config).hasDestinationGrant }

    // Expand "密钥保存与管理": change storage mode, refresh status, and delete key.
    try ui.press(identifier: "settings-ai-key-management")
    try await ui.wait { ui.element(label: "刷新 AI Key 状态") != nil }
    try ui.press(label: "刷新 AI Key 状态")
    store.ai.setCredentialStorageMode(.session, connectionProfileID: primary.id)
    store.ai.setCredentialStorageMode(.keychain, connectionProfileID: primary.id)
    _ = store.ai.saveAPIKey("sk-primary-for-delete", connectionProfileID: primary.id)
    try await ui.wait { ui.element(label: "删除 AI API Key")?.isAccessibilityEnabled() == true }
    try ui.press(label: "删除 AI API Key")
    if let confirmKeyDelete = try await waitForDialogButton(suffix: "API Key", in: ui) {
      XCTAssertTrue(pressButton(confirmKeyDelete))
    }

    // Restore key & consent, expand "测试连接与能力" and trigger connection test.
    _ = store.ai.saveAPIKey("sk-primary-for-test", connectionProfileID: primary.id)
    store.ai.grantDataSharingConsent(for: primary.config, enablingRemoteAI: true)
    try ui.press(identifier: "settings-ai-connection-test-disclosure")
    try await ui.wait {
      ui.element(identifier: "settings-ai-test-connection")?.isAccessibilityEnabled() == true
    }
    try ui.press(identifier: "settings-ai-test-connection")
    try await ui.wait {
      ui.elements().contains {
        ($0.accessibilityValue() as? String)?.contains("连接正常") == true
          || $0.accessibilityLabel()?.contains("连接正常") == true
      }
    }

    // Exercise writing style extraction & apply/discard inside AISiteSettingsView.
    if let exemplarToggle = ui.elements().first(where: {
      $0.accessibilityRole() == .checkBox
        && ($0.accessibilityLabel()?.contains("Writing Exemplar") == true)
    }) {
      XCTAssertTrue(pressButton(exemplarToggle))
      try await ui.wait {
        ui.element(identifier: "settings-ai-writing-style-extract")?.isAccessibilityEnabled()
          == true
      }
      try ui.press(identifier: "settings-ai-writing-style-extract")
      try await ui.wait {
        ui.element(identifier: "settings-ai-writing-style-apply-preview") != nil
      }
      try ui.press(label: "丢弃预览")
      try await ui.wait {
        ui.element(identifier: "settings-ai-writing-style-apply-preview") == nil
      }
      try ui.press(identifier: "settings-ai-writing-style-extract")
      try await ui.wait {
        ui.element(identifier: "settings-ai-writing-style-apply-preview") != nil
      }
      try ui.press(identifier: "settings-ai-writing-style-apply-preview")
      try await ui.wait {
        ui.element(identifier: "settings-ai-writing-style-apply-preview") == nil
      }
    }

    // Site picker inside AISiteSettingsView.
    if let siteConnPopUp = ui.element(identifier: "settings-site-ai-connection-picker")?
      .object as? NSPopUpButton,
      siteConnPopUp.numberOfItems > 1
    {
      siteConnPopUp.selectItem(at: 1)
      if let action = siteConnPopUp.action {
        NSApp.sendAction(action, to: siteConnPopUp.target, from: siteConnPopUp)
      }
    }
    ui.tearDown()

    // RSS settings tab with fresh empty defaults to hit default AppStorage values and governance toggles.
    let rssSuite = "SettingsInteractiveRSS.\(UUID().uuidString)"
    let rssDefaults = try XCTUnwrap(UserDefaults(suiteName: rssSuite))
    rssDefaults.removePersistentDomain(forName: rssSuite)
    defer { rssDefaults.removePersistentDomain(forName: rssSuite) }

    let rssSettingsView = SettingsView(
      store: store,
      rssStore: rssStore,
      launchCoordinator: coordinator,
      initialRoute: .tab(.rss)
    )
    .defaultAppStorage(rssDefaults)
    let rssUI = EditorAccessibilityFixture(rssSettingsView, width: 920, height: 1000)
    defer { rssUI.tearDown() }
    try await rssUI.wait { rssUI.element(identifier: "rss-cross-feed-deduplication") != nil }
    try rssUI.press(identifier: "rss-cross-feed-deduplication")
    try rssUI.press(identifier: "rss-vip-notifications")
    try rssUI.press(identifier: "rss-menu-bar-peek")
    try rssUI.press(identifier: "rss-manage-automation-rules")
    try await rssUI.wait {
      rssUI.element(identifier: "rss-automation-done", includePopovers: true) != nil
    }
    try rssUI.press(identifier: "rss-automation-done", includePopovers: true)
  }

  func testDirectAISettingsFailureAndSpecialProviderModes() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let siteID = UUID()
    let primaryConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.example.invalid/v1",
      model: "synthetic-model",
      requiresAPIKey: true
    )
    let secondaryConfig = AIProviderConfig(
      preset: .deepSeek,
      baseURL: AIProviderPreset.deepSeek.defaultBaseURL,
      model: AIProviderPreset.deepSeek.defaultModel,
      requiresAPIKey: false
    )
    let primary = AIConnectionProfile(id: UUID(), name: "Primary", config: primaryConfig)
    let secondary = AIConnectionProfile(id: UUID(), name: "Secondary", config: secondaryConfig)
    let site = SiteProfile(
      id: siteID, name: "Synthetic Site", aiConnectionProfileID: primary.id,
      aiProviderConfig: primary.config)

    // 1. Failing rename + failing delete + default parameter values + referencing site usage text.
    let failingView = AISettingsView(
      activeProfileBinding: .constant(site),
      connectionProfiles: [primary, secondary],
      referencingSiteProfiles: [site],
      activeConnectionProfileID: primary.id,
      selectedConnectionProfileID: .constant(primary.id),
      updateConnectionProfile: { _ in true },
      renameConnectionProfile: { _, _ in false },
      reconfigureConnectionProfile: { _, _, _, _ in false },
      createConnectionProfile: { _, _ in nil },
      connectionConfigurationStates: { [:] },
      currentActionMessage: { "合成错误" },
      deleteConnectionProfile: { _ in false },
      deletableConnectionProfiles: [primary, secondary],
      credentialStorageMode: .localFile,
      tokenAvailability: .init(hasToken: false, accessFailureMessage: "Synthetic locked"),
      isActionRunning: false,
      actionMessage: nil,
      dataSharingConsent: AIDataSharingConsentPresentation(
        providerName: "Primary",
        destination: "api.example.invalid",
        destinationState: .remote,
        isGranted: false
      ),
      shouldFocusAPIKey: false,
      healthNavigationRequestID: UUID(),
      navigationDestination: nil,
      navigationRequestID: UUID(),
      selectedSubsection: .aiConnection,
      saveAPIKey: { _ in false },
      deleteAPIKey: {},
      refreshKeyAvailability: {},
      setCredentialStorageMode: { _ in },
      testConnection: { _ in nil },
      discoverModels: { _, _ in [] },
      setRemoteAIEnabled: { _ in },
      grantDataSharingConsent: {},
      revokeDataSharingConsent: {},
      siteSections: EmptyView()
    )

    let failingUI = EditorAccessibilityFixture(failingView, width: 820, height: 960)
    defer { failingUI.tearDown() }
    try await failingUI.wait {
      failingUI.element(identifier: "settings-ai-connection-referencing-sites") != nil
    }

    let aliasField = try XCTUnwrap(failingUI.element(identifier: "settings-ai-connection-alias"))
    try aliasField.enterText("Will Fail Rename")
    try await failingUI.wait {
      failingUI.element(identifier: "settings-ai-save-alias")?.isAccessibilityEnabled() == true
    }
    try failingUI.press(identifier: "settings-ai-save-alias")
    try await failingUI.wait {
      failingUI.elements().contains {
        $0.accessibilityLabel()?.contains("别名未保存") == true
          || ($0.accessibilityValue() as? String)?.contains("别名未保存") == true
      }
    }

    try failingUI.press(identifier: "settings-ai-delete-selected-connection")
    if let confirmDelete = try await waitForDialogButton(prefix: "删除“", in: failingUI) {
      XCTAssertTrue(pressButton(confirmDelete))
    }
    try await failingUI.wait {
      failingUI.element(identifier: "settings-ai-delete-error") != nil
    }
    XCTAssertNil(failingUI.element(identifier: "settings-ai-key-reauthorize"))
    try failingUI.press(identifier: "settings-ai-key-management")
    try await failingUI.wait { failingUI.element(identifier: "settings-ai-key-reauthorize") != nil }
    try failingUI.press(identifier: "settings-ai-key-reauthorize")
    try failingUI.press(identifier: "settings-ai-key-visibility")
    let keyInput = try XCTUnwrap(failingUI.element(identifier: "settings-ai-key-input"))
    try keyInput.enterText("synthetic-key-to-retry")
    try await failingUI.wait {
      failingUI.element(identifier: "settings-ai-key-save-continue")?.isAccessibilityEnabled()
        == true
    }
    try failingUI.press(identifier: "settings-ai-key-save-continue")
    try await failingUI.wait {
      failingUI.elements().contains {
        $0.accessibilityLabel()?.contains("保存失败") == true
          || ($0.accessibilityValue() as? String)?.contains("保存失败") == true
      }
    }
    XCTAssertEqual(
      failingUI.element(identifier: "settings-ai-key-input")?.accessibilityValue() as? String,
      "synthetic-key-to-retry")
    failingUI.tearDown()

    // 2. Local mode, empty custom baseURL, retired Codex mode, and retired siteSelection.
    let localProfile = AIConnectionProfile(
      name: "Local",
      config: AIProviderConfig(
        preset: .local, baseURL: "http://127.0.0.1:11434/v1", model: "qwen3:8b",
        requiresAPIKey: false))
    let unconfiguredProfile = AIConnectionProfile(
      name: "Unconfigured",
      config: AIProviderConfig(preset: .custom, baseURL: "", model: "", requiresAPIKey: false))
    let retiredProfile = AIConnectionProfile(
      name: "Retired",
      config: AIProviderConfig(preset: .codexAppServer, requiresAPIKey: false))

    for (profile, consentState, siteSectionView) in [
      (
        localProfile,
        AIDataSharingConsentPresentation(
          providerName: "Local", destination: "127.0.0.1:11434", destinationState: .local,
          isGranted: true),
        AnyView(EmptyView())
      ),
      (
        unconfiguredProfile,
        AIDataSharingConsentPresentation(
          providerName: "Custom", destination: "", destinationState: .unconfigured, isGranted: false
        ),
        AnyView(EmptyView())
      ),
      (
        retiredProfile,
        AIDataSharingConsentPresentation(
          providerName: "Retired", destination: "", destinationState: .unconfigured,
          isGranted: false
        ),
        AnyView(
          AIConnectionProfilesSection(
            profiles: [retiredProfile, localProfile],
            referencingSiteProfiles: [],
            selectedProfileID: .constant(retiredProfile.id),
            createProfile: { _, _ in nil },
            deleteProfile: { _ in false },
            deletableProfiles: [],
            presentation: .siteSelection,
            currentSiteName: "Synthetic Site"
          ))
      ),
    ] {
      let modeView = AISettingsView(
        activeProfileBinding: .constant(site),
        connectionProfiles: [profile],
        referencingSiteProfiles: [],
        activeConnectionProfileID: profile.id,
        selectedConnectionProfileID: .constant(profile.id),
        updateConnectionProfile: { _ in true },
        renameConnectionProfile: { _, _ in true },
        reconfigureConnectionProfile: { _, _, _, _ in true },
        createConnectionProfile: { _, _ in nil },
        connectionConfigurationStates: { [:] },
        currentActionMessage: { nil },
        deleteConnectionProfile: { _ in true },
        deletableConnectionProfiles: [],
        credentialStorageMode: .session,
        tokenAvailability: .init(hasToken: false),
        isActionRunning: false,
        actionMessage: nil,
        dataSharingConsent: consentState,
        shouldFocusAPIKey: false,
        healthNavigationRequestID: UUID(),
        navigationDestination: nil,
        navigationRequestID: UUID(),
        selectedSubsection: .aiConnection,
        saveAPIKey: { _ in true },
        deleteAPIKey: {},
        refreshKeyAvailability: {},
        setCredentialStorageMode: { _ in },
        testConnection: { _ in nil },
        discoverModels: { _, _ in [] },
        setRemoteAIEnabled: { _ in },
        grantDataSharingConsent: {},
        revokeDataSharingConsent: {},
        siteSections: siteSectionView
      )
      let modeUI = EditorAccessibilityFixture(modeView, width: 820, height: 920)
      try await modeUI.wait { modeUI.element(identifier: "ai-settings") != nil }
      modeUI.tearDown()
    }
  }

  private func pressButton(_ element: EditorAccessibilityElement) -> Bool {
    if let control = (element.object as? NSControl) ?? (element.object as? NSCell)?.controlView
      as? NSControl
    {
      control.performClick(nil)
      return true
    }
    return element.accessibilityPerformPress()
  }

  private func waitForDialogButton(
    named exactName: String? = nil,
    prefix: String? = nil,
    suffix: String? = nil,
    in ui: EditorAccessibilityFixture,
    timeout: Duration = .seconds(2)
  ) async throws -> EditorAccessibilityElement? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if let found = ui.elements(includePopovers: true).first(where: { element in
        guard element.accessibilityRole() == .button, element.isAccessibilityEnabled() else {
          return false
        }
        let candidates = [
          element.accessibilityLabel(),
          (element.object as? NSButton)?.title,
        ].compactMap { $0 }
        return candidates.contains { text in
          if let exactName, text == exactName { return true }
          if let prefix, text.hasPrefix(prefix) { return true }
          if let suffix, text.hasSuffix(suffix) { return true }
          return false
        }
      }) {
        return found
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    return nil
  }
}

private actor SettingsMockAITransport: AIChatStreamingTransport {
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = request.url ?? URL(fileURLWithPath: "/")
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: nil,
        headerFields: nil
      )
    else {
      throw URLError(.badServerResponse)
    }
    if url.path.hasSuffix("/models") {
      return (Data(#"{"data":[{"id":"gpt-4.1","object":"model"}]}"#.utf8), response)
    }
    let bodyString = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    let content: String
    if bodyString.contains("Writing Exemplar") || bodyString.contains("写作风格") {
      content = #"{"tone":"清晰克制","audience":"技术读者","summaryGuidance":"两句话概括核心观点"}"#
    } else {
      content = "OK"
    }
    let responseObject: [String: Any] = [
      "id": "chatcmpl-settings-test",
      "object": "chat.completion",
      "model": "gpt-4.1",
      "choices": [
        [
          "index": 0,
          "message": [
            "role": "assistant",
            "content": content,
          ],
          "finish_reason": "stop",
        ]
      ],
    ]
    let responseData = try JSONSerialization.data(withJSONObject: responseObject)
    return (responseData, response)
  }

  func lines(for request: URLRequest) async throws -> (
    AsyncThrowingStream<String, Error>, URLResponse
  ) {
    let url = request.url ?? URL(fileURLWithPath: "/")
    guard
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: nil,
        headerFields: nil
      )
    else {
      throw URLError(.badServerResponse)
    }
    let stream = AsyncThrowingStream<String, Error> { continuation in
      continuation.finish()
    }
    return (stream, response)
  }
}

@MainActor
final class StorageManagementRefreshTests: XCTestCase {
  func testVerifyBackupChecksPayloadWithoutArmingRestore() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appendingPathComponent("untouched")
    let package = root.appendingPathComponent("synthetic.psworkspacebackup")
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [], releaseRecords: [])
    _ = try WorkspaceBackupService().createBackup(
      at: package, snapshot: snapshot, knowledgeRootURL: root,
      applicationVersion: WorkbenchLaunchCoordinator.currentApplicationVersion,
      selectedCategories: [.workbench])
    let message = try await StorageManagementView.verifyBackup(package, target: target)
    XCTAssertTrue(message.contains(package.lastPathComponent))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    try Data("corrupt".utf8).write(
      to: package.appendingPathComponent(WorkspaceBackupService.workbenchRelativePath))
    do {
      _ = try await StorageManagementView.verifyBackup(package, target: target)
      XCTFail("Corrupt payload must fail verification")
    } catch {
      XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }
  }

  func testReturningToBackupSettingsRefreshesUploadStatus() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let backup = root.appendingPathComponent("backup.psworkspacebackup")
    try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "StorageManagementRefreshTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = WorkspaceBackupScheduleSettings(lastBackupPath: backup.path)
    let store = SharedInboxIsolationTests.makeStore(at: root)
    defaults.set(
      try JSONEncoder().encode(settings), forKey: WorkspaceBackupScheduler.settingsKey(for: store))
    let scheduler = WorkspaceBackupScheduler(
      store: store, defaults: defaults,
      defaultDestinationFolderURL: root.appendingPathComponent("inventory"))
    var observed: WorkspaceBackupCloudUploadStatus = .waitingForUpload
    scheduler.cloudUploadStatusReader = { url in
      XCTAssertEqual(url.standardizedFileURL.path, backup.standardizedFileURL.path)
      return observed
    }
    let coordinator = WorkbenchLaunchCoordinator(
      sessionRecovery: WorkbenchSessionRecovery(defaults: defaults, keyPrefix: "session"))
    let ui = EditorAccessibilityFixture(
      StorageManagementView(
        store: store, coordinator: coordinator,
        backupScheduler: scheduler, scope: .backupAndRestore))
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "workspace-backup-verify") != nil }
    try await ui.wait { scheduler.cloudUploadStatus == .waitingForUpload }
    observed = .uploadConfirmed
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    try await ui.wait { scheduler.cloudUploadStatus == .uploadConfirmed }
  }
}

extension SettingsInteractiveCoverageTests {
  @MainActor
  func testExternalRSSTokenValidatesEndpointAndReportsStorageFailuresBeforeClearing() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "SyntheticRSSSettings." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try RSSExternalSyncConfiguration(isEnabled: true, serverURLString: "invalid").save(
      defaults: defaults)
    let reader = RSSReaderStore(
      fileURL: root.appendingPathComponent("rss.sqlite"), userDefaults: defaults)
    struct Record: Sendable {
      var data: Data?
      var attempts = 0
      var adds = 0
      var acceptsWrites = false
      var acceptsDelete = false
    }
    struct SyncTransport: RSSExternalSyncTransport {
      func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.host, "rss.example.invalid")
        XCTAssertEqual(url.path, "/v1/feeds")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Auth-Token"), "inline-token")
        let response = try XCTUnwrap(
          HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil))
        return (Data(), response)
      }
    }
    let state = OSAllocatedUnfairLock(initialState: Record())
    let tokens = RSSExternalSyncTokenStorage(
      copyMatching: { _, result in
        guard let data = state.withLock({ $0.data }) else { return errSecItemNotFound }
        result?.pointee = data as CFData
        return errSecSuccess
      },
      update: { query, attributes in
        let context = (query as NSDictionary)[kSecUseAuthenticationContext] as? LAContext
        XCTAssertEqual(context?.interactionNotAllowed, true)
        let data = (attributes as NSDictionary)[kSecValueData] as? Data
        return state.withLock {
          $0.attempts += 1
          guard $0.data != nil else { return errSecItemNotFound }
          guard $0.acceptsWrites else { return errSecInteractionNotAllowed }
          $0.data = data
          return errSecSuccess
        }
      },
      add: { attributes, _ in
        let data = (attributes as NSDictionary)[kSecValueData] as? Data
        return state.withLock {
          $0.adds += 1
          guard $0.acceptsWrites else { return errSecInteractionNotAllowed }
          $0.data = data
          return errSecSuccess
        }
      },
      delete: { _ in
        state.withLock {
          guard $0.acceptsDelete else { return errSecInteractionNotAllowed }
          $0.data = nil
          return errSecSuccess
        }
      })

    let ui = EditorAccessibilityFixture(
      Form {
        RSSExternalSyncSettingsSection(
          store: reader, defaults: defaults, tokens: tokens,
          service: RSSExternalSyncService(transport: SyncTransport()))
      })
    defer { ui.tearDown() }
    func hasMessage(_ message: String) -> Bool {
      ui.elements().contains {
        $0.accessibilityLabel() == message || $0.accessibilityValue() as? String == message
      }
    }
    try ui.press(label: String(localized: "显示令牌输入"))
    try await ui.wait { ui.element(label: String(localized: "隐藏令牌输入")) != nil }
    try XCTUnwrap(ui.element(identifier: "rss-external-sync-token")).enterText(
      "  synthetic-token  ")
    let save = String(localized: "保存令牌")
    try ui.press(label: save)
    try await ui.wait { hasMessage(RSSExternalSyncError.invalidServerURL.localizedDescription) }
    try ui.press(identifier: "rss-external-sync-now")
    try await ui.wait { hasMessage(RSSExternalSyncError.invalidServerURL.localizedDescription) }
    XCTAssertEqual(state.withLock { $0.attempts }, 0)

    try XCTUnwrap(ui.element(identifier: "rss-external-sync-url")).enterText(
      "https://rss.example.invalid")
    try await ui.wait {
      RSSExternalSyncConfiguration.load(defaults: defaults).serverURLString
        == "https://rss.example.invalid"
    }
    try ui.press(label: save)
    try await ui.wait { state.withLock { $0.attempts } == 1 }
    try await ui.wait { hasMessage(String(localized: "无法写入系统钥匙串，请检查权限后重试。")) }
    XCTAssertNil(state.withLock { $0.data })
    state.withLock { $0.acceptsWrites = true }
    try ui.press(label: save)
    try await ui.wait {
      state.withLock { $0.data != nil }
        && ui.element(label: save)?.isAccessibilityEnabled() == false
    }
    var config = RSSExternalSyncConfiguration.load(defaults: defaults)
    let original = await tokens.loadToken(for: config)
    XCTAssertEqual(original, "synthetic-token")
    state.withLock { $0.acceptsWrites = false }
    let denied = await tokens.saveToken("denied", for: config)
    XCTAssertFalse(denied)
    XCTAssertEqual(state.withLock { $0.adds }, 2)
    state.withLock { $0.acceptsWrites = true }
    let saved = await tokens.saveToken("replacement", for: config)
    XCTAssertTrue(saved)
    let replacement = await tokens.loadToken(for: config)
    XCTAssertEqual(replacement, "replacement")
    config.protocolKind = .googleReader
    let differentProtocol = await tokens.loadToken(for: config)
    XCTAssertNil(differentProtocol)
    config.serverURLString = "https://different.example.invalid"
    config.protocolKind = .miniflux
    let differentServer = await tokens.loadToken(for: config)
    XCTAssertNil(differentServer)

    try XCTUnwrap(ui.element(identifier: "rss-external-sync-token")).enterText("  inline-token  ")
    state.withLock { $0.acceptsWrites = false }
    try ui.press(identifier: "rss-external-sync-now")
    try await ui.wait { hasMessage(String(localized: "无法写入系统钥匙串，请检查权限后重试。")) }
    let preserved = await tokens.loadToken(
      for: RSSExternalSyncConfiguration.load(defaults: defaults))
    XCTAssertEqual(preserved, "replacement")
    state.withLock { $0.acceptsWrites = true }
    try ui.press(identifier: "rss-external-sync-now")
    try await ui.wait { hasMessage(RSSExternalSyncError.httpFailure(503).localizedDescription) }
    let stored = await tokens.loadToken(for: RSSExternalSyncConfiguration.load(defaults: defaults))
    XCTAssertEqual(stored, "inline-token")
    XCTAssertEqual(ui.element(label: save)?.isAccessibilityEnabled(), false)

    try ui.press(label: String(localized: "清除"))
    let confirm = String(localized: "清除令牌")
    let deniedDialog = try await waitForDialogButton(named: confirm, in: ui)
    XCTAssertTrue(pressButton(try XCTUnwrap(deniedDialog)))
    try await ui.wait { hasMessage(String(localized: "无法清除系统钥匙串中的同步令牌。")) }
    XCTAssertNotNil(state.withLock { $0.data })
    state.withLock { $0.acceptsDelete = true }
    try ui.press(label: String(localized: "清除"))
    let confirmation = try await waitForDialogButton(named: confirm, in: ui)
    XCTAssertTrue(pressButton(try XCTUnwrap(confirmation)))
    try await ui.wait { state.withLock { $0.data == nil } }
    try ui.press(identifier: "rss-external-sync-now")
    try await ui.wait { hasMessage(RSSExternalSyncError.missingToken.localizedDescription) }
    state.withLock { $0.data = Data("legacy unbound credential".utf8) }
    let legacy = await tokens.loadToken(for: RSSExternalSyncConfiguration.load(defaults: defaults))
    XCTAssertNil(legacy)
  }
}
