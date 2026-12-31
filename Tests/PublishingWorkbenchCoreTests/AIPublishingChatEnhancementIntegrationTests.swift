import Foundation
import PublishingAICore
import XCTest

@testable import PublishingWorkbenchCore

final class AIPublishingChatEnhancementIntegrationTests: XCTestCase {
  private typealias ReplyPreparation =
    (AIPublishingChatMessage, AIPublishingChatRequest) -> AIPublishingChatMessage?

  func testProofreadReplyBecomesValidatedStructuredReview() throws {
    let draft = makeDraft(body: "错字")
    let request = AIPublishingChatRequest(
      draft: draft,
      profile: .defaultProfile,
      messages: [
        AIPublishingChatMessage(role: .user, content: "请帮我校对当前文章")
      ]
    )
    let json = """
      {"schemaVersion":1,"changes":[{"id":"c1","range":{"location":0,"length":2},"originalText":"错字","replacementText":"正字","reason":"修正用词","category":"spelling","confidence":0.9}]}
      """

    let prepared = try XCTUnwrap(
      AIPublishingChatStructuredEditService.prepareReply(
        AIPublishingChatMessage(role: .assistant, content: json),
        request: request
      )
    )

    XCTAssertEqual(prepared.structuredEditPayload?.document.changes.count, 1)
    XCTAssertEqual(
      prepared.structuredEditPayload?.sourceContentFingerprint,
      draft.repositoryContentFingerprint
    )
    XCTAssertNil(prepared.automationPlan)
    XCTAssertFalse(prepared.allowsDraftAppend)
  }

  func testSelectionRangesAreShiftedIntoWholeDraftCoordinates() throws {
    let body = "前文\nbad\n后文"
    let selected = "bad"
    let selectedRange = (body as NSString).range(of: selected)
    let draft = makeDraft(body: body)
    let request = AIPublishingChatRequest(
      draft: draft,
      profile: .defaultProfile,
      messages: [
        AIPublishingChatMessage(role: .user, content: "请帮我润色这段")
      ],
      editorSelection: ActiveEditorSelection(
        draftID: draft.id,
        range: selectedRange,
        selectedText: selected,
        bodyUTF16Count: (body as NSString).length
      )
    )
    let json = """
      {"schemaVersion":1,"changes":[{"id":"c1","range":{"location":0,"length":3},"originalText":"bad","replacementText":"better","reason":"表达更清晰","category":"clarity","confidence":0.8}]}
      """

    let prepared = try XCTUnwrap(
      AIPublishingChatStructuredEditService.prepareReply(
        AIPublishingChatMessage(role: .assistant, content: json),
        request: request
      )
    )

    XCTAssertEqual(
      prepared.structuredEditPayload?.document.changes.first?.range.location,
      selectedRange.location
    )
  }

  func testWholeArticleTranslationCreatesOnlyANewDraftPlan() throws {
    let draft = makeDraft(body: "# 标题\n\n正文")
    let request = AIPublishingChatRequest(
      draft: draft,
      profile: .defaultProfile,
      messages: [
        AIPublishingChatMessage(
          role: .user,
          content: "请帮我将当前文章全文翻译为英文，并创建关联新草稿"
        )
      ]
    )
    let json = """
      {"title":"Title","summary":"Summary","bodyMarkdown":"# Title\\n\\nBody","slug":"title-en"}
      """

    let prepared = try XCTUnwrap(
      AIPublishingChatTranslationDraftService.prepareReply(
        AIPublishingChatMessage(role: .assistant, content: json),
        request: request
      )
    )
    let plan = try XCTUnwrap(prepared.translationDraftPlan)

    XCTAssertEqual(plan.sourceDraftID, draft.id)
    XCTAssertNotEqual(plan.translatedDraft.id, draft.id)
    XCTAssertTrue(plan.translatedDraft.draft)
    XCTAssertEqual(plan.translatedDraft.status, .draft)
    XCTAssertNil(plan.translatedDraft.repositoryPath)
  }

