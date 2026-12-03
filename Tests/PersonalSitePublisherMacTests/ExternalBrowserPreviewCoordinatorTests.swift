import Foundation
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingPreviewCore
import WebKit
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

private actor ExternalBrowserPreviewProbeGate {
  private var didStart = false
  private var isReleased = false

  func probe(_ request: URLRequest) async throws -> LocalSitePreviewPageProbeResult {
    didStart = true
    while !isReleased {
      try await Task.sleep(for: .milliseconds(10))
    }
    return LocalSitePreviewPageProbeResult(
      statusCode: 200,
      responseURL: request.url
    )
  }

  func waitUntilStarted(timeout: Duration = .seconds(2)) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !didStart {
      try Task.checkCancellation()
      guard clock.now < deadline else {
        throw ExternalBrowserPreviewProbeGateError.timedOutWaitingForProbe
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  func release() {
    isReleased = true
  }
}

private enum ExternalBrowserPreviewProbeGateError: Error {
  case timedOutWaitingForProbe
}

@MainActor
final class ExternalBrowserPreviewCoordinatorTests: XCTestCase {
  func testStopDuringReadinessPreventsOpenAndFreshRetryOpensExactlyOnce() async throws {
    let rootURL = try temporaryDirectoryURL(prefix: "ExternalBrowserPreviewCoordinator")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let siteURL = rootURL.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: siteURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: siteURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )

    let processService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: rootURL.appendingPathComponent("preview-trust.json")
      ),
      isPortAvailable: { _ in true }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: rootURL.appendingPathComponent("workbench.json")
      ),
      localSitePreviewProcessService: processService, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    defer { store.stopLocalSitePreviewImmediately() }
    store.updateActiveProfile { profile in
      profile.siteKind = .zola
      profile.localRepositoryRootPath = siteURL.path
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    var draft = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Coordinator Preview",
      slug: "coordinator-preview",
      bodyMarkdown: "preview body"
    )
    draft.repositoryPath = "content/posts/coordinator-preview.md"
    store.setDrafts([draft])
    store.selectDraft(draft.id)

    let plan = try makeControlledPreviewPlan(
      profileID: store.activeProfileID,
      rootPath: siteURL.path
    )
    try authorizeAndStart(plan: plan, store: store, processService: processService)

    let gate = ExternalBrowserPreviewProbeGate()
    let readinessService = LocalSitePreviewPageReadinessService { request in
      try await gate.probe(request)
    }
    var openedURLs: [URL] = []
    let coordinator = ExternalBrowserPreviewCoordinator(
      store: store,
      readinessService: readinessService,
      urlOpener: { url, _, _ in
        openedURLs.append(url)
        return true
      }
    )

    coordinator.openCurrentArticle(for: draft.id)
    try await gate.waitUntilStarted()
    store.stopLocalSitePreview()
    await gate.release()
    await waitUntilIdle(coordinator)

    XCTAssertTrue(openedURLs.isEmpty)
    XCTAssertNotNil(coordinator.errorMessage)

    store.stopLocalSitePreviewImmediately()
    try authorizeAndStart(plan: plan, store: store, processService: processService)
    coordinator.dismissError()
    coordinator.openCurrentArticle(for: draft.id)
    await waitUntilIdle(coordinator)

    XCTAssertEqual(openedURLs.count, 1)
    XCTAssertEqual(openedURLs.first?.host, "127.0.0.1")
  }

  func testSwitchingFromDraftAToDraftBNeverOpensDraftA() async throws {
    let rootURL = try temporaryDirectoryURL(prefix: "ExternalBrowserPreviewDraftSwitch")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let siteURL = rootURL.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: siteURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: siteURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    let processService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: rootURL.appendingPathComponent("preview-trust.json")
      ),
      isPortAvailable: { _ in true }
    )
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      localSitePreviewProcessService: processService, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    defer { store.stopLocalSitePreviewImmediately() }
    store.updateActiveProfile { profile in
      profile.siteKind = .zola
      profile.localRepositoryRootPath = siteURL.path
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    var draftA = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Draft A",
      slug: "draft-a",
      bodyMarkdown: "A"
    )
    draftA.repositoryPath = "content/posts/draft-a.md"
    var draftB = ArticleDraft(
      siteProfileID: store.activeProfileID,
      title: "Draft B",
      slug: "draft-b",
      bodyMarkdown: "B"
    )
    draftB.repositoryPath = "content/posts/draft-b.md"
    store.setDrafts([draftA, draftB])
    store.selectDraft(draftA.id)

    let plan = try makeControlledPreviewPlan(
      profileID: store.activeProfileID,
      rootPath: siteURL.path
    )
    try authorizeAndStart(plan: plan, store: store, processService: processService)
    let gate = ExternalBrowserPreviewProbeGate()
    let readinessService = LocalSitePreviewPageReadinessService { request in
      try await gate.probe(request)
    }
    var openedURLs: [URL] = []
    let coordinator = ExternalBrowserPreviewCoordinator(
      store: store,
      readinessService: readinessService,
      urlOpener: { url, _, _ in
        openedURLs.append(url)
        return true
      }
    )

    coordinator.openCurrentArticle(for: draftA.id)
    try await gate.waitUntilStarted()
    store.selectDraft(draftB.id)
    coordinator.cancelPendingOpen(ifDraftIsNoLongerCurrent: draftB.id)
    coordinator.openCurrentArticle(for: draftB.id)
    await gate.release()
    await waitUntilIdle(coordinator)

    XCTAssertEqual(openedURLs.count, 1)
    XCTAssertTrue(openedURLs[0].path.contains("draft-b"))
    XCTAssertFalse(openedURLs[0].path.contains("draft-a"))
  }

  func testSitePagePreviewUsesItsEncodedRouteWithoutSelectingAnArticle() async throws {
    let root = try temporaryDirectoryURL(prefix: "SitePageRoute")
    defer { try? FileManager.default.removeItem(at: root) }
    let content = root.appendingPathComponent("content", isDirectory: true)
    try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
    for directory in ["engine", "scripts"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
    }
    for file in ["package.json", "engine/dev.mjs", "build.sh"] {
      try "fixture".write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }
    try "Sample".write(
      to: content.appendingPathComponent("中文 #.md"), atomically: true, encoding: .utf8)
    let page = try XCTUnwrap(JinfangSitePageService().discover(in: root).first)
    let process = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: root.appendingPathComponent("trust.json")),
      isPortAvailable: { _ in true })
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      localSitePreviewProcessService: process, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    defer { store.stopLocalSitePreviewImmediately() }
    store.updateActiveProfile {
      $0.siteKind = .jinfang
      $0.localRepositoryRootPath = root.path
    }
    store.setDrafts([])
    let plan = try makeControlledPreviewPlan(
      profileID: store.activeProfileID, rootPath: root.path, siteKind: .jinfang)
    try authorizeAndStart(plan: plan, store: store, processService: process)
    let gate = ExternalBrowserPreviewProbeGate()
    var opened: [URL] = []
    let coordinator = ExternalBrowserPreviewCoordinator(
      store: store,
      readinessService: LocalSitePreviewPageReadinessService { try await gate.probe($0) },
      urlOpener: { url, _, _ in
        opened.append(url)
        return true
      })
    coordinator.openSitePage(page, profileID: UUID(), root: root)
    XCTAssertNotNil(coordinator.errorMessage)
    XCTAssertTrue(opened.isEmpty)
    coordinator.openSitePage(page, profileID: store.activeProfileID, root: root)
    try await gate.waitUntilStarted()
    await gate.release()
    await waitUntilIdle(coordinator)
    let url = try XCTUnwrap(opened.first)
    XCTAssertEqual(opened.count, 1)
    XCTAssertEqual(
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath, page.route)
    XCTAssertNil(url.fragment)
  }

  private func makeControlledPreviewPlan(
    profileID: UUID,
    rootPath: String, siteKind: SiteKind = .zola
  ) throws -> LocalSitePreviewPlan {
    let arguments = ["30"]
    let executablePath = "/bin/sleep"
    let command = "sleep 30"
    let identity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootPath,
      siteKind: siteKind,
      executablePath: executablePath,
      arguments: arguments,
      command: command
    )
    return LocalSitePreviewPlan(
      siteKind: siteKind,
      rootPath: identity.canonicalRootPath,
      executablePath: executablePath,
      arguments: arguments,
      command: command,
      previewURL: try XCTUnwrap(URL(string: "http://127.0.0.1:1111")),
      notes: [],
      executionIdentity: identity
    )
  }

  private func authorizeAndStart(
    plan: LocalSitePreviewPlan,
    store: WorkbenchStore,
    processService: LocalSitePreviewProcessService
  ) throws {
    if let request = try processService.authorizationRequest(for: plan) {
      try processService.authorize(plan: plan, matching: request)
    }
    store.publishingStore.localSitePreviewPlan = plan
    guard case .started = store.publishingStore.startLocalSitePreview() else {
      return XCTFail("Expected controlled preview process to start")
    }
    XCTAssertTrue(store.localSitePreviewRuntimeStatus.isRunning)
  }

  private func waitUntilIdle(
    _ coordinator: ExternalBrowserPreviewCoordinator
  ) async {
    for _ in 0..<200 where coordinator.isBusy {
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertFalse(coordinator.isBusy, "Coordinator did not finish in time")
  }

  private func temporaryDirectoryURL(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "\(prefix)-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

@MainActor
final class BrowserWorkbenchDraftsTests: XCTestCase {
  func testBrowserGalleryKeepsUnsavedEditsAcrossNavigationAndMacConflict() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let assets = root.appendingPathComponent("static")
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMoaJgAAALkAYHgYVwLAAAAAElFTkSuQmCC"
      ))
    for name in ["one.png", "two.png"] { try png.write(to: assets.appendingPathComponent(name)) }
    var profile = SiteProfile(name: "Gallery fixture")
    profile.localRepositoryRootPath = root.path
    profile.contentRoot = "content"
    profile.assetRoot = "static"
    let body = "![One](/one.png)\n\n![Two](/two.png)\n"
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Gallery one", bodyMarkdown: body)
    let other = ArticleDraft(siteProfileID: profile.id, title: "Gallery two", bodyMarkdown: body)
    let store = try fixture([draft, other], profile: profile, at: root)
    let session = store.makeBrowserWorkbenchSession()
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { try await session.handle(path: $0, payload: $1) }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 1250, height: 850), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    func wait(_ condition: String) async throws {
      try await page.waitForWorkbench("Boolean(" + condition + ")")
    }
    let helpers = #"""
      const q = selector => document.querySelector(selector);
      const button = (text, scope = document) => [...scope.querySelectorAll('button')].find(element => element.textContent === text);
      const choose = (field, value) => { field.value = value; field.dispatchEvent(new Event('change')); };
      const caption = () => q('[data-gallery] fieldset input');
      const setCaption = value => { caption().value = value; caption().dispatchEvent(new Event('input')); };
      """#
    try await wait("!!document.querySelector('#drafts button')")
    try await act(helpers + "q('#images-nav').click()")
    try await wait("q('[data-media=grid] button') && !q('.area-content').inert")
    try await act("q('[data-media=grid] button').click()")
    try await wait(
      "q('[data-media=detail] select')?.options.length === 3 && !q('.area-content').inert")
    try await act("choose(q('[data-media=detail] select'), '\(draft.id.uuidString)')")
    try await wait("!button('整理文章图集').disabled && !q('.area-content').inert")
    try await act("button('整理文章图集').click()")
    try await wait("caption() && !q('.area-content').inert")
    try await act(
      "setCaption('browser unsaved caption'); choose(q('[data-media=detail] select'), '\(other.id.uuidString)')"
    )
    try await wait("q('dialog[open]')?.getAttribute('aria-label') === '图集修改尚未保存'")
    try await act("button('继续编辑', q('dialog[open]')).click()")
    try await wait(
      "!q('dialog[open]') && !q('.area-content').inert && caption()?.value === 'browser unsaved caption'"
    )
    try await wait("q('[data-media=detail] select').value === '\(draft.id.uuidString)'")
    try await act("q('#library-nav').click()")
    try await wait("q('dialog[open]')?.getAttribute('aria-label') === '图集修改尚未保存'")
    try await act("button('继续编辑', q('dialog[open]')).click()")
    try await wait("!q('dialog[open]') && caption()?.value === 'browser unsaved caption'")
    XCTAssertEqual(
      store.stageDraftBody(body + "Mac change", for: draft.id, baseRevision: 0)?.wasAccepted, true)
    try await act("q('[data-action=refresh]').click()")
    try await wait("q('dialog[open]')?.getAttribute('aria-label') === '图集修改尚未保存'")
    try await act("button('保存并离开', q('dialog[open]')).click()")
    try await wait(
      "!q('dialog[open]') && !q('.area-content').inert && caption()?.value === 'browser unsaved caption' && button('保存图集').disabled"
    )
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, body + "Mac change")
    try await act("q('#writing-nav').click()")
    try await wait("q('dialog[open]')?.getAttribute('aria-label') === '图集修改尚未保存'")
    try await act("button('放弃修改', q('dialog[open]')).click()")
    try await wait("document.body.dataset.area === 'writing' && !q('[data-gallery]')")
  }

  @MainActor
  struct ParityFixture {
    let store: WorkbenchStore
    let reader: RSSReaderStore
    let session: BrowserWorkbenchSession
    let profile: SiteProfile
    let first: ArticleDraft
    let second: ArticleDraft
  }

  func parityFixture(at root: URL, defaults: UserDefaults, extended: Bool = false) async throws
    -> ParityFixture
  {
    let files = FileManager.default
    let repo = root.appendingPathComponent("site")
    for folder in ["content", "static"] {
      try files.createDirectory(
        at: repo.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    let path = "content/field.md"
    let target = repo.appendingPathComponent(path)
    try Data("Working tree text".utf8).write(to: target)
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMoaJgAAALkAYHgYVwLAAAAAElFTkSuQmCC"
      ))
    try png.write(to: repo.appendingPathComponent("static/field.png"))
    if extended { try png.write(to: repo.appendingPathComponent("static/shore.png")) }
    // Generate actual unmerged index stages in this test's empty repository.
    _ = try git(["init", "--quiet"], at: repo)
    var records = ""
    for (index, text) in ["Common baseline", "Local branch text", "Incoming branch text"]
      .enumerated()
    {
      let side = extended ? "---\ntitle: \(text)\n---\n\n\(text)\n" : text
      let hash = try git(["hash-object", "-w", "--stdin"], at: repo, input: side)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      records += "100644 \(hash) \(index + 1)\t\(path)\n"
    }
    _ = try git(["update-index", "--index-info"], at: repo, input: records)
    var profile = SiteProfile(name: "iPad 工作台测试")
    profile.localRepositoryRootPath = repo.path
    profile.contentRoot = "content"
    profile.assetRoot = "static"
    profile.markdownPathPattern = "content/{slug}.md"
    var first = ArticleDraft(siteProfileID: profile.id, title: "河岸手记", bodyMarkdown: "River notes")
    first.slug = "field"
    first.repositoryPath = path
    first.articleDateIsTrusted = true
    first.writingActivity = [
      .init(
        dayKey: WritingCalendarDate.dayKey(for: first.date, timeZone: .current), netWritingUnits: 3,
        bodySaveCount: 1, addedWritingUnits: 4, removedWritingUnits: 1)
    ]
    var second = ArticleDraft(siteProfileID: profile.id, title: "海边手记", bodyMarkdown: "Sea notes")
    second.slug = "beach"
    if extended {
      // The unmerged field.md is reserved for the Git workflow. Writing uses a separate, correctly bound project file.
      first.repositoryPath = nil
      first.slug = "river"
      first.tags = ["TagNeedle"]
      first.summary = String(repeating: "a", count: 160) + " SummaryNeedle"
      second.bodyMarkdown =
        "# Sea\n\n![shore](/shore.png \"Sea image\")\n\n![river](/field.png \"Field image\")"
    }
    let store = try fixture([first, second], profile: profile, at: root)
    if extended {
      let written = await store.writeSiteDraftToProject(draftID: first.id)
      XCTAssertTrue(written)
    }
    let feed = RSSFeed(
      title: "Field Journal", url: try XCTUnwrap(URL(string: "https://example.invalid/field.xml")))
    let article = RSSArticle(
      id: "field-story", feedID: feed.id, title: "Reading at the river",
      link: extended ? URL(string: "https://example.invalid/original") : nil,
      contentHTML: "<p>The blue heron returns to the river every spring.</p>"
        + (extended ? "<p>Again the blue heron lands.</p>" : ""))
    let rssURL = root.appendingPathComponent("reader.json")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(RSSReaderSnapshot(feeds: [feed], articles: [article])).write(to: rssURL)
    let extractor = RSSArticleFullTextService(
      pageClient: .init(downloadOperation: { request, _, _ in
        guard let url = request.url, url.host == "example.invalid" else { throw URLError(.badURL) }
        let paragraphs = (1...12).map {
          "<p>Field observation \($0). At dawn, blue herons gather along the river and search the reeds for fish.</p>"
        }.joined()
        let html =
          "<html><body><article><h1>Reading at the river</h1>\(paragraphs)</article></body></html>"
        return (
          Data(html.utf8),
          try XCTUnwrap(
            HTTPURLResponse(
              url: url, statusCode: 200, httpVersion: nil,
              headerFields: ["Content-Type": "text/html"]))
        )
      }))
    let reader = RSSReaderStore(fileURL: rssURL, userDefaults: defaults, fullTextService: extractor)
    let session = store.makeBrowserWorkbenchSession(
      rssStore: reader, collectionDefaults: defaults,
      translateReading: BrowserWorkbenchController.translate, authorizeSiteAction: { _, _ in true })
    var guide = "Birds 🪶 rest near the river."
    if extended {
      guide +=
        "\n"
        + (1...2400).map { "Observation \($0): a migrating bird was recorded along the shore." }
        .joined(separator: "\n")
    }
    let preview = try await session.handle(
      path: "/api/library/import-preview",
      payload: [
        "name": "Field guide.txt",
        "data": Data(guide.utf8).base64EncodedString(),
      ])
    _ = try await session.handle(
      path: "/api/library/import-confirm", payload: ["ticket": try XCTUnwrap(preview["ticket"])])
    return .init(
      store: store, reader: reader, session: session, profile: profile, first: first, second: second
    )
  }

  func projectFixture(at root: URL, project: URL) throws -> WorkbenchStore {
    var profile = SiteProfile(name: "Five areas")
    profile.localRepositoryRootPath = project.path
    profile.contentRoot = "content"
    profile.assetRoot = "static"
    let article = ArticleDraft(
      siteProfileID: profile.id, title: "Mac article", bodyMarkdown: "Original")
    return try fixture([article], profile: profile, at: root)
  }

  func fixture(
    _ drafts: [ArticleDraft], profile: SiteProfile, at root: URL,
    additionalProfiles: [SiteProfile] = []
  ) throws
    -> WorkbenchStore
  {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let snapshot = WorkbenchSnapshot(
      profiles: [profile] + additionalProfiles, activeProfileID: profile.id, drafts: drafts,
      softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion, releaseRecords: [])
    return WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(.init(snapshot: snapshot)),
      knowledgeStartsAutomaticServices: false, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
  }

  func testWebAndNativeWritesCompareLiveVersionsAndPreserveSelection() async throws {
    let profile = SiteProfile(name: "Test")
    let target = ArticleDraft(siteProfileID: profile.id, title: "Original", bodyMarkdown: "Base")
    let other = ArticleDraft(siteProfileID: profile.id, title: "Other", bodyMarkdown: "Other text")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try fixture([target, other], profile: profile, at: root)
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertTrue(store.focusDraft(other.id, section: .writing))
    let api = store.makeBrowserWorkbenchSession()
    let id = target.id.uuidString
    var page = try await api.handle(path: "/api/open", payload: ["id": id])
    let firstVersion = try XCTUnwrap(page["version"] as? String)
    let staged = store.stageDraftBody("Unsaved Mac input", for: target.id, baseRevision: 0)
    XCTAssertEqual(staged?.wasAccepted, true)
    do {
      _ = try await api.handle(
        path: "/api/save", payload: ["id": id, "version": firstVersion, "body": "Stale web"])
      XCTFail("Stale write was accepted")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    page = try await api.handle(path: "/api/open", payload: ["id": id])
    XCTAssertEqual(page["body"] as? String, "Unsaved Mac input")
    let updated = try await api.handle(
      path: "/api/save",
      payload: [
        "id": id,
        "version": try XCTUnwrap(page["version"] as? String), "body": "# Saved from browser",
        "title": "Ready", "siteDraft": false,
      ])
    XCTAssertEqual(updated["body"] as? String, "# Saved from browser")
    XCTAssertEqual(store.draft(for: target.id)?.draft, false)
    XCTAssertEqual(store.selectedDraftID, other.id)
    let disk = try XCTUnwrap(
      WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")).load())
    XCTAssertEqual(disk.drafts.first { $0.id == target.id }?.bodyMarkdown, "# Saved from browser")
    XCTAssertEqual(disk.drafts.first { $0.id == other.id }?.bodyMarkdown, "Other text")
    let preview = try await api.handle(path: "/api/preview", payload: updated)
    XCTAssertTrue((preview["html"] as? String)?.contains("<h1>Saved from browser</h1>") == true)
  }

  func testRestartRejectsStaleBrowserVersionAndAcceptsPersistedVersion() async throws {
    let profile = SiteProfile(name: "Restart")
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Restart", date: Date(timeIntervalSince1970: 1_700_000_000),
      articleDateIsTrusted: true, bodyMarkdown: "Before Mac edit")
    let id = draft.id.uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("workbench.json")
    let originalVersion: String
    let savedVersion: String
    do {
      let store = try fixture([draft], profile: profile, at: root)
      let api = store.makeBrowserWorkbenchSession()
      let opened = try await api.handle(path: "/api/open", payload: ["id": id])
      originalVersion = try XCTUnwrap(opened["version"] as? String)
      let editor = store.draftBodyEditorBuffer(for: draft.id)
      let staged = store.stageDraftBody(
        "Saved on Mac", for: draft.id, baseRevision: editor.revision)
      XCTAssertEqual(staged?.wasAccepted, true)
      let saved = await store.saveDraft(draftID: draft.id)
      XCTAssertTrue(saved)
      let updated = try await api.handle(path: "/api/open", payload: ["id": id])
      savedVersion = try XCTUnwrap(updated["version"] as? String)
      XCTAssertNotEqual(originalVersion, savedVersion)
    }

    let restored = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: file),
      knowledgeStartsAutomaticServices: false, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    XCTAssertEqual(restored.activeProfileID, profile.id)
    XCTAssertEqual(restored.draft(for: draft.id)?.bodyMarkdown, "Saved on Mac")
    let api = restored.makeBrowserWorkbenchSession()
    do {
      _ = try await api.handle(
        path: "/api/save",
        payload: ["id": id, "version": originalVersion, "body": "Stale web edit"])
      XCTFail("A stale browser version overwrote the restored Mac edit")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
    let reopened = try await api.handle(path: "/api/open", payload: ["id": id])
    XCTAssertEqual(reopened["body"] as? String, "Saved on Mac")
    XCTAssertEqual(reopened["version"] as? String, savedVersion)
    let snapshot = try XCTUnwrap(WorkbenchPersistence(fileURL: file).load())
    XCTAssertEqual(snapshot.drafts.first { $0.id == draft.id }?.bodyMarkdown, "Saved on Mac")
    let continued = try await api.handle(
      path: "/api/save", payload: ["id": id, "version": savedVersion, "body": "After restart"])
    XCTAssertEqual(continued["body"] as? String, "After restart")
  }

  func testSwitchingSitesPreventsOldSessionFromReadingNewSite() async throws {
    let first = SiteProfile(name: "First")
    let second = SiteProfile(name: "Second")
    let oldDraft = ArticleDraft(siteProfileID: first.id, title: "First article")
    let newDraft = ArticleDraft(siteProfileID: second.id, title: "Second article")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try fixture(
      [oldDraft, newDraft], profile: first, at: root, additionalProfiles: [second])
    let oldSession = store.makeBrowserWorkbenchSession()
    let opened = try await oldSession.handle(
      path: "/api/open", payload: ["id": oldDraft.id.uuidString])
    XCTAssertEqual(opened["title"] as? String, oldDraft.title)

    store.selectProfile(second.id)
    XCTAssertEqual(store.activeProfileID, second.id)
    for path in ["/api/list", "/api/open"] {
      do {
        _ = try await oldSession.handle(path: path, payload: ["id": newDraft.id.uuidString])
        XCTFail("Previous site session could still read the new site")
      } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 401) }
    }
    let fresh = store.makeBrowserWorkbenchSession()
    let listing = try await fresh.handle(path: "/api/list", payload: [:])
    XCTAssertEqual(listing["siteName"] as? String, second.name)
    XCTAssertEqual(
      (listing["drafts"] as? [[String: Any]])?.compactMap { $0["id"] as? String },
      [newDraft.id.uuidString])
  }

  func testKnownIDsDoNotBypassPrivacyOrSiteScope() async throws {
    let profile = SiteProfile(name: "Test")
    var formerlyPrivate = ArticleDraft(
      siteProfileID: profile.id, title: "Private history", visibility: .private)
    let privatePath = ArticleDraft(
      siteProfileID: profile.id, title: "Private project path",
      repositoryPath: "private/notes/test.md")
    let otherSite = ArticleDraft(siteProfileID: UUID(), title: "Other site")
    let general = ArticleDraft.emptyGeneralDraft(editingProfile: profile)
    var visible = ArticleDraft(siteProfileID: profile.id, title: "Visible")
    visible.summary = "Visible article summary"
    visible.tags = ["Writing"]
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try fixture(
      [formerlyPrivate, privatePath, otherSite, general, visible], profile: profile, at: root)
    defer { try? FileManager.default.removeItem(at: root) }
    formerlyPrivate.visibility = .public
    store.updateDraft(formerlyPrivate)
    let api = store.makeBrowserWorkbenchSession()
    let listing = try await api.handle(path: "/api/list", payload: [:])
    let rows = try XCTUnwrap(listing["drafts"] as? [[String: Any]])
    XCTAssertEqual(rows.compactMap { $0["title"] as? String }, ["Visible"])
    XCTAssertEqual(rows.first?["summary"] as? String, visible.summary)
    XCTAssertEqual(rows.first?["siteDraft"] as? Bool, visible.draft)
    let document = try await api.handle(path: "/api/open", payload: ["id": visible.id.uuidString])
    XCTAssertEqual(document["tags"] as? [String], visible.tags)
    XCTAssertEqual(document["summary"] as? String, visible.summary)
    XCTAssertNotNil(document["updatedAt"] as? String)
    for id in [formerlyPrivate.id, privatePath.id, otherSite.id, general.id] {
      do {
        _ = try await api.handle(path: "/api/open", payload: ["id": id.uuidString])
        XCTFail("Inaccessible ID opened")
      } catch let e as BrowserWorkbenchFailure { XCTAssertEqual(e.status, 404) }
    }
  }

  func testImageImportChecksTypeAndAttachesToCorrectDraft() async throws {
    let profile = SiteProfile(name: "Test")
    let draft = ArticleDraft(siteProfileID: profile.id, title: "Image", slug: "test")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try fixture([draft], profile: profile, at: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let api = store.makeBrowserWorkbenchSession()
    let opened = try await api.handle(
      path: "/api/open", payload: ["id": draft.id.uuidString])
    var payload = opened
    payload["name"] = "photo.png"
    payload["data"] = Data("ordinary text".utf8).base64EncodedString()
    do {
      _ = try await api.handle(path: "/api/image", payload: payload)
      XCTFail("Mislabeled image accepted")
    } catch let e as BrowserWorkbenchFailure { XCTAssertEqual(e.status, 400) }
    payload["data"] =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4x8j0HwAFAwIBZoWSIgAAAABJRU5ErkJggg=="
    let imported = try await api.handle(path: "/api/image", payload: payload)
    XCTAssertEqual(store.draft(for: draft.id)?.attachments.count, 1)
    XCTAssertTrue((imported["body"] as? String)?.contains("![photo](") == true)
    XCTAssertFalse((imported["body"] as? String)?.contains(root.path) == true)
    XCTAssertNotEqual(imported["version"] as? String, opened["version"] as? String)
    let attachment = try XCTUnwrap(store.draft(for: draft.id)?.attachments.first)
    var request: [String: Any] = [
      "id": draft.id.uuidString, "version": try XCTUnwrap(imported["version"]),
      "attachmentID": attachment.id.uuidString,
    ]
    let preview = try await api.handle(path: "/api/attachment-preview", payload: request)
    XCTAssertEqual(preview["mimeType"] as? String, "image/jpeg")
    XCTAssertFalse(try XCTUnwrap(preview["image"] as? String).isEmpty)
    request["attachmentID"] = UUID().uuidString
    do {
      _ = try await api.handle(path: "/api/attachment-preview", payload: request)
      XCTFail("Unknown attachment returned a preview")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 404) }

    var export = imported
    export["body"] = "Unsaved paragraph"
    export["summary"] = "Unsaved summary"
    export["categories"] = ["Journal"]
    export["tags"] = ["Fieldwork"]
    export["date"] = "2025-03-08T12:00:00Z"
    let result = try await api.handle(path: "/api/export-markdown", payload: export)
    let markdown = try XCTUnwrap(result["markdown"] as? String)
    for field in ["Unsaved paragraph", "Unsaved summary", "Journal"] {
      XCTAssertTrue(markdown.contains(field))
    }
    XCTAssertEqual(result["filename"] as? String, "test.md")
    XCTAssertEqual(store.draft(for: draft.id)?.summary, draft.summary)
    var target = profile
    target.localRepositoryRootPath = root.path
    target.contentRoot = "content"
    target.markdownPathPattern = "content/posts/{slug}.md"
    let importedFile = LocalContentImportService().importDraft(
      document: markdown, repositoryPath: "content/posts/test.md", profile: target)
    let roundTrip = try XCTUnwrap(importedFile.importedDrafts.first)
    XCTAssertEqual(roundTrip.title, draft.title)
    XCTAssertEqual(roundTrip.summary, "Unsaved summary")
    XCTAssertEqual(roundTrip.categories, ["Journal"])
    XCTAssertEqual(roundTrip.tags, ["Fieldwork"])
    XCTAssertEqual(roundTrip.bodyMarkdown.trimmingCharacters(in: .newlines), "Unsaved paragraph")
    XCTAssertTrue(roundTrip.date.ISO8601Format().hasPrefix("2025-03-08"))
  }

  func testCreatingDraftPersistsWithoutStealingMacSelection() async throws {
    let profile = SiteProfile(name: "Test")
    let native = ArticleDraft(siteProfileID: profile.id, title: "Keep editing")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try fixture([native], profile: profile, at: root)
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertTrue(store.focusDraft(native.id, section: .writing))
    let api = store.makeBrowserWorkbenchSession()
    let created = try await api.handle(
      path: "/api/create", payload: ["title": "Browser draft"])
    XCTAssertEqual(created["title"] as? String, "Browser draft")
    XCTAssertEqual(created["siteDraft"] as? Bool, true)
    XCTAssertEqual(store.selectedDraftID, native.id)
    do {
      _ = try await api.handle(path: "/api/publish/prepare", payload: created)
      XCTFail("Site draft entered publication")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
  }
}

extension BrowserWorkbenchDraftsTests {
  func testPublishUsesFrozenArticleOnceWhileMacIsEditingAnotherArticle() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let checkout = root.appendingPathComponent("checkout")
    let bare = root.appendingPathComponent("owner/site.git")
    let file = checkout.appendingPathComponent("content/posts/article.md")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: bare.deletingLastPathComponent(), withIntermediateDirectories: true)
    let profile = SiteProfile(
      name: "Synthetic", repositoryBaseURL: bare.absoluteString,
      localRepositoryRootPath: checkout.path, repoOwner: "owner", repoName: "site",
      markdownPathPattern: "content/posts/{slug}.md")
    var target = ArticleDraft(
      siteProfileID: profile.id, title: "Test article", articleDateIsTrusted: true,
      slug: "article", tags: ["test"], categories: ["test"], authors: ["Test"], draft: false,
      summary: "Original site entry for the synthetic local publishing fixture.",
      bodyMarkdown: "Original article.")
    let original = FrontMatterRenderer().renderDocument(draft: target, profile: profile)
    try original.write(to: file, atomically: true, encoding: .utf8)
    target.recordProjectFile(
      profile: profile, repositoryPath: "content/posts/article.md",
      renderedContentDigest: ArticleDraft.repositoryDocumentDigest(original))
    try git(["init", "--bare", "-b", "main", bare.path], at: root)
    try git(["init", "-b", "main"], at: checkout)
    try git(["config", "user.name", "Local Test"], at: checkout)
    try git(["config", "user.email", "fixture@example.invalid"], at: checkout)
    try git(["add", "--", "content/posts/article.md"], at: checkout)
    try git(["commit", "-m", "Initial fixture"], at: checkout)
    try git(["remote", "add", "origin", bare.absoluteString], at: checkout)
    try git(["push", "-u", "origin", "main"], at: checkout)
    try "unrelated".write(
      to: checkout.appendingPathComponent("unrelated.css"), atomically: true, encoding: .utf8)
    let other = ArticleDraft(
      siteProfileID: profile.id, title: "Another Mac article", slug: "another")
    let store = try fixture(
      [target, other], profile: profile, at: root.appendingPathComponent("userdata"))
    XCTAssertTrue(store.focusDraft(other.id, section: .writing))
    let api = store.makeBrowserWorkbenchSession()
    var page = try await api.handle(
      path: "/api/open", payload: ["id": target.id.uuidString])
    page["body"] = String(repeating: "Updated article content for local publication. ", count: 12)
    page = try await api.handle(path: "/api/save", payload: page)
    let plan: [String: Any]
    do {
      plan = try await api.handle(path: "/api/publish/prepare", payload: page)
    } catch {
      XCTFail("Expected clean local plan. Result: \(store.publishActionMessage ?? "(none)")")
      throw error
    }
    XCTAssertEqual(plan["files"] as? [String], ["content/posts/article.md"])
    page["plan"] = try XCTUnwrap(plan["plan"] as? String)
    if let warnings = plan["warnings"] as? [String], !warnings.isEmpty {
      do {
        _ = try await api.handle(path: "/api/publish/confirm", payload: page)
        XCTFail("Native warning acknowledgement was bypassed")
      } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 400) }
      page["acknowledgeWarnings"] = true
    }
    let result = try await api.handle(path: "/api/publish/confirm", payload: page)
    XCTAssertEqual(result["published"] as? Bool, true)
    let commit = try git(["rev-parse", "main"], at: bare).trimmingCharacters(
      in: .whitespacesAndNewlines)
    XCTAssertEqual(result["commit"] as? String, commit)
    let receiptID = try XCTUnwrap(result["receiptID"] as? String)
    XCTAssertEqual(receiptID, plan["plan"] as? String)
    let saved = try XCTUnwrap(
      WorkbenchPersistence(fileURL: root.appendingPathComponent("userdata/workbench.json")).load())
    let ledgerRecord = try XCTUnwrap(saved.releaseRecords.first { $0.id.uuidString == receiptID })
    XCTAssertEqual(ledgerRecord.commitSHA, commit)
    XCTAssertEqual(ledgerRecord.draftID, target.id)
    let reopenedBrowser = store.makeBrowserWorkbenchSession()
    let receipt = try await reopenedBrowser.handle(
      path: "/api/publish/receipt", payload: ["id": receiptID])
    XCTAssertEqual(receipt["id"] as? String, ledgerRecord.id.uuidString)
    XCTAssertEqual(receipt["phase"] as? String, "pushed")
    XCTAssertEqual(receipt["commit"] as? String, ledgerRecord.shortCommitSHA)
    XCTAssertEqual(store.selectedDraftID, other.id)
    XCTAssertEqual(try git(["status", "--porcelain"], at: checkout), "?? unrelated.css\n")
    do {
      _ = try await api.handle(path: "/api/publish/confirm", payload: page)
      XCTFail("Consumed confirmation succeeded twice")
    } catch let failure as BrowserWorkbenchFailure { XCTAssertEqual(failure.status, 409) }
  }

  @discardableResult
  private func git(_ arguments: [String], at directory: URL, input: String? = nil) throws -> String
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments =
      [
        "-C", directory.path, "-c", "core.hooksPath=/dev/null",
        "-c", "commit.gpgsign=false", "-c", "protocol.allow=never", "-c",
        "protocol.file.allow=always",
      ] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    let incoming = input.map { _ in Pipe() }
    if let incoming { process.standardInput = incoming }
    try process.run()
    if let input, let incoming {
      try incoming.fileHandleForWriting.write(contentsOf: Data(input.utf8))
      try incoming.fileHandleForWriting.close()
    }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw NSError(
        domain: "SyntheticBrowserWorkbenchGit", code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: text])
    }
    return text
  }
}
