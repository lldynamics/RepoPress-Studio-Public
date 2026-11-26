import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class RSSHighlightColorAndSchemaV9Tests: XCTestCase {
  func testHighlightColorLocalizationAndLegacyNormalization() {
    let zhLocale = Locale(identifier: "zh-Hans")
    let enLocale = Locale(identifier: "en")

    XCTAssertEqual(RSSHighlightColor.allCases.count, 5)
    for color in RSSHighlightColor.allCases {
      XCTAssertFalse(color.displayTitle.isEmpty)
      XCTAssertFalse(color.shortSemanticLabel.isEmpty)
      XCTAssertFalse(color.displayTitle(locale: zhLocale).isEmpty)
      XCTAssertFalse(color.shortSemanticLabel(locale: zhLocale).isEmpty)
      XCTAssertFalse(color.displayTitle(locale: enLocale).isEmpty)
      XCTAssertFalse(color.shortSemanticLabel(locale: enLocale).isEmpty)
      XCTAssertNotEqual(
        color.displayTitle(locale: zhLocale),
        color.displayTitle(locale: enLocale)
      )
    }

    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "emerald"), .emerald)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "  SAPPHIRE "), .sapphire)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "coral"), .coral)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "violet"), .violet)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "yellow"), .amber)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "gold"), .amber)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "green"), .emerald)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "blue"), .sapphire)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "red"), .coral)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "pink"), .coral)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "purple"), .violet)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: "unknown-color"), .amber)
    XCTAssertEqual(RSSHighlightColor.normalized(rawValue: nil), .amber)
  }

  func testArticleHighlightBackwardCompatibleCodableAndTrimming() throws {
    let legacyJSON = """
      {
        "id": "11111111-2222-3333-4444-555555555555",
        "articleID": "art-legacy",
        "text": "Legacy highlighted quote",
        "note": "Legacy note",
        "tags": ["Swift", "Architecture"],
        "createdAt": 1000,
        "updatedAt": 1005
      }
      """
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let decodedLegacy = try decoder.decode(
      RSSArticleHighlight.self,
      from: Data(legacyJSON.utf8)
    )
    XCTAssertEqual(decodedLegacy.color, .amber)
    XCTAssertEqual(decodedLegacy.articleID, "art-legacy")
    XCTAssertEqual(decodedLegacy.tags, ["Swift", "Architecture"])

    let modern = RSSArticleHighlight(
      articleID: "art-modern",
      text: "  核心论据摘录  ",
      note: "  方法论验证  ",
      tags: [" 架构 ", "架构", "并发"],
      color: .sapphire,
      // Fixed binary-exact subsecond dates keep the Codable assertion deterministic.
      createdAt: Date(timeIntervalSince1970: 1_000.25),
      updatedAt: Date(timeIntervalSince1970: 1_005.5)
    )
    XCTAssertEqual(modern.articleID, "art-modern")
    XCTAssertEqual(modern.text, "核心论据摘录")
    XCTAssertEqual(modern.note, "方法论验证")
    XCTAssertEqual(modern.tags, ["架构", "并发"])
    XCTAssertEqual(modern.color, .sapphire)

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    let encoded = try encoder.encode(modern)
    let roundTripped = try decoder.decode(RSSArticleHighlight.self, from: encoded)
    XCTAssertEqual(roundTripped, modern)
  }

  @MainActor
  func testSQLiteMigrationFromSchemaV8ToV9AndStoreHighlightColorMutations() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSSchemaV9Test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: rootURL)
      } catch {}
    }

    let dbURL = rootURL.appendingPathComponent("reader.sqlite")
    let feed = RSSFeed(
      title: "Kernel Digest",
      url: try XCTUnwrap(URL(string: "https://example.com/kernel.xml"))
    )
    let article = RSSArticle(
      id: "v8-article-1",
      feedID: feed.id,
      title: "Memory Ordering Deep Dive",
      link: URL(string: "https://example.com/memory-ordering"),
      contentHTML: "<p>Acquire-release semantics guarantee visibility.</p>"
    )

    do {
      let bootstrap = try RSSReaderDatabase(fileURL: dbURL)
      try bootstrap.upsertFeed(feed)
      try bootstrap.upsertArticles([article])
    }

    let legacyHighlightID = UUID()
    try downgradeHighlightsTableToSchemaV8(
      at: dbURL,
      highlightID: legacyHighlightID,
      articleID: article.id
    )

    let migratedDB = try RSSReaderDatabase(fileURL: dbURL)
    let migratedHighlights = try migratedDB.highlights()
    XCTAssertEqual(migratedHighlights.count, 1)
    XCTAssertEqual(migratedHighlights.first?.id, legacyHighlightID)
    XCTAssertEqual(migratedHighlights.first?.color, .amber)
    XCTAssertEqual(migratedHighlights.first?.text, "Acquire-release semantics")

    let suiteName = "RSSHighlightStoreTest.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = RSSReaderStore(
      fileURL: dbURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: defaults
    )
    XCTAssertEqual(store.highlights(for: article.id).first?.color, .amber)

    try store.saveHighlight(
      articleID: article.id,
      text: "guarantee visibility",
      note: "关键推论",
      tags: ["Memory", "Concurrency"],
      color: .emerald
    )
    let emeraldHighlight = try XCTUnwrap(
      store.highlights(for: article.id).first { $0.text == "guarantee visibility" }
    )
    XCTAssertEqual(emeraldHighlight.color, .emerald)

    store.updateHighlightColor(emeraldHighlight.id, color: .violet)
    XCTAssertEqual(
      store.highlights(for: article.id).first { $0.id == emeraldHighlight.id }?.color,
      .violet
    )

    let reloadedStore = RSSReaderStore(
      fileURL: dbURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: defaults
    )
    XCTAssertEqual(
      reloadedStore.highlights(for: article.id).first { $0.id == emeraldHighlight.id }?.color,
      .violet
    )
  }

  private func downgradeHighlightsTableToSchemaV8(
    at dbURL: URL,
    highlightID: UUID,
    articleID: String
  ) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(dbURL.path, &handle) == SQLITE_OK, let db = handle else {
      XCTFail("Unable to open SQLite file for V8 downgrade fixture")
      return
    }
    defer { sqlite3_close(db) }

    let sql = """
      DROP TABLE rss_article_highlights;
      CREATE TABLE rss_article_highlights (
        id TEXT PRIMARY KEY NOT NULL,
        article_id TEXT NOT NULL REFERENCES rss_articles(id) ON DELETE CASCADE,
        text TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        tags_json TEXT NOT NULL DEFAULT '[]',
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
      );
      INSERT INTO rss_article_highlights (
        id, article_id, text, note, tags_json, created_at, updated_at
      ) VALUES (
        '\(highlightID.uuidString)',
        '\(articleID)',
        'Acquire-release semantics',
        'V8 note',
        '["Concurrency"]',
        1700000000.0,
        1700000010.0
      );
      PRAGMA user_version = 8;
      """
    var errorPointer: UnsafeMutablePointer<CChar>?
    let rc = sqlite3_exec(db, sql, nil, nil, &errorPointer)
    if rc != SQLITE_OK {
      let message = errorPointer.map { String(cString: $0) } ?? "SQLite error \(rc)"
      sqlite3_free(errorPointer)
      XCTFail("Failed preparing V8 SQLite fixture: \(message)")
    }
  }
}
