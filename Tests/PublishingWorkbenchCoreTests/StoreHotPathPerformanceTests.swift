import Combine
import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class StoreHotPathPerformanceTests: XCTestCase {
  func testFolderBatchPublishesOnceAndKeepsFirstDuplicateIDThroughReordering() throws {
    let store = makeStore()
    let drafts = (0..<80).map { index in
      var draft = ArticleDraft.emptyGeneralDraft(editingProfile: store.activeProfile)
      draft.title = "Draft \(index)"
      return draft
    }
    store.setDrafts(drafts)
    var changes = 0
    let observation = store.publishingStore.documents.$drafts.dropFirst().sink { _ in changes += 1 }
    defer { observation.cancel() }
    let ids = drafts.map(\.id)
    XCTAssertEqual(store.moveGeneralDrafts(ids + ids, toFolder: "Review"), drafts.count)
    XCTAssertEqual(changes, 1)
    XCTAssertTrue(ids.allSatisfy { store.draft(for: $0)?.generalDraftFolderName == "Review" })
    XCTAssertEqual(store.moveGeneralDrafts(ids, toFolder: "Review"), 0)
    XCTAssertEqual(changes, 1)

    let documents = DocumentStore(
      drafts: [drafts[0], drafts[1], drafts[0]], customMarkdownSnippets: [],
      draftVersions: [], recycledDrafts: [], draftRepositoryCleanupRequests: [])
    documents.drafts[2].title = "Last duplicate"
    XCTAssertEqual(documents.draft(for: ids[0])?.title, drafts[0].title)
    documents.drafts.swapAt(0, 1)
    XCTAssertEqual(documents.draftIndex(for: ids[0]), 1)
    documents.drafts.remove(at: 1)
    XCTAssertEqual(documents.draft(for: ids[0])?.title, "Last duplicate")
  }

  func testLinkKeyIgnoresInventoryOrderButTracksEachOccurrenceOfADuplicate() {
    let store = makeStore()
    let profile = store.activeProfile
    let first = ArticleDraft(siteProfileID: profile.id, title: "A", bodyMarkdown: "é")
    let second = ArticleDraft(siteProfileID: profile.id, title: "B", bodyMarkdown: "b")
    var duplicate = first
    duplicate.bodyMarkdown = "e\u{301}"
    func key(_ drafts: [ArticleDraft]) -> SiteLinkAuditSnapshotKey {
      store.siteLinkAuditKey(drafts: drafts, profile: profile)
    }
    XCTAssertEqual(key([first, second]), key([second, first]))
    XCTAssertNotEqual(key([first, second]), key([duplicate, second]))
    XCTAssertEqual(key([first, second, duplicate]), key([second, first, duplicate]))
    XCTAssertNotEqual(key([first, second, duplicate]), key([duplicate, second, first]))
  }

  func testTaskQueueAuditCacheMissSchedulesBeforePublishingSnapshot() async throws {
    let store = makeStore()
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Link audit",
      slug: "link-audit",
      bodyMarkdown: "[missing](/missing-page/)"
    )
    store.setDrafts([draft])

    let replacementCount = store.siteLinkAuditSnapshotStore.replacementCount
    let firstStates = store.draftTaskQueueStates(for: [draft])

    XCTAssertFalse(firstStates[draft.id]?.hasPreflightErrors == true)
    XCTAssertNotNil(store.siteLinkAuditRefreshTask)
    XCTAssertEqual(store.siteLinkAuditSnapshotStore.replacementCount, replacementCount)

    _ = await store.siteLinkAuditRefreshTask?.value

    XCTAssertGreaterThan(store.siteLinkAuditSnapshotStore.replacementCount, replacementCount)
    XCTAssertGreaterThan(store.draftTaskQueueStateVersion, 0)
  }

  func testImageBatchDraftTransactionCannotCountADuplicateAsAMissingArticle() {
    let store = makeStore()
    let draft = ArticleDraft(siteProfileID: store.activeProfileID, title: "Repeated")
    store.setDrafts([draft, draft])
    let history = store.draftVersions.map(\.id)
    let hadPendingChanges = store.persistenceStore.hasUnsavedChanges
    let previousError = store.persistenceStore.lastSaveError
    XCTAssertFalse(store.checkpointBatchRecoveryVersions(for: [draft.id, UUID()]))
    XCTAssertEqual(store.draftVersions.map(\.id), history)
    XCTAssertEqual(store.persistenceStore.hasUnsavedChanges, hadPendingChanges)
    XCTAssertEqual(store.persistenceStore.lastSaveError, previousError)
  }

  func testImageBatchDraftTransactionPublishesDraftsOnceAndEmptyInputPublishesNothing() {
    let store = makeStore()
    let first = ArticleDraft(siteProfileID: store.activeProfileID, title: "First", slug: "first")
    let second = ArticleDraft(siteProfileID: store.activeProfileID, title: "Second", slug: "second")
    store.setDrafts([first, second])
    store.setSelectedDraftID(first.id)
    #if DEBUG
      let initialSaveInvocationCount = store.saveInvocationCount
    #endif

    var publicationCount = 0
    let subscription = store.publishingStore.documents.$drafts
      .dropFirst()
      .sink { _ in publicationCount += 1 }
    defer { subscription.cancel() }

    XCTAssertFalse(store.applyImageBatchDraftUpdates([:]))
    XCTAssertEqual(publicationCount, 0)
    #if DEBUG
      XCTAssertEqual(store.saveInvocationCount, initialSaveInvocationCount)
    #endif

    var updatedFirst = first
    updatedFirst.summary = "updated"
    var updatedSecond = second
    updatedSecond.summary = "updated"
    XCTAssertTrue(
      store.applyImageBatchDraftUpdates([
        first.id: updatedFirst,
        second.id: updatedSecond,
      ]))

    XCTAssertEqual(publicationCount, 1)
    XCTAssertEqual(store.preflightRefreshGeneration, 1)
    #if DEBUG
      XCTAssertEqual(store.saveInvocationCount, initialSaveInvocationCount + 1)
    #endif
  }

  #if DEBUG
    func testRemoteSHABackfillDropsResultAfterCleanupRequestAndProfileDrift() async throws {
      let store = makeStore()
      let draft = ArticleDraft(
        siteProfileID: store.activeProfileID,
        title: "Remote baseline",
        slug: "remote-baseline",
        repositoryPath: "content/posts/remote-baseline.md"
      )
      let gate = SnapshotGate()
      let backfillCompleted = expectation(description: "remote SHA backfill completed")
      store.publishingStore.remoteSHABackfillCompletionTestHook = { _ in
        backfillCompleted.fulfill()
      }
      store.repositoryStore.remoteFileSnapshotTestHook = {
        await gate.waitUntilReleased()
      }
      store.repositoryStore.remoteFileSnapshotTestOverride = {
        RepositoryFileSnapshot(
          refName: "origin/main",
          repositoryPath: "content/posts/remote-baseline.md",
          content: "remote",
          repositorySHA: "remote-sha"
        )
      }
      defer {
        store.publishingStore.remoteSHABackfillCompletionTestHook = nil
        store.repositoryStore.remoteFileSnapshotTestHook = nil
        store.repositoryStore.remoteFileSnapshotTestOverride = nil
      }

      store.setDrafts([draft])
      store.setSelectedDraftID(draft.id)
      store.deleteDraft(id: draft.id)
      var didEnterGate = false
      for _ in 0..<100 {
        if await gate.hasEntered {
          didEnterGate = true
          break
        }
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      XCTAssertTrue(didEnterGate)

      store.publishingStore.draftRepositoryCleanupRequests[0].repositoryPath =
        "content/posts/other.md"
      var changedProfile = store.activeProfile
      changedProfile.markdownPathPattern = "content/changed/{slug}.md"
      store.updateActiveProfile(changedProfile)
      await gate.release()
      await fulfillment(of: [backfillCompleted], timeout: 1)

      XCTAssertNil(store.publishingStore.draftRepositoryCleanupRequests[0].expectedRemoteSHA)
    }
  #endif

  private func makeStore() -> WorkbenchStore {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("store-hot-path-\(UUID().uuidString).json")
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), safeMode: true,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
  }
}

#if DEBUG
  private actor SnapshotGate {
    private(set) var hasEntered = false
    private var continuation: CheckedContinuation<Void, Never>?

    func waitUntilReleased() async {
      hasEntered = true
      await withCheckedContinuation { continuation = $0 }
    }

    func release() {
      continuation?.resume()
      continuation = nil
    }
  }
#endif
