import Foundation
import Observation
import PublishingKnowledgeCore
import XCTest

@testable import PublishingAICore
@testable import PublishingWorkbenchCore

@MainActor
final class AIBatchMaintenanceStoreTests: XCTestCase {
  private let summary = "这是一段根据文章内容生成的摘要，保留原文事实并说明主要内容。"

  private func makeStore(client: AIChatCompletionClient? = nil) throws -> WorkbenchStore {
    try makeIsolatedUtilityStore(client: client)
  }

  private func makeDrafts(store: WorkbenchStore, count: Int = 2) -> [ArticleDraft] {
    let drafts = (0..<count).map {
      ArticleDraft(
        siteProfileID: store.activeProfileID, title: "文章 \($0)", bodyMarkdown: "正文内容 \($0)")
    }
    store.setDrafts(drafts)
    return drafts
  }

  private func waitUntilIdle(_ batch: AIBatchMaintenanceStore) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while batch.runningSiteID != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNil(batch.runningSiteID)
  }

  func testObservationTracksQueueAndMessageChanges() throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store, count: 1)
    let batch = AIBatchMaintenanceStore(store: store)
    let didChange = expectation(description: "maintenance state invalidates its observer")

    withObservationTracking {
      _ = batch.queues
      _ = batch.message
    } onChange: {
      didChange.fulfill()
    }

    XCTAssertTrue(
      batch.create(
        draftIDs: [drafts[0].id], operation: .summary, siteProfileID: store.activeProfileID))
    wait(for: [didChange], timeout: 1)
    XCTAssertNotNil(batch.message)
  }

  func testPauseFinishesCurrentAndResumePreservesCompletedResults() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store)
    let siteID = store.activeProfileID
    let started = expectation(description: "first request")
    var continuation: CheckedContinuation<String, any Error>?
    var calls = 0
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in
      calls += 1
      if calls == 1 {
        return try await withCheckedThrowingContinuation {
          continuation = $0
          started.fulfill()
        }
      }
      return self.summary
    }
    XCTAssertTrue(
      batch.create(draftIDs: Set(drafts.map(\.id)), operation: .summary, siteProfileID: siteID))
    XCTAssertEqual(calls, 0)
    batch.start(siteProfileID: siteID)
    await fulfillment(of: [started], timeout: 2)
    batch.pause(siteProfileID: siteID)
    continuation?.resume(returning: summary)
    try await waitUntilIdle(batch)
    XCTAssertEqual(batch.queue(for: siteID)?.readyCount, 1)
    XCTAssertEqual(batch.queue(for: siteID)?.pendingCount, 1)
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)
    XCTAssertEqual(calls, 2)
    XCTAssertEqual(batch.queue(for: siteID)?.readyCount, 2)

    let reopened = AIBatchMaintenanceStore(store: store)
    XCTAssertEqual(reopened.queue(for: siteID)?.readyCount, 2)
    XCTAssertTrue(reopened.queue(for: siteID)?.isPaused == true)
  }

  func testChangedBodyAfterRequestRejectsResultAndCannotOverwriteDraft() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store, count: 1)
    let siteID = store.activeProfileID
    let batch = AIBatchMaintenanceStore(store: store) { _, draft, _ in
      var changed = draft
      changed.bodyMarkdown = "用户最新的正文内容"
      store.updateDraft(changed)
      return self.summary
    }
    XCTAssertTrue(
      batch.create(draftIDs: [drafts[0].id], operation: .summary, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)
    XCTAssertEqual(batch.queue(for: siteID)?.failedCount, 1)
    XCTAssertEqual(store.draft(for: drafts[0].id)?.summary, "")
    XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, "用户最新的正文内容")
  }

  func testDiscardingStaleResultAndRegeneratingOneItemRetainsOtherReadyResults() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store)
    let siteID = store.activeProfileID
    var calls = 0
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in
      calls += 1
      return self.summary
    }
    XCTAssertTrue(
      batch.create(draftIDs: Set(drafts.map(\.id)), operation: .summary, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)

    let stale = try XCTUnwrap(batch.queue(for: siteID)?.items.first)
    let retained = try XCTUnwrap(batch.queue(for: siteID)?.items.last)
    var changed = try XCTUnwrap(store.draft(for: stale.draftID))
    changed.bodyMarkdown = "用户更新后的正文"
    store.updateDraft(changed)

    XCTAssertTrue(batch.discardStaleResult(itemID: stale.id, siteProfileID: siteID))
    XCTAssertEqual(
      batch.queue(for: siteID)?.items.first(where: { $0.id == stale.id })?.status, .skipped)
    XCTAssertEqual(
      batch.queue(for: siteID)?.items.first(where: { $0.id == retained.id })?.status, .ready)
    XCTAssertTrue(batch.regenerate(itemID: stale.id, siteProfileID: siteID))
    try await waitUntilIdle(batch)

    XCTAssertEqual(calls, 3)
    XCTAssertEqual(
      batch.queue(for: siteID)?.items.first(where: { $0.id == stale.id })?.status, .ready)
    XCTAssertEqual(
      batch.queue(for: siteID)?.items.first(where: { $0.id == retained.id })?.status, .ready)
  }

  func testRegeneratingOneItemCapturesNewModelWithoutRelabelingRetainedReadyResult() async throws {
    let store = try makeStore()
    let initialModel = "initial-batch-model"
    let refreshedModel = "regenerated-item-model"
    var initialConnection = store.activeAIConnectionProfile
    initialConnection.config = AIProviderConfig(
      preset: .local, baseURL: "http://localhost:11434/v1", model: initialModel,
      requiresAPIKey: false)
    XCTAssertTrue(store.updateAIConnectionProfile(initialConnection))
    let drafts = makeDrafts(store: store)
    let siteID = store.activeProfileID
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in self.summary }
    XCTAssertTrue(
      batch.create(draftIDs: Set(drafts.map(\.id)), operation: .summary, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)

    let regenerated = try XCTUnwrap(batch.queue(for: siteID)?.items.first)
    let retained = try XCTUnwrap(batch.queue(for: siteID)?.items.last)
    XCTAssertEqual(regenerated.modelName, initialModel)
    XCTAssertEqual(retained.modelName, initialModel)

    var replacementConnection = store.activeAIConnectionProfile
    replacementConnection.config.model = refreshedModel
    XCTAssertTrue(store.updateAIConnectionProfile(replacementConnection))

    XCTAssertTrue(batch.regenerate(itemID: regenerated.id, siteProfileID: siteID))
    try await waitUntilIdle(batch)

    let queue = try XCTUnwrap(batch.queue(for: siteID))
    XCTAssertEqual(queue.items.first(where: { $0.id == regenerated.id })?.modelName, refreshedModel)
    XCTAssertEqual(queue.items.first(where: { $0.id == retained.id })?.modelName, initialModel)
    XCTAssertEqual(queue.items.first(where: { $0.id == retained.id })?.status, .ready)
    XCTAssertEqual(queue.displayModelName, CoreL10n.text("多个模型"))
  }

  func testSkippingPendingItemKeepsItOutOfTheLaterRun() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store)
    let siteID = store.activeProfileID
    var calls = 0
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in
      calls += 1
      return self.summary
    }
    XCTAssertTrue(
      batch.create(draftIDs: Set(drafts.map(\.id)), operation: .summary, siteProfileID: siteID))
    let skipped = try XCTUnwrap(batch.queue(for: siteID)?.items.first)
    XCTAssertTrue(batch.skip(itemID: skipped.id, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)

    XCTAssertEqual(calls, 1)
    XCTAssertEqual(
      batch.queue(for: siteID)?.items.first(where: { $0.id == skipped.id })?.status, .skipped)
    XCTAssertEqual(batch.queue(for: siteID)?.readyCount, 1)
  }

  func testRetryFailedDoesNotDispatchUntouchedPendingArticles() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store)
    let siteID = store.activeProfileID
    var calls = 0
    var batch: AIBatchMaintenanceStore!
    batch = AIBatchMaintenanceStore(store: store) { _, _, _ in
      calls += 1
      if calls == 1 {
        batch.pause(siteProfileID: siteID)
        throw AIBatchMaintenanceError.invalidResult
      }
      return self.summary
    }
    XCTAssertTrue(
      batch.create(draftIDs: Set(drafts.map(\.id)), operation: .summary, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)
    XCTAssertEqual(batch.queue(for: siteID)?.failedCount, 1)
    XCTAssertEqual(batch.queue(for: siteID)?.pendingCount, 1)
    batch.start(siteProfileID: siteID, retryFailed: true)
    try await waitUntilIdle(batch)
    XCTAssertEqual(calls, 2)
    XCTAssertEqual(batch.queue(for: siteID)?.readyCount, 1)
    XCTAssertEqual(batch.queue(for: siteID)?.pendingCount, 1)
  }

  func testApplyOnlyReviewedMetadataAndRetainsRecoveryVersion() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store, count: 1)
    let siteID = store.activeProfileID
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in
      "标题：不应应用的标题\nSlug: do-not-apply\n摘要：\(self.summary)\n标签：\n- 写作\n- 工程"
    }
    XCTAssertTrue(
      batch.create(draftIDs: [drafts[0].id], operation: .metadata, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)
    let item = try XCTUnwrap(batch.queue(for: siteID)?.items.first)
    XCTAssertEqual(store.draft(for: drafts[0].id)?.summary, "")
    XCTAssertTrue(batch.apply(itemID: item.id, siteProfileID: siteID))
    // Match the existing metadata parser's removal of trailing list punctuation.
    XCTAssertEqual(
      store.draft(for: drafts[0].id)?.summary, "这是一段根据文章内容生成的摘要，保留原文事实并说明主要内容")
    XCTAssertEqual(store.draft(for: drafts[0].id)?.tags, ["写作", "工程"])
    XCTAssertEqual(store.draft(for: drafts[0].id)?.title, drafts[0].title)
    XCTAssertEqual(store.draft(for: drafts[0].id)?.slug, drafts[0].slug)
    XCTAssertEqual(store.draft(for: drafts[0].id)?.bodyMarkdown, drafts[0].bodyMarkdown)
    XCTAssertTrue(
      store.draftVersions.contains { $0.draftID == drafts[0].id && $0.draft.summary.isEmpty })
    XCTAssertEqual(batch.queue(for: siteID)?.appliedCount, 1)
  }

  func testApplyRefusesDirtyEditorBufferAndChangedRules() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store, count: 1)
    let siteID = store.activeProfileID
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in self.summary }
    XCTAssertTrue(
      batch.create(draftIDs: [drafts[0].id], operation: .summary, siteProfileID: siteID))
    batch.start(siteProfileID: siteID)
    try await waitUntilIdle(batch)
    let item = try XCTUnwrap(batch.queue(for: siteID)?.items.first)
    let buffer = store.draftBodyEditorBuffer(for: drafts[0].id)
    _ = store.stageDraftBody("尚未保存的正文", for: drafts[0].id, baseRevision: buffer.revision)
    XCTAssertFalse(batch.isCurrent(item: item, siteProfileID: siteID))
    XCTAssertFalse(batch.apply(itemID: item.id, siteProfileID: siteID))
    XCTAssertTrue(store.draft(for: drafts[0].id)?.summary.isEmpty == true)
  }

  func testPrivateAndOtherSiteArticlesNeverEnterQueue() throws {
    let store = try makeStore()
    var drafts = makeDrafts(store: store)
    drafts[0].visibility = .private
    var otherProfile = SiteProfile.defaultProfile
    otherProfile.id = UUID()
    store.setProfiles(store.profiles + [otherProfile])
    let other = ArticleDraft(siteProfileID: otherProfile.id, title: "其它站点", bodyMarkdown: "不应发送")
    store.setDrafts(drafts + [other])
    let batch = AIBatchMaintenanceStore(store: store)
    XCTAssertTrue(
      batch.create(
        draftIDs: Set((drafts + [other]).map(\.id)), operation: .summary,
        siteProfileID: store.activeProfileID), batch.message ?? "")
    XCTAssertEqual(batch.queue(for: store.activeProfileID)?.items.map(\.draftID), [drafts[1].id])
  }

  func testMalformedPersistedQueueIsNotOverwritten() throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store, count: 1)
    let file = store.persistenceStore.persistence.fileURL.appendingPathExtension(
      "ai-maintenance.json")
    let corrupt = Data("incomplete file".utf8)
    try corrupt.write(to: file)
    let batch = AIBatchMaintenanceStore(store: store)
    XCTAssertNotNil(batch.message)
    XCTAssertFalse(
      batch.create(
        draftIDs: [drafts[0].id], operation: .summary, siteProfileID: store.activeProfileID))
    XCTAssertEqual(try Data(contentsOf: file), corrupt)
  }

  func testPromptBoundsAndReviewOnlyUsesNonPrivateSameSiteTargets() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "正文", bodyMarkdown: String(repeating: "文", count: 50_000))
    var hidden = ArticleDraft(siteProfileID: profile.id, title: "秘密文章名称", bodyMarkdown: "secret")
    hidden.visibility = .private
    let other = ArticleDraft(siteProfileID: UUID(), title: "其它站点名称", bodyMarkdown: "other")
    let messages = AIBatchMaintenanceService().messages(
      operation: .internalLinksReview, draft: draft, profile: profile,
      relatedDrafts: [hidden, other])
    let text = messages.compactMap { message -> String? in
      guard case .text(let text) = message.content else { return nil }
      return text
    }.joined()
    XCTAssertFalse(text.contains("秘密文章名称"))
    XCTAssertFalse(text.contains("其它站点名称"))
    XCTAssertTrue(text.contains("正文已截取"))
    XCTAssertFalse(text.contains(String(repeating: "文", count: 48_001)))
    XCTAssertTrue(text.contains(String(repeating: "文", count: 48_000)))
  }

  func testBatchMetadataAsksForArticleLanguageAndKeepsFieldLabels() {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Local previews",
      bodyMarkdown: "This article explains how to preview a static site before publishing.")
    let messages = AIBatchMaintenanceService().messages(
      operation: .metadata, draft: draft, profile: profile, relatedDrafts: [])
    let text = messages.compactMap { message -> String? in
      guard case .text(let text) = message.content else { return nil }
      return text
    }.joined()
    XCTAssertTrue(text.contains("主要语言为英语"))
    XCTAssertTrue(text.contains("摘要：后接"))
    XCTAssertTrue(text.contains("标签：后接"))
  }

  func testProductionRunnerUsesConfiguredTransportAndDoesNotApplyAutomatically() async throws {
    let payload: [String: Any] = [
      "choices": [["message": ["role": "assistant", "content": summary]]]
    ]
    let transport = RecordingAIChatTransport(
      data: try JSONSerialization.data(withJSONObject: payload), statusCode: 200)
    let store = try makeStore(client: AIChatCompletionClient(transport: transport))
    var connection = store.activeAIConnectionProfile
    connection.config = AIProviderConfig(
      preset: .local, baseURL: "http://localhost:11434/v1", model: "batch-test-model",
      requiresAPIKey: false)
    XCTAssertTrue(store.updateAIConnectionProfile(connection))
    let drafts = makeDrafts(store: store, count: 1)
    let batch = store.aiBatchMaintenance
    XCTAssertTrue(
      batch.create(
        draftIDs: [drafts[0].id], operation: .summary, siteProfileID: store.activeProfileID))
    batch.start(siteProfileID: store.activeProfileID)
    try await waitUntilIdle(batch)
    XCTAssertEqual(batch.queue(for: store.activeProfileID)?.readyCount, 1, batch.message ?? "")
    XCTAssertEqual(store.draft(for: drafts[0].id)?.summary, "")
    let request = await transport.capturedRequest()
    let body = try XCTUnwrap(request?.httpBody)
    let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    XCTAssertEqual(sent["model"] as? String, "batch-test-model")
    XCTAssertEqual(request?.url?.host, "localhost")
  }

  func testAuthorizationFailurePausesBeforeOtherArticlesAreDispatched() async throws {
    let store = try makeStore()
    let drafts = makeDrafts(store: store)
    var calls = 0
    let batch = AIBatchMaintenanceStore(store: store) { _, _, _ in
      calls += 1
      throw AIPublishingAssistantError.missingAPIKey
    }
    XCTAssertTrue(
      batch.create(
        draftIDs: Set(drafts.map(\.id)), operation: .summary, siteProfileID: store.activeProfileID))
    batch.start(siteProfileID: store.activeProfileID)
    try await waitUntilIdle(batch)
    XCTAssertEqual(calls, 1)
    XCTAssertEqual(batch.queue(for: store.activeProfileID)?.failedCount, 1)
    XCTAssertEqual(batch.queue(for: store.activeProfileID)?.pendingCount, 1)
    XCTAssertTrue(batch.queue(for: store.activeProfileID)?.isPaused == true)
  }
}

