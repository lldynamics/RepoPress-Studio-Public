import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import XCTest

@MainActor
final class BrowserWorkbenchLibraryTests: XCTestCase {
  func testImportedSourceRevisionPreviewRequiresConfirmationAndCanRestoreTheOldRevision()
    async throws
  {
    let fixture = TestWorkbenchFixture()
    let library = fixture.store.knowledge
    let source = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".md")
    defer { try? FileManager.default.removeItem(at: source) }
    let original = "# Field notes\n\nThe first note stays in history."
    let update = "# Field notes\n\nThe second note is reviewed before saving."
    try original.write(to: source, atomically: true, encoding: .utf8)
    let importPreview = try await library.makeImportPreview(sourceURL: source)
    let imported = try await library.commit(importPreview)
    let id = try XCTUnwrap(imported.documentIDs.first).uuidString
    let session = fixture.store.makeBrowserWorkbenchSession()
    func history() async throws -> [String: Any] {
      try await session.handle(path: "/api/library/history", payload: ["id": id])
    }

    let initial = try await history()
    let oldRevision = try XCTUnwrap(initial["version"] as? String)
    let checked = try await session.handle(
      path: "/api/library/source-check",
      payload: [
        "id": id, "version": oldRevision, "name": "replacement.md",
        "data": Data(update.utf8).base64EncodedString(),
      ])
    XCTAssertEqual(checked["changed"] as? Bool, true)
    let pending = ["id": id, "version": oldRevision, "ticket": try XCTUnwrap(checked["ticket"])]
    do {
      _ = try await session.handle(path: "/api/library/source-apply", payload: pending)
      XCTFail("The preview was applied without confirmation.")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    let unchanged = try await history()
    XCTAssertEqual(unchanged["version"] as? String, oldRevision)

    var confirmed = pending
    confirmed["confirmed"] = true
    let applied = try await session.handle(path: "/api/library/source-apply", payload: confirmed)
    XCTAssertEqual(applied["ok"] as? Bool, true)
    let latest = try await history()
    let updatedRevision = try XCTUnwrap(latest["version"] as? String)
    XCTAssertNotEqual(updatedRevision, oldRevision)
    XCTAssertEqual((latest["items"] as? [[String: String]])?.count, 2)
    let comparison = ["id": id, "version": updatedRevision, "revision": oldRevision]
    let diff = try await session.handle(path: "/api/library/compare", payload: comparison)
    XCTAssertTrue((diff["current"] as? String)?.contains("second note") == true)
    XCTAssertTrue((diff["previous"] as? String)?.contains("first note") == true)

    var restore: [String: Any] = comparison
    restore["confirmed"] = true
    let restored = try await session.handle(path: "/api/library/restore", payload: restore)
    XCTAssertEqual(restored["ok"] as? Bool, true)
    let reopened = try await session.handle(path: "/api/library/open", payload: ["id": id])
    XCTAssertTrue((reopened["body"] as? String)?.contains("first note") == true)
  }

  func testReadingOPMLChecksEveryURLBeforeImportAndExportsAcceptedSubscriptions() async throws {
    let fixture = TestWorkbenchFixture()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "BrowserWorkbenchOPML." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let rss = RSSReaderStore(
      fileURL: root.appendingPathComponent("reader.json"), userDefaults: defaults)
    let session = fixture.store.makeBrowserWorkbenchSession(rssStore: rss)
    let subscriptions = """
      <opml version="2.0"><body>
        <outline text="Notes"><outline type="rss" text="Field notes"
          xmlUrl="https://example.org/field-feed.xml" htmlUrl="https://example.org/field"/></outline>
      </body></opml>
      """
    let invalid = subscriptions.replacingOccurrences(
      of: "</body>",
      with: """
        <outline type="rss" text="Archive" xmlUrl="http://example.org/archive.xml"/></body>
        """)
    do {
      _ = try await session.handle(
        path: "/api/reading/opml-import", payload: ["xml": invalid, "confirmed": true])
      XCTFail("The browser accepted an unsupported feed address.")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 400) }
    XCTAssertTrue(rss.feeds.isEmpty)

