import Combine
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchAIChatFeatureFacadeTests: XCTestCase {
  func testSurfaceTokenCannotCancelForeignOperationButOwnedOperationCanStop() {
    let coordinator = AIChatOperationCoordinator()
    let foreignOwnerToken = UUID()
    let surfaceOwnerToken = UUID()

    let operationID = coordinator.begin(ownerToken: foreignOwnerToken)
    XCTAssertNotNil(operationID)
    XCTAssertFalse(
      coordinator.requestCancellation(
        whileRunning: true,
        expectedOwnerToken: surfaceOwnerToken
      )
    )
    XCTAssertFalse(coordinator.isCancellationRequested)
    XCTAssertTrue(
      coordinator.requestCancellation(
        whileRunning: true,
        expectedOwnerToken: foreignOwnerToken
      )
    )
    XCTAssertTrue(coordinator.isCancellationRequested)
    guard let operationID else {
      return XCTFail("expected the foreign operation to be admitted")
    }
    XCTAssertTrue(coordinator.finish(operationID))
  }

  private func makeStore(keychainTokenStore: KeychainTokenStore = .inMemoryAI()) -> WorkbenchStore {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ai-chat-facade-\(UUID().uuidString).json")
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: keychainTokenStore,
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
  }

  func testPublishesChatStateButIgnoresUnrelatedStoreState() {
    let store = makeStore()
    let facade = WorkbenchAIChatFeatureFacade(store: store)
    var changes = 0
    let cancellable = facade.objectWillChange.sink { changes += 1 }

    store.setAIChatMessage("流式状态")
    store.setAIChatMessages([
      AIPublishingChatMessage(role: .assistant, content: "回复")
    ])
    store.setAIChatRunning(true)
    XCTAssertEqual(changes, 3)

    store.setAIActionMessage("不属于聊天检查器")
    store.siteMaintenanceStore.setRefreshing(true)
    store.setImageActionMessage("图片处理")
    XCTAssertEqual(changes, 3)

    withExtendedLifetime(cancellable) {}
  }

  func testRemovesDuplicateChatValues() {
    let store = makeStore()
    let facade = WorkbenchAIChatFeatureFacade(store: store)
    var changes = 0
    let cancellable = facade.objectWillChange.sink { changes += 1 }

    store.setAIChatMessage("相同状态")
    store.setAIChatMessage("相同状态")
    XCTAssertEqual(changes, 1)

    withExtendedLifetime(cancellable) {}
  }

  func testIgnoresBodyOnlyDraftFlushButPublishesSelectionAndAIConfiguration() {
    let store = makeStore()
    let first = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "第一篇",
      slug: "first",
      bodyMarkdown: "原文"
    )
    let second = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "第二篇",
      slug: "second",
      bodyMarkdown: "另一篇原文"
    )
    store.setDrafts([first, second])
    store.selectDraft(first.id)
    let facade = WorkbenchAIChatFeatureFacade(store: store)
    var changes = 0
    let cancellable = facade.objectWillChange.sink { changes += 1 }

    var bodyOnlyUpdate = first
    bodyOnlyUpdate.bodyMarkdown = "仅正文更新"
    store.updateDraft(bodyOnlyUpdate)
    XCTAssertEqual(changes, 0)

    store.selectDraft(second.id)
    XCTAssertEqual(changes, 1)

    var updatedConnection = facade.activeChatConnectionProfile
    updatedConnection.config.model = "selection-and-config-model"
    XCTAssertTrue(store.updateAIConnectionProfile(updatedConnection))
    XCTAssertGreaterThan(changes, 1)

    withExtendedLifetime(cancellable) {}
  }

  func testWindowScopedMetadataProjectionIgnoresBodyButTracksMetadataAndLocalSelection() {
    let store = makeStore()
    let first = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "窗口 A",
      slug: "window-a",
      tags: ["初始"],
      bodyMarkdown: "原文"
    )
    let second = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "窗口 B",
      slug: "window-b",
      bodyMarkdown: "另一篇原文"
    )
    store.setDrafts([first, second])
    let facade = WorkbenchAIChatFeatureFacade(store: store, draftID: first.id)
    var changes = 0
    let cancellable = facade.objectWillChange.sink { changes += 1 }

    var bodyOnly = first
    bodyOnly.bodyMarkdown = "仅正文更新"
    store.updateDraft(bodyOnly)
    XCTAssertEqual(changes, 0)

    var metadata = bodyOnly
    metadata.tags = ["已更新"]
    let changesBeforeMetadataUpdate = changes
    store.updateDraft(metadata)
    XCTAssertGreaterThan(changes, changesBeforeMetadataUpdate)

    let changesBeforeLocalSelection = changes
    facade.setObservedDraftID(second.id)
    XCTAssertEqual(facade.observedDraftID, second.id)
    XCTAssertGreaterThan(changes, changesBeforeLocalSelection)

    let changesAfterLocalSelection = changes
    store.selectDraft(first.id)
    XCTAssertEqual(changes, changesAfterLocalSelection)

    withExtendedLifetime(cancellable) {}
  }

  func testPublishesQuickSwitchModelTokenAndConnectionProjection() throws {
    let store = makeStore()
    let facade = WorkbenchAIChatFeatureFacade(store: store)
    let draft = try XCTUnwrap(store.drafts.first)
    var changes = 0
    let cancellable = facade.objectWillChange.sink { changes += 1 }

    store.setAIChatCustomModel("projection-model")

    XCTAssertEqual(facade.chatModelGrade, .custom)
    XCTAssertEqual(facade.chatSelectedModel, "projection-model")
    XCTAssertEqual(
      facade.chatProviderConfig(for: draft),
      facade.activeChatConnectionProfile.config
    )
    XCTAssertGreaterThan(changes, 0)

    let beforeTokenChange = changes
    store.setAITokenAvailability(KeychainTokenAvailability(hasToken: true))
    XCTAssertTrue(facade.tokenAvailability.hasToken)
    XCTAssertGreaterThan(changes, beforeTokenChange)

    let beforeConnectionChange = changes
    var updatedConnection = facade.activeChatConnectionProfile
    updatedConnection.config.model = "connection-model"
    XCTAssertTrue(store.updateAIConnectionProfile(updatedConnection))

    XCTAssertEqual(
      facade.activeChatConnectionProfile.config.normalizedModel,
      "connection-model"
    )
    XCTAssertEqual(
      facade.chatProviderConfig(for: draft).normalizedModel,
      "connection-model"
    )
    XCTAssertGreaterThan(changes, beforeConnectionChange)

    store.ai.setChatModelGrade(.custom, for: draft)
    XCTAssertEqual(store.ai.chatModelGrade(for: draft), .custom)

    withExtendedLifetime(cancellable) {}
  }

  func testInactiveConnectionKeyChangesPublishWithoutChangingActiveSiteState() throws {
    let keychain = KeychainTokenStore.inMemoryAI()
    let store = makeStore(keychainTokenStore: keychain)
    let primary = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Site connection", preset: .openAICompatible))
    XCTAssertTrue(store.selectAIConnectionProfile(primary.id))
    XCTAssertTrue(store.ai.saveAPIKey("fixture-primary", connectionProfileID: primary.id))
    var secondary = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Conversation connection", preset: .deepSeek))
    let facade = WorkbenchAIChatFeatureFacade(store: store)
    let initialPrimary = facade.tokenAvailability
    let initialChatMessage = store.aiChatMessage
    XCTAssertTrue(initialPrimary.hasToken)
    XCTAssertFalse(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)

    var changes = 0
    let observation = facade.objectWillChange.sink { changes += 1 }
    defer { observation.cancel() }

    XCTAssertTrue(store.ai.saveAPIKey("fixture-secondary", connectionProfileID: secondary.id))
    XCTAssertGreaterThan(changes, 0)
    XCTAssertTrue(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)

    let beforeSwitch = changes
    store.ai.setCredentialStorageMode(.session, connectionProfileID: secondary.id)
    XCTAssertGreaterThan(changes, beforeSwitch)
    XCTAssertFalse(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)
    store.ai.setCredentialStorageMode(.keychain, connectionProfileID: secondary.id)
    XCTAssertTrue(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)

    let beforeDelete = changes
    store.ai.deleteAPIKey(connectionProfileID: secondary.id)
    XCTAssertGreaterThan(changes, beforeDelete)
    XCTAssertFalse(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)

    try keychain.saveAIToken("fixture-external", forConnectionProfileID: secondary.id)
    let beforeRefresh = changes
    store.ai.refreshKeyAvailability(forConnectionProfileID: secondary.id)
    XCTAssertGreaterThan(changes, beforeRefresh)
    XCTAssertTrue(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)

    secondary.config.baseURL = "https://replacement.example.invalid/v1"
    XCTAssertTrue(store.updateAIConnectionProfile(secondary))
    XCTAssertFalse(facade.keyAvailability(forConnectionProfileID: secondary.id).hasToken)
    XCTAssertEqual(facade.tokenAvailability, initialPrimary)
    XCTAssertEqual(store.aiChatMessage, initialChatMessage)
    XCTAssertEqual(store.activeAIConnectionProfile.id, primary.id)
  }

  func testOnlyTheOwningArticleCanUseALegacySiteKey() throws {
    let keychain = KeychainTokenStore.inMemoryAI()
    let store = makeStore(keychainTokenStore: keychain)
    let connection = try XCTUnwrap(
      store.createAIConnectionProfile(named: "Legacy", preset: .openAICompatible))
    XCTAssertTrue(store.selectAIConnectionProfile(connection.id))
    let owner = store.activeProfile
    var legacyOwner = owner
    legacyOwner.aiConnectionProfileID = nil
    try keychain.saveAIToken("fixture-legacy", for: legacyOwner)
    let otherSite = store.createProfile(named: "Different site")
    XCTAssertTrue(store.selectAIConnectionProfile(connection.id))
    let facade = WorkbenchAIChatFeatureFacade(store: store)
    let ownerDraft = ArticleDraft(siteProfileID: owner.id, title: "Owner", slug: "owner")
    let otherDraft = ArticleDraft(siteProfileID: otherSite.id, title: "Other", slug: "other")

    XCTAssertTrue(facade.keyAvailability(for: ownerDraft).hasToken)
    XCTAssertFalse(facade.keyAvailability(for: otherDraft).hasToken)
    XCTAssertFalse(facade.keyAvailability(forConnectionProfileID: connection.id).hasToken)
  }

  func testAIWorkspaceStoreDeduplicatesUnchangedWritesAndStreamingSessionUpdates() {
    let workspace = AIWorkspaceStore()
    var changeCount = 0
    let cancellable = workspace.anyPropertyChange.sink { changeCount += 1 }
    defer { cancellable.cancel() }

    workspace.aiChatSelectedModel = "gpt-4.1"
    XCTAssertEqual(changeCount, 1)
    workspace.aiChatSelectedModel = "gpt-4.1"
    XCTAssertEqual(changeCount, 1)

    let initialMessage = AIPublishingChatMessage(role: .assistant, content: "初稿")
    let initialState = AIPublishingChatSessionState(
      conversationTitle: "对话标题",
      messages: [initialMessage],
      contextMode: .site,
      knowledgePolicy: .automatic,
      modelGrade: .standard,
      reasoningLevel: .deep,
      selectedModel: "gpt-4.1",
      focusedParagraphID: "p-1"
    )
    workspace.applyChatSessionState(initialState, streaming: false)
    let afterInitial = changeCount
    workspace.applyChatSessionState(initialState, streaming: false)
    XCTAssertEqual(changeCount, afterInitial)

    var streamedState = initialState
    streamedState.messages = [AIPublishingChatMessage(role: .assistant, content: "初稿补充")]
    streamedState.selectedModel = "ignored-during-stream"
    workspace.applyChatSessionState(streamedState, streaming: true)
    XCTAssertEqual(changeCount, afterInitial + 1)
    XCTAssertEqual(workspace.aiChatMessages, streamedState.messages)
    XCTAssertEqual(workspace.aiChatSelectedModel, "gpt-4.1")

    workspace.aiChatMessage = "提示"
    workspace.aiChatMessageIsFailure = true
    let beforeReset = changeCount
    workspace.aiChatMessage = "提示"
    XCTAssertFalse(workspace.aiChatMessageIsFailure)
    XCTAssertEqual(changeCount, beforeReset + 1)
  }
}