@MainActor
final class AIUtilityRequestLifecycleTests: XCTestCase {
  private enum Change: CaseIterable {
    case consent, master, key, endpoint, connection, legacyConfig, legacyConnection
    case articlePrivacy, relatedPrivacy
  }

  func testRSSRevalidatesBeforeFirstTransmission() async throws {
    try await exerciseChanges(batch: false)
  }

  func testBatchRevalidatesBeforeFirstTransmission() async throws {
    try await exerciseChanges(batch: true)
  }

  private func exerciseChanges(batch: Bool) async throws {
    for change in Change.allCases {
      if !batch, change == .articlePrivacy || change == .relatedPrivacy { continue }
      let transport = UtilityLifecycleTransport()
      let gate = UtilityAuthorizationGate(pauseAt: 1)
      let store = try makeIsolatedUtilityStore(
        client: makeClient(transport, gate: gate), remote: true)
      let task = Task { try await dispatch(store, batch: batch) }
      try await waitUntil { await gate.isWaiting }
      try changeState(change, store: store)
      await gate.release()
      do {
        _ = try await task.value
        XCTFail("Invalidated utility request completed: \(change)")
      } catch {
        XCTAssertTrue(error is CancellationError, "\(change): \(error)")
      }
      let calls = await transport.requestCount
      XCTAssertEqual(calls, 0, "\(change)")
      XCTAssertTrue(store.aiStore.aiRequests.isEmpty)
      XCTAssertFalse(store.isAIActionRunning)
    }
  }

