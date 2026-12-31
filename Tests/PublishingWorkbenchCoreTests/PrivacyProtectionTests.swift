import Foundation
import PublishingAICore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class PrivacyProtectionTests: XCTestCase {
  func testLegacySnapshotDecodesWithDefaultPrivacySettings() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Legacy", slug: "legacy")
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [draft],
        releaseRecords: [],
        privacySettings: PrivacyProtectionSettings(masksPrivateContent: false)
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "privacySettings")
    let json = try JSONSerialization.data(withJSONObject: object)

    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: json)

    XCTAssertTrue(snapshot.privacySettings.masksPrivateContent)
  }

  func testLegacyAutomaticLockSettingsAreIgnoredAfterFeatureRemoval() throws {
    let url = try temporaryPersistenceURL()
    let profile = SiteProfile.defaultProfile
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [ArticleDraft(siteProfileID: profile.id, title: "Private", slug: "private")],
        releaseRecords: [],
        privacySettings: PrivacyProtectionSettings(masksPrivateContent: true)
      ))
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    var privacySettings = try XCTUnwrap(object["privacySettings"] as? [String: Any])
    privacySettings["requiresUnlockOnLaunch"] = true
    privacySettings["locksWhenInactive"] = true
    privacySettings["inactivityLockDelayMinutes"] = 23
    object["privacySettings"] = privacySettings
    let legacyData = try JSONSerialization.data(withJSONObject: object)
    try legacyData.write(to: url, options: .atomic)

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())

    XCTAssertTrue(store.privacySettings.masksPrivateContent)
  }

  func testLegacyInactiveLockEventDecodesAsGenericManualMask() throws {
    let decoded = try JSONDecoder().decode(
      PrivacyProtectionEventKind.self,
      from: Data(#""lockedWhenInactive""#.utf8)
    )
    XCTAssertEqual(decoded, .manualLock)
    XCTAssertFalse(
      PrivacyProtectionEventKind.allCases.map(\.rawValue).contains("lockedWhenInactive"))
  }

  func testPrivacyEventsUseVisibilityIconsInsteadOfSecurityIcons() {
    XCTAssertEqual(PrivacyProtectionEventKind.lockedOnLaunch.systemImage, "eye.slash")
    XCTAssertEqual(PrivacyProtectionEventKind.manualLock.systemImage, "eye.slash.fill")
    XCTAssertEqual(PrivacyProtectionEventKind.unlocked.systemImage, "eye")
  }

  func testPrivacyProtectionEventsAreNotPersisted() async throws {
    let url = try temporaryPersistenceURL()
    let persistence = WorkbenchPersistence(fileURL: url)
    let profile = SiteProfile.defaultProfile
    _ = try persistence.save(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [ArticleDraft(siteProfileID: profile.id, title: "Private", slug: "private")],
        releaseRecords: [],
        privacyProtectionEvents: [PrivacyProtectionEvent(kind: .manualLock, message: "Legacy")]
      )
    )
    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    store.save()
    await store.waitForPendingSave()

    XCTAssertNil(store.lastSaveError)
    XCTAssertFalse(store.hasUnsavedChanges)
    let snapshot = try XCTUnwrap(try persistence.load())
    XCTAssertTrue(snapshot.privacyProtectionEvents.isEmpty)
  }

  func testLegacySnapshotDecodesWithEmptyPrivacyProtectionEvents() throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Legacy", slug: "legacy")
    let encoded = try JSONEncoder.workbench.encode(
      WorkbenchSnapshot(
        profiles: [profile],
        activeProfileID: profile.id,
        drafts: [draft],
        releaseRecords: [],
        privacyProtectionEvents: [
          PrivacyProtectionEvent(kind: .manualLock, message: "Manual")
        ]
      )
    )
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "privacyProtectionEvents")
    let json = try JSONSerialization.data(withJSONObject: object)

    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: json)

    XCTAssertTrue(snapshot.privacyProtectionEvents.isEmpty)
  }

  func testPrivacyProtectionStatusSummarizesEnabledProtections() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updatePrivacySettings(
      PrivacyProtectionSettings(
        masksPrivateContent: true
      )
    )

    let status = store.privacyProtectionStatus

    XCTAssertEqual(status.activeProtections, ["私密内容遮挡"])
    XCTAssertEqual(status.title, "私密内容遮挡已开启")
    XCTAssertTrue(status.detail.contains("不加密本地数据"))
    store.updatePrivacySettings(PrivacyProtectionSettings(masksPrivateContent: false))
    XCTAssertEqual(store.privacyProtectionStatus.title, "私密内容遮挡已关闭")
    XCTAssertTrue(store.privacyProtectionStatus.activeProtections.isEmpty)
  }

  func testPrivacyProtectionStatusChecklistSummarizesReviewableBehavior() throws {
    let status = PrivacyProtectionStatus.make(
      settings: PrivacyProtectionSettings(
        masksPrivateContent: true
      )
    )

    let markdown = status.checklistMarkdown

    XCTAssertTrue(markdown.contains("# 私密内容遮挡"))
    XCTAssertTrue(markdown.contains("- 当前状态：私密内容遮挡已开启"))
    XCTAssertTrue(markdown.contains("- 已启用的遮挡设置：私密内容遮挡"))
    XCTAssertTrue(markdown.contains("私密内容遮挡"))
    XCTAssertTrue(markdown.contains("标题仍可辨认"))
    XCTAssertTrue(markdown.contains("不暴露摘要、正文或路径"))
    XCTAssertTrue(markdown.contains("不得包含本地路径、Token、授权头或私密正文"))
  }

  func testPrivateContentDisplayMasksOnlyPrivateDraftsWhenEnabled() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    var settings = store.privacySettings
    settings.masksPrivateContent = true
    store.updatePrivacySettings(settings)

    let privateDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Secret Plan",
      slug: "secret",
      visibility: .private,
      summary: "Hidden details"
    )
    let publicDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Public Plan",
      slug: "public",
      summary: "Visible details"
    )

    let privateDisplay = store.privateContentDisplay(for: privateDraft)
    let publicDisplay = store.privateContentDisplay(for: publicDraft)

    XCTAssertTrue(privateDisplay.isMasked)
    XCTAssertEqual(privateDisplay.title, "Secret Plan")
    XCTAssertFalse(privateDisplay.summary.contains("Hidden"))
    XCTAssertFalse(publicDisplay.isMasked)
    XCTAssertEqual(publicDisplay.title, "Public Plan")
  }

  func testPrivacyProtectedDraftSearchMatchesTitleButNotHiddenPrivateMetadata() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updatePrivacySettings(
      PrivacyProtectionSettings(
        masksPrivateContent: true
      )
    )
    let privateDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Secret Migration Plan",
      slug: "secret-migration",
      tags: ["internal"],
      visibility: .private,
      summary: "Hidden token rotation notes"
    )

    XCTAssertTrue(
      store.matchesPrivacyProtectedDraftSearch(
        privateDraft,
        query: "Migration",
        profile: store.activeProfile
      )
    )
    XCTAssertFalse(
      store.matchesPrivacyProtectedDraftSearch(
        privateDraft,
        query: "secret-migration",
        profile: store.activeProfile
      )
    )
    XCTAssertTrue(
      store.matchesPrivacyProtectedDraftSearch(
        privateDraft,
        query: "私密",
        profile: store.activeProfile
      )
    )

    let protectedSearchDraft = store.privacyProtectedSearchDraft(for: privateDraft)
    let titleHits = DraftFullTextSearchService().search(
      query: "title:Migration is:private",
      drafts: [protectedSearchDraft]
    )
    let hiddenMetadataHits = DraftFullTextSearchService().search(
      query: "rotation",
      drafts: [protectedSearchDraft]
    )
    XCTAssertEqual(titleHits.first?.draftTitle, "Secret Migration Plan")
    XCTAssertTrue(hiddenMetadataHits.isEmpty)
  }

  func testPrivacyProtectedDraftSearchUsesRawMetadataWhenMaskingDisabled() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updatePrivacySettings(
      PrivacyProtectionSettings(
        masksPrivateContent: false
      )
    )
    let privateDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Secret Migration Plan",
      slug: "secret-migration",
      tags: ["internal"],
      visibility: .private,
      summary: "Hidden token rotation notes"
    )

    XCTAssertTrue(
      store.matchesPrivacyProtectedDraftSearch(
        privateDraft,
        query: "Migration",
        profile: store.activeProfile
      )
    )
    XCTAssertTrue(
      store.matchesPrivacyProtectedDraftSearch(
        privateDraft,
        query: "secret-migration",
        profile: store.activeProfile
      )
    )
  }

  func testContentHealthSummariesShowPrivateDraftTitleButMaskPathWhenEnabled() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updatePrivacySettings(
      PrivacyProtectionSettings(
        masksPrivateContent: true
      )
    )
    let privateDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Secret Launch Plan",
      slug: "secret-launch-plan",
      visibility: .private,
      summary: "Hidden launch notes",
      bodyMarkdown: "Private body"
    )
    store.setDrafts([privateDraft])

    let summary = try XCTUnwrap(store.contentHealthSummaries.first)

    XCTAssertEqual(summary.draftTitle, "Secret Launch Plan")
    XCTAssertEqual(summary.markdownPath, "内容已遮挡，打开文章或关闭私密遮挡后查看。")
    XCTAssertTrue(summary.draftTitle.contains("Secret"))
    XCTAssertFalse(summary.markdownPath.contains("secret-launch-plan"))
  }

  func testContentHealthSummariesUseRawPrivateDraftMetadataWhenMaskingDisabled() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    store.updatePrivacySettings(
      PrivacyProtectionSettings(
        masksPrivateContent: false
      )
    )
    let privateDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Secret Launch Plan",
      slug: "secret-launch-plan",
      visibility: .private,
      summary: "Hidden launch notes",
      bodyMarkdown: "Private body"
    )
    store.setDrafts([privateDraft])

    let summary = try XCTUnwrap(store.contentHealthSummaries.first)

    XCTAssertEqual(summary.draftTitle, "Secret Launch Plan")
    XCTAssertTrue(summary.markdownPath.contains("secret-launch-plan"))
  }

  private func temporaryPersistenceURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("PrivacyProtectionTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("workbench.json")
  }
}

