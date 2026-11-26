import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeImportCommitRevisionTests: XCTestCase {
  func testOldNewPreviewsSkipIdenticalImportAndRejectChangedSource() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root.appendingPathComponent("library"))
    let source = root.appendingPathComponent("source.txt")
    let first = try preview("original body", source: source, service: service)
    let second = try preview("original body", source: source, service: service)
    let conflicting = try preview("different body", source: source, service: service)
    XCTAssertEqual(first.candidates.first?.disposition, .new)
    XCTAssertEqual(second.candidates.first?.disposition, .new)
    XCTAssertEqual(conflicting.candidates.first?.disposition, .new)

    let inserted = try commit(first, service: service)
    let documentID = try XCTUnwrap(inserted.documentIDs.first)
    let revision = try XCTUnwrap(service.document(id: documentID)).currentRevisionID
    let skipped = try commit(second, service: service)

    XCTAssertEqual(inserted.insertedCount, 1)
    XCTAssertEqual(skipped.insertedCount, 0)
    XCTAssertEqual(skipped.skippedCount, 1)
    XCTAssertEqual(skipped.documentIDs, inserted.documentIDs)
    XCTAssertEqual(try service.documents().count, 1)
    XCTAssertEqual(try service.revisions(documentID: documentID).count, 1)
    let files = try contentFiles(in: service.rootURL)
    assertStale { try self.commit(conflicting, service: service) }
    XCTAssertEqual(try contentFiles(in: service.rootURL), files)
    XCTAssertEqual(try service.document(id: documentID)?.currentRevisionID, revision)
  }

  func testStaleUpdateRejectsChangedOrDeletedTargetBeforeWritingFiles() throws {
    for deletesTarget in [false, true] {
      let root = try makeRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let service = KnowledgeLibraryService(rootURL: root.appendingPathComponent("library"))
      let source = root.appendingPathComponent("source.txt")
      let inserted = try commit(
        preview("initial body", source: source, service: service), service: service)
      let documentID = try XCTUnwrap(inserted.documentIDs.first)
      let initial = try XCTUnwrap(service.document(id: documentID))
      let stale = try preview("stale overwrite", source: source, service: service)
      XCTAssertEqual(stale.candidates.first?.disposition, .update)
      XCTAssertEqual(stale.candidates.first?.expectedCurrentRevisionID, initial.currentRevisionID)
      if deletesTarget {
        _ = try service.deleteDocument(id: documentID)
      } else {
        _ = try commit(
          preview("newer body", source: source, service: service), service: service)
      }
      let current = try service.document(id: documentID)
      let files = try contentFiles(in: service.rootURL)

      assertStale { try self.commit(stale, service: service) }

      XCTAssertEqual(try contentFiles(in: service.rootURL), files)
      XCTAssertEqual(try service.document(id: documentID), current)
      XCTAssertEqual(try service.documents().count, deletesTarget ? 0 : 1)
      if !deletesTarget {
        XCTAssertEqual(try service.revisions(documentID: documentID).count, 2)
        XCTAssertTrue(try service.normalizedText(documentID: documentID).contains("newer body"))
      }
    }
  }

  func testLegacyUpdateWithoutBaselineRequiresFreshPreview() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root.appendingPathComponent("library"))
    let source = root.appendingPathComponent("source.txt")
    let inserted = try commit(
      preview("initial body", source: source, service: service), service: service)
    let documentID = try XCTUnwrap(inserted.documentIDs.first)
    var legacy = try preview("legacy update", source: source, service: service)
    legacy.candidates[0].expectedCurrentRevisionID = nil
    let current = try service.document(id: documentID)
    let files = try contentFiles(in: service.rootURL)

    assertStale { try self.commit(legacy, service: service) }

    XCTAssertEqual(try service.document(id: documentID), current)
    XCTAssertEqual(try contentFiles(in: service.rootURL), files)
  }

  func testBatchSelectionsCollapseIdenticalContentAndRejectCompetingVersions() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = KnowledgeLibraryService(rootURL: root.appendingPathComponent("library"))
    let source = root.appendingPathComponent("source.txt")
    let original = try preview("initial body", source: source, service: service)
    let inserted = try commit(
      KnowledgeImportPreview(
        sourceName: "repeated selection", candidates: original.candidates + original.candidates),
      service: service)
    XCTAssertEqual(inserted.insertedCount, 1)
    XCTAssertEqual(inserted.skippedCount, 1)
    let documentID = try XCTUnwrap(inserted.documentIDs.first)
    let firstUpdate = try preview("first update", source: source, service: service)
    let secondUpdate = try preview("competing update", source: source, service: service)
    let current = try service.document(id: documentID)
    let files = try contentFiles(in: service.rootURL)

    assertStale {
      try self.commit(
        KnowledgeImportPreview(
          sourceName: "competing selections",
          candidates: firstUpdate.candidates + secondUpdate.candidates),
        service: service)
    }

    XCTAssertEqual(try service.document(id: documentID), current)
    XCTAssertEqual(try service.revisions(documentID: documentID).count, 1)
    XCTAssertEqual(try contentFiles(in: service.rootURL), files)
  }

  private func preview(
    _ text: String, source: URL, service: KnowledgeLibraryService
  ) throws -> KnowledgeImportPreview {
    try text.write(to: source, atomically: true, encoding: .utf8)
    var preview = try service.makeImportPreviewSynchronously(
      sourceURL: source, options: KnowledgeImportOptions())
    for index in preview.candidates.indices {
      preview.candidates[index].allowsLocalSemanticIndex = false
    }
    return preview
  }

  private func commit(
    _ preview: KnowledgeImportPreview, service: KnowledgeLibraryService
  ) throws -> KnowledgeImportResult {
    try service.commitSynchronously(preview, destination: .preserveExisting)
  }

  private func assertStale(
    file: StaticString = #filePath, line: UInt = #line,
    _ operation: () throws -> KnowledgeImportResult
  ) {
    XCTAssertThrowsError(try operation(), file: file, line: line) { error in
      guard let libraryError = error as? KnowledgeLibraryError,
        case .staleImportPreview = libraryError
      else {
        return XCTFail("Expected a refresh-preview error, got \(error)", file: file, line: line)
      }
    }
  }

  private func contentFiles(in root: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for directory in ["blobs", "captured", "normalized"] {
      let directoryURL = root.appendingPathComponent(directory)
      guard
        let enumerator = FileManager.default.enumerator(
          at: directoryURL, includingPropertiesForKeys: [.isRegularFileKey])
      else { continue }
      for case let url as URL in enumerator {
        if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
          files[String(url.path.dropFirst(root.path.count))] = try Data(contentsOf: url)
        }
      }
    }
    return files
  }

  private func makeRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "knowledge-import-revision-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }
}
