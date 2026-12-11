import Foundation
import XCTest

@testable import PublishingKnowledgeCore

@MainActor
final class KnowledgeStoragePathSafetyTests: XCTestCase {
  func testImportAndReadFromPrivateTemporaryDirectoryAlias() async throws {
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("knowledge-path-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let source = base.appendingPathComponent("source.md")
    try "# Example\n\nSynthetic import text.".write(to: source, atomically: true, encoding: .utf8)
    let service = KnowledgeLibraryService(rootURL: base.appendingPathComponent("library"))

    _ = try await service.commit(try await service.makeImportPreview(sourceURL: source))

    let document = try XCTUnwrap(service.documents().first)
    XCTAssertTrue(
      try service.normalizedText(documentID: document.id).contains("Synthetic import text."))
  }

  func testReferencesStayWithinRootAcrossExistingAndMissingComponents() throws {
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("knowledge-path-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("library", isDirectory: true)
    let blobs = root.appendingPathComponent("blobs", isDirectory: true)
    let internalDirectory = blobs.appendingPathComponent("internal", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: internalDirectory, withIntermediateDirectories: true)
    try manager.createDirectory(at: outside, withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      at: blobs.appendingPathComponent("safe-link"),
      withDestinationURL: internalDirectory)
    try manager.createSymbolicLink(
      at: blobs.appendingPathComponent("escape"),
      withDestinationURL: outside)
    try manager.createSymbolicLink(
      atPath: blobs.appendingPathComponent("dangling").path,
      withDestinationPath: "missing-target")
    let service = KnowledgeLibraryService(rootURL: root)

    XCTAssertNotNil(service.safeStorageFileURL(for: "blobs/new/deep/file.txt"))
    XCTAssertNotNil(service.safeStorageFileURL(for: "blobs/safe-link/new/file.txt"))
    XCTAssertNil(service.safeStorageFileURL(for: "blobs/escape/new/file.txt"))
    XCTAssertNil(service.safeStorageFileURL(for: "blobs/dangling/file.txt"))
    for reference in [
      "../outside/file", "/blobs/file", "blobs/../outside", "blobs//file",
      "blobs/./file", "blobs\\file", "unknown/file",
    ] {
      XCTAssertNil(service.safeStorageFileURL(for: reference), reference)
    }
  }

  func testUnsafeImportShowsRecoveryAdviceAndRetainsDiagnostic() async throws {
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("knowledge-path-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("library", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    try manager.createDirectory(at: outside, withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      at: root.appendingPathComponent("blobs"),
      withDestinationURL: outside)
    let source = base.appendingPathComponent("source.md")
    try "# Example\n\nSynthetic import text.".write(to: source, atomically: true, encoding: .utf8)
    let service = KnowledgeLibraryService(rootURL: root)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    let preview = try await store.makeImportPreview(sourceURL: source)

    do {
      _ = try await store.commit(preview)
      XCTFail("An escaping storage link must stop the import")
    } catch {
      guard case .unsafeStorageReference = error as? KnowledgeLibraryError else {
        return XCTFail("Expected an unsafe storage reference, got \(error)")
      }
    }
    XCTAssertTrue(store.lastImportRecoveryMessage?.contains("资料保存失败") == true)
    XCTAssertTrue(store.lastImportFailure?.contains("非法的内容存储路径") == true)
    XCTAssertTrue(try manager.contentsOfDirectory(atPath: outside.path).isEmpty)
  }

  func testNormalizedTextRejectsTraversalStorageReference() throws {
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("knowledge-path-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("library", isDirectory: true)
    let service = KnowledgeLibraryService(rootURL: root)
    let db = try service.database()
    let docID = UUID()
    let revID = UUID()
    let now = Date()
    let doc = KnowledgeDocument(
      id: docID, kind: .markdown, title: "Test", authors: [], language: nil, summary: "",
      tags: [], sourceURL: nil, sourceName: "test.md", folderID: nil, sourceByteCount: 10,
      allowsLocalSemanticIndex: true, allowsRemoteAIUse: true, isArchived: false,
      importedAt: now, updatedAt: now, currentRevisionID: revID)
    let rev = KnowledgeDocumentRevision(
      id: revID, documentID: docID, originalContentHash: "h", normalizedContentHash: "h",
      parserVersion: 1, importedAt: now, normalizedStorageReference: "../outside.txt")
    try db.upsertDocument(doc)
    try db.insertRevision(rev)
    XCTAssertThrowsError(try service.normalizedText(documentID: docID)) { error in
      guard case .unsafeStorageReference = error as? KnowledgeLibraryError else {
        return XCTFail("Expected unsafeStorageReference, got \(error)")
      }
    }
  }

  func testMaintainDatabaseSweepsOrphanBlobsAndStaleStagingWithoutDeletingReferencedFiles()
    async throws
  {
    let manager = FileManager.default
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("knowledge-gc-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? manager.removeItem(at: base) }
    try manager.createDirectory(at: base, withIntermediateDirectories: true)

    let root = base.appendingPathComponent("library", isDirectory: true)
    let sourceFile = base.appendingPathComponent("kept.md")
    try "# Kept Document\n\nThis body must survive maintenance GC.".write(
      to: sourceFile, atomically: true, encoding: .utf8)

    let service = KnowledgeLibraryService(rootURL: root)
    let preview = try await service.makeImportPreview(sourceURL: sourceFile)
    let result = try await service.commit(preview)
    let docID = try XCTUnwrap(result.documentIDs.first)

    // Create an unreferenced orphan blob and a stale staging directory plus a fresh staging dir.
    let orphanDir = root.appendingPathComponent("blobs/sha256/ff", isDirectory: true)
    try manager.createDirectory(at: orphanDir, withIntermediateDirectories: true)
    let orphanFile = orphanDir.appendingPathComponent("deadbeef-orphan.bin")
    try Data("orphan".utf8).write(to: orphanFile)

    let staleStaging = root.appendingPathComponent(
      ".import-staging-stale-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: staleStaging, withIntermediateDirectories: true)
    try Data("stale".utf8).write(to: staleStaging.appendingPathComponent("part.tmp"))
    let twoHoursAgo = Date().addingTimeInterval(-7_200)
    try manager.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: staleStaging.path)

    let freshStaging = root.appendingPathComponent(
      ".note-staging-fresh-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: freshStaging, withIntermediateDirectories: true)

    try await service.maintainDatabase()

    XCTAssertFalse(manager.fileExists(atPath: orphanFile.path))
    XCTAssertFalse(manager.fileExists(atPath: orphanDir.path))
    XCTAssertFalse(manager.fileExists(atPath: staleStaging.path))
    XCTAssertTrue(manager.fileExists(atPath: freshStaging.path))
    let keptText = try service.normalizedText(documentID: docID)
    XCTAssertTrue(keptText.contains("This body must survive maintenance GC."))
  }
}
