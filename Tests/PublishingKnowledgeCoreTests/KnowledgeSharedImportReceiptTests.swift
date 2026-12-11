import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeSharedImportReceiptTests: XCTestCase {
  func testVersionTwelveSnapshotRemainsInspectableAndMigratesOnRestoreOpen() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "shared-import-v12-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("library.sqlite")
    let snapshot = root.appendingPathComponent("v12-backup.sqlite")
    do {
      let database = try KnowledgeDatabase(fileURL: source)
      try database.execute(
        "DROP TABLE knowledge_shared_import_receipts; PRAGMA user_version = 12;")
      let inspection = try database.createBackupSnapshot(at: snapshot)
      XCTAssertEqual(inspection.userVersion, 12)
    }
    XCTAssertEqual(try KnowledgeDatabase.inspectBackup(at: snapshot).userVersion, 12)
    let restored = try KnowledgeDatabase(fileURL: snapshot)
    XCTAssertEqual(
      try restored.inspectOpenDatabase().userVersion, KnowledgeDatabase.currentSchemaVersion)
    XCTAssertNil(try restored.sharedImportReceipt(inboxID: UUID()))
    try restored.validateSchemaContract()
  }

  func testPinFailureLeavesNoReceiptAndRetryRequiresIntactFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let database = try service.database()
    let folder = try database.createFolder(name: "Core", parentID: nil, defaultCorpusRole: .core)
    let body = "Shared original"
    let hash = KnowledgeChunkingService.contentHash(for: body)
    let candidate = KnowledgeImportCandidate(
      kind: .webpage, title: body, sourceName: "article", originalData: Data(body.utf8),
      originalContentHash: hash, normalizedText: body, normalizedContentHash: hash,
      sections: [KnowledgeExtractedSection(text: body)])
    let preview = KnowledgeImportPreview(sourceName: "article", candidates: [candidate])
    let identity = KnowledgeSharedImportIdentity(inboxID: UUID(), payloadHash: hash)
    try database.execute(
      """
      CREATE TRIGGER reject_pin BEFORE INSERT ON knowledge_pinned_documents
      BEGIN SELECT RAISE(ABORT, 'injected pin failure'); END;
      """)
    XCTAssertThrowsError(
      try service.commitSynchronously(
        preview, destination: .folder(folder.id), sharedIdentity: identity))
    XCTAssertTrue(try service.documents().isEmpty)
    XCTAssertNil(try database.sharedImportReceipt(inboxID: identity.inboxID))
    try database.execute("DROP TRIGGER reject_pin;")
    let result = try service.commitSynchronously(
      preview, destination: .folder(folder.id), sharedIdentity: identity)
    let receipt = try await service.sharedImportReceipt(identity)
    XCTAssertNotNil(receipt)
    let id = try XCTUnwrap(result.documentIDs.first)
    let original = try XCTUnwrap(service.originalFileURL(documentID: id))
    try Data("damaged".utf8).write(to: original)
    XCTAssertThrowsError(try service.validatedSharedImportReceipt(identity, database: database))
    try FileManager.default.removeItem(at: original)
    XCTAssertThrowsError(try service.validatedSharedImportReceipt(identity, database: database))
  }

  func testReceiptFailureRollsBackBodyAndReceiptTogether() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "shared-import-rollback-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root)
    let database = try service.database()
    // Inject a real SQLite insert error after the body SQL ran. This trigger
    // exists only in this isolated test and is never opened as a trusted schema.
    try database.execute(
      """
      CREATE TRIGGER reject_receipt BEFORE INSERT ON knowledge_shared_import_receipts
      BEGIN SELECT RAISE(ABORT, 'injected receipt failure'); END;
      """)
    let candidate = KnowledgeImportCandidate(
      kind: .webpage, title: "Body must roll back", sourceURL: URL(string: "https://example.com/a"),
      sourceName: "article", originalContentHash: "original", normalizedText: "Body must roll back",
      normalizedContentHash: "normalized",
      sections: [KnowledgeExtractedSection(text: "Body must roll back")])
    do {
      _ = try service.commitSynchronously(
        KnowledgeImportPreview(sourceName: "article", candidates: [candidate]),
        destination: .preserveExisting,
        sharedIdentity: KnowledgeSharedImportIdentity(inboxID: UUID(), payloadHash: "payload"))
      XCTFail("Receipt insert failure must fail the entire body transaction")
    } catch {
      XCTAssertEqual(try service.documents().count, 0)
    }
  }
}