    let imported = try await session.handle(
      path: "/api/reading/opml-import", payload: ["xml": subscriptions, "confirmed": true])
    XCTAssertEqual(imported["count"] as? Int, 1)
    XCTAssertEqual(rss.feeds.first?.normalizedFolder, "Notes")
    let exported = try await session.handle(path: "/api/reading/opml-export", payload: [:])
    let xml = try XCTUnwrap(exported["xml"] as? String)
    let records = try RSSOPMLParser.parse(data: Data(xml.utf8))
    XCTAssertEqual(records.map(\.url.absoluteString), ["https://example.org/field-feed.xml"])
    XCTAssertEqual(records.map(\.title), ["Field notes"])
    XCTAssertEqual(records.map(\.folder), ["Notes"])
  }

  func testNoteListWritesConflictsAndArchiveUseMacLibraryWithoutChangingSelection() async throws {
    let fixture = TestWorkbenchFixture()
    let library = fixture.store.knowledge
    let native = await library.createNote(KnowledgeNote(title: "Mac selection", markdown: "Native"))
    let nativeID = try XCTUnwrap(native?.id)
    let session = fixture.store.makeBrowserWorkbenchSession()
    let created = try await session.handle(
      path: "/api/library/create", payload: ["title": "Tablet", "body": "First"])
    let id = try XCTUnwrap(created["id"] as? String)
    let uuid = try XCTUnwrap(UUID(uuidString: id))
    XCTAssertEqual(library.selectedDocumentID, nativeID)

    let listing = try await session.handle(path: "/api/library/list", payload: ["query": "tablet"])
    XCTAssertEqual((listing["items"] as? [[String: String]])?.map { $0["id"] }, [id])
    let opened = try await session.handle(path: "/api/library/open", payload: ["id": id])
    let originalVersion = try XCTUnwrap(opened["version"] as? String)
    let saved = try await session.handle(
      path: "/api/library/save",
      payload: ["id": id, "title": "Tablet", "body": "Saved on web", "version": originalVersion])
    XCTAssertEqual(saved["body"] as? String, "Saved on web")
    XCTAssertEqual(library.selectedDocumentID, nativeID)

    do {
      _ = try await session.handle(
        path: "/api/library/save",
        payload: ["id": id, "title": "Tablet", "body": "Old edit", "version": originalVersion])
      XCTFail("A stale client overwrote the note")
    } catch let error as BrowserWorkbenchFailure { XCTAssertEqual(error.status, 409) }
    let nativeRead = await library.note(documentID: uuid)
    var note = try XCTUnwrap(nativeRead)
    XCTAssertEqual(note.markdown, "Saved on web")
    note.isArchived = true
    _ = await library.updateNote(note)
    let archivedList = try await session.handle(
      path: "/api/library/list", payload: ["query": "Tablet"])
    XCTAssertEqual((archivedList["items"] as? [[String: String]])?.count, 0)
    do {
      _ = try await session.handle(path: "/api/library/open", payload: ["id": id])
      XCTFail("A known ID revealed an archived note")
    } catch let error as BrowserWorkbenchFailure { XCTAssertEqual(error.status, 404) }
  }

  func testRecycleActionsRequireCurrentEntriesAndKeepNativeSelection() async throws {
    let fixture = TestWorkbenchFixture()
    let library = fixture.store.knowledge
    let session = fixture.store.makeBrowserWorkbenchSession()
    var ids: [UUID] = []
    for title in ["First", "Second", "Mac selection"] {
      let note = await library.createNote(KnowledgeNote(title: title))
      ids.append(try XCTUnwrap(note?.id))
    }
    let moved = await library.moveToRecycleBin(Set(ids.prefix(2)))
    XCTAssertTrue(moved)
    let listing = try await session.handle(path: "/api/library/recycle-bin", payload: [:])
    let entries = try XCTUnwrap(listing["items"] as? [[String: Any]]).map {
      try ["id": XCTUnwrap($0["id"] as? String), "version": XCTUnwrap($0["version"] as? String)]
    }
    XCTAssertEqual(entries.count, 2)
    do {
      _ = try await session.handle(path: "/api/library/recycle-delete", payload: ["items": entries])
      XCTFail("Permanent deletion requires confirmation")
    } catch let error as BrowserWorkbenchFailure { XCTAssertEqual(error.status, 400) }

    var stale = entries
    stale[1]["version"] = "0"
    do {
      _ = try await session.handle(path: "/api/library/recycle-restore", payload: ["items": stale])
      XCTFail("A stale selection must roll back the complete restore")
    } catch let error as BrowserWorkbenchFailure { XCTAssertEqual(error.status, 409) }
    let retained = try await library.recycledDocumentInventory()
    XCTAssertEqual(Set(retained.map(\.id)), Set(ids.prefix(2)))
    let restored = try await session.handle(
      path: "/api/library/recycle-restore", payload: ["items": entries])
    XCTAssertEqual(restored["count"] as? Int, 2)
    XCTAssertEqual(library.selectedDocumentID, ids.last)
  }

  func testImportedDocumentIsReadOnlyAndRecycledNoteCannotBeResurrectedByAnEditor() async throws {
    let fixture = TestWorkbenchFixture()
    let library = fixture.store.knowledge
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".md")
    defer { try? FileManager.default.removeItem(at: file) }
    try "# Field notes\n\nA cached document.".write(to: file, atomically: true, encoding: .utf8)
    let preview = try await library.makeImportPreview(sourceURL: file)
    let imported = try await library.commit(preview)
    let importedID = try XCTUnwrap(imported.documentIDs.first)
    let api = fixture.store.makeBrowserWorkbenchSession()
    let opened = try await api.handle(
      path: "/api/library/open", payload: ["id": importedID.uuidString])
    XCTAssertTrue((opened["body"] as? String)?.contains("A cached document.") == true)
    XCTAssertNil(opened["sourceURL"])
    do {
      _ = try await api.handle(
        path: "/api/library/save",
        payload: [
          "id": importedID.uuidString, "title": "Replace import", "body": "", "version": "any",
        ])
      XCTFail("A read-only imported document was overwritten")
    } catch let error as BrowserWorkbenchFailure { XCTAssertEqual(error.status, 404) }

    let created = await library.createNote(KnowledgeNote(title: "Recycle", markdown: "Original"))
    var edited = try XCTUnwrap(created)
    let version = library.noteEditRevision(edited)
    let recycled = await library.moveToRecycleBin([edited.id])
    XCTAssertTrue(recycled)
    edited.markdown = "Stale writer"
    let result = await library.saveNoteEditorDraft(edited, expectedContentRevision: version)
    guard case .staleRevision = result else {
      return XCTFail("A stale edit revived a recycled document")
    }
    XCTAssertFalse(library.documents.contains { $0.id == edited.id })
  }

  func testReviewedImportAndFullTextSearch() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()
    let preview = try await session.handle(
      path: "/api/library/import-preview",
      payload: [
        "name": "manual.md",
        "data": Data("# Bird guide\n\nThe fulmar roosts here.".utf8).base64EncodedString(),
      ])
    XCTAssertEqual(preview["new"] as? Int, 1)
    let ticket = try XCTUnwrap(preview["ticket"] as? String)
    let result = try await session.handle(
      path: "/api/library/import-confirm", payload: ["ticket": ticket])
    XCTAssertEqual(result["inserted"] as? Int, 1)
    do {
      _ = try await session.handle(path: "/api/library/import-confirm", payload: ["ticket": ticket])
      XCTFail("An already consumed import was repeated")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    let matches = try await session.handle(
      path: "/api/library/list", payload: ["query": "fulmar", "mode": "related"])
    XCTAssertEqual((matches["items"] as? [[String: String]])?.count, 1)
  }

  func testRelatedCollectionLimitsCandidatesBeforeRanking() async throws {
    let fixture = TestWorkbenchFixture()
    let name = "BrowserCollection." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let library = fixture.store.knowledge
    let oldest = await library.createNote(
      KnowledgeNote(title: "Collection member", tags: ["fieldwork"], markdown: "riverbank"),
      selectSavedNote: false)
    let member = try XCTUnwrap(oldest)
    await library.createFolder(name: "Fieldwork")
    let folder = try XCTUnwrap(library.folders.first { $0.name == "Fieldwork" })
    await library.moveDocument(member.id, to: folder.id)
    for index in 1...81 {
      let created = await library.createNote(
        KnowledgeNote(title: "riverbank \(index)", markdown: "riverbank"), selectSavedNote: false)
      XCTAssertNotNil(created)
    }
    let api = fixture.store.makeBrowserWorkbenchSession(collectionDefaults: defaults)
    let saved = try await api.handle(
      path: "/api/library/collection-save",
      payload: ["name": "Fieldwork", "mode": "all", "rules": ["tag:fieldwork"]])
    let id = try XCTUnwrap((saved["collections"] as? [[String: String]])?.first?["id"])
    let result = try await api.handle(
      path: "/api/library/list",
      payload: ["query": "riverbank", "mode": "related", "collection": id])
    XCTAssertEqual(
      (result["items"] as? [[String: String]])?.map { $0["id"] }, [member.id.uuidString])
    let scoped = try await api.handle(
      path: "/api/library/list",
      payload: ["query": "riverbank", "mode": "related", "scope": folder.id.uuidString])
    XCTAssertEqual(
      (scoped["items"] as? [[String: String]])?.map { $0["id"] }, [member.id.uuidString])
    let unfiled = try await api.handle(
      path: "/api/library/list",
      payload: ["query": "riverbank", "mode": "related", "collection": id, "scope": "unfiled"])
    XCTAssertEqual((unfiled["items"] as? [[String: String]])?.count, 0)
  }

  func testReaderQueriesOriginalCacheAndIdempotentlyPersistsReadAndStarredFlags() async throws {
    let fixture = TestWorkbenchFixture()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "BrowserWorkbenchReadingTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let feed = RSSFeed(
      title: "Field notes", url: try XCTUnwrap(URL(string: "https://example.invalid/feed")))
    let article = RSSArticle(
      id: "article-one", feedID: feed.id, title: "Birds",
      summaryHTML: "<p>Summary</p>", contentHTML: "<p>A pair of swallows.</p>")
    let file = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: [feed], articles: [article])).write(to: file)
    let rss = RSSReaderStore(fileURL: file, userDefaults: defaults)
    let session = fixture.store.makeBrowserWorkbenchSession(
      rssStore: rss,
      visibleAreas: {
        defaults.bool(forKey: "hideReading") ? ["library"] : ["library", "reading"]
      })
    let listed = try await session.handle(
      path: "/api/reading/list", payload: ["scope": feed.id.uuidString])
    XCTAssertEqual((listed["items"] as? [[String: Any]])?.first?["title"] as? String, article.title)
    let opened = try await session.handle(path: "/api/reading/open", payload: ["id": article.id])
    XCTAssertEqual(opened["body"] as? String, "A pair of swallows.")
    let importRequest = [
      "rssArticleID": article.id, "version": try XCTUnwrap(opened["version"] as? String),
    ]
    let preview = try await session.handle(
      path: "/api/library/import-preview", payload: importRequest)
    XCTAssertEqual(preview["new"] as? Int, 1)
    defaults.set(true, forKey: "hideReading")
    do {
      _ = try await session.handle(
        path: "/api/library/import-confirm", payload: ["ticket": try XCTUnwrap(preview["ticket"])])
      XCTFail("Imported RSS content after Reading was disabled")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 403) }
    defaults.set(false, forKey: "hideReading")
    let inventory = try await session.handle(path: "/api/library/list", payload: [:])
    let rows = try XCTUnwrap(inventory["items"] as? [[String: String]])
    XCTAssertFalse(rows.contains { $0["title"] == article.title })
    for flag in ["read", "starred", "starred"] {
      _ = try await session.handle(
        path: "/api/reading/state", payload: ["id": article.id, flag: true])
    }
    let reopened = RSSReaderStore(fileURL: file, userDefaults: defaults)
    XCTAssertEqual(reopened.articleHeader(id: article.id)?.isRead, true)
    XCTAssertEqual(reopened.articleHeader(id: article.id)?.isStarred, true)
    let added = try await session.handle(
      path: "/api/reading/feed-add", payload: ["url": "https://example.org/feed"])
    let newID = try XCTUnwrap(added["id"] as? String)
    _ = try await session.handle(
      path: "/api/reading/feed-update",
      payload: ["feedID": newID, "url": "https://example.org/other"])
    XCTAssertTrue(rss.feeds.contains { $0.url.absoluteString == "https://example.org/other" })
    _ = try await session.handle(
      path: "/api/reading/feed-remove", payload: ["feedID": newID, "confirmed": true])
    XCTAssertEqual(rss.feeds.map(\.id), [feed.id])
    let unread = try await session.handle(path: "/api/reading/list", payload: ["scope": "unread"])
    XCTAssertEqual((unread["items"] as? [[String: Any]])?.count, 0)
  }
}
