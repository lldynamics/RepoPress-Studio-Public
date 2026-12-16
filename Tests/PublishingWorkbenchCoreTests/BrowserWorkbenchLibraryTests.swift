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

  func testBrowserLibrarySupportsNestedFoldersCorpusRolesKindFiltersAndRelatedSnippets()
    async throws
  {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession(visibleAreas: { ["library"] })

    let parentResp = try await session.handle(
      path: "/api/library/folder-create",
      payload: ["name": "AI 研究", "defaultCorpusRole": "aiSearchable"]
    )
    let parentID = try XCTUnwrap((parentResp["folder"] as? [String: Any])?["id"] as? String)
    let childResp = try await session.handle(
      path: "/api/library/folder-create",
      payload: ["name": "Prompt 模板", "parentID": parentID, "defaultCorpusRole": "core"]
    )
    let childID = try XCTUnwrap((childResp["folder"] as? [String: Any])?["id"] as? String)

    // Cycle move rejected cleanly with 400.
    do {
      _ = try await session.handle(
        path: "/api/library/folder-update",
        payload: ["id": parentID, "parentID": childID, "updateParent": true]
      )
      XCTFail("Expected cycle folder move to fail")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, 400)
    }

    let created = try await session.handle(
      path: "/api/library/create",
      payload: ["title": "提示词工程手册", "body": "结构化输出与系统约束最佳实践。"]
    )
    let noteID: String = try XCTUnwrap(created["id"] as? String)

    let updated = try await session.handle(
      path: "/api/library/document-update",
      payload: [
        "id": noteID,
        "folderID": childID,
        "updateFolder": true,
        "corpusRole": "core",
      ]
    )
    XCTAssertEqual(updated["updated"] as? Int, 1)

    // Parent scope must include documents inside descendant subfolders.
    let parentScoped = try await session.handle(
      path: "/api/library/list",
      payload: ["scope": parentID, "kind": "note", "sort": "titleAsc"]
    )
    let parentRows = try XCTUnwrap(parentScoped["items"] as? [[String: String]])
    XCTAssertEqual(parentRows.compactMap { $0["id"] }, [noteID])
    XCTAssertEqual(parentRows.first?["corpusRole"], "core")
    XCTAssertEqual(parentRows.first?["folderPath"], "AI 研究 / Prompt 模板")

    let coreScoped = try await session.handle(
      path: "/api/library/list",
      payload: ["scope": "role:core"]
    )
    XCTAssertEqual((coreScoped["items"] as? [[String: String]])?.compactMap { $0["id"] }, [noteID])

    let related = try await session.handle(
      path: "/api/library/list",
      payload: ["query": "结构化输出", "mode": "related"]
    )
    let relatedRows = try XCTUnwrap(related["items"] as? [[String: String]])
    XCTAssertEqual(relatedRows.first?["id"], noteID)
    XCTAssertFalse((relatedRows.first?["snippet"] ?? "").isEmpty)

    let collections = try await session.handle(path: "/api/library/collections", payload: [:])
    let counts = try XCTUnwrap(collections["counts"] as? [String: Int])
    XCTAssertEqual(counts["core"], 1)

    // Deleting child folder reparents document to parent folder.
    _ = try await session.handle(
      path: "/api/library/folder-delete",
      payload: ["id": childID, "confirmed": true]
    )
    let reopened = try await session.handle(path: "/api/library/open", payload: ["id": noteID])
    XCTAssertEqual(reopened["folderID"] as? String, parentID)
  }

  func testBrowserLibraryDesktopParityFeatures() async throws {
    let fixture = TestWorkbenchFixture()
    let initialSelectedDraftID = fixture.store.selectedDraftID
    let session = fixture.store.makeBrowserWorkbenchSession(
      visibleAreas: { ["writing", "library"] })

    // 1. Folder default role inheritance on create + tags on create
    let folderResp = try await session.handle(
      path: "/api/library/folder-create",
      payload: ["name": "写作素材", "defaultCorpusRole": "core"]
    )
    let folderID = try XCTUnwrap((folderResp["folder"] as? [String: Any])?["id"] as? String)

    let noteA = try await session.handle(
      path: "/api/library/create",
      payload: [
        "title": "Swift 并发模型要点",
        "body": "结构化并发让异步任务拥有清晰的生命周期与取消传播。",
        "folderID": folderID,
        "tags": ["Swift", "并发"],
      ]
    )
    let noteAID = try XCTUnwrap(noteA["id"] as? String)
    XCTAssertEqual(noteA["folderID"] as? String, folderID)
    XCTAssertEqual(noteA["corpusRole"] as? String, "core")
    XCTAssertEqual(noteA["tags"] as? [String], ["Swift", "并发"])

    let noteB = try await session.handle(
      path: "/api/library/create",
      payload: [
        "title": "Swift Actor 隔离实践",
        "body": "结合结构化并发与 Actor 状态隔离避免数据竞争。",
        "folderID": folderID,
        "tags": ["Swift"],
      ]
    )
    let noteBID = try XCTUnwrap(noteB["id"] as? String)

    // 2. addTags / removeTags via document-update + tags field in /api/library/list
    let tagAdd = try await session.handle(
      path: "/api/library/document-update",
      payload: ["ids": [noteAID, noteBID], "addTags": ["精选"]]
    )
    XCTAssertEqual(tagAdd["updated"] as? Int, 2)
    let tagRemove = try await session.handle(
      path: "/api/library/document-update",
      payload: ["id": noteAID, "removeTags": ["并发"]]
    )
    XCTAssertEqual(tagRemove["updated"] as? Int, 1)

    let listed = try await session.handle(path: "/api/library/list", payload: ["scope": folderID])
    let listRows = try XCTUnwrap(listed["items"] as? [[String: String]])
    let rowA = try XCTUnwrap(listRows.first { $0["id"] == noteAID })
    XCTAssertTrue((rowA["tags"] ?? "").contains("精选"))
    XCTAssertFalse((rowA["tags"] ?? "").contains("并发"))

    // 3. Highlight-only annotation (empty note allowed when quote is non-empty)
    let refA = try await session.handle(path: "/api/library/reference", payload: ["id": noteAID])
    let versionA = try XCTUnwrap(refA["version"] as? String)
    _ = try await session.handle(
      path: "/api/library/annotation",
      payload: [
        "id": noteAID,
        "version": versionA,
        "start": 0,
        "quote": "结构化并发",
        "note": "",
      ]
    )
    let afterHighlight = try await session.handle(
      path: "/api/library/reference", payload: ["id": noteAID])
    let annotations = try XCTUnwrap(afterHighlight["annotations"] as? [[String: Any]])
    XCTAssertEqual(annotations.count, 1)
    XCTAssertEqual(annotations.first?["quote"] as? String, "结构化并发")
    XCTAssertEqual(annotations.first?["note"] as? String, "")

    // 4. Related documents endpoint
    let relatedResp = try await session.handle(
      path: "/api/library/related",
      payload: ["id": noteAID, "limit": 5]
    )
    let relatedItems = try XCTUnwrap(relatedResp["items"] as? [[String: Any]])
    XCTAssertTrue(relatedItems.contains { ($0["id"] as? String) == noteBID })

    // 5. Convert to draft creates site draft + backlink without moving Mac selection
    let converted = try await session.handle(
      path: "/api/library/convert-to-draft",
      payload: ["id": noteAID]
    )
    let draftID = try XCTUnwrap(converted["id"] as? String)
    XCTAssertEqual(converted["title"] as? String, "Swift 并发模型要点")
    XCTAssertEqual(fixture.store.selectedDraftID, initialSelectedDraftID)
    let afterConvert = try await session.handle(
      path: "/api/library/reference", payload: ["id": noteAID])
    let backlinks = try XCTUnwrap(afterConvert["backlinks"] as? [[String: Any]])
    XCTAssertTrue(backlinks.contains { ($0["id"] as? String) == draftID })

    // 6. Import-confirm honors target folderID
    let mdData = Data("# 导入文档\n\n来自浏览器的测试内容。".utf8).base64EncodedString()
    let preview = try await session.handle(
      path: "/api/library/import-preview",
      payload: ["name": "imported.md", "data": mdData]
    )
    let ticket = try XCTUnwrap(preview["ticket"] as? String)
    let confirmed = try await session.handle(
      path: "/api/library/import-confirm",
      payload: ["ticket": ticket, "folderID": folderID]
    )
    XCTAssertEqual(confirmed["inserted"] as? Int, 1)
    let afterImport = try await session.handle(
      path: "/api/library/list", payload: ["scope": folderID])
    let afterImportRows = try XCTUnwrap(afterImport["items"] as? [[String: String]])
    XCTAssertTrue(afterImportRows.contains { ($0["title"] ?? "").contains("导入文档") })
  }

  func testBrowserReadingDesktopParityCountsFeedMetadataAndMarkAllRead() async throws {
    let fixture = TestWorkbenchFixture()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "BrowserReadingParity." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let feedA = RSSFeed(
      title: "Swift Weekly", url: try XCTUnwrap(URL(string: "https://example.org/swift.xml")),
      folder: "Tech")
    let feedB = RSSFeed(
      title: "Design Notes", url: try XCTUnwrap(URL(string: "https://example.org/design.xml")),
      folder: "Design")
    let articles = [
      RSSArticle(
        id: "a1", feedID: feedA.id, title: "Concurrency Deep Dive", author: "Chris",
        summaryHTML: "<p>Structured tasks</p>", contentHTML: "<p>Structured tasks body</p>"),
      RSSArticle(
        id: "a2", feedID: feedB.id, title: "Grid Systems", author: "Lina",
        summaryHTML: "<p>Typography rhythm</p>", contentHTML: "<p>Typography rhythm body</p>"),
    ]
    let file = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: [feedA, feedB], articles: articles)).write(to: file)
    let rss = RSSReaderStore(fileURL: file, userDefaults: defaults)
    let session = fixture.store.makeBrowserWorkbenchSession(
      rssStore: rss, visibleAreas: { ["reading"] })

    // 1. Enriched list metadata (counts, per-feed folder & unreadCount, item feedTitle & author)
    let listed = try await session.handle(path: "/api/reading/list", payload: [:])
    let counts = try XCTUnwrap(listed["counts"] as? [String: Int])
    XCTAssertEqual(counts["all"], 2)
    XCTAssertEqual(counts["unread"], 2)
    let feeds = try XCTUnwrap(listed["feeds"] as? [[String: Any]])
    let swiftFeed = try XCTUnwrap(feeds.first { ($0["id"] as? String) == feedA.id.uuidString })
    XCTAssertEqual(swiftFeed["folder"] as? String, "Tech")
    XCTAssertEqual(swiftFeed["unreadCount"] as? Int, 1)
    let items = try XCTUnwrap(listed["items"] as? [[String: Any]])
    let firstItem = try XCTUnwrap(items.first { ($0["id"] as? String) == "a1" })
    XCTAssertEqual(firstItem["feedTitle"] as? String, "Swift Weekly")
    XCTAssertEqual(firstItem["author"] as? String, "Chris")

    let excluded = try await session.handle(
      path: "/api/reading/mark-all-read", payload: ["scope": "folder:Tech", "author": "Nobody"])
    XCTAssertEqual(excluded["marked"] as? Int, 0)

    // 2. Mark all read scoped to folder:Tech leaves Design unread
    let marked = try await session.handle(
      path: "/api/reading/mark-all-read", payload: ["scope": "folder:Tech"])
    XCTAssertEqual(marked["marked"] as? Int, 1)
    let afterMark = try await session.handle(path: "/api/reading/list", payload: [:])
    let afterCounts = try XCTUnwrap(afterMark["counts"] as? [String: Int])
    XCTAssertEqual(afterCounts["unread"], 1)

    // 3. Feed add with custom title/folder and feed update metadata
    let added = try await session.handle(
      path: "/api/reading/feed-add",
      payload: [
        "url": "https://example.org/new.xml",
        "title": "New Feed",
        "folder": "News",
      ]
    )
    let addedID = try XCTUnwrap(added["id"] as? String)
    _ = try await session.handle(
      path: "/api/reading/feed-update",
      payload: ["feedID": addedID, "title": "Renamed Feed", "folder": "Tech"]
    )
    let updatedList = try await session.handle(path: "/api/reading/list", payload: [:])
    let updatedFeeds = try XCTUnwrap(updatedList["feeds"] as? [[String: Any]])
    let renamed = try XCTUnwrap(updatedFeeds.first { ($0["id"] as? String) == addedID })
    XCTAssertEqual(renamed["title"] as? String, "Renamed Feed")
    XCTAssertEqual(renamed["folder"] as? String, "Tech")
  }

  func testBrowserLibraryOrganizationEdgeCasesMetadataImagePreviewAndErrors() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession(visibleAreas: {
      ["writing", "library"]
    })

    // 1. Create parent & child folders, move folder, propagate default corpus role to existing docs
    let rootFolderRes = try await session.handle(
      path: "/api/library/folder-create",
      payload: ["name": "RootFolder"]
    )
    let rootFolderID = try XCTUnwrap(
      (rootFolderRes["folder"] as? [String: Any])?["id"] as? String
    )
    let subFolderRes = try await session.handle(
      path: "/api/library/folder-create",
      payload: ["name": "SubFolder"]
    )
    let subFolderID = try XCTUnwrap(
      (subFolderRes["folder"] as? [String: Any])?["id"] as? String
    )
    let noteRes = try await session.handle(
      path: "/api/library/create",
      payload: [
        "title": "Org Edge Note",
        "body": "Body text for folder role propagation and metadata edit.",
        "folderID": subFolderID,
      ]
    )
    let noteID = try XCTUnwrap(noteRes["id"] as? String)
    let noteUUID = try XCTUnwrap(UUID(uuidString: noteID))

    // Move SubFolder under RootFolder and propagate .core role to existing documents
    let movedRes = try await session.handle(
      path: "/api/library/folder-update",
      payload: [
        "id": subFolderID,
        "name": "SubFolderRenamed",
        "parentID": rootFolderID,
        "updateParent": true,
        "defaultCorpusRole": "core",
        "updateDefaultCorpusRole": true,
        "applyRoleToExisting": true,
      ]
    )
    let movedFolder = try XCTUnwrap(movedRes["folder"] as? [String: Any])
    XCTAssertEqual(movedFolder["name"] as? String, "SubFolderRenamed")
    XCTAssertEqual(movedFolder["parentID"] as? String, rootFolderID)
    let afterRoleProp = try await session.handle(
      path: "/api/library/reference", payload: ["id": noteID]
    )
    XCTAssertEqual(afterRoleProp["corpusRole"] as? String, "core")

    // Downgrade corpus role from core -> personal (exercises pin subtraction)
    _ = try await session.handle(
      path: "/api/library/document-update",
      payload: ["id": noteID, "corpusRole": "personal"]
    )
    let afterDowngrade = try await session.handle(
      path: "/api/library/reference", payload: ["id": noteID]
    )
    XCTAssertEqual(afterDowngrade["corpusRole"] as? String, "personal")

    // 2. Single-document metadata update (title, summary, tags) + validation errors
    _ = try await session.handle(
      path: "/api/library/document-update",
      payload: [
        "id": noteID,
        "title": "Updated Edge Title",
        "summary": "Custom summary text",
        "tags": ["swift", "webkit"],
      ]
    )
    let afterMeta = try await session.handle(
      path: "/api/library/reference", payload: ["id": noteID]
    )
    XCTAssertEqual(afterMeta["title"] as? String, "Updated Edge Title")
    XCTAssertEqual(afterMeta["summary"] as? String, "Custom summary text")
    XCTAssertEqual(afterMeta["tags"] as? [String], ["swift", "webkit"])

    // Public KnowledgeStore.removeTags with active search text
    fixture.store.knowledge.updateSearchText("Updated")
    await fixture.store.knowledge.removeTags(["webkit"], from: [noteUUID])
    let afterStoreRemove = try await session.handle(
      path: "/api/library/reference", payload: ["id": noteID]
    )
    XCTAssertEqual(afterStoreRemove["tags"] as? [String], ["swift"])

    // Empty title rejected
    do {
      _ = try await session.handle(
        path: "/api/library/document-update",
        payload: ["id": noteID, "title": "   "]
      )
      XCTFail("Expected empty title error")
    } catch {}

    // Empty document-update payload rejected (400)
    do {
      _ = try await session.handle(
        path: "/api/library/document-update",
        payload: ["id": noteID]
      )
      XCTFail("Expected invalid empty document-update")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, 400)
    }

    // Missing document ID rejected
    do {
      _ = try await session.handle(
        path: "/api/library/document-update",
        payload: ["id": UUID().uuidString, "corpusRole": "personal"]
      )
      XCTFail("Expected missing document error")
    } catch {}

    // Missing folder on folder-update and folder-delete rejected
    do {
      _ = try await session.handle(
        path: "/api/library/folder-update",
        payload: ["id": UUID().uuidString, "name": "Nope"]
      )
      XCTFail("Expected missing folder error on update")
    } catch {}
    do {
      _ = try await session.handle(
        path: "/api/library/folder-delete",
        payload: ["id": UUID().uuidString, "confirmed": true]
      )
      XCTFail("Expected missing folder error on delete")
    } catch {}

    // Invalid list scope & kind filter excluding notes
    do {
      _ = try await session.handle(
        path: "/api/library/list",
        payload: ["scope": "not-a-valid-uuid"]
      )
      XCTFail("Expected invalid scope error")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, 400)
    }
    let pdfOnly = try await session.handle(
      path: "/api/library/list",
      payload: ["kind": "pdf"]
    )
    XCTAssertEqual((pdfOnly["items"] as? [[String: Any]])?.count, 0)

    // Delete folder while it is active folderScope shifts scope to parent
    let subFolderUUID = try XCTUnwrap(UUID(uuidString: subFolderID))
    fixture.store.knowledge.setFolderScope(.folder(subFolderUUID))
    _ = try await session.handle(
      path: "/api/library/folder-delete",
      payload: ["id": subFolderID, "confirmed": true]
    )
    XCTAssertEqual(
      fixture.store.knowledge.folderScope, .folder(try XCTUnwrap(UUID(uuidString: rootFolderID))))

    // 3. Annotation rejecting both-empty note and highlight
    let emptyAnnotation = KnowledgeAnnotation(
      documentID: noteUUID,
      revisionID: nil,
      locator: nil,
      highlightedText: "   ",
      note: "   "
    )
    let emptySaved = await fixture.store.knowledge.saveAnnotation(emptyAnnotation)
    XCTAssertFalse(emptySaved)
    XCTAssertNotNil(fixture.store.knowledge.lastError)

    // 4. Document with https sourceURL emits sourceURL & imported PNG image returns imageDataURL
    let webNote = KnowledgeNote(
      title: "Web Reference",
      sourceURL: URL(string: "https://example.org/reference"),
      markdown: "Saved web excerpt body."
    )
    let createdWebNote = await fixture.store.knowledge.createNote(webNote)
    let webDocID = try XCTUnwrap(createdWebNote?.id)
    let webOpened = try await session.handle(
      path: "/api/library/open", payload: ["id": webDocID.uuidString]
    )
    XCTAssertEqual(webOpened["sourceURL"] as? String, "https://example.org/reference")

    let pngBase64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMoaJgAAALkAYHgYVwLAAAAAElFTkSuQmCC"
    let imgPreview = try await session.handle(
      path: "/api/library/import-preview",
      payload: ["name": "diagram.png", "data": pngBase64]
    )
    let imgTicket = try XCTUnwrap(imgPreview["ticket"] as? String)
    _ = try await session.handle(
      path: "/api/library/import-confirm",
      payload: ["ticket": imgTicket]
    )
    await fixture.store.knowledge.reload()
    let imgDoc = try XCTUnwrap(fixture.store.knowledge.documents.first { $0.kind == .image })
    let imgOpened = try await session.handle(
      path: "/api/library/open", payload: ["id": imgDoc.id.uuidString]
    )
    let dataURL = try XCTUnwrap(imgOpened["imageDataURL"] as? String)
    XCTAssertTrue(dataURL.hasPrefix("data:image/png;base64,"))
  }
}