  func testTranslationCannotMoveBodyPlaceholderIntoTitle() throws {
    let draft = makeDraft(body: "private fragment")
    var masked = draft
    var map = AIOutboundRedactionMap()
    let token = map.allocatePlaceholder(for: draft.bodyMarkdown)
    masked.bodyMarkdown = token
    let request = AIPublishingChatRequest(
      draft: masked, profile: .defaultProfile,
      messages: [.init(role: .user, content: "请帮我将当前文章全文翻译为英文，并创建关联新草稿")],
      unredactedBaselineDraft: draft, outboundRedactionState: .init(map: map))
    let reply = try XCTUnwrap(
      AIPublishingChatTranslationDraftService.prepareReply(
        .init(
          role: .assistant,
          content:
            #"{"title":"\#(token)","summary":"Summary","bodyMarkdown":"Body","slug":"test-en"}"#),
        request: request))
    XCTAssertNil(reply.translationDraftPlan)
  }

  func testNewMessageEnhancementsRemainBackwardCompatibleWithCodable() throws {
    let legacy = """
      {"id":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","role":"assistant","content":"ok","contextMode":"site","createdAt":0}
      """
    let message = try JSONDecoder().decode(
      AIPublishingChatMessage.self,
      from: Data(legacy.utf8)
    )

    XCTAssertTrue(message.contextReferences.isEmpty)
    XCTAssertNil(message.structuredEditPayload)
    XCTAssertNil(message.translationDraftPlan)
    XCTAssertFalse(message.isTruncated)
    XCTAssertTrue(message.allowsDraftAppend)
  }

  func testTruncationBlocksWellFormedStructuredEditAndTranslationPlans() throws {
    let draft = makeDraft(body: "错字")
    let cases: [(String, String, ReplyPreparation)] = [
      (
        "请帮我校对当前文章",
        #"{"schemaVersion":1,"changes":[{"id":"c1","range":{"location":0,"length":2},"originalText":"错字","replacementText":"正字","reason":"修正用词","category":"spelling","confidence":0.9}]}"#,
        AIPublishingChatStructuredEditService.prepareReply
      ),
      (
        "请帮我将当前文章全文翻译为英文，并创建关联新草稿",
        #"{"title":"Title","summary":"Summary","bodyMarkdown":"Body","slug":"title-en"}"#,
        AIPublishingChatTranslationDraftService.prepareReply
      ),
    ]
    for (prompt, content, prepare) in cases {
      let request = AIPublishingChatRequest(
        draft: draft, profile: .defaultProfile,
        messages: [AIPublishingChatMessage(role: .user, content: prompt)])
      let complete = try XCTUnwrap(
        prepare(
          AIPublishingChatMessage(role: .assistant, content: content), request))
      XCTAssertTrue(
        complete.structuredEditPayload != nil || complete.translationDraftPlan != nil, prompt)

      // Exercise a stale caller that still carries the plan built previously.
      var incomplete = complete
      incomplete.content = content
      incomplete.isTruncated = true
      let blocked = try XCTUnwrap(prepare(incomplete, request))
      XCTAssertTrue(blocked.isTruncated)
      XCTAssertEqual(blocked.content, content)
      XCTAssertNil(blocked.structuredEditPayload)
      XCTAssertNil(blocked.translationDraftPlan)
      XCTAssertNil(blocked.automationPlan)
      XCTAssertFalse(blocked.allowsDraftAppend)
    }
  }

  func testTruncationBlocksPlausibleBodyAndDirectMetadataCommands() throws {
    let draft = makeDraft(body: "# 标题\n\n足够完整的正文内容")
    let cases: [(String, String, ReplyPreparation)] = [
      ("请重新排版当前文章", draft.bodyMarkdown, AIPublishingChatReformatService.prepareReply),
      (
        "帮我生成摘要并写入文章", "这是一段足够完整的摘要，可以通过普通摘要校验。",
        AIPublishingChatDirectEditService.prepareReply
      ),
    ]
    for (prompt, content, prepare) in cases {
      let request = AIPublishingChatRequest(
        draft: draft, profile: .defaultProfile,
        messages: [AIPublishingChatMessage(role: .user, content: prompt)])
      let complete = try XCTUnwrap(
        prepare(
          AIPublishingChatMessage(role: .assistant, content: content), request))
      XCTAssertNotNil(complete.automationPlan, prompt)

      let truncated = try XCTUnwrap(
        prepare(
          AIPublishingChatMessage(role: .assistant, content: content, isTruncated: true), request))
      XCTAssertNil(truncated.automationPlan)
      XCTAssertEqual(truncated.content, content)
      XCTAssertFalse(truncated.allowsDraftAppend)
      XCTAssertNil(
        AIPublishingChatDraftApplicationService.applyAssistantMessage(
          truncated, to: draft, mode: .replaceBody))
    }
    let completeMessage = AIPublishingChatMessage(role: .assistant, content: "New body")
    XCTAssertEqual(
      AIPublishingChatDraftApplicationService.applyAssistantMessage(
        completeMessage, to: draft, mode: .replaceBody)?.draft.bodyMarkdown,
      completeMessage.content)
  }

  func testTruncationRoundTripsAndDisarmsPersistedPlans() throws {
    var truncated = AIPublishingChatMessage(role: .assistant, content: "Partial answer")
    truncated.isTruncated = true
    truncated.automationPlan = WorkbenchAutomationPlan(
      goal: "Stale plan", steps: [WorkbenchAutomationStep(command: .replaceBody)])
    let data = try JSONEncoder().encode(truncated)
    let restored = try JSONDecoder().decode(AIPublishingChatMessage.self, from: data)
    XCTAssertTrue(restored.isTruncated)
    XCTAssertEqual(restored.content, truncated.content)
    XCTAssertFalse(restored.allowsDraftAppend)
    XCTAssertNil(restored.automationPlan)
  }

  @MainActor
  func testTruncationPersistsForArticleAndGeneralChatOverBothTransports() async throws {
    for streaming in [false, true] {
      for general in [false, true] {
        let content = "Partial answer"
        let transport = RecordingAIChatTransport(
          data: try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": content], "finish_reason": "length"]],
            "usage": ["completion_tokens": 7],
          ]),
          statusCode: 200,
          streamLines: [
            #"data: {"choices":[{"delta":{"content":"Partial answer"}}]}"#, "",
            #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#, "",
            #"data: {"choices":[],"usage":{"completion_tokens":7}}"#, "",
            "data: [DONE]", "",
          ])
        let setup = try makeTruncationStore(transport: transport, streaming: streaming)
        let store = setup.store
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let conversationID =
          general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
        let message = await sendTruncationTestChat(store, generalConversationID: conversationID)
        let reply = try XCTUnwrap(message)
        XCTAssertTrue(reply.isTruncated)
        XCTAssertEqual(reply.content, content)
        XCTAssertEqual(reply.tokenUsage?.completionTokens, 7)
        XCTAssertFalse(reply.allowsDraftAppend)
        XCTAssertEqual(store.aiChatMessage, AIPublishingTruncationNotice.marker)
        let requests = await transport.capturedRequestCount()
        XCTAssertEqual(requests, 1)
        let request = await transport.capturedRequest()
        let body = try XCTUnwrap(request?.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(payload["stream"] as? Bool ?? false, streaming)
        XCTAssertTrue(store.flushPendingChanges())
        let snapshot = try XCTUnwrap(setup.persistence.load())
        let persisted = snapshot.aiConversations.flatMap(\.messages).first { $0.id == reply.id }
        XCTAssertEqual(persisted?.content, content)
        XCTAssertEqual(persisted?.isTruncated, true)
      }
    }
  }

