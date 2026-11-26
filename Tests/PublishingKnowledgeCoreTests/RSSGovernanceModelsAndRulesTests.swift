import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class RSSGovernanceModelsAndRulesTests: XCTestCase {
  func testArticleEnclosureInfersAudioVideoAndOtherFromMimeAndExtension() throws {
    let audioByMime = RSSArticleEnclosure(
      url: try XCTUnwrap(URL(string: "https://example.com/media/episode")),
      mimeType: "audio/mpeg; charset=utf-8",
      byteLength: 2_048,
      durationSeconds: 125,
      title: "  第一期  "
    )
    XCTAssertEqual(audioByMime.kind, .audio)
    XCTAssertEqual(audioByMime.mimeType, "audio/mpeg; charset=utf-8")
    XCTAssertEqual(audioByMime.byteLength, 2_048)
    XCTAssertEqual(audioByMime.durationSeconds, 125)
    XCTAssertEqual(audioByMime.title, "第一期")

    let audioByExt = RSSArticleEnclosure(
      url: try XCTUnwrap(URL(string: "https://example.com/pod.m4a")),
      byteLength: 0,
      durationSeconds: -3
    )
    XCTAssertEqual(audioByExt.kind, .audio)
    XCTAssertNil(audioByExt.byteLength)
    XCTAssertNil(audioByExt.durationSeconds)

    let videoByMime = RSSArticleEnclosure(
      url: try XCTUnwrap(URL(string: "https://example.com/stream")),
      mimeType: "VIDEO/mp4"
    )
    XCTAssertEqual(videoByMime.kind, .video)

    let videoByExt = RSSArticleEnclosure(
      url: try XCTUnwrap(URL(string: "https://example.com/clip.webm"))
    )
    XCTAssertEqual(videoByExt.kind, .video)

    let other = RSSArticleEnclosure(
      url: try XCTUnwrap(URL(string: "https://example.com/archive.zip")),
      mimeType: "application/zip"
    )
    XCTAssertEqual(other.kind, .other)
  }

  func testSmartViewDefaultsAndEvaluatorCoverAllPredicates() throws {
    let builtIns = RSSSmartView.builtInViews
    XCTAssertEqual(builtIns.count, 3)

    let blankView = RSSSmartView(
      name: "  ",
      iconName: " ",
      unreadOnly: true,
      starredOnly: false,
      hasHighlights: true,
      hasAudioEnclosure: true,
      publishedWithinDays: 0,
      folder: " Tech ",
      tags: ["Swift", "swift"],
      query: "  concurrency -deprecated "
    )
    XCTAssertEqual(blankView.name, "智能视图")
    XCTAssertEqual(blankView.iconName, "tray.full")
    XCTAssertNil(blankView.publishedWithinDays)
    XCTAssertEqual(blankView.folder, "Tech")
    XCTAssertEqual(blankView.tags, ["Swift"])

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let feed = RSSFeed(
      title: "Swift Weekly",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      folder: "Tech"
    )
    let feedByID = [feed.id: feed]
    let matchingHeader = RSSArticleHeader(
      id: "art-1",
      feedID: feed.id,
      title: "Structured Concurrency Guide",
      author: "Alice",
      publishedAt: now.addingTimeInterval(-3_600),
      readableSummary: "Modern async tasks",
      tags: ["Swift", "Actors"],
      enclosures: [
        RSSArticleEnclosure(
          url: try XCTUnwrap(URL(string: "https://example.com/ep1.mp3")),
          mimeType: "audio/mpeg"
        )
      ]
    )
    let richView = RSSSmartView(
      name: "精选听读",
      unreadOnly: true,
      starredOnly: false,
      hasHighlights: true,
      hasAudioEnclosure: true,
      publishedWithinDays: 2,
      folder: "Tech",
      tags: ["swift"],
      query: "\"Structured Concurrency\" -deprecated"
    )

    XCTAssertTrue(
      RSSSmartViewEvaluator.matches(
        richView,
        header: matchingHeader,
        feedByID: feedByID,
        highlightedArticleIDs: ["art-1"],
        now: now
      )
    )
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        richView,
        header: matchingHeader,
        feedByID: feedByID,
        highlightedArticleIDs: [],
        now: now
      )
    )
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        richView,
        header: matchingHeader,
        feedByID: feedByID,
        highlightedArticleIDs: ["art-1"],
        now: now.addingTimeInterval(5 * 86_400)
      )
    )

    var readHeader = matchingHeader
    readHeader.readAt = now
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        richView,
        header: readHeader,
        feedByID: feedByID,
        highlightedArticleIDs: ["art-1"],
        now: now
      )
    )

    let starredView = RSSSmartView(name: "Starred", starredOnly: true, query: "fulltext")
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        starredView,
        header: matchingHeader,
        feedByID: feedByID,
        highlightedArticleIDs: [],
        now: now
      )
    )
    var starredHeader = matchingHeader
    starredHeader.isStarred = true
    XCTAssertTrue(
      RSSSmartViewEvaluator.matches(
        starredView,
        header: starredHeader,
        feedByID: feedByID,
        highlightedArticleIDs: [],
        now: now,
        searchableTextProvider: { _ in "fulltext hit" }
      )
    )

    var noAudioHeader = matchingHeader
    noAudioHeader.enclosures = []
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        RSSSmartView(name: "Audio", hasAudioEnclosure: true),
        header: noAudioHeader,
        feedByID: feedByID,
        highlightedArticleIDs: [],
        now: now
      )
    )

    let wrongFolderView = RSSSmartView(name: "Design", folder: "Design")
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        wrongFolderView,
        header: matchingHeader,
        feedByID: feedByID,
        highlightedArticleIDs: [],
        now: now
      )
    )

    let wrongTagView = RSSSmartView(name: "Rust", tags: ["Rust"])
    XCTAssertFalse(
      RSSSmartViewEvaluator.matches(
        wrongTagView,
        header: matchingHeader,
        feedByID: feedByID,
        highlightedArticleIDs: [],
        now: now
      )
    )
  }

  func testAutomationRuleEngineCoversFieldsModesActionsAndHeaderMatching() throws {
    let feed = RSSFeed(
      title: "Swift News",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      customTitle: "我的 Swift 专栏"
    )
    let otherFeedID = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let article = RSSArticle(
      id: "a1",
      feedID: feed.id,
      title: "Swift 6 Concurrency Release",
      author: "Jane Doe",
      publishedAt: now,
      contentHTML: "<p>Complete guide to Sendable checking</p>",
      tags: ["Swift", "Release"]
    )
    let header = RSSArticleHeader(article: article)

    let rules = [
      RSSAutomationRule(
        name: "Disabled",
        isEnabled: false,
        matchField: .title,
        matchMode: .contains,
        pattern: "Swift",
        actionKind: .markRead
      ),
      RSSAutomationRule(
        name: "Other feed",
        isEnabled: true,
        targetFeedIDs: [otherFeedID],
        matchField: .title,
        matchMode: .contains,
        pattern: "Swift",
        actionKind: .markRead
      ),
      RSSAutomationRule(
        name: "Star regex",
        matchField: .title,
        matchMode: .regex,
        pattern: "Swift\\s+6",
        actionKind: .star
      ),
      RSSAutomationRule(
        name: "Tag on body",
        matchField: .body,
        matchMode: .contains,
        pattern: "Sendable",
        actionKind: .addTag,
        actionTag: "精选技术"
      ),
      RSSAutomationRule(
        name: "Notify on author",
        matchField: .author,
        matchMode: .equals,
        pattern: "jane doe",
        actionKind: .notify
      ),
      RSSAutomationRule(
        name: "Mark read on feed notContains",
        matchField: .feedTitle,
        matchMode: .notContains,
        pattern: "SpamFeed",
        actionKind: .markRead
      ),
    ]

    let result = RSSAutomationRuleEngine.applyRules(rules, to: [article], feed: feed, now: now)
    XCTAssertEqual(result.modifiedArticleIDs, ["a1"])
    XCTAssertEqual(result.notifyArticles.map(\.id), ["a1"])
    XCTAssertEqual(result.matchedRuleIDsByArticleID["a1"]?.count, 4)

    let updated = try XCTUnwrap(result.updatedArticles.first)
    XCTAssertTrue(updated.isStarred)
    XCTAssertNotNil(updated.readAt)
    XCTAssertTrue(updated.tags.contains("精选技术"))

    let emptyPattern = RSSAutomationRule(name: " ", pattern: "   ")
    XCTAssertEqual(emptyPattern.name, "自动化规则")
    XCTAssertFalse(
      RSSAutomationRuleEngine.matches(rule: emptyPattern, article: article, feed: feed)
    )

    let badRegex = RSSAutomationRule(
      name: "Bad",
      matchField: .title,
      matchMode: .regex,
      pattern: "[unclosed"
    )
    XCTAssertFalse(RSSAutomationRuleEngine.matches(rule: badRegex, article: article, feed: feed))

    let tagNotContains = RSSAutomationRule(
      name: "No ads tag",
      matchField: .tag,
      matchMode: .notContains,
      pattern: "Sponsor"
    )
    XCTAssertTrue(
      RSSAutomationRuleEngine.matchesHeader(rule: tagNotContains, header: header, feed: feed)
    )

    let tagContains = RSSAutomationRule(
      name: "Has Swift",
      matchField: .tag,
      matchMode: .contains,
      pattern: "swift"
    )
    XCTAssertTrue(
      RSSAutomationRuleEngine.matchesHeader(rule: tagContains, header: header, feed: feed)
    )

    let noRules = RSSAutomationRuleEngine.applyRules([], to: [article], feed: feed, now: now)
    XCTAssertTrue(noRules.modifiedArticleIDs.isEmpty)
  }

  @MainActor
  func testInvalidEnabledRuleSavePreservesPreviousRuleAndCanStillDisable() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let suite = "RuleValidationTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fileURL = root.appendingPathComponent("reader.sqlite")
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true)
      }, userDefaults: defaults, bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL))
    var rule = RSSAutomationRule(name: "Synthetic", matchMode: .regex, pattern: "Swift")
    try store.upsertAutomationRule(rule)
    rule.pattern = "["
    XCTAssertThrowsError(try store.upsertAutomationRule(rule))
    XCTAssertEqual(store.automationRules.first?.pattern, "Swift")
    rule.isEnabled = false
    XCTAssertNoThrow(try store.upsertAutomationRule(rule))
    XCTAssertEqual(store.automationRules.first?.isEnabled, false)
  }

  func testRulesCompileRegexOncePerBatchIncludingInvalidPatterns() throws {
    let feed = RSSFeed(
      title: "Synthetic", url: try XCTUnwrap(URL(string: "https://example.invalid/feed")))
    let rules = [
      RSSAutomationRule(
        name: "Valid", matchField: .tag, matchMode: .regex, pattern: "swift", actionKind: .star),
      RSSAutomationRule(
        name: "Invalid", matchField: .title, matchMode: .regex, pattern: "[", actionKind: .markRead),
    ]
    let articles = (0..<50).map {
      RSSArticle(
        id: "batch-\($0)", feedID: feed.id, title: "Synthetic", tags: ["other", "SWIFT", "code"])
    }
    var compiled: [String] = []
    let result = RSSAutomationRuleEngine.applyRules(rules, to: articles, feed: feed, now: Date()) {
      pattern in
      compiled.append(pattern)
      return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
    XCTAssertEqual(compiled, ["swift", "["])
    XCTAssertEqual(result.modifiedArticleIDs.count, 50)
    XCTAssertTrue(result.updatedArticles.allSatisfy { $0.isStarred && !$0.isRead })
    for article in articles {
      XCTAssertTrue(RSSAutomationRuleEngine.matches(rule: rules[0], article: article, feed: feed))
      XCTAssertFalse(RSSAutomationRuleEngine.matches(rule: rules[1], article: article, feed: feed))
    }

    let cancelledEvaluationExpectation = expectation(description: "cancelled task rule evaluation")
    let cancelledTask = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      let nonThrowing = RSSAutomationRuleEngine.applyRules(rules, to: articles, feed: feed)
      XCTAssertEqual(nonThrowing.updatedArticles.count, articles.count)
      XCTAssertEqual(nonThrowing.modifiedArticleIDs.count, articles.count)
      XCTAssertThrowsError(
        try RSSAutomationRuleEngine.applyRulesCancellable(rules, to: articles, feed: feed)
      )
      cancelledEvaluationExpectation.fulfill()
    }
    wait(for: [cancelledEvaluationExpectation], timeout: 2.0)
    _ = cancelledTask
  }

  func testFullTextRebuildFinalizesStatementWhenSQLiteStepIsInterrupted() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let database = try RSSReaderDatabase(fileURL: root.appendingPathComponent("reader.sqlite"))
    func statementCount() -> Int {
      var count = 0
      var cursor = sqlite3_next_stmt(database.handle, nil)
      while let statement = cursor {
        count += 1
        cursor = sqlite3_next_stmt(database.handle, statement)
      }
      return count
    }
    try database.withLock {
      let before = statementCount()
      sqlite3_progress_handler(database.handle, 1, { _ in 1 }, nil)
      defer { sqlite3_progress_handler(database.handle, 0, nil, nil) }
      XCTAssertThrowsError(try database.rebuildAllArticleFullTextUnlocked())
      XCTAssertEqual(statementCount(), before)
    }
    try database.withLock { try database.rebuildAllArticleFullTextUnlocked() }
  }

  func testLegacyFeedIssueMigrationFinalizesSelectStatementOnSuccessAndInterruption() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let database = try RSSReaderDatabase(fileURL: root.appendingPathComponent("reader.sqlite"))
    let feed = RSSFeed(
      title: "Legacy Feed",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml"))
    )
    try database.upsertFeed(feed)

    func statementCount() -> Int {
      var count = 0
      var cursor = sqlite3_next_stmt(database.handle, nil)
      while let statement = cursor {
        count += 1
        cursor = sqlite3_next_stmt(database.handle, statement)
      }
      return count
    }

    try database.withLock {
      let sql =
        "UPDATE rss_feeds SET last_issue_json = NULL, last_error = 'legacy connection timeout' WHERE id = '\(feed.id.uuidString)';"
      XCTAssertEqual(sqlite3_exec(database.handle, sql, nil, nil, nil), SQLITE_OK)
      let before = statementCount()
      sqlite3_progress_handler(database.handle, 1, { _ in 1 }, nil)
      do {
        try database.migrateLegacyFeedIssuesUnlocked()
        sqlite3_progress_handler(database.handle, 0, nil, nil)
        XCTFail("Expected migration select step to be interrupted")
      } catch {
        sqlite3_progress_handler(database.handle, 0, nil, nil)
      }
      XCTAssertEqual(statementCount(), before)

      try database.migrateLegacyFeedIssuesUnlocked()
      XCTAssertEqual(statementCount(), before)
    }

    let migratedFeed = try XCTUnwrap(try database.feeds().first { $0.id == feed.id })
    XCTAssertEqual(migratedFeed.lastIssue?.userMessage, "legacy connection timeout")
  }

  func testSchemaV8MigrationFromV7ReadAccessAndGovernanceDatabaseCRUD() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSSchemaV8Migration-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let dbURL = root.appendingPathComponent("reader.sqlite")
    let feedID = UUID()
    try seedLegacySchemaV7Database(at: dbURL, feedID: feedID)

    let migratedDB = try RSSReaderDatabase(fileURL: dbURL)
    let articles = try migratedDB.articles()
    XCTAssertEqual(articles.map(\.id), ["v7-article"])

    let ftsHits = try migratedDB.articleHeaders(
      for: .all,
      searchText: "migrationnote",
      unreadOnly: false,
      limit: 20,
      offset: 0
    )
    XCTAssertEqual(ftsHits.map(\.id), ["v7-article"])

    let customView = RSSSmartView(
      name: "未读精选",
      iconName: "sparkles",
      unreadOnly: true,
      publishedWithinDays: 7,
      tags: ["Swift"]
    )
    try migratedDB.upsertSmartView(customView)
    XCTAssertTrue(try migratedDB.smartViews().contains { $0.id == customView.id })
    try migratedDB.deleteSmartView(id: customView.id)
    XCTAssertFalse(try migratedDB.smartViews().contains { $0.id == customView.id })

    let rule = RSSAutomationRule(
      name: "Star Swift",
      targetFeedIDs: [feedID],
      matchField: .title,
      matchMode: .contains,
      pattern: "Swift",
      actionKind: .star
    )
    try migratedDB.upsertAutomationRule(rule)
    XCTAssertEqual(try migratedDB.automationRules().map(\.id), [rule.id])
    try migratedDB.deleteAutomationRule(id: rule.id)
    XCTAssertTrue(try migratedDB.automationRules().isEmpty)

    let summary = RSSArticleAISummary(
      articleID: "v7-article",
      bullets: ["要点一", " "],
      thesis: "核心观点",
      suggestedTags: ["Swift", "SQLite"],
      model: "gpt-4.1",
      providerName: "Test",
      contentHash: "hash1"
    )
    try migratedDB.upsertAISummary(summary)
    XCTAssertEqual(try migratedDB.aiSummary(articleID: "v7-article")?.thesis, "核心观点")
    XCTAssertEqual(try migratedDB.aiSummaries().count, 1)

    let readAccess = try RSSReaderReadAccess(databaseURL: dbURL)
    XCTAssertEqual(try readAccess.feeds().map(\.id), [feedID])
    XCTAssertEqual(try readAccess.aiSummary(articleID: "v7-article")?.thesis, "核心观点")
    XCTAssertEqual(try readAccess.highlights(articleID: "v7-article").count, 1)
    XCTAssertNotNil(try readAccess.fullText(articleID: "v7-article"))
  }

  @MainActor
  func testStoreGovernanceActionsDeduplicationRedirectsPaginationAndLegacyRules() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSStoreGovernance-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let suiteName = "RSSStoreGovernanceTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fileURL = root.appendingPathComponent("reader.sqlite")
    let sharedDigestURL = root.appendingPathComponent("shared/unread_digest.json")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let page2URL = try XCTUnwrap(URL(string: "https://example.com/feed/page2.xml"))

    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { url, _, _ in
        XCTAssertEqual(url, page2URL)
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(
            title: "Feed One",
            siteURL: URL(string: "https://example.com"),
            articles: [
              RSSParsedArticle(
                id: "page2-art",
                title: "重要发布：Page 2 Article",
                link: URL(string: "https://example.com/post-2?utm_source=rss"),
                author: "Bob",
                publishedAt: now.addingTimeInterval(-60),
                summaryHTML: "<p>New item on page 2</p>",
                contentHTML: "<p>New item on page 2</p>",
                tags: ["Swift"]
              )
            ],
            nextPageURL: page2URL
          ),
          responseURL: page2URL,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      },
      userDefaults: defaults
    )
    store.configureSharedDigestOutputURL(sharedDigestURL)

    let feedOneID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      title: "Feed One"
    )
    let feedTwoID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://mirror.example.com/feed.xml")),
      title: "Mirror Feed"
    )

    try store.updateFeedMetadata(
      feedID: feedOneID,
      customTitle: "  主订阅  ",
      folder: " Engineering/Swift ",
      isPinned: true,
      isPaused: false,
      isMutedFromUnreadCounts: false,
      isVIP: true,
      autoFullTextOverride: true,
      autoTranslateOverride: false,
      customRefreshIntervalMinutes: 30
    )
    XCTAssertEqual(store.availableFolders, ["Engineering/Swift"])
    XCTAssertThrowsError(
      try store.updateFeedMetadata(
        feedID: UUID(),
        customTitle: nil,
        folder: nil,
        isPinned: false,
        isPaused: false,
        isMutedFromUnreadCounts: false,
        isVIP: false,
        autoFullTextOverride: nil,
        autoTranslateOverride: nil,
        customRefreshIntervalMinutes: nil
      )
    )

    var redirectedFeed = try XCTUnwrap(store.feeds.first { $0.id == feedOneID })
    redirectedFeed.pendingPermanentRedirectURL = URL(string: "https://example.com/new-feed.xml")
    redirectedFeed.nextPageURL = page2URL
    let database = try RSSReaderDatabase(fileURL: fileURL)
    try database.upsertFeed(redirectedFeed)

    let existingArticles = [
      RSSArticle(
        id: "art-newest",
        feedID: feedOneID,
        title: "Newest Article",
        link: URL(string: "https://example.com/shared/?utm_medium=social&id=1"),
        publishedAt: now,
        summaryHTML: "<p>Alpha</p>",
        tags: ["News"]
      ),
      RSSArticle(
        id: "art-middle",
        feedID: feedTwoID,
        title: "Mirror Shared Article",
        link: URL(string: "https://example.com/shared?id=1&fbclid=123#top"),
        publishedAt: now.addingTimeInterval(-100),
        summaryHTML: "<p>Duplicate starred</p>",
        isStarred: true,
        tags: ["News"]
      ),
      RSSArticle(
        id: "art-oldest",
        feedID: feedOneID,
        title: "Oldest Article",
        link: URL(string: "https://example.com/old"),
        publishedAt: now.addingTimeInterval(-200),
        summaryHTML: "<p>Older</p>"
      ),
    ]
    try database.upsertArticles(existingArticles)

    let reloadStore = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { url, _, _ in
        XCTAssertEqual(url, page2URL)
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(
            title: "Feed One",
            articles: [
              RSSParsedArticle(
                id: "page2-art",
                title: "重要发布：Page 2 Article",
                link: URL(string: "https://example.com/post-2"),
                publishedAt: now.addingTimeInterval(-60),
                summaryHTML: "<p>Page 2</p>",
                contentHTML: "<p>Page 2</p>",
                tags: ["Swift"]
              )
            ],
            nextPageURL: page2URL
          ),
          responseURL: page2URL,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      },
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL)
    )
    reloadStore.configureSharedDigestOutputURL(sharedDigestURL)

    let notifyRule = RSSAutomationRule(
      name: "Important Notify",
      matchField: .title,
      matchMode: .contains,
      pattern: "重要发布",
      actionKind: .notify
    )
    try reloadStore.upsertAutomationRule(notifyRule)
    let insertedPage2 = try await reloadStore.loadNextFeedPage(feedID: feedOneID)
    XCTAssertEqual(insertedPage2, 1)
    XCTAssertNil(reloadStore.feeds.first { $0.id == feedOneID }?.nextPageURL)
    XCTAssertEqual(reloadStore.recentNotificationEvents.count, 1)

    let customView = RSSSmartView(name: "Custom View", unreadOnly: true)
    try reloadStore.upsertSmartView(customView)
    XCTAssertTrue(reloadStore.smartViews.contains { $0.id == customView.id })
    try reloadStore.deleteSmartView(id: RSSSmartView.todayPicksID)
    XCTAssertTrue(reloadStore.smartViews.contains { $0.id == RSSSmartView.todayPicksID })
    try reloadStore.deleteSmartView(id: customView.id)
    XCTAssertFalse(reloadStore.smartViews.contains { $0.id == customView.id })

    let summary = RSSArticleAISummary(
      articleID: "art-newest",
      bullets: ["Bullet"],
      thesis: "Thesis",
      suggestedTags: ["Swift"],
      model: "gpt",
      providerName: "Provider",
      contentHash: "h"
    )
    try reloadStore.saveAISummary(summary)
    XCTAssertEqual(reloadStore.aiSummary(for: "art-newest")?.thesis, "Thesis")

    reloadStore.updateCrossFeedDeduplicationSettings(enabled: true)
    reloadStore.updateVIPNotificationsSettings(enabled: true)
    reloadStore.updateMenuBarPeekSettings(enabled: true)
    XCTAssertTrue(reloadStore.menuBarPeekEnabled)

    let deduped = reloadStore.deduplicatedHeaders(from: reloadStore.articleHeaders)
    XCTAssertTrue(deduped.contains { $0.id == "art-middle" })
    XCTAssertFalse(deduped.contains { $0.id == "art-newest" })

    reloadStore.updateCrossFeedDeduplicationSettings(enabled: false)
    XCTAssertEqual(
      reloadStore.deduplicatedHeaders(from: reloadStore.articleHeaders).count,
      reloadStore.articleHeaders.count
    )

    let ordered = reloadStore.articleHeaders(for: .all)
    let markedBefore = reloadStore.markArticlesRead(
      relativeTo: "art-middle",
      direction: .before,
      in: ordered,
      includeAnchor: false
    )
    XCTAssertGreaterThanOrEqual(markedBefore, 1)
    let markedAfter = reloadStore.markArticlesRead(
      relativeTo: "art-middle",
      direction: .after,
      in: ordered,
      includeAnchor: true
    )
    XCTAssertGreaterThanOrEqual(markedAfter, 1)

    try reloadStore.acceptPermanentRedirect(feedID: feedOneID)
    XCTAssertEqual(
      reloadStore.feeds.first { $0.id == feedOneID }?.url.absoluteString,
      "https://example.com/new-feed.xml"
    )

    var dismissFeed = try XCTUnwrap(reloadStore.feeds.first { $0.id == feedTwoID })
    dismissFeed.pendingPermanentRedirectURL = URL(string: "https://mirror.example.com/v2.xml")
    try database.upsertFeed(dismissFeed)
    let dismissStore = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true
        )
      },
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL)
    )
    try dismissStore.dismissPermanentRedirect(feedID: feedTwoID)
    XCTAssertNil(dismissStore.feeds.first { $0.id == feedTwoID }?.pendingPermanentRedirectURL)

    let starOldRule = RSSAutomationRule(
      name: "Star Older",
      matchField: .title,
      matchMode: .contains,
      pattern: "Oldest",
      actionKind: .star
    )
    try dismissStore.upsertAutomationRule(starOldRule)
    let appliedCount = try await dismissStore.applyAutomationRulesToExistingArticles()
    XCTAssertEqual(appliedCount, 1)
    try dismissStore.deleteAutomationRule(id: starOldRule.id)

    XCTAssertTrue(FileManager.default.fileExists(atPath: sharedDigestURL.path))
  }

  @MainActor
  func testApplyAutomationRulesWorksOnLegacyJSONFallback() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSLegacyRules-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let suiteName = "RSSLegacyRules-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fileURL = root.appendingPathComponent("reader.json")
    let feed = RSSFeed(
      title: "Legacy Feed",
      url: try XCTUnwrap(URL(string: "https://example.com/rss.xml"))
    )
    let article = RSSArticle(
      id: "legacy-1",
      feedID: feed.id,
      title: "Legacy Swift Item",
      summaryHTML: "<p>Body</p>"
    )
    let bootstrap = RSSReaderBootstrap(
      databaseURL: root.appendingPathComponent("reader.sqlite"),
      legacyURL: fileURL,
      feeds: [feed],
      articleHeaders: [RSSArticleHeader(article: article)],
      highlights: [],
      mediaAssets: [],
      legacyArticles: [article],
      articleCount: 1,
      loadedAllArticleHeaders: true,
      statusMessage: nil,
      errorMessage: nil,
      database: nil
    )
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true
        )
      },
      userDefaults: defaults,
      bootstrap: bootstrap
    )
    try store.upsertAutomationRule(
      RSSAutomationRule(
        name: "Auto Star Legacy",
        matchField: .title,
        matchMode: .contains,
        pattern: "Legacy",
        actionKind: .star
      )
    )
    let count = try await store.applyAutomationRulesToExistingArticles()
    XCTAssertEqual(count, 1)
    XCTAssertTrue(store.articleHeaders.first?.isStarred == true)
  }

  func testOPMLNestedFoldersAndPrivacyRedactionRoundTrip() throws {
    let subscriptions = [
      RSSOPMLSubscription(
        title: "Swift Blog",
        url: try XCTUnwrap(URL(string: "https://swift.org/feed.xml?token=secret123")),
        siteURL: try XCTUnwrap(URL(string: "https://swift.org")),
        folder: "Engineering / Compilers"
      ),
      RSSOPMLSubscription(
        title: "Root Feed",
        url: try XCTUnwrap(URL(string: "https://example.com/rss.xml")),
        siteURL: try XCTUnwrap(URL(string: "https://example.com"))
      ),
    ]

    let redactedData = try RSSOPMLWriter.makeDocument(
      subscriptions: subscriptions,
      title: "My Feeds",
      privacyAction: .redactCredentialQueryValues
    )
    let parsed = try RSSOPMLParser.parse(data: redactedData)
    XCTAssertEqual(parsed.count, 2)
    XCTAssertEqual(parsed[0].folder, "Engineering/Compilers")
    XCTAssertFalse(parsed[0].url.absoluteString.contains("secret123"))
    XCTAssertNil(parsed[1].folder)

    let excludedResult = try RSSOPMLWriter.prepareDocument(
      subscriptions: subscriptions,
      privacyAction: .excludeSubscriptionsWithCredentialQuery
    )
    XCTAssertEqual(excludedResult.exportedSubscriptionCount, 1)
    XCTAssertEqual(excludedResult.excludedSubscriptionCount, 1)
  }

  @MainActor
  func testDatabaseQueriesMutationsSchemaValidationWorkerAndStoreEdgeBranches() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSGovernanceEdges-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    // 1. Database queries, enclosures roundtrip/corrupt fallback, smartView tags corrupt fallback, deleteHighlight, matchingArticleIDs("OR"), unreadCount, SchemaV8 missing column.
    let dbURL = root.appendingPathComponent("queries.sqlite")
    let db = try RSSReaderDatabase(fileURL: dbURL)
    let feed = RSSFeed(
      title: "Tech Feed",
      url: try XCTUnwrap(URL(string: "https://tech.example.com/feed.xml")),
      folder: "Tech"
    )
    try db.upsertFeed(feed)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let audioURL = try XCTUnwrap(URL(string: "https://tech.example.com/pod.mp3"))
    let matchingArticle = RSSArticle(
      id: "q-match",
      feedID: feed.id,
      title: "Swift Actors Guide",
      publishedAt: Date(),
      summaryHTML: "<p>Swift summary</p>",
      contentHTML: "<p>Swift actors body</p>",
      tags: ["Swift"],
      enclosures: [RSSArticleEnclosure(url: audioURL, mimeType: "audio/mpeg", durationSeconds: 90)]
    )
    let starredArticle = RSSArticle(
      id: "q-star",
      feedID: feed.id,
      title: "Starred Spam Note",
      publishedAt: Date(),
      summaryHTML: "<p>spam keyword</p>",
      isStarred: true,
      tags: ["Star"]
    )
    try db.upsertArticles([matchingArticle, starredArticle])
    let highlightID = UUID()
    try db.saveHighlight(
      RSSArticleHighlight(
        id: highlightID,
        articleID: "q-match",
        text: "Actors isolate mutable state",
        note: "important note"
      )
    )
    let fullView = RSSSmartView(
      name: "Full Predicate View",
      unreadOnly: true,
      starredOnly: false,
      hasHighlights: true,
      hasAudioEnclosure: true,
      publishedWithinDays: 7,
      folder: "Tech",
      tags: ["swift"],
      query: "swift -spam"
    )
    try db.upsertSmartView(fullView)
    let starredOnlyView = RSSSmartView(name: "Starred View", starredOnly: true)
    try db.upsertSmartView(starredOnlyView)

    let folderResults = try db.articleHeaders(
      for: .folder(" Tech "),
      searchText: "swift -spam",
      unreadOnly: true
    )
    XCTAssertEqual(folderResults.map(\.id), ["q-match"])
    XCTAssertTrue(
      try db.articleHeaders(for: .smartView(UUID()), searchText: "", unreadOnly: false).isEmpty
    )
    let richResults = try db.articleHeaders(
      for: .smartView(fullView.id),
      searchText: "",
      unreadOnly: false
    )
    XCTAssertEqual(richResults.map(\.id), ["q-match"])
    let starredResults = try db.articleHeaders(
      for: .smartView(starredOnlyView.id),
      searchText: "",
      unreadOnly: false
    )
    XCTAssertEqual(starredResults.map(\.id), ["q-star"])
    XCTAssertEqual(try db.unreadArticleCount(), 2)
    XCTAssertEqual(RSSReaderDatabase.ftsQuery(for: "swift"), "\"swift\"*")
    XCTAssertTrue(try db.matchingArticleIDs(query: "OR").isEmpty)

    try db.deleteHighlight(id: highlightID)
    XCTAssertTrue(try db.highlights(articleID: "q-match").isEmpty)

    // Corrupt enclosures_json and smartView tags_json fallback.
    try db.execute("UPDATE rss_articles SET enclosures_json = 'not-json' WHERE id = 'q-match';")
    XCTAssertTrue(try XCTUnwrap(db.article(id: "q-match")).enclosures.isEmpty)
    try db.execute("UPDATE rss_smart_views SET tags_json = 'not-json';")
    XCTAssertTrue(try db.smartViews().allSatisfy { $0.tags.isEmpty })

    // Corrupt Schema V8 contract (missing required column on rss_smart_views).
    let brokenSchemaURL = root.appendingPathComponent("broken-schema.sqlite")
    let brokenDB = try RSSReaderDatabase(fileURL: brokenSchemaURL)
    try brokenDB.execute(
      """
      DROP TABLE rss_smart_views;
      CREATE TABLE rss_smart_views (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL);
      """
    )
    XCTAssertThrowsError(try RSSReaderDatabase(fileURL: brokenSchemaURL))

    // 2. RSSRefreshWorker branches.
    let workerFeedURL = try XCTUnwrap(URL(string: "https://worker.example.com/feed.xml"))
    let workerFeed = RSSFeed(title: "Worker Feed", url: workerFeedURL, isVIP: true)
    let req = RSSReaderStore.RefreshRequest(
      feedID: workerFeed.id,
      url: workerFeedURL,
      etag: nil,
      lastModified: nil,
      startedAt: now
    )

    // Pre-cancelled Task
    let cancelledTask = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await RSSRefreshWorker.run(
        request: req,
        feed: workerFeed,
        fetchOutcome: .init(request: req, result: nil, issue: nil),
        baseHeaders: [],
        baseHighlights: [],
        legacyArticles: [],
        automationRules: [],
        feedBodyOfflineCacheEnabled: true,
        database: nil,
        beforePersistenceHook: nil
      )
    }
    let preCancelled = await cancelledTask.value
    XCTAssertTrue(preCancelled.skipped)
    XCTAssertEqual(preCancelled.issue?.category, .cancelled)

    // Failure with issue == nil and database == nil
    let unknownFailure = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(request: req, result: nil, issue: nil),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: nil,
      beforePersistenceHook: nil
    )
    XCTAssertFalse(unknownFailure.succeeded)
    XCTAssertTrue(unknownFailure.persisted)

    // Failure with cancelled issue
    let cancelledIssue = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(request: req, result: nil, issue: .cancelled()),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: nil,
      beforePersistenceHook: nil
    )
    XCTAssertTrue(cancelledIssue.skipped)

    // Failure where updateFeedHealthIfURLMatches throws (rss_feeds missing)
    let noFeedsDB = try RSSReaderDatabase(fileURL: root.appendingPathComponent("nofeeds.sqlite"))
    try noFeedsDB.execute("DROP TABLE rss_feeds;")
    let healthThrow = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(
        request: req,
        result: nil,
        issue: RSSFeedIssue(
          stage: .transport,
          category: .offline,
          retryStrategy: .automatic,
          userMessage: "Offline"
        )
      ),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: noFeedsDB,
      beforePersistenceHook: nil
    )
    XCTAssertFalse(healthThrow.persisted)
    XCTAssertNotNil(healthThrow.persistenceError)
    XCTAssertNotNil(healthThrow.updatedFeed.nextRetryAt)

    // Success merge on legacyArticles (database == nil) + VIP feed notification
    let legacySuccess = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(
        request: req,
        result: RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(
            title: "Worker Feed",
            articles: [
              RSSParsedArticle(
                id: "vip-1",
                title: "VIP Breaking News",
                link: URL(string: "https://worker.example.com/1"),
                summaryHTML: "<p>VIP</p>"
              )
            ]
          ),
          responseURL: workerFeedURL,
          etag: nil,
          lastModified: nil,
          notModified: false
        ),
        issue: nil
      ),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [RSSArticle(id: "old", feedID: workerFeed.id, title: "Old")],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: nil,
      beforePersistenceHook: nil
    )
    XCTAssertTrue(legacySuccess.succeeded)
    XCTAssertEqual(legacySuccess.notificationEvents.first?.reason, .vipFeed)

    // Cancelled during beforePersistenceHook
    let hookBox = TaskCancellationHookBox()
    let cancelAfterHookTask = Task {
      await RSSRefreshWorker.run(
        request: req,
        feed: workerFeed,
        fetchOutcome: .init(
          request: req,
          result: RSSFeedFetchResult(
            parsedFeed: nil,
            responseURL: workerFeedURL,
            etag: nil,
            lastModified: nil,
            notModified: true
          ),
          issue: nil
        ),
        baseHeaders: [],
        baseHighlights: [],
        legacyArticles: [],
        automationRules: [],
        feedBodyOfflineCacheEnabled: true,
        database: nil,
        beforePersistenceHook: {
          await hookBox.cancelStoredTask()
        }
      )
    }
    await hookBox.setTask(cancelAfterHookTask)
    let cancelledAfterHook = await cancelAfterHookTask.value
    XCTAssertTrue(cancelledAfterHook.skipped)

    // Database URL mismatch causes upsertFeedAndArticlesIfURLMatches == nil -> skipped
    let mismatchDBURL = root.appendingPathComponent("mismatch.sqlite")
    let mismatchDB = try RSSReaderDatabase(fileURL: mismatchDBURL)
    var changedURLFeed = workerFeed
    changedURLFeed.url = try XCTUnwrap(URL(string: "https://worker.example.com/other.xml"))
    try mismatchDB.upsertFeed(changedURLFeed)
    let skippedMismatch = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(
        request: req,
        result: RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: workerFeedURL,
          etag: nil,
          lastModified: nil,
          notModified: true
        ),
        issue: nil
      ),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: mismatchDB,
      beforePersistenceHook: nil
    )
    XCTAssertTrue(skippedMismatch.skipped)
    XCTAssertFalse(skippedMismatch.persisted)

    // Database articles read fails -> persistenceFailureResult succeeds health update
    let partialCorruptDB = try RSSReaderDatabase(
      fileURL: root.appendingPathComponent("partial-corrupt.sqlite")
    )
    try partialCorruptDB.upsertFeed(workerFeed)
    try partialCorruptDB.execute("DROP TABLE rss_articles;")
    let articlesFailWorker = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(
        request: req,
        result: RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(
            title: "Worker Feed",
            articles: [RSSParsedArticle(id: "missing-article-table", title: "Article")]
          ),
          responseURL: workerFeedURL,
          etag: nil,
          lastModified: nil,
          notModified: false
        ),
        issue: nil
      ),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: partialCorruptDB,
      beforePersistenceHook: nil
    )
    XCTAssertFalse(articlesFailWorker.succeeded)
    XCTAssertTrue(articlesFailWorker.persisted)

    // Upsert throws AND updateFeedHealthIfURLMatches throws (drop rss_feeds inside hook)
    let dropInHookDB = try RSSReaderDatabase(
      fileURL: root.appendingPathComponent("drop-in-hook.sqlite")
    )
    try dropInHookDB.upsertFeed(workerFeed)
    let dropInHookResult = await RSSRefreshWorker.run(
      request: req,
      feed: workerFeed,
      fetchOutcome: .init(
        request: req,
        result: RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: workerFeedURL,
          etag: nil,
          lastModified: nil,
          notModified: true
        ),
        issue: nil
      ),
      baseHeaders: [],
      baseHighlights: [],
      legacyArticles: [],
      automationRules: [],
      feedBodyOfflineCacheEnabled: true,
      database: dropInHookDB,
      beforePersistenceHook: {
        try? dropInHookDB.execute("DROP TABLE rss_feeds;")
      }
    )
    XCTAssertFalse(dropInHookResult.persisted)
    XCTAssertNotNil(dropInHookResult.persistenceError)

    // 3. Store governance, search, LRU removeAll, loadLegacyFallback, default client & retryTimer.
    let suiteName = "RSSGovEdgesStore-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // Canonical URL + dedup unstarred->starred + query sorting
    let u1 = try XCTUnwrap(URL(string: "https://example.com/item/?b=2&a=2&a=1&utm_source=x"))
    let u2 = try XCTUnwrap(URL(string: "https://example.com/item?a=1&a=2&b=2#sec"))
    XCTAssertEqual(
      RSSReaderStore.canonicalArticleLinkKey(for: u1),
      RSSReaderStore.canonicalArticleLinkKey(for: u2)
    )
    if let unparsed = URL(string: "https://example.com/path#a#b") {
      _ = RSSReaderStore.canonicalArticleLinkKey(for: unparsed)
    }
    let hUnstarred = RSSArticleHeader(
      id: "u",
      feedID: feed.id,
      title: "U",
      link: u1,
      publishedAt: now,
      isStarred: false
    )
    let hStarred = RSSArticleHeader(
      id: "s",
      feedID: feed.id,
      title: "S",
      link: u2,
      publishedAt: now.addingTimeInterval(-10),
      isStarred: true
    )
    XCTAssertEqual(RSSReaderStore.deduplicatedHeaders([hUnstarred, hStarred]).map(\.id), ["s"])

    // In-memory folder & smartView scope matching
    let memFolderHeaders = RSSArticleSearchSupport.articleHeaders(
      [RSSArticleHeader(article: matchingArticle), RSSArticleHeader(article: starredArticle)],
      scope: .folder(" Tech "),
      searchText: "",
      unreadOnly: false,
      database: nil,
      legacyArticles: [matchingArticle, starredArticle],
      feeds: [feed],
      smartViews: [fullView],
      highlightedArticleIDs: ["q-match"]
    )
    XCTAssertEqual(memFolderHeaders.count, 2)
    let memSmartHeaders = RSSArticleSearchSupport.articleHeaders(
      [RSSArticleHeader(article: matchingArticle), RSSArticleHeader(article: starredArticle)],
      scope: .smartView(fullView.id),
      searchText: "",
      unreadOnly: false,
      database: nil,
      legacyArticles: [matchingArticle, starredArticle],
      feeds: [feed],
      smartViews: [fullView],
      highlightedArticleIDs: ["q-match"]
    )
    XCTAssertEqual(memSmartHeaders.map(\.id), ["q-match"])

    // Store updating existing custom smartView, unknown markArticlesRead, digest write error catch
    let blockingDigestURL = root.appendingPathComponent("digest-parent-file")
    try Data("x".utf8).write(to: blockingDigestURL)
    let edgeStoreURL = root.appendingPathComponent("edge-store.sqlite")
    let edgeStore = RSSReaderStore(fileURL: edgeStoreURL, userDefaults: defaults)
    defer { edgeStore.stopBackgroundRefresh() }
    edgeStore.configureSharedDigestOutputURL(
      blockingDigestURL.appendingPathComponent("digest.json")
    )
    var editableView = RSSSmartView(name: "Editable", unreadOnly: true)
    try edgeStore.upsertSmartView(editableView)
    editableView.name = "Edited"
    try edgeStore.upsertSmartView(editableView)
    XCTAssertEqual(
      edgeStore.markArticlesRead(relativeTo: "missing-id", direction: .before, in: []),
      0
    )

    // Store.load() catch -> payloadCache.removeAll() -> loadLegacyFallback()
    let addedID = try edgeStore.addFeed(url: workerFeedURL, title: "Edge")
    let edgeDB = try RSSReaderDatabase(fileURL: edgeStoreURL)
    try edgeDB.upsertArticles([
      RSSArticle(id: "edge-1", feedID: addedID, title: "Edge Title", summaryHTML: "<p>Edge</p>")
    ])
    // Seed legacy JSON before dropping rss_feeds
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let snapshotData = try encoder.encode(
      RSSReaderSnapshot(
        feeds: [RSSFeed(id: addedID, title: "Edge", url: workerFeedURL)],
        articles: [RSSArticle(id: "edge-1", feedID: addedID, title: "Edge Title")]
      )
    )
    try snapshotData.write(to: RSSReaderStore.legacyFileURL(for: edgeStoreURL))
    edgeStore.load()
    _ = try await edgeStore.loadArticle(id: "edge-1")
    try edgeDB.execute("DROP TABLE rss_feeds;")
    XCTAssertTrue(edgeStore.load())
    XCTAssertTrue(edgeStore.cachedArticleIDs.isEmpty)

    // articleHeadersAsync SQLite FTS error fallback
    let ftsFallbackDBURL = root.appendingPathComponent("fts-fallback.sqlite")
    let ftsDB = try RSSReaderDatabase(fileURL: ftsFallbackDBURL)
    try ftsDB.upsertFeed(feed)
    try ftsDB.upsertArticles([matchingArticle])
    let ftsStore = RSSReaderStore(
      fileURL: ftsFallbackDBURL,
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: ftsFallbackDBURL)
    )
    try ftsDB.execute("DROP TABLE rss_articles_fts;")
    let ftsFallbackResults = await ftsStore.articleHeadersAsync(
      for: .all,
      searchText: "Actors",
      unreadOnly: false,
      requiresArchiveQuery: true
    )
    XCTAssertEqual(ftsFallbackResults.map(\.id), ["q-match"])

    // Default client fetch + RSSReaderNetworkAccessState + retryTimer due feed execution
    let resolvedIP = KnowledgeResolvedAddress.ipv4([93, 184, 216, 34])
    let injectedClient = RSSFeedClient(
      resolver: { _ in [resolvedIP] },
      transport: { _, _, _ in
        KnowledgePinnedHTTPResponse(
          data: Data(),
          statusCode: 304,
          headerFields: [:]
        )
      }
    )
    let retryDBURL = root.appendingPathComponent("retry-timer.sqlite")
    let retryDB = try RSSReaderDatabase(fileURL: retryDBURL)
    var dueRetryFeed = RSSFeed(title: "Due Retry", url: workerFeedURL)
    dueRetryFeed.lastIssue = RSSFeedIssue(
      stage: .transport,
      category: .offline,
      retryStrategy: .automatic,
      retryAt: Date().addingTimeInterval(-5),
      userMessage: "Retry me"
    )
    dueRetryFeed.nextRetryAt = Date().addingTimeInterval(-5)
    try retryDB.upsertFeed(dueRetryFeed)

    let retryStore = RSSReaderStore(
      fileURL: retryDBURL,
      client: injectedClient,
      fetchOperation: nil,
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: retryDBURL)
    )
    defer { retryStore.stopBackgroundRefresh() }
    retryStore.updatePrivateNetworkAccessSettings(enabled: true)
    await Task.yield()
    retryStore.configureBackgroundRefresh(enabled: true, interval: 60)
    for _ in 0..<25 where retryStore.feeds.first?.lastIssue != nil {
      try await Task.sleep(for: .milliseconds(30))
    }
    XCTAssertNil(retryStore.feeds.first?.lastIssue)
  }

  private func seedLegacySchemaV7Database(at url: URL, feedID: UUID) throws {
    var handle: OpaquePointer?
    guard
      sqlite3_open_v2(
        url.path,
        &handle,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
        nil
      ) == SQLITE_OK,
      let handle
    else {
      throw RSSReaderError.persistence("Failed to open legacy sqlite fixture")
    }
    defer { sqlite3_close(handle) }

    let sql = """
      PRAGMA user_version = 7;
      CREATE TABLE rss_feeds (
        id TEXT PRIMARY KEY NOT NULL,
        title TEXT NOT NULL,
        url TEXT NOT NULL UNIQUE,
        site_url TEXT,
        icon_url TEXT,
        added_at REAL NOT NULL DEFAULT 1800000000,
        last_updated_at REAL,
        etag TEXT,
        last_modified TEXT,
        last_error TEXT,
        last_refresh_attempt_at REAL,
        refresh_failure_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at REAL,
        last_refresh_duration REAL,
        last_issue_json TEXT
      );
      CREATE TABLE rss_articles (
        id TEXT PRIMARY KEY NOT NULL,
        feed_id TEXT NOT NULL REFERENCES rss_feeds(id) ON DELETE CASCADE,
        title TEXT NOT NULL,
        link TEXT,
        cover_url TEXT,
        author TEXT,
        published_at REAL,
        summary_html TEXT NOT NULL DEFAULT '',
        content_html TEXT NOT NULL DEFAULT '',
        web_page_snapshot_html TEXT,
        fetched_at REAL NOT NULL,
        read_at REAL,
        is_starred INTEGER NOT NULL DEFAULT 0,
        tags_json TEXT NOT NULL DEFAULT '[]'
      );
      CREATE TABLE rss_article_highlights (
        id TEXT PRIMARY KEY NOT NULL,
        article_id TEXT NOT NULL REFERENCES rss_articles(id) ON DELETE CASCADE,
        text TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        tags_json TEXT NOT NULL DEFAULT '[]',
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
      );
      CREATE TABLE rss_media_assets (
        article_id TEXT NOT NULL REFERENCES rss_articles(id) ON DELETE CASCADE,
        remote_url TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        content_type TEXT,
        byte_count INTEGER NOT NULL DEFAULT 0,
        archived_at REAL NOT NULL,
        PRIMARY KEY(article_id, remote_url)
      );
      CREATE TABLE rss_article_full_text (
        article_id TEXT PRIMARY KEY NOT NULL,
        status TEXT NOT NULL,
        content_html TEXT NOT NULL DEFAULT '',
        plain_text TEXT NOT NULL DEFAULT '',
        source_url TEXT,
        resolved_url TEXT,
        extractor_identifier TEXT NOT NULL DEFAULT 'default',
        extractor_version TEXT NOT NULL DEFAULT '1',
        source_etag TEXT,
        source_last_modified TEXT,
        source_content_hash TEXT,
        confidence REAL NOT NULL DEFAULT 0,
        attempted_at REAL NOT NULL,
        retry_after REAL,
        failure_message TEXT
      );
      CREATE VIRTUAL TABLE rss_articles_fts USING fts5(
        article_id UNINDEXED,
        title,
        summary,
        content,
        author,
        tags,
        tokenize = 'unicode61 remove_diacritics 2'
      );
      INSERT INTO rss_feeds (id, title, url, added_at)
      VALUES ('\(feedID.uuidString)', 'Legacy Feed', 'https://example.com/feed.xml', 1800000000);
      INSERT INTO rss_articles (id, feed_id, title, link, fetched_at, summary_html, content_html)
      VALUES (
        'v7-article',
        '\(feedID.uuidString)',
        'Legacy Article Title',
        'https://example.com/post',
        1800000000,
        '<p>Summary</p>',
        '<p>Content</p>'
      );
      INSERT INTO rss_article_highlights (
        id, article_id, text, note, tags_json, created_at, updated_at
      ) VALUES (
        '\(UUID().uuidString)',
        'v7-article',
        'Highlighted span',
        'migrationnote',
        '["MigrationTag"]',
        1800000000,
        1800000000
      );
      INSERT INTO rss_article_full_text (article_id, status, content_html, plain_text, source_url, attempted_at)
      VALUES (
        'v7-article',
        'ready',
        '<p>Extracted</p>',
        'Extracted text',
        'https://example.com/post',
        1800000000
      );
      """
    var errorPointer: UnsafeMutablePointer<CChar>?
    let status = sqlite3_exec(handle, sql, nil, nil, &errorPointer)
    if status != SQLITE_OK {
      let message = errorPointer.map { String(cString: $0) } ?? "SQLite error \(status)"
      sqlite3_free(errorPointer)
      throw RSSReaderError.persistence(message)
    }
  }

  private func removeItemIfExists(_ url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch {}
  }
}

private actor TaskCancellationHookBox {
  private var task: Task<RSSRefreshWorkerResult, Never>?

  func setTask(_ task: Task<RSSRefreshWorkerResult, Never>) {
    self.task = task
  }

  func cancelStoredTask() {
    task?.cancel()
  }
}
