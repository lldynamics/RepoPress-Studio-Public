import Foundation
import PublishingCoreSupport
import PublishingTestSupport
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

@MainActor
final class WorkspaceCommandPaletteArticleSearchTests: XCTestCase {
  func testDebounceRunsOnlyAfterClockAdvancesToDeadline() async throws {
    let clock = ManualClock()
    let profileID = UUID()
    let draft = makeDraft(profileID: profileID, title: "时钟", body: "正文命中")
    let search = WorkspaceCommandPaletteArticleSearch(clock: clock)

    search.update(
      query: "命中", scope: .articles, articleScope: .allDrafts,
      activeProfileID: profileID,
      drafts: { [draft] },
      masksPrivateContent: false
    )
    await clock.waitForSleepCount(1)
    clock.advance(by: DebounceIntervals.commandPaletteArticles - .milliseconds(1))
    XCTAssertTrue(search.snapshot.displayedHits.isEmpty)
    XCTAssertTrue(search.isSearching)

    clock.advance(by: .milliseconds(1))
    await search.waitUntilIdle()
    XCTAssertEqual(search.snapshot.displayedHits.map(\.draftID), [draft.id])
    XCTAssertFalse(search.isSearching)
  }

  func testOnlySettledQueryReadsVisibleUnmaskedLiveBuffers() async {
    let clock = ManualClock()
    let profile = UUID()
    let visible = makeDraft(profileID: profile, title: "公开", body: "旧正文")
    let other = makeDraft(profileID: UUID(), title: "站外", body: "旧正文")
    let hidden = ArticleDraft(siteProfileID: profile, title: "私密", visibility: .private)
    let search = WorkspaceCommandPaletteArticleSearch(clock: clock)
    var reads: [UUID] = []
    var snapshots = 0
    for (index, query) in ["新", "新正文"].enumerated() {
      search.update(
        query: query, scope: .articles, articleScope: .currentSite, activeProfileID: profile,
        drafts: {
          snapshots += 1
          return [visible, other, hidden]
        },
        liveBody: { draft in
          reads.append(draft.id)
          return "新正文"
        }, masksPrivateContent: true)
      await clock.waitForSleepCount(index + 1)
      XCTAssertEqual(snapshots, 0)
      XCTAssertTrue(reads.isEmpty)
    }
    clock.advance(by: DebounceIntervals.commandPaletteArticles)
    await search.waitUntilIdle()
    XCTAssertEqual(snapshots, 1)
    XCTAssertEqual(reads, [visible.id])
    XCTAssertEqual(search.protectedPrivateDraftCount, 1)
    XCTAssertEqual(search.snapshot.displayedHits.map(\.draftID), [visible.id])
  }

  func testLiveBufferSearchPreservesUTF16BodyRange() async throws {
    let profileID = UUID()
    let draft = makeDraft(profileID: profileID, title: "实时正文", body: "旧正文")
    let liveBody = "甲🙂命中正文"
    let search = makeImmediateSearch()

    search.update(
      query: "命中",
      scope: .articles,
      articleScope: .allDrafts,
      activeProfileID: profileID,
      drafts: { [draft] }, liveBody: { _ in liveBody },
      masksPrivateContent: false
    )
    try await waitForCompletion(search)

    let hit = try XCTUnwrap(search.snapshot.displayedHits.first)
    XCTAssertEqual(hit.field, .body)
    XCTAssertEqual(hit.sourceRange, NSRange(location: ("甲🙂" as NSString).length, length: 2))
    XCTAssertEqual(hit.matchedText, "命中")
  }

  func testStructuredQueryReachesServiceWithoutRewriting() async throws {
    let profileID = UUID()
    let draft = ArticleDraft(
      siteProfileID: profileID,
      title: "结构化 Markdown 指南",
      tags: ["swift"],
      bodyMarkdown: "正文"
    )
    let search = makeImmediateSearch()

    search.update(
      query: "title:\"结构化 Markdown 指南\" tag:swift",
      scope: .all,
      articleScope: .allDrafts,
      activeProfileID: profileID,
      drafts: { [draft] },
      masksPrivateContent: false
    )
    try await waitForCompletion(search)

    XCTAssertEqual(search.snapshot.groups.map(\.draftID), [draft.id])
    XCTAssertEqual(Set(search.snapshot.displayedHits.map(\.field)), [.title, .tags])
  }

