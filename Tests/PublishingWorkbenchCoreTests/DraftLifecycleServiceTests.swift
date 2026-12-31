import CryptoKit
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class DraftLifecycleServiceTests: XCTestCase {
  func testManualVersionAtPerDraftLimitReportsAndPersistsNewContentOnce() async throws {
    let url = try temporaryPersistenceURL(prefix: "ManualVersionRetention")
    let store = try TestWorkbenchFactory.makeStore(fileURL: url)
    let draft = try XCTUnwrap(store.selectedDraft)
    let limit = DraftLifecycleService.maximumVersionsPerDraft
    let old = (0..<limit).map { index in
      var previous = draft
      previous.bodyMarkdown = "Previous body \(index)"
      return DraftVersionSnapshot(
        draft: previous, capturedAt: Date(timeIntervalSince1970: Double(index)), reason: .manual)
    }
    store.publishingStore.draftVersions = old
    XCTAssertTrue(store.saveCurrentStateSynchronously())

    XCTAssertTrue(store.createManualVersion(for: draft.id))
    let retained = store.versions(for: draft.id)
    XCTAssertEqual(retained.count, limit)
    XCTAssertFalse(retained.contains { $0.id == old[0].id })
    let newest = try XCTUnwrap(retained.first)
    XCTAssertEqual(newest.draft.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertFalse(store.createManualVersion(for: draft.id))
    XCTAssertEqual(store.versions(for: draft.id).first?.id, newest.id)
    await store.waitForPendingSave()
    let saved = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    XCTAssertTrue(saved.draftVersions.contains { $0.id == newest.id })
  }

  func testBrowserSnapshotAtRetentionLimitReturnsSuccessOnlyForNewContent() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let session = store.makeBrowserWorkbenchSession()
    let opened = try await session.handle(path: "/api/create", payload: ["title": "Snapshots"])
    let id = try XCTUnwrap((opened["id"] as? String).flatMap(UUID.init(uuidString:)))
    let draft = try XCTUnwrap(store.draft(for: id))
    let limit = DraftLifecycleService.maximumVersionsPerDraft
    store.publishingStore.draftVersions = (0..<limit).map { index in
      var previous = draft
      previous.bodyMarkdown = "Previous \(index)"
      return DraftVersionSnapshot(
        draft: previous, capturedAt: Date(timeIntervalSince1970: Double(index)), reason: .manual)
    }
    let response = try await session.handle(path: "/api/snapshot", payload: opened)
    XCTAssertEqual(response["saved"] as? Bool, true)
    let retained = store.versions(for: id)
    XCTAssertEqual(retained.count, limit)
    XCTAssertEqual(retained.first?.draft.bodyMarkdown, draft.bodyMarkdown)
    do {
      _ = try await session.handle(path: "/api/snapshot", payload: opened)
      XCTFail("Duplicate snapshot reported success")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, 409)
      XCTAssertTrue(failure.message.contains("未新建版本"))
    }
    XCTAssertEqual(store.versions(for: id).map(\.id), retained.map(\.id))
  }

  func testBatchVersionAtGlobalLimitReportsInsertionAndDoesNotCountDuplicates() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "BatchVersionRetention")
    let draft = try XCTUnwrap(store.selectedDraft)
    let limit = DraftLifecycleService.maximumTotalVersions
    store.publishingStore.draftVersions = (0..<limit).map { index in
      let other = ArticleDraft(
        siteProfileID: store.activeProfileID, title: "Other \(index)", slug: "other-\(index)",
        bodyMarkdown: "Previous content")
      return DraftVersionSnapshot(
        draft: other, capturedAt: Date(timeIntervalSince1970: Double(index)), reason: .manual)
    }
    XCTAssertEqual(store.recordVersionsBeforeBatchProcessing(draftIDs: [draft.id]), 1)
    XCTAssertEqual(store.publishingStore.draftVersions.count, limit)
    XCTAssertEqual(store.versions(for: draft.id).first?.reason, .beforeBatchProcessing)
    XCTAssertEqual(store.recordVersionsBeforeBatchProcessing(draftIDs: [draft.id]), 0)
  }

  func testBrowserBatchCannotWriteWhenRetentionEvictsTheOnlyRecoveryCopy() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let session = store.makeBrowserWorkbenchSession()
    let created = try await session.handle(path: "/api/create", payload: ["title": "Batch"])
    let rawID = try XCTUnwrap(created["id"] as? String)
    let id = try XCTUnwrap(UUID(uuidString: rawID))
    let saved = try await session.handle(
      path: "/api/save",
      payload: [
        "id": rawID, "version": try XCTUnwrap(created["version"] as? String), "body": "original",
      ])
    let targets = [["id": rawID, "version": try XCTUnwrap(saved["version"] as? String)]]
    let request: [String: Any] = ["query": "original", "replacement": "edited", "targets": targets]
    let draft = try XCTUnwrap(store.draft(for: id))
    let previous = (0..<DraftLifecycleService.maximumVersionsPerDraft).map { index in
      var past = draft
      past.bodyMarkdown = "History \(index)"
      return DraftVersionSnapshot(draft: past, capturedAt: .distantFuture, reason: .manual)
    }
    store.publishingStore.draftVersions = previous
    let preview = try await session.handle(path: "/api/replace-preview", payload: request)
    XCTAssertEqual((preview["items"] as? [[String: Any]])?.count, 1)
    do {
      _ = try await session.handle(path: "/api/replace-confirm", payload: request)
      XCTFail("Replacement without a recovery copy was accepted")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, 409)
      XCTAssertTrue(failure.message.contains("恢复版本"))
    }
    XCTAssertEqual(store.draft(for: id)?.bodyMarkdown, "original")
    XCTAssertEqual(store.draftVersions.map(\.id), previous.map(\.id))
  }

  func testManualSnapshotFailureDoesNotEvictPreviouslyRetainedVersions() throws {
    let url = try temporaryPersistenceURL(prefix: "VersionSaveFailure")
    let store = try TestWorkbenchFactory.makeStore(fileURL: url)
    let draft = try XCTUnwrap(store.selectedDraft)
    let previous = (0..<DraftLifecycleService.maximumVersionsPerDraft).map { index in
      var old = draft
      old.bodyMarkdown = "Previous \(index)"
      return DraftVersionSnapshot(
        draft: old, capturedAt: Date(timeIntervalSince1970: Double(index)), reason: .manual)
    }
    store.publishingStore.draftVersions = previous
    XCTAssertTrue(store.saveCurrentStateSynchronously())
    let parent = url.deletingLastPathComponent()
    let savedDirectory = parent.appendingPathExtension("saved")
    try FileManager.default.moveItem(at: parent, to: savedDirectory)
    defer {
      do {
        try FileManager.default.removeItem(at: parent)
        try FileManager.default.moveItem(at: savedDirectory, to: parent)
      } catch { XCTFail("Failed to restore temporary directory: \(error)") }
    }
    try Data("blocked".utf8).write(to: parent)
    XCTAssertFalse(store.createManualVersion(for: draft.id))
    XCTAssertEqual(store.draftVersions.map(\.id), previous.map(\.id))
  }

  func testRetentionUsesInsertionOrderForDateTiesAndRejectsAlreadyEvictedAttempts() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "VersionTimestamps")
    let draft = try XCTUnwrap(store.selectedDraft)
    let later = Date.distantFuture
    let original = (0..<DraftLifecycleService.maximumVersionsPerDraft).map { index in
      var previous = draft
      previous.bodyMarkdown = "History \(index)"
      return DraftVersionSnapshot(draft: previous, capturedAt: later, reason: .manual)
    }
    let tied = DraftLifecycleService().recordingVersion(
      of: draft, reason: .manual, in: original, at: later)
    XCTAssertEqual(tied.count, original.count)
    XCTAssertEqual(tied.first?.draft.bodyMarkdown, draft.bodyMarkdown)
    XCTAssertFalse(tied.contains { $0.id == original.last?.id })
    store.publishingStore.draftVersions = original
    XCTAssertFalse(store.createManualVersion(for: draft.id))
    XCTAssertEqual(store.recordVersionsBeforeBatchProcessing(draftIDs: [draft.id]), 0)
    XCTAssertFalse(store.checkpointBatchRecoveryVersions(for: [draft.id]))
    XCTAssertEqual(store.draftVersions.map(\.id), original.map(\.id))
  }

  func testBatchProcessingVersionReasonCreatesRecoverableSnapshot() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftBatchVersion")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Before batch",
      slug: "before-batch",
      bodyMarkdown: "Original body"
    )
    store.setDrafts([draft])

    let recordedCount = store.recordVersionsBeforeBatchProcessing(draftIDs: [draft.id])

    XCTAssertEqual(recordedCount, 1)
    let version = try XCTUnwrap(store.versions(for: draft.id).first)
    XCTAssertEqual(version.reason, .beforeBatchProcessing)
    XCTAssertEqual(version.reason.displayName, "批处理前")
    XCTAssertEqual(version.draft.bodyMarkdown, "Original body")
  }

  func testAutomaticVersionsAreDeduplicatedThrottledAndRetained() {
    let service = DraftLifecycleService()
    let profileID = UUID()
    let firstDate = Date(timeIntervalSince1970: 1_000)
    let draft = ArticleDraft(
      siteProfileID: profileID,
      title: "Original",
      slug: "original",
      bodyMarkdown: "First body"
    )

    var versions = service.recordingVersion(
      of: draft,
      reason: .automatic,
      in: [],
      at: firstDate
    )
    XCTAssertEqual(versions.count, 1)

    versions = service.recordingVersion(
      of: draft,
      reason: .automatic,
      in: versions,
      at: firstDate.addingTimeInterval(60)
    )
    XCTAssertEqual(versions.count, 1)

    var changed = draft
    changed.bodyMarkdown = "Second body"
    versions = service.recordingVersion(
      of: changed,
      reason: .automatic,
      in: versions,
      at: firstDate.addingTimeInterval(120)
    )
    XCTAssertEqual(versions.count, 1)

    var substantiallyChanged = changed
    substantiallyChanged.bodyMarkdown = String(repeating: "x", count: 600)
    versions = service.recordingVersion(
      of: substantiallyChanged,
      reason: .automatic,
      in: versions,
      at: firstDate.addingTimeInterval(180)
    )
    XCTAssertEqual(versions.count, 2)
    XCTAssertEqual(versions.first?.draft.bodyMarkdown.count, 600)

    versions = service.recordingVersion(
      of: substantiallyChanged,
      reason: .automatic,
      in: versions,
      at: firstDate.addingTimeInterval(DraftLifecycleService.automaticSnapshotInterval + 1)
    )
    XCTAssertEqual(versions.count, 2)
    XCTAssertEqual(versions.first?.draft.bodyMarkdown.count, 600)
  }

  func testEditingAndRestoringVersionPersistsAcrossReload() async throws {
    let persistenceURL = try temporaryPersistenceURL(prefix: "DraftVersionPersistence")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let original = try XCTUnwrap(store.selectedDraft)
    var changed = original
    changed.title = "Changed title"
    changed.bodyMarkdown = "Changed body"

    store.updateDraft(changed)
    let baseline = try XCTUnwrap(store.versions(for: original.id).first)
    XCTAssertEqual(baseline.draft.title, original.title)
    XCTAssertEqual(baseline.draft.bodyMarkdown, original.bodyMarkdown)

    XCTAssertTrue(store.restoreDraftVersion(baseline.id))
    XCTAssertEqual(store.selectedDraft?.title, original.title)
    XCTAssertEqual(store.selectedDraft?.bodyMarkdown, original.bodyMarkdown)
    XCTAssertTrue(store.versions(for: original.id).contains { $0.reason == .beforeRestore })

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.selectedDraft?.title, original.title)
    XCTAssertFalse(reloaded.versions(for: original.id).isEmpty)
  }

  func testStoreRestoreKeepsCurrentRepositoryTrackingAndInternalStatus() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftVersionSafeRestore")
    let original = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "旧内容",
      slug: "old-content",
      bodyMarkdown: "旧正文",
      status: .draft,
      repositoryPath: "content/old.md",
      repositorySHA: "old-sha"
    )
    store.setDrafts([original])
    store.setSelectedDraftID(original.id)

    var current = original
    current.title = "当前内容"
    current.bodyMarkdown = "当前正文"
    current.status = .published
    current.repositoryPath = "content/current.md"
    current.repositorySHA = "current-sha"
    store.updateDraft(current)
    let originalVersion = try XCTUnwrap(store.versions(for: original.id).first)

    XCTAssertTrue(store.restoreDraftVersion(originalVersion.id))

    let restored = try XCTUnwrap(store.selectedDraft)
    XCTAssertEqual(restored.title, "旧内容")
    XCTAssertEqual(restored.bodyMarkdown, "旧正文")
    XCTAssertEqual(restored.status, .published)
    XCTAssertEqual(restored.repositoryPath, "content/current.md")
    XCTAssertEqual(restored.repositorySHA, "current-sha")
    XCTAssertTrue(store.versions(for: original.id).contains { $0.reason == .beforeRestore })
  }

  func testRestoringNativeVersionKeepsPrivacyClassificationAfterPrivateEdit() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftVersionPrivateHistory")
    let original = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general,
      title: "Original", slug: "original", bodyMarkdown: "Original body")
    store.setDrafts([original])
    store.setDraftListContentScope(.general)
    store.setSelectedDraftID(original.id)
    XCTAssertTrue(store.createManualVersion(for: original.id))
    let version = try XCTUnwrap(store.versions(for: original.id).first)
    XCTAssertNil(version.draft.workspaceExchangeMetadata)

    var privateEdit = original
    privateEdit.bodyMarkdown = "Private working draft"
    privateEdit.visibility = .private
    store.updateDraft(privateEdit)
    XCTAssertEqual(
      store.selectedDraft?.workspaceExchangeMetadata?.editingActivity?.privateHistory, true)

    XCTAssertTrue(store.restoreDraftVersion(version.id))
    let restored = try XCTUnwrap(store.selectedDraft)
    XCTAssertEqual(restored.bodyMarkdown, original.bodyMarkdown)
    XCTAssertEqual(restored.visibility, .public)
    XCTAssertEqual(restored.workspaceExchangeMetadata?.editingActivity?.privateHistory, true)
    XCTAssertNil(try DraftEditingActivityTransport.exported(restored))
  }

  func testExchangedVersionRestoreRejectsLegacyAndPrivacyOnlySnapshots() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftVersionExchangeMetadata")
    let legacy = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "Original",
      slug: "original", bodyMarkdown: "Older body")
    var current = legacy
    current.bodyMarkdown = "Current body"
    current.customFrontMatterPresetFields = ["toc": "true"]
    current.workspaceExchangeMetadata = .init(
      origin: .init(platform: "ios", draftID: UUID()),
      customFrontMatterPresetFields: current.customFrontMatterPresetFields)
    store.setDrafts([current])
    store.setDraftListContentScope(.general)
    store.setSelectedDraftID(current.id)
    var privacyOnly = legacy
    privacyOnly.workspaceExchangeMetadata = .init(editingActivity: .init(privateHistory: true))
    let versions = [legacy, privacyOnly].map { DraftVersionSnapshot(draft: $0, reason: .manual) }
    store.publishingStore.draftVersions = versions

    for version in versions {
      XCTAssertFalse(store.restoreDraftVersion(version.id))
      XCTAssertEqual(store.selectedDraft, current)
      XCTAssertEqual(store.draftVersions, versions)
    }
  }

  func testDeletingDraftMovesItToRecycleBinAndRestoreCancelsPendingCleanup() async throws {
    let persistenceURL = try temporaryPersistenceURL(prefix: "DraftRecyclePersistence")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let profile = store.activeProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Published article",
      slug: "published-article",
      bodyMarkdown: "Body",
      repositoryPath: "content/posts/published.md",
      repositorySHA: "abc123"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)

    store.deleteDraft(id: draft.id)

    XCTAssertFalse(store.drafts.contains { $0.id == draft.id })
    XCTAssertEqual(store.recycledDrafts.map(\.id), [draft.id])
    XCTAssertEqual(
      store.pendingRepositoryCleanupRequests.map(\.repositoryPath), ["content/posts/published.md"])
    XCTAssertEqual(store.pendingRepositoryCleanupRequests.first?.expectedRemoteSHA, "abc123")
    XCTAssertTrue(store.pendingRemoteRepositoryCleanupRequests.isEmpty)
    XCTAssertFalse(store.pendingRepositoryCleanupRequests.first?.hasRemoteCleanupIntent == true)
    XCTAssertTrue(store.versions(for: draft.id).contains { $0.reason == .beforeDeletion })

    XCTAssertTrue(store.restoreRecycledDraft(draft.id))
    XCTAssertTrue(store.drafts.contains { $0.id == draft.id })
    XCTAssertFalse(store.recycledDrafts.contains { $0.id == draft.id })
    XCTAssertTrue(store.pendingRepositoryCleanupRequests.isEmpty)

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertTrue(reloaded.drafts.contains { $0.id == draft.id })
    XCTAssertTrue(reloaded.recycledDrafts.isEmpty)
  }

  func testRecycledDraftPreservesAllAIConversationsAcrossReloadAndRestore() async throws {
    let persistenceURL = try temporaryPersistenceURL(prefix: "DraftRecycleAIConversations")
    defer { try? FileManager.default.removeItem(at: persistenceURL.deletingLastPathComponent()) }
    let persistence = WorkbenchPersistence(fileURL: persistenceURL)
    let store = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "AI conversation article",
      slug: "ai-conversation-article",
      bodyMarkdown: "Body"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.prepareAIChat(for: draft)
    store.setAIChatMessages([
      AIPublishingChatMessage(role: .user, content: "First conversation")
    ])
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    XCTAssertTrue(
      store.aiStore.renameAIChatConversation(
        try XCTUnwrap(store.aiStore.activeAIChatConversationID(for: draft.id)),
        title: "First"
      )
    )
    let firstConversationID = try XCTUnwrap(
      store.aiStore.activeAIChatConversationID(for: draft.id)
    )
    let secondConversation = try XCTUnwrap(
      store.startNewAIChatConversation(draft: draft)
    )
    store.setAIChatMessages([
      AIPublishingChatMessage(role: .user, content: "Second conversation")
    ])
    store.aiStore.cacheCurrentAIChatSessionForAIStore()
    XCTAssertTrue(
      store.aiStore.renameAIChatConversation(
        try XCTUnwrap(store.aiStore.activeAIChatConversationID(for: draft.id)),
        title: "Second"
      )
    )

    store.deleteDraft(id: draft.id)
    await store.waitForPendingSave()

    let reloaded = WorkbenchStore(
      persistence: persistence, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(reloaded.recycledDrafts.map(\.id), [draft.id])
    XCTAssertEqual(
      Set(reloaded.aiStore.aiChatConversations(for: draft.id).map(\.id)),
      Set([firstConversationID, secondConversation.id])
    )
    XCTAssertEqual(
      reloaded.aiStore.activeAIChatConversationID(for: draft.id),
      secondConversation.id
    )

    XCTAssertTrue(reloaded.restoreRecycledDraft(draft.id))
    let restoredDraft = try XCTUnwrap(reloaded.drafts.first { $0.id == draft.id })
    reloaded.prepareAIChat(for: restoredDraft)

    XCTAssertEqual(reloaded.aiChatConversationTitle, "Second")
    XCTAssertEqual(reloaded.aiChatMessages.map(\.content), ["Second conversation"])
    XCTAssertTrue(reloaded.selectAIChatConversation(firstConversationID))
    XCTAssertEqual(reloaded.aiChatConversationTitle, "First")
    XCTAssertEqual(reloaded.aiChatMessages.map(\.content), ["First conversation"])
  }

  func testPermanentDeletionKeepsRepositoryCleanupRequestButRemovesVersions() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftPermanentDeletion")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Delete forever",
      slug: "delete-forever",
      repositoryPath: "content/delete-forever.md",
      repositorySHA: "remote-version"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)

    store.deleteDraft(id: draft.id)
    XCTAssertFalse(store.versions(for: draft.id).isEmpty)
    XCTAssertTrue(store.permanentlyDeleteRecycledDraft(draft.id))

    XCTAssertTrue(store.recycledDrafts.isEmpty)
    XCTAssertTrue(store.versions(for: draft.id).isEmpty)
    XCTAssertEqual(store.pendingRepositoryCleanupRequests.first?.draftID, draft.id)
  }

  func testLocalRepositoryCleanupUsesSafeDeleteAndPersistsResolution() async throws {
    let rootURL = try temporaryDirectoryURL(prefix: "DraftRepositoryCleanup")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    let articleURL = rootURL.appendingPathComponent("content/posts/article.md")
    try FileManager.default.createDirectory(
      at: articleURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try "published".write(to: articleURL, atomically: true, encoding: .utf8)
    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    store.updateActiveProfile { profile in
      profile.localRepositoryRootPath = rootURL.path
    }
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Article",
      slug: "article",
      repositoryPath: "content/posts/article.md"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let request = try XCTUnwrap(store.pendingRepositoryCleanupRequests.first)

    XCTAssertEqual(
      store.repositoryCleanupPreview(for: request.id)?.fileDiffs.first?.status, .deleted)
    XCTAssertNotNil(request.expectedContentSHA256)
    XCTAssertNotNil(request.expectedGitBlobSHA)
    XCTAssertTrue(store.performLocalRepositoryCleanup(request.id))
    XCTAssertFalse(FileManager.default.fileExists(atPath: articleURL.path))
    XCTAssertTrue(store.pendingRepositoryCleanupRequests.isEmpty)
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first?.status,
      DraftRepositoryCleanupStatus.completed
    )
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first?.remoteStatus,
      DraftRepositoryRemoteCleanupStatus.completed
    )

    await store.waitForPendingSave()
    let reloaded = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(
      reloaded.draftRepositoryCleanupRequests.first?.status,
      DraftRepositoryCleanupStatus.completed
    )
    XCTAssertEqual(
      reloaded.draftRepositoryCleanupRequests.first?.remoteStatus,
      DraftRepositoryRemoteCleanupStatus.completed
    )
  }

  func testRecycleBinRecordsGeneratedDeleteEvidenceWhenLocalMarkdownIsMissing() throws {
    let rootURL = try temporaryDirectoryURL(prefix: "DraftGeneratedDeleteEvidence")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftGeneratedDeleteEvidenceStore")
    store.updateActiveProfile { profile in
      profile.localRepositoryRootPath = rootURL.path
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    let profile = store.activeProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Generated evidence",
      slug: "generated-evidence",
      bodyMarkdown: "Body that is still available in the draft.",
      repositoryPath: "content/posts/generated-evidence.md"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)

    store.deleteDraft(id: draft.id)

    let request = try XCTUnwrap(store.draftRepositoryCleanupRequests.first)
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)
    let generatedMarkdown = try XCTUnwrap(
      package.files.first {
        $0.kind == .markdown && $0.repositoryPath == request.repositoryPath
      }?.content
    )
    let data = Data(generatedMarkdown.utf8)
    let expectedContentSHA256 = SHA256.hash(data: data)
      .map { String(format: "%02x", $0) }
      .joined()
    var blob = Data("blob \(data.count)\0".utf8)
    blob.append(data)
    let expectedGitBlobSHA = Insecure.SHA1.hash(data: blob)
      .map { String(format: "%02x", $0) }
      .joined()

    XCTAssertEqual(request.expectedContentSHA256, expectedContentSHA256)
    XCTAssertEqual(request.expectedGitBlobSHA, expectedGitBlobSHA)
  }

  func testRemoteCleanupCompletionMakesLocallyCompletedRequestLeavePendingQueue() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftRemoteCleanupResolution")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Resolved article",
      slug: "resolved-article",
      repositoryPath: "content/posts/resolved.md",
      repositorySHA: "known-sha"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let request = try XCTUnwrap(store.pendingRepositoryCleanupRequests.first)
    enqueueAllRemoteCleanupRequests(in: store)
    store.publishingStore.draftRepositoryCleanupRequests[0].status = .completed

    let updatedCount = store.publishingStore.recordRemoteRepositoryCleanupResult(
      requestIDs: Set([request.id]),
      result: RemoteRepositoryPublishResult(
        provider: .github,
        mode: .directCommit,
        branchName: "main",
        targetBranch: "main",
        changedPaths: [request.repositoryPath],
        commitSHA: "delete-commit"
      )
    )

    XCTAssertEqual(updatedCount, 1)
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first?.remoteStatus,
      .completed
    )
    XCTAssertTrue(store.pendingRepositoryCleanupRequests.isEmpty)
  }

  func testReviewCleanupUsesExplicitPendingPathsAndCompletesUnchangedPaths() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftReviewPathStates")
    let firstPath = "content/posts/review-first.md"
    let secondPath = "content/posts/review-second.md"
    let firstDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Review first",
      slug: "review-first",
      repositoryPath: firstPath,
      repositorySHA: "first-sha"
    )
    let secondDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Review second",
      slug: "review-second",
      repositoryPath: secondPath,
      repositorySHA: "second-sha"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(firstDraft.id)
    store.deleteDraft(id: firstDraft.id)
    store.deleteDraft(id: secondDraft.id)
    enqueueAllRemoteCleanupRequests(in: store)

    let requests = store.draftRepositoryCleanupRequests
    var result = RemoteRepositoryPublishResult(
      provider: .github,
      mode: .reviewRequest,
      branchName: "cleanup/review-paths",
      targetBranch: "main",
      changedPaths: [firstPath, secondPath],
      commitSHA: "review-commit",
      reviewURL: "https://github.com/owner/site/pull/7"
    )
    result.reviewPendingPaths = [firstPath]

    let updatedCount = store.publishingStore.recordRemoteRepositoryCleanupResult(
      requestIDs: Set(requests.map(\.id)),
      result: result
    )

    XCTAssertEqual(updatedCount, 2)
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first(where: { $0.repositoryPath == firstPath })?
        .remoteStatus,
      .reviewRequested
    )
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first(where: { $0.repositoryPath == secondPath })?
        .remoteStatus,
      .completed
    )
    XCTAssertNil(
      store.draftRepositoryCleanupRequests.first(where: { $0.repositoryPath == secondPath })?
        .remoteReviewURL
    )
  }

  func testLegacyReviewCleanupResultUsesChangedPathsForReviewFallback() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftLegacyReviewPathStates")
    let changedPath = "content/posts/legacy-review-changed.md"
    let unchangedPath = "content/posts/legacy-review-unchanged.md"
    let changedDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Legacy changed",
      slug: "legacy-review-changed",
      repositoryPath: changedPath
    )
    let unchangedDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Legacy unchanged",
      slug: "legacy-review-unchanged",
      repositoryPath: unchangedPath
    )
    store.setDrafts([changedDraft, unchangedDraft])
    store.setSelectedDraftID(changedDraft.id)
    store.deleteDraft(id: changedDraft.id)
    store.deleteDraft(id: unchangedDraft.id)
    enqueueAllRemoteCleanupRequests(in: store)

    let requests = store.draftRepositoryCleanupRequests
    let result = RemoteRepositoryPublishResult(
      provider: .github,
      mode: .reviewRequest,
      branchName: "cleanup/legacy-review",
      targetBranch: "main",
      changedPaths: [changedPath],
      commitSHA: "legacy-review-commit",
      reviewURL: "https://github.com/owner/site/pull/8"
    )
    _ = store.publishingStore.recordRemoteRepositoryCleanupResult(
      requestIDs: Set(requests.map(\.id)),
      result: result
    )

    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first(where: { $0.repositoryPath == changedPath })?
        .remoteStatus,
      .reviewRequested
    )
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first(where: { $0.repositoryPath == unchangedPath })?
        .remoteStatus,
      .completed
    )
  }

  func testReviewWithdrawalRequeuesMatchingRequestAndAllowsRecycleRestore() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftReviewWithdrawalRecovery")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Review withdrawal",
      slug: "review-withdrawal",
      repositoryPath: "content/posts/review-withdrawal.md",
      repositorySHA: "known-sha"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let requestID = try XCTUnwrap(store.draftRepositoryCleanupRequests.first?.id)
    let reviewURL = "https://github.com/owner/site/pull/9"
    enqueueAllRemoteCleanupRequests(in: store)
    store.publishingStore.draftRepositoryCleanupRequests[0].remoteStatus = .reviewRequested
    store.publishingStore.draftRepositoryCleanupRequests[0].remoteReviewURL = reviewURL

    let restoredCount = store.publishingStore.restoreRemoteCleanupRequestsAfterReviewWithdrawal(
      reviewURLs: [reviewURL],
      profileID: store.activeProfileID
    )

    XCTAssertEqual(restoredCount, 1)
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.first(where: { $0.id == requestID })?.remoteStatus,
      .pending
    )
    XCTAssertNil(
      store.draftRepositoryCleanupRequests.first(where: { $0.id == requestID })?.remoteReviewURL
    )
    XCTAssertTrue(store.restoreRecycledDraft(draft.id))
    XCTAssertFalse(store.draftRepositoryCleanupRequests.contains { $0.id == requestID })
  }

  func testAcknowledgeClosedRemoteReviewRequeuesRequestForRestoreOrRetry() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftReviewClosedAcknowledgement")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Closed review",
      slug: "closed-review",
      repositoryPath: "content/posts/closed-review.md"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let request = try XCTUnwrap(store.draftRepositoryCleanupRequests.first)
    enqueueAllRemoteCleanupRequests(in: store)
    store.publishingStore.draftRepositoryCleanupRequests[0].remoteStatus = .reviewRequested
    store.publishingStore.draftRepositoryCleanupRequests[0].remoteReviewURL =
      "https://github.com/owner/site/pull/10"
    store.publishingStore.draftRepositoryCleanupRequests[0].lastRemoteErrorMessage = "stale"

    XCTAssertTrue(
      store.publishingStore.acknowledgeRemoteCleanupReviewClosed(
        requestID: request.id,
        store: store
      )
    )
    XCTAssertEqual(store.draftRepositoryCleanupRequests.first?.remoteStatus, .pending)
    XCTAssertNil(store.draftRepositoryCleanupRequests.first?.remoteReviewURL)
    XCTAssertNil(store.draftRepositoryCleanupRequests.first?.lastRemoteErrorMessage)
    XCTAssertTrue(store.publishActionMessage?.contains("恢复文章或重新发起远端下线") == true)
    XCTAssertTrue(store.restoreRecycledDraft(draft.id))
    XCTAssertTrue(store.draftRepositoryCleanupRequests.isEmpty)
    XCTAssertFalse(
      store.publishingStore.acknowledgeRemoteCleanupReviewClosed(
        requestID: request.id,
        store: store
      )
    )
  }

  func testExpectedRemoteDeletionResolvesAllMatchingRequestsForSamePath() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftSamePathDeletion")
    let sharedPath = "content/posts/shared-path.md"
    let firstDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "First shared path",
      slug: "first-shared-path",
      repositoryPath: sharedPath,
      repositorySHA: "first-sha"
    )
    let secondDraft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Second shared path",
      slug: "second-shared-path",
      repositoryPath: sharedPath,
      repositorySHA: "second-sha"
    )
    store.setDrafts([firstDraft, secondDraft])
    store.setSelectedDraftID(firstDraft.id)
    store.deleteDraft(id: firstDraft.id)
    store.deleteDraft(id: secondDraft.id)
    enqueueAllRemoteCleanupRequests(in: store)
    XCTAssertEqual(
      store.draftRepositoryCleanupRequests.filter { $0.repositoryPath == sharedPath }.count,
      2
    )

    let didResolve = store.publishingStore.confirmExpectedRemoteRepositoryDeletion(
      profileID: store.activeProfileID,
      repositoryPath: sharedPath
    )

    XCTAssertTrue(didResolve)
    XCTAssertTrue(
      store.draftRepositoryCleanupRequests
        .filter { $0.repositoryPath == sharedPath }
        .allSatisfy { $0.remoteStatus == .completed }
    )
  }

  func testRecycleBinSoftLimitKeepsThe101stDraft() {
    let service = DraftLifecycleService()
    var recycledDrafts: [RecycledDraft] = []
    for index in 0...DraftLifecycleService.maximumRecycledDrafts {
      let draft = ArticleDraft(
        siteProfileID: UUID(),
        title: "Recycled \(index)",
        slug: "recycled-\(index)"
      )
      recycledDrafts = service.recycling(
        draft,
        existing: recycledDrafts,
        at: Date(timeIntervalSince1970: TimeInterval(index))
      )
    }

    XCTAssertEqual(recycledDrafts.count, DraftLifecycleService.maximumRecycledDrafts + 1)
    XCTAssertTrue(recycledDrafts.contains { $0.draft.title == "Recycled 0" })
    XCTAssertTrue(recycledDrafts.contains { $0.draft.title == "Recycled 100" })
  }

  func testCleanupQueueSoftLimitKeepsThe201stUnfinishedRequest() {
    let service = DraftLifecycleService()
    var requests: [DraftRepositoryCleanupRequest] = []
    for index in 0...DraftLifecycleService.maximumRepositoryCleanupRequests {
      let draft = ArticleDraft(
        siteProfileID: UUID(),
        title: "Cleanup \(index)",
        slug: "cleanup-\(index)",
        repositoryPath: "content/posts/cleanup-\(index).md"
      )
      requests = service.cleanupRequest(
        for: draft,
        existing: requests,
        at: Date(timeIntervalSince1970: TimeInterval(index))
      )
    }

    XCTAssertEqual(requests.count, DraftLifecycleService.maximumRepositoryCleanupRequests + 1)
    XCTAssertTrue(requests.contains { $0.repositoryPath == "content/posts/cleanup-0.md" })
    XCTAssertTrue(requests.contains { $0.repositoryPath == "content/posts/cleanup-200.md" })
  }

  func testKeepRepositoryFileExplainsRemoteCleanupContinues() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftKeepLocalFileCopy")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Keep local",
      slug: "keep-local",
      repositoryPath: "content/posts/keep-local.md"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let request = try XCTUnwrap(store.pendingRepositoryCleanupRequests.first)

    XCTAssertTrue(store.keepRepositoryFile(request.id))
    XCTAssertTrue(store.publishActionMessage?.contains("未发起远端下线") == true)
    XCTAssertEqual(store.draftRepositoryCleanupRequests.first?.status, .kept)
    XCTAssertEqual(store.draftRepositoryCleanupRequests.first?.remoteStatus, .completed)
  }

  func testRestoreBlocksDraftWhileUnpublishReviewIsAwaitingMerge() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftReviewRestoreBlock")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Review pending",
      slug: "review-pending",
      repositoryPath: "content/posts/review-pending.md",
      repositorySHA: "known-sha"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let request = try XCTUnwrap(store.pendingRepositoryCleanupRequests.first)
    enqueueAllRemoteCleanupRequests(in: store)
    _ = store.publishingStore.recordRemoteRepositoryCleanupResult(
      requestIDs: Set([request.id]),
      result: RemoteRepositoryPublishResult(
        provider: .github,
        mode: .reviewRequest,
        branchName: "cleanup/review-pending",
        targetBranch: "main",
        changedPaths: [request.repositoryPath],
        commitSHA: "review-commit",
        reviewURL: "https://github.com/owner/site/pull/1"
      )
    )

    XCTAssertFalse(store.restoreRecycledDraft(draft.id))
    XCTAssertTrue(store.recycledDrafts.contains { $0.id == draft.id })
    XCTAssertTrue(store.publishActionMessage?.contains("下线 PR/MR") == true)
  }

  func testBatchRemotePackageNeverIncludesPendingArticleDeletion() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "DraftCleanupBatchPackage")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Batch delete",
      slug: "batch-delete",
      repositoryPath: "content/posts/batch-delete.md",
      repositorySHA: "known-sha"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    enqueueAllRemoteCleanupRequests(in: store)
    let requests = store.pendingRemoteRepositoryCleanupRequests
    let plan = BatchPublishPlan(
      profileID: store.activeProfileID,
      siteName: store.activeProfile.name,
      items: []
    )

    XCTAssertFalse(requests.isEmpty)
    XCTAssertNil(
      store.publishingStore.remotePublishPackage(for: plan, cleanupRequests: requests)
    )
  }

  func testLocalRepositoryCleanupPreservesFileChangedAfterConfirmationPreview() throws {
    let rootURL = try temporaryDirectoryURL(prefix: "DraftRepositoryCleanupConflict")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    let articleURL = rootURL.appendingPathComponent("content/posts/article.md")
    try FileManager.default.createDirectory(
      at: articleURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try "published".write(to: articleURL, atomically: true, encoding: .utf8)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { profile in
      profile.localRepositoryRootPath = rootURL.path
    }
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Article",
      slug: "article",
      repositoryPath: "content/posts/article.md"
    )
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    store.deleteDraft(id: draft.id)
    let request = try XCTUnwrap(store.pendingRepositoryCleanupRequests.first)
    let preview = try XCTUnwrap(store.repositoryCleanupPreview(for: request.id))
    try "external editor content".write(to: articleURL, atomically: true, encoding: .utf8)

    XCTAssertFalse(store.performLocalRepositoryCleanup(request.id, preview: preview))
    XCTAssertEqual(try String(contentsOf: articleURL, encoding: .utf8), "external editor content")
    XCTAssertEqual(store.pendingRepositoryCleanupRequests.map(\.id), [request.id])
    XCTAssertTrue(store.publishActionMessage?.contains("预览后已被外部修改") == true)
  }

  func testLegacyPendingCleanupWithoutExplicitRemoteIntentIsLocalOnly() throws {
    let draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "Legacy local cleanup",
      slug: "legacy-local-cleanup",
      repositoryPath: "content/posts/legacy-local-cleanup.md"
    )
    var request = DraftRepositoryCleanupRequest(
      draft: draft,
      repositoryPath: "content/posts/legacy-local-cleanup.md"
    )
    request.remoteStatus = .pending
    let data = try JSONEncoder().encode(request)

    let decoded = try JSONDecoder().decode(DraftRepositoryCleanupRequest.self, from: data)

    XCTAssertFalse(decoded.hasRemoteCleanupIntent)
    XCTAssertFalse(decoded.needsRemoteCleanup)
    XCTAssertEqual(decoded.remoteStatus, .completed)
  }

  func testLegacyReviewURLPreservesRemoteReviewSafetyLock() throws {
    let draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "Legacy review",
      slug: "legacy-review",
      repositoryPath: "content/posts/legacy-review.md"
    )
    var request = DraftRepositoryCleanupRequest(
      draft: draft,
      repositoryPath: "content/posts/legacy-review.md"
    )
    request.remoteStatus = .reviewRequested
    request.remoteReviewURL = "https://github.com/owner/site/pull/42"
    let data = try JSONEncoder().encode(request)

    let decoded = try JSONDecoder().decode(DraftRepositoryCleanupRequest.self, from: data)

    XCTAssertTrue(decoded.hasRemoteCleanupIntent)
    XCTAssertTrue(decoded.isAwaitingRemoteReview)
    XCTAssertEqual(decoded.remoteReviewURL, request.remoteReviewURL)
  }

  func testCleanupPackageCountsUniqueManifestPathsAndRejectsConflictingBaselines() throws {
    let profileID = UUID()
    let firstDraft = ArticleDraft(
      siteProfileID: profileID,
      title: "First",
      slug: "first",
      repositoryPath: "content/posts/shared.md",
      repositorySHA: "shared-sha"
    )
    let duplicateDraft = ArticleDraft(
      siteProfileID: profileID,
      title: "Duplicate",
      slug: "duplicate",
      repositoryPath: "content/posts/shared.md",
      repositorySHA: "shared-sha"
    )
    let secondPathDraft = ArticleDraft(
      siteProfileID: profileID,
      title: "Second path",
      slug: "second-path",
      repositoryPath: "content/posts/second.md",
      repositorySHA: "second-sha"
    )
    let enqueuedAt = Date(timeIntervalSince1970: 10)
    let requests = try [firstDraft, duplicateDraft, secondPathDraft].map { draft in
      DraftRepositoryCleanupRequest(
        draft: draft,
        repositoryPath: try XCTUnwrap(draft.repositoryPath),
        remoteEnqueuedAt: enqueuedAt,
        remoteStatus: .pending
      )
    }
    let package = try XCTUnwrap(DraftLifecycleService().cleanupPackage(for: requests))

    XCTAssertEqual(package.files.count, 2)
    XCTAssertEqual(package.title, "下线 2 篇文章")

    var conflictingDraft = duplicateDraft
    conflictingDraft.repositorySHA = "different-sha"
    let conflictingRequest = DraftRepositoryCleanupRequest(
      draft: conflictingDraft,
      repositoryPath: "content/posts/shared.md",
      remoteEnqueuedAt: enqueuedAt,
      remoteStatus: .pending
    )
    XCTAssertNil(
      DraftLifecycleService().cleanupPackage(for: [requests[0], conflictingRequest])
    )
  }

  func testLegacySnapshotDecodesEmptyLifecycleCollections() throws {
    let profile = SiteProfile.defaultProfile
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [ArticleDraft.empty(profile: profile)],
      releaseRecords: []
    )
    var object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(snapshot)) as? [String: Any]
    )
    object["formatVersion"] = 3
    object.removeValue(forKey: "draftVersions")
    object.removeValue(forKey: "recycledDrafts")
    object.removeValue(forKey: "draftRepositoryCleanupRequests")
    let legacyData = try JSONSerialization.data(withJSONObject: object)

    let decoded = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: legacyData)

    XCTAssertTrue(decoded.draftVersions.isEmpty)
    XCTAssertTrue(decoded.recycledDrafts.isEmpty)
    XCTAssertTrue(decoded.draftRepositoryCleanupRequests.isEmpty)
    XCTAssertEqual(decoded.formatVersion, WorkbenchSnapshot.currentFormatVersion)
  }

  func testRestoreDraftVersionFlushesLiveEditorBufferAndSyncsSiteDraftFile() async throws {
    let rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "DraftRestoreSiteSync")
    defer {
      do {
        try FileManager.default.removeItem(at: rootURL)
      } catch {}
    }
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    let store = try TestWorkbenchFactory.makeStore(
      fileURL: rootURL.appendingPathComponent("app-data/workbench.json")
    )
    store.updateActiveProfile { profile in
      profile.localRepositoryRootPath = rootURL.path
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }

    store.createDraft()
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = "恢复同步测试"
    draft.slug = "restore-sync"
    draft.bodyMarkdown = "第一版版本正文"
    store.updateDraft(draft)
    let wroteFirst = await store.writeSiteDraftToProject(draftID: draft.id)
    XCTAssertTrue(wroteFirst)
    await store.waitForPendingSiteDraftFileWrites()
    XCTAssertTrue(store.createManualVersion(for: draft.id))
    let targetVersion = try XCTUnwrap(store.versions(for: draft.id).first)

    var secondDraft = try XCTUnwrap(store.draft(for: draft.id))
    secondDraft.bodyMarkdown = "第二版已保存正文"
    store.updateDraft(secondDraft)
    let wroteSecond = await store.writeSiteDraftToProject(draftID: draft.id)
    XCTAssertTrue(wroteSecond)
    await store.waitForPendingSiteDraftFileWrites()
    let repositoryPath = try XCTUnwrap(store.draft(for: draft.id)?.repositoryPath)
    let documentURL = rootURL.appendingPathComponent(repositoryPath)
    XCTAssertTrue(
      try String(contentsOf: documentURL, encoding: .utf8).contains("第二版已保存正文")
    )

    let staged = try XCTUnwrap(
      store.stageDraftBody(
        "第三版编辑器未提交正文",
        for: draft.id,
        baseRevision: store.draftBodyEditorBuffer(for: draft.id).revision
      )
    )
    XCTAssertTrue(staged.wasAccepted)
    XCTAssertTrue(store.draftBodyEditorBuffer(for: draft.id).isDirty)

    XCTAssertTrue(store.restoreDraftVersion(targetVersion.id))

    let beforeRestore = try XCTUnwrap(
      store.versions(for: draft.id).first { $0.reason == .beforeRestore }
    )
    XCTAssertEqual(beforeRestore.draft.bodyMarkdown, "第三版编辑器未提交正文")
    XCTAssertEqual(store.draft(for: draft.id)?.bodyMarkdown, "第一版版本正文")
    let restoredBuffer = store.draftBodyEditorBuffer(for: draft.id)
    XCTAssertEqual(restoredBuffer.bodyMarkdown, "第一版版本正文")
    XCTAssertFalse(restoredBuffer.isDirty)

    await store.waitForPendingSiteDraftFileWrites()
    let diskText = try String(contentsOf: documentURL, encoding: .utf8)
    XCTAssertTrue(diskText.contains("第一版版本正文"))
    XCTAssertFalse(diskText.contains("第二版已保存正文"))
    XCTAssertFalse(diskText.contains("第三版编辑器未提交正文"))
    await store.waitForPendingSave()
  }

  private func enqueueAllRemoteCleanupRequests(in store: WorkbenchStore) {
    for index in store.publishingStore.draftRepositoryCleanupRequests.indices {
      store.publishingStore.draftRepositoryCleanupRequests[index].enqueueRemoteCleanup()
    }
  }
}
