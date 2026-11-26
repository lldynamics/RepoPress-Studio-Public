import Foundation
import PublishingAICore
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

final class AIBatchMaintenanceQueueTests: XCTestCase {
  private func makeQueue(_ count: Int = 3) -> AIBatchMaintenanceQueue {
    AIBatchMaintenanceQueue(
      siteProfileID: UUID(), operation: .summary, modelName: "test-model",
      items: (0..<count).map {
        AIBatchMaintenanceItem(draftID: UUID(), draftTitle: "文章\($0)", sourceFingerprint: "fp\($0)")
      }
    )
  }

  func testBeginCompleteAndResumePreserveReadyWork() {
    var queue = makeQueue()
    let first = queue.beginNext()!
    queue.complete(id: first.id, resultText: "摘要")
    queue.pause()
    XCTAssertNil(queue.beginNext())
    queue.resume()
    XCTAssertEqual(queue.items.first?.status, .ready)
    XCTAssertEqual(queue.beginNext()?.draftTitle, "文章1")
  }

  func testMixedModelsIncludeLegacyItemsWithoutPerItemModel() {
    var queue = makeQueue(2)
    queue.items[0].modelName = "new-model"
    XCTAssertNil(queue.items[1].modelName)
    XCTAssertEqual(queue.displayModelName, CoreL10n.text("多个模型"))
    queue.items[0].modelName = "test-model"
    XCTAssertEqual(queue.displayModelName, "test-model")
  }

  func testRetryFailedOnlyRetriesFailedItems() {
    var queue = makeQueue()
    let first = queue.beginNext()!
    queue.complete(id: first.id, resultText: "保留")
    let second = queue.beginNext()!
    queue.fail(id: second.id, message: "超时")
    queue.retryFailed()
    XCTAssertEqual(queue.items[0].status, .ready)
    XCTAssertEqual(queue.items[0].resultText, "保留")
    XCTAssertEqual(queue.items[1].status, .pending)
    XCTAssertNil(queue.items[1].errorMessage)
  }

  func testDuplicateDraftsAndCapPreserveFirstOccurrenceOrder() {
    let duplicateID = UUID()
    let items = (0..<305).map { index in
      AIBatchMaintenanceItem(
        draftID: index == 4 ? duplicateID : (index == 0 ? duplicateID : UUID()),
        draftTitle: "\(index)", sourceFingerprint: "\(index)")
    }
    let queue = AIBatchMaintenanceQueue(
      siteProfileID: UUID(), operation: .tags, modelName: "m", items: items)
    XCTAssertEqual(queue.items.count, AIBatchMaintenanceQueue.maximumItemCount)
    XCTAssertEqual(queue.items.count, 300)
    XCTAssertEqual(queue.items.first?.draftID, duplicateID)
    XCTAssertEqual(queue.items[1].draftTitle, "1")
    XCTAssertFalse(queue.items.dropFirst().contains { $0.draftID == duplicateID })
  }

  func testRecoveryRequeuesRunningAndPausesQueue() {
    var queue = makeQueue()
    let item = queue.beginNext()!
    queue.recoverInterrupted()
    XCTAssertTrue(queue.isPaused)
    XCTAssertEqual(queue.items.first(where: { $0.id == item.id })?.status, .pending)
    XCTAssertNil(queue.beginNext())
  }

