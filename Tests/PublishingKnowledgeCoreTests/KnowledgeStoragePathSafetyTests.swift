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
}