  func testPrivateLiveBodyIsMaskedOrSearchableAccordingToPreference() async throws {
    let profileID = UUID()
    let privateDraft = ArticleDraft(
      siteProfileID: profileID,
      title: "私密文章",
      visibility: .private,
      bodyMarkdown: "已保存正文"
    )
    let search = makeImmediateSearch()

    search.update(
      query: "机密",
      scope: .articles,
      articleScope: .allDrafts,
      activeProfileID: profileID,
      drafts: { [privateDraft] }, liveBody: { _ in "实时机密正文" },
      masksPrivateContent: true
    )
    try await waitForCompletion(search)
    XCTAssertTrue(search.snapshot.displayedHits.isEmpty)
    XCTAssertEqual(search.protectedPrivateDraftCount, 1)

    search.update(
      query: "机密",
      scope: .articles,
      articleScope: .allDrafts,
      activeProfileID: profileID,
      drafts: { [privateDraft] }, liveBody: { _ in "实时机密正文" },
      masksPrivateContent: false
    )
    try await waitForCompletion(search)
    XCTAssertEqual(search.snapshot.displayedHits.map(\.draftID), [privateDraft.id])
    XCTAssertEqual(search.protectedPrivateDraftCount, 0)
  }

  func testScopedFieldSearchAndExclusionUseLiveTextAndRespectPrivateMasking() async throws {
    let profileID = UUID()
    let draft = ArticleDraft(
      siteProfileID: profileID, title: "周记", tags: ["机密"], visibility: .private,
      bodyMarkdown: "草稿")
    let live = "🍎 公开 版本"
    let search = makeImmediateSearch()
    func run(_ query: String, masked: Bool) async throws -> [DraftFullTextSearchHit] {
      search.update(
        query: query, scope: .articles, articleScope: .allDrafts, activeProfileID: profileID,
        drafts: { [draft] }, liveBody: { _ in live }, masksPrivateContent: masked)
      try await waitForCompletion(search)
      return search.snapshot.displayedHits
    }
    let matches = try await run("body:\"公开 版本\" -草稿", masked: false)
    XCTAssertEqual(matches.map(\.sourceRange), [(live as NSString).range(of: "公开 版本")])
    let hidden = try await run("body:公开", masked: true)
    XCTAssertTrue(hidden.isEmpty)
    let titles = try await run("title:周记 -body:公开 -tag:机密", masked: true)
    XCTAssertEqual(titles.map(\.field), [.title])
    let excluded = try await run("title:周记 -body:公开", masked: false)
    XCTAssertTrue(excluded.isEmpty)
  }

  func testArticleScopesFilterTheCapturedInputs() async throws {
    let activeProfileID = UUID()
    let otherProfileID = UUID()
    let currentSite = makeDraft(profileID: activeProfileID, title: "当前站点", body: "范围命中")
    let otherSite = makeDraft(profileID: otherProfileID, title: "其他站点", body: "范围命中")
    let generalDraft = ArticleDraft(
      siteProfileID: activeProfileID,
      scope: .general,
      title: "通用草稿",
      bodyMarkdown: "范围命中"
    )
    let drafts = [currentSite, otherSite, generalDraft]
    let search = makeImmediateSearch()

    let expectedDraftIDs: [(DraftFullTextSearchScope, Set<UUID>)] = [
      (.allDrafts, [currentSite.id, otherSite.id, generalDraft.id]),
      (.currentSite, [currentSite.id]),
      (.allSites, [currentSite.id, otherSite.id]),
      (.generalDrafts, [generalDraft.id]),
    ]
    for (articleScope, expected) in expectedDraftIDs {
      search.update(
        query: "范围命中",
        scope: .articles,
        articleScope: articleScope,
        activeProfileID: activeProfileID,
        drafts: { drafts },
        masksPrivateContent: false
      )
      try await waitForCompletion(search)
      XCTAssertEqual(Set(search.snapshot.displayedHits.map(\.draftID)), expected)
    }
  }

  func testEmptyQueryAndNonArticleScopeDoNotExecuteSearch() async throws {
    let recorder = SearchRecorder()
    let profileID = UUID()
    let draft = makeDraft(profileID: profileID, title: "文章", body: "正文")
    let search = WorkspaceCommandPaletteArticleSearch(
      search: { query, _, _ in
        await recorder.record(query)
        return []
      },
      debounce: { _ in }
    )

    search.update(
      query: "   ", scope: .all, articleScope: .allDrafts, activeProfileID: profileID,
      drafts: { [draft] }, masksPrivateContent: false
    )
    search.update(
      query: "正文", scope: .resources, articleScope: .allDrafts, activeProfileID: profileID,
      drafts: { [draft] }, masksPrivateContent: false
    )
    let queries = await recorder.queries
    XCTAssertEqual(queries, [])
    XCTAssertTrue(search.snapshot.displayedHits.isEmpty)
    XCTAssertFalse(search.isSearching)
  }

