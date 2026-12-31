import Combine
import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchGeneralAIChatTests: XCTestCase {
  private var consentSuiteName: String!
  private var testConsentDefaults: UserDefaults!

  override func setUp() async throws {
    consentSuiteName = "WorkbenchGeneralAIChatTests.\(UUID().uuidString)"
    testConsentDefaults = UserDefaults(suiteName: consentSuiteName)
    // Production defaults to automatic remote authorization. Tests that need
    // fail-closed fault injection install an explicit provider below.
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil
  }

  override func tearDown() async throws {
    AIOutboundPayloadApprovalBroker.shared.cancelPendingRequest()
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil
    AIOutboundPayloadApprovalBroker.shared.testingConfirmationDateProvider = nil
    testConsentDefaults.removePersistentDomain(forName: consentSuiteName)
    testConsentDefaults = nil
    consentSuiteName = nil
  }

  func testRetiredConnectionPreservesHistoryButCannotBindNewGeneralChat() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: directory.appendingPathComponent("store.json")),
      safeMode: true,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults))
    let retired = AIConnectionProfile(
      name: "Historical connection", config: AIProviderConfig(preset: .codexAppServer))
    let current = store.activeAIConnectionProfile
    store.aiConnectionProfiles.append(retired)
    let message = AIPublishingChatMessage(role: .user, content: "Historical message")
    let existing = AIConversation(
      scope: .general, connectionProfileID: retired.id, messages: [message])
    store.aiStore.aiConversations = [existing]
    XCTAssertTrue(store.ai.selectGeneralChatConversation(existing.id))

    XCTAssertNil(store.ai.startNewGeneralChatConversation(connectionProfileID: retired.id))
    XCTAssertEqual(
      store.aiChatMessage, AIChatCompletionClientError.retiredAccountConnection.localizedDescription
    )
    XCTAssertEqual(store.ai.activeGeneralChatConversation, existing)
    XCTAssertTrue(store.ai.setGeneralChatConnectionProfile(current.id))
    XCTAssertFalse(store.ai.setGeneralChatConnectionProfile(retired.id))
    XCTAssertEqual(store.ai.activeGeneralChatConversation?.connectionProfileID, current.id)
    XCTAssertEqual(store.ai.activeGeneralChatConversation?.messages, [message])
    XCTAssertEqual(store.aiConnectionProfile(for: retired.id), retired)
  }

  func testConnectionProfileKeyAvailabilityIsScopedToDisplayedGeneralConnection() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralKeyAvailability-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let tokenStore = KeychainTokenStore(
      service: "PersonalSitePublisherMac.Tests.GeneralKeyAvailability.\(UUID().uuidString)",
      accountPrefix: "general-key-availability-tests",
      inMemory: true
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: tokenStore, repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let configured = try XCTUnwrap(
      store.createAIConnectionProfile(
        named: "已配置 Key",
        preset: .openAICompatible
      ))
    let missing = try XCTUnwrap(
      store.createAIConnectionProfile(
        named: "未配置 Key",
        preset: .openAICompatible
      ))
    try tokenStore.saveAIToken(
      "general-secret",
      forConnectionProfileID: configured.id
    )

    XCTAssertTrue(
      store.aiStore.aiKeyAvailability(
        forConnectionProfileID: configured.id
      ).hasToken
    )
    XCTAssertFalse(
      store.aiStore.aiKeyAvailability(
        forConnectionProfileID: missing.id
      ).hasToken
    )
  }

  func testGeneralRequestDoesNotReadCurrentDraftIntoEnvelopeOrKnowledgeQuery() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    let conversation = AIConversation(
      scope: .general,
      messages: [
        AIPublishingChatMessage(role: .user, content: "请解释 actor 隔离")
      ]
    )
    store.aiStore.aiConversations = [conversation]
    store.aiStore.activeAIConversationIDsByScope = ["general": conversation.id]

    let request = try await store.aiStore.generalAIChatRequest(for: conversation)

    XCTAssertFalse(request.context.includesImplicitArticleContext)
    XCTAssertTrue(request.context.explicitContextReferences.isEmpty)
    if let query = request.context.knowledgeContext?.query {
      XCTAssertEqual(query, "请解释 actor 隔离")
      XCTAssertFalse(query.contains(draft.title))
      XCTAssertFalse(query.contains(draft.bodyMarkdown))
    }
  }

  func testExpectedMissingGeneralConversationChangeFailsClosedBeforeTransport() async throws {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("GeneralConversationExpectation-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let expectedConversation = AIChatGeneralConversationExpectation(
      conversation: nil
    )
    let restoredConversation = AIConversation(
      scope: .general,
      connectionProfileID: store.activeAIConnectionProfile.id,
      messages: [
        AIPublishingChatMessage(role: .user, content: "旧对话内容")
      ]
    )
    store.aiStore.aiConversations = [restoredConversation]
    store.aiStore.activeAIConversationIDsByScope = [
      AIConversationScope.general.storageKey: restoredConversation.id
    ]

    let reply = await store.ai.sendGeneralChatMessage(
      "仍按无对话状态发送",
      conversationID: nil,
      connectionProfileID: store.activeAIConnectionProfile.id,
      expectedConversation: expectedConversation
    )

    XCTAssertNil(reply)
    XCTAssertEqual(
      store.aiChatMessage,
      "AI 对话上下文已变化，本次未发送，请重试。"
    )
    let capturedRequestCount = await transport.capturedRequestCount()
    XCTAssertEqual(capturedRequestCount, 0)
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: restoredConversation.id)?.messages,
      restoredConversation.messages
    )
  }

  func testGeneralKnowledgePolicyOffRoutesToGeneralConversationAndSkipsRetrieval() async throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralKnowledgePolicy-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: persistenceURL
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    XCTAssertTrue(
      store.aiStore.setGeneralAIChatKnowledgePolicy(
        .off,
        conversationID: conversation.id
      )
    )
    let updatedConversation = try XCTUnwrap(
      store.aiStore.generalAIChatConversation(withID: conversation.id)
    )
    let userMessage = AIPublishingChatMessage(
      role: .user,
      content: "不要自动查资料库",
      contextMode: .general
    )
    var requestConversation = updatedConversation
    requestConversation.messages = [userMessage]

    let request = try await store.aiStore.generalAIChatRequest(for: requestConversation)

    XCTAssertEqual(updatedConversation.knowledgePolicy, .off)
    XCTAssertNil(request.context.knowledgeContext)
    XCTAssertFalse(request.context.includesImplicitArticleContext)
  }

  func testGeneralRequestIncludesOnlyExplicitlyReferencedArticleContext() async throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralExplicitReference-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = "明确附加的文章标题"
    draft.bodyMarkdown = "明确附加的文章正文"
    store.updateDraft(draft)
    let reference = AIContextReference.currentArticle(
      draftID: draft.id,
      title: draft.title,
      characterCount: draft.bodyMarkdown.count
    )
    let conversation = AIConversation(
      scope: .general,
      messages: [
        AIPublishingChatMessage(
          role: .user,
          content: "只看我明确附加的文章",
          contextMode: .general,
          contextReferences: [reference]
        )
      ]
    )

    let request = try await store.aiStore.generalAIChatRequest(for: conversation)

    XCTAssertEqual(request.context.explicitContextReferences, [reference])
    XCTAssertTrue(request.context.explicitContextPrompt?.contains("明确附加的文章正文") == true)
    XCTAssertFalse(request.context.includesImplicitArticleContext)
  }

  func testPrivateArticleReferencesAreExcludedWithoutLocalConnection() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults))
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.visibility = .private
    store.updateDraft(draft)
    let references: [AIContextReference] = [
      .specifiedArticle(draftID: draft.id, title: draft.title, characterCount: 1),
      .currentArticle(draftID: draft.id, title: draft.title, characterCount: 1),
      .publishCheck(draftID: draft.id, issueCount: 0, characterCount: 0),
    ]
    XCTAssertTrue(store.aiStore.approvedGeneralAIChatContextReferences(references).isEmpty)
    XCTAssertTrue(store.aiStore.approvedAIChatContextReferences(references, for: draft).isEmpty)
    XCTAssertEqual(
      store.aiStore.approvedGeneralAIChatContextReferences(references, localEndpoint: true),
      references)
    let conversation = AIConversation(
      scope: .general,
      messages: [
        AIPublishingChatMessage(
          role: .user, content: "Question", contextMode: .general, contextReferences: references)
      ])
    let request = try await store.aiStore.generalAIChatRequest(for: conversation)
    XCTAssertNil(request.context.explicitContextPrompt)
    XCTAssertTrue(request.context.explicitContextReferences.isEmpty)
  }

  func testGeneralConversationCRUDKeepsConnectionBindingAndDoesNotCreateDrafts() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let initialDraftCount = store.drafts.count
    let connection = store.activeAIConnectionProfile

    let first = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation(
        connectionProfileID: connection.id
      )
    )
    let second = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation(
        connectionProfileID: connection.id
      )
    )

    XCTAssertEqual(store.drafts.count, initialDraftCount)
    XCTAssertEqual(first.scope, .general)
    XCTAssertEqual(second.connectionProfileID, connection.id)
    XCTAssertEqual(store.aiStore.generalAIChatConversations().count, 2)
    XCTAssertEqual(store.aiStore.activeGeneralAIChatConversationID, second.id)

    XCTAssertTrue(store.aiStore.selectGeneralAIChatConversation(first.id))
    XCTAssertTrue(store.aiStore.archiveAIChatConversation(first.id))
    XCTAssertEqual(store.aiStore.generalAIChatConversations().count, 1)
    XCTAssertTrue(store.aiStore.restoreAIChatConversation(first.id))
    XCTAssertTrue(store.aiStore.deleteAIChatConversation(first.id))
    XCTAssertEqual(store.aiStore.generalAIChatConversations().map(\.id), [second.id])
  }

  func testConnectionProfileDeletionIsBlockedWhileGeneralConversationUsesIt() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralProfileDelete-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let profile = try XCTUnwrap(
      store.createAIConnectionProfile(
        named: "通用会话专用档案",
        preset: .custom
      ))
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation(connectionProfileID: profile.id)
    )

    XCTAssertFalse(store.canDeleteAIConnectionProfile(profile.id))
    XCTAssertFalse(store.deleteAIConnectionProfile(profile.id))
    XCTAssertNotNil(store.aiConnectionProfile(for: profile.id))
    XCTAssertTrue(
      store.aiActionMessage?.contains("通用对话绑定") == true
        || store.aiActionMessage?.contains("通用对话") == true
    )
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.connectionProfileID,
      profile.id
    )
  }

  func testMissingGeneralConnectionBindingFailsClosedForSendAndPreservesMessageState() async throws
  {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent("WorkbenchGeneralMissingProfileSend-\(UUID().uuidString).json")
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    var missingBinding = conversation
    missingBinding.connectionProfileID = UUID()
    store.aiStore.aiConversations = [missingBinding]
    store.aiStore.activeAIConversationIDsByScope = ["general": conversation.id]

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "保留这条输入",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertTrue(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.messages.isEmpty == true
    )
    XCTAssertTrue(store.aiChatMessage?.contains("连接档案") == true)
    XCTAssertFalse(store.isAIChatRunning)
  }

  func testMissingGeneralConnectionBindingFailsClosedForRetryAndPreservesRetryState() async throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent("WorkbenchGeneralMissingProfileRetry-\(UUID().uuidString).json")
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    let userMessage = AIPublishingChatMessage(
      role: .user,
      content: "保留失败后的重试",
      contextMode: .general
    )
    var missingBinding = conversation
    missingBinding.connectionProfileID = UUID()
    missingBinding.messages = [userMessage]
    store.aiStore.aiConversations = [missingBinding]
    store.aiStore.activeAIConversationIDsByScope = ["general": conversation.id]
    let retryState = AIGeneralChatManualRetryState(
      conversationID: conversation.id,
      operationID: UUID(),
      requiresDuplicateChargeConfirmation: false
    )
    store.aiStore.aiGeneralChatManualRetryState = retryState

    let reply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertEqual(store.aiStore.aiGeneralChatManualRetryState, retryState)
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.messages,
      [userMessage]
    )
    XCTAssertTrue(store.aiChatMessage?.contains("连接档案") == true)
  }

  func testGeneralRetryRejectsStaleOperationID() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    let retryState = AIGeneralChatManualRetryState(
      conversationID: conversation.id,
      operationID: UUID(),
      requiresDuplicateChargeConfirmation: false
    )
    store.aiStore.aiGeneralChatManualRetryState = retryState

    let reply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      conversationID: conversation.id,
      operationID: UUID()
    )

    XCTAssertNil(reply)
    XCTAssertEqual(store.aiStore.aiGeneralChatManualRetryState, retryState)
    XCTAssertFalse(store.isAIChatRunning)
  }

  func testImageBudgetRejectsTwoAttachmentsBeforeTransportWithoutDroppingThem() async throws {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let config = capabilitySupportedConfig(
      AIProviderConfig(
        preset: .custom,
        baseURL: "https://api.openai.example/v1",
        model: "image-budget-model",
        requiresAPIKey: false
      ),
      capabilities: [.visionInput]
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralImageBudget-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: KeychainTokenStore(
        service: "PersonalSitePublisherMac.Tests.GeneralImageBudget.\(UUID().uuidString)",
        accountPrefix: "general-image-budget-tests",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
    let attachments = [
      AIChatImageAttachment(
        filename: "first.png",
        mimeType: "image/png",
        data: Data(repeating: 1, count: 4_100_000)
      ),
      AIChatImageAttachment(
        filename: "second.png",
        mimeType: "image/png",
        data: Data(repeating: 2, count: 4_100_000)
      ),
    ]

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "图片合计超限",
      conversationID: conversation.id,
      imageAttachments: attachments
    )

    XCTAssertNil(reply)
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.messages,
      []
    )
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
    XCTAssertTrue(store.aiChatMessage?.contains("8 MB") == true)
  }

  func testCancelledRemoteGeneralAuthorizationGatePerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    approvalBroker.testingDecisionProvider = { _ in .cancel }
    defer { approvalBroker.testingDecisionProvider = nil }
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-cancel-model",
      requiresAPIKey: false
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralPayloadCancel-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: KeychainTokenStore(
        service: "PSPMGeneralPayloadCancelTests.\(UUID().uuidString.prefix(8))",
        accountPrefix: "ai-test",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "这一轮不发送",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testExpiredRemoteGeneralAuthorizationPerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    approvalBroker.testingDecisionProvider = { _ in .confirm }
    approvalBroker.testingConfirmationDateProvider = { $0.expiresAt.addingTimeInterval(1) }
    defer { approvalBroker.testingConfirmationDateProvider = nil }
    let (store, transport, config, consentStore, persistenceURL) = makeRemoteGeneralPayloadStore(
      suffix: "Expired"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "过期不发送",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testDriftedRemoteGeneralAuthorizationPerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    let (store, transport, config, consentStore, persistenceURL) = makeRemoteGeneralPayloadStore(
      suffix: "Drifted"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
    approvalBroker.testingDecisionProvider = { _ in
      store.aiStore.aiConversations = store.aiStore.aiConversations.map { candidate in
        guard candidate.id == conversation.id else { return candidate }
        var changed = candidate
        changed.reasoningLevel = candidate.reasoningLevel == .quick ? .deep : .quick
        return changed
      }
      return .confirm
    }
    defer { approvalBroker.testingDecisionProvider = nil }

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "漂移不发送",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testExplicitArticleContextStillDetectsDriftWhileKnowledgeIsFrozen() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    let (store, transport, config, consentStore, persistenceURL) = makeRemoteGeneralPayloadStore(
      suffix: "ExplicitArticleDrift"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = "授权前文章"
    draft.bodyMarkdown = "授权前正文"
    store.updateDraft(draft)
    let reference = AIContextReference.currentArticle(
      draftID: draft.id,
      title: draft.title,
      characterCount: draft.bodyMarkdown.count
    )
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
    approvalBroker.testingDecisionProvider = { _ in
      guard var changedDraft = store.drafts.first(where: { $0.id == draft.id }) else {
        return .cancel
      }
      changedDraft.bodyMarkdown = "授权期间已修改的正文"
      store.updateDraft(changedDraft)
      return .confirm
    }
    defer { approvalBroker.testingDecisionProvider = nil }

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "检查显式文章上下文",
      conversationID: conversation.id,
      contextReferences: [reference]
    )

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func
    testGeneralConversationSendsWithoutDraftAndStreamsIntoScopedHistoryWithoutPerRequestPayloadPrompt()
    async throws
  {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"通用"}}]}"#,
        "",
        #"data: {"choices":[{"delta":{"content":"回复"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let config = capabilitySupportedConfig(
      AIProviderConfig(
        preset: .custom,
        baseURL: "https://api.openai.example/v1",
        model: "general-test-model",
        requiresAPIKey: false
      ),
      capabilities: [.streamingResponse]
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      keychainTokenStore: KeychainTokenStore(
        service: "PSPMGeneralChatTests.\(UUID().uuidString.prefix(8))",
        accountPrefix: "ai-test",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    store.setDrafts([])
    store.setSelectedDraftID(nil)
    XCTAssertNil(store.selectedDraftID)
    XCTAssertNil(store.ai.selectedChatDraft)
    let initialDraftCount = store.drafts.count

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "不依赖文章回答我。"
    )

    XCTAssertEqual(reply?.content, "通用回复")
    XCTAssertEqual(store.drafts.count, initialDraftCount)
    let conversation: AIConversation = try XCTUnwrap(
      store.aiStore.activeGeneralAIChatConversation
    )
    XCTAssertEqual(conversation.scope, .general)
    XCTAssertEqual(conversation.connectionProfileID, store.activeAIConnectionProfile.id)
    XCTAssertEqual(conversation.messages.map(\.content), ["不依赖文章回答我。", "通用回复"])
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
    XCTAssertEqual(AIOutboundPayloadApprovalBroker.shared.pendingRequestCountForTesting, 0)

    let requestValue = await transport.capturedRequest()
    let request = try XCTUnwrap(requestValue)
    let body = try XCTUnwrap(request.httpBody)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
    let serializedMessages = messages.compactMap { $0["content"] as? String }.joined(
      separator: "\n")
    XCTAssertTrue(serializedMessages.contains("不依赖文章回答我。"))
    XCTAssertFalse(serializedMessages.contains("当前 Mac 工作台上下文"))
  }

  func testLegacyGeneralAgentCannotCreateDraftAndOffersWritingEntry() async throws {
    let transport = SequencedGeneralAIChatTransport(responses: [
      functionResponse(
        name: "createDraft",
        arguments: ["value": "通用新建文章"]
      ),
      textResponse("已在本地新建空白文章。"),
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-agent-model",
      requiresAPIKey: false
    )
    let config = capabilitySupportedConfig(baseConfig, capabilities: [.toolCalling])
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralAgent-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: KeychainTokenStore(
        service: "WorkbenchGeneralAgent.\(UUID().uuidString.prefix(8))",
        accountPrefix: "general-agent",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in .confirm }
    defer { AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil }
    let originalDraftCount = store.drafts.count
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    XCTAssertTrue(
      store.aiStore.setGeneralAIChatKnowledgePolicy(
        .off,
        conversationID: conversation.id
      )
    )

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请直接新建一篇通用新建文章",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertEqual(store.drafts.count, originalDraftCount)
    XCTAssertTrue(store.automationRunRecords.isEmpty)
    XCTAssertTrue(store.aiChatMessage?.contains("新建文章") == true)
    let bodies = await transport.capturedBodies()
    XCTAssertTrue(bodies.isEmpty)
  }

  func testGeneralExplicitDraftCreationFailsClosedWhenConnectionToolsAreDisabled()
    async throws
  {
    let transport = SequencedGeneralAIChatTransport(responses: [
      functionResponse(name: "createDraft", arguments: ["value": "不应创建"])
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-tools-disabled",
      requiresAPIKey: false
    )
    let config = capabilityConfig(baseConfig, outcome: .supported)
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralToolsDisabled"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
    let initialDraftCount = store.drafts.count

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "可以帮我新建一篇不应创建的文章吗？",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertEqual(store.drafts.count, initialDraftCount)
    XCTAssertTrue(store.aiChatMessage?.contains("新建文章") == true)
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 0)
  }

  func testGeneralDraftCreationConsultationKeepsOrdinaryTextFallbackWhenToolsAreDisabled()
    async throws
  {
    let transport = SequencedGeneralAIChatTransport(responses: [
      textResponse("请先新建文章，再使用写作助手。")
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-tools-disabled-consultation",
      requiresAPIKey: false
    )
    let config = capabilityConfig(baseConfig, outcome: .supported)
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralToolsDisabledConsultation"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "可以实现我直接在 AI 对话中，说“帮我新建一篇 XXX 的文章”然后直接新建吗？",
      conversationID: conversation.id
    )

    XCTAssertEqual(reply?.content, "请先新建文章，再使用写作助手。")
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 1)
    XCTAssertNil(try jsonBody(try XCTUnwrap(bodies.first))["tools"])
  }

  func testArticleOutlineRequestsRemainTextOnlyWritingTasks() async throws {
    for prompt in ["帮我创建一篇文章的提纲", "create an article outline"] {
      let transport = SequencedGeneralAIChatTransport(responses: [textResponse("Outline")])
      let config = AIProviderConfig(
        preset: .custom, baseURL: "https://writing.example/v1", model: "writing",
        requiresAPIKey: false
      )
      let (store, consent, directory) = try makeGeneralToolingStore(
        transport: transport, config: config, prefix: "GeneralOutline"
      )
      defer {
        consent.revoke(for: config)
        try? FileManager.default.removeItem(at: directory)
      }
      let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
      let draftIDs = store.drafts.map(\.id)
      let reply = await store.aiStore.sendGeneralAIChatMessage(
        prompt, conversationID: conversation.id
      )
      XCTAssertEqual(reply?.content, "Outline")
      XCTAssertEqual(store.drafts.map(\.id), draftIDs)
      let bodies = await transport.capturedBodies()
      XCTAssertEqual(bodies.count, 1)
      XCTAssertNil(try jsonBody(try XCTUnwrap(bodies.first))["tools"])
    }
  }

  func testGeneralNewsArticleQuestionIsNotMisclassifiedAsDraftCreation() async throws {
    let transport = SequencedGeneralAIChatTransport(responses: [
      textResponse("Here is the summary.")
    ])
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-news-article",
      requiresAPIKey: false
    )
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralNewsArticle"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "Summarize a news article.",
      conversationID: conversation.id
    )

    XCTAssertEqual(reply?.content, "Here is the summary.")
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 1)
    XCTAssertNil(try jsonBody(try XCTUnwrap(bodies.first))["tools"])
  }

  func testGeneralExplicitDraftCreationFailsClosedWhenDraftPermissionIsMissing()
    async throws
  {
    let transport = SequencedGeneralAIChatTransport(responses: [
      functionResponse(name: "createDraft", arguments: ["value": "不应创建"])
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-draft-permission-disabled",
      requiresAPIKey: false
    )
    let config = capabilityConfig(baseConfig, outcome: .supported)
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralDraftPermissionDisabled"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请创建一篇权限不足的文章。",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertTrue(store.aiChatMessage?.contains("新建文章") == true)
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 0)
  }

  func testGeneralExplicitDraftCreationFailsClosedWhenToolCallingCapabilityIsUnknown()
    async throws
  {
    let transport = SequencedGeneralAIChatTransport(responses: [
      functionResponse(name: "createDraft", arguments: ["value": "不应创建"])
    ])
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-tools-unknown",
      requiresAPIKey: false
    )
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralToolsUnknown"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请新建一篇能力未知的文章。",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertTrue(store.aiChatMessage?.contains("新建文章") == true)
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 0)
  }

  func testGeneralExplicitDraftCreationFailsClosedWhenToolCallingCapabilityIsUnsupported()
    async throws
  {
    let transport = SequencedGeneralAIChatTransport(responses: [
      functionResponse(name: "createDraft", arguments: ["value": "不应创建"])
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-tools-unsupported",
      requiresAPIKey: false
    )
    let config = capabilityConfig(baseConfig, outcome: .unsupported)
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralToolsUnsupported"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请新增一篇当前模型不支持工具的文章。",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertTrue(store.aiChatMessage?.contains("新建文章") == true)
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 0)
  }

  func testLegacyGeneralAgentUsesAuthorizedKnowledgeWithoutTools() async throws {
    let transport = SequencedGeneralAIChatTransport(responses: [
      textResponse("已根据允许使用的资料回答。")
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-knowledge-agent-model",
      requiresAPIKey: false
    )
    let config = capabilitySupportedConfig(baseConfig, capabilities: [.toolCalling])
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let directory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkbenchGeneralKnowledgeAgent"
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let knowledgeLibrary = KnowledgeLibraryService(
      rootURL: directory.appendingPathComponent("knowledge", isDirectory: true)
    )
    _ = try await TestWorkbenchFactory.commitKnowledgeDocument(
      title: "允许的 Agent 资料",
      text: "Agent 资料边界：这段内容允许远程 AI 使用。",
      allowsRemoteAIUse: true,
      library: knowledgeLibrary
    )
    _ = try await TestWorkbenchFactory.commitKnowledgeDocument(
      title: "私有 Agent 资料",
      text: "Agent 资料边界：这段私有内容不能发送。",
      allowsRemoteAIUse: false,
      library: knowledgeLibrary
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      knowledgeLibraryService: knowledgeLibrary,
      keychainTokenStore: KeychainTokenStore(
        service: "WorkbenchGeneralKnowledgeAgent.\(UUID().uuidString.prefix(8))",
        accountPrefix: "general-knowledge-agent",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    await store.knowledge.reload()
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请搜索 Agent 资料边界后回答。",
      conversationID: conversation.id
    )

    XCTAssertEqual(reply?.content, "已根据允许使用的资料回答。")
    XCTAssertTrue(reply?.toolRuns.isEmpty == true)
    XCTAssertTrue(store.automationRunRecords.isEmpty)
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 1)
    let request = try jsonBody(try XCTUnwrap(bodies.first))
    XCTAssertNil(request["tools"])
    let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
    XCTAssertFalse(messages.contains { ($0["role"] as? String) == "tool" })
    let content = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
    XCTAssertFalse(content.contains("这段私有内容不能发送"))
  }

  func testGeneralExplicitKnowledgeRevocationDuringAuthorizationPerformsZeroTransport()
    async throws
  {
    let directory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkbenchGeneralExplicitKnowledgeRevocation"
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let knowledgeLibrary = KnowledgeLibraryService(
      rootURL: directory.appendingPathComponent("knowledge", isDirectory: true)
    )
    let documentID = try await TestWorkbenchFactory.commitKnowledgeDocument(
      title: "通用显式资料",
      text: "通用对话显式资料撤权后不应再发送任何请求。",
      allowsRemoteAIUse: true,
      library: knowledgeLibrary
    )
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let config = capabilitySupportedConfig(
      AIProviderConfig(
        preset: .custom,
        baseURL: "https://api.openai.example/v1",
        model: "general-explicit-revocation",
        requiresAPIKey: false
      ),
      capabilities: [.streamingResponse]
    )
    let consentStore = AIDataSharingConsentStore(
      defaults: testConsentDefaults,
      storageKey: "GeneralExplicitKnowledgeRevocation.\(UUID().uuidString)"
    )
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      knowledgeLibraryService: knowledgeLibrary,
      keychainTokenStore: KeychainTokenStore(
        service: "GeneralExplicitKnowledgeRevocation.\(UUID().uuidString)",
        accountPrefix: "general-explicit-revocation",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    await store.knowledge.reload()
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    XCTAssertTrue(
      store.aiStore.setGeneralAIChatKnowledgePolicy(
        .off,
        conversationID: conversation.id
      )
    )
    let reference = AIContextReference.knowledgeEntry(
      documentID: documentID,
      title: "通用显式资料",
      characterCount: 100
    )
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      try? knowledgeLibrary.setAllowsRemoteAIUse(false, documentID: documentID)
      return .confirm
    }
    defer { AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil }

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请只使用这份显式资料。",
      conversationID: conversation.id,
      contextReferences: [reference]
    )

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
    XCTAssertEqual(
      store.aiChatMessage,
      "资料权限或版本已变化，本次未发送，请重新生成。"
    )
  }

  func testGeneralConversationTextOnlyModeDoesNotDeclareAgentTools() async throws {
    let transport = SequencedGeneralAIChatTransport(responses: [
      textResponse("仅用文字回答。")
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-text-only-model",
      requiresAPIKey: false
    )
    let config = capabilitySupportedConfig(baseConfig, capabilities: [.toolCalling])
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let directory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkbenchGeneralTextOnly"
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      keychainTokenStore: KeychainTokenStore(
        service: "WorkbenchGeneralTextOnly.\(UUID().uuidString.prefix(8))",
        accountPrefix: "general-text-only",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "不要使用工具。",
      conversationID: conversation.id
    )

    XCTAssertEqual(reply?.content, "仅用文字回答。")
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 1)
    XCTAssertNil(try jsonBody(try XCTUnwrap(bodies.first))["tools"])
  }

  func testGeneralExplicitDraftCreationFailsClosedInTextOnlyConversation() async throws {
    let transport = SequencedGeneralAIChatTransport(responses: [
      functionResponse(name: "createDraft", arguments: ["value": "不应创建"])
    ])
    let baseConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-text-only-create",
      requiresAPIKey: false
    )
    let config = capabilityConfig(baseConfig, outcome: .supported)
    let (store, consentStore, directory) = try makeGeneralToolingStore(
      transport: transport,
      config: config,
      prefix: "WorkbenchGeneralTextOnlyCreate"
    )
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: directory)
    }
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    let reply = await store.aiStore.sendGeneralAIChatMessage(
      "请直接新建一篇仅文字模式的文章。",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    XCTAssertTrue(store.aiChatMessage?.contains("新建文章") == true)
    let bodies = await transport.capturedBodies()
    XCTAssertEqual(bodies.count, 0)
  }

  func testGeneralConversationCancellationKeepsUserMessageAndAllowsRetry() async throws {
    let responseData = Data(
      #"{"model":"general-test-model","choices":[{"message":{"role":"assistant","content":"迟到的通用回复"}}]}"#
        .utf8
    )
    let transport = DelayedAIChatTransport(
      data: responseData,
      statusCode: 200,
      delayNanoseconds: 80_000_000
    )
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-test-model",
      requiresAPIKey: false
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      keychainTokenStore: KeychainTokenStore(
        service: "PSPMGeneralCancelTests.\(UUID().uuidString.prefix(8))",
        accountPrefix: "ai-test",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)

    let ownerToken = UUID()
    let canceledSubmission = Task {
      await store.aiStore.sendGeneralAIChatMessage("请取消这次通用请求", ownerToken: ownerToken)
    }
    for _ in 0..<100 {
      if await transport.capturedRequestCount() > 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    store.aiStore.cancelAIChatReply(expectedOwnerToken: ownerToken)
    let canceledReply = await canceledSubmission.value

    XCTAssertNil(canceledReply)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages.map(\.content),
      ["请取消这次通用请求"]
    )
    XCTAssertEqual(store.aiChatMessage, "AI 回复已停止。")
    XCTAssertFalse(store.isAIChatRunning)

    let nextReply = await store.aiStore.sendGeneralAIChatMessage("请再次回答")

    XCTAssertEqual(nextReply?.content, "迟到的通用回复")
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
  }

  func testGeneralConversationManualRetryReusesConversationAfterTransientFailure() async throws {
    var authorizationDecisionCount = 0
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      authorizationDecisionCount += 1
      return .confirm
    }
    let transport = ScriptedAIChatStreamingTransport(
      attempts: [
        ScriptedAIChatStreamAttempt(statusCode: 503),
        ScriptedAIChatStreamAttempt(
          lines: [
            #"data: {"choices":[{"delta":{"content":"重试成功"},"finish_reason":"stop"}]}"#,
            "",
          ]
        ),
      ]
    )
    let config = capabilitySupportedConfig(
      AIProviderConfig(
        preset: .custom,
        baseURL: "https://api.openai.example/v1",
        model: "general-test-model",
        requiresAPIKey: false
      ),
      capabilities: [.streamingResponse]
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    defer { consentStore.revoke(for: config) }
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      keychainTokenStore: KeychainTokenStore(
        service: "PSPMGeneralRetryTests.\(UUID().uuidString.prefix(8))",
        accountPrefix: "ai-test",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(
          transport: transport,
          networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
            maximumAutomaticRetryCount: 0
          )
        )
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)

    let firstReply = await store.aiStore.sendGeneralAIChatMessage("第一次请求")

    XCTAssertNil(firstReply)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages.map(\.content), ["第一次请求"])
    XCTAssertNotNil(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertEqual(authorizationDecisionCount, 1)

    let retriedReply = await store.aiStore.retryLastFailedGeneralAIChatReply()

    XCTAssertEqual(retriedReply?.content, "重试成功")
    XCTAssertNil(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertEqual(authorizationDecisionCount, 2)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
  }

  func testGeneralConversationModelSelectionIsPersistedPerConversation() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralModelSelection-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())

    XCTAssertTrue(
      store.aiStore.setGeneralAIChatModelGrade(
        .highQuality,
        conversationID: conversation.id
      )
    )
    let updated = try XCTUnwrap(
      store.aiStore.generalAIChatConversations(includingArchived: true)
        .first(where: { $0.id == conversation.id })
    )
    XCTAssertEqual(updated.modelGrade, .highQuality)
    XCTAssertEqual(updated.scope, .general)
  }

  func testGeneralConversationReasoningLevelGetterAndSetterUseConversation() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralReasoning-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )

    XCTAssertEqual(store.aiStore.activeGeneralAIChatReasoningLevel, .deep)
    XCTAssertTrue(
      store.aiStore.setGeneralAIChatReasoningLevel(
        .standard,
        conversationID: conversation.id
      )
    )
    XCTAssertEqual(store.aiStore.activeGeneralAIChatReasoningLevel, .standard)
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.reasoningLevel,
      .standard
    )
  }

  func testGeneralConversationSettingsTargetExplicitConversationWhenAnotherIsActive() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralExplicitSettings-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let displayed = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    let active = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    XCTAssertEqual(store.aiStore.activeGeneralAIChatConversationID, active.id)

    XCTAssertTrue(
      store.aiStore.setGeneralAIChatReasoningLevel(
        .quick,
        conversationID: displayed.id
      )
    )
    XCTAssertTrue(
      store.aiStore.setGeneralAIChatKnowledgePolicy(
        .off,
        conversationID: displayed.id
      )
    )

    let updatedDisplayed = try XCTUnwrap(
      store.aiStore.generalAIChatConversation(withID: displayed.id)
    )
    let unchangedActive = try XCTUnwrap(
      store.aiStore.generalAIChatConversation(withID: active.id)
    )
    XCTAssertEqual(updatedDisplayed.reasoningLevel, .quick)
    XCTAssertEqual(updatedDisplayed.knowledgePolicy, .off)
    XCTAssertEqual(unchangedActive.reasoningLevel, .deep)
    XCTAssertEqual(unchangedActive.knowledgePolicy, .automatic)
  }

  func testGeneralConversationSettingsStayUnchangedWhileRequestIsRunning() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralRunningSettings-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let conversation = try XCTUnwrap(
      store.aiStore.startNewGeneralAIChatConversation()
    )
    let original = try XCTUnwrap(
      store.aiStore.generalAIChatConversation(withID: conversation.id)
    )
    let replacementProfile = try XCTUnwrap(
      store.createAIConnectionProfile(
        named: "运行中不应切换的档案",
        preset: .custom
      ))
    let operationID = try XCTUnwrap(
      store.aiStore.beginAIChatOperation(
        statusMessage: "测试运行中",
        clearsManualRetryState: false
      )
    )
    defer { store.aiStore.finishAIChatOperation(operationID) }

    XCTAssertFalse(
      store.aiStore.setGeneralAIChatConnectionProfile(
        replacementProfile.id,
        conversationID: conversation.id
      )
    )
    XCTAssertFalse(
      store.aiStore.setGeneralAIChatKnowledgePolicy(
        .off,
        conversationID: conversation.id
      )
    )
    XCTAssertFalse(
      store.aiStore.setGeneralAIChatReasoningLevel(
        .quick,
        conversationID: conversation.id
      )
    )

    let unchanged = try XCTUnwrap(
      store.aiStore.generalAIChatConversation(withID: conversation.id)
    )
    XCTAssertEqual(unchanged.connectionProfileID, original.connectionProfileID)
    XCTAssertEqual(unchanged.knowledgePolicy, original.knowledgePolicy)
    XCTAssertEqual(unchanged.reasoningLevel, original.reasoningLevel)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatReasoningLevel,
      original.reasoningLevel
    )
  }

  func testGeneralPartialRetrySecondFailureRestoresOriginalPartialAndUpdatesRetryOperation()
    async throws
  {
    let (store, transport, persistenceURL) = makeGeneralManualRetryStore(
      secondAttempt:
        ScriptedAIChatStreamAttempt(
          lines: [#"data: {"choices":[{"delta":{"content":"第二次部分"}}]}"#, ""],
          terminalError: .connectionLost
        )
    )
    defer { try? FileManager.default.removeItem(at: persistenceURL) }

    let firstReply = await store.aiStore.sendGeneralAIChatMessage("请保留部分回复")
    XCTAssertEqual(firstReply?.content, "第一次部分")
    let originalConversation = try XCTUnwrap(store.aiStore.activeGeneralAIChatConversation)
    let originalRetryState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertTrue(originalRetryState.requiresDuplicateChargeConfirmation)

    let secondReply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      confirmingPossibleDuplicateCharge: true
    )

    XCTAssertEqual(secondReply?.content, "第二次部分")
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages, originalConversation.messages)
    let updatedRetryState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertEqual(updatedRetryState.conversationID, originalRetryState.conversationID)
    XCTAssertNotEqual(updatedRetryState.operationID, originalRetryState.operationID)
    XCTAssertTrue(updatedRetryState.requiresDuplicateChargeConfirmation)
    XCTAssertTrue(store.aiChatMessage?.contains("失败") == true)

    let staleReply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      confirmingPossibleDuplicateCharge: true, conversationID: originalConversation.id,
      operationID: originalRetryState.operationID
    )
    XCTAssertNil(staleReply)
    XCTAssertEqual(store.aiStore.aiGeneralChatManualRetryState, updatedRetryState)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
  }

  func testGeneralManualRetryRateLimitPreservesPartialAndBlocksFurtherTransport() async throws {
    let (store, transport, persistenceURL) = makeGeneralManualRetryStore(
      secondAttempt:
        ScriptedAIChatStreamAttempt(statusCode: 429, headerFields: ["Retry-After": "60"])
    )
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    _ = await store.aiStore.sendGeneralAIChatMessage("请保留部分回复")
    let originalConversation = try XCTUnwrap(store.aiStore.activeGeneralAIChatConversation)
    let originalRetryState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertNil(originalRetryState.retryAfter)

    let beforeRetry = Date()
    let secondReply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      confirmingPossibleDuplicateCharge: true
    )

    XCTAssertNil(secondReply)
    XCTAssertTrue(store.aiChatMessage?.contains("HTTP 429") == true)
    let updatedState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    let retryAfter = try XCTUnwrap(updatedState.retryAfter)
    XCTAssertGreaterThanOrEqual(retryAfter, beforeRetry.addingTimeInterval(60))
    XCTAssertLessThanOrEqual(retryAfter, Date().addingTimeInterval(60))
    XCTAssertTrue(updatedState.requiresDuplicateChargeConfirmation)
    XCTAssertNotEqual(updatedState.operationID, originalRetryState.operationID)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages, originalConversation.messages)

    let earlyReply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      confirmingPossibleDuplicateCharge: true, conversationID: updatedState.conversationID,
      operationID: updatedState.operationID
    )

    XCTAssertNil(earlyReply)
    XCTAssertTrue(store.aiChatMessage?.contains("服务器要求稍后重试") == true)
    XCTAssertEqual(store.aiStore.aiGeneralChatManualRetryState, updatedState)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
  }

  func testGeneralManualRetryAcceptedEmptyFailureRequiresFreshDuplicateChargeConfirmation()
    async throws
  {
    let (store, transport, persistenceURL) = makeGeneralManualRetryStore(
      firstAttempt: ScriptedAIChatStreamAttempt(statusCode: 503),
      secondAttempt: ScriptedAIChatStreamAttempt(terminalError: .connectionLost)
    )
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    _ = await store.aiStore.sendGeneralAIChatMessage("开始请求")
    let originalRetryState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertFalse(originalRetryState.requiresDuplicateChargeConfirmation)

    let acceptedReply = await store.aiStore.retryLastFailedGeneralAIChatReply()

    XCTAssertNil(acceptedReply)
    let updatedState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertEqual(updatedState.conversationID, originalRetryState.conversationID)
    XCTAssertNotEqual(updatedState.operationID, originalRetryState.operationID)
    XCTAssertTrue(updatedState.requiresDuplicateChargeConfirmation)
    XCTAssertEqual(store.aiStore.activeGeneralAIChatConversation?.messages.map(\.content), ["开始请求"])

    let unconfirmedReply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      conversationID: updatedState.conversationID, operationID: updatedState.operationID
    )

    XCTAssertNil(unconfirmedReply)
    XCTAssertTrue(store.aiChatMessage?.contains("费用") == true)
    XCTAssertEqual(store.aiStore.aiGeneralChatManualRetryState, updatedState)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
  }

  func testGeneralManualRetryNonRetryableFailurePreservesPartialAndClearsRetry() async throws {
    let (store, transport, persistenceURL) = makeGeneralManualRetryStore(
      secondAttempt: ScriptedAIChatStreamAttempt(statusCode: 401)
    )
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    _ = await store.aiStore.sendGeneralAIChatMessage("请保留部分回复")
    let originalConversation = try XCTUnwrap(store.aiStore.activeGeneralAIChatConversation)
    XCTAssertNotNil(store.aiStore.aiGeneralChatManualRetryState)

    let secondReply = await store.aiStore.retryLastFailedGeneralAIChatReply(
      confirmingPossibleDuplicateCharge: true
    )

    XCTAssertNil(secondReply)
    XCTAssertTrue(store.aiChatMessage?.contains("HTTP 401") == true)
    XCTAssertNil(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages, originalConversation.messages)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
  }

  func testGeneralManualRetryOwnerCancellationRestoresPartialAndPreviousRetry() async throws {
    let (store, transport, persistenceURL) = makeGeneralManualRetryStore(
      secondAttempt: ScriptedAIChatStreamAttempt()
    )
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    _ = await store.aiStore.sendGeneralAIChatMessage("请保留部分回复")
    let originalConversation = try XCTUnwrap(store.aiStore.activeGeneralAIChatConversation)
    let originalRetryState = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    let gate = AIChatRequestBoundaryGate()
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      _ = try? await gate.suspend()
      return .confirm
    }
    let ownerToken = UUID()
    let retry = Task {
      await store.aiStore.retryLastFailedGeneralAIChatReply(
        confirmingPossibleDuplicateCharge: true, ownerToken: ownerToken
      )
    }
    defer { retry.cancel() }
    try await gate.waitUntilEntered()
    store.aiStore.cancelAIChatReply(expectedOwnerToken: UUID())
    XCTAssertFalse(store.aiStore.aiChatCancellationRequested())
    store.aiStore.cancelAIChatReply(expectedOwnerToken: ownerToken)
    let reply = await retry.value

    XCTAssertNil(reply)
    XCTAssertFalse(store.isAIChatRunning)
    XCTAssertEqual(store.aiChatMessage, "AI 回复已停止。")
    XCTAssertEqual(store.aiStore.aiGeneralChatManualRetryState, originalRetryState)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages, originalConversation.messages)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
  }

  func testGeneralManualRetryPersistsOriginalUntilReplacementCompletes() async throws {
    let transport = ControlledGeneralChatRetryTransport()
    let (store, persistenceURL) = makeGeneralRetryStore(transport: transport)
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    _ = await store.aiStore.sendGeneralAIChatMessage("保留真实的历史记录")
    let original = try XCTUnwrap(store.aiStore.activeGeneralAIChatConversation)
    XCTAssertEqual(original.messages.map(\.content), ["保留真实的历史记录", "第一次部分"])
    let previewPublished = expectation(description: "Retry body is visible")
    let observation = store.aiStore.$generalChatRetryPreview
      .compactMap { $0?.message.content }
      .filter { $0 == "替代回复" }
      .prefix(1)
      .sink { _ in previewPublished.fulfill() }
    defer { observation.cancel() }

    let retry = Task {
      await store.aiStore.retryLastFailedGeneralAIChatReply(confirmingPossibleDuplicateCharge: true)
    }
    defer { retry.cancel() }
    try await transport.gate.waitUntilEntered()
    XCTAssertEqual(store.aiStore.activeGeneralAIChatConversation?.messages, original.messages)
    let request = await transport.retryRequest
    let body = try XCTUnwrap(request?.httpBody)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try XCTUnwrap(payload["messages"] as? [[String: Any]])
    XCTAssertFalse(messages.contains { $0["role"] as? String == "assistant" })
    XCTAssertTrue(messages.contains { $0["role"] as? String == "user" })

    await transport.gate.release()
    await fulfillment(of: [previewPublished], timeout: 3)
    XCTAssertEqual(
      store.aiStore.activeGeneralAIChatConversation?.messages.map(\.content),
      ["保留真实的历史记录", "替代回复"])
    XCTAssertEqual(
      store.aiConversations.first { $0.id == original.id }?.messages, original.messages)
    store.save()
    await store.waitForPendingSave()
    let autosaved = try persistence.loadPrimarySnapshot()
    XCTAssertEqual(
      autosaved.aiConversations.first { $0.id == original.id }?.messages.map(\.content),
      original.messages.map(\.content))
    let termination = await store.prepareForSafeTermination()
    XCTAssertEqual(termination, .saved)
    XCTAssertTrue(store.validatePreparedSafeTermination())
    let beforeReplacement = try persistence.loadPrimarySnapshot()
    let savedOriginal = try XCTUnwrap(
      beforeReplacement.aiConversations.first { $0.id == original.id })
    XCTAssertEqual(savedOriginal.messages.map(\.id), original.messages.map(\.id))
    XCTAssertEqual(savedOriginal.messages.map(\.content), original.messages.map(\.content))

    await transport.finishRetry()
    let completedReply = await retry.value
    let replacement = try XCTUnwrap(completedReply)
    XCTAssertEqual(replacement.content, "替代回复")
    XCTAssertNil(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertNil(store.aiStore.generalChatRetryPreview)
    await store.waitForPendingSave()
    let afterReplacement = try persistence.loadPrimarySnapshot()
    let savedReplacement = try XCTUnwrap(
      afterReplacement.aiConversations.first { $0.id == original.id })
    XCTAssertEqual(savedReplacement.messages.map(\.id), [original.messages[0].id, replacement.id])
    XCTAssertEqual(savedReplacement.messages.map(\.content), ["保留真实的历史记录", "替代回复"])
  }

  func testGeneralManualRetryCancellationAfterPreviewPreservesHistoryAndRequiresConfirmation()
    async throws
  {
    let transport = ControlledGeneralChatRetryTransport(firstStatusCode: 503)
    let (store, persistenceURL) = makeGeneralRetryStore(transport: transport)
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    _ = await store.aiStore.sendGeneralAIChatMessage("再次尝试")
    let original = try XCTUnwrap(store.aiStore.activeGeneralAIChatConversation)
    let originalRetry = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertFalse(originalRetry.requiresDuplicateChargeConfirmation)
    let previewPublished = expectation(description: "Retry body is visible")
    let observation = store.aiStore.$generalChatRetryPreview
      .compactMap { $0?.message.content }
      .filter { $0 == "替代回复" }
      .prefix(1)
      .sink { _ in previewPublished.fulfill() }
    defer { observation.cancel() }

    let ownerToken = UUID()
    let task = Task {
      await store.aiStore.retryLastFailedGeneralAIChatReply(ownerToken: ownerToken)
    }
    defer { task.cancel() }
    try await transport.gate.waitUntilEntered()
    await transport.gate.release()
    await fulfillment(of: [previewPublished], timeout: 3)
    store.aiStore.cancelAIChatReply(expectedOwnerToken: ownerToken)
    let cancelledReply = await task.value
    await transport.finishRetry()

    XCTAssertEqual(cancelledReply?.content, "替代回复")
    XCTAssertEqual(store.aiStore.activeGeneralAIChatConversation?.messages, original.messages)
    XCTAssertNil(store.aiStore.generalChatRetryPreview)
    let nextRetry = try XCTUnwrap(store.aiStore.aiGeneralChatManualRetryState)
    XCTAssertEqual(nextRetry.conversationID, original.id)
    XCTAssertNotEqual(nextRetry.operationID, originalRetry.operationID)
    XCTAssertTrue(nextRetry.requiresDuplicateChargeConfirmation)
  }

  private func makeGeneralManualRetryStore(
    firstAttempt: ScriptedAIChatStreamAttempt = ScriptedAIChatStreamAttempt(
      lines: [#"data: {"choices":[{"delta":{"content":"第一次部分"}}]}"#, ""],
      terminalError: .connectionLost
    ),
    secondAttempt: ScriptedAIChatStreamAttempt
  ) -> (WorkbenchStore, ScriptedAIChatStreamingTransport, URL) {
    let transport = ScriptedAIChatStreamingTransport(attempts: [firstAttempt, secondAttempt])
    let (store, persistenceURL) = makeGeneralRetryStore(transport: transport)
    return (store, transport, persistenceURL)
  }

  private func makeGeneralRetryStore(
    transport: any AIChatStreamingTransport
  ) -> (WorkbenchStore, URL) {
    let client = AIChatCompletionClient(
      transport: transport,
      networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
        maximumAutomaticRetryCount: 0,
        partialTextRecovery: .disabled
      )
    )
    let config = capabilitySupportedConfig(
      AIProviderConfig(
        preset: .custom,
        baseURL: "https://api.openai.example/v1",
        model: "general-manual-retry-model",
        requiresAPIKey: false
      ),
      capabilities: [.streamingResponse]
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralManualRetry-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    return (store, persistenceURL)
  }

  private func functionResponse(
    name: String,
    arguments: [String: Any]
  ) -> Data {
    do {
      let argumentsData = try JSONSerialization.data(
        withJSONObject: arguments,
        options: [.sortedKeys]
      )
      let argumentsString = String(decoding: argumentsData, as: UTF8.self)
      return try JSONSerialization.data(withJSONObject: [
        "model": "general-agent-model",
        "choices": [
          [
            "message": [
              "role": "assistant",
              "content": "",
              "tool_calls": [
                [
                  "id": "call-\(name)",
                  "type": "function",
                  "function": ["name": name, "arguments": argumentsString],
                ]
              ],
            ],
            "finish_reason": "tool_calls",
          ]
        ],
      ])
    } catch {
      XCTFail("Failed to serialize general-agent function fixture: \(error)")
      return Data()
    }
  }

  private func textResponse(_ content: String) -> Data {
    do {
      return try JSONSerialization.data(withJSONObject: [
        "model": "general-agent-model",
        "choices": [
          [
            "message": ["role": "assistant", "content": content],
            "finish_reason": "stop",
          ]
        ],
      ])
    } catch {
      XCTFail("Failed to serialize general-agent text fixture: \(error)")
      return Data()
    }
  }

  private func jsonBody(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private func makeRemoteGeneralPayloadStore(
    suffix: String
  ) -> (
    store: WorkbenchStore,
    transport: RecordingAIChatTransport,
    config: AIProviderConfig,
    consentStore: AIDataSharingConsentStore,
    persistenceURL: URL
  ) {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let config = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "general-payload-\(suffix.lowercased())",
      requiresAPIKey: false
    )
    let consentStore = AIDataSharingConsentStore(defaults: testConsentDefaults)
    consentStore.grant(for: config)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkbenchGeneralPayload\(suffix)-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: KeychainTokenStore(
        service: "PSPMGeneralPayload\(suffix)Tests.\(UUID().uuidString.prefix(8))",
        accountPrefix: "ai-test",
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    return (store, transport, config, consentStore, persistenceURL)
  }

  private func configureActiveAIConnection(
    in store: WorkbenchStore,
    config: AIProviderConfig
  ) {
    var identityConfig = config
    identityConfig.capabilityProbeEvidence = nil
    var connection = store.activeAIConnectionProfile
    connection.config = identityConfig
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    connection = store.activeAIConnectionProfile
    connection.config = config
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
  }

  private func capabilitySupportedConfig(
    _ base: AIProviderConfig,
    capabilities: Set<AIProviderCapabilityProbeKind>
  ) -> AIProviderConfig {
    capabilityConfig(base, capabilities: capabilities, outcome: .supported)
  }

  private func capabilityConfig(
    _ base: AIProviderConfig,
    outcome: AIProviderCapabilityProbeOutcome
  ) -> AIProviderConfig {
    capabilityConfig(base, capabilities: [.toolCalling], outcome: outcome)
  }

  private func capabilityConfig(
    _ base: AIProviderConfig,
    capabilities: Set<AIProviderCapabilityProbeKind>,
    outcome: AIProviderCapabilityProbeOutcome
  ) -> AIProviderConfig {
    var config = base
    let now = Date()
    let key = AIProviderCapabilityCacheKey(config: config)
    var evidence = config.capabilityProbeEvidence ?? [:]
    for capability in capabilities {
      evidence[capability] = AIProviderCapabilityProbeEvidence(
        key: key,
        capability: capability,
        outcome: outcome,
        observedAt: now,
        expiresAt: now.addingTimeInterval(60)
      )
    }
    config.capabilityProbeEvidence = evidence
    return config
  }

  private func makeGeneralToolingStore(
    transport: SequencedGeneralAIChatTransport,
    config: AIProviderConfig,
    prefix: String
  ) throws -> (
    store: WorkbenchStore,
    consentStore: AIDataSharingConsentStore,
    directory: URL
  ) {
    let consentStore = AIDataSharingConsentStore(
      defaults: testConsentDefaults,
      storageKey: "\(prefix).\(UUID().uuidString)"
    )
    consentStore.grant(for: config)
    let directory = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: prefix)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      keychainTokenStore: KeychainTokenStore(
        service: "\(prefix).\(UUID().uuidString)",
        accountPrefix: prefix,
        inMemory: true
      ), repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    configureActiveAIConnection(in: store, config: config)
    return (store, consentStore, directory)
  }
}

private actor SequencedGeneralAIChatTransport: AIChatTransport {
  private let responses: [Data]
  private var requests: [URLRequest] = []

  init(responses: [Data]) {
    self.responses = responses
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let index = requests.count
    requests.append(request)
    let responseData = responses[min(index, max(0, responses.count - 1))]
    let response = HTTPURLResponse(
      url: request.url!,
      statusCode: 200,
      httpVersion: nil,
      headerFields: nil
    )!
    return (responseData, response)
  }

  func capturedBodies() -> [Data] {
    requests.compactMap(\.httpBody)
  }
}

private actor ControlledGeneralChatRetryTransport: AIChatStreamingTransport {
  let gate = AIChatRequestBoundaryGate()
  private(set) var retryRequest: URLRequest?
  private var retryResponse: AsyncThrowingStream<String, Error>.Continuation?
  private let firstStatusCode: Int
  private var requestCount = 0

  init(firstStatusCode: Int = 200) {
    self.firstStatusCode = firstStatusCode
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    throw ControlledAIChatStreamingTransport.WaitError.dataRequestUnsupported
  }

  func lines(for request: URLRequest) async throws -> (
    AsyncThrowingStream<String, Error>, URLResponse
  ) {
    requestCount += 1
    let response = HTTPURLResponse(
      url: try XCTUnwrap(request.url), statusCode: requestCount == 1 ? firstStatusCode : 200,
      httpVersion: nil, headerFields: nil
    )!
    let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
    if requestCount == 1 {
      if firstStatusCode == 200 {
        continuation.yield(#"data: {"choices":[{"delta":{"content":"第一次部分"}}]}"#)
        continuation.yield("")
        continuation.finish(throwing: ScriptedAIChatTransportError.connectionLost)
      } else {
        continuation.finish()
      }
    } else {
      retryRequest = request
      try await gate.suspend()
      retryResponse = continuation
      continuation.yield(#"data: {"choices":[{"delta":{"content":"替代回复"}}]}"#)
      continuation.yield("")
    }
    return (stream, response)
  }

  func finishRetry() {
    retryResponse?.yield(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
    retryResponse?.yield("")
    retryResponse?.finish()
    retryResponse = nil
  }
}
