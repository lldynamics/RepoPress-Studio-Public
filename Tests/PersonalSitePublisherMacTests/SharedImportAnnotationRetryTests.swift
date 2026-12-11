import Foundation
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

@MainActor
final class SharedImportAnnotationRetryTests: XCTestCase {
  func testWebAnnotationFailureSurvivesReopenAndReplayWithoutFetchingOrOverwritingBody()
    async throws
  {
    try await exerciseFailureAndReplay(kind: "webURL")
  }

  func testFileAnnotationFailureSurvivesReopenAndReplayWithoutDuplicatingBody() async throws {
    try await exerciseFailureAndReplay(kind: "file")
  }

  func testDifferentInboxSharesOfIdenticalWebpageGetSeparateAnnotations() async throws {
    let fixture = try Fixture(kind: "webURL", title: nil)
    defer { fixture.cleanup() }
    let store = SharedInboxIsolationTests.makeStore(at: fixture.root)
    var loads = 0
    let coordinator = fixture.coordinator { _, url in
      loads += 1
      return Self.preview(url: url)
    }
    coordinator.install(store: store)
    await coordinator.drainTask?.value
    let secondID = UUID()
    let secondEntry = fixture.root.appendingPathComponent("Inbox/\(secondID.uuidString)")
    try FileManager.default.createDirectory(at: secondEntry, withIntermediateDirectories: true)
    try fixture.manifest.write(to: secondEntry.appendingPathComponent("manifest.json"))
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertNil(coordinator.inboxError)
    XCTAssertEqual(loads, 2)
    XCTAssertEqual(try fixture.service.documents().count, 1)
    let document = try XCTUnwrap(fixture.service.documents().first)
    XCTAssertEqual(try fixture.service.annotations(documentID: document.id).count, 2)
    XCTAssertTrue(
      try fixture.service.annotations(documentID: document.id).allSatisfy {
        $0.highlightedText == "Original webpage"
      })
    XCTAssertEqual(
      Set(try fixture.service.annotations(documentID: document.id).map(\.id)),
      [fixture.inboxID, secondID])
  }

