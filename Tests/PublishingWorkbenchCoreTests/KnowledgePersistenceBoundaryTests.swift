import Foundation
import PublishingTestSupport
import Testing
import XCTest
import os

@testable import PublishingKnowledgeCore
@testable import PublishingWorkbenchCore

struct KnowledgePersistenceBoundaryTests {
  @Test
  func dataRootInitializerUsesInjectedKnowledgePersistenceLifecycle() throws {
    let parentURL = try makeTemporaryDirectory(prefix: "knowledge-persistence-boundary")
    defer { try? FileManager.default.removeItem(at: parentURL) }
    let rootURL = parentURL.appendingPathComponent("root", isDirectory: true)
    let lifecycle = RecordingKnowledgePersistenceLifecycle()

    let manifest = try WorkbenchDataRootInitializer(
      knowledgePersistenceLifecycle: lifecycle
    ).initializeNewRoot(at: rootURL, appVersion: "test")

    #expect(WorkbenchDataRootInspector().probe(at: rootURL) == .existing(manifest))
    #expect(lifecycle.createdOrValidatedURLs.count == 3)
    #expect(
      lifecycle.createdOrValidatedURLs.last
        == WorkbenchDataRootLayout(
          rootURL: rootURL
        ).knowledgeDatabaseURL.standardizedFileURL
    )
  }

  private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let url = TestTemporaryDirectory.rootURL
      .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }
}

private final class RecordingKnowledgePersistenceLifecycle: Sendable,
  KnowledgePersistenceLifecycle
{
  private let openedURLs = OSAllocatedUnfairLock<[URL]>(initialState: [])

  var supportedSchemaVersion: Int { 8 }

  var createdOrValidatedURLs: [URL] {
    openedURLs.withLock { $0 }
  }

  func createOrOpenAndValidate(at fileURL: URL) throws -> KnowledgePersistenceInspection {
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    if !FileManager.default.fileExists(atPath: fileURL.path) {
      try Data().write(to: fileURL)
    }
    openedURLs.withLock { $0.append(fileURL.standardizedFileURL) }
    return KnowledgePersistenceInspection(
      userVersion: supportedSchemaVersion,
      documentCount: 0,
      folderCount: 0,
      revisionCount: 0,
      chunkCount: 0,
      storageReferences: [],
      sampleTitles: []
    )
  }

  func inspectBackup(at fileURL: URL) throws -> KnowledgePersistenceInspection {
    _ = fileURL
    return KnowledgePersistenceInspection(
      userVersion: supportedSchemaVersion,
      documentCount: 0,
      folderCount: 0,
      revisionCount: 0,
      chunkCount: 0,
      storageReferences: [],
      sampleTitles: []
    )
  }
}