  func testSupersededQueryAndScopeCannotPublishLateResults() async throws {
    let profileID = UUID()
    let otherProfileID = UUID()
    let gate = SearchGate()
    let oldHit = makeHit(title: "旧结果")
    let current = makeDraft(profileID: profileID, title: "当前", body: "新结果")
    let other = makeDraft(profileID: otherProfileID, title: "其他", body: "新结果")
    let drafts = [current, other]
    let search = WorkspaceCommandPaletteArticleSearch(
      search: { query, drafts, limit in
        if query == "旧查询" {
          await gate.wait()
          return [oldHit]
        }
        return DraftFullTextSearchService().search(query: query, drafts: drafts, limit: limit)
      },
      debounce: { _ in }
    )

    let oldTask = try XCTUnwrap(
      search.update(
        query: "旧查询", scope: .articles, articleScope: .allDrafts, activeProfileID: profileID,
        drafts: { drafts }, masksPrivateContent: false
      ))
    try await waitForGate(gate)
    search.update(
      query: "新结果", scope: .articles, articleScope: .currentSite, activeProfileID: profileID,
      drafts: { drafts }, masksPrivateContent: false
    )
    try await waitForCompletion(search)
    XCTAssertEqual(search.snapshot.displayedHits.map(\.draftID), [current.id])

    await gate.release()
    await oldTask.value
    XCTAssertEqual(search.snapshot.displayedHits.map(\.draftID), [current.id])
  }

  func testCancelInvalidatesAnInFlightSearch() async throws {
    let profileID = UUID()
    let gate = SearchGate()
    let oldHit = makeHit(title: "取消前结果")
    let draft = makeDraft(profileID: profileID, title: "文章", body: "正文")
    let search = WorkspaceCommandPaletteArticleSearch(
      search: { _, _, _ in
        await gate.wait()
        return [oldHit]
      },
      debounce: { _ in }
    )

    let oldTask = try XCTUnwrap(
      search.update(
        query: "正文", scope: .articles, articleScope: .allDrafts, activeProfileID: profileID,
        drafts: { [draft] }, masksPrivateContent: false
      ))
    try await waitForGate(gate)
    search.cancel()
    await gate.release()
    await oldTask.value

    XCTAssertTrue(search.snapshot.displayedHits.isEmpty)
    XCTAssertFalse(search.isSearching)
  }

  private func makeImmediateSearch() -> WorkspaceCommandPaletteArticleSearch {
    WorkspaceCommandPaletteArticleSearch(debounce: { _ in })
  }

  private func makeDraft(profileID: UUID, title: String, body: String) -> ArticleDraft {
    ArticleDraft(siteProfileID: profileID, title: title, bodyMarkdown: body)
  }

  private func makeHit(title: String) -> DraftFullTextSearchHit {
    DraftFullTextSearchHit(
      draftID: UUID(),
      siteProfileID: UUID(),
      draftTitle: title,
      field: .body,
      sourceRange: NSRange(location: 0, length: 1),
      snippetPrefix: "",
      matchedText: title,
      snippetSuffix: "",
      updatedAt: .now,
      score: 1
    )
  }

  private func waitForCompletion(
    _ search: WorkspaceCommandPaletteArticleSearch,
    file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    await search.waitUntilIdle()
    XCTAssertFalse(search.isSearching, "search did not finish", file: file, line: line)
  }

  private func waitForGate(
    _ gate: SearchGate,
    file: StaticString = #filePath,
    line: UInt = #line
  ) async throws {
    await gate.waitUntilHasWaiter()
  }
}

private actor SearchRecorder {
  private(set) var queries: [String] = []

  func record(_ query: String) {
    queries.append(query)
  }
}

private actor SearchGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var waiterObserver: CheckedContinuation<Void, Never>?
  private var isOpen = false

  var hasWaiter: Bool { continuation != nil }

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      waiterObserver?.resume()
      waiterObserver = nil
    }
  }

  func waitUntilHasWaiter() async {
    guard continuation == nil else { return }
    await withCheckedContinuation { waiterObserver = $0 }
  }

  func release() {
    isOpen = true
    continuation?.resume()
    continuation = nil
  }
}
