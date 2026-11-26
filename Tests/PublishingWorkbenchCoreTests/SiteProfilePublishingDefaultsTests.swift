import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class SiteProfilePublishingDefaultsTests: XCTestCase {
  func testDefaultPublishingRulesCoverSupportedStaticSiteKinds() {
    let defaultsByKind = Dictionary(
      uniqueKeysWithValues: SiteKind.allCases.map {
        ($0, SiteProfile.defaultPublishingDefaults(for: $0))
      }
    )

    XCTAssertEqual(defaultsByKind[.zola]?.frontMatterStyle, .toml)
    XCTAssertEqual(defaultsByKind[.zola]?.contentRoot, "content")
    XCTAssertEqual(defaultsByKind[.astro]?.frontMatterStyle, .yaml)
    XCTAssertEqual(defaultsByKind[.astro]?.contentRoot, "src/content/blog")
    XCTAssertEqual(defaultsByKind[.hugo]?.markdownPathPattern, "content/posts/{slug}.md")
    XCTAssertEqual(defaultsByKind[.vitePress]?.contentRoot, "docs/posts")
    XCTAssertEqual(defaultsByKind[.vitePress]?.assetRoot, "docs/public")
    XCTAssertEqual(defaultsByKind[.vitePress]?.markdownPathPattern, "docs/posts/{slug}.md")
    XCTAssertEqual(defaultsByKind[.nextJS]?.markdownPathPattern, "content/posts/{slug}.mdx")
    XCTAssertEqual(defaultsByKind[.nextJS]?.assetRoot, "public")
    XCTAssertEqual(defaultsByKind[.quartz]?.contentRoot, "content")
    XCTAssertEqual(defaultsByKind[.quartz]?.slugValidationRule, .relaxed)
    XCTAssertEqual(defaultsByKind[.foam]?.contentRoot, ".")
    XCTAssertEqual(defaultsByKind[.foam]?.markdownPathPattern, "{slug}.md")
    XCTAssertEqual(defaultsByKind[.hexo]?.contentRoot, "source/_posts")
    XCTAssertEqual(
      defaultsByKind[.jekyll]?.markdownPathPattern, "_posts/{year}-{month}-{day}-{slug}.md")
    XCTAssertEqual(defaultsByKind[.jekyll]?.includeDraftFlagInFrontMatter, false)
    XCTAssertEqual(defaultsByKind[.docusaurus]?.contentRoot, "docs")
    XCTAssertEqual(defaultsByKind[.docusaurus]?.assetRoot, "static")
    XCTAssertEqual(defaultsByKind[.docusaurus]?.includeDraftFlagInFrontMatter, true)
    XCTAssertEqual(defaultsByKind[.mkDocs]?.contentRoot, "docs")
    XCTAssertEqual(defaultsByKind[.mkDocs]?.imagePathPattern, "docs/images/{year}/{filename}")
    XCTAssertEqual(defaultsByKind[.mkDocs]?.includeDraftFlagInFrontMatter, false)
  }

  func testStarlightPresetKeepsAstroKindAndUsesDocsCollection() {
    let defaults = SiteProfile.starlightPublishingDefaults

    XCTAssertEqual(defaults.siteKind, .astro)
    XCTAssertEqual(defaults.frontMatterStyle, .yaml)
    XCTAssertEqual(defaults.contentRoot, "src/content/docs")
    XCTAssertEqual(defaults.markdownPathPattern, "src/content/docs/{slug}.md")
    XCTAssertTrue(defaults.includeDraftFlagInFrontMatter)
  }

  func testDocumentationPresetsRenderRecognizedFrontMatterFields() {
    let draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "Getting started",
      slug: "getting-started",
      summary: "Install and configure",
      bodyMarkdown: "Body"
    )
    var starlight = SiteProfile(name: "Starlight", siteKind: .astro)
    starlight.applyPublishingDefaults(SiteProfile.starlightPublishingDefaults)
    let starlightYAML = FrontMatterRenderer().render(draft: draft, profile: starlight)
    XCTAssertTrue(starlightYAML.contains("title:"))
    XCTAssertTrue(starlightYAML.contains("description:"))
    XCTAssertTrue(starlightYAML.contains("slug:"))
    XCTAssertFalse(starlightYAML.contains("date:"))
    XCTAssertFalse(starlightYAML.contains("cover:"))

    var docusaurus = SiteProfile(name: "Docusaurus", siteKind: .docusaurus)
    docusaurus.applyPublishingDefaults(for: .docusaurus)
    let docusaurusYAML = FrontMatterRenderer().render(draft: draft, profile: docusaurus)
    XCTAssertTrue(docusaurusYAML.contains("slug:"))
    XCTAssertFalse(docusaurusYAML.contains("date:"))

    var mkDocs = SiteProfile(name: "MkDocs", siteKind: .mkDocs)
    mkDocs.applyPublishingDefaults(for: .mkDocs)
    let mkDocsYAML = FrontMatterRenderer().render(draft: draft, profile: mkDocs)
    XCTAssertTrue(mkDocsYAML.contains("description:"))
    XCTAssertFalse(mkDocsYAML.contains("slug:"))
    XCTAssertFalse(mkDocsYAML.contains("date:"))
    XCTAssertFalse(mkDocsYAML.contains("cover:"))

    var quartz = SiteProfile(name: "Quartz 4", siteKind: .quartz)
    quartz.applyPublishingDefaults(for: .quartz)
    let quartzYAML = FrontMatterRenderer().render(draft: draft, profile: quartz)
    XCTAssertTrue(quartzYAML.contains("date:"))
    XCTAssertTrue(quartzYAML.contains("draft:"))
    XCTAssertFalse(quartzYAML.contains("slug:"))
    XCTAssertFalse(quartzYAML.contains("categories:"))
  }

  func testApplyingJekyllDefaultsRendersDatedPostPathAndAssetPaths() {
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jekyll)
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Jekyll Post",
      date: Date(timeIntervalSince1970: 1_788_000_000),
      slug: "jekyll-post",
      bodyMarkdown: "Body"
    )

    XCTAssertEqual(profile.siteKind, .jekyll)
    XCTAssertEqual(profile.frontMatterStyle, .yaml)
    XCTAssertEqual(profile.markdownPath(for: draft), "_posts/2026-08-29-jekyll-post.md")
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "cover.jpg", draft: draft),
      "assets/images/2026/cover.jpg")
    XCTAssertEqual(
      profile.publicImagePath(filename: "cover.jpg", draft: draft), "/assets/images/2026/cover.jpg")
    XCTAssertEqual(
      profile.videoRepositoryPath(filename: "demo.mp4", draft: draft), "assets/videos/2026/demo.mp4"
    )
    XCTAssertEqual(
      profile.publicVideoPath(filename: "demo.mp4", draft: draft), "/assets/videos/2026/demo.mp4")
  }

  func testPrivateDraftUsesPrivateRepositoryRoot() {
    var profile = SiteProfile.defaultProfile
    profile.contentRoot = "content"
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Private Post",
      slug: "private-post",
      visibility: .private
    )

    XCTAssertEqual(profile.markdownPath(for: draft), "private/posts/private-post.md")
  }

  func testPrivateDraftPreservesExistingPrivateRepositoryPath() {
    var profile = SiteProfile.defaultProfile
    profile.markdownPathPattern = "content/posts/{year}/{slug}.md"
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Existing Private Post",
      slug: "renamed-slug",
      visibility: .private,
      repositoryPath: "private/legacy/original-name.md"
    )

    XCTAssertEqual(profile.markdownPath(for: draft), "private/legacy/original-name.md")
  }

  func testStoreAppliesSiteKindDefaultsAndKeepsProfileIdentity() throws {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: try temporaryPersistenceURL()),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let profileID = store.activeProfileID

    store.applySiteKindDefaults(.astro)

    XCTAssertEqual(store.activeProfileID, profileID)
    XCTAssertEqual(store.activeProfile.siteKind, .astro)
    XCTAssertEqual(store.activeProfile.frontMatterStyle, .yaml)
    XCTAssertEqual(store.activeProfile.contentRoot, "src/content/blog")
    XCTAssertEqual(store.activeProfile.markdownPathPattern, "src/content/blog/{slug}.mdx")
    XCTAssertEqual(store.activeProfile.imagePathPattern, "public/images/{year}/{filename}")
  }

  private func temporaryPersistenceURL() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacPublishingDefaults-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("workbench.json")
  }
}

