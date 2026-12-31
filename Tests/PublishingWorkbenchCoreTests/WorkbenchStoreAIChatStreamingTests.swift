import Combine
import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class WorkbenchStoreAIChatStreamingTests: XCTestCase {
  private var consentSuiteName: String!
  private var testConsentDefaults: UserDefaults!

  override func setUp() async throws {
    consentSuiteName = "WorkbenchStoreAIChatStreamingTests.\(UUID().uuidString)"
    testConsentDefaults = UserDefaults(suiteName: consentSuiteName)
    // Production defaults to automatic remote authorization. Tests that need
    // fail-closed fault injection install an explicit provider below.
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil
    AIDataSharingConsentStore(defaults: testConsentDefaults).grant(for: remoteAIConfig)
  }

  override func tearDown() async throws {
    AIOutboundPayloadApprovalBroker.shared.cancelPendingRequest()
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil
    AIOutboundPayloadApprovalBroker.shared.testingConfirmationDateProvider = nil
    AIDataSharingConsentStore(defaults: testConsentDefaults).revoke(for: remoteAIConfig)
    testConsentDefaults.removePersistentDomain(forName: consentSuiteName)
    testConsentDefaults = nil
    consentSuiteName = nil
  }

  private var remoteAIConfig: AIProviderConfig {
    AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
  }

  func testNonStreamingArticleAndGeneralRevocationBeforeTransportDispatch() async throws {
    for general in [false, true] {
      for mutation in [
        "remote-off", "revoke", "revoke-regrant", "direct-consent", "delete-key", "rotate-key",
        "connection", "storage",
      ] {
        try await exerciseNonStreamingRevocation(
          general: general, mutation: mutation, waitingForResponse: false
        )
      }
    }
    try await exerciseNonStreamingRevocation(
      general: false, mutation: "site-connection", waitingForResponse: false
    )
    try await exerciseNonStreamingRevocation(
      general: true, mutation: "site-connection", waitingForResponse: false
    )
  }

  func testArticleAndGeneralAcceptedEmptyReplyRequiresConfirmationBeforeRetry() async throws {
    let acceptedEvents: [[String]] = [
      [],
      [#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#, ""],
      [#"data: {"choices":[{"delta":{"reasoning_content":"hidden"}}]}"#, ""],
      [
        #"data: {"choices":[{"delta":{"content":" "}}]}"#,
        "",
        #"data: {"choices":[{"delta":{"content":"\n\n"}}]}"#,
        "",
      ],
    ]
    for general in [false, true] {
      for events in acceptedEvents {
        var decisionCount = 0
        AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
          decisionCount += 1
          return .confirm
        }
        let transport = ScriptedAIChatStreamingTransport(attempts: [
          ScriptedAIChatStreamAttempt(lines: events, terminalError: .connectionLost),
          ScriptedAIChatStreamAttempt(lines: [
            #"data: {"choices":[{"delta":{"content":"confirmed reply"},"finish_reason":"stop"}]}"#,
            "",
          ]),
        ])
        let persistenceURL = FileManager.default.temporaryDirectory
          .appendingPathComponent("AIChatAcceptedEmpty-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let store = WorkbenchStore(
          persistence: WorkbenchPersistence(fileURL: persistenceURL),
          keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
          deploymentTokenStore: .inMemoryDeployment(),
          aiPublishingAssistantService: AIPublishingAssistantService(
            client: AIChatCompletionClient(transport: transport)
          ),
          aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
        )
        var profile = store.activeProfile
        profile.aiProviderConfig = streamingSupportedConfig(remoteAIConfig)
        store.updateActiveProfile(profile)
        let draft = try XCTUnwrap(store.selectedDraft)
        let conversationID =
          general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
        let reply: AIPublishingChatMessage?
        if general {
          reply = await store.ai.sendGeneralChatMessage(
            "accepted question", conversationID: conversationID)
        } else {
          reply = await store.ai.sendChatMessage("accepted question", draft: draft)
        }
        XCTAssertNil(reply)
        func messages() -> [AIPublishingChatMessage] {
          conversationID.map { id in
            store.aiConversations.first(where: { $0.id == id })?.messages ?? []
          } ?? store.aiChatMessages
        }
        XCTAssertEqual(messages().map(\.content), ["accepted question"])
        let requiresConfirmation =
          general
          ? store.aiStore.aiGeneralChatManualRetryState?.requiresDuplicateChargeConfirmation
          : store.aiChatManualRetryState?.requiresDuplicateChargeConfirmation
        XCTAssertEqual(requiresConfirmation, true)
        XCTAssertEqual(decisionCount, 1)
        let firstCount = await transport.capturedRequestCount()
        XCTAssertEqual(firstCount, 1)
        let unconfirmed: AIPublishingChatMessage?
        if general {
          unconfirmed = await store.aiStore.retryLastFailedGeneralAIChatReply()
        } else {
          unconfirmed = await store.retryLastFailedAIChatReply(draft: draft)
        }
        XCTAssertNil(unconfirmed)
        XCTAssertTrue(store.aiChatMessage?.contains("费用") == true)
        XCTAssertFalse(store.aiChatMessage?.contains("已保留部分回复") == true)
        XCTAssertEqual(messages().map(\.content), ["accepted question"])
        XCTAssertEqual(decisionCount, 1)
        let unconfirmedCount = await transport.capturedRequestCount()
        XCTAssertEqual(unconfirmedCount, 1)
        let confirmed: AIPublishingChatMessage?
        if general {
          confirmed = await store.aiStore.retryLastFailedGeneralAIChatReply(
            confirmingPossibleDuplicateCharge: true
          )
        } else {
          confirmed = await store.retryLastFailedAIChatReply(
            confirmingPossibleDuplicateCharge: true, draft: draft
          )
        }
        XCTAssertEqual(confirmed?.content, "confirmed reply")
        XCTAssertEqual(messages().map(\.content), ["accepted question", "confirmed reply"])
        XCTAssertEqual(decisionCount, 2)
        let confirmedCount = await transport.capturedRequestCount()
        XCTAssertEqual(confirmedCount, 2)
      }
    }
  }

  func testNonStreamingArticleAndGeneralRevocationCancelsAwaitingResponse() async throws {
    for general in [false, true] {
      for mutation in ["remote-off", "revoke", "revoke-regrant", "rotate-key", "connection"] {
        try await exerciseNonStreamingRevocation(
          general: general, mutation: mutation, waitingForResponse: true
        )
      }
    }
  }

  func testNonStreamingArticleAndGeneralRevocationAfterAuthorizationBeforeDispatch() async throws {
    for general in [false, true] {
      for mutation in ["remote-off", "revoke", "revoke-regrant", "rotate-key", "connection"] {
        try await exerciseNonStreamingRevocation(
          general: general, mutation: mutation, waitingForResponse: false,
          afterAuthorization: true
        )
      }
    }
  }

  func testNonStreamingArticleAndGeneralRetryRevocationBeforeDispatchAndAwaitingResponse()
    async throws
  {
    for general in [false, true] {
      for waitingForResponse in [false, true] {
        try await exerciseNonStreamingRevocation(
          general: general, mutation: "revoke", waitingForResponse: waitingForResponse,
          afterAuthorization: !waitingForResponse, retrying: true
        )
      }
    }
  }

  private func exerciseNonStreamingRevocation(
    general: Bool, mutation: String, waitingForResponse: Bool,
    afterAuthorization: Bool = false, retrying: Bool = false
  ) async throws {
    var decisionCount = 0
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      decisionCount += 1
      return .confirm
    }
    let gate = AIChatRequestBoundaryGate()
    let transport = AIChatBoundaryCompleteTransport(
      dispatchGate: afterAuthorization ? gate : nil,
      responseGate: waitingForResponse ? gate : nil, initialFailure: retrying
    )
    var client = AIChatCompletionClient(
      transport: transport,
      networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
        firstByteTimeout: 1, resourceTimeout: 2, maximumAutomaticRetryCount: 0
      )
    )
    if !waitingForResponse && !afterAuthorization {
      client = client.authorizingNonStreamingRequests { try await gate.suspend() }
    }
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIChatNonStreamingBoundary-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let consent = AIDataSharingConsentStore(
      defaults: testConsentDefaults, storageKey: UUID().uuidString
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiDataSharingConsentStore: consent
    )
    var profile = store.activeProfile
    var config = remoteAIConfig
    config.requiresAPIKey = true
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    consent.grant(for: config)
    XCTAssertTrue(store.ai.saveAPIKey("boundary-key"))
    let draft = try XCTUnwrap(store.selectedDraft)
    let conversationID =
      general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
    if retrying {
      let initial: AIPublishingChatMessage?
      if general {
        initial = await store.ai.sendGeneralChatMessage(
          "authorized question", conversationID: conversationID
        )
      } else {
        initial = await store.ai.sendChatMessage("authorized question", draft: draft)
      }
      XCTAssertNil(initial)
      let initialCount = await transport.requestCount
      XCTAssertEqual(initialCount, 1)
    }
    let submission = Task {
      if retrying {
        if general {
          return await store.aiStore.retryLastFailedGeneralAIChatReply(
            confirmingPossibleDuplicateCharge: true
          )
        }
        return await store.retryLastFailedAIChatReply(
          confirmingPossibleDuplicateCharge: true, draft: draft
        )
      }
      if general {
        return await store.ai.sendGeneralChatMessage(
          "authorized question", conversationID: conversationID)
      }
      return await store.ai.sendChatMessage("authorized question", draft: draft)
    }
    defer { submission.cancel() }
    try await gate.waitUntilEntered()
    switch mutation {
    case "remote-off": store.aiStore.setRemoteAIEnabled(false)
    case "revoke", "revoke-regrant":
      store.aiStore.revokeAIDataSharingConsent()
      if mutation == "revoke-regrant" { consent.grant(for: config) }
    case "direct-consent": consent.revoke(for: config)
    case "delete-key": store.ai.deleteAPIKey()
    case "rotate-key": XCTAssertTrue(store.ai.saveAPIKey("changed-boundary-key"))
    case "connection":
      var connection = store.activeAIConnectionProfile
      connection.config.baseURL = "https://changed.example/v1"
      XCTAssertTrue(store.updateAIConnectionProfile(connection))
    case "storage": store.aiStore.setAICredentialStorageMode(.session)
    case "site-connection":
      let connection = try XCTUnwrap(
        store.createAIConnectionProfile(named: "Other", preset: .custom))
      XCTAssertTrue(store.selectAIConnectionProfile(connection.id))
    default: XCTFail("Unrecognized mutation \(mutation)")
    }
    // Waiting-response cancellation must finish without releasing the server.
    if !waitingForResponse { await gate.release() }
    let reply = await submission.value
    let shouldStop = !general || mutation != "site-connection"
    XCTAssertEqual(reply?.content, shouldStop ? nil : "complete", "mutation=\(mutation)")
    let count = await transport.requestCount
    XCTAssertEqual(count, (waitingForResponse || !shouldStop ? 1 : 0) + (retrying ? 1 : 0))
    XCTAssertEqual(decisionCount, retrying ? 2 : 1)
    XCTAssertFalse(store.isAIChatRunning)
    XCTAssertEqual(store.aiChatMessage, shouldStop ? "AI 回复已停止。" : "AI 已回复。")
    let messages =
      conversationID.map { id in
        store.aiConversations.first(where: { $0.id == id })?.messages ?? []
      } ?? store.aiChatMessages
    XCTAssertEqual(
      messages.map(\.content),
      shouldStop ? ["authorized question"] : ["authorized question", "complete"]
    )
    if mutation != "direct-consent" {
      let observedCancellation = await gate.observedCancellation
      XCTAssertEqual(observedCancellation, shouldStop)
    }
  }

  func testArticleAndGeneralRetainPartialReplyOnContinuationHTTPAndAuthorizationExpiry()
    async throws
  {
    for general in [false, true] {
      for status in [401, 429, 500, nil] {
        let clock = AIChatRequestTestClock()
        let transport = AIChatPartialFailureTransport(
          statusCode: status, expiring: status == nil ? clock : nil
        )
        var client = AIChatCompletionClient(transport: transport)
        client.requestValidationDate = { clock.now() }
        let persistenceURL = FileManager.default.temporaryDirectory
          .appendingPathComponent("AIChatPartialTerminal-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: persistenceURL) }
        let store = WorkbenchStore(
          persistence: WorkbenchPersistence(fileURL: persistenceURL),
          keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
          deploymentTokenStore: .inMemoryDeployment(),
          aiPublishingAssistantService: AIPublishingAssistantService(client: client),
          aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
        )
        var profile = store.activeProfile
        profile.aiProviderConfig = streamingSupportedConfig(remoteAIConfig, now: clock.now())
        store.updateActiveProfile(profile)
        let draft = try XCTUnwrap(store.selectedDraft)
        let conversationID =
          general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
        let reply: AIPublishingChatMessage?
        if general {
          reply = await store.ai.sendGeneralChatMessage("continue", conversationID: conversationID)
        } else {
          reply = await store.ai.sendChatMessage("continue", draft: draft)
        }
        XCTAssertEqual(reply?.content, "partial")
        let messages =
          conversationID.map { id in
            store.aiConversations.first(where: { $0.id == id })?.messages ?? []
          } ?? store.aiChatMessages
        XCTAssertEqual(messages.map(\.content), ["continue", "partial"])
        XCTAssertTrue(store.aiChatMessage?.contains("重复计费") == true)
        if let status {
          XCTAssertTrue(store.aiChatMessage?.contains("HTTP \(status)") == true)
          XCTAssertTrue(store.aiChatMessage?.contains("45 秒") == true)
        } else {
          XCTAssertTrue(store.aiChatMessage?.contains("授权已过期") == true)
        }
        let requiresConfirmation =
          general
          ? store.aiStore.aiGeneralChatManualRetryState?.requiresDuplicateChargeConfirmation
          : store.aiChatManualRetryState?.requiresDuplicateChargeConfirmation
        XCTAssertEqual(requiresConfirmation, true)
        let expectedCount = status == nil ? 1 : 2
        let count = await transport.requestCount
        XCTAssertEqual(count, expectedCount)
        let unconfirmed: AIPublishingChatMessage?
        if general {
          unconfirmed = await store.aiStore.retryLastFailedGeneralAIChatReply()
        } else {
          unconfirmed = await store.retryLastFailedAIChatReply(draft: draft)
        }
        XCTAssertNil(unconfirmed)
        let afterRetryCount = await transport.requestCount
        XCTAssertEqual(afterRetryCount, expectedCount)
        await store.waitForPendingSave()
        let persisted = try XCTUnwrap(WorkbenchPersistence(fileURL: persistenceURL).load())
        XCTAssertEqual(
          persisted.aiConversations.first(where: { $0.messages.last?.content == "partial" })?
            .messages.last?.content,
          "partial"
        )
      }
    }
  }

  func testDraftAndGeneralContinuationRejectRevokedConsentAndChangedCredentials() async throws {
    for general in [false, true] {
      for mutation in [
        "remote-off", "revoke", "delete-key", "rotate-key", "connection", "legacy-connection",
        "storage", "site-connection",
      ] {
        try await exerciseContinuationAuthorization(general: general, mutation: mutation)
      }
    }
  }

  func testDraftAndGeneralContinuationStillRecoversWhileAuthorizationIsCurrent() async throws {
    for general in [false, true] {
      try await exerciseContinuationAuthorization(general: general, mutation: nil)
    }
  }

  func testInitialArticleStreamingAuthorizationFailureRemovesUnsentTurn() async throws {
    let (store, transport, persistenceURL) = makeInitialStreamingAuthorizationFailureStore()
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let draft = try XCTUnwrap(store.selectedDraft)
    let oldUser = AIPublishingChatMessage(role: .user, content: "已发送的问题")
    let oldAssistant = AIPublishingChatMessage(role: .assistant, content: "历史回复")
    store.prepareAIChat(for: draft)
    store.setAIChatMessages([oldUser, oldAssistant])

    let reply = await store.ai.sendChatMessage("不会发送的新问题", draft: draft)

    XCTAssertNil(reply)
    XCTAssertEqual(store.aiChatMessages, [oldUser, oldAssistant])
    XCTAssertTrue(store.aiChatMessage?.contains("授权状态已变化") == true)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testInitialGeneralStreamingAuthorizationFailureRemovesUnsentTurn() async throws {
    let (store, transport, persistenceURL) = makeInitialStreamingAuthorizationFailureStore()
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let conversation = try XCTUnwrap(store.ai.startNewGeneralChatConversation())
    let oldUser = AIPublishingChatMessage(role: .user, content: "已发送的通用问题")
    let oldAssistant = AIPublishingChatMessage(role: .assistant, content: "通用历史回复")
    store.aiStore.updateGeneralConversationMessages(conversation.id) { messages in
      messages.append(contentsOf: [oldUser, oldAssistant])
    }

    let reply = await store.ai.sendGeneralChatMessage(
      "不会发送的新通用问题",
      conversationID: conversation.id
    )

    XCTAssertNil(reply)
    let messages = try XCTUnwrap(
      store.aiConversations.first(where: { $0.id == conversation.id })?.messages
    )
    XCTAssertEqual(messages, [oldUser, oldAssistant])
    XCTAssertTrue(store.aiChatMessage?.contains("授权状态已变化") == true)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  private func makeInitialStreamingAuthorizationFailureStore() -> (
    store: WorkbenchStore,
    transport: RecordingAIChatTransport,
    persistenceURL: URL
  ) {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let client = AIChatCompletionClient(transport: transport)
      .authorizingStreamingRequests {
        throw AIChatCompletionClientError.preparedRequestAuthorizationExpired
      }
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIInitialStreamingGateFailure-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = streamingSupportedConfig(remoteAIConfig)
    store.updateActiveProfile(profile)
    return (store, transport, persistenceURL)
  }

  private func exerciseContinuationAuthorization(general: Bool, mutation: String?) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let consentStore = AIDataSharingConsentStore(
      defaults: testConsentDefaults,
      storageKey: "stream-recovery-\(UUID().uuidString)"
    )
    let transport = InterruptibleAIChatStreamingTransport()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    var profile = store.activeProfile
    var config = remoteAIConfig
    config.requiresAPIKey = true
    profile.aiProviderConfig = streamingSupportedConfig(config)
    store.updateActiveProfile(profile)
    consentStore.grant(for: store.activeProfile.aiProviderConfig)
    XCTAssertTrue(store.ai.saveAPIKey("initial-test-key"))
    let draft = try XCTUnwrap(store.selectedDraft)
    let conversationID =
      general
      ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id
      : nil
    let task = Task {
      if general {
        return await store.ai.sendGeneralChatMessage(
          "Continue safely.", conversationID: conversationID)
      }
      return await store.ai.sendChatMessage("Continue safely.", draft: draft)
    }
    defer { task.cancel() }
    try await transport.waitForFirstRequest()
    // Revoke only after the UI has actually received text. A request entering
    // the transport alone does not prove that any response has been consumed.
    func visibleReply() -> AIPublishingChatMessage? {
      if let conversationID {
        return store.aiConversations.first(where: { $0.id == conversationID })?.messages.last
      }
      return store.ai.chatMessages.last
    }
    for _ in 0..<200 {
      if visibleReply()?.content == "partial" { break }
      await transport.publishCheckpoint()
      try await Task.sleep(for: .milliseconds(10))
    }
    let provisionalReply = try XCTUnwrap(visibleReply())
    XCTAssertEqual(provisionalReply.content, "partial", "general=\(general)")
    XCTAssertFalse(provisionalReply.allowsDraftAppend)
    XCTAssertNil(
      AIPublishingChatDraftApplicationService.applyAssistantMessage(
        provisionalReply, to: draft, mode: .replaceBody))
    switch mutation {
    case "remote-off":
      store.aiStore.setRemoteAIEnabled(false)
    case "revoke":
      store.aiStore.revokeAIDataSharingConsent()
    case "delete-key":
      store.ai.deleteAPIKey()
    case "rotate-key":
      XCTAssertTrue(store.ai.saveAPIKey("rotated-test-key"))
    case "connection":
      var connection = store.activeAIConnectionProfile
      connection.config.baseURL = "https://changed.example/v1"
      store.updateAIConnectionProfile(connection)
    case "legacy-connection":
      var profile = store.activeProfile
      profile.aiProviderConfig.model = "changed-model"
      store.updateActiveProfile(profile)
    case "storage":
      store.aiStore.setAICredentialStorageMode(.session)
    case "site-connection":
      let newConnection = try XCTUnwrap(
        store.createAIConnectionProfile(named: "Other", preset: .custom))
      XCTAssertTrue(store.selectAIConnectionProfile(newConnection.id))
    default:
      break
    }
    await transport.interruptFirstResponse()
    let reply = await task.value
    let count = await transport.requestCount
    let shouldStop = mutation != nil && !(general && mutation == "site-connection")
    XCTAssertEqual(count, shouldStop ? 1 : 2, "general=\(general), mutation=\(mutation ?? "none")")
    XCTAssertEqual(reply?.content, shouldStop ? "partial" : "partial complete")
    XCTAssertEqual(reply?.allowsDraftAppend, !shouldStop)
  }

  func testStoreStreamsAIChatReplyIntoCurrentConversationWithoutPerRequestPayloadPrompt()
    async throws
  {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"你"}}]}"#,
        "",
        #"data: {"choices":[{"delta":{"content":"好。"},"finish_reason":"stop"}],"#
          + #""usage":{"prompt_tokens":8,"completion_tokens":2,"total_tokens":10}}"#,
        "",
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    let expectedDraftConversation = AIChatDraftConversationExpectation(
      draftID: draft.id,
      conversation: nil
    )

    let reply = await store.ai.sendChatMessage(
      "打个招呼。",
      draft: draft,
      expectedContextMode: .site,
      expectedDraftConversation: expectedDraftConversation
    )

    XCTAssertEqual(reply?.content, "你好。")
    XCTAssertEqual(reply?.tokenUsage?.totalTokens, 10)
    XCTAssertEqual(store.aiChatMessages.count, 2)
    XCTAssertEqual(store.aiChatMessages[0].role, .user)
    XCTAssertEqual(store.aiChatMessages[1].role, .assistant)
    XCTAssertEqual(store.aiChatMessages[1].content, "你好。")
    XCTAssertEqual(store.aiChatMessage, "AI 已回复。")
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
    XCTAssertEqual(AIOutboundPayloadApprovalBroker.shared.pendingRequestCountForTesting, 0)
    let requestFromTransport = await transport.capturedRequest()
    let capturedRequest = try XCTUnwrap(requestFromTransport)
    let body = try XCTUnwrap(capturedRequest.httpBody)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(payload["stream"] as? Bool, true)
  }

  func testStreamingMessageReplacementsBypassRetentionUntilDurableBoundary() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    store.aiStore.prepareAIChat(for: draft)
    store.aiStore.updateAIChatSession(for: draft.id) { messages in
      messages.append(AIPublishingChatMessage(role: .assistant, content: "0"))
    }
    let identity = try XCTUnwrap(store.aiStore.aiChatConversationIdentity(for: draft.id))
    store.aiStore.aiConversationRetentionPassCount = 0
    let lifecycleRevision = store.aiStore.aiChatSessionLifecycleRevision

    for value in 1...100 {
      store.aiStore.updateAIChatSession(for: identity, streaming: true) { messages in
        messages[messages.count - 1].content = "\(value)"
      }
    }

    XCTAssertEqual(store.aiStore.aiConversationRetentionPassCount, 0)
    XCTAssertEqual(store.aiStore.aiChatSessionLifecycleRevision, lifecycleRevision)
    XCTAssertEqual(store.aiStore.aiChatSessionState(for: identity)?.messages.last?.content, "100")

    store.aiStore.updateAIChatSession(for: identity) { _ in }
    XCTAssertEqual(store.aiStore.aiConversationRetentionPassCount, 1)
    XCTAssertEqual(store.aiStore.aiChatSessionLifecycleRevision, lifecycleRevision + 1)
  }

  func testGeneralStreamingMessageReplacementsBypassRetentionUntilDurableBoundary() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
    store.aiStore.updateGeneralConversationMessages(conversation.id) { messages in
      messages.append(AIPublishingChatMessage(role: .assistant, content: "0"))
    }
    store.aiStore.aiConversationRetentionPassCount = 0
    let lifecycleRevision = store.aiStore.aiChatSessionLifecycleRevision

    for value in 1...100 {
      store.aiStore.updateGeneralConversationMessages(conversation.id, streaming: true) {
        messages in
        messages[messages.count - 1].content = "\(value)"
      }
    }

    XCTAssertEqual(store.aiStore.aiConversationRetentionPassCount, 0)
    XCTAssertEqual(store.aiStore.aiChatSessionLifecycleRevision, lifecycleRevision)
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.messages.last?.content,
      "100"
    )

    store.aiStore.updateGeneralConversationMessages(conversation.id) { _ in }
    XCTAssertEqual(store.aiStore.aiConversationRetentionPassCount, 1)
    XCTAssertEqual(store.aiStore.aiChatSessionLifecycleRevision, lifecycleRevision + 1)
  }

  func testGeneralStreamNormalizesOnlyAtCompletion() async throws {
    let transport = ScriptedAIChatStreamingTransport(
      attempts: [
        ScriptedAIChatStreamAttempt(
          lines: [
            #"data: {"choices":[{"delta":{"content":"streamed"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"-answer"},"finish_reason":"stop"}]}"#,
            "",
          ],
          lineDelayNanoseconds: 60_000_000
        )
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("GeneralStreamingBoundary-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = streamingSupportedConfig(remoteAIConfig)
    store.updateActiveProfile(profile)
    let conversation = try XCTUnwrap(store.aiStore.startNewGeneralAIChatConversation())
    store.aiStore.aiConversationRetentionPassCount = 0
    let lifecycleRevision = store.aiStore.aiChatSessionLifecycleRevision

    let reply = await store.ai.sendGeneralChatMessage(
      "stream the answer", conversationID: conversation.id
    )

    XCTAssertEqual(reply?.content, "streamed-answer")
    XCTAssertEqual(
      store.aiStore.generalAIChatConversation(withID: conversation.id)?.messages.map(\.content),
      ["stream the answer", "streamed-answer"]
    )
    // User and placeholder creation are structural writes; all stream ticks
    // are transient, and the completed reply is normalised once.
    XCTAssertEqual(store.aiStore.aiConversationRetentionPassCount, 3)
    XCTAssertEqual(store.aiStore.aiChatSessionLifecycleRevision, lifecycleRevision + 3)
  }

  func testExpectedArticleContextChangeFailsClosedBeforeTransport() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatContextMode(.general)

    let reply = await store.ai.sendChatMessage(
      "仍按原文章上下文发送",
      draft: draft,
      expectedContextMode: .site
    )

    XCTAssertNil(reply)
    XCTAssertEqual(
      store.aiChatMessage,
      "AI 对话上下文已变化，本次未发送，请重试。"
    )
    let capturedRequestCount = await transport.capturedRequestCount()
    XCTAssertEqual(capturedRequestCount, 0)
    XCTAssertTrue(store.aiChatMessages.isEmpty)
  }

  func testExpectedArticleRetryContextChangeFailsClosedBeforeTransport() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    let conversationID = try XCTUnwrap(store.startNewAIChatConversation(draft: draft)).id
    store.aiStore.aiChatManualRetryState = AIChatManualRetryState(
      draftID: draft.id,
      conversationID: conversationID,
      requiresDuplicateChargeConfirmation: false
    )
    store.setAIChatContextMode(.general)

    let reply = await store.ai.retryLastFailedChatReply(
      confirmingPossibleDuplicateCharge: false,
      draft: draft,
      expectedContextMode: .site
    )

    XCTAssertNil(reply)
    XCTAssertEqual(
      store.aiChatMessage,
      "AI 对话上下文已变化，本次未发送，请重试。"
    )
    let capturedRequestCount = await transport.capturedRequestCount()
    XCTAssertEqual(capturedRequestCount, 0)
    XCTAssertNotNil(store.aiChatManualRetryState)
  }

  func testExpectedMissingArticleConversationChangeFailsClosedBeforeTransport() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    let expectedDraftConversation = AIChatDraftConversationExpectation(
      draftID: draft.id,
      conversation: nil
    )
    _ = try XCTUnwrap(
      store.startNewAIChatConversation(draft: draft)
    )

    let reply = await store.ai.sendChatMessage(
      "仍发往原对话",
      draft: draft,
      expectedContextMode: .site,
      expectedDraftConversation: expectedDraftConversation
    )

    XCTAssertNil(reply)
    XCTAssertEqual(
      store.aiChatMessage,
      "AI 对话上下文已变化，本次未发送，请重试。"
    )
    let capturedRequestCount = await transport.capturedRequestCount()
    XCTAssertEqual(capturedRequestCount, 0)
    XCTAssertTrue(store.aiChatMessages.isEmpty)
    XCTAssertTrue(
      store.aiStore.aiChatConversations(for: draft.id).allSatisfy(\.messages.isEmpty)
    )
  }

  func testExpectedArticleConversationChangeFailsClosedBeforeTransport() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    _ = try XCTUnwrap(store.startNewAIChatConversation(draft: draft))
    store.aiStore.aiChatMessages = [
      AIPublishingChatMessage(role: .user, content: "清空前的历史")
    ]
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    let frozenConversation = try XCTUnwrap(
      store.aiStore.activeAIChatConversation(for: draft.id)
    )
    let expectedDraftConversation = AIChatDraftConversationExpectation(
      draftID: draft.id,
      conversation: frozenConversation
    )

    _ = try XCTUnwrap(store.startNewAIChatConversation(draft: draft))
    XCTAssertTrue(store.aiChatMessages.isEmpty)

    let reply = await store.ai.sendChatMessage(
      "不应写入已切换的对话",
      draft: draft,
      expectedContextMode: .site,
      expectedDraftConversation: expectedDraftConversation
    )

    XCTAssertNil(reply)
    XCTAssertEqual(
      store.aiChatMessage,
      "AI 对话上下文已变化，本次未发送，请重试。"
    )
    let capturedRequestCount = await transport.capturedRequestCount()
    XCTAssertEqual(capturedRequestCount, 0)
    XCTAssertTrue(store.aiChatMessages.isEmpty)
    XCTAssertTrue(
      try XCTUnwrap(store.aiStore.activeAIChatConversation(for: draft.id)).messages.isEmpty
    )
  }

  func testRemoteArticleRequestSerializationUsesMinimizedSanitizedPayload() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    var capturedPreview: AIOutboundPayloadPreview?
    approvalBroker.testingDecisionProvider = { preview in
      capturedPreview = preview
      return .confirm
    }
    defer { approvalBroker.testingDecisionProvider = nil }
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"完成"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundSanitized-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    var outboundConfig = remoteAIConfig
    outboundConfig.advancedSettings = AIProviderAdvancedSettings(
      systemPrompt: """
        只保留必要说明。
        /Users/advanced-user/Private/instructions.md
        OPENAI_API_KEY=advanced-secret
        预览命令：zola serve --root /Users/advanced-user/Private
        """
    )
    profile.aiProviderConfig = outboundConfig
    store.updateActiveProfile(profile)
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.bodyMarkdown = """
      保留仓库相对路径 content/posts/example.md
      本机路径 /Users/bob/Projects/RepoPress/content/posts/example.md
      预览命令：zola serve --root /Users/bob/Projects/RepoPress
      """
    store.updateDraft(draft)
    let currentDraft = try XCTUnwrap(store.selectedDraft)

    _ = await store.sendAIChatMessage(
      "swift build --package-path /Users/bob/Projects/RepoPress API_KEY=private-value",
      draft: currentDraft
    )

    let recordedRequest = await transport.capturedRequest()
    let capturedRequest = try XCTUnwrap(recordedRequest)
    let body = try XCTUnwrap(capturedRequest.httpBody)
    let requestText = try XCTUnwrap(String(data: body, encoding: .utf8))
      .replacingOccurrences(of: "\\/", with: "/")
    XCTAssertFalse(requestText.contains("/Users/"))
    XCTAssertFalse(requestText.contains("bob"))
    XCTAssertFalse(requestText.contains("zola serve"))
    XCTAssertFalse(requestText.contains("swift build"))
    XCTAssertFalse(requestText.contains("private-value"))
    XCTAssertFalse(requestText.contains("advanced-user"))
    XCTAssertFalse(requestText.contains("advanced-secret"))
    XCTAssertTrue(requestText.contains("content/posts/example.md"))
    let preview = try XCTUnwrap(capturedPreview)
    XCTAssertTrue(preview.sensitiveCategories.contains(.absoluteLocalPath))
    XCTAssertTrue(preview.sensitiveCategories.contains(.homeUsername))
    XCTAssertTrue(preview.sensitiveCategories.contains(.previewCommand))
    XCTAssertTrue(preview.sensitiveCategories.contains(.buildCommand))
    XCTAssertTrue(preview.sensitiveCategories.contains(.credentialLikeSecret))
  }

  func testCancelledRemoteArticleAuthorizationGatePerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    approvalBroker.testingDecisionProvider = { _ in .cancel }
    defer { approvalBroker.testingDecisionProvider = nil }
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundCancelled-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = remoteAIConfig
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let reply = await store.sendAIChatMessage("不发送", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testExpiredRemoteArticleAuthorizationPerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    approvalBroker.testingDecisionProvider = { _ in .confirm }
    approvalBroker.testingConfirmationDateProvider = { $0.expiresAt.addingTimeInterval(1) }
    defer { approvalBroker.testingConfirmationDateProvider = nil }
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundExpired-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = remoteAIConfig
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let reply = await store.sendAIChatMessage("过期不发送", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testDriftedRemoteArticleAuthorizationPerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundDrifted-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = remoteAIConfig
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    approvalBroker.testingDecisionProvider = { _ in
      guard var changedDraft = store.selectedDraft else { return .cancel }
      changedDraft.bodyMarkdown += "\n确认后发生了变化"
      store.updateDraft(changedDraft)
      return .confirm
    }
    defer { approvalBroker.testingDecisionProvider = nil }

    let reply = await store.sendAIChatMessage("漂移不发送", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testAdvancedPromptOrModelDriftPerformsZeroTransport() async throws {
    let approvalBroker = AIOutboundPayloadApprovalBroker.shared
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundAdvancedDrift-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "model-before-authorization",
      requiresAPIKey: false,
      advancedSettings: AIProviderAdvancedSettings(systemPrompt: "prompt-before")
    )
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    approvalBroker.testingDecisionProvider = { _ in
      var changedProfile = store.activeProfile
      changedProfile.aiProviderConfig.model = "model-after-authorization"
      changedProfile.aiProviderConfig.advancedSettings?.systemPrompt = "prompt-after"
      store.updateActiveProfile(changedProfile)
      return .confirm
    }
    defer { approvalBroker.testingDecisionProvider = nil }

    let reply = await store.sendAIChatMessage("高级设置漂移", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testAdvancedSystemPromptOnlyDriftPerformsZeroTransport() async throws {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundPromptOnlyDrift-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "unchanged-model",
      requiresAPIKey: false,
      advancedSettings: AIProviderAdvancedSettings(systemPrompt: "prompt-before")
    )
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      var changedProfile = store.activeProfile
      changedProfile.aiProviderConfig.advancedSettings?.systemPrompt = "prompt-after"
      store.updateActiveProfile(changedProfile)
      return .confirm
    }

    let reply = await store.sendAIChatMessage("prompt-only drift", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testRevokingConsentWhileAuthorizationGateIsOpenPerformsZeroTransport() async throws {
    let (store, transport, config, consentStore, persistenceURL) =
      makeCredentialTOCTOUArticleStore(suffix: "ConsentRevoked")
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    XCTAssertTrue(consentStore.grant(for: config))
    XCTAssertTrue(store.aiStore.saveAIAPIKey("initial-test-credential"))
    let draft = try XCTUnwrap(store.selectedDraft)
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      consentStore.revoke(for: config)
      return .confirm
    }

    let reply = await store.sendAIChatMessage("consent revoked", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testRemoteAIMasterSwitchOffPerformsZeroTransportWithGrantAndCredential() async throws {
    let (store, transport, config, consentStore, persistenceURL) =
      makeCredentialTOCTOUArticleStore(suffix: "RemoteMasterOff")
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    XCTAssertTrue(consentStore.grant(for: config))
    XCTAssertTrue(store.aiStore.saveAIAPIKey("saved-but-blocked-credential"))
    consentStore.setRemoteAIEnabled(false)
    let draft = try XCTUnwrap(store.selectedDraft)

    let reply = await store.sendAIChatMessage("remote master off", draft: draft)

    XCTAssertNil(reply)
    XCTAssertFalse(consentStore.presentation(for: config).isGranted)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testDeletingCredentialWhileAuthorizationGateIsOpenPerformsZeroTransport() async throws {
    let (store, transport, config, consentStore, persistenceURL) =
      makeCredentialTOCTOUArticleStore(suffix: "CredentialDeleted")
    defer {
      consentStore.revoke(for: config)
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    XCTAssertTrue(consentStore.grant(for: config))
    XCTAssertTrue(store.aiStore.saveAIAPIKey("initial-test-credential"))
    let draft = try XCTUnwrap(store.selectedDraft)
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      store.aiStore.deleteAIAPIKey()
      return .confirm
    }

    let reply = await store.sendAIChatMessage("credential deleted", draft: draft)

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testCredentialRotationDuringApprovalUsesOnlyCurrentCredential() async throws {
    for general in [false, true] {
      for streaming in [false, true] {
        let (store, transport, config, consentStore, persistenceURL) =
          makeCredentialTOCTOUArticleStore(suffix: "CredentialRotated", streaming: streaming)
        defer {
          consentStore.revoke(for: config)
          try? FileManager.default.removeItem(at: persistenceURL)
        }
        var profile = store.activeProfile
        profile.aiProviderConfig = config
        store.updateActiveProfile(profile)
        XCTAssertTrue(consentStore.grant(for: config))
        let initialCredential = "initial-test-credential"
        let rotatedCredential = "rotated-test-credential"
        XCTAssertTrue(store.aiStore.saveAIAPIKey(initialCredential))
        let draft = try XCTUnwrap(store.selectedDraft)
        let conversationID =
          general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
        var capturedPreview: AIOutboundPayloadPreview?
        AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { preview in
          capturedPreview = preview
          XCTAssertTrue(store.aiStore.saveAIAPIKey(rotatedCredential))
          return .confirm
        }

        let reply: AIPublishingChatMessage?
        if general {
          reply = await store.ai.sendGeneralChatMessage(
            "credential rotated", conversationID: conversationID)
        } else {
          reply = await store.sendAIChatMessage("credential rotated", draft: draft)
        }

        XCTAssertEqual(reply?.content, "ok")
        let requestCount = await transport.capturedRequestCount()
        XCTAssertEqual(requestCount, 1)
        let recordedRequest = await transport.capturedRequest()
        let capturedRequest = try XCTUnwrap(recordedRequest)
        XCTAssertEqual(
          capturedRequest.value(forHTTPHeaderField: "Authorization"),
          "Bearer \(rotatedCredential)"
        )
        XCTAssertFalse(
          capturedRequest.value(forHTTPHeaderField: "Authorization")?.contains(initialCredential)
            == true
        )
        let previewData = try JSONEncoder().encode(try XCTUnwrap(capturedPreview))
        let previewJSON = try XCTUnwrap(String(data: previewData, encoding: .utf8))
        XCTAssertFalse(previewJSON.contains(initialCredential))
        XCTAssertFalse(previewJSON.contains(rotatedCredential))
      }
    }
  }

  func testCapturedProfileWithChangedStoredConnectionDriftsBeforeCredentialLookup() async throws {
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIStoredConnectionDrift-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var connection = store.activeAIConnectionProfile
    connection.config = streamingSupportedConfig(
      AIProviderConfig(
        preset: .custom, baseURL: "https://api.openai.example/v1",
        model: "captured-model", requiresAPIKey: true
      )
    )
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    let capturedProfile = store.activeProfile
    let capturedConnectionID = try XCTUnwrap(capturedProfile.aiConnectionProfileID)
    let capturedConfig = AIOutboundPayloadPrivacyService().sanitizedProviderConfig(
      store.aiProviderConfig(for: capturedProfile)
    )

    var currentConnection = store.activeAIConnectionProfile
    currentConnection.config.model = "current-model"
    XCTAssertTrue(store.updateAIConnectionProfile(currentConnection))

    XCTAssertThrowsError(
      try store.aiStore.aiChatAvailableAPIKey(
        for: capturedProfile,
        matching: capturedConfig,
        connectionProfileID: capturedConnectionID
      )
    ) { error in
      XCTAssertEqual(error as? AIOutboundPayloadConfirmationError, .drifted)
    }
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testSharedStreamBufferPreservesUsageTruncationAndImmediateRetry() throws {
    var message = AIPublishingChatMessage(role: .assistant, content: "")
    var buffer = ChatStreamBuffer(interval: .seconds(90))
    buffer.append(.init(contentDelta: "  甲", tokenUsage: .init(totalTokens: 2)), to: &message)
    XCTAssertFalse(buffer.flush(into: &message, force: false))
    XCTAssertEqual(message.content, "")
    buffer.append(.init(contentDelta: "乙 ", finishReason: .outputTokenLimit), to: &message)
    buffer.append(.init(contentDelta: "", tokenUsage: .init(totalTokens: 9)), to: &message)
    XCTAssertTrue(buffer.flush(into: &message, force: true))
    XCTAssertFalse(buffer.flush(into: &message, force: true))
    XCTAssertEqual(message.content, "  甲乙 ")
    XCTAssertEqual(message.tokenUsage?.totalTokens, 9)
    try ChatStreamBuffer.finish(&message)
    XCTAssertEqual(message.content, "甲乙")
    XCTAssertTrue(message.isTruncated)
    XCTAssertFalse(message.allowsDraftAppend)

    var retry = ChatStreamBuffer(interval: .seconds(90), immediate: true)
    var replacement = AIPublishingChatMessage(role: .assistant, content: "")
    retry.append(.init(contentDelta: "新"), to: &replacement)
    XCTAssertTrue(retry.flush(into: &replacement, force: false))
    retry.didPublish()
    retry.append(.init(contentDelta: "", tokenUsage: .init(totalTokens: 4)), to: &replacement)
    XCTAssertFalse(retry.flush(into: &replacement, force: false))
    XCTAssertTrue(retry.flush(into: &replacement, force: true))
    XCTAssertEqual(replacement.content, "新")
    XCTAssertEqual(replacement.tokenUsage?.totalTokens, 4)
  }

  func testStoreBatchesRapidStreamingMessagePublications() async throws {
    let streamLines =
      (0..<80).flatMap { _ in
        [#"data: {"choices":[{"delta":{"content":"a"}}]}"#, ""]
      } + [
        #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
        "",
      ]
    let transport = RecordingAIChatTransport(
      data: Data(), statusCode: 200, streamLines: streamLines)
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    var messagePublications = 0
    let observation = store.aiWorkspaceStore.publisher(for: \.aiChatMessages)
      .dropFirst()
      .sink { _ in messagePublications += 1 }
    defer { observation.cancel() }

    let reply = await store.sendAIChatMessage("快速流式回复。", draft: draft)

    XCTAssertEqual(reply?.content, String(repeating: "a", count: 80))
    XCTAssertEqual(store.aiChatMessages.last?.content, String(repeating: "a", count: 80))
    XCTAssertLessThan(messagePublications, 12, "分片应合并后再发布聊天消息状态")
  }

  func testStoreRejectsDuplicateAIChatSubmissionWhileReplyIsRunning() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"第一条回复"},"finish_reason":"stop"}]}"#,
        "",
      ],
      streamLineDelayNanoseconds: 50_000_000
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let firstSubmission = Task {
      await store.sendAIChatMessage("第一条问题", draft: draft)
    }
    for _ in 0..<100 where !store.isAIChatRunning {
      await Task.yield()
    }
    XCTAssertTrue(store.isAIChatRunning)

    let duplicateReply = await store.sendAIChatMessage("重复提交", draft: draft)
    let firstReply = await firstSubmission.value
    let firstRequestCount = await transport.capturedRequestCount()

    XCTAssertNil(duplicateReply)
    XCTAssertEqual(firstReply?.content, "第一条回复")
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["第一条问题", "第一条回复"])
    XCTAssertEqual(firstRequestCount, 1)
    XCTAssertFalse(store.isAIChatRunning)
  }

  func testStoreRejectsUnsupportedDirectAIChatImageAttachment() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let draft = try XCTUnwrap(store.selectedDraft)
    let attachment = AIChatImageAttachment(
      filename: "unsupported.heic",
      mimeType: "image/heic",
      data: Data([1, 2, 3])
    )

    let reply = await store.sendAIChatMessage(
      "请检查图片",
      draft: draft,
      imageAttachments: [attachment]
    )

    XCTAssertNil(reply)
    XCTAssertTrue(store.aiChatMessages.isEmpty)
    XCTAssertTrue(store.aiChatMessage?.contains("仅支持 PNG、JPEG、GIF 或 WebP") == true)
  }

  func testCanceledNonStreamingReplyCannotWriteBackAndNextRequestCanRun() async throws {
    let responseData = Data(
      #"{"model":"fallback-model","choices":[{"message":{"role":"assistant","content":"迟到回复"}}]}"#
        .utf8
    )
    let transport = DelayedAIChatTransport(
      data: responseData,
      statusCode: 200,
      delayNanoseconds: 50_000_000
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatKnowledgePolicy(.off)

    let ownerToken = UUID()
    let canceledSubmission = Task {
      await store.sendAIChatMessage("请取消", draft: draft, ownerToken: ownerToken)
    }
    for _ in 0..<1_000 {
      if await transport.capturedRequestCount() == 1 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let requestCountBeforeCancellation = await transport.capturedRequestCount()
    XCTAssertEqual(requestCountBeforeCancellation, 1)
    store.aiStore.cancelAIChatReply(expectedOwnerToken: ownerToken)

    let canceledReply = await canceledSubmission.value

    XCTAssertNil(canceledReply)
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["请取消"])
    XCTAssertEqual(store.aiChatMessage, "AI 回复已停止。")
    XCTAssertFalse(store.isAIChatRunning)

    let nextReply = await store.sendAIChatMessage("再试一次", draft: draft)
    let finalRequestCount = await transport.capturedRequestCount()

    XCTAssertEqual(nextReply?.content, "迟到回复")
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["请取消", "再试一次", "迟到回复"])
    XCTAssertEqual(finalRequestCount, 2)
  }

  func testUnknownStreamingCapabilityCancellationPerformsZeroTransport() async throws {
    var decisionCount = 0
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      decisionCount += 1
      return .cancel
    }
    let responseData = Data(
      #"{"model":"fallback-model","choices":[{"message":{"role":"assistant","content":"unused"}}]}"#
        .utf8
    )
    let transport = DelayedAIChatTransport(
      data: responseData,
      statusCode: 200,
      delayNanoseconds: 0
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundFallbackCancel-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = remoteAIConfig
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let reply = await store.sendAIChatMessage("cancel fallback", draft: draft)

    XCTAssertNil(reply)
    XCTAssertEqual(decisionCount, 1)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
  }

  func testUnknownStreamingCapabilityUsesOneInjectedAuthorizationDecisionAndOneCompleteTransport()
    async throws
  {
    var reviewedFingerprints: [String] = []
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { preview in
      reviewedFingerprints.append(preview.fingerprint)
      return .confirm
    }
    let responseData = Data(
      #"{"model":"fallback-model","choices":[{"message":{"role":"assistant","content":"fallback ok"}}]}"#
        .utf8
    )
    let transport = DelayedAIChatTransport(
      data: responseData,
      statusCode: 200,
      delayNanoseconds: 0
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundFallbackConfirm-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = remoteAIConfig
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let reply = await store.sendAIChatMessage("confirm fallback", draft: draft)

    XCTAssertEqual(reply?.content, "fallback ok")
    XCTAssertEqual(reviewedFingerprints.count, 1)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
  }

  func testStoreSendsMaintenanceActionIntoAIChatWorkspace() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"维护建议"}}]}"#,
        "",
        #"data: {"choices":[{"delta":{"content":"已生成。"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatKnowledgePolicy(.off)
    let item = MaintenanceActionItem(
      id: "link-\(draft.id.uuidString)",
      kind: .linkAudit,
      priority: .high,
      title: "修复链接：\(draft.title)",
      summary: "发现空链接或不存在的内链。",
      detail: "目标 /missing-page/ 无法在当前站点中找到。",
      draftID: draft.id,
      targetPath: "/missing-page/",
      systemImage: "link.badge.plus"
    )

    let reply = await store.sendMaintenanceActionToAI(item)

    XCTAssertEqual(reply?.content, "维护建议已生成。")
    XCTAssertEqual(store.selectedSection, .writing)
    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertEqual(store.aiChatDraftID, draft.id)
    XCTAssertEqual(store.aiChatMessages.count, 2)
    XCTAssertTrue(store.aiChatMessages.first?.content.contains("[维护行动项]") == true)
    XCTAssertTrue(store.aiChatMessages.first?.content.contains("修复链接") == true)
    XCTAssertTrue(store.aiChatMessages.first?.content.contains("/missing-page/") == true)
    let requestFromTransport = await transport.capturedRequest()
    let capturedRequest = try XCTUnwrap(requestFromTransport)
    let body = try XCTUnwrap(capturedRequest.httpBody)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(payload["stream"] as? Bool, true)
  }

  func testStoreSendsReleaseRecoveryPackageIntoAIChatWorkspace() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"恢复判断"}}]}"#,
        "",
        #"data: {"choices":[{"delta":{"content":"已生成。"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatKnowledgePolicy(.off)
    let record = ReleaseRecord(
      kind: .remotePublishFailure,
      title: "线上提交失败：\(draft.title)",
      summary: "远端 commit 已写入，但部署状态暂时未知。",
      siteProfileID: store.activeProfileID,
      siteName: profile.name,
      draftID: draft.id,
      draftTitle: draft.title,
      markdownPath: profile.markdownPath(for: draft),
      changedPaths: [profile.markdownPath(for: draft)],
      repositoryProvider: .github,
      repoOwner: "owner",
      repoName: "site",
      branchName: "main",
      targetBranch: "main",
      commitSHA: "abcdef1234567890"
    )
    store.setReleaseRecords([record])
    let entry = try XCTUnwrap(store.activeProfileReleaseLedger.entries.first)

    let reply = await store.sendReleaseRecoveryPackageToAI(for: entry)

    XCTAssertEqual(reply?.content, "恢复判断已生成。")
    XCTAssertEqual(store.selectedSection, .writing)
    XCTAssertTrue(store.isAIPublishingAssistantPresented)
    XCTAssertEqual(store.aiChatDraftID, draft.id)
    XCTAssertEqual(store.aiChatMessages.count, 2)
    XCTAssertTrue(store.aiChatMessages.first?.content.contains("[恢复包]") == true)
    XCTAssertTrue(store.aiChatMessages.first?.content.contains("线上提交失败") == true)
    XCTAssertTrue(store.aiChatMessages.first?.content.contains("abcdef12") == true)
    let requestFromTransport = await transport.capturedRequest()
    let capturedRequest = try XCTUnwrap(requestFromTransport)
    let body = try XCTUnwrap(capturedRequest.httpBody)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(payload["stream"] as? Bool, true)
  }

  func testStorePromotesGranularMetadataActionResultToSuggestionPanel() async throws {
    let responsePayload: [String: Any] = [
      "model": "local-test",
      "choices": [
        [
          "message": [
            "role": "assistant",
            "content": "#Mac，AI, Publishing; AI",
          ]
        ]
      ],
    ]
    let transport = RecordingAIChatTransport(
      data: try JSONSerialization.data(withJSONObject: responsePayload),
      statusCode: 200
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "local-test",
      requiresAPIKey: false
    )
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let result = await store.performAIAction(.suggestTags, draft: draft)

    XCTAssertEqual(result?.kind, .suggestTags)
    XCTAssertEqual(store.aiMetadataSuggestionDraftID, draft.id)
    XCTAssertEqual(store.aiMetadataSuggestion?.tags, ["Mac", "AI", "Publishing"])
    XCTAssertTrue(store.aiMetadataSuggestion?.titles.isEmpty == true)
    XCTAssertEqual(store.aiActionMessage, "AI 操作已完成。")
  }

  func testStoreKeepsPartialStreamingReplyWhenGenerationIsCanceled() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"部分回复"}}]}"#,
        "",
      ],
      streamFinishesWithCancellation: true
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)

    let reply = await store.sendAIChatMessage("打个招呼。", draft: draft)

    XCTAssertEqual(reply?.content, "部分回复")
    XCTAssertEqual(store.aiChatMessages.count, 2)
    XCTAssertEqual(store.aiChatMessages.last?.content, "部分回复")
    XCTAssertEqual(store.aiChatMessage, "AI 回复已停止。")
  }

  func testStoreRequiresExplicitManualConfirmationBeforeRetryingPartialReply() async throws {
    var authorizationDecisionCount = 0
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      authorizationDecisionCount += 1
      return .confirm
    }
    let transport = ScriptedAIChatStreamingTransport(
      attempts: [
        ScriptedAIChatStreamAttempt(
          lines: [#"data: {"choices":[{"delta":{"content":"部分回复"}}]}"#, ""],
          terminalError: .connectionLost
        ),
        ScriptedAIChatStreamAttempt(
          lines: [
            #"data: {"choices":[{"delta":{"content":"重新生成完成"},"finish_reason":"stop"}]}"#,
            "",
          ]
        ),
      ]
    )
    let client = AIChatCompletionClient(
      transport: transport,
      networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
        firstByteTimeout: 1,
        resourceTimeout: 2,
        maximumAutomaticRetryCount: 3,
        automaticRetryBaseDelay: 0,
        partialTextRecovery: .disabled
      )
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer { try? FileManager.default.removeItem(at: persistenceURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatKnowledgePolicy(.off)

    let partialReply = await store.sendAIChatMessage("请生成。", draft: draft)

    XCTAssertEqual(partialReply?.content, "部分回复")
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["请生成。", "部分回复"])
    var requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
    XCTAssertEqual(authorizationDecisionCount, 1)
    XCTAssertEqual(
      store.aiChatManualRetryState?.requiresDuplicateChargeConfirmation,
      true
    )
    XCTAssertTrue(store.aiChatMessage?.contains("重复计费") == true)

    let unconfirmedReply = await store.retryLastFailedAIChatReply(draft: draft)
    XCTAssertNil(unconfirmedReply)
    requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
    XCTAssertEqual(authorizationDecisionCount, 1)
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["请生成。", "部分回复"])

    let regeneratedReply = await store.ai.retryLastFailedChatReply(
      confirmingPossibleDuplicateCharge: true,
      draft: draft,
      expectedContextMode: .site
    )
    XCTAssertEqual(regeneratedReply?.content, "重新生成完成")
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["请生成。", "重新生成完成"])
    requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 2)
    XCTAssertEqual(authorizationDecisionCount, 2)
    XCTAssertNil(store.aiChatManualRetryState)
  }

  func testStoreRestoresTrailingAssistantsWhenLastRegenerationFails() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(#"{"error":"server"}"#.utf8),
      statusCode: 500,
      streamLines: [
        #"data: {"error":"server"}"#,
        "",
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    store.updateActiveProfile(profile)
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    let user = AIPublishingChatMessage(role: .user, content: "问题")
    let assistant = AIPublishingChatMessage(role: .assistant, content: "原回复")
    let originalMessages = [user, assistant]
    store.setAIChatMessages(originalMessages)

    let reply = await store.aiStore.regenerateLastAIChatReply(draft: draft)

    XCTAssertNil(reply)
    XCTAssertEqual(store.aiChatMessages, originalMessages)
    XCTAssertTrue(store.aiChatMessage?.contains("AI 讨论失败") == true)
  }

  func testFailedLastRegenerationRestoresItsConversationAfterSwitchingDrafts() async throws {
    let transport = RecordingAIChatTransport(
      data: Data(#"{"error":"server"}"#.utf8),
      statusCode: 500,
      streamLines: [
        #"data: {"error":"server"}"#,
        "",
      ],
      streamLineDelayNanoseconds: 100_000_000
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let client = AIChatCompletionClient(
      transport: transport,
      networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
        firstByteTimeout: 1,
        resourceTimeout: 2,
        maximumAutomaticRetryCount: 0,
        automaticRetryBaseDelay: 0
      )
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(client: client),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = streamingSupportedConfig(remoteAIConfig)
    store.updateActiveProfile(profile)
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    let secondDraft = ArticleDraft(
      siteProfileID: firstDraft.siteProfileID,
      title: "最后回复生成期间切换",
      slug: "last-regeneration-switch-target"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(firstDraft.id)
    store.prepareAIChat(for: firstDraft)
    let originalMessages = [
      AIPublishingChatMessage(role: .user, content: "原问题"),
      AIPublishingChatMessage(role: .assistant, content: "原回复"),
    ]
    store.setAIChatMessages(originalMessages)
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    let originalConversationID = try XCTUnwrap(
      store.aiStore.activeAIChatConversationID(for: firstDraft.id)
    )

    let regeneration = Task {
      await store.aiStore.regenerateLastAIChatReply(draft: firstDraft)
    }
    for _ in 0..<200 {
      if await transport.capturedRequestCount() > 0 {
        break
      }
      try await Task.sleep(for: .milliseconds(1))
    }

    XCTAssertTrue(store.isAIChatRunning)
    store.ai.selectChatDraft(secondDraft.id)
    let currentMessages = [
      AIPublishingChatMessage(role: .user, content: "切换后的对话仍保持原样")
    ]
    store.setAIChatMessages(currentMessages)
    store.aiStore.cacheCurrentAIChatSessionForAIStore()

    let reply = await regeneration.value

    XCTAssertNil(reply)
    XCTAssertEqual(store.aiChatDraftID, secondDraft.id)
    XCTAssertEqual(store.aiChatMessages, currentMessages)
    let restoredConversation = try XCTUnwrap(
      store.aiStore.aiChatConversations(for: firstDraft.id)
        .first { $0.id == originalConversationID }
    )
    XCTAssertEqual(restoredConversation.messages, originalMessages)
  }

  func testStoreRestoresAIChatMessagesWhenSwitchingBackToDraft() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    let secondDraft = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "第二篇",
      slug: "second"
    )
    let firstUser = AIPublishingChatMessage(role: .user, content: "第一篇的问题")
    let firstAssistant = AIPublishingChatMessage(role: .assistant, content: "第一篇的回复")
    let secondUser = AIPublishingChatMessage(role: .user, content: "第二篇的问题")

    store.prepareAIChat(for: firstDraft)
    store.setAIChatMessages([firstUser, firstAssistant])
    store.prepareAIChat(for: secondDraft)

    XCTAssertTrue(store.aiChatMessages.isEmpty)

    store.setAIChatMessages([secondUser])
    store.prepareAIChat(for: firstDraft)

    XCTAssertEqual(store.aiChatMessages.map(\.content), ["第一篇的问题", "第一篇的回复"])

    store.prepareAIChat(for: secondDraft)

    XCTAssertEqual(store.aiChatMessages.map(\.content), ["第二篇的问题"])
  }

  func testStoreRestoresAIChatSettingsWhenSwitchingBackToDraft() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    let secondDraft = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "第二篇",
      slug: "second"
    )

    store.prepareAIChat(for: firstDraft)
    store.setAIChatContextMode(.general)
    store.setAIChatKnowledgePolicy(.pinnedOnly)
    store.setAIChatModelGradeState(.custom)
    store.setAIChatSelectedModelState("first-custom-model")

    store.prepareAIChat(for: secondDraft)
    XCTAssertEqual(store.aiChatContextMode, .site)
    XCTAssertEqual(store.aiChatKnowledgePolicy, .automatic)
    XCTAssertEqual(store.aiChatModelGrade, .standard)
    XCTAssertEqual(store.aiChatSelectedModel, "")

    store.setAIChatContextMode(.site)
    store.setAIChatKnowledgePolicy(.off)
    store.setAIChatModelGradeState(.highQuality)
    store.setAIChatSelectedModelState("second-note")

    store.prepareAIChat(for: firstDraft)
    XCTAssertEqual(store.aiChatContextMode, .general)
    XCTAssertEqual(store.aiChatKnowledgePolicy, .pinnedOnly)
    XCTAssertEqual(store.aiChatModelGrade, .custom)
    XCTAssertEqual(store.aiChatSelectedModel, "first-custom-model")

    store.prepareAIChat(for: secondDraft)
    XCTAssertEqual(store.aiChatContextMode, .site)
    XCTAssertEqual(store.aiChatKnowledgePolicy, .off)
    XCTAssertEqual(store.aiChatModelGrade, .highQuality)
    XCTAssertEqual(store.aiChatSelectedModel, "second-note")
  }

  func testAIChatSessionStatePreparedTrimsCurrentConversation() {
    let activeMessages = (0..<5).map { index in
      AIPublishingChatMessage(role: .user, content: "active-\(index)")
    }
    let state = AIPublishingChatSessionState(messages: activeMessages)

    let prepared = state.prepared(maxMessagesPerConversation: 3)

    XCTAssertEqual(prepared.messages.map(\.content), ["active-2", "active-3", "active-4"])
  }

  func testPersistedAIChatStorageSupportsMoreThanLegacyTransientLimit() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: FileManager.default.temporaryDirectory
          .appendingPathComponent(UUID().uuidString)
          .appendingPathExtension("json")), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var drafts = [try XCTUnwrap(store.selectedDraft)]
    for _ in 0..<13 {
      store.createDraft()
      drafts.append(try XCTUnwrap(store.selectedDraft))
    }

    for (index, draft) in drafts.enumerated() {
      store.prepareAIChat(for: draft)
      store.setAIChatMessages([
        AIPublishingChatMessage(role: .user, content: "session-\(index)")
      ])
    }

    store.aiStore.cacheCurrentAIChatSessionForAIStore()

    XCTAssertEqual(store.aiConversations.count, drafts.count)
    XCTAssertEqual(
      store.aiStore.aiChatSessionState(for: drafts[0].id)?.messages.first?.content,
      "session-0"
    )
    XCTAssertEqual(
      store.aiStore.aiChatSessionState(for: drafts[13].id)?.messages.first?.content,
      "session-13"
    )
  }

  func testStorePersistsCurrentDraftAIChatConversationAcrossReloads() async throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.bodyMarkdown = """
      # 持久化 AI 对话

      普通正文段落。

      这个段落需要在重启后继续作为 AI 聚焦上下文。
      """
    store.updateDraft(draft)
    let user = AIPublishingChatMessage(role: .user, content: "请检查这篇文章。")
    let assistant = AIPublishingChatMessage(
      role: .assistant,
      content: "可以先补摘要。",
      model: "deepseek-v4-pro",
      contextMode: .general
    )

    store.prepareAIChat(for: draft)
    store.setAIChatMessages([user, assistant])
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    XCTAssertTrue(
      store.aiStore.renameAIChatConversation(
        try XCTUnwrap(store.aiStore.activeAIChatConversationID(for: draft.id)),
        title: "重启后继续的审稿会话"
      )
    )
    store.setAIChatContextMode(.general)
    store.setAIChatModelGradeState(.custom)
    store.setAIChatSelectedModelState("deepseek-v4-pro")
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    store.save()
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let reloadedDraft = try XCTUnwrap(reloaded.drafts.first { $0.id == draft.id })
    reloaded.prepareAIChat(for: reloadedDraft)

    let conversation = try XCTUnwrap(reloaded.aiStore.activeAIChatConversation())
    XCTAssertEqual(conversation.draftID, draft.id)
    XCTAssertEqual(reloaded.aiChatConversationTitle, "重启后继续的审稿会话")
    XCTAssertEqual(reloaded.aiChatMessages.map(\.id), [user.id, assistant.id])
    XCTAssertEqual(
      reloaded.aiChatMessages.map(\.content),
      ["请检查这篇文章。", "可以先补摘要。"]
    )
    XCTAssertEqual(reloaded.aiChatMessages.last?.model, "deepseek-v4-pro")
    XCTAssertEqual(reloaded.aiChatMessages.last?.contextMode, .general)
    XCTAssertEqual(reloaded.aiChatContextMode, .general)
    XCTAssertEqual(reloaded.aiChatModelGrade, .custom)
    XCTAssertEqual(reloaded.aiChatSelectedModel, "deepseek-v4-pro")
    XCTAssertEqual(
      reloaded.aiStore.activeAIChatConversationID(for: draft.id),
      conversation.id
    )
  }

  func testStartingNewConversationPreservesPreviousConversation() throws {
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatMessages([
      AIPublishingChatMessage(role: .user, content: "第一轮问题"),
      AIPublishingChatMessage(role: .assistant, content: "第一轮回答"),
    ])
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    XCTAssertTrue(
      store.aiStore.renameAIChatConversation(
        try XCTUnwrap(store.aiStore.activeAIChatConversationID(for: draft.id)),
        title: "临时对话"
      )
    )

    let originalConversationID = try XCTUnwrap(
      store.aiStore.activeAIChatConversationID(for: draft.id)
    )
    let newConversation = try XCTUnwrap(
      store.startNewAIChatConversation(draft: draft)
    )
    let conversations = store.aiStore.aiChatConversations(for: draft.id)
    let original = try XCTUnwrap(
      conversations.first { $0.id == originalConversationID }
    )

    XCTAssertEqual(conversations.count, 2)
    XCTAssertEqual(
      original.messages.map(\.content),
      ["第一轮问题", "第一轮回答"]
    )
    XCTAssertEqual(original.title, "临时对话")
    XCTAssertTrue(newConversation.messages.isEmpty)
    XCTAssertEqual(
      store.aiStore.activeAIChatConversationID(for: draft.id),
      newConversation.id
    )
    XCTAssertTrue(store.aiChatMessages.isEmpty)
    XCTAssertNil(store.aiChatConversationTitle)
    XCTAssertEqual(store.aiChatMessage, "已新建 AI 对话。")
  }

  func testStreamingReplyStaysWithOriginalDraftAfterSwitchingDrafts() async throws {
    let transport = ControlledAIChatStreamingTransport(
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"原文章"}}]}"#,
        "",
        #"data: {"choices":[{"delta":{"content":"回复"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
    defer {
      try? FileManager.default.removeItem(at: persistenceURL)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: testConsentDefaults)
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "gpt-4.1",
      requiresAPIKey: false
    )
    profile.aiProviderConfig = streamingSupportedConfig(profile.aiProviderConfig)
    store.updateActiveProfile(profile)
    let firstDraft = try XCTUnwrap(store.selectedDraft)
    let secondDraft = ArticleDraft(
      siteProfileID: store.activeProfile.id,
      title: "第二篇",
      slug: "second"
    )
    let secondMessage = AIPublishingChatMessage(role: .user, content: "第二篇还在编辑")

    let sendTask = Task {
      await store.sendAIChatMessage("检查第一篇。", draft: firstDraft)
    }
    defer { sendTask.cancel() }
    try await transport.waitForRequest(timeoutNanoseconds: 1_000_000_000)

    store.prepareAIChat(for: secondDraft)
    store.setAIChatMessages([secondMessage])
    await transport.releaseResponse()

    let reply = await sendTask.value

    XCTAssertEqual(reply?.content, "原文章回复")
    XCTAssertEqual(store.aiChatMessages.map(\.content), ["第二篇还在编辑"])

    store.prepareAIChat(for: firstDraft)
    XCTAssertEqual(store.aiChatMessages.map(\.role), [.user, .assistant])
    XCTAssertEqual(store.aiChatMessages[0].content, "检查第一篇。")
    XCTAssertEqual(store.aiChatMessages[1].content, "原文章回复")

    let requestFromTransport = await transport.capturedRequest()
    let capturedRequest = try XCTUnwrap(requestFromTransport)
    let requestBody = try XCTUnwrap(capturedRequest.httpBody)
    let requestText = try XCTUnwrap(String(data: requestBody, encoding: .utf8))
    XCTAssertTrue(requestText.contains("检查第一篇。"))
    XCTAssertFalse(requestText.contains("第二篇还在编辑"))
  }

  func testArticleKnowledgeSnapshotIsFrozenWhenUnrelatedDataChangesDuringAuthorization()
    async throws
  {
    let directory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkbenchArticleKnowledgeFreeze"
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = KnowledgeLibraryService(
      rootURL: directory.appendingPathComponent("knowledge", isDirectory: true)
    )
    _ = try await TestWorkbenchFactory.commitKnowledgeDocument(
      title: "蓝鲸航线资料",
      text: "BlueWhaleRoute 的首版研究结论应保持在本次授权后的请求中。",
      allowsRemoteAIUse: true,
      library: library
    )
    let transport = RecordingAIChatTransport(
      data: Data(),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"已完成"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let consentStore = AIDataSharingConsentStore(
      defaults: testConsentDefaults,
      storageKey: "AIDataSharingConsent.KnowledgeFreeze.\(UUID().uuidString)"
    )
    let config = streamingSupportedConfig(remoteAIConfig)
    consentStore.grant(for: config)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      knowledgeLibraryService: library,
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    await store.knowledge.reload()
    let draft = try XCTUnwrap(store.selectedDraft)
    var previewFingerprint: String?
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { preview in
      previewFingerprint = preview.fingerprint
      _ = try? await TestWorkbenchFactory.commitKnowledgeDocument(
        title: "无关资料",
        text: "这次授权窗口新增的无关资料不应进入已冻结上下文。",
        allowsRemoteAIUse: true,
        library: library
      )
      return .confirm
    }
    defer { AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil }

    let reply = await store.sendAIChatMessage("请解释 BlueWhaleRoute。", draft: draft)

    XCTAssertEqual(reply?.content, "已完成")
    XCTAssertNotNil(previewFingerprint)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 1)
    let recordedRequest = await transport.capturedRequest()
    let request = try XCTUnwrap(recordedRequest)
    let body = try XCTUnwrap(request.httpBody)
    let bodyText = try XCTUnwrap(String(data: body, encoding: .utf8))
    XCTAssertTrue(bodyText.contains("BlueWhaleRoute 的首版研究结论"))
    XCTAssertFalse(bodyText.contains("这次授权窗口新增的无关资料"))
  }

  func testArticleExplicitKnowledgeRevocationDuringAuthorizationPerformsZeroTransport()
    async throws
  {
    let directory = try TestWorkbenchFactory.temporaryDirectoryURL(
      prefix: "WorkbenchArticleExplicitKnowledgeRevocation"
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = KnowledgeLibraryService(
      rootURL: directory.appendingPathComponent("knowledge", isDirectory: true)
    )
    let documentID = try await TestWorkbenchFactory.commitKnowledgeDocument(
      title: "显式文章资料",
      text: "这段资料只在用户明确 @ 引用时进入文章对话。",
      allowsRemoteAIUse: true,
      library: library
    )
    let transport = RecordingAIChatTransport(data: Data(), statusCode: 200)
    let consentStore = AIDataSharingConsentStore(
      defaults: testConsentDefaults,
      storageKey: "AIDataSharingConsent.KnowledgeRevocation.\(UUID().uuidString)"
    )
    let config = streamingSupportedConfig(remoteAIConfig)
    consentStore.grant(for: config)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")
      ),
      knowledgeLibraryService: library,
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    await store.knowledge.reload()
    let draft = try XCTUnwrap(store.selectedDraft)
    store.prepareAIChat(for: draft)
    store.setAIChatKnowledgePolicy(.off)
    let reference = AIContextReference.knowledgeEntry(
      documentID: documentID,
      title: "显式文章资料",
      characterCount: 100
    )
    AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = { _ in
      try? library.setAllowsRemoteAIUse(false, documentID: documentID)
      return .confirm
    }
    defer { AIOutboundPayloadApprovalBroker.shared.testingDecisionProvider = nil }

    let reply = await store.sendAIChatMessage(
      "请仅根据这份资料回答。",
      draft: draft,
      contextReferences: [reference]
    )

    XCTAssertNil(reply)
    let requestCount = await transport.capturedRequestCount()
    XCTAssertEqual(requestCount, 0)
    XCTAssertEqual(store.aiChatMessage, "资料权限或版本已变化，本次未发送，请重新生成。")
  }

  private func aiTokenStoreForTest() -> KeychainTokenStore {
    KeychainTokenStore(
      service: "PSPMAIChatTests.\(UUID().uuidString.prefix(8))",
      accountPrefix: "ai-test",
      inMemory: true
    )
  }

  private func makeCredentialTOCTOUArticleStore(
    suffix: String, streaming: Bool = true
  ) -> (
    store: WorkbenchStore,
    transport: RecordingAIChatTransport,
    config: AIProviderConfig,
    consentStore: AIDataSharingConsentStore,
    persistenceURL: URL
  ) {
    let transport = RecordingAIChatTransport(
      data: Data(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#.utf8),
      statusCode: 200,
      streamLines: [
        #"data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}"#,
        "",
      ]
    )
    let base = AIProviderConfig(
      preset: .custom,
      baseURL: "https://api.openai.example/v1",
      model: "credential-toctou-model",
      requiresAPIKey: true
    )
    let config = streaming ? streamingSupportedConfig(base) : base
    let consentStore = AIDataSharingConsentStore(
      defaults: testConsentDefaults,
      storageKey: "AIDataSharingConsent.CredentialTOCTOU.\(suffix).\(UUID().uuidString)"
    )
    let persistenceURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIOutboundCredentialTOCTOU-\(suffix)-\(UUID().uuidString).json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      keychainTokenStore: aiTokenStoreForTest(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: consentStore
    )
    return (store, transport, config, consentStore, persistenceURL)
  }

  private func streamingSupportedConfig(
    _ base: AIProviderConfig, now: Date = Date()
  ) -> AIProviderConfig {
    var config = base
    let key = AIProviderCapabilityCacheKey(config: config)
    var evidence = config.capabilityProbeEvidence ?? [:]
    evidence[.streamingResponse] = AIProviderCapabilityProbeEvidence(
      key: key,
      capability: .streamingResponse,
      outcome: .supported,
      observedAt: now,
      expiresAt: now.addingTimeInterval(60)
    )
    config.capabilityProbeEvidence = evidence
    return config
  }
}
