import CoreGraphics
import Foundation
import ImageIO
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import PublishingKnowledgeCore
import UniformTypeIdentifiers
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class BrowserWorkbenchEnhancementsTests: XCTestCase {
  func testEditorRecoveryIsScopedToTheWorkspaceAndSiteAcrossPairings() async throws {
    let first = TestWorkbenchFixture()
    let second = TestWorkbenchFixture()
    let profile = first.store.activeProfile
    second.store.setProfiles([profile])
    second.store.selectProfile(profile.id)

    func readScope(_ store: WorkbenchStore) async throws -> String {
      let list = try await store.makeBrowserWorkbenchSession().handle(
        path: "/api/list", payload: [:])
      return try XCTUnwrap(list["recoveryScope"] as? String)
    }

    let initial = try await readScope(first.store)
    let pairedAgain = try await readScope(first.store)
    let copiedProfile = try await readScope(second.store)
    let otherSite = first.store.createProfile(named: "Another site")
    first.store.selectProfile(otherSite.id)
    let differentSite = try await readScope(first.store)
    first.store.selectProfile(profile.id)
    let returned = try await readScope(first.store)

    XCTAssertNotNil(initial.range(of: "^[a-f0-9]{64}$", options: .regularExpression))
    XCTAssertEqual(initial, pairedAgain)
    XCTAssertEqual(initial, returned)
    XCTAssertNotEqual(initial, copiedProfile)
    XCTAssertNotEqual(initial, differentSite)
  }

  func testExactPublishReceiptSurvivesFreshSessionAndHistoryLimit() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let profile = store.activeProfile
    let draftID = store.createDraftWithoutChangingSelection()
    let receiptID = UUID()
    let path = "content/posts/receipt.md"
    let sha = "1234567890abcdef1234567890abcdef12345678"
    let article = RepositoryWorktreeArticleVerificationTarget(
      draftID: draftID, title: "Archived private title", summary: "Archived private summary",
      markdownPath: path)
    let review = RepositoryWorktreePublishConfirmation(
      snapshot: .init(
        repositoryRoot: "/synthetic-root", gitCommonDirectory: "/synthetic-root/.git",
        branch: "main", headSHA: sha, originURL: "https://example.invalid/repo.git",
        remoteBranchSHA: sha, statusFingerprint: "test",
        entries: [.init(kind: .modified, status: " M", path: path)]),
      commitMessage: "Synthetic publish", articleVerificationTarget: article, pathScope: [path])
    let prior = store.makeBrowserWorkbenchSession()
    prior.pendingPublishReceipts[receiptID] = (draftID, "first-tab")
    let request = ["id": receiptID.uuidString]
    let waiting = try await prior.handle(
      path: "/api/publish/receipt", payload: request, publicationOwner: "first-tab")
    XCTAssertEqual(waiting["phase"] as? String, "waiting")
    let anotherTab = try await prior.handle(
      path: "/api/publish/receipt", payload: request, publicationOwner: "second-tab")
    XCTAssertEqual(anotherTab["phase"] as? String, "unknown")

    // Nothing about the same article on a different attempt can prove this one.
    let journal = RepositoryWorktreePushRecoveryRecord(
      profile: profile, confirmation: review, commitSHA: sha, receiptID: receiptID)
    try store.worktreePushRecoveryStore.save(journal)
    let reopened = store.makeBrowserWorkbenchSession()
    let uncertain = try await reopened.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(uncertain["phase"] as? String, "verificationRequired")
    XCTAssertEqual(uncertain["commit"] as? String, "12345678")
    store.recordConfirmedWorktreePush(
      .init(
        commitSHA: sha, branch: "main", pushed: true, remoteCommitSHA: sha, committedPaths: [path]),
      profile: profile, article: article, receiptID: journal.receiptID)
    for offset in 1...30 {
      fixture.addReleaseRecord(
        .init(
          kind: .remoteDirectCommit, title: "Other attempt", summary: "Unrelated",
          siteProfileID: profile.id, draftID: draftID, changedPaths: [path],
          createdAt: Date().addingTimeInterval(TimeInterval(offset))))
    }
    let latest = try await reopened.handle(path: "/api/site/history", payload: [:])
    let recent = try XCTUnwrap(latest["activities"] as? [[String: Any]])
    XCTAssertFalse(recent.contains { ($0["id"] as? String) == receiptID.uuidString })
    let exact = try await reopened.handle(path: "/api/site/history", payload: request)
    let matching = try XCTUnwrap(exact["activities"] as? [[String: Any]])
    XCTAssertEqual(matching.compactMap { $0["id"] as? String }, [receiptID.uuidString])
    let pushed = try await reopened.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(pushed["phase"] as? String, "pushed")
    XCTAssertEqual(pushed["commit"] as? String, "12345678")
    XCTAssertFalse(String(describing: pushed).contains("Archived private"))

    var draft = try XCTUnwrap(store.draft(for: draftID))
    draft.visibility = .private
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    let invisible = try await reopened.handle(path: "/api/publish/receipt", payload: request)
    XCTAssertEqual(invisible["phase"] as? String, "unknown")
    XCTAssertNil(invisible["commit"])
  }

  func testBrowserPreflightUsesUnsavedFieldsWithoutSaving() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()
    let doc = try await session.handle(path: "/api/create", payload: ["title": "Saved Title"])
    let draftID = try XCTUnwrap(doc["id"] as? String)
    let preview = try await session.handle(
      path: "/api/publish/preflight",
      payload: [
        "id": draftID, "title": "", "slug": "../outside", "summary": "", "body": "",
        "siteDraft": true, "date": "2030-01-02T00:00:00Z", "coverAttachmentID": NSNull(),
      ])
    let issues = try XCTUnwrap(preview["issues"] as? [[String: Any]])
    let fields = Set(issues.compactMap { $0["field"] as? String })
    XCTAssertTrue(Set(["title", "slug", "summary", "body", "draft", "date"]).isSubset(of: fields))
    XCTAssertTrue(issues.allSatisfy { ($0["draftID"] as? String) == draftID })
    let prefix = "🪶\n![说明]("
    let path = "/missing-browser-preview.png"
    let link = prefix + path + ")"
    let precise = try await session.handle(
      path: "/api/publish/preflight", payload: ["id": draftID, "body": link])
    let preciseIssues = try XCTUnwrap(precise["issues"] as? [[String: Any]])
    let ranges = preciseIssues.compactMap { $0["range"] as? [String: Int] }
    XCTAssertEqual(ranges, [["location": prefix.utf16.count, "length": path.utf16.count]])
    let repeated = try await session.handle(
      path: "/api/publish/preflight", payload: ["id": draftID, "body": link + "\n" + link])
    let repeatedIssues = try XCTUnwrap(repeated["issues"] as? [[String: Any]])
    XCTAssertTrue(repeatedIssues.allSatisfy { $0["range"] == nil })
    let reopened = try await session.handle(path: "/api/open", payload: ["id": draftID])
    XCTAssertEqual(reopened["title"] as? String, "Saved Title")
    XCTAssertEqual(reopened["version"] as? String, doc["version"] as? String)
  }

  private func removeTemporaryItem(_ url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      // Ignore temporary directory cleanup errors in tests.
    }
  }

  private func makeRasterImageData(type: UTType, width: Int = 8, height: Int = 8) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      throw BrowserWorkbenchFailure(status: 500, message: "Failed to allocate bitmap context")
    }
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let cgImage = try XCTUnwrap(context.makeImage())
    let output = NSMutableData()
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cgImage, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private func expectFailureStatus(
    _ expectedStatus: Int,
    _ operation: () async throws -> Any
  ) async {
    do {
      _ = try await operation()
      XCTFail("Expected BrowserWorkbenchFailure(\(expectedStatus))")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, expectedStatus)
    } catch {
      XCTFail("Unexpected error type: \(error)")
    }
  }

  private func expectSyncFailureStatus(
    _ expectedStatus: Int,
    _ operation: () throws -> Any
  ) {
    do {
      _ = try operation()
      XCTFail("Expected BrowserWorkbenchFailure(\(expectedStatus))")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, expectedStatus)
    } catch {
      XCTFail("Unexpected error type: \(error)")
    }
  }

  func testImageUploadStageHandlesHEICSVGAndRejections() async throws {
    let heicData = try makeRasterImageData(type: .heic)
    let stagedHEIC = try BrowserWorkbenchImageUpload.stage(
      name: "field photo.HEIC",
      encoded: heicData.base64EncodedString()
    )
    defer {
      BrowserWorkbenchImageUpload.removeStagingDirectory(stagedHEIC.deletingLastPathComponent())
    }
    XCTAssertEqual(stagedHEIC.pathExtension.lowercased(), "jpg")
    XCTAssertEqual(stagedHEIC.lastPathComponent, "field-photo.jpg")
    let decodedHEIC = try Data(contentsOf: stagedHEIC)
    let source = try XCTUnwrap(CGImageSourceCreateWithData(decodedHEIC as CFData, nil))
    XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)

    let stagedHEIF = try BrowserWorkbenchImageUpload.stage(
      name: "clip.heif",
      encoded: heicData.base64EncodedString()
    )
    defer {
      BrowserWorkbenchImageUpload.removeStagingDirectory(stagedHEIF.deletingLastPathComponent())
    }
    XCTAssertEqual(stagedHEIF.pathExtension.lowercased(), "jpg")

    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(
        name: "broken.heic",
        encoded: Data("not-heic".utf8).base64EncodedString()
      )
    }
    let pngData = try makeRasterImageData(type: .png)
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(
        name: "mismatched.heic",
        encoded: pngData.base64EncodedString()
      )
    }

    let safeSVG = Data(
      "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\"><circle cx=\"5\" cy=\"5\" r=\"4\"/></svg>"
        .utf8
    ).base64EncodedString()
    let stagedSVG = try BrowserWorkbenchImageUpload.stage(
      name: "diagram.svg",
      encoded: safeSVG,
      allowSVG: true
    )
    defer {
      BrowserWorkbenchImageUpload.removeStagingDirectory(stagedSVG.deletingLastPathComponent())
    }
    XCTAssertEqual(stagedSVG.lastPathComponent, "diagram.svg")

    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(name: "diagram.svg", encoded: safeSVG, allowSVG: false)
    }
    let unsafeSVG = Data("<svg><script>alert(1)</script></svg>".utf8).base64EncodedString()
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(name: "evil.svg", encoded: unsafeSVG, allowSVG: true)
    }
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(name: "bad.png", encoded: "not-valid-base64!!!")
    }
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(
        name: ".hidden.png", encoded: pngData.base64EncodedString())
    }
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchImageUpload.stage(
        name: "dir/pic.png", encoded: pngData.base64EncodedString())
    }
  }

  func testImageImportSmartInsertionAutoRenameAndValidation() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()
    let pngBase64 = try makeRasterImageData(type: .png).base64EncodedString()
    let created = try await session.handle(path: "/api/create", payload: ["title": "Images"])
    let draftID = try XCTUnwrap(created["id"] as? String)
    var version = try XCTUnwrap(created["version"] as? String)

    // Invalid option types return 400.
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/image",
        payload: [
          "id": draftID, "version": version, "name": "a.png", "data": pngBase64,
          "autoRename": "yes",
        ]
      )
    }
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/image",
        payload: [
          "id": draftID, "version": version, "name": "a.png", "data": pngBase64,
          "cursorOffset": "2",
        ]
      )
    }
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/image",
        payload: [
          "id": draftID, "version": version, "name": "a.png", "data": pngBase64, "bodyMarkdown": 42,
        ]
      )
    }

    // Empty body insertion.
    let emptyRes = try await session.handle(
      path: "/api/image",
      payload: [
        "id": draftID, "version": version, "name": "first.png", "data": pngBase64,
        "bodyMarkdown": "", "cursorOffset": 0, "autoRename": true,
      ]
    )
    let firstLink = try XCTUnwrap(emptyRes["markdown"] as? String)
    XCTAssertEqual(emptyRes["bodyMarkdown"] as? String, firstLink)
    XCTAssertEqual(emptyRes["cursorOffset"] as? Int, firstLink.utf16.count)
    XCTAssertFalse((try XCTUnwrap(emptyRes["path"] as? String)).isEmpty)
    version = try XCTUnwrap(emptyRes["version"] as? String)

    // Middle insertion between lines.
    let midRes = try await session.handle(
      path: "/api/image",
      payload: [
        "id": draftID, "version": version, "name": "hero.png", "data": pngBase64,
        "bodyMarkdown": "Intro\nOutro", "cursorOffset": 5, "autoRename": true,
      ]
    )
    let midLink = try XCTUnwrap(midRes["markdown"] as? String)
    XCTAssertEqual(midRes["bodyMarkdown"] as? String, "Intro\n\n\(midLink)\n\nOutro")
    XCTAssertEqual(midRes["cursorOffset"] as? Int, ("Intro\n\n" + midLink).utf16.count)
    version = try XCTUnwrap(midRes["version"] as? String)

    // Start insertion and surrogate-pair alignment.
    let startRes = try await session.handle(
      path: "/api/image",
      payload: [
        "id": draftID, "version": version, "name": "start.png", "data": pngBase64,
        "bodyMarkdown": "🪶Tail", "cursorOffset": 1,
      ]
    )
    let startLink = try XCTUnwrap(startRes["markdown"] as? String)
    XCTAssertEqual(startRes["bodyMarkdown"] as? String, "\(startLink)\n\n🪶Tail")
    XCTAssertEqual(startRes["cursorOffset"] as? Int, startLink.utf16.count)
    version = try XCTUnwrap(startRes["version"] as? String)

    // Trailing single newline case.
    let trailingRes = try await session.handle(
      path: "/api/image",
      payload: [
        "id": draftID, "version": version, "name": "end.png", "data": pngBase64,
        "bodyMarkdown": "Line1\n", "cursorOffset": 6,
      ]
    )
    let endLink = try XCTUnwrap(trailingRes["markdown"] as? String)
    XCTAssertEqual(trailingRes["bodyMarkdown"] as? String, "Line1\n\n\(endLink)")
    version = try XCTUnwrap(trailingRes["version"] as? String)

    // Collision without autoRename -> 409; with autoRename -> -2 suffix.
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/image",
        payload: [
          "id": draftID, "version": version, "name": "hero.png", "data": pngBase64,
          "bodyMarkdown": "Body", "autoRename": false,
        ]
      )
    }
    let renamedRes = try await session.handle(
      path: "/api/image",
      payload: [
        "id": draftID, "version": version, "name": "hero.png", "data": pngBase64,
        "bodyMarkdown": "Body", "autoRename": true,
      ]
    )
    let renamedPath = try XCTUnwrap(renamedRes["path"] as? String)
    XCTAssertTrue(renamedPath.contains("hero-2.png"), "Expected -2 suffix, got \(renamedPath)")
    XCTAssertTrue((try XCTUnwrap(renamedRes["markdown"] as? String)).contains("hero-2"))
  }

  func testReviewFiltersReuseDesktopChecksOnlyWhenRequestedAndExcludeLocalDrafts() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    store.createDraft()
    let draft = try XCTUnwrap(store.selectedDraft)
    store.createGeneralDraft()
    let session = store.makeBrowserWorkbenchSession()
    let result = try await session.handle(path: "/api/list", payload: ["includeLocal": true])
    XCTAssertEqual(result["reviewFilters"] as? [String], DraftReviewFilter.allCases.map(\.rawValue))
    let rows = try XCTUnwrap(result["drafts"] as? [[String: Any]])
    XCTAssertTrue(rows.allSatisfy { $0["reviewMatch"] == nil })
    let task = try XCTUnwrap(store.draftTaskQueueStates(for: [draft])[draft.id])
    let expected = [
      "pendingChanges": true,
      "checkFailed": task.hasPreflightErrors,
      "attention": task.hasPreflightErrors || task.hasPreflightWarnings || task.hasImageIssues
        || store.hasAdditionalDraftRisk(draft.id),
    ]
    for (name, matches) in expected {
      let list = try await session.handle(
        path: "/api/list", payload: ["reviewFilter": name, "includeLocal": true])
      let articles = try XCTUnwrap(list["drafts"] as? [[String: Any]])
      XCTAssertEqual(articles.count, rows.count)
      XCTAssertTrue(articles.contains { $0["localDraft"] as? Bool == true })
      XCTAssertFalse(
        articles.contains { $0["localDraft"] as? Bool == true && $0["reviewMatch"] != nil })
      let row = try XCTUnwrap(articles.first { $0["id"] as? String == draft.id.uuidString })
      XCTAssertEqual(row["reviewMatch"] as? String, matches ? name : nil)
    }
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/list", payload: ["reviewFilter": "unsupported"])
    }
  }

  func testBrowserCreatesLocalDraftWithoutChangingTheDesktopSelection() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    store.createDraft()
    let selected = store.selectedDraftID
    let focus = store.editorFocusRequest
    let session = store.makeBrowserWorkbenchSession()
    let originalCount = store.drafts.count
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/create", payload: ["localDraft": "yes"])
    }
    XCTAssertEqual(store.drafts.count, originalCount)
    let doc = try await session.handle(
      path: "/api/create", payload: ["title": "Offline notes", "localDraft": true])
    let id = try XCTUnwrap(doc["id"] as? String)
    XCTAssertEqual(doc["articleState"] as? String, "localOnly")
    XCTAssertEqual(doc["isLocalDraft"] as? Bool, true)
    XCTAssertEqual(doc["title"] as? String, "Offline notes")
    XCTAssertEqual(store.selectedDraftID, selected)
    XCTAssertEqual(store.editorFocusRequest, focus)
    let site = try await session.handle(path: "/api/list", payload: [:])
    let rows = try XCTUnwrap(site["drafts"] as? [[String: Any]])
    XCTAssertFalse(rows.contains { $0["id"] as? String == id })
    XCTAssertEqual(
      rows.first { $0["id"] as? String == selected?.uuidString }?["articleState"] as? String,
      "draft")
    let all = try await session.handle(path: "/api/list", payload: ["includeLocal": true])
    let local = try XCTUnwrap(all["drafts"] as? [[String: Any]]).first { $0["id"] as? String == id }
    XCTAssertEqual(local?["articleState"] as? String, "localOnly")
  }

  func testLocalDraftVisibilityAndExtendedMetadataInOpenAndSave() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let session = store.makeBrowserWorkbenchSession()

    store.createGeneralDraft()
    var local = try XCTUnwrap(store.drafts.first(where: \.isGeneralDraft))
    local.title = "Local Memo"
    local.slug = "local-memo"
    local.bodyMarkdown = "Initial local body"
    XCTAssertTrue(store.updateDraftFromEditor(local))
    let localID = local.id.uuidString

    // Areas & list default exclude local drafts; includeLocal: true exposes them.
    let defaultAreas = try await session.handle(path: "/api/areas", payload: [:])
    XCTAssertNil(defaultAreas["localDraftCount"])
    let localAreas = try await session.handle(path: "/api/areas", payload: ["includeLocal": true])
    XCTAssertEqual(localAreas["includeLocal"] as? Bool, true)
    XCTAssertEqual(localAreas["localDraftCount"] as? Int, 1)

    let defaultList = try await session.handle(path: "/api/list", payload: [:])
    let defaultDrafts = try XCTUnwrap(defaultList["drafts"] as? [[String: Any]])
    XCTAssertFalse(defaultDrafts.contains { ($0["id"] as? String) == localID })

    let localList = try await session.handle(path: "/api/list", payload: ["includeLocal": true])
    let localDrafts = try XCTUnwrap(localList["drafts"] as? [[String: Any]])
    let localRow = try XCTUnwrap(localDrafts.first { ($0["id"] as? String) == localID })
    XCTAssertEqual(localRow["localDraft"] as? Bool, true)
    XCTAssertEqual(localRow["draft"] as? Bool, true)
    XCTAssertEqual(localRow["date"] as? String, local.date.ISO8601Format())
    XCTAssertEqual(localRow["folder"] as? String, local.generalDraftFolderName ?? "")

    let defaultSearch = try await session.handle(
      path: "/api/search", payload: ["query": "Initial local body"])
    XCTAssertEqual((defaultSearch["hits"] as? [[String: Any]])?.count, 0)
    let localSearch = try await session.handle(
      path: "/api/search", payload: ["query": "Initial local body", "includeLocal": true])
    XCTAssertEqual((localSearch["hits"] as? [[String: Any]])?.first?["id"] as? String, localID)
    let filtered = try await session.handle(
      path: "/api/search",
      payload: ["query": "body:\"local body\" -title:Archive", "includeLocal": true])
    let scopedHit = try XCTUnwrap((filtered["hits"] as? [[String: Any]])?.first)
    XCTAssertEqual(scopedHit["id"] as? String, localID)
    XCTAssertEqual(scopedHit["match"] as? String, "local body")
    XCTAssertEqual(scopedHit["start"] as? Int, "Initial ".utf16.count)
    let excluded = try await session.handle(
      path: "/api/search",
      payload: ["query": "body:Initial -title:Memo", "includeLocal": true])
    XCTAssertFalse(
      try XCTUnwrap(excluded["hits"] as? [[String: Any]]).contains {
        ($0["id"] as? String) == localID
      })

    let openedLocal = try await session.handle(
      path: "/api/open", payload: ["id": localID, "localDraft": true])
    XCTAssertEqual(openedLocal["isLocalDraft"] as? Bool, true)
    XCTAssertEqual(openedLocal["localDraft"] as? Bool, true)
    let localVersion = try XCTUnwrap(openedLocal["version"] as? String)

    // Blocked without localDraft: true across endpoints.
    for (endpoint, extra): (String, [String: Any]) in [
      ("/api/open", ["id": localID]),
      ("/api/save", ["id": localID, "version": localVersion, "body": "x"]),
      ("/api/preview", ["id": localID, "version": localVersion]),
      ("/api/outline", ["id": localID, "version": localVersion]),
      ("/api/snapshot", ["id": localID, "version": localVersion]),
      ("/api/versions", ["id": localID, "version": localVersion]),
      ("/api/version-diff", ["id": localID, "version": localVersion, "snapshot": "none"]),
      ("/api/version-restore", ["id": localID, "version": localVersion, "snapshot": "none"]),
      ("/api/slug-preview", ["id": localID, "version": localVersion, "slug": "next-slug"]),
    ] {
      await expectFailureStatus(404) {
        try await session.handle(path: endpoint, payload: extra)
      }
    }

    // Allowed with localDraft: true.
    let outline = try await session.handle(
      path: "/api/outline",
      payload: ["id": localID, "version": localVersion, "body": "## Heading", "localDraft": true])
    XCTAssertEqual((outline["headings"] as? [[String: Any]])?.count, 1)
    let preview = try await session.handle(
      path: "/api/preview",
      payload: ["id": localID, "version": localVersion, "body": "**Bold**", "localDraft": true])
    XCTAssertTrue((try XCTUnwrap(preview["html"] as? String)).contains("<strong>Bold</strong>"))
    let slugPreview = try await session.handle(
      path: "/api/slug-preview",
      payload: ["id": localID, "version": localVersion, "slug": "renamed-memo", "localDraft": true])
    XCTAssertTrue((try XCTUnwrap(slugPreview["to"] as? String)).contains("renamed-memo"))
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/slug-preview",
        payload: ["id": localID, "version": localVersion, "slug": "bad slug!", "localDraft": true])
    }

    let snapshotRes = try await session.handle(
      path: "/api/snapshot", payload: ["id": localID, "version": localVersion, "localDraft": true])
    XCTAssertEqual(snapshotRes["saved"] as? Bool, true)
    let savedLocal = try await session.handle(
      path: "/api/save",
      payload: [
        "id": localID, "version": localVersion, "body": "Line 1\nLine 2",
        "title": "Updated Memo", "summary": "Short summary", "tags": ["note"],
        "categories": ["memo"], "slug": "renamed-memo", "localDraft": true,
      ]
    )
    let savedVersion = try XCTUnwrap(savedLocal["version"] as? String)
    let versionsRes = try await session.handle(
      path: "/api/versions", payload: ["id": localID, "version": savedVersion, "localDraft": true])
    let snapshotID = try XCTUnwrap((versionsRes["versions"] as? [[String: String]])?.first?["id"])
    let diffRes = try await session.handle(
      path: "/api/version-diff",
      payload: ["id": localID, "version": savedVersion, "snapshot": snapshotID, "localDraft": true])
    XCTAssertGreaterThan(try XCTUnwrap(diffRes["added"] as? Int), 0)
    let restored = try await session.handle(
      path: "/api/version-restore",
      payload: ["id": localID, "version": savedVersion, "snapshot": snapshotID, "localDraft": true])
    XCTAssertEqual(restored["body"] as? String, "Initial local body")
    let localImage = try await session.handle(
      path: "/api/image",
      payload: [
        "id": localID, "version": try XCTUnwrap(restored["version"] as? String),
        "localDraft": true, "name": "memo.png",
        "data": try makeRasterImageData(type: .png).base64EncodedString(),
      ])
    XCTAssertEqual(localImage["localDraft"] as? Bool, true)
    XCTAssertTrue((try XCTUnwrap(localImage["body"] as? String)).contains("memo.png"))
    XCTAssertEqual(store.draft(for: local.id)?.attachments.first?.originalFilename, "memo.png")

    // Extended metadata via applyWritingMetadata + applyEdit + /api/open.
    let siteCreated = try await session.handle(
      path: "/api/create", payload: ["title": "Site Article"])
    let siteID = try XCTUnwrap(siteCreated["id"] as? String)
    let siteVersion = try XCTUnwrap(siteCreated["version"] as? String)
    let pngBase64 = try makeRasterImageData(type: .png).base64EncodedString()
    let withImg = try await session.handle(
      path: "/api/image",
      payload: ["id": siteID, "version": siteVersion, "name": "cover.png", "data": pngBase64]
    )
    let attachments = try XCTUnwrap(withImg["attachments"] as? [[String: Any]])
    let attID = try XCTUnwrap(attachments.first?["id"] as? String)
    let siteUUID = try XCTUnwrap(UUID(uuidString: siteID))
    var siteDraft = try XCTUnwrap(store.draft(for: siteUUID))

    try session.applyEdit(
      siteDraft,
      body: "Body with metadata",
      store: store,
      metadata: [
        "date": "2026-06-15T10:30:00Z",
        "authors": ["Alice", "Bob"],
        "coverAttachmentID": attID,
      ]
    )
    let openedSite = try await session.handle(path: "/api/open", payload: ["id": siteID])
    XCTAssertEqual(openedSite["authors"] as? [String], ["Alice", "Bob"])
    XCTAssertEqual(openedSite["coverAttachmentID"] as? String, attID)
    XCTAssertTrue((try XCTUnwrap(openedSite["date"] as? String)).hasPrefix("2026-06-15"))
    let seo = try XCTUnwrap(openedSite["seo"] as? [String: Any])
    let cards = try XCTUnwrap(seo["cards"] as? [[String: Any]])
    XCTAssertFalse(cards.isEmpty)
    XCTAssertNotNil(cards.first?["titleBudget"])
    XCTAssertEqual((openedSite["attachments"] as? [[String: Any]])?.first?["id"] as? String, attID)

    // Validation and clearing paths in applyWritingMetadata.
    siteDraft = try XCTUnwrap(store.draft(for: siteUUID))
    try BrowserWorkbenchSession.applyWritingMetadata(
      ["coverAttachmentID": ""], to: &siteDraft, profile: store.activeProfile)
    XCTAssertNil(siteDraft.coverAttachmentID)
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchSession.applyWritingMetadata(
        ["date": "not-a-date"], to: &siteDraft, profile: store.activeProfile)
    }
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchSession.applyWritingMetadata(
        ["authors": 123], to: &siteDraft, profile: store.activeProfile)
    }
    expectSyncFailureStatus(400) {
      try BrowserWorkbenchSession.applyWritingMetadata(
        ["coverAttachmentID": UUID().uuidString], to: &siteDraft, profile: store.activeProfile)
    }
  }

  func testMediaSVGValidatorPreviewAndImportAndReadingFeedTitle() async throws {
    // SVG validator checks.
    let safeSVG = Data(
      "<svg xmlns=\"http://www.w3.org/2000/svg\"><use href=\"#shape\"/><rect id=\"shape\" width=\"4\" height=\"4\"/></svg>"
        .utf8)
    XCTAssertTrue(BrowserWorkbenchSVGValidator.isSafeStaticSVG(safeSVG))
    XCTAssertEqual(try BrowserWorkbenchSVGValidator.validateStaticSVG(safeSVG), safeSVG)
    let safeGradientAndXLinkSVG = Data(
      """
      <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
        <defs><linearGradient id="grad1"><stop offset="0%"/></linearGradient></defs>
        <rect id="box" width="4" height="4" fill="url(#grad1)"/>
        <use xlink:href="#box"/>
      </svg>
      """.utf8)
    XCTAssertTrue(BrowserWorkbenchSVGValidator.isSafeStaticSVG(safeGradientAndXLinkSVG))

    let deepNested =
      "<svg>" + String(repeating: "<g>", count: 65) + String(repeating: "</g>", count: 65)
      + "</svg>"
    let unsafeSamples = [
      "<svg><script>alert(1)</script></svg>",
      "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:script>alert(1)</s:script></svg>",
      "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:foreignObject><div/></s:foreignObject></svg>",
      "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:use href=\"https://evil.example/a.svg#x\"/></svg>",
      "<svg><foreignObject><div>hi</div></foreignObject></svg>",
      "<svg><iframe src=\"https://x\"></iframe></svg>",
      "<svg onload=\"alert(1)\"></svg>",
      "<svg><a href=\"javascript:alert(1)\">x</a></svg>",
      "<svg><a href=\"&#x6a;avascript:alert(1)\">x</a></svg>",
      "<svg><style>@import url(https://evil.example/a.css);</style></svg>",
      "<svg><image href=\"https://evil.example/track.png\"/></svg>",
      "<svg><image href=\"data:image/svg+xml;base64,PHN2Zz4=\"/></svg>",
      "<svg><use href=\"https://evil.example/a.svg#x\"/></svg>",
      "<svg><rect style=\"fill:red\"/></svg>",
      "<svg><rect fill=\"url(https://evil.example/g#1)\"/></svg>",
      "<svg><rect data-x=\"javascript:alert(1)\"/></svg>",
      "<!DOCTYPE svg><svg></svg>",
      "<!ENTITY x \"y\"><svg></svg>",
      "<?xml-stylesheet type=\"text/xsl\" href=\"evil.xsl\"?><svg></svg>",
      "<?custom target=\"x\"?><svg></svg>",
      "<g xmlns=\"http://www.w3.org/2000/svg\"></g>",
      "<svg xmlns=\"http://evil.example/ns\"></svg>",
      "<svg><rect></svg>",
      "<svg>\u{0001}</svg>",
      deepNested,
      "<svg>" + String(repeating: "<use href=\"#a\"/>", count: 33) + "</svg>",
      "plain text not svg",
    ]
    for sample in unsafeSamples {
      let data = Data(sample.utf8)
      XCTAssertFalse(
        BrowserWorkbenchSVGValidator.isSafeStaticSVG(data), "Unsafe sample passed: \(sample)")
      expectSyncFailureStatus(400) {
        try BrowserWorkbenchSVGValidator.validateStaticSVG(data)
      }
    }

    // Media list/preview/import with temp repository.
    let fixture = TestWorkbenchFixture()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let imagesDir = root.appendingPathComponent("static/images", isDirectory: true)
    try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
    defer { removeTemporaryItem(root) }

    try safeSVG.write(to: imagesDir.appendingPathComponent("safe.svg"))
    try Data("<svg><script>x()</script></svg>".utf8)
      .write(to: imagesDir.appendingPathComponent("unsafe.svg"))

    fixture.store.updateActiveProfile {
      $0.localRepositoryRootPath = root.path
      $0.assetRoot = "static"
    }
    let session = fixture.store.makeBrowserWorkbenchSession()
    let list = try await session.handle(path: "/api/media/list", payload: [:])
    let scope = try XCTUnwrap(list["scope"] as? String)
    let listed = try XCTUnwrap(list["images"] as? [[String: Any]])
    let safeItem = try XCTUnwrap(listed.first { ($0["name"] as? String) == "safe.svg" })
    let unsafeItem = try XCTUnwrap(listed.first { ($0["name"] as? String) == "unsafe.svg" })
    XCTAssertEqual(safeItem["previewable"] as? Bool, true)
    XCTAssertEqual(unsafeItem["previewable"] as? Bool, false)

    let safePreview = try await session.handle(
      path: "/api/media/preview", payload: ["path": "static/images/safe.svg", "scope": scope])
    XCTAssertEqual(safePreview["mimeType"] as? String, "image/svg+xml")
    let decodedPreview = Data(base64Encoded: try XCTUnwrap(safePreview["image"] as? String))
    XCTAssertEqual(decodedPreview, safeSVG)

    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/media/preview", payload: ["path": "static/images/unsafe.svg", "scope": scope])
    }

    // Media import: SVG with allowSVG, collision autoRename, and HEIC import.
    let svgB64 = safeSVG.base64EncodedString()
    let importedSVG = try await session.handle(
      path: "/api/media/import",
      payload: [
        "directory": "static/images", "name": "icon.svg", "data": svgB64,
        "allowSVG": true, "scope": scope,
      ]
    )
    XCTAssertEqual(importedSVG["name"] as? String, "icon.svg")

    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/media/import",
        payload: [
          "directory": "static/images", "name": "icon.svg", "data": svgB64,
          "allowSVG": true, "autoRename": false, "scope": scope,
        ]
      )
    }
    let renamedSVG = try await session.handle(
      path: "/api/media/import",
      payload: [
        "directory": "static/images", "name": "icon.svg", "data": svgB64,
        "allowSVG": true, "autoRename": true, "scope": scope,
      ]
    )
    XCTAssertEqual(renamedSVG["name"] as? String, "icon-2.svg")

    let heicB64 = try makeRasterImageData(type: .heic).base64EncodedString()
    let importedHEIC = try await session.handle(
      path: "/api/media/import",
      payload: ["directory": "static/images", "name": "shot.heic", "data": heicB64, "scope": scope]
    )
    XCTAssertEqual(importedHEIC["name"] as? String, "shot.jpg")

    // Reading open returns feedTitle.
    let rssSuite = "BrowserEnhancementsRSS." + UUID().uuidString
    let rssDefaults = try XCTUnwrap(UserDefaults(suiteName: rssSuite))
    defer { rssDefaults.removePersistentDomain(forName: rssSuite) }
    let feed = RSSFeed(
      title: "Field Dispatch",
      url: try XCTUnwrap(URL(string: "https://example.invalid/feed"))
    )
    let article = RSSArticle(
      id: "dispatch-1",
      feedID: feed.id,
      title: "Morning Birding",
      contentHTML: "<p>Spotted a kingfisher.</p>"
    )
    let rssFile = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: [feed], articles: [article])).write(to: rssFile)
    let rssStore = RSSReaderStore(fileURL: rssFile, userDefaults: rssDefaults)
    let readingSession = fixture.store.makeBrowserWorkbenchSession(rssStore: rssStore)
    let openedReading = try await readingSession.handle(
      path: "/api/reading/open", payload: ["id": article.id])
    XCTAssertEqual(openedReading["feedTitle"] as? String, "Field Dispatch")
  }
}