final class JinfangImagePathTests: XCTestCase {
  func testBoundArticlesUseTheirSectionAndSourceStemInsteadOfSlug() throws {
    let profile = profile()
    for section in ["posts", "notes", "projects", "gallery"] {
      let source = "content/\(section)/2026/nested/source-name.md"
      let draft = boundDraft(profile: profile, source: source)
      XCTAssertEqual(profile.markdownPath(for: draft), source)
      XCTAssertEqual(
        profile.imageRepositoryPath(filename: "photo.webp", draft: draft),
        "static/\(section)/2026/nested/source-name/photo.webp")
      XCTAssertEqual(
        profile.publicImagePath(filename: "photo.webp", draft: draft),
        "/\(section)/2026/nested/source-name/photo.webp")
    }
  }

  func testLeafBundlesUseBundleDirectoryIncludingSlugOverride() throws {
    let profile = profile()
    for section in ["gallery", "posts", "notes", "projects"] {
      let source = "content/\(section)/2026/my-bundle/index.md"
      let draft = boundDraft(profile: profile, source: source)
      XCTAssertEqual(profile.markdownPath(for: draft), source)
      XCTAssertEqual(
        profile.imageRepositoryPath(filename: "cover.webp", draft: draft),
        "static/\(section)/2026/my-bundle/cover.webp")
      XCTAssertEqual(
        profile.publicImagePath(filename: "cover.webp", draft: draft),
        "/\(section)/2026/my-bundle/cover.webp")
    }
  }

