import Foundation
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class RSSOfflineRecoveryCoverageTests: XCTestCase {
  func testBootstrapRecoversLegacySnapshotAfterSQLiteFailureForBothPreparationPaths() async throws {
    for useCustomManager in [false, true] {
      let root = try makeRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let fileURL = root.appendingPathComponent("reader.sqlite")
      let legacyURL = root.appendingPathComponent("reader.json")
      let snapshot = try makeSnapshot()
      let encoded = try encodedSnapshot(snapshot)
      try encoded.write(to: legacyURL)
      let invalidDatabase = Data("isolated invalid SQLite fixture".utf8)
      try invalidDatabase.write(to: fileURL)
      let bootstrap = await RSSReaderBootstrap.prepare(
        fileURL: fileURL, fileManager: useCustomManager ? FileManager() : .default, pageSize: 0)
      XCTAssertNil(bootstrap.database)
      XCTAssertEqual(bootstrap.feeds.map(\.id), snapshot.feeds.map(\.id))
      XCTAssertEqual(bootstrap.legacyArticles.map(\.id), ["a", "z", "old"])
      XCTAssertEqual(bootstrap.articleHeaders.map(\.id), ["a"])
      XCTAssertEqual(bootstrap.articleCount, 3)
      XCTAssertFalse(bootstrap.loadedAllArticleHeaders)
      XCTAssertNotNil(bootstrap.errorMessage)
      XCTAssertNil(bootstrap.statusMessage)
      XCTAssertEqual(try Data(contentsOf: legacyURL), encoded)
      XCTAssertEqual(try Data(contentsOf: fileURL), invalidDatabase)

      let suiteName = "RSSOfflineRecovery-\(UUID().uuidString)"
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
      defer { defaults.removePersistentDomain(forName: suiteName) }
      let store = RSSReaderStore(
        fileURL: fileURL,
        fetchOperation: { _, _, _ in throw URLError(.notConnectedToInternet) },
        userDefaults: defaults, bootstrap: bootstrap)
      let revision = store.mutationRevision
      let results = try await store.workspacePaletteSearch(query: "bodymarker", limit: 2)
      XCTAssertEqual(results.map(\.id), ["a", "old"])
      XCTAssertTrue(
        results.allSatisfy { $0.snippet.localizedCaseInsensitiveContains("bodymarker") })
      XCTAssertEqual(store.articleHeaders.map(\.id), ["a"])
      XCTAssertEqual(store.mutationRevision, revision)
      await store.loadRemainingArticleHeadersIfNeeded()
      XCTAssertEqual(store.articleHeaders.map(\.id), ["a", "z", "old"])
      XCTAssertTrue(store.articleHeadersAreComplete)
      XCTAssertEqual(try Data(contentsOf: legacyURL), encoded)
    }
  }

  func testBootstrapRejectsUnreadableAndFutureLegacySnapshotsWithoutCreatingState() async throws {
    for useCustomManager in [false, true] {
      for futureSchema in [false, true] {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileURL = root.appendingPathComponent("reader.sqlite")
        let legacyURL = root.appendingPathComponent("reader.json")
        try Data("invalid SQLite fixture".utf8).write(to: fileURL)
        let data: Data
        if futureSchema {
          var snapshot = try makeSnapshot()
          snapshot.schemaVersion = RSSReaderSnapshot.currentSchemaVersion + 1
          data = try encodedSnapshot(snapshot)
        } else {
          data = Data("{broken legacy JSON".utf8)
        }
        try data.write(to: legacyURL)
        let bootstrap = await RSSReaderBootstrap.prepare(
          fileURL: fileURL, fileManager: useCustomManager ? FileManager() : .default, pageSize: 2)
        XCTAssertNil(bootstrap.database)
        XCTAssertTrue(bootstrap.feeds.isEmpty)
        XCTAssertTrue(bootstrap.articleHeaders.isEmpty)
        XCTAssertTrue(bootstrap.legacyArticles.isEmpty)
        XCTAssertEqual(bootstrap.articleCount, 0)
        XCTAssertTrue(bootstrap.loadedAllArticleHeaders)
        XCTAssertTrue(bootstrap.errorMessage?.contains("\n") == true)
        XCTAssertEqual(try Data(contentsOf: legacyURL), data)
      }
    }
  }

  func testCustomFileManagerBootstrapReadsBoundedExistingDatabase() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let fileURL = root.appendingPathComponent("reader.sqlite")
    let snapshot = try makeSnapshot()
    let database = try RSSReaderDatabase(fileURL: fileURL)
    try database.replaceSnapshot(snapshot)
    let bootstrap = await RSSReaderBootstrap.prepare(
      fileURL: fileURL, fileManager: FileManager(), pageSize: 2)
    XCTAssertNotNil(bootstrap.database)
    XCTAssertEqual(bootstrap.articleHeaders.map(\.id), ["a", "z"])
    XCTAssertEqual(bootstrap.articleCount, 3)
    XCTAssertFalse(bootstrap.loadedAllArticleHeaders)
    XCTAssertNil(bootstrap.errorMessage)
    XCTAssertNil(bootstrap.statusMessage)
    XCTAssertTrue(bootstrap.legacyArticles.isEmpty)
    XCTAssertEqual(try database.articles().map(\.id), ["a", "z", "old"])
  }

  func testSearchSupportAppliesScopesReadStateLegacyContentAndStableDateOrder() throws {
    let snapshot = try makeSnapshot()
    let articles = snapshot.articles
    let headers = articles.map(RSSArticleHeader.init(article:))
    func ids(_ scope: RSSArticleScope, query: String = "", unreadOnly: Bool = false) -> [String] {
      RSSArticleSearchSupport.articleHeaders(
        headers, scope: scope, searchText: query,
        unreadOnly: unreadOnly, database: nil, legacyArticles: articles
      ).map(\.id)
    }
    XCTAssertEqual(ids(.all), ["a", "z", "old"])
    XCTAssertEqual(ids(.unread), ["z", "old"])
    XCTAssertEqual(ids(.starred), ["a"])
    XCTAssertEqual(ids(.feed(articles[0].feedID)), ["a", "z", "old"])
    XCTAssertEqual(ids(.feed(UUID())), [])
    XCTAssertEqual(ids(.all, query: "  BODYMARKER \n"), ["a", "old"])
    XCTAssertEqual(ids(.all, query: "bodymarker", unreadOnly: true), ["old"])
    XCTAssertEqual(ids(.all, query: "no-match"), [])
    XCTAssertNil(
      try RSSArticleSearchSupport.matchingArticleIDs(
        query: "", database: nil, legacyArticles: articles))
  }

  func testSearchSupportCancelsInsteadOfFallingBackAndRecoversAfterFTSFailure() async throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try RSSReaderDatabase(fileURL: root.appendingPathComponent("reader.sqlite"))
    let snapshot = try makeSnapshot()
    try database.replaceSnapshot(snapshot)
    let headers = snapshot.articles.map(RSSArticleHeader.init(article:))
    let cancelled = await Task.detached {
      withUnsafeCurrentTask { $0?.cancel() }
      return RSSArticleSearchSupport.articleHeaders(
        headers, scope: .all, searchText: "headline",
        unreadOnly: false, database: database, legacyArticles: [])
    }.value
    XCTAssertTrue(cancelled.isEmpty)
    XCTAssertEqual(
      RSSArticleSearchSupport.articleHeaders(
        headers, scope: .all, searchText: "headline",
        unreadOnly: false, database: database, legacyArticles: []
      ).map(\.id), ["a", "z"])
    try database.execute("DROP TABLE rss_articles_fts;")
    let fallback = RSSArticleSearchSupport.articleHeaders(
      headers, scope: .all, searchText: "headline",
      unreadOnly: false, database: database, legacyArticles: [])
    XCTAssertEqual(fallback.map(\.id), ["a", "z"])
    XCTAssertEqual(try database.articles().count, 3)
  }

  func testSearchSnippetKeepsMatchWithinBoundedContextAndMarksTruncation() {
    let padding = String(repeating: "x", count: 80)
    func snippet(_ source: String, query: String = "marker") -> String {
      RSSWorkspacePaletteSearchPresentation.snippet(
        query: query, title: "", summary: "",
        cachedText: source, feedBodyText: "", maximumCharacters: 30)
    }
    let middle = snippet(padding + " marker " + padding)
    XCTAssertTrue(middle.contains("marker"))
    XCTAssertTrue(middle.hasPrefix("…"))
    XCTAssertTrue(middle.hasSuffix("…"))
    XCTAssertLessThanOrEqual(middle.count, 32)
    let beginning = snippet("marker " + padding)
    XCTAssertTrue(beginning.hasPrefix("marker"))
    XCTAssertTrue(beginning.hasSuffix("…"))
    let ending = snippet(padding + " marker")
    XCTAssertTrue(ending.hasPrefix("…"))
    XCTAssertTrue(ending.hasSuffix("marker"))
    XCTAssertEqual(snippet(padding, query: "absent"), String(repeating: "x", count: 30) + "…")
  }

  func testReadOnlyParameterErrorsIncludeRejectedValues() throws {
    let invalidLimit = RSSReaderReadAccess.ParameterError.invalidLimit(101)
    let invalidOffset = RSSReaderReadAccess.ParameterError.invalidOffset(-7)
    XCTAssertTrue(try XCTUnwrap(invalidLimit.errorDescription).contains("101"))
    XCTAssertTrue(try XCTUnwrap(invalidOffset.errorDescription).contains("-7"))
    XCTAssertNotEqual(invalidLimit.errorDescription, invalidOffset.errorDescription)
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func makeSnapshot() throws -> RSSReaderSnapshot {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let feed = RSSFeed(
      title: "Offline fixture", url: try XCTUnwrap(URL(string: "https://example.com/feed")),
      addedAt: date)
    return RSSReaderSnapshot(
      feeds: [feed],
      articles: [
        RSSArticle(
          id: "z", feedID: feed.id, title: "Z headline", summaryHTML: "summary", fetchedAt: date),
        RSSArticle(
          id: "old", feedID: feed.id, title: "Old", contentHTML: "bodymarker old content",
          fetchedAt: date.addingTimeInterval(-1)),
        RSSArticle(
          id: "a", feedID: feed.id, title: "A headline", contentHTML: "bodymarker current content",
          fetchedAt: date, readAt: date, isStarred: true),
      ])
  }

  private func encodedSnapshot(_ snapshot: RSSReaderSnapshot) throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(snapshot)
  }
}