extension BrowserWorkbenchEnhancementsTests {
  func testWritingHandoffSurvivesPairingAndInvalidatesOnLiveChanges() async throws {
    let fixture = TestWorkbenchFixture()
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = fixture.store
    let id = store.createDraftWithoutChangingSelection()
    let session = store.makeBrowserWorkbenchSession(collectionDefaults: defaults)
    let doc = try await session.handle(path: "/api/open", payload: ["id": id.uuidString])
    let version = try XCTUnwrap(doc["version"] as? String)
    let profile = BrowserWorkbenchDeviceProfile(credentialID: "1234abcd-private", name: "iPad")
    let body = "第一章\n🍎正文"
    let saved = try await session.handle(
      path: "/api/save",
      payload: [
        "id": id.uuidString, "version": version, "body": body, "caret": 6,
        "deviceName": "unverified",
      ],
      publicationOwner: nil, savingDevice: profile)
    let restored = store.makeBrowserWorkbenchSession(collectionDefaults: defaults)
    let list = try await restored.handle(path: "/api/list", payload: [:])
    let hint = try XCTUnwrap(list["handoff"] as? [String: Any])
    XCTAssertEqual(hint["id"] as? String, id.uuidString)
    XCTAssertEqual(hint["caret"] as? Int, 6)
    XCTAssertEqual(hint["version"] as? String, saved["version"] as? String)
    XCTAssertEqual(hint["deviceName"] as? String, "iPad")
    XCTAssertEqual(hint["deviceID"] as? String, "1234ABCD")
    XCTAssertNil(hint["body"])
    XCTAssertNil(hint["title"])
    XCTAssertTrue(try XCTUnwrap(restored.writingHandoff()).fromBrowser)

    let buffer = store.draftBodyEditorBuffer(for: id)
    _ = store.stageDraftBody(
      "newer editing", for: id, baseRevision: buffer.revision,
      replacingBaseBody: buffer.bodyMarkdown, preserveRejectedBody: true)
    let stale = try await restored.handle(path: "/api/list", payload: [:])
    XCTAssertNil(stale["handoff"])
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/save",
        payload: ["id": id.uuidString, "version": version, "body": body, "caret": 0])
    }
    XCTAssertNil(session.writingHandoff())
  }

  func testWritingHandoffChecksVisibilityAndEditorOffsets() async throws {
    let fixture = TestWorkbenchFixture()
    let suite = UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = fixture.store
    store.createGeneralDraft()
    var draft = try XCTUnwrap(store.drafts.first(where: \.isGeneralDraft))
    draft.bodyMarkdown = "A\r\n🍎\r\n中文"
    XCTAssertTrue(store.updateDraftFromEditor(draft))
    let session = store.makeBrowserWorkbenchSession(collectionDefaults: defaults)
    for offset in [-1, 2, 4, 100] {
      session.recordNativeHandoff(draftID: draft.id, body: draft.bodyMarkdown, caret: offset)
      XCTAssertNil(session.writingHandoff())
    }
    session.recordNativeHandoff(draftID: draft.id, body: draft.bodyMarkdown, caret: 7)
    let hidden = try await session.handle(path: "/api/list", payload: [:])
    XCTAssertNil(hidden["handoff"])
    let shown = try await session.handle(path: "/api/list", payload: ["includeLocal": true])
    let hint = try XCTUnwrap(shown["handoff"] as? [String: Any])
    XCTAssertEqual(hint["caret"] as? Int, 5)
    let position = try XCTUnwrap(session.writingHandoff())
    XCTAssertFalse(position.fromBrowser)
    XCTAssertEqual(position.nativeCaret(in: draft.bodyMarkdown), 7)
    XCTAssertNil(position.nativeCaret(in: "x"))
    let original = store.activeProfileID
    let other = store.createProfile(named: "Another")
    store.selectProfile(other.id)
    XCTAssertNil(session.writingHandoff())
    XCTAssertNil(store.makeBrowserWorkbenchSession(collectionDefaults: defaults).writingHandoff())
    store.selectProfile(original)
    var privateDraft = try XCTUnwrap(store.draft(for: draft.id))
    privateDraft.visibility = .private
    XCTAssertTrue(store.updateDraftFromEditor(privateDraft))
    session.recordNativeHandoff(draftID: draft.id, body: draft.bodyMarkdown, caret: 0)
    XCTAssertNil(session.writingHandoff())
  }
}