  func testUnboundNewDraftUsesDerivedMarkdownPath() {
    let profile = profile()
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "New", date: fixedDate(), slug: "new")
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "cover.png", draft: draft),
      "static/posts/2026/new/cover.png")
  }

  func testNativeDraftStillMovesAfterBindingAndKeepsPreviouslySavedImageURL() throws {
    let root = try makeRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(".git"),
      withIntermediateDirectories: true)
    let managedRoot = root.appendingPathComponent("ManagedAttachments")
    var profile = profile()
    profile.rememberLocalRepositoryRoot(root)
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Native", date: fixedDate(),
      slug: "before")
    let paths = try XCTUnwrap(profile.jinfangDefaultImagePaths(filename: "old.webp", draft: draft))
    let attachmentID = UUID()
    let managedFile = managedRoot.appendingPathComponent(attachmentID.uuidString.lowercased())
      .appendingPathComponent("old.webp")
    try FileManager.default.createDirectory(
      at: managedFile.deletingLastPathComponent(),
      withIntermediateDirectories: true)
    let imageBytes = Data("synthetic native image".utf8)
    try imageBytes.write(to: managedFile)
    let attachment = DraftAttachment(
      id: attachmentID, originalFilename: "old.webp",
      relativePublishPath: paths.publicPath, repositoryPath: paths.repositoryPath,
      sourceFilePath: managedFile.path)
    draft.attachments = [attachment]
    draft.bodyMarkdown = "![test](\(paths.publicPath))"
    let store = SiteDraftFileStore(managedAttachmentRootURL: managedRoot)
    let first = try store.write(draft: draft, profile: profile)
    let firstDocument = try String(
      contentsOf: root.appendingPathComponent(first.repositoryPath), encoding: .utf8)
    draft.recordProjectFile(
      profile: profile, repositoryPath: first.repositoryPath,
      renderedContentDigest: ArticleDraft.repositoryDocumentDigest(firstDocument))
    XCTAssertNil(draft.importedFrontMatter)
    let imageURL = root.appendingPathComponent(paths.repositoryPath)
    let beforeAttributes = try FileManager.default.attributesOfItem(atPath: imageURL.path)

    draft.slug = "after"
    draft.date = Date(timeIntervalSince1970: 1_798_848_000)  // 2027-01-02 UTC
    XCTAssertEqual(profile.markdownPath(for: draft), "content/posts/2027/after.md")
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "new.webp", draft: draft),
      "static/posts/2027/after/new.webp")
    XCTAssertEqual(draft.attachments, [attachment])
    let moved = try store.write(draft: draft, profile: profile)
    XCTAssertEqual(moved.repositoryPath, "content/posts/2027/after.md")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent(first.repositoryPath).path)
    )
    let movedDocument = try String(
      contentsOf: root.appendingPathComponent(moved.repositoryPath), encoding: .utf8)
    XCTAssertTrue(movedDocument.contains(paths.publicPath))
    XCTAssertEqual(try Data(contentsOf: imageURL), imageBytes)
    XCTAssertFalse(moved.writtenPaths.contains(paths.repositoryPath))
    let afterAttributes = try FileManager.default.attributesOfItem(atPath: imageURL.path)
    XCTAssertEqual(
      beforeAttributes[.systemFileNumber] as? NSNumber,
      afterAttributes[.systemFileNumber] as? NSNumber)
    XCTAssertEqual(
      beforeAttributes[.modificationDate] as? Date, afterAttributes[.modificationDate] as? Date)
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("static/posts/2027/after/old.webp").path))

    draft.recordProjectFile(
      profile: profile, repositoryPath: moved.repositoryPath,
      renderedContentDigest: ArticleDraft.repositoryDocumentDigest(movedDocument))
    draft.bodyMarkdown += "\n\nStill editable"
    XCTAssertNoThrow(try store.write(draft: draft, profile: profile))
    XCTAssertEqual(draft.attachments, [attachment])
    XCTAssertEqual(try Data(contentsOf: imageURL), imageBytes)
  }

  func testJinfangScanRootsDeduplicateOverlappingTranslationRoot() {
    var profile = profile()
    profile.translationMarkdownPathPattern = "content/posts/{language}/{slug}.md"
    let roots = ArticleRepositoryPathPolicy(profile: profile).scanRoots
    XCTAssertEqual(roots.count, Set(roots).count)
    XCTAssertEqual(roots.filter { $0 == "content/posts" }.count, 1)
  }

  func testSpacesUnicodeAndReservedURLCharactersRoundTripThroughMarkdownAndWebP() throws {
    let profile = profile()
    var draft = boundDraft(profile: profile, source: "content/notes/随手 记录/原文 (一).md")
    let filename = "插图 #1 (新)%?.png"
    let paths = try XCTUnwrap(profile.jinfangDefaultImagePaths(filename: filename, draft: draft))
    XCTAssertEqual(paths.repositoryPath, "static/notes/随手 记录/原文 (一)/" + filename)
    XCTAssertEqual(
      paths.publicPath.removingPercentEncoding,
      "/notes/随手 记录/原文 (一)/" + filename)
    XCTAssertFalse(paths.publicPath.contains(" "))
    XCTAssertFalse(paths.publicPath.contains("#"))
    XCTAssertFalse(paths.publicPath.contains("?"))
    let markdown = ImageMetadataEditingService().markdownReference(
      altText: "图", imagePath: paths.publicPath)
    XCTAssertEqual(MarkdownImageSource.parse(markdown)?.reference, paths.publicPath)
    draft.attachments = [
      DraftAttachment(
        originalFilename: filename,
        relativePublishPath: paths.publicPath, repositoryPath: paths.repositoryPath)
    ]
    let converted = try XCTUnwrap(
      WebPConversionPathPlanner.plan(drafts: [draft])[draft.id]?.values.first)
    XCTAssertEqual(converted.repository, "static/notes/随手 记录/原文 (一)/插图 #1 (新)%?.webp")
    XCTAssertEqual(
      converted.publish.removingPercentEncoding,
      "/notes/随手 记录/原文 (一)/插图 #1 (新)%?.webp")
  }

  func testLegacyZolaProfileUsesJinfangOnlyWhenRepositoryMarkersMatch() throws {
    let root = try makeRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = profile(kind: .zola)
    profile.rememberLocalRepositoryRoot(root)
    let draft = boundDraft(profile: profile, source: "content/gallery/collection/index.md")
    XCTAssertEqual(profile.markdownPath(for: draft), "content/gallery/collection/index.md")
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "photo.webp", draft: draft),
      "static/gallery/collection/photo.webp")
    try FileManager.default.removeItem(at: root.appendingPathComponent("package.json"))
    XCTAssertNil(profile.jinfangDefaultImagePaths(filename: "photo.webp", draft: draft))
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "photo.webp", draft: draft),
      "static/images/2026/photo.webp")
  }

  func testExplicitPatternsOtherSiteKindsAndVideoPathsRetainTheirBehavior() {
    var profile = profile()
    let draft = boundDraft(profile: profile, source: "content/posts/2026/original.md")
    XCTAssertEqual(
      profile.videoRepositoryPath(filename: "clip.mp4", draft: draft),
      "static/videos/2026/clip.mp4")
    XCTAssertEqual(
      profile.publicVideoPath(filename: "clip.mp4", draft: draft),
      "/videos/2026/clip.mp4")
    profile.imagePathPattern = "static/custom/{filename}"
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "photo.webp", draft: draft),
      "static/custom/photo.webp")
    XCTAssertEqual(
      profile.publicImagePath(filename: "photo.webp", draft: draft),
      "/images/2026/photo.webp")
    profile = self.profile()
    profile.publicImagePathPattern = "/custom/{filename}"
    XCTAssertEqual(
      profile.imageRepositoryPath(filename: "photo.webp", draft: draft),
      "static/images/2026/photo.webp")
    for kind: SiteKind in [.zola, .hugo, .astro] {
      let other = self.profile(kind: kind)
      let article = boundDraft(profile: other, source: "content/posts/2026/original.md")
      XCTAssertNil(other.jinfangDefaultImagePaths(filename: "photo.webp", draft: article))
    }
  }

  func testUnsafePathsStaleBindingsAndWrongProfileCannotClaimSectionDirectory() {
    let profile = profile()
    for path in [
      "content/about.md", "content/unknown/article.md", "content/gallery/index.md",
      "content/gallery/_index.md", "content/posts/../notes/file.md", "/content/posts/file.md",
      "content/posts//file.md", "content/posts/.md", "content/posts/line\nfile.md",
    ] {
      let draft = boundDraft(profile: profile, source: path)
      XCTAssertNil(profile.jinfangDefaultImagePaths(filename: "photo.webp", draft: draft), path)
    }
    let draft = boundDraft(profile: profile, source: "content/posts/2026/source.md")
    for filename in [
      "", ".", "..", ".hidden.webp", "private", "../photo.webp", "a/b.webp", "a\\b.webp",
      "file:\u{0}bad",
    ] {
      XCTAssertNil(profile.jinfangDefaultImagePaths(filename: filename, draft: draft))
    }
    var stale = draft
    var differentRepository = profile
    differentRepository.branch = "different"
    stale.recordProjectFile(
      profile: differentRepository,
      repositoryPath: "content/posts/2026/source.md", renderedContentDigest: "fixture-source")
    XCTAssertNil(profile.jinfangDefaultImagePaths(filename: "photo.webp", draft: stale))
    stale = draft
    stale.detachFromRepository()
    stale.repositoryPath = draft.repositoryPath
    XCTAssertNil(profile.jinfangDefaultImagePaths(filename: "photo.webp", draft: stale))
    var another = profile
    another.id = UUID()
    XCTAssertNil(another.jinfangDefaultImagePaths(filename: "photo.webp", draft: draft))
    for path in ["content/posts/private/source.md", "content/posts/.hidden/source.md"] {
      XCTAssertNil(
        profile.jinfangDefaultImagePaths(
          filename: "photo.webp",
          draft: boundDraft(profile: profile, source: path)))
    }
  }

  func testNormalImportDiscoversOnlySupportedJinfangSectionsAndLeafBundles() throws {
    let root = try makeRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let expected = [
      "content/posts/2026/post.md", "content/notes/2026/note.md",
      "content/projects/project.md", "content/gallery/collection/index.md",
    ]
    let excluded = [
      "content/gallery/_index.md", "content/gallery/index.md",
      "content/other/file.md", "content/about.md",
    ]
    for path in expected + excluded {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "+++\ntitle = \"Fixture\"\nslug = \"different\"\n+++\n\nSynthetic\n".write(
        to: file, atomically: true, encoding: .utf8)
    }
    for kind: SiteKind in [.jinfang, .zola] {
      var profile = self.profile(kind: kind)
      profile.rememberLocalRepositoryRoot(root)
      let result = LocalContentImportService(isContentIndexEnabled: false).importDrafts(
        profile: profile)
      XCTAssertEqual(Set(result.importedDrafts.compactMap(\.repositoryPath)), Set(expected))
      for draft in result.importedDrafts {
        XCTAssertEqual(profile.markdownPath(for: draft), draft.repositoryPath)
      }
      profile.markdownPathPattern = "content/posts/{slug}.md"
      XCTAssertFalse(
        ArticleRepositoryPathPolicy(profile: profile).accepts("content/gallery/collection/index.md")
      )
    }
  }

  private func profile(kind: SiteKind = .jinfang) -> SiteProfile {
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: kind)
    return profile
  }

  private func boundDraft(profile: SiteProfile, source: String) -> ArticleDraft {
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Fixture", date: fixedDate(),
      slug: "frontmatter-override", repositoryPath: source)
    draft.importedFrontMatter = .init(rawBlock: "+++\n+++", syntax: .toml)
    draft.recordProjectFile(
      profile: profile, repositoryPath: source,
      renderedContentDigest: "fixture-source")
    // Keep deliberately malformed source literals intact for the rejection cases.
    draft.repositoryPath = source
    return draft
  }

  private func fixedDate() -> Date {
    Date(timeIntervalSince1970: 1_767_268_800)  // 2026-01-01 noon UTC
  }

  private func makeRepository() throws -> URL {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "JinfangImagePaths")
    for path in ["build.sh", "engine/build.mjs", "engine/dev.mjs"] {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "fixture".write(to: file, atomically: true, encoding: .utf8)
    }
    try
      #"{"name":"jinfang-site","scripts":{"build":"bash ./build.sh","dev":"node ./engine/dev.mjs","check":"bash ./scripts/check.sh","verify":"node ./scripts/verify-site.mjs public"}}"#
      .write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    return root
  }
}