  @MainActor
  func testTruncationBeforeContentDoesNotReplayEitherChatStream() async throws {
    for general in [false, true] {
      let transport = RecordingAIChatTransport(
        data: Data(), statusCode: 200,
        streamLines: [
          #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#, "",
          "data: [DONE]", "",
        ])
      let setup = try makeTruncationStore(transport: transport, streaming: true)
      let store = setup.store
      defer { try? FileManager.default.removeItem(at: setup.directory) }
      let conversationID =
        general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
      let reply = await sendTruncationTestChat(store, generalConversationID: conversationID)
      XCTAssertNil(reply)
      let requestCount = await transport.capturedRequestCount()
      XCTAssertEqual(requestCount, 1)
      XCTAssertTrue(
        store.aiChatMessage?.contains(
          AIChatCompletionClientError.outputLimitReachedBeforeContent.localizedDescription) == true)
      let messages =
        conversationID.flatMap { id in
          store.aiConversations.first(where: { $0.id == id })?.messages
        } ?? store.aiChatMessages
      XCTAssertEqual(messages.map(\.role), [.user])
      XCTAssertNil(store.aiChatManualRetryState)
      XCTAssertNil(store.aiStore.aiGeneralChatManualRetryState)
    }
  }

  @MainActor
  func testTruncationMarkerSurvivesStreamCancellationOrFailureAfterLimitEvent() async throws {
    let lines = [
      #"data: {"choices":[{"delta":{"content":"Partial answer"}}]}"#, "",
      #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#, "",
    ]
    for general in [false, true] {
      for cancelled in [false, true] {
        let cancelledTransport = RecordingAIChatTransport(
          data: Data(), statusCode: 200, streamLines: lines, streamFinishesWithCancellation: true)
        let failedTransport = ScriptedAIChatStreamingTransport(attempts: [
          ScriptedAIChatStreamAttempt(lines: lines, terminalError: .connectionLost)
        ])
        let transport: any AIChatStreamingTransport =
          cancelled
          ? cancelledTransport : failedTransport
        let setup = try makeTruncationStore(transport: transport, streaming: true)
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let store = setup.store
        let conversationID =
          general ? try XCTUnwrap(store.ai.startNewGeneralChatConversation()).id : nil
        let message = await sendTruncationTestChat(store, generalConversationID: conversationID)
        let reply = try XCTUnwrap(message)
        XCTAssertTrue(reply.isTruncated)
        XCTAssertEqual(reply.content, "Partial answer")
        XCTAssertFalse(reply.allowsDraftAppend)
        let requests =
          cancelled
          ? await cancelledTransport.capturedRequestCount()
          : await failedTransport.capturedRequestCount()
        XCTAssertEqual(requests, 1)
      }
    }
  }

