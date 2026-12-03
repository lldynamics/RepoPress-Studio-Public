import CryptoKit
import Foundation
import SQLite3
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeBackupInspectionTests: XCTestCase {
  func testReviewedStandaloneBackupRejectsChangedContentWithIdenticalSummary() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Library", isDirectory: true)
    let package = root.appendingPathComponent("reviewed.pslibrarybackup", isDirectory: true)
    let service = KnowledgeLibraryService(rootURL: source)
    _ = try service.createNote(KnowledgeNote(title: "Sample", markdown: "Original text"))
    let reviewed = try service.createBackupSynchronously(at: package, applicationVersion: "1.0")
    let backup = KnowledgeLibraryBackupService(rootURL: source)
    var manifest = try backup.validatedBackup(at: package).manifest
    let index = try XCTUnwrap(
      manifest.files.firstIndex { $0.relativePath.hasPrefix("normalized/") })
    let payloadURL = package.appendingPathComponent(manifest.files[index].relativePath)
    var changed = try Data(contentsOf: payloadURL)
    changed[0] = try XCTUnwrap(changed.first) ^ 1
    try changed.write(to: payloadURL)
    manifest.files[index].sha256 = SHA256.hash(data: changed).map { String(format: "%02x", $0) }
      .joined()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: package.appendingPathComponent("manifest.json"))

    let replacement = try backup.inspectBackup(at: package)
    XCTAssertEqual(replacement.createdAt, reviewed.createdAt)
    XCTAssertEqual(replacement.totalByteCount, reviewed.totalByteCount)
    XCTAssertEqual(replacement.sampleTitles, reviewed.sampleTitles)
    XCTAssertThrowsError(try backup.stageRestore(from: package, expectedPreview: reviewed))
    let pending = KnowledgeLibraryBackupService.pendingRestoreURL(for: source)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
  }

  func testCreatesReadableSnapshotWhenDatabaseSpansMoreThanOneBackupPage() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("knowledge-multi-page-backup-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let sourceURL = rootURL.appendingPathComponent("library.sqlite")
    let destinationURL = rootURL.appendingPathComponent("backup.sqlite")
    let database = try KnowledgeDatabase(fileURL: sourceURL)
    let documentID = UUID().uuidString
    let revisionID = UUID().uuidString
    let content = String(repeating: "page-sized knowledge content ", count: 220)
    var rows = [
      "INSERT INTO knowledge_documents (id, kind, title, authors_json, summary, tags_json, source_name, source_byte_count, allows_ai_use, allows_local_semantic_index, is_archived, imported_at, updated_at, current_revision_id) VALUES ('\(documentID)', 'markdown', 'Multi-page backup', '[]', '', '[]', 'fixture.md', 0, 1, 1, 0, 0, 0, '\(revisionID)');",
      "INSERT INTO knowledge_revisions (id, document_id, original_hash, normalized_hash, parser_version, imported_at, original_storage_ref, normalized_storage_ref) VALUES ('\(revisionID)', '\(documentID)', 'original', 'normalized', 1, 0, 'original.md', 'normalized.md');",
    ]
    rows.append(
      contentsOf: (0..<140).map { index in
        "INSERT INTO knowledge_chunks (id, document_id, revision_id, ordinal, content, token_estimate, content_hash) VALUES ('chunk-\(index)', '\(documentID)', '\(revisionID)', \(index), '\(content)', 1, 'hash-\(index)');"
      })
    try database.execute(rows.joined(separator: "\n"))

    XCTAssertGreaterThan(
      try database.withLock { try database.scalarIntUnlocked("PRAGMA page_count;") },
      128
    )
    let sourceInspection = try database.inspectOpenDatabase()
    XCTAssertEqual(sourceInspection.chunkCount, 140)
    let backupInspection = try database.createBackupSnapshot(at: destinationURL)

    XCTAssertEqual(backupInspection.chunkCount, 140)
    XCTAssertEqual(
      try KnowledgeDatabase.inspectBackup(at: destinationURL).storageReferences,
      Set(["original.md", "normalized.md"])
    )
  }

  func testInspectsVersionTenBackupWithoutNoteAttachmentTable() throws {
    let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-v10-backup-\(UUID().uuidString).sqlite"
    )
    defer { try? FileManager.default.removeItem(at: databaseURL) }

    var database: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open_v2(
        databaseURL.path,
        &database,
        SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE,
        nil
      ), SQLITE_OK)
    guard let database else { return }
    defer { sqlite3_close(database) }

    let schema = """
      CREATE TABLE knowledge_folders (id TEXT PRIMARY KEY);
      CREATE TABLE knowledge_documents (id TEXT PRIMARY KEY, title TEXT NOT NULL, updated_at REAL NOT NULL);
      CREATE TABLE knowledge_revisions (
        id TEXT PRIMARY KEY,
        original_storage_ref TEXT,
        captured_text_storage_ref TEXT,
        normalized_storage_ref TEXT NOT NULL
      );
      CREATE TABLE knowledge_chunks (id TEXT PRIMARY KEY);
      PRAGMA user_version = 10;
      """
    XCTAssertEqual(sqlite3_exec(database, schema, nil, nil, nil), SQLITE_OK)
    XCTAssertEqual(
      sqlite3_exec(
        database,
        "INSERT INTO knowledge_revisions VALUES ('r1', 'blobs/legacy.md', NULL, 'normalized/legacy.md');",
        nil,
        nil,
        nil
      ),
      SQLITE_OK
    )

    let inspection = try KnowledgeDatabase.inspectBackup(at: databaseURL)

    XCTAssertEqual(inspection.userVersion, 10)
    XCTAssertEqual(
      inspection.storageReferences,
      Set(["blobs/legacy.md", "normalized/legacy.md"])
    )
  }
}