  func testLegacyItemWithoutModelNameDecodesAndUsesQueueModel() throws {
    let queue = AIBatchMaintenanceQueue(
      siteProfileID: UUID(), operation: .summary, modelName: "legacy-model",
      items: [
        AIBatchMaintenanceItem(
          draftID: UUID(), draftTitle: "旧文章", sourceFingerprint: "legacy-fingerprint",
          modelName: "old-item-model")
      ]
    )
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: try JSONEncoder().encode(queue)) as? [String: Any]
    )
    object.removeValue(forKey: "executionBackend")
    var items = try XCTUnwrap(object["items"] as? [[String: Any]])
    items[0].removeValue(forKey: "modelName")
    object["items"] = items
    let legacyData = try JSONSerialization.data(withJSONObject: object)

    let decoded = try JSONDecoder().decode(AIBatchMaintenanceQueue.self, from: legacyData)

    XCTAssertEqual(decoded.executionBackend, .configuredProvider)
    XCTAssertNil(decoded.items[0].modelName)
    XCTAssertEqual(decoded.displayModelName, "legacy-model")
  }

  func testLateCompletionIsIgnoredAndProgressCountsAreUseful() throws {
    var queue = makeQueue(2)
    let item = try XCTUnwrap(queue.beginNext())
    queue.skip(id: item.id)
    queue.complete(id: item.id, resultText: "late")
    XCTAssertEqual(queue.items[0].status, .skipped)
    XCTAssertEqual(queue.skippedCount, 1)
    XCTAssertEqual(queue.pendingCount, 1)
    XCTAssertEqual(queue.progressFraction, 0.5)
  }

  func testCodableRoundTripPreservesQueueState() throws {
    var queue = makeQueue()
    let item = queue.beginNext()!
    queue.complete(id: item.id, resultText: "摘要")
    queue.pause()
    let decoded = try JSONDecoder().decode(
      AIBatchMaintenanceQueue.self, from: JSONEncoder().encode(queue))
    XCTAssertEqual(decoded, queue)
  }
}

@MainActor
final class AIBatchMaintenancePersistenceTests: XCTestCase {
  func testBackgroundSaveAcknowledgesDurableSnapshotAndPreservesNewerSyncWrite() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPressSyntheticPersistence-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("batch.json")
    let writer = AIBatchMaintenancePersistence()
    var queue = AIBatchMaintenanceQueue(
      siteProfileID: UUID(), operation: .summary, modelName: "synthetic", items: [])
    try await writer.saveInBackground([queue], to: file)
    let first = try JSONDecoder().decode(
      [AIBatchMaintenanceQueue].self, from: Data(contentsOf: file))
    XCTAssertEqual(first, [queue])
    queue.pause()
    try writer.save([queue], to: file)
    let last = try JSONDecoder().decode(
      [AIBatchMaintenanceQueue].self, from: Data(contentsOf: file))
    XCTAssertEqual(last, [queue])
  }

  func testQueuedOldSnapshotCannotOverwriteNewerSynchronousWrite() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPressSyntheticOrdering-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("batch.json")
    let writer = AIBatchMaintenancePersistence()
    var old = AIBatchMaintenanceQueue(
      siteProfileID: UUID(), operation: .summary, modelName: "synthetic", items: [])
    let receipt = writer.enqueueSave([old], to: file)
    old.pause()
    // The old asynchronous write is still unacknowledged. This newer write
    // must be ordered after it, even though we have not awaited the receipt.
    try writer.save([old], to: file)
    for try await _ in receipt {}
    let persisted = try JSONDecoder().decode(
      [AIBatchMaintenanceQueue].self, from: Data(contentsOf: file))
    XCTAssertEqual(persisted, [old])
  }

  func testBackgroundWriteFailureIsReported() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepoPressSyntheticPersistence-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("synthetic blocker".utf8).write(to: root)
    do {
      try await AIBatchMaintenancePersistence().saveInBackground(
        [], to: root.appendingPathComponent("batch.json"))
      XCTFail("A failed write must not acknowledge durable progress")
    } catch {
      XCTAssertEqual(try Data(contentsOf: root), Data("synthetic blocker".utf8))
    }
  }

}

final class AIUsageLedgerServiceTests: XCTestCase {
  func testLedgerPersistsAppendsAndClearsWithoutTouchingDefaultRoot() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("AIUsageLedgerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: tempDir) } catch {}
    }

    let workbenchURL = tempDir.appendingPathComponent("workbench.json")
    let ledgerURL = AIUsageLedgerService.ledgerFileURL(forWorkbenchFileURL: workbenchURL)
    let service = AIUsageLedgerService()

    XCTAssertTrue(service.loadRecords(from: ledgerURL).isEmpty)

