import Combine
import Foundation
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class RepositoryQualityAcceptanceImportTests: XCTestCase {
  func testPathImportLeavesOtherArticlesAndExistingDraftsForFullDiscovery() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let targeted = "content/posts/targeted.md"
    let other = "content/posts/other.md"
    let fullDiscovery = "content/posts/full-discovery.md"
    try fixture.write(
      fixture.article(title: "Targeted article", body: "First body."), path: targeted)
    try fixture.write(fixture.article(title: "Other article", body: "Second body."), path: other)
    try fixture.write(
      fixture.article(title: "Full discovery", body: "Third body."), path: fullDiscovery)

    let targetedCount = await store.importMissingDraftsFromLocalRepository(
      repositoryPaths: [targeted, targeted, "static/images/cover.png"])
    XCTAssertEqual(targetedCount, 1)
    let first = try XCTUnwrap(store.drafts.first { $0.repositoryPath == targeted })
    XCTAssertEqual(first.bodyMarkdown, "First body.")
    XCTAssertFalse(store.drafts.contains { $0.repositoryPath == other })
    XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fullDiscovery })
    let event = try XCTUnwrap(store.operationHistory.records.first)
    XCTAssertEqual(event.kind, .localContentImport)
    XCTAssertEqual(event.actor, .background)
    XCTAssertEqual(event.profileID, store.activeProfileID)
    XCTAssertEqual(event.createdItemCount, 1)

    try fixture.write(
      fixture.article(title: "Overwrite attempt", body: "External body."), path: targeted)
    let otherCount = await store.publishingStore.importMissingDraftsFromLocalRepository(
      repositoryPaths: [targeted, other], store: store)
    XCTAssertEqual(otherCount, 1)
    XCTAssertEqual(store.drafts.first { $0.id == first.id }?.bodyMarkdown, "First body.")
    XCTAssertFalse(store.drafts.contains { $0.repositoryPath == fullDiscovery })

    let remainingCount = await store.publishingStore.importMissingDraftsFromLocalRepository(
      store: store)
    XCTAssertEqual(remainingCount, 1)
    XCTAssertTrue(store.drafts.contains { $0.repositoryPath == fullDiscovery })
    XCTAssertEqual(store.drafts.first { $0.id == first.id }?.bodyMarkdown, "First body.")
    await store.waitForPendingSave()
  }

  func testRepositoryMonitorKeepsRemainingClientAndProcessesOnlyReportedMarkdownPaths()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let included = "content/posts/reported.md"
    let excluded = "content/posts/not-reported.md"
    try fixture.write(fixture.article(title: "Reported", body: "Reported body."), path: included)
    try fixture.write(fixture.article(title: "Not reported", body: "Other body."), path: excluded)
    // Commit before starting the watcher so the path event we dispatch is the
    // only input. No file-system delivery or debounce timing is needed.
    try fixture.git(["add", "--", included, excluded])
    try fixture.git(["commit", "-m", "Add discovery fixtures"])

    let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
    let firstClient = UUID()
    let remainingClient = UUID()
    coordinator.start(clientID: firstClient)
    coordinator.start(clientID: remainingClient)
    coordinator.stop(clientID: firstClient)
    defer { coordinator.stop(clientID: remainingClient) }
    coordinator.handleFileChange(paths: [included, included])
    await coordinator.waitForAutomaticDiscoveryTasks()

    XCTAssertTrue(store.drafts.contains { $0.repositoryPath == included })
    XCTAssertFalse(store.drafts.contains { $0.repositoryPath == excluded })
    XCTAssertEqual(store.operationHistory.records.first?.createdItemCount, 1)
    await store.waitForPendingSave()
  }

  func testRepositoryMonitorImportsArticleFromFileSystemCallback() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let path = "content/posts/watched.md"
    let body = "Imported from an external file change."
    let document = Data(fixture.article(title: "Watched article", body: body).utf8)
    let articleURL = fixture.checkoutURL.appendingPathComponent(path)
    try fixture.write("", path: "content/posts/.gitkeep")
    try fixture.git(["add", "--", "content/posts/.gitkeep"])
    try fixture.git(["commit", "-m", "Prepare watched content directory"])
    let store = try fixture.makeStore()
    let profileID = store.activeProfileID
    let imported = expectation(description: "Coordinator imports the FSEvents article")
    let observation = store.publishingStore.documents.$drafts
      .first { drafts in
        drafts.contains { $0.repositoryPath == path && $0.siteProfileID == profileID }
      }
      .sink { _ in imported.fulfill() }
    defer { observation.cancel() }

    let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
    let client = UUID()
    coordinator.start(clientID: client)
    defer { coordinator.stop(clientID: client) }
    try document.write(to: articleURL)
    let repeatedWrites = Task {
      // Stream installation is asynchronous and starts at the current event ID.
      // Give the watcher enough time to deliver and debounce between writes.
      for _ in 0..<8 {
        try await Task.sleep(for: .seconds(1))
        try Task.checkCancellation()
        try document.write(to: articleURL)
      }
    }

    await fulfillment(of: [imported], timeout: 9)
    repeatedWrites.cancel()
    // The draft is published before the background import records its outcome.
    coordinator.stop(clientID: client)
    await coordinator.waitForAutomaticDiscoveryTasks()
    await store.waitForPendingSave()
    do {
      try await repeatedWrites.value
    } catch is CancellationError {
      // The retry task normally exits as soon as the expected draft arrives.
    }

    let draft = try XCTUnwrap(store.drafts.first { $0.repositoryPath == path })
    XCTAssertEqual(draft.title, "Watched article")
    XCTAssertEqual(draft.bodyMarkdown, body)
    XCTAssertEqual(draft.siteProfileID, profileID)
    let event = try XCTUnwrap(store.operationHistory.records.first)
    XCTAssertEqual(event.kind, .localContentImport)
    XCTAssertEqual(event.actor, .background)
    XCTAssertEqual(event.profileID, profileID)
    XCTAssertEqual(event.createdItemCount, 1)
  }

  func testSafeModeMonitorLeavesRepositoryArticlesUndiscovered() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: fixture.rootURL.appendingPathComponent("safe.json")),
      safeMode: true,
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile { fixture.configure(&$0) }
    let path = "content/posts/disabled.md"
    try fixture.write(fixture.article(title: "Disabled", body: "Repository content."), path: path)
    let coordinator = RepositoryContentChangeMonitorCoordinator.shared(store: store)
    let client = UUID()
    coordinator.start(clientID: client)
    defer { coordinator.stop(clientID: client) }
    coordinator.requestImport()
    coordinator.handleFileChange(paths: [path])
    await coordinator.waitForAutomaticDiscoveryTasks()
    XCTAssertFalse(store.drafts.contains { $0.repositoryPath == path })
    XCTAssertTrue(store.operationHistory.records.isEmpty)
    await store.waitForPendingSave()
  }
}

