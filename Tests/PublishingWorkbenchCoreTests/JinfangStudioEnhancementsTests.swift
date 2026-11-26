import Foundation
import PublishingAICore
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore
import Testing
import XCTest
import os

@testable import PublishingPreviewCore
@testable import PublishingWorkbenchCore

@Suite("Jinfang Studio Enhancements Tests")
struct JinfangStudioEnhancementsTests {
  private func makeJinfangProfile(rootPath: String = "/tmp/jinfang-test") -> SiteProfile {
    SiteProfile(
      name: "Jinfang",
      siteKind: .jinfang,
      frontMatterStyle: .toml,
      localRepositoryRootPath: rootPath,
      contentRoot: "content",
      assetRoot: "static",
      markdownPathPattern: "content/posts/{year}/{slug}.md",
      imagePathPattern: "static/posts/{year}/images/{filename}",
      publicImagePathPattern: "/posts/{year}/images/{filename}",
      deploymentSiteURL: "https://site.example.com"
    )
  }

  private func makeDate(_ ymd: String, timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) -> Date {
    let parts = ymd.split(separator: "-").compactMap { Int($0) }
    var comps = DateComponents()
    comps.year = parts[0]
    comps.month = parts[1]
    comps.day = parts[2]
    comps.hour = 12
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    return cal.date(from: comps)!
  }

