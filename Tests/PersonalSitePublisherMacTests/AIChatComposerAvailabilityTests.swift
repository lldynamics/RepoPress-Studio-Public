import AppKit
import ApplicationServices
import PublishingAICore
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class AIChatComposerAvailabilityTests: XCTestCase {
  func testQuickSwitchWithoutDraftUsesTheDisplayedGeneralConversation() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    var connection = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Window connection", preset: .deepSeek))
    connection.config.model = AIProviderPreset.deepSeek.defaultModel
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    let displayed = try XCTUnwrap(
      store.ai.startNewGeneralChatConversation(connectionProfileID: connection.id))
    XCTAssertTrue(
      store.ai.setGeneralChatSelectedModel("deepseek-reasoner", conversationID: displayed.id))
    let other = try XCTUnwrap(store.ai.startNewGeneralChatConversation())
    XCTAssertNotEqual(other.id, displayed.id)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store),
      draft: nil, generalConversationID: displayed.id)

    XCTAssertTrue(sheet.isGeneralMode)
    XCTAssertEqual(sheet.currentConnectionTestIdentity?.connectionProfileID, connection.id)
    XCTAssertEqual(sheet.currentConnectionTestIdentity?.config, connection.config)
    XCTAssertEqual(
      sheet.currentConnectionTestIdentity?.model, AIProviderPreset.deepSeekHighQualityModel)
    XCTAssertEqual(
      sheet.currentConnectionTestIdentity?.scope,
      .general(conversationID: displayed.id, followsActiveConversation: false))
  }

  func testRenderSyntheticQuickSwitchWhenSnapshotPathIsProvided() async throws {
    guard let path = ProcessInfo.processInfo.environment["REPOPRESS_AI_SWITCH_SNAPSHOT"],
      !path.isEmpty
    else { throw XCTSkip("Set REPOPRESS_AI_SWITCH_SNAPSHOT to render synthetic UI.") }
    let (store, defaults) = try makeIsolatedSwitchStore()
    let profiles = [
      ("OpenAI · 日常写作", "gpt-4.1"),
      ("DeepSeek · 长文推理", "deepseek-reasoner"),
      ("本地 Ollama", "qwen3:8b"),
      ("团队服务 · 编辑专用", "team-editor-model"),
      ("备用服务 · 较长的连接档案名称", "backup-long-context-model"),
    ]
    for (index, item) in profiles.enumerated() {
      var profile =
        index == 0
        ? store.activeAIConnectionProfile
        : try XCTUnwrap(store.createAIConnectionProfile(named: item.0, preset: .custom))
      profile.name = item.0
      profile.config.baseURL = "https://fixture-\(index).example.invalid/v1"
      profile.config.model = item.1
      profile.config.requiresAPIKey = false
      XCTAssertTrue(store.updateAIConnectionProfile(profile))
    }
    var chosen = try XCTUnwrap(store.aiConnectionProfiles.first { $0.name == profiles[1].0 })
    let environment = ProcessInfo.processInfo.environment
    if environment["REPOPRESS_AI_SWITCH_STATE"] == "missing-key" {
      chosen.config.requiresAPIKey = true
      XCTAssertTrue(store.updateAIConnectionProfile(chosen))
    }
    let isDark = environment["REPOPRESS_AI_SWITCH_SCHEME"] == "dark"
    let width = Double(environment["REPOPRESS_AI_SWITCH_WIDTH"] ?? "") ?? 560
    let height = Double(environment["REPOPRESS_AI_SWITCH_HEIGHT"] ?? "") ?? 760
    let conversation = try XCTUnwrap(
      store.ai.startNewGeneralChatConversation(connectionProfileID: chosen.id))
    store.ai.setChatContextMode(.general)
    store.aiStore.isAIChatRunning = environment["REPOPRESS_AI_SWITCH_STATE"] == "busy"
    defer { store.aiStore.isAIChatRunning = false }
    let view = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: nil,
      generalConversationID: conversation.id
    )
    .defaultAppStorage(defaults)
    .environment(\.colorScheme, isDark ? .dark : .light)
    .frame(width: width, height: height)
    .background(Color(nsColor: .windowBackgroundColor))
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    window.contentView = host
    defer { window.contentView = nil }
    for _ in 0..<10 {
      try await Task.sleep(for: .milliseconds(50))
      host.layoutSubtreeIfNeeded()
    }
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: path), options: .atomic)
    XCTAssertGreaterThan(png.count, 10_000)
    let inspector = AIChatContextInspectorView(
      store: store, selectedDraftID: nil, usesWindowDraftSelection: true,
      surfaceState: .constant(
        AIChatSurfaceState(
          surface: .inspector, selectedConversationID: conversation.id)),
      operationSession: AIChatSurfaceOperationSession())
    let header = NSHostingView(
      rootView: inspector.inspectorHeader
        .environment(\.colorScheme, isDark ? .dark : .light)
        .frame(width: 360, height: 180, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor)))
    header.frame = NSRect(x: 0, y: 0, width: 360, height: 180)
    window.contentView = header
    for _ in 0..<5 {
      try await Task.sleep(for: .milliseconds(50))
      header.layoutSubtreeIfNeeded()
    }
    let headerBitmap = try XCTUnwrap(header.bitmapImageRepForCachingDisplay(in: header.bounds))
    header.cacheDisplay(in: header.bounds, to: headerBitmap)
    let headerPNG = try XCTUnwrap(headerBitmap.representation(using: .png, properties: [:]))
    try headerPNG.write(to: URL(fileURLWithPath: path + "-header.png"), options: .atomic)
  }

  func testArticleQuickSwitchTargetsDisplayedSiteAndKeepsOtherWindowSelection() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let firstSite = store.activeProfile
    let draft = try XCTUnwrap(store.selectedDraft)
    let priorConnection = store.activeAIConnectionProfile.id
    var otherSite = firstSite
    otherSite.id = UUID()
    otherSite.name = "Other synthetic site"
    store.updateActiveProfile(otherSite)
    let replacement = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Replacement", preset: .deepSeek))
    store.ai.setChatContextMode(.site)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: draft)

    sheet.selectConnection(replacement.id)

    XCTAssertEqual(store.profile(for: draft).aiConnectionProfileID, replacement.id)
    XCTAssertEqual(store.activeProfileID, otherSite.id)
    XCTAssertEqual(store.activeAIConnectionProfile.id, priorConnection)
    XCTAssertEqual(sheet.currentConnectionTestIdentity?.connectionProfileID, replacement.id)
    XCTAssertEqual(sheet.currentConnectionTestIdentity?.config, replacement.config)
    XCTAssertEqual(
      sheet.currentConnectionTestIdentity?.scope,
      .article(
        draftID: draft.id, draftScope: draft.scope, siteProfileID: firstSite.id,
        conversationID: store.ai.activeChatConversationID(for: draft.id)))
    XCTAssertFalse(store.selectAIConnectionProfile(replacement.id, forProfileID: UUID()))
    XCTAssertEqual(store.activeProfileID, otherSite.id)
  }

  func testArticleModelSelectionUsesDisplayedDraftAndPreservesOtherConversation() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    var secondDraft = firstDraft
    secondDraft.id = UUID()
    secondDraft.title = "Second synthetic draft"
    store.setDrafts(store.drafts + [secondDraft])
    store.ai.prepareChat(for: secondDraft)
    store.ai.setChatCustomModel("second-window-model", for: secondDraft)
    store.ai.setChatCustomModel("first-window-model", for: firstDraft)
    store.ai.setChatContextMode(.site)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: firstDraft)

    XCTAssertEqual(sheet.currentGrade, .custom)
    XCTAssertEqual(sheet.currentSelectedModel, "first-window-model")
    XCTAssertEqual(sheet.currentConnectionTestIdentity?.model, "first-window-model")
    XCTAssertEqual(store.ai.chatSelectedModel(for: secondDraft), "second-window-model")
    XCTAssertEqual(store.aiChatDraftID, secondDraft.id)
    store.ai.setChatModelGrade(.standard, for: firstDraft)
    XCTAssertEqual(store.ai.chatSelectedModel(for: firstDraft), "")
    XCTAssertEqual(store.ai.chatSelectedModel(for: secondDraft), "second-window-model")
  }

  func testGeneralQuickSwitchKeepsOtherConversationAndSiteBinding() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let initialConnection = store.activeAIConnectionProfile.id
    let first = try XCTUnwrap(store.ai.startNewGeneralChatConversation())
    let second = try XCTUnwrap(store.ai.startNewGeneralChatConversation())
    let replacement = try XCTUnwrap(
      store.createAIConnectionProfile(named: "General replacement", preset: .deepSeek))
    store.ai.setChatContextMode(.general)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: nil,
      generalConversationID: first.id)
    sheet.selectConnection(replacement.id)
    XCTAssertEqual(
      store.ai.generalChatConversation(withID: first.id)?.connectionProfileID, replacement.id)
    XCTAssertEqual(
      store.ai.generalChatConversation(withID: second.id)?.connectionProfileID, initialConnection)
    XCTAssertEqual(store.activeAIConnectionProfile.id, initialConnection)
    XCTAssertEqual(sheet.currentConnectionTestIdentity?.connectionProfileID, replacement.id)
  }

  func testArticleHeaderUsesItsOwnConnectionKeyAvailability() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    var original = store.activeAIConnectionProfile
    original.config = AIProviderConfig(
      preset: .custom, baseURL: "https://first.example.invalid/v1", model: "first-model",
      requiresAPIKey: true)
    XCTAssertTrue(store.updateAIConnectionProfile(original))
    let otherConnection = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Other window with key", preset: .deepSeek))
    var otherSite = store.activeProfile
    otherSite.id = UUID()
    otherSite.aiConnectionProfileID = otherConnection.id
    otherSite.aiProviderConfig = otherConnection.config
    store.updateActiveProfile(otherSite)
    XCTAssertTrue(
      store.ai.saveAPIKey(
        "synthetic-placeholder-not-a-key", connectionProfileID: otherConnection.id))
    store.ai.setChatContextMode(.site)
    let inspector = AIChatContextInspectorView(
      store: store, selectedDraftID: draft.id, usesWindowDraftSelection: true,
      surfaceState: .constant(AIChatSurfaceState(surface: .inspector)),
      operationSession: AIChatSurfaceOperationSession())
    XCTAssertTrue(store.ai.keyAvailability(forConnectionProfileID: otherConnection.id).hasToken)
    XCTAssertTrue(inspector.isAIKeyMissing)
    XCTAssertEqual(inspector.connectionReadiness, .missingAPIKey)
    XCTAssertEqual(inspector.currentChatConnectionProfile?.id, original.id)
  }

  func testFirstGeneralSelectionCreatesConversationWithoutChangingSiteConnection() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let originalID = store.activeAIConnectionProfile.id
    let replacement = try XCTUnwrap(
      store.createAIConnectionProfile(named: "First selection", preset: .deepSeek))
    store.ai.setChatContextMode(.general)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: nil)
    sheet.selectConnection(replacement.id)
    sheet.selectModelGrade(.highQuality)
    XCTAssertEqual(store.ai.activeGeneralChatConversation?.connectionProfileID, replacement.id)
    XCTAssertEqual(store.ai.activeGeneralChatConversation?.modelGrade, .highQuality)
    XCTAssertEqual(store.activeAIConnectionProfile.id, originalID)
  }

  func testMissingExplicitConversationDoesNotFallBackToAnotherConversation() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let current = try XCTUnwrap(store.ai.startNewGeneralChatConversation())
    let replacement = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Must not select", preset: .deepSeek))
    store.ai.setChatContextMode(.general)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: nil,
      generalConversationID: UUID())
    XCTAssertFalse(sheet.canChangeSelection)
    XCTAssertNil(sheet.currentConnectionTestIdentity)
    sheet.selectConnection(replacement.id)
    sheet.selectModelGrade(.highQuality)
    XCTAssertEqual(store.ai.activeGeneralChatConversation, current)
  }

  func testBusyQuickSwitchDoesNotMutateConnectionOrArticleModel() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    let draft = try XCTUnwrap(store.selectedDraft)
    let initialConnection = store.activeAIConnectionProfile.id
    let replacement = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Busy replacement", preset: .deepSeek))
    store.ai.setChatContextMode(.site)
    let sheet = AIChatModelQuickSwitchSheet(
      ai: store.ai, chatState: WorkbenchAIChatFeatureFacade(store: store), draft: draft)
    store.aiStore.isAIChatRunning = true
    XCTAssertFalse(sheet.canChangeSelection)
    sheet.selectConnection(replacement.id)
    store.ai.setChatCustomModel("must-not-apply", for: draft)
    XCTAssertEqual(store.activeAIConnectionProfile.id, initialConnection)
    XCTAssertNotEqual(store.ai.chatSelectedModel(for: draft), "must-not-apply")
    store.aiStore.isAIChatRunning = false
  }

  private func makeIsolatedSwitchStore() throws -> (WorkbenchStore, UserDefaults) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIChatSwitch-\(UUID().uuidString)", isDirectory: true)
    let suite = "AIChatSwitch.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {}
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    let keychain = KeychainTokenStore.inMemoryAI()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("store.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: root.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: keychain,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: keychain, localFileURL: root.appendingPathComponent("credentials.json"),
        userDefaults: defaults),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    return (store, defaults)
  }

  func testMissingAPIKeyAllowsComposingButBlocksSendingInBothContexts() throws {
    let (store, _) = try makeIsolatedSwitchStore()
    var connection = store.activeAIConnectionProfile
    connection.config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://example.invalid/v1",
      model: "test-model",
      requiresAPIKey: true
    )
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    store.setAITokenAvailability(KeychainTokenAvailability(hasToken: false))
    let draftID = try XCTUnwrap(store.selectedDraftID)

    for mode in [AIPublishingChatContextMode.site, .general] {
      store.setAIChatContextMode(mode)
      let conversation = AIConversation(
        scope: mode == .general ? .general : .draft(draftID),
        connectionProfileID: connection.id
      )
      store.aiStore.aiConversations = [conversation]
      let inspector = AIChatContextInspectorView(
        store: store,
        selectedDraftID: mode == .site ? draftID : nil,
        usesWindowDraftSelection: true,
        surfaceState: .constant(
          AIChatSurfaceState(
            surface: .inspector,
            selectedConversationID: conversation.id,
            composerTextByConversation: [conversation.id: "Keep this question until a key is ready"]
          )
        ),
        operationSession: AIChatSurfaceOperationSession()
      )

      XCTAssertTrue(inspector.isAIKeyMissing)
      XCTAssertFalse(inspector.isComposerInputUnavailable)
      XCTAssertFalse(inspector.trimmedInput.isEmpty)
      XCTAssertFalse(inspector.canSubmitMessage)
      inspector.submitMessage()
      XCTAssertTrue(store.aiStore.aiConversations[0].messages.isEmpty)
      XCTAssertFalse(inspector.inputText.isEmpty)
    }
  }

  func testMountedGeneralComposerTracksKeyChangesForItsOwnConnection() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let (store, _) = try makeIsolatedSwitchStore()
    let primary = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Site connection", preset: .openAICompatible))
    XCTAssertTrue(store.selectAIConnectionProfile(primary.id))
    XCTAssertTrue(store.ai.saveAPIKey("fixture-primary", connectionProfileID: primary.id))
    let secondary = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Conversation connection", preset: .deepSeek))
    let conversation = try XCTUnwrap(
      store.ai.startNewGeneralChatConversation(connectionProfileID: secondary.id))
    store.ai.setChatContextMode(.general)
    let ui = EditorAccessibilityFixture(
      AIChatContextInspectorView(
        store: store, selectedDraftID: nil, usesWindowDraftSelection: true,
        surfaceState: .constant(
          AIChatSurfaceState(
            surface: .inspector,
            selectedConversationID: conversation.id,
            composerTextByConversation: [conversation.id: "Question to keep"])),
        operationSession: AIChatSurfaceOperationSession()),
      width: 420, height: 800)
    defer { ui.tearDown() }

    func waitForConnectionState(_ readiness: AIChatConnectionReadiness) async throws {
      try await ui.wait {
        let send = ui.element(identifier: "ai-assistant-send-button", role: .button)
        let status = ui.element(identifier: "ai-assistant-connection-status")
        return send?.isAccessibilityEnabled() == readiness.isReady
          && (status?.accessibilityValue() as? String)?.hasSuffix(readiness.detail) == true
      }
    }

    try await waitForConnectionState(.missingAPIKey)
    XCTAssertTrue(store.ai.saveAPIKey("fixture-secondary", connectionProfileID: secondary.id))
    try await waitForConnectionState(.ready)
    store.ai.deleteAPIKey(connectionProfileID: secondary.id)
    try await waitForConnectionState(.missingAPIKey)
    XCTAssertEqual(store.activeAIConnectionProfile.id, primary.id)
    XCTAssertTrue(store.ai.tokenAvailability.hasToken)
  }

  func testInteractiveQuickSwitchCoversConnectionModelCustomTestAndEdgeStates() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let transport = MockQuickSwitchAITransport()
    let (store, defaults) = try await makeInteractiveSwitchStore(transport: transport)

    var primary = store.activeAIConnectionProfile
    primary.name = "Primary DeepSeek"
    primary.config = AIProviderConfig(
      preset: .deepSeek,
      baseURL: AIProviderPreset.deepSeek.defaultBaseURL,
      model: AIProviderPreset.deepSeek.defaultModel,
      requiresAPIKey: false
    )
    XCTAssertTrue(store.updateAIConnectionProfile(primary))
    store.ai.grantDataSharingConsent(for: primary.config, enablingRemoteAI: true)

    var secondary = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Secondary OpenAI", preset: .openAICompatible))
    secondary.config = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: AIProviderPreset.openAICompatible.defaultBaseURL,
      model: AIProviderPreset.openAICompatible.defaultModel,
      requiresAPIKey: false
    )
    XCTAssertTrue(store.updateAIConnectionProfile(secondary))
    store.ai.grantDataSharingConsent(for: secondary.config, enablingRemoteAI: true)

    var emptyURLProfile = try XCTUnwrap(
      store.createAIConnectionProfile(named: "No Base URL", preset: .custom))
    emptyURLProfile.config.baseURL = ""
    emptyURLProfile.config.requiresAPIKey = false
    XCTAssertTrue(store.updateAIConnectionProfile(emptyURLProfile))

    let generalConversation = try XCTUnwrap(
      store.ai.startNewGeneralChatConversation(connectionProfileID: primary.id))
    store.ai.setChatContextMode(.general)

    let ui = EditorAccessibilityFixture(
      AIChatModelQuickSwitchSheet(
        ai: store.ai,
        chatState: WorkbenchAIChatFeatureFacade(store: store),
        draft: nil,
        generalConversationID: generalConversation.id
      )
      .defaultAppStorage(defaults),
      width: 580,
      height: 760
    )
    defer { ui.tearDown() }

    try await ui.wait {
      ui.element(identifier: "ai-quick-switch-connection-\(secondary.id.uuidString)") != nil
    }

    // Exercise search empty state and clearing search.
    let searchField = try XCTUnwrap(ui.element(label: "搜索模型名称或配置档案…"))
    try searchField.enterText("zzznomatch-quick-switch")
    try await ui.wait { ui.element(label: "清空搜索", role: .button) != nil }
    try ui.press(label: "清空搜索")
    try await ui.wait {
      ui.element(identifier: "ai-quick-switch-connection-\(secondary.id.uuidString)") != nil
    }

    // Switch to another connection via UI.
    try ui.press(identifier: "ai-quick-switch-connection-\(secondary.id.uuidString)")
    try await ui.wait {
      store.ai.generalChatConversation(withID: generalConversation.id)?.connectionProfileID
        == secondary.id
    }

    // Select a non-standard grade candidate, then custom model, then reset.
    if let highQualityButton = ui.elements().first(where: {
      $0.accessibilityRole() == .button
        && ($0.accessibilityLabel()?.contains("高质量") == true
          || $0.accessibilityLabel()?.contains("快速") == true)
    }) {
      XCTAssertTrue(highQualityButton.accessibilityPerformPress())
      try await ui.wait {
        let grade = store.ai.generalChatConversation(withID: generalConversation.id)?.modelGrade
        return grade == .highQuality || grade == .fast
      }
    }

    try ui.press(label: "自定义模型")
    try await ui.wait { ui.element(label: "自定义模型名称") != nil }
    let customField = try XCTUnwrap(ui.element(label: "自定义模型名称"))
    try customField.enterText("custom-switch-general")
    try await ui.wait { ui.element(label: "应用", role: .button)?.isAccessibilityEnabled() == true }
    try ui.press(label: "应用")
    try await ui.wait {
      store.ai.generalChatConversation(withID: generalConversation.id)?.selectedModel
        == "custom-switch-general"
    }

    // Successful connection test -> populates connectionReport.
    try ui.press(label: "测试连接")
    try await ui.wait {
      ui.elements().contains {
        ($0.accessibilityLabel()?.contains("连接正常") == true)
          || (($0.accessibilityValue() as? String)?.contains("连接正常") == true)
          || (($0.accessibilityValue() as? String)?.contains("响应：OK") == true)
      }
    }
    let initialRequests = await transport.requestCount()
    XCTAssertGreaterThanOrEqual(initialRequests, 1)

    // Switch back to default model -> invalidates report.
    try ui.press(label: "恢复默认模型")
    try await ui.wait {
      store.ai.generalChatConversation(withID: generalConversation.id)?.modelGrade == .standard
    }

    // Failing connection test -> hits failedConnectionTest / connectionStatusColor / warning detail.
    await transport.setShouldFail(true)
    try ui.press(label: "测试连接")
    try await ui.wait {
      ui.elements().contains {
        $0.accessibilityLabel()?.contains("连接测试未完成") == true
          || ($0.accessibilityValue() as? String)?.contains("连接测试未完成") == true
      }
    }
    let failedRequests = await transport.requestCount()
    XCTAssertGreaterThan(failedRequests, initialRequests)

    // Select empty-URL connection to cover missing Base URL branch.
    try ui.press(identifier: "ai-quick-switch-connection-\(emptyURLProfile.id.uuidString)")
    try await ui.wait {
      store.ai.generalChatConversation(withID: generalConversation.id)?.connectionProfileID
        == emptyURLProfile.id
    }

    // Close button.
    try ui.press(label: "关闭 AI 快捷切换")
    ui.tearDown()

    // Site / draft mode quick switch: custom model, grade selection, reset default.
    let draft = try XCTUnwrap(store.selectedDraft)
    store.ai.prepareChat(for: draft)
    store.ai.setChatContextMode(.site)
    XCTAssertTrue(store.selectAIConnectionProfile(primary.id))
    let siteUI = EditorAccessibilityFixture(
      AIChatModelQuickSwitchSheet(
        ai: store.ai,
        chatState: WorkbenchAIChatFeatureFacade(store: store),
        draft: draft
      )
      .defaultAppStorage(defaults),
      width: 580,
      height: 760
    )
    defer { siteUI.tearDown() }
    try await siteUI.wait { siteUI.element(label: "自定义模型") != nil }
    if let candidateButton = siteUI.elements().first(where: {
      $0.accessibilityRole() == .button
        && ($0.accessibilityLabel()?.contains("高质量") == true
          || $0.accessibilityLabel()?.contains("快速") == true)
    }) {
      XCTAssertTrue(candidateButton.accessibilityPerformPress())
      try await siteUI.wait {
        let grade = store.ai.chatModelGrade(for: draft)
        return grade == .highQuality || grade == .fast
      }
    }
    try siteUI.press(label: "自定义模型")
    try await siteUI.wait { siteUI.element(label: "自定义模型名称") != nil }
    let siteCustomField = try XCTUnwrap(siteUI.element(label: "自定义模型名称"))
    try siteCustomField.enterText("custom-switch-site")
    try await siteUI.wait {
      siteUI.element(label: "应用", role: .button)?.isAccessibilityEnabled() == true
    }
    try siteUI.press(label: "应用")
    try await siteUI.wait { store.ai.chatSelectedModel(for: draft) == "custom-switch-site" }
    try siteUI.press(label: "恢复默认模型")
    try await siteUI.wait { store.ai.chatModelGrade(for: draft) == .standard }
    siteUI.tearDown()

    // Unavailable general conversation, busy running state, and retired account connection.
    let unavailableUI = EditorAccessibilityFixture(
      AIChatModelQuickSwitchSheet(
        ai: store.ai,
        chatState: WorkbenchAIChatFeatureFacade(store: store),
        draft: nil,
        generalConversationID: UUID()
      )
      .defaultAppStorage(defaults),
      width: 580,
      height: 760
    )
    defer { unavailableUI.tearDown() }
    try await unavailableUI.wait {
      unavailableUI.element(identifier: "ai-quick-switch-current-selection") != nil
    }
    unavailableUI.tearDown()

    store.aiStore.isAIChatRunning = true
    let busyUI = EditorAccessibilityFixture(
      AIChatModelQuickSwitchSheet(
        ai: store.ai,
        chatState: WorkbenchAIChatFeatureFacade(store: store),
        draft: nil,
        generalConversationID: generalConversation.id
      )
      .defaultAppStorage(defaults),
      width: 580,
      height: 760
    )
    defer {
      store.aiStore.isAIChatRunning = false
      busyUI.tearDown()
    }
    try await busyUI.wait {
      busyUI.element(identifier: "ai-quick-switch-current-selection") != nil
    }
    store.aiStore.isAIChatRunning = false
    busyUI.tearDown()

    let retiredProfile = AIConnectionProfile(
      name: "Retired",
      config: AIProviderConfig(preset: .codexAppServer, requiresAPIKey: false)
    )
    store.aiConnectionProfiles.append(retiredProfile)
    let retiredConv = AIConversation(
      scope: .general,
      connectionProfileID: retiredProfile.id,
      contextMode: .general
    )
    store.aiStore.aiConversations.append(retiredConv)
    let retiredUI = EditorAccessibilityFixture(
      AIChatModelQuickSwitchSheet(
        ai: store.ai,
        chatState: WorkbenchAIChatFeatureFacade(store: store),
        draft: nil,
        generalConversationID: retiredConv.id
      )
      .defaultAppStorage(defaults),
      width: 580,
      height: 760
    )
    defer { retiredUI.tearDown() }
    try await retiredUI.wait {
      retiredUI.element(identifier: "ai-quick-switch-current-selection") != nil
    }
  }

  func testInspectorContextMenuIncludesSeededRSSArticleReferences() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let (store, defaults) = try await makeInteractiveSwitchStore(
      transport: MockQuickSwitchAITransport(),
      seedRSS: true
    )
    var profile = store.activeAIConnectionProfile
    profile.config = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: AIProviderPreset.openAICompatible.defaultBaseURL,
      model: AIProviderPreset.openAICompatible.defaultModel,
      requiresAPIKey: false
    )
    XCTAssertTrue(store.updateAIConnectionProfile(profile))
    let draft = try XCTUnwrap(store.selectedDraft)
    store.ai.setChatContextMode(.site)

    let windowSession = WorkspaceWindowSession(
      selectedSection: .writing,
      selectedDraftID: draft.id
    )
    let availableRefs = store.ai.availableChatContextReferences(
      for: draft,
      windowID: windowSession.windowID
    )
    XCTAssertFalse(availableRefs.filter { $0.kind == .rssArticle }.isEmpty)

    let inspector = AIChatContextInspectorView(
      store: store,
      selectedDraftID: draft.id,
      usesWindowDraftSelection: true,
      surfaceState: .constant(AIChatSurfaceState(surface: .inspector)),
      operationSession: AIChatSurfaceOperationSession()
    )

    let ui = EditorAccessibilityFixture(
      inspector
        .environment(\.workspaceWindowSession, windowSession)
        .defaultAppStorage(defaults),
      width: 380,
      height: 720
    )
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "ai-assistant-context-menu") != nil }

    let menuTarget = try XCTUnwrap(ui.element(identifier: "ai-assistant-context-menu"))
    XCTAssertTrue(menuTarget.isAccessibilityEnabled())
  }

  private func makeInteractiveSwitchStore(
    transport: any AIChatStreamingTransport,
    seedRSS: Bool = false
  ) async throws -> (WorkbenchStore, UserDefaults) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIChatSwitchInteractive-\(UUID().uuidString)", isDirectory: true)
    let suite = "AIChatSwitchInteractive.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let rssFileURL = root.appendingPathComponent("rss.sqlite")
    addTeardownBlock {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {}
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    if seedRSS {
      let feedURL = URL(string: "https://example.com/feed.xml") ?? root
      let articleLink = URL(string: "https://example.com/articles/rss-context-1")
      let rssStore = RSSReaderStore(
        fileURL: rssFileURL,
        fetchOperation: { _, _, _ in
          RSSFeedFetchResult(
            parsedFeed: RSSParsedFeed(
              title: "AI Context Feed",
              articles: [
                RSSParsedArticle(
                  id: "rss-context-article-1",
                  title: "Seeded RSS Reference Article",
                  link: articleLink,
                  publishedAt: Date(),
                  summaryHTML: "<p>Summary for RSS context testing.</p>",
                  contentHTML: "<p>Detailed body for RSS context testing.</p>"
                )
              ]
            ),
            responseURL: feedURL,
            etag: nil,
            lastModified: nil,
            notModified: false
          )
        },
        userDefaults: defaults
      )
      let feedID = try rssStore.addFeed(url: feedURL, title: "AI Context Feed")
      await rssStore.refresh(feedID: feedID, force: true)
    }

    let client = AIChatCompletionClient(transport: transport)
    let keychain = KeychainTokenStore.inMemoryAI()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("store.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: rssFileURL,
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: keychain,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: keychain, localFileURL: root.appendingPathComponent("credentials.json"),
        userDefaults: defaults),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiConnectionTestService: AIConnectionTestService(client: client),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    return (store, defaults)
  }
}

