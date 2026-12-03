import CryptoKit
import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class SQLiteBackupSchemaSecurityTests: XCTestCase {
  func testForgedCatalogTypesCannotHideExecutableSchemaObjects() throws {
    for (objectType, catalogType, statement) in [
      (
        "trigger", "TRIGGER",
        "CREATE TRIGGER supplied AFTER INSERT ON knowledge_documents BEGIN DELETE FROM knowledge_documents; END;"
      ),
      (
        "trigger", "index  ",
        "CREATE TRIGGER supplied AFTER INSERT ON knowledge_documents BEGIN DELETE FROM knowledge_documents; END;"
      ),
      ("view", "VIEW", "CREATE VIEW supplied AS SELECT * FROM knowledge_documents;"),
    ] {
      let root = try temporaryRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let url = root.appendingPathComponent("library.sqlite")
      do { _ = try KnowledgeDatabase(fileURL: url) }
      try execute(statement + " PRAGMA journal_mode = DELETE;", at: url)
      // Model externally supplied catalog bytes without weakening the runtime's
      // own writable_schema restrictions. Equal lengths preserve record layout.
      var supplied = try Data(contentsOf: url)
      let needle = Data((objectType + "supplied").utf8)
      let range = try XCTUnwrap(supplied.range(of: needle))
      XCTAssertNil(supplied.range(of: needle, in: range.upperBound..<supplied.count))
      XCTAssertEqual(objectType.utf8.count, catalogType.utf8.count)
      supplied.replaceSubrange(
        range.lowerBound..<(range.lowerBound + objectType.utf8.count),
        with: Data(catalogType.utf8))
      try supplied.write(to: url)
      let before = try Data(contentsOf: url)
      XCTAssertThrowsError(try KnowledgeDatabase.inspectBackup(at: url), catalogType)
      XCTAssertThrowsError(try KnowledgeDatabase(fileURL: url), catalogType)
      XCTAssertEqual(try Data(contentsOf: url), before)
    }
  }

  func testKnowledgeInspectionRejectsInjectedTriggerAndViewWithoutRewritingBackup() throws {
    for object in [
      "CREATE TRIGGER supplied AFTER INSERT ON knowledge_documents BEGIN UPDATE knowledge_documents SET allows_ai_use = 1; END;",
      "CREATE VIEW supplied AS SELECT * FROM knowledge_documents;",
    ] {
      let root = try temporaryRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let url = root.appendingPathComponent("library.sqlite")
      do { _ = try KnowledgeDatabase(fileURL: url) }
      try execute(object + " PRAGMA journal_mode = DELETE;", at: url)
      let before = try Data(contentsOf: url)

      XCTAssertThrowsError(try KnowledgeDatabase.inspectBackup(at: url))
      XCTAssertEqual(try Data(contentsOf: url), before)
    }
  }

  func testKnowledgeLiveOpenRejectsTriggerBeforeLegacyMigrationWrites() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("library.sqlite")
    do { _ = try KnowledgeDatabase(fileURL: url) }
    try execute(
      "CREATE TRIGGER supplied AFTER INSERT ON knowledge_recycle_bin BEGIN DELETE FROM knowledge_documents; END; PRAGMA user_version = 7; PRAGMA journal_mode = DELETE;",
      at: url)
    let before = try Data(contentsOf: url)

    XCTAssertThrowsError(try KnowledgeDatabase(fileURL: url))
    XCTAssertEqual(try Data(contentsOf: url), before)
  }

  func testRSSInspectionAndLiveOpenRejectInjectedTriggerAndView() throws {
    for object in [
      "CREATE TRIGGER supplied AFTER UPDATE OF read_at ON rss_articles BEGIN DELETE FROM rss_article_highlights; END;",
      "CREATE VIEW supplied AS SELECT * FROM rss_articles;",
    ] {
      let root = try temporaryRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let url = root.appendingPathComponent("reader.sqlite")
      do { _ = try RSSReaderDatabase(fileURL: url) }
      try execute(object + " PRAGMA journal_mode = DELETE;", at: url)
      let before = try Data(contentsOf: url)

      XCTAssertThrowsError(try RSSReaderBackupService().inspectBackup(at: url))
      XCTAssertThrowsError(try RSSReaderDatabase(fileURL: url))
      XCTAssertThrowsError(try RSSReaderDatabase(readOnlyFileURL: url))
      XCTAssertEqual(try Data(contentsOf: url), before)
    }
  }

  func testCorrectlyRehashedKnowledgePendingPackageRejectsTriggerBeforeReplacingLiveLibrary() throws
  {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = root.appendingPathComponent("KnowledgeLibrary")
    let service = KnowledgeLibraryService(rootURL: library)
    _ = try service.documents()
    let backup = root.appendingPathComponent("supplied.pslibrarybackup")
    _ = try service.createBackupSynchronously(
      at: backup, applicationVersion: "test")
    let databaseURL = backup.appendingPathComponent("library.sqlite")
    try execute(
      "CREATE TRIGGER supplied AFTER INSERT ON knowledge_documents BEGIN UPDATE knowledge_documents SET allows_ai_use = 1; END;",
      at: databaseURL)
    try rehashManifest(at: backup)
    let sentinel = library.appendingPathComponent("live-sentinel.txt")
    try Data("keep live library".utf8).write(to: sentinel)
    let pending = KnowledgeLibraryService.pendingRestoreURL(for: library)
    try FileManager.default.moveItem(at: backup, to: pending)
    let pendingBefore = try Data(contentsOf: pending.appendingPathComponent("library.sqlite"))

    let result = KnowledgeLibraryService.applyPendingRestoreIfNeeded(rootURL: library)
    guard case .failed = result else {
      return XCTFail("Injected schema must fail before installation")
    }
    XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep live library".utf8))
    XCTAssertEqual(
      try Data(contentsOf: pending.appendingPathComponent("library.sqlite")), pendingBefore)
  }

  func testOrdinaryFTSSnapshotsRemainReadableAndWritable() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let knowledge = try KnowledgeDatabase(fileURL: root.appendingPathComponent("library.sqlite"))
    try knowledge.execute(
      "INSERT INTO knowledge_chunks_fts(chunk_id, document_id, title, content) VALUES ('c', 'd', 'control', 'ordinary FTS');"
    )
    let snapshot = root.appendingPathComponent("snapshot.sqlite")
    XCTAssertNoThrow(try knowledge.createBackupSnapshot(at: snapshot))
    XCTAssertNoThrow(try KnowledgeDatabase.inspectBackup(at: snapshot))
    try knowledge.execute("DELETE FROM knowledge_chunks_fts WHERE chunk_id = 'c';")

    let rssURL = root.appendingPathComponent("reader.sqlite")
    do {
      let rss = try RSSReaderDatabase(fileURL: rssURL)
      try rss.execute(
        "INSERT INTO rss_articles_fts(article_id, title, summary, content) VALUES ('a', 'control', '', 'ordinary FTS');"
      )
      try rss.execute("DELETE FROM rss_articles_fts WHERE article_id = 'a';")
    }
    let rssSnapshot = root.appendingPathComponent("rss-snapshot.sqlite")
    XCTAssertNoThrow(try RSSReaderBackupService().createBackup(from: rssURL, at: rssSnapshot))
    XCTAssertNoThrow(try RSSReaderBackupService().inspectBackup(at: rssSnapshot))
  }

  func testRSSBackupInspectionAcceptsSchemaV8AndValidatesV9V10HighlightColumns() throws {
    let root = try temporaryRoot()
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {}
    }

    let liveURL = root.appendingPathComponent("live-reader.sqlite")
    let url = root.appendingPathComponent("reader.sqlite")
    let feed = RSSFeed(
      title: "Schema Feed",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml"))
    )
    let article = RSSArticle(
      id: "schema-art-1",
      feedID: feed.id,
      title: "Schema Article",
      link: URL(string: "https://example.com/article"),
      contentHTML: "<p>Body</p>"
    )
    do {
      let db = try RSSReaderDatabase(fileURL: liveURL)
      try db.upsertFeed(feed)
      try db.upsertArticles([article])
    }
    _ = try RSSReaderBackupService().createBackup(from: liveURL, at: url)

    try execute(
      """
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
      PRAGMA user_version = 8;
      PRAGMA journal_mode = DELETE;
      """,
      at: url
    )
    let v8Inspection = try RSSReaderBackupService().inspectBackup(at: url)
    XCTAssertEqual(v8Inspection.databaseSchemaVersion, 8)
    XCTAssertEqual(v8Inspection.articleCount, 1)

    try execute("PRAGMA user_version = 9; PRAGMA journal_mode = DELETE;", at: url)
    XCTAssertThrowsError(try RSSReaderBackupService().inspectBackup(at: url))

    try execute(
      "ALTER TABLE rss_article_highlights ADD COLUMN color TEXT NOT NULL DEFAULT 'amber';",
      at: url
    )
    let v9Inspection = try RSSReaderBackupService().inspectBackup(at: url)
    XCTAssertEqual(v9Inspection.databaseSchemaVersion, 9)

    try execute("PRAGMA user_version = 10; PRAGMA journal_mode = DELETE;", at: url)
    XCTAssertThrowsError(try RSSReaderBackupService().inspectBackup(at: url))

    try execute("ALTER TABLE rss_article_highlights ADD COLUMN source_offset INTEGER;", at: url)
    XCTAssertThrowsError(try RSSReaderBackupService().inspectBackup(at: url))

    try execute("ALTER TABLE rss_article_highlights ADD COLUMN source_version TEXT;", at: url)
    let v10Inspection = try RSSReaderBackupService().inspectBackup(at: url)
    XCTAssertEqual(v10Inspection.databaseSchemaVersion, 10)
  }

  private func temporaryRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SQLiteBackupSchemaSecurity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func execute(_ sql: String, at url: URL) throws {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
      let database = handle
    else {
      if let handle { sqlite3_close(handle) }
      throw CocoaError(.fileReadCorruptFile)
    }
    defer { sqlite3_close(database) }
    guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
      throw NSError(
        domain: "SQLiteBackupSchemaSecurityTests", code: Int(sqlite3_errcode(database)),
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(database))])
    }
  }

  private func rehashManifest(at package: URL) throws {
    let url = package.appendingPathComponent("manifest.json")
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    var manifest = try decoder.decode(
      KnowledgeLibraryBackupManifest.self, from: Data(contentsOf: url))
    manifest.files = try manifest.files.map { record in
      let data = try Data(contentsOf: package.appendingPathComponent(record.relativePath))
      return KnowledgeLibraryBackupFileRecord(
        relativePath: record.relativePath, byteCount: Int64(data.count),
        sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }
    manifest.totalByteCount = manifest.files.reduce(0) { $0 + $1.byteCount }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: url)
  }
}