@MainActor
final class WorkbenchChatHistoryPrivacyTests: XCTestCase {
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private let suite = "WorkbenchChatHistoryPrivacyTests." + UUID().uuidString
  private let remote = AIProviderConfig(
    preset: .custom, baseURL: "https://ai.example/v1", model: "test", requiresAPIKey: false)
  private let local = AIProviderConfig(
    preset: .local, baseURL: "http://127.0.0.1:11434/v1", model: "test", requiresAPIKey: false)
  private let transport = RecordingAIChatTransport(
    data: Data(
      #"{"choices":[{"message":{"role":"assistant","content":"Local answer"},"finish_reason":"stop"}]}"#
        .utf8),
    statusCode: 200,
    streamLines: [
      #"data: {"choices":[{"delta":{"content":"Local answer"},"finish_reason":"stop"}]}"#, "",
    ])

  override func tearDown() async throws {
    UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }

  private func makeStore() throws -> WorkbenchStore {
    var profile = SiteProfile.defaultProfile
    profile.aiProviderConfig = remote
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Visible", bodyMarkdown: "public text")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [])
    let consent = AIDataSharingConsentStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)), aiDataSharingConsentStore: consent)
    XCTAssertFalse(store.activeAIConnectionProfile.config.isLocalEndpoint)
    store.aiStore.grantAIDataSharingConsent(
      for: store.activeAIConnectionProfile.config, enablingRemoteAI: true)
    return store
  }

  private func messages(referencing id: UUID) -> [AIPublishingChatMessage] {
    [
      .init(
        role: .user, content: "Summarize",
        contextReferences: [
          .specifiedArticle(draftID: id, title: "Reference", characterCount: 10)
        ]),
      .init(role: .assistant, content: "Private quotation"),
      .init(role: .user, content: "Continue without references"),
    ]
  }

  func testLocalPrivateTurnCannotFollowAnInPlaceEndpointChangeToCloud() async throws {
    let store = try makeStore()
    var draft = try XCTUnwrap(store.drafts.first)
    draft.visibility = .private
    store.updateDraft(draft)
    var connection = AIConnectionProfile(name: "Local test", config: local)
    store.aiConnectionProfiles.append(connection)
    let ai = store.aiStore
    let chat = try XCTUnwrap(
      ai.startNewGeneralAIChatConversation(connectionProfileID: connection.id))
    let reply = await ai.sendGeneralAIChatMessage(
      "Summarize", conversationID: chat.id,
      contextReferences: [
        .specifiedArticle(draftID: draft.id, title: draft.title, characterCount: 11)
      ])
    XCTAssertEqual(reply?.content, "Local answer", store.aiChatMessage ?? "")
    let original = try XCTUnwrap(ai.activeGeneralAIChatConversation)
    XCTAssertTrue(original.requiresLocalModel)
    let request = await transport.capturedRequest()
    XCTAssertEqual(request?.url?.host, "127.0.0.1")
    connection.config = remote
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    let continued = await ai.sendGeneralAIChatMessage("Follow up", conversationID: chat.id)
    XCTAssertNil(continued)
    XCTAssertEqual(ai.activeGeneralAIChatConversation?.messages, original.messages)
    let count = await transport.capturedRequestCount()
    XCTAssertEqual(count, 1)
    await store.waitForPendingSave()
  }

  func testGeneralLocalHistorySurvivesPruningPersistenceAndPublicVisibility() async throws {
    let store = try makeStore()
    var draft = try XCTUnwrap(store.drafts.first)
    draft.visibility = .private
    store.updateDraft(draft)
    let cloud = store.activeAIConnectionProfile
    let localConnection = AIConnectionProfile(name: "Local test", config: local)
    store.aiConnectionProfiles.append(localConnection)
    let ai = store.aiStore
    let chat = AIConversation(
      scope: .general, connectionProfileID: localConnection.id,
      messages: messages(referencing: draft.id))
    ai.aiConversations = [chat]
    XCTAssertFalse(ai.setGeneralAIChatConnectionProfile(cloud.id, conversationID: chat.id))
    XCTAssertEqual(ai.aiConversations.first?.connectionProfileID, localConnection.id)
    XCTAssertEqual(ai.aiConversations.first?.requiresLocalModel, true)
    try ai.requireChatHistoryAccess(AIChatHistoryAccess(chat), config: local)
    let marked = try XCTUnwrap(ai.aiConversations.first)
    XCTAssertTrue(marked.requiresLocalModel)
    let saved = try JSONEncoder().encode(marked.prepared(maxMessages: 2))
    let restored = try JSONDecoder().decode(AIConversation.self, from: saved)
    XCTAssertTrue(restored.requiresLocalModel)
    XCTAssertTrue(restored.messages.allSatisfy { $0.contextReferences.isEmpty })
    XCTAssertTrue(restored.messages.contains { $0.content == "Private quotation" })
    draft.visibility = .public
    store.updateDraft(draft)
    ai.aiConversations = [restored]
    XCTAssertFalse(ai.setGeneralAIChatConnectionProfile(cloud.id, conversationID: chat.id))
    XCTAssertNotNil(ai.startNewGeneralAIChatConversation(connectionProfileID: cloud.id))
    await store.waitForPendingSave()
  }

  func testDeletedOldReferenceBlocksSendRetryAndTransportWithoutMutatingTranscript() async throws {
    let store = try makeStore()
    let ai = store.aiStore
    let chat = AIConversation(
      scope: .general, connectionProfileID: store.activeAIConnectionProfile.id,
      messages: messages(referencing: UUID()))
    ai.aiConversations = [chat]
    let send = await ai.sendGeneralAIChatMessage("New question", conversationID: chat.id)
    XCTAssertNil(send)
    XCTAssertEqual(
      store.aiChatMessage, PrivateRemoteAIError.localHistoryRequiresLocalModel.localizedDescription)
    ai.aiGeneralChatManualRetryState = AIGeneralChatManualRetryState(
      conversationID: chat.id, operationID: UUID(), requiresDuplicateChargeConfirmation: false)
    let retry = await ai.retryLastFailedGeneralAIChatReply(conversationID: chat.id)
    XCTAssertNil(retry)
    XCTAssertNotNil(ai.aiGeneralChatManualRetryState)
    do {
      _ = try await ai.authorizedGeneralAIChatAttempt(for: chat, transportConfig: remote)
      XCTFail("A missing historical reference must fail closed")
    } catch {
      XCTAssertEqual(error as? PrivateRemoteAIError, .localHistoryRequiresLocalModel)
    }
    XCTAssertEqual(ai.aiConversations.first?.messages, chat.messages)
    let count = await transport.capturedRequestCount()
    XCTAssertEqual(count, 0)
    await store.waitForPendingSave()
  }

  func testArticleBranchAndRegenerationRetainLocalProvenanceWithoutReferences() async throws {
    let store = try makeStore()
    let ai = store.aiStore
    var draft = try XCTUnwrap(store.drafts.first)
    draft.visibility = .private
    store.updateDraft(draft)
    let reply = AIPublishingChatMessage(role: .assistant, content: "Private quotation")
    let chat = AIConversation(
      draftID: draft.id, messages: [.init(role: .user, content: "Read this"), reply])
    ai.aiConversations = [chat]
    XCTAssertTrue(ai.selectAIChatConversation(chat.id))
    try ai.requireChatHistoryAccess(AIChatHistoryAccess(chat), config: local)
    draft.visibility = .public
    store.updateDraft(draft)
    let branch = try XCTUnwrap(ai.branchAIChatConversation(after: reply.id, draft: draft))
    XCTAssertTrue(branch.requiresLocalModel)
    let answer = await ai.sendAIChatMessage("Continue", draft: draft)
    XCTAssertNil(answer)
    let regenerated = await ai.regenerateLastAIChatReply(draft: draft)
    XCTAssertNil(regenerated)
    XCTAssertEqual(ai.activeAIChatConversation(for: draft.id)?.messages, branch.messages)
    let count = await transport.capturedRequestCount()
    XCTAssertEqual(count, 0)
    let fresh = try XCTUnwrap(ai.startNewAIChatConversation(draft: draft))
    XCTAssertFalse(ai.requiresLocalHistory(fresh))
    await store.waitForPendingSave()
  }

  func testFrozenReferenceRemainsProtectedAfterLiveMessageIsPruned() async throws {
    let store = try makeStore()
    var draft = try XCTUnwrap(store.drafts.first)
    let chat = AIConversation(
      scope: .general, connectionProfileID: store.activeAIConnectionProfile.id,
      messages: messages(referencing: draft.id))
    let history = AIChatHistoryAccess(chat)
    let ai = store.aiStore
    ai.aiConversations = [chat]
    XCTAssertNoThrow(try ai.requireChatHistoryAccess(history, config: remote))
    ai.aiConversations = [chat.prepared(maxMessages: 2)]
    draft.visibility = .private
    store.updateDraft(draft)
    XCTAssertThrowsError(try ai.requireChatHistoryAccess(history, config: remote)) {
      XCTAssertEqual($0 as? PrivateRemoteAIError, .localHistoryRequiresLocalModel)
    }
    await store.waitForPendingSave()
  }

  func testBrowserHistoryExcludesLocalChatsAndRechecksAfterMacApproval() async throws {
    let store = try makeStore()
    let draft = try XCTUnwrap(store.drafts.first)
    var source = ArticleDraft(siteProfileID: draft.siteProfileID, title: "Source")
    store.setDrafts([draft, source])
    var localChat = AIConversation(
      draftID: draft.id, messages: [.init(role: .assistant, content: "Local only")])
    localChat.requiresLocalModel = true
    let becomesPrivate = AIConversation(
      draftID: draft.id, messages: messages(referencing: source.id))
    let shareable = AIConversation(
      draftID: draft.id, messages: [.init(role: .user, content: "Public question")])
    store.aiStore.aiConversations = [localChat, becomesPrivate, shareable]
    let session = store.makeBrowserWorkbenchSession(
      authorizeSiteAction: { _, _ in
        source.visibility = .private
        store.updateDraft(source)
        return true
      })
    let result = try await session.handle(
      path: "/api/ai/history", payload: ["id": draft.id.uuidString, "confirmed": true])
    let items = try XCTUnwrap(result["items"] as? [[String: Any]])
    XCTAssertEqual(items.compactMap { $0["id"] as? String }, [shareable.id.uuidString])
    XCTAssertEqual(store.aiStore.aiChatConversations(for: draft.id).count, 3)
    await store.waitForPendingSave()
  }
}