@MainActor
final class JinfangDroppedImageImportTests: XCTestCase {
  func testRasterConversionCollisionKeepsEncodedMarkdownAndRawRepositoryPathsAligned() async throws
  {
    guard SiteImageWorkbenchService.supportsWebPEncoding else {
      throw XCTSkip("Current test environment has no WebP encoder.")
    }
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "JinfangReservedImage")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("插图 #1 (新)%?.png")
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 16, height: 16, bitsPerComponent: 8,
        bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(source as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let store = try TestWorkbenchFactory.makeStore()
    var profile = store.activeProfile
    profile.applyPublishingDefaults(for: .jinfang)
    store.updateActiveProfile(profile)
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Fixture", slug: "different",
      repositoryPath: "content/notes/目录 空间/source.md")
    draft.importedFrontMatter = .init(rawBlock: "+++\n+++", syntax: .toml)
    draft.recordProjectFile(
      profile: profile, repositoryPath: try XCTUnwrap(draft.repositoryPath),
      renderedContentDigest: "fixture")
    let occupied = try XCTUnwrap(
      profile.jinfangDefaultImagePaths(filename: "插图 #1 (新)%?.webp", draft: draft))
    draft.attachments = [
      DraftAttachment(
        originalFilename: "插图 #1 (新)%?.webp",
        relativePublishPath: occupied.publicPath, repositoryPath: occupied.repositoryPath)
    ]
    store.setDrafts([draft])
    let result = try await store.makeAutomaticWebPAttachment(
      from: source, draft: draft,
      fileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Managed")))
    XCTAssertTrue(result.wasConvertedToWebP)
    XCTAssertEqual(result.attachment.originalFilename, "插图 #1 (新)%?-2.webp")
    let expected = try XCTUnwrap(
      profile.jinfangDefaultImagePaths(
        filename: result.attachment.originalFilename, draft: draft))
    XCTAssertEqual(result.attachment.repositoryPath, expected.repositoryPath)
    XCTAssertEqual(result.attachment.relativePublishPath, expected.publicPath)
    XCTAssertEqual(
      result.attachment.relativePublishPath.removingPercentEncoding,
      "/" + String(result.attachment.repositoryPath.dropFirst("static/".count)))
    let markdown = ImageMetadataEditingService().markdownReference(
      altText: "图",
      imagePath: result.attachment.relativePublishPath)
    XCTAssertEqual(MarkdownImageSource.parse(markdown)?.reference, expected.publicPath)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: try XCTUnwrap(result.attachment.sourceFilePath)))
  }

  func testNormalAutomaticDropEntryUsesBoundSourceAndPreservesExistingAttachment() async throws {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "JinfangDroppedImage")
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("new image.webp")
    try Data("existing-webp".utf8).write(to: source)
    let store = try TestWorkbenchFactory.makeStore()
    var profile = store.activeProfile
    profile.applyPublishingDefaults(for: .jinfang)
    store.updateActiveProfile(profile)
    let existing = DraftAttachment(
      originalFilename: "old.webp", relativePublishPath: "/images/old.webp",
      repositoryPath: "static/images/old.webp")
    var draft = ArticleDraft(
      siteProfileID: profile.id, title: "Fixture", slug: "different",
      attachments: [existing], repositoryPath: "content/gallery/bundle/index.md")
    draft.importedFrontMatter = .init(rawBlock: "+++\n+++", syntax: .toml)
    draft.recordProjectFile(
      profile: profile, repositoryPath: "content/gallery/bundle/index.md",
      renderedContentDigest: "fixture")
    store.setDrafts([draft])
    let result = try await store.makeAutomaticWebPAttachment(
      from: source, draft: draft,
      fileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("Managed")))
    XCTAssertEqual(result.attachment.repositoryPath, "static/gallery/bundle/new image.webp")
    XCTAssertEqual(result.attachment.relativePublishPath, "/gallery/bundle/new%20image.webp")
    XCTAssertEqual(store.draft(for: draft.id)?.attachments, [existing])
    XCTAssertEqual(try Data(contentsOf: source), Data("existing-webp".utf8))
  }
}