  @Test(
    "Resolves @/ sourceReference for public Jinfang drafts, blocks private suggestions in public drafts, and finds @/ and [[alias]] backlinks"
  )
  func resolvesSourceReferencesAndBacklinks() {
    let profile = makeJinfangProfile()
    let target = ArticleDraft(
      siteProfileID: profile.id,
      title: "零脚本架构设计",
      date: makeDate("2026-11-10"),
      articleDateIsTrusted: true,
      slug: "zero-js",
      repositoryPath: "content/posts/2026/Front Matter.md"
    )
    let privateSecret = ArticleDraft(
      siteProfileID: profile.id,
      title: "私密手记",
      date: makeDate("2026-11-11"),
      articleDateIsTrusted: true,
      slug: "secret-note",
      visibility: .private,
      repositoryPath: "private/posts/2026/secret-note.md"
    )
    let sourceByZola = ArticleDraft(
      siteProfileID: profile.id,
      title: "引用者 A",
      date: makeDate("2026-11-12"),
      articleDateIsTrusted: true,
      slug: "ref-a",
      bodyMarkdown: "参考 [前文](<@/posts/2026/Front Matter.md#sec>)。",
      repositoryPath: "content/posts/2026/ref-a.md"
    )
    let sourceByWikiAlias = ArticleDraft(
      siteProfileID: profile.id,
      title: "引用者 B",
      date: makeDate("2026-11-13"),
      articleDateIsTrusted: true,
      slug: "ref-b",
      bodyMarkdown: "也见 [[zero-js#overview|架构概览]]。",
      repositoryPath: "content/posts/2026/ref-b.md"
    )

    #expect(
      MarkdownInternalLinkService.sourceReference(for: target, profile: profile)
        == "@/posts/2026/Front Matter.md"
    )
    #expect(
      MarkdownInternalLinkService.sourceReference(for: privateSecret, profile: profile) == nil)

    let allDrafts = [target, privateSecret, sourceByZola, sourceByWikiAlias]
    let publicSuggestions = MarkdownInternalLinkService.suggestions(
      for: target, among: allDrafts, profile: profile)
    #expect(!publicSuggestions.contains(where: { $0.draftID == privateSecret.id }))

    let privateSuggestions = MarkdownInternalLinkService.suggestions(
      for: privateSecret, among: allDrafts, profile: profile)
    #expect(privateSuggestions.contains(where: { $0.draftID == target.id }))

    let backlinks = MarkdownInternalLinkService.backlinks(
      to: target, among: allDrafts, profile: profile)
    #expect(backlinks.map(\.sourceTitle) == ["引用者 A", "引用者 B"])
  }

  @Test(
    "Computes 52-week Yin-Yang Dual-Ledger Heatmap separating public, private, and overlap days")
  func computesDualLedgerHeatmap() {
    let utc = TimeZone(secondsFromGMT: 0)!
    let profile = makeJinfangProfile()
    let pubOnly = ArticleDraft(
      siteProfileID: profile.id,
      title: "公开日文章",
      date: makeDate("2026-11-10", timeZone: utc),
      articleDateIsTrusted: true,
      slug: "pub-1",
      bodyMarkdown: "公开写作内容测试",
      repositoryPath: "content/posts/2026/pub-1.md"
    )
    let overlapPub = ArticleDraft(
      siteProfileID: profile.id,
      title: "同日公开",
      date: makeDate("2026-11-12", timeZone: utc),
      articleDateIsTrusted: true,
      slug: "pub-2",
      bodyMarkdown: "阴阳同日公开篇",
      repositoryPath: "content/posts/2026/pub-2.md"
    )
    let overlapPriv = ArticleDraft(
      siteProfileID: profile.id,
      title: "同日私密",
      date: makeDate("2026-11-12", timeZone: utc),
      articleDateIsTrusted: true,
      slug: "priv-2",
      visibility: .private,
      bodyMarkdown: "阴阳同日私密日记篇",
      repositoryPath: "private/posts/2026/priv-2.md"
    )
    let privOnly = ArticleDraft(
      siteProfileID: profile.id,
      title: "独立私密日",
      date: makeDate("2026-11-14", timeZone: utc),
      articleDateIsTrusted: true,
      slug: "priv-3",
      visibility: .private,
      bodyMarkdown: "琥珀色私密记录",
      repositoryPath: "private/posts/2026/priv-3.md"
    )

    let report = JinfangDualLedgerHeatmapService().report(
      drafts: [pubOnly, overlapPub, overlapPriv, privOnly],
      profile: profile,
      referenceDate: makeDate("2026-11-15", timeZone: utc),
      timeZone: utc
    )
    #expect(report.publicDays == 2)
    #expect(report.privateDays == 2)
    #expect(report.overlapDays == 1)
    #expect(report.activeDays == 3)
    #expect(report.publicArticleCount == 2)
    #expect(report.privateArticleCount == 2)
    #expect(report.cells.first(where: { $0.dayKey == "2026-11-12" })?.ledger == .dualOverlap)
    #expect(report.cells.first(where: { $0.dayKey == "2026-11-14" })?.ledger == .privateOnly)
  }

  @Test(
    "Reserves /capsules/ and /card.txt routes in JinfangSitePageService and signs provenance via command runner"
  )
  func reservesCapsulesAndCardRoutesAndSignsProvenance() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("jinfang-sign-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try FileManager.default.createDirectory(
      at: tempRoot.appendingPathComponent("content"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: tempRoot.appendingPathComponent("engine"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: tempRoot.appendingPathComponent("scripts"), withIntermediateDirectories: true)

    let pkgJson = """
      {
        "name": "jinfang-site",
        "scripts": {
          "build": "bash ./build.sh",
          "dev": "node ./engine/dev.mjs",
          "check": "bash ./scripts/check.sh",
          "verify": "node ./scripts/verify-site.mjs public"
        }
      }
      """
    try Data(pkgJson.utf8).write(to: tempRoot.appendingPathComponent("package.json"))
    try Data("#!/usr/bin/env bash\n".utf8).write(to: tempRoot.appendingPathComponent("build.sh"))
    try Data("// build\n".utf8).write(to: tempRoot.appendingPathComponent("engine/build.mjs"))
    try Data("// dev\n".utf8).write(to: tempRoot.appendingPathComponent("engine/dev.mjs"))
    try Data("// studio\n".utf8).write(to: tempRoot.appendingPathComponent("scripts/studio.mjs"))
    try Data("+++\ntitle = \"Home\"\n+++\n".utf8).write(
      to: tempRoot.appendingPathComponent("content/_index.md"))

    let pageService = JinfangSitePageService()
    #expect(throws: JinfangSitePageCreationError.routeCollision("capsules")) {
      _ = try pageService.create(title: "时间胶囊", filename: "capsules.md", in: tempRoot)
    }
    #expect(throws: JinfangSitePageCreationError.routeCollision("card")) {
      _ = try pageService.create(title: "名片", filename: "card.md", in: tempRoot)
    }

    let capturedArgs = OSAllocatedUnfairLock(initialState: [String]())
    let mockRunner = RepositoryPublishPreflightCommandRunner { command in
      capturedArgs.withLock { $0 = command.arguments }
      let json = """
        {
          "ok": true,
          "merkleRoot": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          "provenanceSha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
          "pgpSigned": true,
          "sigPath": "static/pgp/provenance.txt.asc",
          "otsStamped": true,
          "otsPath": "static/pgp/provenance.txt.ots"
        }
        """
      return .init(termination: .exited, exitStatus: 0, standardOutput: json)
    }
    let signingService = JinfangProvenanceSigningService(
      commandRunner: mockRunner,
      trustedExecutable: { _ in "/usr/local/bin/node" }
    )
    let report = try signingService.signProvenance(
      in: tempRoot,
      gpgKeyID: "ABCD1234",
      stampOpenTimestamps: true
    )
    #expect(report.ok)
    #expect(report.pgpSigned == true)
    #expect(report.otsStamped == true)
    #expect(
      capturedArgs.withLock { $0 } == [
        "./scripts/studio.mjs", "sign-provenance", "--key", "ABCD1234", "--stamp-ots",
      ])
  }

  @Test("Captures 1-second public and private quick notes into content/notes and private/notes")
  @MainActor
  func capturesPublicAndPrivateQuickNotes() throws {
    let tempDataRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("jinfang-quicknote-data-\(UUID().uuidString)", isDirectory: true)
    let tempRepoRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("jinfang-quicknote-repo-\(UUID().uuidString)", isDirectory: true)
    let suiteName = "JinfangStudioEnhancementsTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: tempDataRoot)
      try? FileManager.default.removeItem(at: tempRepoRoot)
    }
    try FileManager.default.createDirectory(at: tempDataRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: tempRepoRoot.appendingPathComponent("content/notes/2026"),
      withIntermediateDirectories: true)

    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: tempDataRoot.appendingPathComponent("workbench.json")),
      localSitePreviewService: LocalSitePreviewService(),
      localSitePreviewProcessService: LocalSitePreviewProcessService(
        trustStore: LocalSitePreviewTrustStore(
          fileURL: tempDataRoot.appendingPathComponent("preview-trust.json"))
      ),
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: tempDataRoot.appendingPathComponent("knowledge", isDirectory: true)),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: tempDataRoot.appendingPathComponent("attachments", isDirectory: true)),
      rssReaderFileURL: tempDataRoot.appendingPathComponent("rss-reader.json"),
      workspaceBackupDirectoryURL: tempDataRoot.appendingPathComponent(
        "backups", isDirectory: true),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
    var active = store.activeProfile
    active.siteKind = .jinfang
    active.frontMatterStyle = .toml
    active.localRepositoryRootPath = tempRepoRoot.path
    active.contentRoot = "content"
    active.assetRoot = "static"
    active.markdownPathPattern = "content/posts/{year}/{slug}.md"
    store.updateActiveProfile(active)

    let fixedNow = makeDate("2026-11-22")
    let resolvedPubID = try #require(
      store.captureQuickNote(
        bodyMarkdown: "公开速记微笔记一条。",
        isPrivate: false,
        tags: ["随想"],
        now: fixedNow
      )
    )
    let pubDraft = try #require(store.drafts.first(where: { $0.id == resolvedPubID }))
    #expect(!pubDraft.isPrivate)
    #expect(pubDraft.repositoryPath?.hasPrefix("content/notes/2026/2026-11-22-") == true)

    let resolvedPrivID = try #require(
      store.captureQuickNote(
        bodyMarkdown: "私密速记灵感一条。",
        isPrivate: true,
        now: fixedNow,
        selectCreatedDraft: false
      )
    )
    let privDraft = try #require(store.drafts.first(where: { $0.id == resolvedPrivID }))
    #expect(privDraft.isPrivate)
    #expect(privDraft.repositoryPath?.hasPrefix("private/notes/2026/2026-11-22-") == true)
  }
}