  func testConsentStoreChangesBlockFirstSendWithoutCancellationNotification() async throws {
    for batch in [false, true] {
      let transport = UtilityLifecycleTransport()
      let gate = UtilityAuthorizationGate(pauseAt: 1)
      let store = try makeIsolatedUtilityStore(
        client: makeClient(transport, gate: gate), remote: true)
      let task = Task { try await dispatch(store, batch: batch) }
      try await waitUntil { await gate.isWaiting }
      store.aiStore.aiDataSharingConsentStore.revoke(for: store.activeAIConnectionProfile.config)
      await gate.release()
      do {
        _ = try await task.value
        XCTFail("Revoked grant was reused")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
      let calls = await transport.requestCount
      XCTAssertEqual(calls, 0)
    }
  }

  func testAuthorizedRSSAndBatchExplicitRetryStillSucceeds() async throws {
    for batch in [false, true] {
      let transport = UtilityLifecycleTransport(failFirst: true)
      let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
      do {
        _ = try await dispatch(store, batch: batch)
        XCTFail("Utility transport failure unexpectedly replayed automatically")
      } catch {
        guard case .networkFailure = error as? AIChatCompletionClientError else {
          return XCTFail("Unexpected first-attempt error: \(error)")
        }
      }
      let firstAttemptCount = await transport.requestCount
      XCTAssertEqual(firstAttemptCount, 1)
      let result = try await dispatch(store, batch: batch)
      XCTAssertFalse(result.isEmpty)
      let requests = await transport.requests
      XCTAssertEqual(requests.count, 2)
      XCTAssertEqual(requests[0].httpBody, requests[1].httpBody)
      XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
    }
  }

  func testExplicitUtilityRetryRequiresCurrentAuthorization() async throws {
    for batch in [false, true] {
      let transport = UtilityLifecycleTransport(failFirst: true)
      let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
      do {
        _ = try await dispatch(store, batch: batch)
        XCTFail("Utility failure unexpectedly replayed automatically")
      } catch {
        guard case .networkFailure = error as? AIChatCompletionClientError else {
          return XCTFail("Unexpected first-attempt error: \(error)")
        }
      }
      store.aiStore.revokeAIDataSharingConsent()
      do {
        _ = try await dispatch(store, batch: batch)
        XCTFail("Explicit retry reused a revoked grant")
      } catch {
        guard case .dataSharingConsentRequired = error as? AIPublishingAssistantError else {
          return XCTFail("Unexpected retry rejection: \(error)")
        }
      }
      let calls = await transport.requestCount
      XCTAssertEqual(calls, 1)
    }
  }

  func testRevocationRejectsNonCooperativeLateSuccessAndRegrantDoesNotReviveIt() async throws {
    for batch in [false, true] {
      let transport = UtilityLifecycleTransport(holdResponse: true)
      let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
      let task = Task { try await dispatch(store, batch: batch) }
      try await waitUntil { await transport.isWaiting }
      store.aiStore.revokeAIDataSharingConsent()
      XCTAssertTrue(store.aiStore.aiRequests.isEmpty)
      XCTAssertFalse(store.isAIActionRunning)
      store.aiStore.grantAIDataSharingConsent()
      await transport.release()
      do {
        _ = try await task.value
        XCTFail("Late success revived a revoked generation")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
    }
  }

  func testLegacyProfileEditsCancelPendingUtilityRequests() async throws {
    for change in [Change.legacyConfig, .legacyConnection] {
      for batch in [false, true] {
        let transport = UtilityLifecycleTransport(holdResponse: true)
        let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
        let task = Task { try await dispatch(store, batch: batch) }
        try await waitUntil { await transport.isWaiting }
        try changeState(change, store: store)
        XCTAssertTrue(store.aiStore.aiRequests.isEmpty)
        await transport.release()
        do {
          _ = try await task.value
          XCTFail("Legacy profile edit retained a stale result")
        } catch {
          XCTAssertTrue(error is CancellationError)
        }
      }
    }
  }

  func testRemoteDisableDoesNotCancelLocalUtilityRequests() async throws {
    for batch in [false, true] {
      let transport = UtilityLifecycleTransport(holdResponse: true)
      let store = try makeIsolatedUtilityStore(client: makeClient(transport))
      store.aiStore.setRemoteAIEnabled(true)
      let task = Task { try await dispatch(store, batch: batch) }
      try await waitUntil { await transport.isWaiting }
      store.aiStore.setRemoteAIEnabled(false)
      XCTAssertFalse(store.aiStore.aiRequests.isEmpty)
      await transport.release()
      let result = try await task.value
      XCTAssertFalse(result.isEmpty)
    }
  }

  func testBatchInvalidationPausesRemainingArticles() async throws {
    for change in Change.allCases {
      let transport = UtilityLifecycleTransport(holdResponse: true)
      let store = try makeIsolatedUtilityStore(
        client: makeClient(transport), remote: true)
      let batch = store.aiBatchMaintenance
      let siteID = store.activeProfileID
      XCTAssertTrue(
        batch.create(
          draftIDs: Set(store.drafts.map(\.id)), operation: .internalLinksReview,
          siteProfileID: siteID))
      batch.start(siteProfileID: siteID)
      try await waitUntil { await transport.isWaiting }
      try changeState(change, store: store)
      await transport.release()
      try await waitUntil { @MainActor in batch.runningSiteID == nil }
      let queue = try XCTUnwrap(batch.queue(for: siteID))
      XCTAssertTrue(queue.isPaused, "\(change)")
      XCTAssertEqual(queue.failedCount, 1, "\(change)")
      XCTAssertEqual(queue.pendingCount, 1, "\(change)")
      XCTAssertEqual(queue.readyCount, 0)
      let calls = await transport.requestCount
      XCTAssertEqual(calls, 1, "\(change)")
    }
  }

  func testBatchPrivacyChangeCancelsBeforeNonCooperativeResponseReturns() async throws {
    for change in [Change.articlePrivacy, .relatedPrivacy] {
      let transport = UtilityLifecycleTransport(holdResponse: true)
      let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
      let task = Task { try await dispatch(store, batch: true) }
      try await waitUntil { await transport.isWaiting }
      try changeState(change, store: store)
      try await waitUntil { @MainActor in store.aiStore.aiRequests.isEmpty }
      XCTAssertFalse(store.isAIActionRunning)
      await transport.release()
      do {
        _ = try await task.value
        XCTFail("Private article result retained")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
    }
  }

  func testRSSSameArticleRequestsDoNotCancelEachOther() async throws {
    let transport = UtilityLifecycleTransport(holdResponse: true)
    let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
    let first = Task { try await dispatch(store, batch: false) }
    let second = Task { try await dispatch(store, batch: false) }
    try await waitUntil { await transport.requestCount == 2 }
    XCTAssertEqual(store.aiStore.aiRequests.count, 2)
    await transport.release()
    let firstResult = try await first.value
    let secondResult = try await second.value
    XCTAssertFalse(firstResult.isEmpty)
    XCTAssertFalse(secondResult.isEmpty)
  }

  func testCallerCancellationInvalidatesBeforeNonCooperativeResponse() async throws {
    for batch in [false, true] {
      let transport = UtilityLifecycleTransport(holdResponse: true)
      let store = try makeIsolatedUtilityStore(client: makeClient(transport), remote: true)
      let task = Task { try await dispatch(store, batch: batch) }
      try await waitUntil { await transport.isWaiting }
      task.cancel()
      try await waitUntil { @MainActor in store.aiStore.aiRequests.isEmpty }
      await transport.release()
      do {
        _ = try await task.value
        XCTFail("Caller cancellation returned a usable result")
      } catch {
        XCTAssertTrue(error is CancellationError)
      }
    }
  }

  func testBatchTimestampOnlyChangePreservesExistingFingerprintContract() async throws {
    let transport = UtilityLifecycleTransport()
    let gate = UtilityAuthorizationGate(pauseAt: 1)
    let store = try makeIsolatedUtilityStore(
      client: makeClient(transport, gate: gate), remote: true)
    let task = Task { try await dispatch(store, batch: true) }
    try await waitUntil { await gate.isWaiting }
    var drafts = store.drafts
    drafts[0].updatedAt = drafts[0].updatedAt.addingTimeInterval(60)
    store.setDrafts(drafts)
    await gate.release()
    let result = try await task.value
    XCTAssertFalse(result.isEmpty)
    let calls = await transport.requestCount
    XCTAssertEqual(calls, 1)
  }

  func testRevocationUsesExactEndpointIdentityAcrossConnectionProfiles() throws {
    for sameEndpoint in [false, true] {
      let store = try makeIsolatedUtilityStore(remote: true)
      let first = store.activeAIConnectionProfile
      var otherConfig = first.config
      otherConfig.baseURL =
        sameEndpoint
        ? first.config.baseURL : "https://utility.example.invalid/team-b/v1"
      otherConfig.model = "other-model"
      store.aiStore.grantAIDataSharingConsent(for: otherConfig)
      let operation = try XCTUnwrap(
        store.aiStore.beginAIChatOperation(
          statusMessage: "Synthetic stream", target: .generalAIConversation(UUID())))
      _ = store.aiStore.bindAIChatAuthorization(
        operationID: operation, config: otherConfig, connectionID: UUID())
      defer { store.aiStore.finishAIChatOperation(operation) }
      store.aiStore.revokeAIDataSharingConsent(connectionProfileID: first.id)
      XCTAssertEqual(store.aiStore.aiChatCancellationRequested(), sameEndpoint)
      XCTAssertEqual(
        store.aiStore.aiDataSharingConsentStore.presentation(for: otherConfig).isGranted,
        !sameEndpoint)
    }
  }

  private func changeState(_ change: Change, store: WorkbenchStore) throws {
    switch change {
    case .consent: store.aiStore.revokeAIDataSharingConsent()
    case .master: store.aiStore.setRemoteAIEnabled(false)
    case .key: XCTAssertTrue(store.aiStore.saveAIAPIKey("rotated-fixture-key"))
    case .endpoint:
      var connection = store.activeAIConnectionProfile
      connection.config.baseURL = "https://utility.example.invalid/replaced/v1"
      XCTAssertTrue(store.updateAIConnectionProfile(connection))
    case .connection:
      let replacement = try XCTUnwrap(
        store.createAIConnectionProfile(named: "Other synthetic", preset: .local))
      store.selectAIConnectionProfile(replacement.id)
    case .legacyConfig:
      var profile = store.activeProfile
      profile.aiProviderConfig.model = "changed-legacy-model"
      store.updateActiveProfile(profile)
    case .legacyConnection:
      let replacement = try XCTUnwrap(
        store.createAIConnectionProfile(named: "Legacy replacement", preset: .local))
      var profile = store.activeProfile
      profile.aiConnectionProfileID = replacement.id
      profile.aiProviderConfig = replacement.config
      store.updateActiveProfile(profile)
    case .articlePrivacy, .relatedPrivacy:
      var draft = try XCTUnwrap(change == .articlePrivacy ? store.drafts.first : store.drafts.last)
      draft.visibility = .private
      store.updateDraft(draft)
    }
  }

  private func dispatch(_ store: WorkbenchStore, batch: Bool) async throws -> String {
    if batch {
      let result = try await store.aiStore.generateBatchMaintenance(
        operation: .internalLinksReview, draft: XCTUnwrap(store.drafts.first),
        profile: store.activeProfile)
      return result.content
    }
    return try await store.aiStore.translateRSSArticle(
      RSSArticle(
        id: "synthetic-rss", feedID: UUID(), title: "Synthetic source",
        link: URL(string: "https://source.example.invalid/article"),
        contentHTML: "<p>Fixture prose</p><pre><code>swift build</code></pre>"),
      target: .english
    ).translatedTitle
  }

  private func makeClient(
    _ transport: UtilityLifecycleTransport, gate: UtilityAuthorizationGate? = nil
  ) -> AIChatCompletionClient {
    let client = AIChatCompletionClient(
      transport: transport,
      networkRecoveryPolicy: AIChatNetworkRecoveryPolicy(
        firstByteTimeout: 10, resourceTimeout: 15, maximumAutomaticRetryCount: 1,
        automaticRetryBaseDelay: 0))
    return client.authorizingNonStreamingRequests { await gate?.arrive() }
  }

  private func waitUntil(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !(await condition()), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    let satisfied = await condition()
    XCTAssertTrue(satisfied, "Synthetic request did not reach the expected state")
    if !satisfied { throw URLError(.timedOut) }
  }
}

extension XCTestCase {
  @MainActor
  fileprivate func makeIsolatedUtilityStore(
    client: AIChatCompletionClient? = nil, remote: Bool = false
  ) throws -> WorkbenchStore {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "AIUtilityLifecycle")
    let suite = "AIUtilityLifecycle.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock {
      try? FileManager.default.removeItem(at: root)
      UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
    var profile = SiteProfile.defaultProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: remote ? .openAICompatible : .local,
      baseURL: remote ? "https://utility.example.invalid/team-a/v1" : "http://127.0.0.1:11434/v1",
      model: "synthetic-model", requiresAPIKey: remote)
    let drafts = (0..<2).map {
      ArticleDraft(
        siteProfileID: profile.id, title: "Synthetic \($0)", slug: "fixture-\($0)",
        bodyMarkdown: "Synthetic article \($0)")
    }
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: drafts, releaseRecords: [])
    let keychain = KeychainTokenStore.inMemoryAI()
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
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
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: client ?? AIChatCompletionClient(transport: UtilityLifecycleTransport())),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" })
    if remote {
      store.aiStore.grantAIDataSharingConsent(
        for: store.activeAIConnectionProfile.config, enablingRemoteAI: true)
      XCTAssertTrue(store.aiStore.saveAIAPIKey("fixture-key"))
    }
    return store
  }
}

