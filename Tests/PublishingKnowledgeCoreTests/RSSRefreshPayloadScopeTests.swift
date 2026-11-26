import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class RSSRefreshPayloadScopeTests: XCTestCase {
  func testSmallResponseReadsOnlyMatchingBodiesAndKeepsRollingHistoryAndGUIDMapping()
    async throws
  {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSRefreshPayloadScope-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fileURL = root.appendingPathComponent("reader.sqlite")
    let feed = RSSFeed(
      title: "Archive",
      url: try XCTUnwrap(URL(string: "https://example.com/archive.xml"))
    )
    let firstURL = try XCTUnwrap(URL(string: "https://example.com/first"))
    let secondURL = try XCTUnwrap(URL(string: "https://example.com/second"))
    let baseID = "\(feed.id.uuidString):shared-guid"
    let collisionID = RSSRefreshMergeSupport.collisionArticleID(
      baseID: baseID, normalizedLink: secondURL.absoluteString
    )
    let fixtureDate = Date(timeIntervalSince1970: 1_800_000_000)
    let original = RSSArticle(
      id: baseID, feedID: feed.id, title: "Original", link: firstURL,
      summaryHTML: "Original summary", contentHTML: "Original body", fetchedAt: fixtureDate
    )
    let second = RSSArticle(
      id: collisionID, feedID: feed.id, title: "Collision", link: secondURL,
      summaryHTML: "Cached summary", contentHTML: "Cached body",
      webPageSnapshotHTML: "Cached snapshot", fetchedAt: fixtureDate, readAt: fixtureDate,
      isStarred: true, tags: ["tag"]
    )
    let historical = (0..<192).map { index in
      RSSArticle(
        id: "\(feed.id.uuidString):history-\(index)", feedID: feed.id,
        title: "Archive \(index)", contentHTML: "Archived body \(index)"
      )
    }
    let seed = try RSSReaderDatabase(fileURL: fileURL)
    try seed.upsertFeed(feed)
    try seed.upsertArticles([original, second] + historical)
    let defaultsSuite = "RSSRefreshPayloadScope-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
    defer { defaults.removePersistentDomain(forName: defaultsSuite) }
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { url, _, _ in
        let incoming = RSSParsedArticle(
          id: "shared-guid", title: "Collision updated", link: secondURL,
          summaryHTML: "New summary", contentHTML: "New body"
        )
        return RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(title: "Archive", articles: [incoming]),
          responseURL: url, etag: "after", lastModified: nil, notModified: false
        )
      },
      userDefaults: defaults
    )
    store.updateFeedBodyOfflineCacheSettings(enabled: false)
    store.setMediaDownloadOperationForTesting { _, _, _ in throw URLError(.cancelled) }
    let database = try XCTUnwrap(store.database)
    let rowCounts = RSSPayloadRowCounts()
    let traceContext = Unmanaged.passUnretained(rowCounts).toOpaque()
    XCTAssertEqual(
      database.withLock {
        sqlite3_trace_v2(
          database.handle, UInt32(SQLITE_TRACE_ROW), countRSSPayloadRow, traceContext
        )
      },
      SQLITE_OK
    )
    await store.refresh(feedID: feed.id)
    database.withLock { _ = sqlite3_trace_v2(database.handle, 0, nil, nil) }

    XCTAssertEqual(store.lastRefreshSummary, RSSRefreshSummary(successCount: 1))
    XCTAssertEqual(rowCounts.decodedPayloadRows, 1)
    XCTAssertEqual(store.articleHeaders.count, historical.count + 2)
    XCTAssertEqual(store.articleHeader(id: baseID)?.title, "Original")
    XCTAssertEqual(store.articleHeader(id: collisionID)?.title, "Collision updated")
    XCTAssertEqual(try database.article(id: baseID), original)
    let persisted = try XCTUnwrap(database.article(id: collisionID))
    XCTAssertEqual(persisted.summaryHTML, second.summaryHTML)
    XCTAssertEqual(persisted.contentHTML, second.contentHTML)
    XCTAssertEqual(persisted.webPageSnapshotHTML, second.webPageSnapshotHTML)
    XCTAssertEqual(persisted.readAt, second.readAt)
    XCTAssertTrue(persisted.isStarred)
    XCTAssertEqual(persisted.tags, second.tags)
    for article in historical {
      XCTAssertEqual(try database.article(id: article.id)?.contentHTML, article.contentHTML)
    }
  }
}

private final class RSSPayloadRowCounts {
  var decodedPayloadRows = 0
}

private func countRSSPayloadRow(
  _ event: UInt32, _ context: UnsafeMutableRawPointer?,
  _ statement: UnsafeMutableRawPointer?, _ detail: UnsafeMutableRawPointer?
) -> Int32 {
  guard event == UInt32(SQLITE_TRACE_ROW), let context, let statement,
    let sql = sqlite3_sql(OpaquePointer(statement)),
    String(cString: sql).hasPrefix(rssArticleSelectSQL)
  else { return 0 }

  Unmanaged<RSSPayloadRowCounts>.fromOpaque(context).takeUnretainedValue().decodedPayloadRows += 1
  return 0
}