final class JinfangSiteRepositoryTests: XCTestCase {
  func testCustomEngineTakesPriorityOverRetainedZolaConfiguration() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("base_url = \"https://example.test\"\n", to: "config.toml", root: root)
    XCTAssertTrue(JinfangSiteRepository.matches(rootURL: root))
    let proposal = LocalRepositoryService().autoConfigurationProposal(
      for: root, fallbackProfile: .defaultProfile)
    XCTAssertEqual(proposal.detectedKind, .jinfang)
    XCTAssertEqual(proposal.frontMatterStyle, .toml)
    XCTAssertEqual(proposal.assetRoot, "static")
    XCTAssertEqual(proposal.markdownPathPattern, "content/posts/{year}/{slug}.md")
    let configured = proposal.applying(to: .defaultProfile, repositoryURL: root)
    XCTAssertEqual(configured.siteKind, .jinfang)
    XCTAssertEqual(configured.siteKind.coverFrontMatterDisplayPath, "extra.og_preview_img")
  }

  func testLegacyZolaProfileRemainsDecodableAndIsNotMutatedByDetection() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var original = SiteProfile.defaultProfile
    original.rememberLocalRepositoryRoot(root)
    let decoded = try JSONDecoder().decode(
      SiteProfile.self, from: JSONEncoder().encode(original))
    XCTAssertEqual(decoded.siteKind, .zola)
    XCTAssertEqual(LocalRepositoryService().scan(profile: decoded).detectedKind, .jinfang)
    XCTAssertEqual(decoded, original)
  }

  func testOrdinaryZolaRepositoryKeepsLegacyRecognition() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write("base_url = \"https://example.test\"\n", to: "config.toml", root: root)
    XCTAssertFalse(JinfangSiteRepository.matches(rootURL: root))
    XCTAssertEqual(LocalRepositoryService().detectSiteKind(rootURL: root), .zola)
  }

  func testUnrelatedPackageAndLookalikeScriptsAreNotRecognized() throws {
    for (name, build, dev) in [
      ("other-site", "bash ./build.sh", "node ./engine/dev.mjs"),
      ("jinfang-site", "echo bash ./build.sh", "node ./engine/dev.mjs"),
      ("jinfang-site", "bash ./build.sh", "node ./engine/dev.mjs --other"),
    ] {
      let root = try fixture(name: name, build: build, dev: dev)
      defer { try? FileManager.default.removeItem(at: root) }
      XCTAssertFalse(JinfangSiteRepository.matches(rootURL: root))
    }
  }

  func testMissingEmptyAndDirectoryEngineMarkersAreNotRecognized() throws {
    for mode in ["missing", "empty", "directory"] {
      let root = try fixture()
      defer { try? FileManager.default.removeItem(at: root) }
      let marker = root.appendingPathComponent("engine/build.mjs")
      try FileManager.default.removeItem(at: marker)
      if mode == "empty" { try Data().write(to: marker) }
      if mode == "directory" {
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
      }
      XCTAssertFalse(JinfangSiteRepository.matches(rootURL: root))
    }
  }

  func testSymlinkedManifestAndEngineDirectoryAreNotRecognized() throws {
    for path in ["package.json", "engine"] {
      let root = try fixture()
      defer { try? FileManager.default.removeItem(at: root) }
      let original = root.appendingPathComponent(path)
      let moved = root.appendingPathComponent(path + ".real")
      try FileManager.default.moveItem(at: original, to: moved)
      try FileManager.default.createSymbolicLink(at: original, withDestinationURL: moved)
      XCTAssertFalse(JinfangSiteRepository.matches(rootURL: root))
    }
  }

  func testMalformedAndOversizedManifestAreNotRecognized() throws {
    for data in [Data("{".utf8), Data(repeating: 32, count: 64 * 1024 + 1)] {
      let root = try fixture()
      defer { try? FileManager.default.removeItem(at: root) }
      try data.write(to: root.appendingPathComponent("package.json"))
      XCTAssertFalse(JinfangSiteRepository.matches(rootURL: root))
    }
  }

  func testUnknownRepositoryRetainsCustomFallbackRules() throws {
    let root = try fixture(name: "other-site")
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.contentRoot = "writing"
    profile.markdownPathPattern = "writing/{slug}.markdown"
    profile.assetRoot = "media"
    let proposal = LocalRepositoryService().autoConfigurationProposal(
      for: root, fallbackProfile: profile)
    XCTAssertNil(proposal.detectedKind)
    let configured = proposal.applying(to: profile, repositoryURL: root)
    XCTAssertEqual(configured.contentRoot, profile.contentRoot)
    XCTAssertEqual(configured.markdownPathPattern, profile.markdownPathPattern)
    XCTAssertEqual(configured.assetRoot, profile.assetRoot)
    XCTAssertEqual(configured.siteKind, .zola)
  }

  func testJinfangUsesSourcePathForNestedChineseAndLeafBundleRoutes() {
    let resolver = SiteArticleURLResolver()
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    profile.contentRoot = "content/posts"
    for (path, route) in [
      ("content/posts/2026/中文文章.md", "/posts/2026/中文文章/"),
      ("content/notes/资料/index.md", "/notes/资料/"),
      ("content/projects/README.md", "/projects/README/"),
      ("content/posts/_index.md", "/posts/"),
    ] {
      XCTAssertEqual(resolver.relativeWebPath(from: path, siteKind: .jinfang), route)
      XCTAssertEqual(
        resolver.relativeWebPath(from: path, profile: profile, permalink: "/old-slug/"), route)
    }
  }

  func testImportedJinfangArticleKeepsSourcePathWhenItsSlugDiffers() throws {
    let root = try fixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    profile.rememberLocalRepositoryRoot(root)
    let path = "content/posts/旧目录/中文原名.md"
    let document = "+++\ntitle = \"Synthetic\"\nslug = \"different-slug\"\n+++\n\nFixture\n"
    var draft = try LocalContentImportService().parseProjectDocument(
      document, repositoryPath: path, rootURL: root, profile: profile)
    XCTAssertEqual(profile.markdownPath(for: draft), path)
    draft.slug = "changed-again"
    XCTAssertEqual(profile.markdownPath(for: draft), path)
    var anotherRepository = profile
    anotherRepository.branch = "other"
    XCTAssertNotEqual(anotherRepository.markdownPath(for: draft), path)
  }

  func testJinfangKeepsCompatibleTaxonomyEnvelope() {
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Synthetic", slug: "synthetic",
      tags: ["tag"], categories: ["category"], bodyMarkdown: "Fixture")
    let rendered = FrontMatterRenderer().render(draft: draft, profile: profile)
    XCTAssertTrue(rendered.hasPrefix("+++"))
    XCTAssertTrue(
      rendered.contains("taxonomies = { tags = [\"tag\"], categories = [\"category\"] }"))
    XCTAssertTrue(
      StructuralArticlePathPolicy.isProtected("content/posts/_index.md", profile: profile))
  }

  private func fixture(
    name: String = "jinfang-site", build: String = "bash ./build.sh",
    dev: String = "node ./engine/dev.mjs"
  ) throws -> URL {
    let root = try temporaryDirectory()
    let manifest: [String: Any] = [
      "name": name,
      "scripts": [
        "build": build, "dev": dev, "check": "bash ./scripts/check.sh",
        "verify": "node ./scripts/verify-site.mjs public",
      ],
    ]
    try JSONSerialization.data(withJSONObject: manifest).write(
      to: root.appendingPathComponent("package.json"))
    try write("#!/bin/bash\nnode ./engine/build.mjs\n", to: "build.sh", root: root)
    try write("// Synthetic build engine\n", to: "engine/build.mjs", root: root)
    try write("// Synthetic preview engine\n", to: "engine/dev.mjs", root: root)
    return root
  }

  private func temporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "JinfangRecognition-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func write(_ text: String, to path: String, root: URL) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }
}
