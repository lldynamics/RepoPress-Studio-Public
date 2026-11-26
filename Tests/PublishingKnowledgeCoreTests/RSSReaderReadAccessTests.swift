import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class RSSReaderReadAccessTests: XCTestCase {
  func testReadsFeedsSearchPaginationAndPreservesArticleState() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    let feed = RSSFeed(
      title: "Read-only", url: try XCTUnwrap(URL(string: "https://example.com/feed")),
      addedAt: baseDate
    )
    let otherFeed = RSSFeed(
      title: "Other", url: try XCTUnwrap(URL(string: "https://example.com/other")),
      addedAt: baseDate.addingTimeInterval(1)
    )
    let first = RSSArticle(
      id: "first", feedID: feed.id, title: "Alpha keyword",
      link: try XCTUnwrap(URL(string: "https://example.com/first")),
      fetchedAt: baseDate.addingTimeInterval(10), readAt: baseDate.addingTimeInterval(20),
      isStarred: true
    )
    let second = RSSArticle(
      id: "second", feedID: feed.id, title: "Beta keyword",
      link: try XCTUnwrap(URL(string: "https://example.com/second")),
      fetchedAt: baseDate.addingTimeInterval(30)
    )
    let third = RSSArticle(
      id: "third", feedID: otherFeed.id, title: "Gamma",
      fetchedAt: baseDate.addingTimeInterval(40)
    )
    let database = try RSSReaderDatabase(fileURL: fixture.file)
    try database.upsertFeed(feed)
    try database.upsertFeed(otherFeed)
    try database.upsertArticles([first, second, third])
    try database.upsertFullTextRecord(
      .ready(
        articleID: first.id, contentHTML: "<p>cached</p>", plainText: "cached",
        sourceURL: first.link, confidence: 0.9, attemptedAt: baseDate
      ))
    let feedsBefore = try database.feeds()
    let articlesBefore = try database.articles()
    let fullTextBefore = try database.fullTextRecord(articleID: first.id)
    let walBefore = try fileDataIfPresent(at: URL(fileURLWithPath: fixture.file.path + "-wal"))

    let access = try RSSReaderReadAccess(databaseURL: fixture.file)
    XCTAssertEqual(try access.feeds().map(\.id), [feed.id, otherFeed.id])
    XCTAssertEqual(
      try access.articles(feedID: feed.id, search: "keyword", limit: 1).map(\.id), [second.id])
    XCTAssertEqual(try access.articles(feedID: feed.id, offset: 1).map(\.id), [first.id])
    XCTAssertEqual(try access.articles(unreadOnly: true).map(\.id), [third.id, second.id])
    XCTAssertEqual(try access.article(id: first.id)?.isStarred, true)
    XCTAssertNotNil(try access.article(id: first.id)?.readAt)
    XCTAssertEqual(try database.feeds(), feedsBefore)
    XCTAssertEqual(try database.articles(), articlesBefore)
    XCTAssertEqual(try database.fullTextRecord(articleID: first.id), fullTextBefore)
    XCTAssertEqual(
      try fileDataIfPresent(at: URL(fileURLWithPath: fixture.file.path + "-wal")), walBefore
    )
  }

  func testBoundsAndReadOnlyOpenDoNotCreateOrChangeDatabase() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("missing.sqlite")
    XCTAssertThrowsError(try RSSReaderReadAccess(databaseURL: missing))
    XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))

    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let database = try RSSReaderDatabase(fileURL: fixture.file)
    let feed = RSSFeed(
      title: "Bound", url: try XCTUnwrap(URL(string: "https://example.com/feed")),
      addedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    try database.upsertFeed(feed)
    let feedsBefore = try database.feeds()
    let articlesBefore = try database.articles()
    let walBefore = try fileDataIfPresent(at: URL(fileURLWithPath: fixture.file.path + "-wal"))
    let access = try RSSReaderReadAccess(databaseURL: fixture.file)
    XCTAssertThrowsError(try access.articles(limit: 0))
    XCTAssertThrowsError(try access.articles(limit: 101))
    XCTAssertThrowsError(try access.articles(offset: -1))
    XCTAssertEqual(try database.feeds(), feedsBefore)
    XCTAssertEqual(try database.articles(), articlesBefore)
    XCTAssertEqual(
      try fileDataIfPresent(at: URL(fileURLWithPath: fixture.file.path + "-wal")), walBefore
    )
  }

  func testFullTextRequiresReadyRecordMatchingCurrentLink() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    let link = try XCTUnwrap(URL(string: "https://example.com/current"))
    let feed = RSSFeed(
      title: "Full text", url: try XCTUnwrap(URL(string: "https://example.com/feed")),
      addedAt: baseDate
    )
    let article = RSSArticle(
      id: "article", feedID: feed.id, title: "Title", link: link, fetchedAt: baseDate
    )
    let database = try RSSReaderDatabase(fileURL: fixture.file)
    try database.upsertFeed(feed)
    try database.upsertArticles([article])
    let ready = RSSArticleFullTextRecord.ready(
      articleID: article.id, contentHTML: "<p>cached</p>", plainText: "cached",
      sourceURL: link, confidence: 0.9, attemptedAt: baseDate
    )
    try database.upsertFullTextRecord(ready)
    let access = try RSSReaderReadAccess(databaseURL: fixture.file)
    XCTAssertEqual(try access.fullText(articleID: article.id), ready)

    try database.upsertFullTextRecord(
      .ready(
        articleID: article.id, contentHTML: "<p>stale</p>", plainText: "stale",
        sourceURL: try XCTUnwrap(URL(string: "https://example.com/old")), confidence: 0.9,
        attemptedAt: baseDate.addingTimeInterval(1)
      ))
    XCTAssertNil(try access.fullText(articleID: article.id))
    XCTAssertNil(try access.fullText(articleID: "missing"))
    try database.upsertFullTextRecord(
      RSSArticleFullTextRecord(
        articleID: article.id, status: .failed, sourceURL: link
      ))
    XCTAssertNil(try access.fullText(articleID: article.id))
  }

  func testWrongSchemaIsRejectedWithoutMigration() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let database = try RSSReaderDatabase(fileURL: fixture.file)
    try database.upsertFeed(
      RSSFeed(title: "Schema", url: try XCTUnwrap(URL(string: "https://example.com")))
    )
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(fixture.file.path, &handle), SQLITE_OK)
    XCTAssertEqual(sqlite3_exec(handle, "PRAGMA user_version = 999;", nil, nil, nil), SQLITE_OK)
    sqlite3_close(handle)
    let afterSchemaChange = try Data(contentsOf: fixture.file)
    XCTAssertThrowsError(try RSSReaderReadAccess(databaseURL: fixture.file))
    XCTAssertEqual(try Data(contentsOf: fixture.file), afterSchemaChange)
  }

  private func makeFixture() throws -> (root: URL, file: URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (root, root.appendingPathComponent("reader.sqlite"))
  }

  private func fileDataIfPresent(at url: URL) throws -> Data? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try Data(contentsOf: url)
  }
}
