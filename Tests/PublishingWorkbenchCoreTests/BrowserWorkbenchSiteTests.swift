import Foundation
import PublishingDomainContracts
import XCTest

@MainActor
final class BrowserWorkbenchSiteTests: XCTestCase {
  func testBodyToolsRespectDraftVersionAndLeaveMacTextUntouched() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()
    let created = try await session.handle(path: "/api/create", payload: ["title": "Outline"])
    let id = try XCTUnwrap(created["id"] as? String)
    let token = try XCTUnwrap(created["version"] as? String)
    let buffer = ["id": id, "version": token, "body": "🪶\n## 草稿"]
    let outline = try await session.handle(path: "/api/outline", payload: buffer)
    let headings = try XCTUnwrap(outline["headings"] as? [[String: Any]])
    XCTAssertEqual(headings.count, 1)
    XCTAssertEqual(headings.first?["start"] as? Int, 3)
    let rendered = try await session.handle(path: "/api/preview", payload: buffer)
    XCTAssertTrue(try XCTUnwrap(rendered["html"] as? String).contains("草稿"))
    let stillSaved = try await session.handle(path: "/api/open", payload: ["id": id])
    XCTAssertEqual(stillSaved["body"] as? String, created["body"] as? String)
    XCTAssertEqual(stillSaved["version"] as? String, token)
    _ = try await session.handle(path: "/api/save", payload: buffer)
    for path in ["/api/outline", "/api/preview"] {
      do {
        _ = try await session.handle(path: path, payload: buffer)
        XCTFail("The old draft version was accepted")
      } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    }
  }

  func testBrowserTrashAndRestoreRevalidateTheirReviewedVersions() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()
    let doc = try await session.handle(path: "/api/create", payload: ["title": "Recoverable"])
    let id = try XCTUnwrap(doc["id"] as? String)
    let version = try XCTUnwrap(doc["version"] as? String)
    let changed = try await session.handle(
      path: "/api/save", payload: ["id": id, "version": version, "body": "New"])
    do {
      _ = try await session.handle(
        path: "/api/trash", payload: ["id": id, "version": version, "confirmed": true])
      XCTFail("A stale trash action was accepted")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    _ = try await session.handle(
      path: "/api/trash",
      payload: ["id": id, "version": try XCTUnwrap(changed["version"]), "confirmed": true])
    let list = try await session.handle(path: "/api/recycle-list", payload: [:])
    let rows = try XCTUnwrap(list["items"] as? [[String: String]])
    let item = try XCTUnwrap(rows.first { $0["id"] == id })
    _ = try await session.handle(
      path: "/api/recycle-restore",
      payload: ["id": id, "version": try XCTUnwrap(item["version"]), "confirmed": true])
    let restored = try await session.handle(path: "/api/open", payload: ["id": id])
    XCTAssertEqual(restored["body"] as? String, "New")
  }

  func testWritingBatchAndHistoryRecheckReviewedVersions() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let session = store.makeBrowserWorkbenchSession()
    var targets: [[String: String]] = []
    for title in ["First", "Second"] {
      let created = try await session.handle(path: "/api/create", payload: ["title": title])
      let id = try XCTUnwrap(created["id"] as? String)
      let token = try XCTUnwrap(created["version"] as? String)
      let saved = try await session.handle(
        path: "/api/save",
        payload: [
          "id": id, "version": token,
          "body": "one test", "summary": "Summary", "tags": ["Birds"],
        ])
      XCTAssertEqual(saved["tags"] as? [String], ["Birds"])
      targets.append(["id": id, "version": try XCTUnwrap(saved["version"] as? String)])
    }
    let request: [String: Any] = ["query": "one", "replacement": "two", "targets": targets]
    let preview = try await session.handle(path: "/api/replace-preview", payload: request)
    XCTAssertEqual((preview["items"] as? [[String: Any]])?.count, 2)
    _ = try await session.handle(path: "/api/replace-confirm", payload: request)
    do {
      _ = try await session.handle(path: "/api/replace-confirm", payload: request)
      XCTFail("Stale batch was accepted")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    let opened = try await session.handle(path: "/api/open", payload: targets[0])
    XCTAssertEqual(opened["body"] as? String, "two test")
    let versions = try await session.handle(path: "/api/versions", payload: opened)
    let snapshots = try XCTUnwrap(versions["versions"] as? [[String: String]])
    let snapshot = try XCTUnwrap(snapshots.first?["id"])
    var diffRequest = opened
    diffRequest["snapshot"] = snapshot
    let diff = try await session.handle(path: "/api/version-diff", payload: diffRequest)
    XCTAssertGreaterThan(try XCTUnwrap(diff["added"] as? Int), 0)
  }

  func testGitSettingsRequireMacConsentAndAValidCurrentVersion() async throws {
    let fixture = TestWorkbenchFixture()
    let denied = fixture.store.makeBrowserWorkbenchSession()
    let overview = try await denied.handle(path: "/api/site/overview", payload: [:])
    let request: [String: Any] = [
      "version": try XCTUnwrap(overview["settingsVersion"] as? String),
      "branch": "test-release", "strategy": "reviewRequest", "polling": false, "interval": 15,
    ]
    do {
      _ = try await denied.handle(path: "/api/site/settings", payload: request)
      XCTFail("Settings changed without Mac approval")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    let allowed = fixture.store.makeBrowserWorkbenchSession(authorizeSiteAction: { _, _ in true })
    _ = try await allowed.handle(path: "/api/site/settings", payload: request)
    XCTAssertEqual(fixture.store.activeProfile.branch, "test-release")
    do {
      _ = try await allowed.handle(path: "/api/site/settings", payload: request)
      XCTFail("Stale settings accepted")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
  }

  func testCrossSiteSearchRequiresApprovalAndReturnsStableSiteIdentity() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let original = store.activeProfileID
    let other = store.createProfile(named: "Search target")
    store.selectProfile(other.id)
    let remote = store.makeBrowserWorkbenchSession()
    let created = try await remote.handle(
      path: "/api/create", payload: ["title": "Remote search needle"])
    store.selectProfile(original)
    let query: [String: Any] = ["query": "needle", "confirmed": true]
    let denied = store.makeBrowserWorkbenchSession(authorizeSiteAction: { _, _ in false })
    do {
      _ = try await denied.handle(path: "/api/search-sites", payload: query)
      XCTFail("Searching a different site requires Mac approval")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 403) }
    let approved = store.makeBrowserWorkbenchSession(authorizeSiteAction: { _, _ in true })
    let result = try await approved.handle(path: "/api/search-sites", payload: query)
    let items = try XCTUnwrap(result["items"] as? [[String: String]])
    XCTAssertEqual(items.first?["siteID"], other.id.uuidString)
    XCTAssertEqual(items.first?["id"], created["id"] as? String)
    XCTAssertEqual(store.activeProfileID, original)
  }

  func testSwitchRequiresFreshPairingForTargetSite() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let previous = store.activeProfileID
    let next = store.createProfile(named: "Second site")
    store.selectProfile(previous)
    let session = store.makeBrowserWorkbenchSession(authorizeSiteAction: { _, _ in true })
    let result = try await session.handle(path: "/api/site/switch", payload: ["name": next.name])
    XCTAssertEqual(result["switched"] as? Bool, true)
    XCTAssertEqual(store.activeProfileID, next.id)
    do {
      _ = try await session.handle(path: "/api/list", payload: [:])
      XCTFail("Pairing reached a different site")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 401) }
  }

  func testRecentHistoryUsesVisibleArticleAndRedactsStoredDetails() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let profileID = store.activeProfileID
    let id = store.createDraftWithoutChangingSelection()
    var draft = try XCTUnwrap(store.draft(for: id))
    draft.title = "公开测试文章"
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    func record(_ site: UUID?, owner: UUID?, paths: [String]) {
      fixture.addReleaseRecord(
        .init(
          kind: .remoteDirectCommit, title: "SENSITIVE HISTORICAL TITLE",
          summary: "SENSITIVE DIAGNOSTIC",
          siteProfileID: site, draftID: owner, draftTitle: "SENSITIVE OLD TITLE",
          changedPaths: paths, commitSHA: "0000000000000000000000000000000000000001"))
    }
    record(profileID, owner: id, paths: ["content/posts/public.md"])
    record(profileID, owner: id, paths: ["private/notes/other.md"])
    record(UUID(), owner: id, paths: ["content/posts/public.md"])
    record(nil, owner: id, paths: [])
    record(profileID, owner: nil, paths: [])
    let session = store.makeBrowserWorkbenchSession()
    let response = try await session.handle(path: "/api/site/history", payload: [:])
    let rows = try XCTUnwrap(response["records"] as? [[String: String]])
    XCTAssertEqual(rows.count, 1)
    XCTAssertEqual(rows.first?["title"], "公开测试文章")
    XCTAssertEqual(Set(try XCTUnwrap(rows.first).keys), ["title", "kind", "status", "at"])
    let data = try JSONSerialization.data(withJSONObject: response)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("SENSITIVE"))
    draft = try XCTUnwrap(store.draft(for: id))
    draft.visibility = .private
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    let restricted = try await session.handle(path: "/api/site/history", payload: [:])
    XCTAssertEqual((restricted["records"] as? [[String: String]])?.count, 0)
  }

  func testVisiblePagesUseNativeRoutingAndConflictingWritesPreserveMacSource() async throws {
    let fixture = TestWorkbenchFixture()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let content = root.appendingPathComponent("content")
    try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func write(_ file: String, _ text: String) throws {
      try Data(text.utf8).write(to: content.appendingPathComponent(file))
    }
    try write("_index.md", "+++\ntitle = \"首页\"\n+++\n")
    let original = "+++\ntitle = \"关于\"\n+++\n\r\n原文\r\n"
    try write("about.md", original)
    try write("secret.md", "+++\ntitle = \"保密\"\n[extra]\nprivate = true\n+++\n隐藏内容")
    try FileManager.default.createSymbolicLink(
      at: content.appendingPathComponent("shortcut.md"),
      withDestinationURL: content.appendingPathComponent("secret.md"))
    fixture.store.updateActiveProfile {
      $0.siteKind = .jinfang
      $0.localRepositoryRootPath = root.path
      $0.contentRoot = "content"
    }
    let session = fixture.store.makeBrowserWorkbenchSession()
    let summary = try await session.handle(path: "/api/site/overview", payload: [:])
    let pages = try XCTUnwrap(summary["pages"] as? [[String: Any]])
    XCTAssertEqual(pages.compactMap { $0["route"] as? String }, ["/", "/about/"])
    let id = try XCTUnwrap(pages.last?["id"] as? String)
    let opened = try await session.handle(path: "/api/site/open", payload: ["id": id])
    XCTAssertEqual(opened["source"] as? String, original)
    let version = try XCTUnwrap(opened["version"] as? String)
    let changed = original + "浏览器保存"
    _ = try await session.handle(
      path: "/api/site/save", payload: ["id": id, "version": version, "source": changed])
    let url = content.appendingPathComponent("about.md")
    XCTAssertEqual(try Data(contentsOf: url), Data(changed.utf8))
    try write("about.md", "Mac 编辑器更新")
    do {
      _ = try await session.handle(
        path: "/api/site/save", payload: ["id": id, "version": version, "source": "旧的副本"])
      XCTFail("Expected a stale-write conflict")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    XCTAssertEqual(try Data(contentsOf: url), Data("Mac 编辑器更新".utf8))
    for invalid in ["content/secret.md", "../outside.md"] {
      do {
        _ = try await session.handle(path: "/api/site/open", payload: ["id": invalid])
        XCTFail("Expected an unavailable page")
      } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }
    }
    let scope = try XCTUnwrap(summary["scope"] as? String)
    let created = try await session.handle(
      path: "/api/site/create", payload: ["scope": scope, "title": "联系", "filename": "contact.md"])
    XCTAssertEqual(created["route"] as? String, "/contact/")
    XCTAssertEqual(created["draft"] as? Bool, true)
    do {
      _ = try await session.handle(
        path: "/api/site/create",
        payload: ["scope": scope, "title": "同名", "filename": "contact.md"])
      XCTFail("Expected existing route to be preserved")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }

    let other = root.appendingPathComponent("another")
    try FileManager.default.createDirectory(
      at: other.appendingPathComponent("content"), withIntermediateDirectories: true)
    fixture.store.updateActiveProfile { $0.localRepositoryRootPath = other.path }
    do {
      _ = try await session.handle(
        path: "/api/site/create", payload: ["scope": scope, "title": "过期", "filename": "stale.md"])
      XCTFail("Creating from an old overview must not write to the newly selected project")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: other.appendingPathComponent("content/stale.md").path))
  }
}
