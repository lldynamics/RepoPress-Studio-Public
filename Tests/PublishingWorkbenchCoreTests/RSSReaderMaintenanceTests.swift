import Foundation
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class RSSReaderMaintenanceTests: XCTestCase {
  func testPruningRemovesOnlyOldReadUnstarredUnhighlightedArticles() throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let fileURL = rootURL.appendingPathComponent("reader.sqlite")
    let defaultsSuite = "RSSReaderMaintenanceTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }

    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let oldDate = now.addingTimeInterval(-90 * 86_400)
    let recentDate = now.addingTimeInterval(-10 * 86_400)
    let feed = RSSFeed(
      title: "清理测试",
      url: try XCTUnwrap(URL(string: "https://example.com/maintenance.xml"))
    )
    let eligible = RSSArticle(
      id: "eligible",
      feedID: feed.id,
      title: "应该清理",
      publishedAt: oldDate,
      fetchedAt: oldDate,
      readAt: oldDate
    )
    let unread = RSSArticle(
      id: "unread",
      feedID: feed.id,
      title: "未读保留",
      publishedAt: oldDate,
      fetchedAt: oldDate
    )
    let starred = RSSArticle(
      id: "starred",
      feedID: feed.id,
      title: "收藏保留",
      publishedAt: oldDate,
      fetchedAt: oldDate,
      readAt: oldDate,
      isStarred: true
    )
    let highlighted = RSSArticle(
      id: "highlighted",
      feedID: feed.id,
      title: "高亮保留",
      publishedAt: oldDate,
      fetchedAt: oldDate,
      readAt: oldDate
    )
    let recent = RSSArticle(
      id: "recent",
      feedID: feed.id,
      title: "近期保留",
      publishedAt: recentDate,
      fetchedAt: recentDate,
      readAt: recentDate
    )

    let database = try RSSReaderDatabase(fileURL: fileURL)
    try database.upsertFeed(feed)
    try database.upsertArticles([eligible, unread, starred, highlighted, recent])

    let store = RSSReaderStore(
      fileURL: fileURL,
      userDefaults: defaults
    )
    _ = try store.saveHighlight(
      articleID: highlighted.id,
      text: "需要保留",
      note: "有高亮"
    )

    let summary = store.pruneReadArticles(olderThanDays: 60, now: now)

    XCTAssertEqual(summary.removedArticleCount, 1)
    XCTAssertNil(store.articleHeader(id: eligible.id))
    XCTAssertNotNil(store.articleHeader(id: unread.id))
    XCTAssertNotNil(store.articleHeader(id: starred.id))
    XCTAssertNotNil(store.articleHeader(id: highlighted.id))
    XCTAssertNotNil(store.articleHeader(id: recent.id))

    let reopened = RSSReaderStore(fileURL: fileURL, userDefaults: defaults)
    XCTAssertNil(reopened.articleHeader(id: eligible.id))
    XCTAssertEqual(reopened.articleHeaders.count, 4)
    XCTAssertEqual(reopened.highlights(for: highlighted.id).count, 1)
  }

  func testRefreshUsesConfiguredBoundedConcurrency() async throws {
    XCTAssertEqual(RSSReaderStore.maximumRefreshConcurrency, 6)

    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let probe = RSSRefreshConcurrencyProbe()
    let store = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("reader.sqlite"),
      fetchOperation: { feedURL, _, _ in
        await probe.enter()
        try? await Task.sleep(nanoseconds: 50_000_000)
        await probe.leave()
        let article = RSSParsedArticle(
          id: feedURL.absoluteString,
          title: "并发测试",
          link: feedURL
        )
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "并发测试", articles: [article]),
          responseURL: feedURL,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      }
    )

    for index in 0..<10 {
      _ = try store.addFeed(
        url: try XCTUnwrap(URL(string: "https://example.com/concurrency-\(index).xml"))
      )
    }

    await store.refreshAll()

    let maximum = await probe.maximum()
    XCTAssertGreaterThan(maximum, 1)
    XCTAssertLessThanOrEqual(maximum, RSSReaderStore.maximumRefreshConcurrency)
  }

  func testRefreshRunsPayloadMergeAndPersistenceOffMainActor() async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/off-main.xml"))
    let store = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("reader.sqlite"),
      fetchOperation: { url, _, _ in
        let article = RSSParsedArticle(
          id: "off-main-article",
          title: "后台合并",
          link: url,
          summaryHTML: "摘要",
          contentHTML: "正文"
        )
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "后台合并订阅", articles: [article]),
          responseURL: url,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      }
    )
    let feedID = try store.addFeed(url: feedURL)

    await store.refresh(feedID: feedID)

    XCTAssertTrue(store.lastRefreshWorkRanOffMainActor)
    XCTAssertEqual(store.articleHeader(id: "\(feedID.uuidString):off-main-article")?.title, "后台合并")
    XCTAssertEqual(store.lastRefreshSummary, RSSRefreshSummary(successCount: 1))
  }

  func testRefreshPreservesUserStateChangedDuringDetachedMerge() async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/rebase.xml"))
    let gate = RSSRefreshGate()
    let calls = RSSRefreshCallCounter()
    let store = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("reader.sqlite"),
      fetchOperation: { url, _, _ in
        let call = await calls.next()
        let article = RSSParsedArticle(
          id: "rebase-article",
          title: call == 1 ? "初始标题" : "更新标题",
          link: url,
          summaryHTML: call == 1 ? "初始摘要" : "更新摘要",
          contentHTML: call == 1 ? "初始正文" : "更新正文"
        )
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "状态保留", articles: [article]),
          responseURL: url,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      }
    )
    let feedID = try store.addFeed(url: feedURL)
    await store.refresh(feedID: feedID)
    let articleID = "\(feedID.uuidString):rebase-article"

    store.refreshWorkerBeforePersistenceHook = {
      await gate.markStarted()
      await gate.waitForRelease()
    }
    let refreshTask = Task { @MainActor in
      await store.refresh(feedID: feedID)
    }
    await gate.waitForStart()
    store.markRead(articleID, isRead: true)
    store.toggleStarred(articleID)
    store.setArticleTags(["用户标签"], for: articleID)
    await gate.release()
    await refreshTask.value
    store.refreshWorkerBeforePersistenceHook = nil

    let header = try XCTUnwrap(store.articleHeader(id: articleID))
    XCTAssertEqual(header.title, "更新标题")
    XCTAssertTrue(header.isRead)
    XCTAssertTrue(header.isStarred)
    XCTAssertEqual(header.tags, ["用户标签"])

    let reopened = RSSReaderStore(fileURL: rootURL.appendingPathComponent("reader.sqlite"))
    let persisted = try XCTUnwrap(reopened.articleHeader(id: articleID))
    XCTAssertTrue(persisted.isRead)
    XCTAssertTrue(persisted.isStarred)
    XCTAssertEqual(persisted.tags, ["用户标签"])
  }

  func testParsedRefreshKeepsFeedSettingsSavedOnEitherSideOfCommit() async throws {
    try await assertRefreshKeepsFeedSettings(notModified: false, editAfterCommit: false)
    try await assertRefreshKeepsFeedSettings(notModified: false, editAfterCommit: true)
  }

  func testNotModifiedRefreshKeepsFeedSettingsSavedOnEitherSideOfCommit() async throws {
    try await assertRefreshKeepsFeedSettings(notModified: true, editAfterCommit: false)
    try await assertRefreshKeepsFeedSettings(notModified: true, editAfterCommit: true)
  }

  private func assertRefreshKeepsFeedSettings(
    notModified: Bool, editAfterCommit: Bool
  ) async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let fileURL = rootURL.appendingPathComponent("reader.sqlite")
    let defaultsSuite = "RSSRefreshSettings-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/settings.xml"))
    let gate = RSSRefreshGate()
    let feed = RSSFeed(
      title: "Original", url: feedURL, etag: "old", lastError: "Old error",
      refreshFailureCount: 2, customTitle: "Before"
    )
    let database = try RSSReaderDatabase(fileURL: fileURL)
    try database.upsertFeed(feed)
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { url, _, _ in
        RSSFeedFetchResult(
          parsedFeed: notModified ? nil : RSSParsedFeed(title: "Remote title", articles: []),
          responseURL: url, etag: "new", lastModified: "new modified", notModified: notModified
        )
      }, userDefaults: defaults)
    store.setMediaDownloadOperationForTesting { _, _, _ in throw URLError(.cancelled) }
    let hook: @Sendable () async -> Void = {
      await gate.markStarted()
      await gate.waitForRelease()
    }
    if editAfterCommit {
      store.refreshWorkerAfterPersistenceHook = hook
    } else {
      store.refreshWorkerBeforePersistenceHook = hook
    }
    let refreshTask = Task { await store.refresh(feedID: feed.id) }
    await gate.waitForStart()
    XCTAssertNoThrow(
      try store.updateFeedMetadata(
        feedID: feed.id, customTitle: "After", folder: "Reading", isPinned: true, isPaused: true,
        isMutedFromUnreadCounts: true, isVIP: true, autoFullTextOverride: true,
        autoTranslateOverride: false, customRefreshIntervalMinutes: 25
      ))
    await gate.release()
    await refreshTask.value

    let reopened = RSSReaderStore(fileURL: fileURL, userDefaults: defaults)
    XCTAssertEqual(store.lastRefreshSummary, RSSRefreshSummary(successCount: 1))
    for saved in [try XCTUnwrap(store.feeds.first), try XCTUnwrap(reopened.feeds.first)] {
      XCTAssertEqual(saved.customTitle, "After")
      XCTAssertEqual(saved.folder, "Reading")
      XCTAssertTrue(saved.isPinned)
      XCTAssertTrue(saved.isPaused)
      XCTAssertTrue(saved.isMutedFromUnreadCounts)
      XCTAssertTrue(saved.isVIP)
      XCTAssertEqual(saved.autoFullTextOverride, true)
      XCTAssertEqual(saved.autoTranslateOverride, false)
      XCTAssertEqual(saved.customRefreshIntervalMinutes, 25)
      XCTAssertEqual(saved.title, notModified ? "Original" : "Remote title")
      XCTAssertEqual(saved.etag, "new")
      XCTAssertEqual(saved.lastModified, "new modified")
      XCTAssertNil(saved.lastError)
      XCTAssertEqual(saved.refreshFailureCount, 0)
      XCTAssertNotNil(saved.lastUpdatedAt)
    }
  }

  func testPruningBeforeRefreshCommitKeepsDeletedBodiesAndHeadersOutOfTheArchive() async throws {
    try await assertPruningWinsOverRefresh(pruneAfterCommit: false)
  }

  func testPruningAfterRefreshCommitKeepsUnpublishedDeletedRowsOutOfTheList() async throws {
    try await assertPruningWinsOverRefresh(pruneAfterCommit: true)
  }

  private func assertPruningWinsOverRefresh(pruneAfterCommit: Bool) async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let fileURL = rootURL.appendingPathComponent("reader.sqlite")
    let defaultsSuite = "RSSRefreshPrune-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/prune.xml"))
    let feed = RSSFeed(title: "Prune race", url: feedURL)
    let oldDate = Date().addingTimeInterval(-100 * 86_400)
    let removedKeys = ["changed", "unchanged", "absent"]
    let removedArticles = removedKeys.map { key in
      RSSArticle(
        id: "\(feed.id.uuidString):\(key)", feedID: feed.id, title: key,
        publishedAt: oldDate, contentHTML: "Original body",
        fetchedAt: oldDate, readAt: oldDate
      )
    }
    let database = try RSSReaderDatabase(fileURL: fileURL)
    try database.upsertFeed(feed)
    try database.upsertArticles(removedArticles)
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { url, _, _ in
        var articles = [
          RSSParsedArticle(
            id: "changed", title: "Updated title", publishedAt: oldDate, contentHTML: "Updated body"
          ),
          RSSParsedArticle(
            id: "unchanged", title: "unchanged", publishedAt: oldDate, contentHTML: "Original body"),
          RSSParsedArticle(id: "current", title: "Current", contentHTML: "Current body"),
        ]
        if pruneAfterCommit {
          articles.append(
            RSSParsedArticle(id: "new-old", title: "Read on arrival", publishedAt: oldDate)
          )
        }
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "Prune race", articles: articles),
          responseURL: url, etag: nil, lastModified: nil, notModified: false
        )
      },
      userDefaults: defaults
    )
    store.setMediaDownloadOperationForTesting { _, _, _ in throw URLError(.cancelled) }
    try store.upsertAutomationRule(
      RSSAutomationRule(
        name: "Auto-read", matchMode: .equals, pattern: "Read on arrival", actionKind: .markRead
      )
    )
    let gate = RSSRefreshGate()
    let hook: @Sendable () async -> Void = {
      await gate.markStarted()
      await gate.waitForRelease()
    }
    if pruneAfterCommit {
      store.refreshWorkerAfterPersistenceHook = hook
    } else {
      store.refreshWorkerBeforePersistenceHook = hook
    }
    let refreshTask = Task { await store.refresh(feedID: feed.id) }
    await gate.waitForStart()
    let newlyReadID = "\(feed.id.uuidString):new-old"
    if pruneAfterCommit {
      XCTAssertNil(store.articleHeader(id: newlyReadID))
      XCTAssertNotNil(try database.article(id: newlyReadID)?.readAt)
    }
    let summary = store.pruneReadArticles(olderThanDays: 60)
    XCTAssertEqual(summary.removedArticleCount, pruneAfterCommit ? 4 : 3)
    await gate.release()
    await refreshTask.value

    let currentID = "\(feed.id.uuidString):current"
    XCTAssertEqual(store.lastRefreshSummary, RSSRefreshSummary(successCount: 1))
    XCTAssertEqual(store.articleHeaders.map(\.id), [currentID])
    XCTAssertEqual(try database.articles(feedID: feed.id).map(\.id), [currentID])
    for id in removedArticles.map(\.id) + [newlyReadID] {
      let payload = try await store.loadArticle(id: id)
      XCTAssertNil(payload, id)
    }
    let reopened = RSSReaderStore(fileURL: fileURL, userDefaults: defaults)
    XCTAssertEqual(reopened.articleHeaders.map(\.id), [currentID])
    XCTAssertEqual(try database.article(id: currentID)?.contentHTML, "Current body")

    // An independent future fetch can still ingest articles listed by the source.
    store.refreshWorkerBeforePersistenceHook = nil
    store.refreshWorkerAfterPersistenceHook = nil
    await store.refresh(feedID: feed.id)
    let changedID = "\(feed.id.uuidString):changed"
    XCTAssertEqual(store.articleHeader(id: changedID)?.title, "Updated title")
    XCTAssertEqual(try database.article(id: changedID)?.contentHTML, "Updated body")
  }

  func testCancelledRefreshDoesNotCommitAfterDetachedMergeGate() async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/cancelled.xml"))
    let gate = RSSRefreshGate()
    let store = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("reader.sqlite"),
      fetchOperation: { url, _, _ in
        let article = RSSParsedArticle(
          id: "cancelled-article",
          title: "不应提交",
          link: url
        )
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "取消测试", articles: [article]),
          responseURL: url,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      }
    )
    let feedID = try store.addFeed(url: feedURL)
    store.refreshWorkerBeforePersistenceHook = {
      await gate.markStarted()
      await gate.waitForRelease()
    }
    let refreshTask = Task { @MainActor in
      await store.refresh(feedID: feedID)
    }

    await gate.waitForStart()
    refreshTask.cancel()
    await gate.release()
    await refreshTask.value
    store.refreshWorkerBeforePersistenceHook = nil

    XCTAssertFalse(store.articleHeaders.contains { $0.title == "不应提交" })
    XCTAssertEqual(store.lastRefreshSummary, RSSRefreshSummary(skippedCount: 1))
    let reopened = RSSReaderStore(fileURL: rootURL.appendingPathComponent("reader.sqlite"))
    XCTAssertFalse(reopened.articleHeaders.contains { $0.title == "不应提交" })
  }

  func testRefreshCannotResurrectFeedAfterURLDrift() async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let oldURL = try XCTUnwrap(URL(string: "https://example.com/old.xml"))
    let newURL = try XCTUnwrap(URL(string: "https://example.com/new.xml"))
    let gate = RSSRefreshGate()
    let store = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("reader.sqlite"),
      fetchOperation: { url, _, _ in
        await gate.markStarted()
        await gate.waitForRelease()
        let article = RSSParsedArticle(
          id: "stale-response",
          title: "旧地址响应",
          link: url
        )
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "旧地址响应", articles: [article]),
          responseURL: url,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      }
    )
    let feedID = try store.addFeed(url: oldURL)
    let refreshTask = Task { @MainActor in
      await store.refresh(feedID: feedID)
    }

    await gate.waitForStart()
    try store.updateFeedURL(feedID: feedID, newURL: newURL)
    await gate.release()
    await refreshTask.value

    XCTAssertEqual(store.feeds.first(where: { $0.id == feedID })?.url, newURL)
    XCTAssertFalse(store.articleHeaders.contains { $0.title == "旧地址响应" })
    XCTAssertEqual(store.lastRefreshSummary, RSSRefreshSummary(skippedCount: 1))

    let reopened = RSSReaderStore(fileURL: rootURL.appendingPathComponent("reader.sqlite"))
    XCTAssertEqual(reopened.feeds.first(where: { $0.id == feedID })?.url, newURL)
    XCTAssertFalse(reopened.articleHeaders.contains { $0.title == "旧地址响应" })
  }

  func testMainRefreshInvalidatesInFlightPaginationEvenWhenCursorRepeats() async throws {
    for cursorRepeats in [false, true] {
      let rootURL = temporaryRoot()
      defer { try? FileManager.default.removeItem(at: rootURL) }
      let fileURL = rootURL.appendingPathComponent("reader.sqlite")
      let feedURL = try XCTUnwrap(URL(string: "https://paging.example/feed.xml"))
      let oldCursor = try XCTUnwrap(URL(string: "https://paging.example/old-page.xml"))
      let newCursor =
        cursorRepeats
        ? oldCursor : try XCTUnwrap(URL(string: "https://paging.example/new-page.xml"))
      let originalPage = RSSRefreshGate()
      let attempts = RSSRefreshCallCounter()
      let database = try RSSReaderDatabase(fileURL: fileURL)
      let feed = RSSFeed(title: "Paginated feed", url: feedURL, nextPageURL: oldCursor)
      try database.upsertFeed(feed)
      let store = RSSReaderStore(
        fileURL: fileURL,
        fetchOperation: { url, _, _ in
          let parsed: RSSParsedFeed
          if url == feedURL {
            parsed = RSSParsedFeed(title: "Refreshed", nextPageURL: newCursor)
          } else {
            let attempt = await attempts.next()
            if attempt == 1 {
              await originalPage.markStarted()
              await originalPage.waitForRelease()
            }
            let id = attempt == 1 ? "obsolete-page" : "current-page"
            parsed = RSSParsedFeed(title: "Page", articles: [RSSParsedArticle(id: id, title: id)])
          }
          return RSSFeedFetchResult(
            parsedFeed: parsed, responseURL: url, etag: nil, lastModified: nil, notModified: false
          )
        }
      )
      let obsoletePage = Task { try await store.loadNextFeedPage(feedID: feed.id) }
      await originalPage.waitForStart()
      await store.refresh(feedID: feed.id)
      await originalPage.release()
      let obsoleteCount = try await obsoletePage.value
      XCTAssertEqual(obsoleteCount, 0)
      XCTAssertEqual(store.feeds.first?.nextPageURL, newCursor)
      XCTAssertEqual(try database.feed(id: feed.id)?.nextPageURL, newCursor)
      XCTAssertTrue(store.articleHeaders.isEmpty)

      let newCount = try await store.loadNextFeedPage(feedID: feed.id)
      XCTAssertEqual(newCount, 1)
      XCTAssertEqual(try database.articleHeaders().map(\.title), ["current-page"])
      XCTAssertNil(try database.feed(id: feed.id)?.nextPageURL)
    }
  }

  func testOfflinePrefetchFailurePreservesNewlySavedReadyFullTextAndSearchIndex() async throws {
    let rootURL = temporaryRoot()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let fileURL = rootURL.appendingPathComponent("reader.sqlite")
    let gate = RSSRefreshGate()
    let host = UUID().uuidString.lowercased() + ".example"
    let feedURL = try XCTUnwrap(URL(string: "https://\(host)/feed.xml"))
    let feed = RSSFeed(title: "Truncated entries", url: feedURL)
    let articles = try ["first", "second", "target"].map { id in
      let link = try XCTUnwrap(URL(string: "https://\(host)/\(id)"))
      return RSSArticle(
        id: id, feedID: feed.id, title: "Teaser", link: link, summaryHTML: "<p>Teaser</p>"
      )
    }
    let target = articles[2]
    let service = RSSArticleFullTextService(
      pageClient: RSSArticlePageClient(downloadOperation: { request, _, _ in
        if request.url != target.link {
          await gate.markStarted()
          await gate.waitForRelease()
        }
        throw URLError(.cannotConnectToHost)
      })
    )
    let database = try RSSReaderDatabase(fileURL: fileURL)
    try database.upsertFeed(feed)
    try database.upsertArticles(articles)
    let store = RSSReaderStore(fileURL: fileURL, fullTextService: service)
    let prefetch = Task {
      await store.prefetchFullTextForOfflineCache(articleIDs: articles.map(\.id))
    }
    await gate.waitForStart()
    let successful = RSSArticleFullTextRecord.ready(
      articleID: target.id, contentHTML: "<p>verdantsearchtoken</p>",
      plainText: "verdantsearchtoken", sourceURL: target.link, confidence: 0.9,
      attemptedAt: Date(timeIntervalSince1970: 2_000_000_000)
    )
    let written = try await store.saveFullTextRecordIfCurrentSourceAsync(successful)
    await gate.release()
    let prefetchCount = await prefetch.value

    XCTAssertTrue(written)
    XCTAssertEqual(prefetchCount, 0)
    let reopened = try RSSReaderReadAccess(databaseURL: fileURL)
    XCTAssertEqual(try reopened.fullText(articleID: target.id), successful)
    XCTAssertEqual(try reopened.articles(search: "verdantsearchtoken").map(\.id), [target.id])
    XCTAssertEqual(try database.fullTextRecord(articleID: articles[0].id)?.status, .failed)
  }

  private func temporaryRoot() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSReaderMaintenanceTests-\(UUID().uuidString)", isDirectory: true)
  }
}

private actor RSSRefreshConcurrencyProbe {
  private var active = 0
  private var maximumActive = 0

  func enter() {
    active += 1
    maximumActive = max(maximumActive, active)
  }

  func leave() {
    active = max(0, active - 1)
  }

  func maximum() -> Int {
    maximumActive
  }
}

private actor RSSRefreshCallCounter {
  private var value = 0

  func next() -> Int {
    value += 1
    return value
  }
}

private actor RSSRefreshGate {
  private var started = false
  private var released = false
  private var startWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

  func markStarted() {
    started = true
    let waiters = startWaiters
    startWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  func waitForStart() async {
    if started { return }
    await withCheckedContinuation { continuation in
      startWaiters.append(continuation)
    }
  }

  func release() {
    released = true
    let waiters = releaseWaiters
    releaseWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  func waitForRelease() async {
    if released { return }
    await withCheckedContinuation { continuation in
      releaseWaiters.append(continuation)
    }
  }
}