private actor UtilityAuthorizationGate {
  private let pauseAt: Int
  private var count = 0
  private var continuation: CheckedContinuation<Void, Never>?
  var isWaiting: Bool { continuation != nil }
  init(pauseAt: Int) { self.pauseAt = pauseAt }
  func arrive() async {
    count += 1
    if count == pauseAt {
      await withCheckedContinuation { continuation = $0 }
    }
  }
  func release() {
    continuation?.resume()
    continuation = nil
  }
}

private actor UtilityLifecycleTransport: AIChatTransport {
  private let failFirst: Bool
  private let holdResponse: Bool
  private var continuations: [CheckedContinuation<Void, Never>] = []
  private(set) var requests: [URLRequest] = []
  var requestCount: Int { requests.count }
  var isWaiting: Bool { !continuations.isEmpty }
  init(failFirst: Bool = false, holdResponse: Bool = false) {
    self.failFirst = failFirst
    self.holdResponse = holdResponse
  }
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    if failFirst && requests.count == 1 { throw URLError(.networkConnectionLost) }
    if holdResponse { await withCheckedContinuation { continuations.append($0) } }
    let content =
      "{\"title\":\"Synthetic translation\",\"content_html\":\"<p>Translated fixture</p>\"}"
    let body = try JSONSerialization.data(withJSONObject: [
      "choices": [["message": ["role": "assistant", "content": content]]]
    ])
    let url = try XCTUnwrap(request.url)
    let response = try XCTUnwrap(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (body, response)
  }
  func release() {
    let waiting = continuations
    continuations = []
    for continuation in waiting { continuation.resume() }
  }
}

@MainActor
final class WorkspaceBackgroundPersistenceTests: XCTestCase {
  func testBackgroundEstimateCountsOnlySelectedFrozenInputs() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPressSyntheticEstimate-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(repeating: 1, count: 123).write(to: root.appendingPathComponent("synthetic.bin"))
    let result = try await Task.detached {
      try WorkbenchBackupSourceAdapter.estimate(
        snapshot: nil, retiredURL: root, knowledgeURL: root, rssURL: nil,
        history: nil, fileManager: .default)
    }.value
    XCTAssertEqual(result, 123, "The unselected retired archive must not be counted")
  }

  func testCancelledEstimateStopsBeforeFilesystemTraversal() async throws {
    let root = URL(fileURLWithPath: "/synthetic-path-not-read")
    let worker = Task.detached {
      withUnsafeCurrentTask { $0?.cancel() }
      return try WorkbenchBackupSourceAdapter.estimate(
        snapshot: nil, retiredURL: root, knowledgeURL: root, rssURL: nil,
        history: nil, fileManager: .default)
    }
    do {
      _ = try await worker.value
      XCTFail("Cancellation must stop estimation")
    } catch is CancellationError {
    }
  }
}