private actor MockQuickSwitchAITransport: AIChatStreamingTransport {
  private var shouldFail = false
  private var requests: [URLRequest] = []

  func setShouldFail(_ fail: Bool) {
    shouldFail = fail
  }

  func requestCount() -> Int {
    requests.count
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    if shouldFail {
      throw URLError(.cannotConnectToHost)
    }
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
      let modelsJSON = #"{"data":[{"id":"gpt-4.1","object":"model"}]}"#
      return (Data(modelsJSON.utf8), response)
    }
    let completionJSON = """
      {
        "id": "chatcmpl-quick-switch",
        "object": "chat.completion",
        "model": "gpt-4.1",
        "choices": [
          {
            "index": 0,
            "message": {
              "role": "assistant",
              "content": "OK"
            },
            "finish_reason": "stop"
          }
        ]
      }
      """
    return (Data(completionJSON.utf8), response)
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

final class AIChatQuickPromptDeliveryPolicyTests: XCTestCase {
  func testNewArticleComposerUsesDraftFallbackWhilePassingNilConversation() {
    let draftID = UUID()
    XCTAssertTrue(
      AIChatQuickPromptDeliveryPolicy.isArticleComposerReady(
        contextMode: .site,
        draftID: draftID,
        conversationID: nil,
        surfaceConversationID: draftID
      )
    )
    XCTAssertFalse(
      AIChatQuickPromptDeliveryPolicy.isArticleComposerReady(
        contextMode: .site,
        draftID: draftID,
        conversationID: nil,
        surfaceConversationID: UUID()
      )
    )
  }

  func testExistingArticleConversationRequiresMatchingComposer() {
    let draftID = UUID()
    let conversationID = UUID()
    XCTAssertTrue(
      AIChatQuickPromptDeliveryPolicy.isArticleComposerReady(
        contextMode: .site,
        draftID: draftID,
        conversationID: conversationID,
        surfaceConversationID: conversationID
      )
    )
    XCTAssertFalse(
      AIChatQuickPromptDeliveryPolicy.isArticleComposerReady(
        contextMode: .site,
        draftID: draftID,
        conversationID: conversationID,
        surfaceConversationID: draftID
      )
    )
    XCTAssertFalse(
      AIChatQuickPromptDeliveryPolicy.isArticleComposerReady(
        contextMode: .general,
        draftID: draftID,
        conversationID: conversationID,
        surfaceConversationID: conversationID
      )
    )
  }
}

final class MarkdownEditorAIWritingOperationsTests: XCTestCase {
  func testMissingAPIKeyOpensCredentialsWhileConfiguredAPIConnectionStaysAvailable() {
    let config = AIProviderConfig(preset: .openAICompatible, requiresAPIKey: true)

    XCTAssertEqual(
      MarkdownEditorAIConfigurationPresentation.destination(
        for: config, isAIEnabled: false
      ),
      .ai(.credentials)
    )
    XCTAssertNil(
      MarkdownEditorAIConfigurationPresentation.destination(
        for: config, isAIEnabled: true
      )
    )
  }

  func testRetiredAccountAlwaysOpensConnectionSettings() {
    for config in [
      AIProviderConfig(preset: .codexAppServer, requiresAPIKey: false),
      AIProviderConfig(
        preset: .custom, baseURL: "codex-app-server://chatgpt", requiresAPIKey: false),
      AIProviderConfig(
        preset: .custom, baseURL: "http://127.0.0.1/__repopress_codex_app_server__",
        requiresAPIKey: false),
    ] {
      XCTAssertEqual(
        MarkdownEditorAIConfigurationPresentation.destination(for: config, isAIEnabled: true),
        .ai(.connection))
      XCTAssertEqual(
        MarkdownEditorAIConfigurationPresentation.destination(for: config, isAIEnabled: false),
        .ai(.connection))
    }
  }

  func testLocalAIKeepsItsKeylessConfiguration() {
    XCTAssertNil(
      MarkdownEditorAIConfigurationPresentation.destination(
        for: AIProviderConfig(preset: .local, requiresAPIKey: false),
        isAIEnabled: true
      )
    )
  }

  func testFrontMatterSelectionCannotReuseTheLastBodySelection() {
    var actions = toolbarActions(selectionAvailability: .init(isEnabled: true))
    actions.isBodySelectionActive = false

    for kind: AIPublishingActionKind in [
      .rewriteSelection, .translateSelectionToChinese, .translateSelectionToEnglish,
    ] {
      XCTAssertFalse(actions.selectionAvailability(for: kind).isEnabled)
    }

    actions.isBodySelectionActive = true
    XCTAssertTrue(actions.selectionAvailability(for: .rewriteSelection).isEnabled)
  }

  func testSelectionMenuPreservesExistingRunningActionRestrictions() {
    let busy = AIPublishingActionAvailabilityPresentation(
      isEnabled: false, unavailableReason: "AI 正在处理"
    )
    let actions = toolbarActions(selectionAvailability: busy)

    XCTAssertEqual(actions.selectionAvailability(for: .rewriteSelection), busy)
    XCTAssertEqual(actions.selectionAvailability(for: .translateSelectionToEnglish), busy)
  }

  private func toolbarActions(
    selectionAvailability: AIPublishingActionAvailabilityPresentation
  ) -> MarkdownEditorToolbarActions {
    MarkdownEditorToolbarActions(
      onShowFindReplace: {},
      onShowOutline: {},
      onShowShortcutHelp: {},
      onOpenAIContextInspector: {},
      onOpenAITemplateLibrary: {},
      onRequestInlineAICompletion: {},
      onExportDocument: { _ in },
      selectionAIActionAvailability: { _ in selectionAvailability },
      articleAIActionAvailability: { _ in .init(isEnabled: true) },
      onPerformSelectionAIAction: { _ in },
      onPerformArticleAIAction: { _ in },
      onPerformConvergedSelectionAIAction: { _ in },
      onPerformConvergedArticleAIAction: { _ in },
      onPasteAIPromptToClipboard: {}
    )
  }
}

@MainActor
final class AIChatContextSurfacePresentationTests: XCTestCase {
  func testMissingKeyStateFitsACompactInspectorWithoutExpandingIt() {
    let view = NSHostingView(
      rootView: AIChatMissingKeyEmptyState(configureAIConnection: {})
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 300))
    XCTAssertGreaterThan(view.fittingSize.height, 0)
    XCTAssertLessThan(view.fittingSize.height, 160)
  }

  func testMissingKeyConfigurationIsVisibleAndKeepsDraftContextAcrossWorkspaces() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AIChatContextSurface-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workspace.json")),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      rssReaderFileURL: root.appendingPathComponent("rss.sqlite"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var connection = store.activeAIConnectionProfile
    connection.config = AIProviderConfig(
      preset: .custom, baseURL: "https://example.invalid/v1", model: "test-model",
      requiresAPIKey: true)
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    store.setAITokenAvailability(KeychainTokenAvailability(hasToken: false))
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = "明确属于写作的草稿"
    store.updateDraft(draft)
    store.setAIChatContextMode(.site)
    let navigation = NavigationCapture()
    let ui = EditorAccessibilityFixture(
      AIChatContextInspectorView(
        store: store, selectedDraftID: draft.id, usesWindowDraftSelection: true,
        surfaceState: .constant(AIChatSurfaceState(surface: .inspector)),
        operationSession: AIChatSurfaceOperationSession()
      )
      .environment(
        \.settingsWorkspaceCommandAction,
        SettingsWorkspaceCommandAction(open: { navigation.destination = $0 })),
      width: 320, height: 800)
    defer { ui.tearDown() }

    for section: WorkspaceSection in [.writing, .rss, .images] {
      store.selectSection(section)
      try await ui.wait {
        ui.element(identifier: "ai-assistant-configure-connection") != nil
          && (ui.element(identifier: "ai-assistant-active-context")?.accessibilityValue() as? String)?
            .contains("写作草稿：明确属于写作的草稿") == true
      }
    }
    try ui.press(identifier: "ai-assistant-configure-connection")
    XCTAssertEqual(navigation.destination, .ai(.credentials))
    XCTAssertFalse(store.ai.tokenAvailability.hasToken)
    XCTAssertTrue(store.ai.chatMessages.isEmpty)
    XCTAssertFalse(store.ai.isChatRunning)
  }

  @MainActor
  private final class NavigationCapture {
    var destination: SettingsDestination?
  }
}