final class RSSNoteSyncProtectionTests: XCTestCase {
  @MainActor
  private func withStore(
    _ body: (KnowledgeStore, KnowledgeLibraryService) async throws -> Void
  ) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      do { try FileManager.default.removeItem(at: root) } catch {
        XCTFail("Synthetic note fixture cleanup failed: \(error)")
      }
    }
    let service = KnowledgeLibraryService(rootURL: root)
    let store = KnowledgeStore(service: service, startsAutomaticServices: false)
    try await body(store, service)
  }

  private func article(link: URL? = nil) -> RSSArticle {
    RSSArticle(id: "synthetic-source", feedID: UUID(), title: "Generated title", link: link)
  }

  @MainActor
  private func sync(_ article: RSSArticle, _ store: KnowledgeStore, body: String = "Original")
    async throws
    -> RSSKnowledgeNoteSyncOutcome
  {
    try await RSSSemanticRelatedService.syncArticleToKnowledgeNote(
      article, feedTitle: "Synthetic feed", bodyPlainText: body, highlights: [],
      knowledgeStore: store
    )
  }

  @MainActor
  func testGeneratedNoteUsesRequestedEnglishLabels() async throws {
    try await withStore { store, service in
      let source = article(link: URL(string: "https://example.invalid/article"))
      let result = try await RSSSemanticRelatedService.syncArticleToKnowledgeNote(
        source, feedTitle: "Synthetic", bodyPlainText: "Excerpt", highlights: [],
        knowledgeStore: store, locale: Locale(identifier: "en"))
      let note = try XCTUnwrap(service.note(documentID: result.noteID))
      XCTAssertTrue(note.markdown.contains("Feed: Synthetic"))
      XCTAssertTrue(note.markdown.contains("Original link:"))
      XCTAssertTrue(note.markdown.contains("## Article excerpts"))
    }
  }

  func testChineseSearchTermsAreSegmentedWithoutChangingTagPriority() {
    let source = RSSArticle(
      id: "segmentation", feedID: UUID(), title: "中文学习与阅读理解", tags: ["PinnedTag"])
    let terms = RSSSemanticRelatedService.extractedSearchTerms(
      article: source, bodyPlainText: "Swift concurrency")
    XCTAssertEqual(terms.first, "PinnedTag")
    XCTAssertFalse(terms.contains(source.title))
    XCTAssertGreaterThan(terms.count, 3)
    XCTAssertTrue(terms.contains("Swift"))
    XCTAssertLessThanOrEqual(terms.count, 12)
  }

  @MainActor
  func testUneditedGeneratedNoteUpdatesInPlace() async throws {
    try await withStore { store, service in
      let source = article(link: URL(string: "https://example.invalid/article"))
      let first = try await sync(source, store)
      let second = try await sync(source, store, body: "Refreshed body")
      XCTAssertEqual(first.noteID, second.noteID)
      XCTAssertTrue(second.wasUpdated)
      let note = try XCTUnwrap(service.note(documentID: first.noteID))
      XCTAssertTrue(note.markdown.contains("Refreshed body"))
      XCTAssertTrue(RSSNoteSyncProtection.canReplace(note))
    }
  }

  @MainActor
  func testHandwrittenBodyAndTitleAreNeverOverwritten() async throws {
    for editTitle in [false, true] {
      try await withStore { store, service in
        let source = article()
        let first = try await sync(source, store)
        var edited = try XCTUnwrap(service.note(documentID: first.noteID))
        if editTitle { edited.title = "My own title" } else { edited.markdown += "\nMy own notes" }
        let saved = try service.updateNote(edited)
        await store.reload()
        do {
          _ = try await sync(source, store, body: "Replacement")
          XCTFail("Edited content must remain protected")
        } catch {
          XCTAssertEqual(error as? RSSKnowledgeNoteSyncError, .protectedNote)
        }
        let after = try XCTUnwrap(service.note(documentID: first.noteID))
        XCTAssertEqual(after.title, saved.title)
        XCTAssertEqual(after.markdown, saved.markdown)
      }
    }
  }

  @MainActor
  func testOrdinaryNoteWithSameURLIsNotTakenOver() async throws {
    try await withStore { store, service in
      let url = try XCTUnwrap(URL(string: "https://example.invalid/article"))
      let original = try service.createNote(
        KnowledgeNote(title: "Personal", sourceURL: url, markdown: "Handwritten"))
      await store.reload()
      let generated = try await sync(article(link: url), store)
      XCTAssertNotEqual(generated.noteID, original.id)
      XCTAssertFalse(generated.wasUpdated)
      XCTAssertEqual(try service.note(documentID: original.id)?.markdown, "Handwritten")
    }
  }

  @MainActor
  func testLegacyNoteIsPreservedWithoutGenerationProof() async throws {
    try await withStore { store, service in
      let original = try service.createNote(
        KnowledgeNote(
          title: "Legacy",
          markdown: "<!-- repopress-rss-id: synthetic-source -->\n\nOriginal and personal text"
        ))
      await store.reload()
      do {
        _ = try await sync(article(), store)
        XCTFail("Legacy content cannot be assumed unedited")
      } catch {
        XCTAssertEqual(error as? RSSKnowledgeNoteSyncError, .protectedNote)
      }
      XCTAssertEqual(try service.note(documentID: original.id)?.markdown, original.markdown)
    }
  }

  @MainActor
  func testLinklessAssociationBeyondSixtyNotesDoesNotDuplicate() async throws {
    try await withStore { store, service in
      let source = article()
      let first = try await sync(source, store)
      for index in 0..<65 {
        _ = try service.createNote(KnowledgeNote(title: "Other \(index)", markdown: "Synthetic"))
      }
      await store.reload()
      let second = try await sync(source, store, body: "Refreshed")
      XCTAssertEqual(second.noteID, first.noteID)
      XCTAssertEqual(store.documents.count, 66)
    }
  }

  @MainActor
  func testConcurrentRevisionIsRejectedByTheSameSaveBoundary() async throws {
    try await withStore { store, service in
      let first = try await sync(article(), store)
      var stale = try XCTUnwrap(service.note(documentID: first.noteID))
      let revision = store.noteEditRevision(stale)
      var newer = stale
      newer.markdown += "\nConcurrent user edit"
      _ = try service.updateNote(newer)
      stale.markdown = "Must not win"
      let result = await store.updateNote(stale, expectedContentRevision: revision)
      XCTAssertNil(result)
      XCTAssertEqual(try service.note(documentID: first.noteID)?.markdown, newer.markdown)
    }
  }

  func testMalformedOrChangedStampFailsClosed() {
    let body = "<!-- repopress-rss-id: synthetic-source -->\n\nOriginal"
    let stamped = RSSNoteSyncProtection.stampedMarkdown(body, title: "Title", sourceURL: nil)
    XCTAssertFalse(
      RSSNoteSyncProtection.canReplace(KnowledgeNote(title: "Title", markdown: stamped + "edited")))
    XCTAssertFalse(RSSNoteSyncProtection.canReplace(KnowledgeNote(title: "Title", markdown: body)))
    XCTAssertFalse(
      RSSNoteSyncProtection.canReplace(
        KnowledgeNote(
          title: "Title", markdown: "<!-- repopress-rss-generated-sha256: invalid -->\n\n" + body)))
  }
}