final class JinfangPrivateArticleAndPreflightTests: XCTestCase {
  func testPrivateImportDiscoversAllPrivateSectionsAndExcludesContentHealthReport() throws {
    let root = try makeRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let expectedPrivate = [
      "private/diary.md",
      "private/posts/2026/secret-post.md",
      "private/notes/2026/quiet-note.md",
      "private/projects/stealth-tool.md",
      "private/gallery/trip/index.md",
    ]
    let excludedPrivate = [
      "private/content-health.md",
      "private/_index.md",
      "private/index.md",
      "private/.hidden/secret.md",
    ]
    for path in expectedPrivate + excludedPrivate {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try """
      +++
      title = "Private Fixture"
      date = 2026-11-22
      private = true
      visibility = "private"
      [extra]
      private = true
      visibility = "private"
      +++

      Secret body text that stays inside private/.
      """.write(to: file, atomically: true, encoding: .utf8)
    }

    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    profile.rememberLocalRepositoryRoot(root)

    let result = LocalContentImportService(isContentIndexEnabled: false).importDrafts(
      profile: profile)
    XCTAssertEqual(Set(result.importedDrafts.compactMap(\.repositoryPath)), Set(expectedPrivate))
    for draft in result.importedDrafts {
      XCTAssertTrue(draft.isPrivate)
      XCTAssertEqual(profile.markdownPath(for: draft), draft.repositoryPath)
    }
  }