  func testLegacyImportedFileGetsAnnotationWithoutCreatingAnotherRevision() async throws {
    let fixture = try Fixture(kind: "file")
    defer { fixture.cleanup() }
    try FileManager.default.removeItem(at: fixture.entry)
    let store = SharedInboxIsolationTests.makeStore(at: fixture.root)
    let coordinator = fixture.coordinator { _, _ in
      XCTFail("File intake must not fetch a webpage")
      throw CocoaError(.fileReadUnknown)
    }
    coordinator.install(store: store)
    await coordinator.drainTask?.value
    _ = try await coordinator.importFile(data: fixture.fileData, fileName: "original.txt")
    let original = try XCTUnwrap(fixture.service.documents().first)
    try fixture.restage()
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertNil(coordinator.inboxError)
    XCTAssertEqual(try fixture.service.documents().count, 1)
    XCTAssertEqual(
      try fixture.service.document(id: original.id)?.currentRevisionID, original.currentRevisionID)
    XCTAssertEqual(try fixture.service.revisions(documentID: original.id).count, 1)
    XCTAssertEqual(
      try fixture.service.annotations(documentID: original.id).map(\.note), [Fixture.annotation])
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entry.path))
  }

  func testFileImportUsesTheHashedSnapshotAndRejectsChangedStagedBytesOnReplay() async throws {
    let fixture = try Fixture(kind: "file")
    defer { fixture.cleanup() }
    try FileManager.default.removeItem(at: fixture.entry)
    let store = SharedInboxIsolationTests.makeStore(at: fixture.root)
    let coordinator = fixture.coordinator { _, _ in
      XCTFail("File intake must not fetch a webpage")
      throw CocoaError(.fileReadUnknown)
    }
    coordinator.install(store: store)
    await coordinator.drainTask?.value
    let identity = try await ExternalKnowledgeImportCoordinator.sharedImportIdentity(
      inboxID: fixture.inboxID, manifest: fixture.manifest, fileData: fixture.fileData)
    let source = fixture.root.appendingPathComponent("payload.txt")
    try Data("Changed after taking snapshot".utf8).write(to: source)
    _ = try await coordinator.importFile(
      at: source, displayName: "original.txt",
      metadata: SharedInboxMetadata(title: "Shared title", annotation: Fixture.annotation),
      sharedIdentity: identity, stagedData: fixture.fileData)
    let imported = try XCTUnwrap(fixture.service.documents().first)
    XCTAssertEqual(
      try fixture.service.normalizedText(revisionID: imported.currentRevisionID)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      String(decoding: fixture.fileData, as: UTF8.self))
    try fixture.restage()
    try Data("Different replay bytes".utf8).write(
      to: fixture.entry.appendingPathComponent("payload.txt"))
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertNotNil(coordinator.inboxError)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entry.path))
    XCTAssertEqual(try fixture.service.documents().count, 1)
    XCTAssertEqual(try fixture.service.annotations(documentID: imported.id).count, 1)
  }

  func testChangedManifestAndArchivedTargetStayStagedWithoutRetargeting() async throws {
    let fixture = try Fixture(kind: "webURL")
    defer { fixture.cleanup() }
    let store = SharedInboxIsolationTests.makeStore(at: fixture.root)
    let coordinator = fixture.coordinator { _, url in Self.preview(url: url) }
    coordinator.install(store: store)
    await coordinator.drainTask?.value
    let document = try XCTUnwrap(fixture.service.documents().first)
    try fixture.restage()
    var changed = try XCTUnwrap(
      JSONSerialization.jsonObject(with: fixture.manifest) as? [String: Any])
    changed["url"] = "https://example.com/another-article"
    try JSONSerialization.data(withJSONObject: changed).write(to: fixture.manifestURL)
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertNotNil(coordinator.inboxError)
    XCTAssertEqual(try fixture.service.documents().count, 1)
    try fixture.manifest.write(to: fixture.manifestURL)
    try fixture.service.database().moveToRecycleBin(documentIDs: [document.id])
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertNotNil(coordinator.inboxError)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entry.path))
    XCTAssertEqual(try fixture.service.annotations(documentID: document.id).count, 1)
    _ = try fixture.service.database().deleteDocument(id: document.id)
    coordinator.scheduleInboxDrain()
    await coordinator.drainTask?.value
    XCTAssertNotNil(coordinator.inboxError)
    XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.entry.path))
    XCTAssertTrue(try fixture.service.documents().isEmpty)
  }

  private func exerciseFailureAndReplay(kind: String) async throws {
    let fixture = try Fixture(kind: kind)
    defer { fixture.cleanup() }
    let otherNote = KnowledgeNote(title: "Other note", markdown: "Keep unrelated content.")
    var loads = 0
    let imported: KnowledgeDocument
    do {
      let firstStore = SharedInboxIsolationTests.makeStore(at: fixture.root)
      let saved = await firstStore.knowledge.createNote(otherNote)
      XCTAssertNotNil(saved)
      // Exercise the real SQLite conflict error, after the body transaction commits.
      let occupied = await firstStore.knowledge.saveAnnotation(
        KnowledgeAnnotation(
          id: fixture.inboxID, documentID: otherNote.id, note: "Unrelated annotation"))
      XCTAssertTrue(occupied)
      let coordinator = fixture.coordinator { _, url in
        loads += 1
        return Self.preview(url: url)
      }
      coordinator.install(store: firstStore)
      await coordinator.drainTask?.value
      XCTAssertNotNil(coordinator.inboxError)
      XCTAssertEqual(coordinator.failedInboxEntryNames, [fixture.inboxID.uuidString])
      XCTAssertEqual(try Data(contentsOf: fixture.manifestURL), fixture.manifest)
      imported = try XCTUnwrap(fixture.service.documents().first { $0.id != otherNote.id })
      let database = try fixture.service.database()
      let receiptCounts = try database.withLock {
        let total = try database.scalarIntUnlocked(
          "SELECT COUNT(*) FROM knowledge_shared_import_receipts;")
        let withPrivateText = try database.scalarIntUnlocked(
          """
          SELECT COUNT(*) FROM knowledge_shared_import_receipts
          WHERE payload_json LIKE '%Shared title%'
             OR payload_json LIKE '%Keep the original shared annotation.%';
          """)
        return (total, withPrivateText)
      }
      XCTAssertEqual(receiptCounts.0, 1)
      XCTAssertEqual(
        receiptCounts.1, 0, "Persistent retry receipts must not retain titles or annotations")
      XCTAssertEqual(
        try fixture.service.annotations(documentID: otherNote.id).first?.note,
        "Unrelated annotation")
      try fixture.service.deleteAnnotation(id: fixture.inboxID)
    }
    let originalRevisionID = imported.currentRevisionID

    // A user changes the body before retry. The receipt must keep the annotation
    // attached to the original revision and must not import the staged body again.
    let fallbackURL = try XCTUnwrap(URL(string: "https://example.com/article"))
    var edited = Self.preview(url: imported.sourceURL ?? fallbackURL)
    edited.candidates[0].existingDocumentID = imported.id
    edited.candidates[0].expectedCurrentRevisionID = imported.currentRevisionID
    edited.candidates[0].disposition = .update
    edited.candidates[0].kind = imported.kind
    edited.candidates[0].title = "Later user edit"
    edited.candidates[0].originalData = Data("User revised the body after import.".utf8)
    edited.candidates[0].originalContentHash = KnowledgeChunkingService.contentHash(
      for: "User revised the body after import.")
    edited.candidates[0].normalizedText = "User revised the body after import."
    edited.candidates[0].normalizedContentHash = KnowledgeChunkingService.contentHash(
      for: "User revised the body after import.")
    edited.candidates[0].sections = [
      KnowledgeExtractedSection(text: "User revised the body after import.")
    ]
    _ = try await fixture.service.commit(edited)
    let userRevisionID = try XCTUnwrap(fixture.service.document(id: imported.id)).currentRevisionID

    let reopened = SharedInboxIsolationTests.makeStore(at: fixture.root)
    let retry = fixture.coordinator { _, _ in
      XCTFail("Receipt retry must skip the webpage download")
      throw CocoaError(.fileReadUnknown)
    }
    retry.install(store: reopened)
    await retry.drainTask?.value
    XCTAssertNil(retry.inboxError)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entry.path))
    XCTAssertEqual(loads, kind == "webURL" ? 1 : 0)
    XCTAssertEqual(try fixture.service.documents().count, 2)
    XCTAssertEqual(try fixture.service.document(id: imported.id)?.currentRevisionID, userRevisionID)
    let annotations = try fixture.service.annotations(documentID: imported.id)
    XCTAssertEqual(annotations.map(\.id), [fixture.inboxID])
    XCTAssertEqual(annotations.map(\.note), [Fixture.annotation])
    XCTAssertEqual(annotations.first?.revisionID, originalRevisionID)

    // Crash after annotation commit but before directory removal: replay keeps
    // both the later body and the exact saved annotation (including timestamps).
    try fixture.restage()
    retry.scheduleInboxDrain()
    await retry.drainTask?.value
    XCTAssertNil(retry.inboxError)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.entry.path))
    XCTAssertEqual(try fixture.service.annotations(documentID: imported.id), annotations)
    XCTAssertEqual(try fixture.service.document(id: imported.id)?.currentRevisionID, userRevisionID)
    XCTAssertEqual(try fixture.service.revisions(documentID: imported.id).count, 2)
  }

  private static func preview(url: URL) -> KnowledgeImportPreview {
    KnowledgeImportPreview(
      sourceName: "article",
      candidates: [
        KnowledgeImportCandidate(
          kind: .webpage, title: "Original webpage", sourceURL: url, sourceName: "article",
          originalData: Data("Original webpage bytes".utf8),
          originalContentHash: KnowledgeChunkingService.contentHash(for: "Original webpage bytes"),
          normalizedText: "Original webpage body",
          normalizedContentHash: KnowledgeChunkingService.contentHash(for: "Original webpage body"),
          sections: [KnowledgeExtractedSection(text: "Original webpage body")])
      ])
  }

  @MainActor
  private struct Fixture {
    static let annotation = "Keep the original shared annotation."
    let root: URL
    let inboxID = UUID()
    let kind: String
    let manifest: Data
    let fileData = Data("Distinct staged file body.".utf8)
    var entry: URL { root.appendingPathComponent("Inbox/\(inboxID.uuidString)") }
    var manifestURL: URL { entry.appendingPathComponent("manifest.json") }
    var service: KnowledgeLibraryService {
      KnowledgeLibraryService(rootURL: root.appendingPathComponent("KnowledgeLibrary"))
    }

    init(kind: String, title: String? = "Shared title") throws {
      self.kind = kind
      root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "shared-import-retry-\(UUID())")
      var payload: [String: Any] = [
        "version": 1, "kind": kind, "annotation": Self.annotation,
      ]
      if let title { payload["title"] = title }
      if kind == "webURL" {
        payload["url"] = "https://example.com/article"
      } else {
        payload["fileName"] = "original.txt"
        payload["storedFileName"] = "payload.txt"
      }
      manifest = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
      try restage()
    }

    func restage() throws {
      try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
      try manifest.write(to: manifestURL, options: .atomic)
      if kind == "file" { try fileData.write(to: entry.appendingPathComponent("payload.txt")) }
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func coordinator(
      loader: @escaping ExternalKnowledgeImportCoordinator.WebImportPreviewLoader
    ) -> ExternalKnowledgeImportCoordinator {
      ExternalKnowledgeImportCoordinator(
        isSharedInboxEnabled: true, inboxContainerURL: { root }, webImportPreviewLoader: loader)
    }
  }
}