extension BrowserWorkbenchEnhancementsTests {
  func testEditorialPreflightUsesLiveRangesEvenForRepeatedTextAndLeavesDraftIntact() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()
    let doc = try await session.handle(path: "/api/create", payload: ["title": "Editorial"])
    let id = try XCTUnwrap(doc["id"] as? String)
    let paragraph = "这是一段足够长且不应被报告回显的重复正文。"
    let head = "🍎 `TODO: code`\n\n"
    let prefix = head + "TODO: verify\n\n" + paragraph + "\n\n"
    let preview = try await session.handle(
      path: "/api/publish/preflight", payload: ["id": id, "body": prefix + paragraph])
    let rows = try XCTUnwrap(preview["issues"] as? [[String: Any]])
    let ranges = rows.compactMap { $0["range"] as? [String: Int] }
    XCTAssertTrue(ranges.contains(["location": head.utf16.count, "length": 4]))
    XCTAssertTrue(
      ranges.contains(["location": prefix.utf16.count, "length": paragraph.utf16.count]))
    XCTAssertFalse(rows.contains { ($0["message"] as? String)?.contains(paragraph) == true })
    let saved = try await session.handle(path: "/api/open", payload: ["id": id])
    XCTAssertEqual(saved["version"] as? String, doc["version"] as? String)
  }
}