  func testPromotingPrivateJinfangDraftPreservesSectionPathAndScrubsAllPrivacyFlags() throws {
    let root = try makeRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    profile.rememberLocalRepositoryRoot(root)

    let privateNotePath = "private/notes/2026/quiet-thought.md"
    let privateNoteURL = root.appendingPathComponent(privateNotePath)
    try FileManager.default.createDirectory(
      at: privateNoteURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let source = """
      +++
      title = ""
      date = 2026-11-22
      private = true
      visibility = "private"
      [extra]
      private = true
      visibility = "private"
      mood = "calm"
      +++

      Short private note.
      """
    try source.write(to: privateNoteURL, atomically: true, encoding: .utf8)

    let imported = LocalContentImportService(isContentIndexEnabled: false).importDrafts(
      profile: profile)
    var noteDraft = try XCTUnwrap(imported.importedDrafts.first)
    XCTAssertTrue(noteDraft.isPrivate)
    XCTAssertEqual(profile.markdownPath(for: noteDraft), privateNotePath)

    noteDraft.visibility = .public
    XCTAssertEqual(profile.markdownPath(for: noteDraft), "content/notes/2026/quiet-thought.md")
    let rendered = FrontMatterRenderer().render(draft: noteDraft, profile: profile)
    XCTAssertFalse(rendered.contains("private = true"))
    XCTAssertFalse(rendered.contains("visibility = \"private\""))
    XCTAssertTrue(rendered.contains("mood = \"calm\""))

    let rootPrivatePath = "private/loose-memo.md"
    let rootPrivateURL = root.appendingPathComponent(rootPrivatePath)
    try source.write(to: rootPrivateURL, atomically: true, encoding: .utf8)
    var looseDraft = try LocalContentImportService(isContentIndexEnabled: false)
      .parseProjectDocument(
        source, repositoryPath: rootPrivatePath, rootURL: root, profile: profile)
    looseDraft.slug = "loose-memo"
    looseDraft.visibility = .public
    XCTAssertTrue(profile.markdownPath(for: looseDraft).hasPrefix("content/posts/"))
    XCTAssertTrue(profile.markdownPath(for: looseDraft).hasSuffix("/loose-memo.md"))
  }

  func testRelativeAndRootPrivateImagesResolveInsideRepositoryWithoutParentEscape() throws {
    let root = try makeRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    profile.rememberLocalRepositoryRoot(root)

    let sketchURL = root.appendingPathComponent("private/assets/sketch.png")
    try FileManager.default.createDirectory(
      at: sketchURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8,
        bytesPerRow: 0, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let cgImage = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(sketchURL as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cgImage, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))

    let notePath = "private/notes/2026/illustrated.md"
    let document = """
      +++
      title = "Illustrated Private Note"
      date = 2026-11-22
      +++

      ![Sketch](../../assets/sketch.png)
      ![RootAlias](/assets/sketch.png)
      ![Escape](../../../../outside.png)
      """
    let draft = try LocalContentImportService(isContentIndexEnabled: false)
      .parseProjectDocument(document, repositoryPath: notePath, rootURL: root, profile: profile)
    let resolvedPaths = Dictionary(
      uniqueKeysWithValues: draft.attachments.map { ($0.relativePublishPath, $0) })
    XCTAssertEqual(
      resolvedPaths["../../assets/sketch.png"]?.repositoryPath, "private/assets/sketch.png")
    XCTAssertNotNil(resolvedPaths["../../assets/sketch.png"]?.sourceFilePath)
    XCTAssertEqual(resolvedPaths["/assets/sketch.png"]?.repositoryPath, "private/assets/sketch.png")
    XCTAssertNotNil(resolvedPaths["/assets/sketch.png"]?.sourceFilePath)
    XCTAssertNil(resolvedPaths["../../../../outside.png"])

    let issues = PreflightCheckService().run(
      draft: draft, allDrafts: [draft], profile: profile, includeRepositoryReadiness: false)
    XCTAssertFalse(issues.contains { $0.severity == .error }, "\(issues)")
  }

  func testJinfangNotePreflightBareTOMLDateAndRetiredCategoriesWarning() {
    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .jinfang)
    profile.dateFormat = "yyyy-MM-dd"

    var note = ArticleDraft(
      siteProfileID: profile.id,
      title: "",
      date: Date(timeIntervalSince1970: 1_795_348_800),
      slug: "micro-note",
      bodyMarkdown: "今日晴，读完一章。",
      repositoryPath: "content/notes/2026/micro-note.md"
    )
    note.importedFrontMatter = .init(rawBlock: "+++\ndate = 2026-11-22\n+++", syntax: .toml)
    note.recordProjectFile(
      profile: profile, repositoryPath: "content/notes/2026/micro-note.md",
      renderedContentDigest: "fixture")

    let noteIssues = PreflightCheckService().run(
      draft: note, allDrafts: [note], profile: profile, includeRepositoryReadiness: false)
    XCTAssertFalse(noteIssues.contains { $0.ruleID == "content.title.missing" })
    XCTAssertFalse(noteIssues.contains { $0.ruleID == ContentHealthRuleID.shortBody.rawValue })

    var postWithCategories = ArticleDraft(
      siteProfileID: profile.id,
      title: "Jinfang Essay",
      date: Date(timeIntervalSince1970: 1_795_348_800),
      slug: "jinfang-essay",
      tags: ["essay"],
      categories: ["legacy-cat"],
      bodyMarkdown: String(repeating: "这是一篇长度足够的 Jinfang 正文内容。", count: 6)
    )
    let renderedTOML = FrontMatterRenderer().render(draft: postWithCategories, profile: profile)
    XCTAssertTrue(renderedTOML.contains("\ndate = 2026-"))
    XCTAssertFalse(renderedTOML.contains("\ndate = \"2026-"))

    let postIssues = PreflightCheckService().run(
      draft: postWithCategories, allDrafts: [postWithCategories], profile: profile,
      includeRepositoryReadiness: false)
    XCTAssertTrue(postIssues.contains { $0.field == "categories" && $0.severity == .warning })

    postWithCategories.repositoryPath = "content/projects/repopress.md"
    postWithCategories.importedFrontMatter = .init(
      rawBlock: "+++\ndate = 2026-11-22\n+++", syntax: .toml)
    postWithCategories.recordProjectFile(
      profile: profile, repositoryPath: "content/projects/repopress.md",
      renderedContentDigest: "fixture")
    let projectIssues = PreflightCheckService().run(
      draft: postWithCategories, allDrafts: [postWithCategories], profile: profile,
      includeRepositoryReadiness: false)
    XCTAssertFalse(projectIssues.contains { $0.field == "categories" })
  }

  private func makeRepository() throws -> URL {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "JinfangPrivateTests")
    for path in ["build.sh", "engine/build.mjs", "engine/dev.mjs"] {
      let file = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "fixture".write(to: file, atomically: true, encoding: .utf8)
    }
    try
      #"{"name":"jinfang-site","scripts":{"build":"bash ./build.sh","dev":"node ./engine/dev.mjs","check":"bash ./scripts/check.sh","verify":"node ./scripts/verify-site.mjs public"}}"#
      .write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    return root
  }
}