final class SitePageServiceConfigurationTests: XCTestCase {
  func testGeneralSSGProfileUsesProfileContentRootAndYAMLFrontMatter() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("site-page-config-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: tempRoot)
      } catch {}
    }

    let contentDir = tempRoot.appendingPathComponent("src/content", isDirectory: true)
    try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)

    let aboutYAML = """
      ---
      title: "About Me" # inline comment
      draft: false
      ---

      Hello Astro!
      """
    try aboutYAML.write(
      to: contentDir.appendingPathComponent("about.md"),
      atomically: true,
      encoding: .utf8
    )
    let hiddenYAML = """
      ---
      title: 'Secret Page'
      visibility: private
      ---

      Hidden body.
      """
    try hiddenYAML.write(
      to: contentDir.appendingPathComponent("secret.md"),
      atomically: true,
      encoding: .utf8
    )

    var profile = SiteProfile.defaultProfile
    profile.siteKind = .astro
    profile.contentRoot = "src/content"
    profile.frontMatterStyle = .yaml

    let config = SitePageServiceConfiguration(profile: profile)
    XCTAssertEqual(config.contentRoot, "src/content")
    XCTAssertEqual(config.frontMatterStyle, .yaml)
    XCTAssertFalse(config.enforcesJinfangReservedRoutes)

    let service = JinfangSitePageService(configuration: config)
    let discovered = try service.discover(in: tempRoot)
    XCTAssertEqual(discovered.map(\.relativePath), ["src/content/about.md"])
    XCTAssertEqual(discovered.first?.title, "About Me")
    XCTAssertEqual(discovered.first?.route, "/about/")
    XCTAssertEqual(discovered.first?.isDraft, false)

    let created = try service.create(title: "Now Page", filename: "now.md", in: tempRoot)
    XCTAssertEqual(created.relativePath, "src/content/now.md")
    XCTAssertEqual(created.route, "/now/")
    let written = try service.read(created, in: tempRoot)
    XCTAssertTrue(written.hasPrefix("---\ntitle: \"Now Page\"\ndraft: true\n---"))
  }

  func testJinfangDefaultConfigurationPreservesTOMLAndReservedRoutes() throws {
    let config = SitePageServiceConfiguration.jinfangDefault
    XCTAssertEqual(config.contentRoot, "content")
    XCTAssertEqual(config.frontMatterStyle, .toml)
    XCTAssertTrue(config.enforcesJinfangReservedRoutes)
    XCTAssertTrue(config.initialDraftFrontMatter(title: "Test").hasPrefix("+++\ntitle = \"Test\""))
  }
}