    let record = AIUsageRecord(
      timestamp: Date(timeIntervalSince1970: 1_750_000_000),
      modelID: "gpt-4o-mini",
      operationKind: .batchMaintenance,
      promptTokens: 2_000,
      completionTokens: 400
    )
    try service.appendRecord(record, to: ledgerURL)
    let loaded = service.loadRecords(from: ledgerURL)
    XCTAssertEqual(loaded.count, 1)
    XCTAssertEqual(loaded[0].totalTokens, 2_400)
    XCTAssertEqual(loaded[0].modelID, "gpt-4o-mini")

    try service.clearRecords(at: ledgerURL)
    XCTAssertTrue(service.loadRecords(from: ledgerURL).isEmpty)
  }

  func testSummarizeAggregatesConversationsAndAdditionalRecordsAcrossTimeWindows() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let now = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)))
    let fiveDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -5, to: now))
    let sixtyDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -60, to: now))

    let todayMessage = AIPublishingChatMessage(
      role: .assistant,
      content: "Reply 1",
      model: "gpt-4o",
      tokenUsage: AIChatTokenUsage(promptTokens: 1_000, completionTokens: 500, totalTokens: 1_500),
      createdAt: now
    )
    let oldMessage = AIPublishingChatMessage(
      role: .assistant,
      content: "Reply 2",
      model: "gpt-4o-mini",
      tokenUsage: AIChatTokenUsage(
        promptTokens: 4_000, completionTokens: 1_000, totalTokens: 5_000),
      createdAt: sixtyDaysAgo
    )
    let conversation = AIConversation(
      scope: .general,
      messages: [todayMessage, oldMessage],
      selectedModel: "gpt-4o"
    )
    let recentBatchRecord = AIUsageRecord(
      timestamp: fiveDaysAgo,
      modelID: "gpt-4o",
      operationKind: .batchMaintenance,
      promptTokens: 2_000,
      completionTokens: 500
    )

    let summary = AIUsageLedgerService().summarize(
      conversations: [conversation],
      additionalRecords: [recentBatchRecord],
      now: now,
      calendar: calendar
    )

    XCTAssertEqual(summary.today.requestCount, 1)
    XCTAssertEqual(summary.today.totalTokens, 1_500)
    XCTAssertEqual(summary.last30Days.requestCount, 2)
    XCTAssertEqual(summary.last30Days.totalTokens, 4_000)
    XCTAssertEqual(summary.allTime.requestCount, 3)
    XCTAssertEqual(summary.allTime.totalTokens, 9_000)
    XCTAssertEqual(summary.byModel.first?.modelID, "gpt-4o-mini")
    XCTAssertEqual(summary.byModel.first?.totalTokens, 5_000)
    XCTAssertGreaterThan(summary.allTime.estimatedCostUSD, 0)
  }

  func testBatchMaintenanceCostEstimatorComputesTokensCostAndTruncationCount() {
    let profile = SiteProfile.defaultProfile
    var shortDraft = ArticleDraft.empty(profile: profile)
    shortDraft.title = "Short Post"
    shortDraft.bodyMarkdown = "This is a concise draft about Swift 6 concurrency."

    var mediumDraft = ArticleDraft.empty(profile: profile)
    mediumDraft.title = "Medium Post"
    mediumDraft.bodyMarkdown = String(repeating: "m", count: 30_000)

    var longDraft = ArticleDraft.empty(profile: profile)
    longDraft.title = "Long Post"
    longDraft.bodyMarkdown = String(repeating: "a", count: 50_000)

    let pricedEstimate = AIBatchMaintenanceCostEstimator().estimate(
      drafts: [shortDraft, mediumDraft, longDraft],
      operation: .metadata,
      profile: profile,
      modelID: "gpt-4o-mini"
    )
    XCTAssertEqual(pricedEstimate.articleCount, 3)
    XCTAssertEqual(pricedEstimate.truncatedArticleCount, 1)
    XCTAssertGreaterThan(pricedEstimate.estimatedInputTokens, 1_000)
    XCTAssertEqual(pricedEstimate.estimatedOutputTokensLow, 540)
    XCTAssertEqual(pricedEstimate.estimatedOutputTokensHigh, 1_260)
    XCTAssertTrue(pricedEstimate.hasPricingMetadata)
    XCTAssertNotNil(pricedEstimate.estimatedCostUSDLow)
    XCTAssertNotNil(pricedEstimate.estimatedCostUSDHigh)

    let onDeviceEstimate = AIBatchMaintenanceCostEstimator().estimate(
      drafts: [shortDraft, mediumDraft],
      operation: .summary,
      profile: profile,
      modelID: AppleFoundationModelService.modelIdentifier,
      maximumBodyCharacters: WorkbenchAIStore.appleFoundationMaximumBodyCharacters
    )
    XCTAssertEqual(onDeviceEstimate.truncatedArticleCount, 1)
    XCTAssertEqual(onDeviceEstimate.estimatedCostUSDLow, 0)
    XCTAssertEqual(onDeviceEstimate.estimatedCostUSDHigh, 0)

    let unpricedEstimate = AIBatchMaintenanceCostEstimator().estimate(
      drafts: [shortDraft],
      operation: .summary,
      profile: profile,
      modelID: "custom-internal-model-v1"
    )
    XCTAssertFalse(unpricedEstimate.hasPricingMetadata)
    XCTAssertNil(unpricedEstimate.estimatedCostUSDLow)
  }

  @MainActor
  func testAppleFoundationModelsGeneratesMetadataForPrivateDraftAndLogsZeroCostUsage() async throws
  {
    struct StubFoundationGenerator: AppleFoundationTextGenerating {
      let status: AppleFoundationModelAvailability
      let output: String
      func availability() -> AppleFoundationModelAvailability { status }
      func generateText(prompt: String, systemInstructions: String?) async throws -> String {
        output
      }
    }

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("AppleFMTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: tempDir) } catch {}
    }

    let suiteName = "AppleFMTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let workbenchURL = tempDir.appendingPathComponent("workbench.json")
    let aiKeychain = KeychainTokenStore(
      service: "test.ai.\(UUID().uuidString)", accountPrefix: "ai", inMemory: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: workbenchURL),
      safeMode: true,
      freshWorkspaceSeedPolicy: .blank,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: tempDir.appendingPathComponent("KnowledgeLibrary", isDirectory: true),
        allowsCloudTransfers: false
      ),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: tempDir.appendingPathComponent("ManagedAttachments", isDirectory: true)),
      rssReaderFileURL: tempDir.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: tempDir.appendingPathComponent("Backups", isDirectory: true),
      keychainTokenStore: aiKeychain,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeychain,
        localFileURL: tempDir.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: KeychainTokenStore(
        service: "test.repo.\(UUID().uuidString)", accountPrefix: "repo", inMemory: true),
      deploymentTokenStore: KeychainTokenStore(
        service: "test.deploy.\(UUID().uuidString)", accountPrefix: "deploy", inMemory: true),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { NewArticleFrontMatterPreset.recommended }
    )

    var privateDraft = store.createDraftWithContent(
      title: "私密日记：Swift 6 架构反思",
      bodyMarkdown: "这是一篇仅供自己阅读的私密文章，讨论本地优先架构与端侧推理的安全边界。"
    )
    privateDraft.visibility = .private
    store.updateDraft(privateDraft)

    let stub = StubFoundationGenerator(
      status: .available,
      output: "摘要：本文回顾了本地优先架构下端侧模型处理私密文稿的安全边界与实践。\n标签：\n本地优先\n端侧模型\nSwift 6"
    )
    let result = await store.ai.generateArticleInfoWithAppleFoundationModel(
      draft: privateDraft,
      fields: [.summary, .tags],
      generator: stub
    )

    let unwrapped = try XCTUnwrap(result)
    XCTAssertEqual(unwrapped.model, AppleFoundationModelService.modelIdentifier)
    XCTAssertNotNil(unwrapped.metadataSuggestionReviewID)

    let records = AIUsageLedgerService().loadRecords(from: store.aiUsageLedgerFileURL)
    XCTAssertEqual(records.count, 1)
    XCTAssertEqual(records[0].operationKind, .metadataSuggestion)
    XCTAssertEqual(records[0].modelID, AppleFoundationModelService.modelIdentifier)
    XCTAssertEqual(records[0].estimatedCostUSD, 0)
    XCTAssertGreaterThan(records[0].totalTokens, 0)

    // Also verify explicit non-chat usage recording with provider token counts.
    store.aiStore.recordNonChatUsage(
      modelID: "gpt-4o-mini",
      operationKind: .batchMaintenance,
      tokenUsage: AIChatTokenUsage(promptTokens: 1_200, completionTokens: 300, totalTokens: 1_500)
    )
    let updatedRecords = AIUsageLedgerService().loadRecords(from: store.aiUsageLedgerFileURL)
    XCTAssertEqual(updatedRecords.count, 2)
    XCTAssertEqual(updatedRecords[1].operationKind, .batchMaintenance)
    XCTAssertEqual(updatedRecords[1].totalTokens, 1_500)
    XCTAssertGreaterThan(updatedRecords[1].estimatedCostUSD ?? 0, 0)
  }

  @MainActor
  func testAppleFoundationModelsSupportsTitlesRSSSummaryAndOnDeviceBatchMaintenance() async throws {
    struct StubFoundationGenerator: AppleFoundationTextGenerating {
      let status: AppleFoundationModelAvailability
      let output: String
      func availability() -> AppleFoundationModelAvailability { status }
      func generateText(prompt: String, systemInstructions: String?) async throws -> String {
        output
      }
    }

    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("AppleFMExpandedTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: tempDir) } catch {}
    }

    let suiteName = "AppleFMExpandedTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let workbenchURL = tempDir.appendingPathComponent("workbench.json")
    let aiKeychain = KeychainTokenStore(
      service: "test.ai.\(UUID().uuidString)", accountPrefix: "ai", inMemory: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: workbenchURL),
      safeMode: true,
      freshWorkspaceSeedPolicy: .blank,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: tempDir.appendingPathComponent("KnowledgeLibrary", isDirectory: true),
        allowsCloudTransfers: false
      ),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: tempDir.appendingPathComponent("ManagedAttachments", isDirectory: true)),
      rssReaderFileURL: tempDir.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: tempDir.appendingPathComponent("Backups", isDirectory: true),
      keychainTokenStore: aiKeychain,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeychain,
        localFileURL: tempDir.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: KeychainTokenStore(
        service: "test.repo.\(UUID().uuidString)", accountPrefix: "repo", inMemory: true),
      deploymentTokenStore: KeychainTokenStore(
        service: "test.deploy.\(UUID().uuidString)", accountPrefix: "deploy", inMemory: true),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { NewArticleFrontMatterPreset.recommended }
    )

    var profile = store.activeProfile
    profile.defaultTags = ["Swift", "本地优先"]
    store.updateActiveProfile(profile)

    var privateDraft = store.createDraftWithContent(
      title: "",
      bodyMarkdown: "深入拆解如何在离线工作台里用 Apple FoundationModels 完成标题生成、摘要整理与私密草稿批处理。"
    )
    privateDraft.visibility = .private
    store.updateDraft(privateDraft)

    // 1. On-device title suggestions (single-field bare lines)
    let titleStub = StubFoundationGenerator(
      status: .available,
      output: "本地优先工作台的端侧 AI 实践\n用 Apple 基础模型离线整理私密文稿\n零费用端侧推理：标题与摘要生成架构"
    )
    let titleResult = await store.ai.generateArticleInfoWithAppleFoundationModel(
      draft: privateDraft,
      fields: [.title],
      generator: titleStub
    )
    let unwrappedTitleResult = try XCTUnwrap(titleResult)
    XCTAssertEqual(unwrappedTitleResult.kind, .suggestTitles)
    let titleReviewID = try XCTUnwrap(unwrappedTitleResult.metadataSuggestionReviewID)
    let retainedTitle = try XCTUnwrap(
      store.metadataSuggestionForReview(draftID: privateDraft.id, reviewID: titleReviewID))
    XCTAssertEqual(retainedTitle.suggestion.titles.count, 3)

    // 2. On-device RSS summary (JSON + fallback plain text)
    let rssArticle = RSSArticle(
      id: "rss-on-device-1",
      feedID: UUID(),
      title: "Offline Swift 6 Workflows",
      link: URL(string: "https://example.invalid/offline-swift"),
      contentHTML:
        "<p>Structured concurrency and on-device FoundationModels keep private writing local.</p>"
    )
    let rssJSONStub = StubFoundationGenerator(
      status: .available,
      output: """
        {"bullets":["结构化并发降低状态竞态","端侧模型让私密草稿完全离线"],"thesis":"端侧模型与本地优先架构天然契合。","suggested_tags":["swift","离线AI"]}
        """
    )
    let rssSummary = try await store.ai.summarizeRSSArticleWithAppleFoundationModel(
      rssArticle,
      generator: rssJSONStub
    )
    XCTAssertEqual(rssSummary.providerName, "Apple FoundationModels")
    XCTAssertEqual(rssSummary.model, AppleFoundationModelService.modelIdentifier)
    XCTAssertEqual(rssSummary.bullets.count, 2)
    XCTAssertEqual(rssSummary.suggestedTags, ["Swift", "离线AI"])

    let rssFallbackStub = StubFoundationGenerator(
      status: .available,
      output: "- 核心要点一：保持数据本地可控\n- 核心要点二：减少外部 API 依赖"
    )
    let fallbackSummary = try await store.ai.summarizeRSSArticleWithAppleFoundationModel(
      rssArticle,
      generator: rssFallbackStub
    )
    XCTAssertEqual(fallbackSummary.bullets.count, 2)
    XCTAssertEqual(fallbackSummary.thesis, "核心要点一：保持数据本地可控")

    // 3. On-device batch maintenance (supports private drafts & logs $0.00 usage)
    let batchStub = StubFoundationGenerator(
      status: .available,
      output: "摘要：本文介绍了如何借助 Apple 本机模型在不上传云端的前提下完成私密文章批量摘要与标签整理。\n标签：\nSwift\n本地优先\n端侧AI"
    )
    let batch = AIBatchMaintenanceStore(store: store, appleFoundationGenerator: batchStub)
    XCTAssertFalse(
      batch.create(
        draftIDs: [privateDraft.id],
        operation: .terminologyReview,
        siteProfileID: store.activeProfileID,
        executionBackend: .appleFoundationModels
      ))
    XCTAssertTrue(
      batch.create(
        draftIDs: [privateDraft.id],
        operation: .metadata,
        siteProfileID: store.activeProfileID,
        executionBackend: .appleFoundationModels
      ))
    XCTAssertEqual(
      batch.queue(for: store.activeProfileID)?.executionBackend, .appleFoundationModels)
    batch.start(siteProfileID: store.activeProfileID)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while batch.runningSiteID != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertNil(batch.runningSiteID)
    let batchItem = try XCTUnwrap(batch.queue(for: store.activeProfileID)?.items.first)
    XCTAssertEqual(batchItem.status, .ready)
    XCTAssertTrue(batch.apply(itemID: batchItem.id, siteProfileID: store.activeProfileID))
    XCTAssertEqual(store.draft(for: privateDraft.id)?.tags, ["Swift", "本地优先", "端侧AI"])

    let records = AIUsageLedgerService().loadRecords(from: store.aiUsageLedgerFileURL)
    XCTAssertEqual(records.count, 4)
    XCTAssertEqual(
      records.map(\.operationKind),
      [
        .metadataSuggestion, .rssSummary, .rssSummary, .batchMaintenance,
      ])
    XCTAssertTrue(records.allSatisfy { $0.estimatedCostUSD == 0 })
  }
}