@MainActor
final class AIChatFollowUpSuggestionsLayoutTests: XCTestCase {
  func testNarrowSuggestionsUseVerticalSpaceInsteadOfClippingLaterActions() async throws {
    let narrow = try await host(width: 260)
    let wide = try await host(width: 1300)
    XCTAssertEqual(narrow.fittingSize.width, 260, accuracy: 1)
    XCTAssertEqual(wide.fittingSize.width, 1300, accuracy: 1)
    XCTAssertGreaterThan(narrow.fittingSize.height, wide.fittingSize.height + 60)
    XCTAssertNil(narrow.window)
    XCTAssertNil(wide.window)
  }

  func testLongLocalizedAndUnbrokenTitlesWrapInsideNarrowWidth() async throws {
    let short = try await host(width: 240, titles: ["最后一项"])
    let long = try await host(
      width: 240,
      titles: [
        String(repeating: "完整检查下一步建议并补充例子", count: 8),
        String(repeating: "UnbrokenSuggestion", count: 12),
      ])
    XCTAssertEqual(long.fittingSize.width, 240, accuracy: 1)
    XCTAssertGreaterThan(long.fittingSize.height, short.fittingSize.height + 80)
  }

  func testEveryNativeSuggestionActionRemainsAccessibleAndSelectsItsOriginalPrompt() async throws {
    for width: CGFloat in [240, 1300] {
      var selected: [AIChatFollowUpSuggestion] = []
      let view = try await host(width: width, onSelect: { selected.append($0) })
      let buttons = suggestionButtons(in: view)
      try XCTSkipIf(
        buttons.isEmpty,
        "Detached SwiftUI host has no actionable AX tree; visible synthetic interaction acceptance remains pending"
      )
      XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, titles)
      for button in buttons {
        XCTAssertEqual(button.accessibilityRole(), .button)
        XCTAssertTrue(button.isAccessibilityEnabled())
        XCTAssertTrue(button.accessibilityPerformPress())
      }
      try await Task.sleep(for: .milliseconds(20))
      XCTAssertEqual(selected.map(\.title), titles)
      XCTAssertEqual(selected.map(\.prompt), titles.map { "Synthetic prompt: " + $0 })
      XCTAssertNil(view.window)
    }
  }

  func testRunningChatKeepsAllSuggestionsVisibleButDisabled() async throws {
    let view = try await host(width: 240, isRunning: true)
    let buttons = suggestionButtons(in: view)
    try XCTSkipIf(
      buttons.isEmpty,
      "Detached SwiftUI host has no actionable AX tree; visible synthetic interaction acceptance remains pending"
    )
    XCTAssertEqual(buttons.map { $0.accessibilityLabel() }, titles)
    XCTAssertTrue(buttons.allSatisfy { !$0.isAccessibilityEnabled() })
  }

  func testOptionalSyntheticNarrowWideAndLongTitlePreviews() async throws {
    guard let directory = ProcessInfo.processInfo.environment["REPOPRESS_FOLLOW_UP_PREVIEW_DIR"]
    else { throw XCTSkip("Offscreen preview is opt-in") }
    let root = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for scheme in [ColorScheme.light, .dark] {
      for width: CGFloat in [260, 1300] {
        let view = try await host(
          width: width, titles: titles + [String(repeating: "长标题完整可见·", count: 14)],
          scheme: scheme)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let name = "follow-up-\(scheme == .light ? "light" : "dark")-\(Int(width)).png"
        try png.write(to: root.appendingPathComponent(name), options: .atomic)
        XCTAssertNil(view.window)
      }
    }
  }

  private var titles: [String] {
    ["第一项·继续完善", "补充具体案例", "检查论证与结构", "生成摘要", "最后一项·检查全文"]
  }

  private func host(
    width: CGFloat, titles: [String]? = nil, isRunning: Bool = false,
    scheme: ColorScheme = .light,
    onSelect: @escaping (AIChatFollowUpSuggestion) -> Void = { _ in }
  ) async throws -> NSHostingView<AnyView> {
    let suggestions = (titles ?? self.titles).map {
      AIChatFollowUpSuggestion(title: $0, prompt: "Synthetic prompt: " + $0, icon: "sparkles")
    }
    let draft = ArticleDraft(
      siteProfileID: UUID(), title: "Synthetic layout", slug: "synthetic",
      bodyMarkdown: "Synthetic text only")
    let root = AIChatFollowUpSuggestionsView(
      suggestions: suggestions, isChatRunning: isRunning, draft: draft, onSelect: onSelect
    )
    .padding(10)
    .frame(width: width)
    .fixedSize(horizontal: false, vertical: true)
    .background(WorkbenchWritingSurface.color(usesWarmPaper: false))
    .environment(\.colorScheme, scheme)
    _ = NSApplication.shared
    let host = NSHostingView(rootView: AnyView(root))
    host.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(30))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    return host
  }

  private func suggestionButtons(in host: NSView) -> [EditorAccessibilityElement] {
    var visited = Set<ObjectIdentifier>()
    var result: [EditorAccessibilityElement] = []
    func visit(_ object: AnyObject) {
      guard visited.insert(ObjectIdentifier(object)).inserted else { return }
      let element = EditorAccessibilityElement(object: object)
      if element.accessibilityIdentifier()?.hasPrefix("ai-chat-follow-up-") == true,
        element.accessibilityRole() == .button
      {
        result.append(element)
      }
      for child in element.children { visit(child as AnyObject) }
      if let view = object as? NSView {
        for child in view.subviews { visit(child) }
      }
    }
    visit(host)
    return result
  }
}