  @MainActor
  func testTruncationDoesNotInstallActionMetadataOrReadyBatchResult() async throws {
    let content = "A plausible revised summary that must remain a partial result."
    let data = try JSONSerialization.data(withJSONObject: [
      "choices": [["message": ["content": content], "finish_reason": "length"]]
    ])
    let transport = RecordingAIChatTransport(data: data, statusCode: 200)
    let setup = try makeTruncationStore(transport: transport, streaming: false)
    defer { try? FileManager.default.removeItem(at: setup.directory) }
    let store = setup.store
    let siteID = store.activeProfileID
    let draft = ArticleDraft(siteProfileID: siteID, title: "Article", bodyMarkdown: "Main content")
    store.setDrafts([draft])
    store.selectDraft(draft.id)

    let result = await store.ai.performAction(.suggestSummary, draft: draft)
    let partial = try XCTUnwrap(result)
    XCTAssertTrue(partial.isTruncated)
    XCTAssertEqual(partial.content, content)
    XCTAssertNil(store.aiStore.aiMetadataSuggestion(for: draft.id))
    XCTAssertNil(AIPublishingMetadataActionSuggestionFactory.suggestion(from: partial))
    let complete = AIPublishingActionResult(kind: .suggestSummary, content: content)
    XCTAssertNotNil(AIPublishingMetadataActionSuggestionFactory.suggestion(from: complete))

    let batch = store.aiBatchMaintenance
    XCTAssertTrue(batch.create(draftIDs: [draft.id], operation: .summary, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while batch.runningSiteID != nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNil(batch.runningSiteID)
    XCTAssertEqual(batch.queue(for: siteID)?.readyCount, 0)
    let item = try XCTUnwrap(batch.queue(for: siteID)?.items.first)
    XCTAssertEqual(item.status, .failed)
    XCTAssertEqual(item.resultText, content)
    XCTAssertEqual(item.errorMessage, AIPublishingTruncationNotice.blockedEdit)
    XCTAssertFalse(batch.apply(itemID: item.id, siteProfileID: siteID))
    XCTAssertEqual(store.draft(for: draft.id)?.summary, draft.summary)
    let reopened = AIBatchMaintenanceStore(store: store)
    XCTAssertEqual(reopened.queue(for: siteID)?.items.first?.status, .failed)
    XCTAssertEqual(reopened.queue(for: siteID)?.items.first?.resultText, content)
    XCTAssertFalse(reopened.apply(itemID: item.id, siteProfileID: siteID))
  }

  @MainActor
  private func sendTruncationTestChat(
    _ store: WorkbenchStore,
    generalConversationID: UUID?
  ) async -> AIPublishingChatMessage? {
    if let generalConversationID {
      return await store.ai.sendGeneralChatMessage(
        "Explain actors", conversationID: generalConversationID)
    }
    return await store.ai.sendChatMessage("Explain actors", draft: store.selectedDraft)
  }

  @MainActor
  private func makeTruncationStore(
    transport: any AIChatStreamingTransport,
    streaming: Bool
  ) throws -> (store: WorkbenchStore, persistence: WorkbenchPersistence, directory: URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("AITruncation-\(UUID().uuidString)", isDirectory: true)
    let persistence = WorkbenchPersistence(
      fileURL: directory.appendingPathComponent("workbench.json"))
    let store = WorkbenchStore(
      persistence: persistence,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport))
    )
    var config = AIProviderConfig(
      preset: .custom, baseURL: "http://127.0.0.1:11434/v1",
      model: "truncation-test", requiresAPIKey: false)
    if streaming {
      let now = Date()
      config.capabilityProbeEvidence = [
        .streamingResponse: AIProviderCapabilityProbeEvidence(
          key: AIProviderCapabilityCacheKey(config: config), capability: .streamingResponse,
          outcome: .supported, observedAt: now, expiresAt: now.addingTimeInterval(300))
      ]
    }
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    return (store, persistence, directory)
  }

  private func makeDraft(body: String) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: SiteProfile.defaultProfile.id,
      title: "测试",
      slug: "test",
      bodyMarkdown: body,
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
  }
}
