import CryptoKit
import Foundation
import Testing

@testable import PublishingWorkbenchCore

struct SiteDraftFileStoreTests {
  @Test
  func writesOnlySiteDraftMarkdownIntoProject() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    var draft = ArticleDraft.empty(profile: profile)
    draft.title = "实时站点草稿"
    draft.slug = "live-site-draft"
    draft.bodyMarkdown = "项目中的正文"

    let result = try SiteDraftFileStore().write(draft: draft, profile: profile)
    let destinationURL = rootURL.appendingPathComponent(result.repositoryPath)
    let contents = try String(contentsOf: destinationURL, encoding: .utf8)

    #expect(result.repositoryPath == profile.markdownPath(for: draft))
    #expect(contents.contains("实时站点草稿"))
    #expect(contents.contains("项目中的正文"))
  }

  @Test
  func movingMarkdownPathRemovesPreviousFile() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    var draft = ArticleDraft.empty(profile: profile)
    draft.slug = "before"
    let fileStore = SiteDraftFileStore()

    let firstResult = try fileStore.write(draft: draft, profile: profile)
    draft.repositoryPath = firstResult.repositoryPath
    draft.slug = "after"
    draft.bodyMarkdown = "新路径正文"
    let secondResult = try fileStore.write(draft: draft, profile: profile)

    #expect(
      !FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent(firstResult.repositoryPath).path
      ))
    #expect(
      FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent(secondResult.repositoryPath).path
      ))
  }

  @Test
  func refusesToOverwriteBoundFileChangedByAnotherEditor() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    var draft = ArticleDraft.empty(profile: profile)
    draft.slug = "external-edit"
    draft.bodyMarkdown = "App baseline"
    let fileStore = SiteDraftFileStore()

    let firstResult = try fileStore.write(draft: draft, profile: profile)
    let destinationURL = rootURL.appendingPathComponent(firstResult.repositoryPath)
    let baselineDocument = try String(contentsOf: destinationURL, encoding: .utf8)
    draft.recordProjectFile(
      profile: profile,
      repositoryPath: firstResult.repositoryPath,
      renderedContentDigest: ArticleDraft.repositoryDocumentDigest(baselineDocument)
    )
    draft.bodyMarkdown = "Pending app edit"
    let externalDocument = "---\ntitle: External editor\n---\n\nExternal content\n"
    try externalDocument.write(to: destinationURL, atomically: true, encoding: .utf8)

    #expect(
      throws: SiteDraftFileStoreError.projectFileChangedExternally(firstResult.repositoryPath)
    ) {
      try fileStore.write(draft: draft, profile: profile)
    }
    #expect(try String(contentsOf: destinationURL, encoding: .utf8) == externalDocument)
  }

  @Test
  func importedFormattingUsesOriginalFileDigestForFirstEdit() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.contentRoot = "content"
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let repositoryPath = "content/posts/imported-formatting.md"
    let originalDocument = """
      ---
      tags: [Swift, Local]
      slug: imported-formatting
      title: Imported formatting

      ---

      Original body
      """
    let destinationURL = rootURL.appendingPathComponent(repositoryPath)
    try FileManager.default.createDirectory(
      at: destinationURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try originalDocument.write(to: destinationURL, atomically: true, encoding: .utf8)

    let importer = LocalContentImportService(isContentIndexEnabled: false)
    var draft = try importer.parseProjectDocument(
      originalDocument,
      repositoryPath: repositoryPath,
      rootURL: rootURL,
      profile: profile
    )
    let originalDigest = ArticleDraft.repositoryDocumentDigest(originalDocument)
    #expect(draft.repositoryBinding?.projectFileContentDigest == originalDigest)
    #expect(
      draft.repositoryBinding?.projectFileRenderedContentDigest
        == draft.renderedRepositoryContentDigest(profile: profile)
    )
    #expect(
      draft.repositoryBinding?.projectFileContentDigest
        != draft.repositoryBinding?.projectFileRenderedContentDigest)

    draft.bodyMarkdown = "Original body\n\nFirst editor change"
    let result = try SiteDraftFileStore().write(draft: draft, profile: profile)

    #expect(result.writtenPaths == [repositoryPath])
    #expect(try String(contentsOf: destinationURL, encoding: .utf8).contains("First editor change"))
  }

  @Test
  func importedDocumentWithRemoteRevisionStillUsesExactLocalBytes() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let path = "content/posts/revision-import.md"
    let document = "---\ntitle: Revision import\nslug: revision-import\n\n---\n\nOriginal body\n"
    let url = rootURL.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try document.write(to: url, atomically: true, encoding: .utf8)
    let result = LocalContentImportService().importDraft(
      document: document, repositoryPath: path,
      profile: profile, repositorySHA: String(repeating: "a", count: 40))
    var draft = try #require(result.importedDrafts.first)
    #expect(
      draft.repositoryBinding?.projectFileContentDigest
        == ArticleDraft.repositoryDocumentDigest(document))
    draft.bodyMarkdown = "Edited body"
    _ = try SiteDraftFileStore().write(draft: draft, profile: profile)
    #expect(try String(contentsOf: url, encoding: .utf8).contains("Edited body"))
    try "Unreviewed external edit".write(to: url, atomically: true, encoding: .utf8)
    #expect(throws: SiteDraftFileStoreError.projectFileChangedExternally(path)) {
      try SiteDraftFileStore().write(draft: draft, profile: profile)
    }
  }

  @Test
  func exactCurrentDocumentRepairsStaleBaselineWithoutRewriting() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    var draft = ArticleDraft.empty(profile: profile)
    draft.slug = "already-written"
    draft.bodyMarkdown = "The write completed before its baseline was persisted."
    let repositoryPath = profile.markdownPath(for: draft)
    let destinationURL = rootURL.appendingPathComponent(repositoryPath)
    let intendedDocument = FrontMatterRenderer().renderDocument(draft: draft, profile: profile)
    try FileManager.default.createDirectory(
      at: destinationURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try intendedDocument.write(to: destinationURL, atomically: true, encoding: .utf8)
    draft.recordProjectFile(
      profile: profile,
      repositoryPath: repositoryPath,
      renderedContentDigest: String(repeating: "0", count: 64)
    )

    let result = try SiteDraftFileStore().write(draft: draft, profile: profile)

    #expect(result.repositoryPath == repositoryPath)
    #expect(result.writtenPaths.isEmpty)
    #expect(try String(contentsOf: destinationURL, encoding: .utf8) == intendedDocument)
  }

  @Test
  func refusesPathMoveWhenAnotherFileAlreadyUsesDestination() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try makeGitMarker(at: rootURL)
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    var draft = ArticleDraft.empty(profile: profile)
    draft.slug = "before-collision"
    let fileStore = SiteDraftFileStore()

    let firstResult = try fileStore.write(draft: draft, profile: profile)
    let oldURL = rootURL.appendingPathComponent(firstResult.repositoryPath)
    let baselineDocument = try String(contentsOf: oldURL, encoding: .utf8)
    draft.recordProjectFile(
      profile: profile,
      repositoryPath: firstResult.repositoryPath,
      renderedContentDigest: ArticleDraft.repositoryDocumentDigest(baselineDocument)
    )
    draft.slug = "occupied-destination"
    let destinationPath = profile.markdownPath(for: draft)
    let destinationURL = rootURL.appendingPathComponent(destinationPath)
    try FileManager.default.createDirectory(
      at: destinationURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let externalDocument = "Existing destination owned by another tool"
    try externalDocument.write(to: destinationURL, atomically: true, encoding: .utf8)

    #expect(throws: SiteDraftFileStoreError.projectFileChangedExternally(destinationPath)) {
      try fileStore.write(draft: draft, profile: profile)
    }
    #expect(FileManager.default.fileExists(atPath: oldURL.path))
    #expect(try String(contentsOf: destinationURL, encoding: .utf8) == externalDocument)
  }

  @Test
  func neverWritesGeneralDraftIntoProject() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    let draft = ArticleDraft.emptyGeneralDraft(editingProfile: profile)

    #expect(throws: SiteDraftFileStoreError.generalDraftCannotBeWritten) {
      try SiteDraftFileStore().write(draft: draft, profile: profile)
    }
    let contents = try FileManager.default.contentsOfDirectory(atPath: rootURL.path)
    #expect(contents.isEmpty)
  }

  @Test
  func refusesSiteDraftWriteOutsideGitRepository() throws {
    let rootURL = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    var draft = ArticleDraft.empty(profile: profile)
    draft.slug = "must-not-write"

    #expect(throws: LocalPublishPreviewError.self) {
      try SiteDraftFileStore().write(draft: draft, profile: profile)
    }
    #expect(
      !FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent(profile.markdownPath(for: draft)).path
      )
    )
  }

  private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("site-draft-file-store-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeGitMarker(at rootURL: URL) throws {
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
  }
}

struct SiteDraftFileStoreImageTests {
  @Test
  func savesManagedImageWithMarkdownAndPreservesImageOnBodyEditsAndRetries() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "Synthetic inline ![test](\(image.relativePublishPath)) image"
    let store = f.store()
    let result = try store.write(draft: draft, profile: f.profile)
    #expect(Set(result.writtenPaths) == [f.profile.markdownPath(for: draft), image.repositoryPath])
    let imageURL = f.root.appendingPathComponent(image.repositoryPath)
    #expect(try Data(contentsOf: imageURL) == Fixture.bytes)
    let attributes = try FileManager.default.attributesOfItem(atPath: imageURL.path)
    #expect(try store.write(draft: draft, profile: f.profile).writtenPaths.isEmpty)
    draft.bodyMarkdown += "\n\nSynthetic body edit"
    let edited = try store.write(draft: draft, profile: f.profile)
    #expect(edited.writtenPaths == [result.repositoryPath])
    let after = try FileManager.default.attributesOfItem(atPath: imageURL.path)
    #expect(after[.systemFileNumber] as? NSNumber == attributes[.systemFileNumber] as? NSNumber)
    #expect(after[.modificationDate] as? Date == attributes[.modificationDate] as? Date)
    #expect(
      try String(contentsOf: f.root.appendingPathComponent(result.repositoryPath), encoding: .utf8)
        .contains("Synthetic body edit"))
  }

  @Test
  func legacyZolaProfileSavesGalleryLayoutImageAtBoundSourcePath() throws {
    var f = try Fixture(siteKind: .zola)
    f.profile.markdownPathPattern =
      SiteProfile.defaultPublishingDefaults(for: .zola).markdownPathPattern
    defer { f.remove() }
    var draft = f.draft()
    let path = "content/gallery/synthetic-album/index.md"
    draft.importedFrontMatter = .init(rawBlock: "+++\n+++", syntax: .toml)
    let initial = FrontMatterRenderer().renderDocument(draft: draft, profile: f.profile)
    try f.write(Data(initial.utf8), to: path)
    draft.recordProjectFile(
      profile: f.profile, repositoryPath: path,
      renderedContentDigest: ArticleDraft.repositoryDocumentDigest(initial))
    let image = try f.image(for: draft, filename: "gallery image.webp")
    draft.attachments = [image]
    draft.bodyMarkdown =
      "<p align=\"center\"><img src=\"\(image.relativePublishPath)\" alt=\"test\" width=\"50%\"></p>"
    let result = try f.store().write(draft: draft, profile: f.profile)
    #expect(result.repositoryPath == path)
    #expect(image.repositoryPath == "static/gallery/synthetic-album/gallery image.webp")
    #expect(image.relativePublishPath == "/gallery/synthetic-album/gallery%20image.webp")
    #expect(
      try Data(contentsOf: f.root.appendingPathComponent(image.repositoryPath)) == Fixture.bytes)
  }

  @Test
  func identicalPreexistingImageAllowsFirstMarkdownSave() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    try f.write(Fixture.bytes, to: image.repositoryPath)
    let result = try f.store().write(draft: draft, profile: f.profile)
    #expect(result.writtenPaths == [f.profile.markdownPath(for: draft)])
  }

  @Test
  func differingImageStopsMarkdownAndPreservesExternalBytes() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    let external = Data("External image bytes".utf8)
    try f.write(external, to: image.repositoryPath)
    #expect(throws: SiteDraftFileStoreError.projectFileChangedExternally(image.repositoryPath)) {
      try f.store().write(draft: draft, profile: f.profile)
    }
    #expect(!f.exists(f.profile.markdownPath(for: draft)))
    #expect(try Data(contentsOf: f.root.appendingPathComponent(image.repositoryPath)) == external)
  }

  @Test
  func imageChangedAfterFirstSaveStopsLaterBodyEdit() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    let store = f.store()
    let first = try store.write(draft: draft, profile: f.profile)
    let original = try Data(contentsOf: f.root.appendingPathComponent(first.repositoryPath))
    try f.write(Data("External image edit".utf8), to: image.repositoryPath)
    draft.bodyMarkdown += "\n\nPending body edit"
    #expect(throws: SiteDraftFileStoreError.projectFileChangedExternally(image.repositoryPath)) {
      try store.write(draft: draft, profile: f.profile)
    }
    #expect(try Data(contentsOf: f.root.appendingPathComponent(first.repositoryPath)) == original)
  }

  @Test
  func missingManagedSourceStopsBeforeMarkdownWrites() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    try FileManager.default.removeItem(atPath: try #require(image.sourceFilePath))
    #expect(throws: LocalPublishPreviewError.self) {
      try f.store().write(draft: draft, profile: f.profile)
    }
    #expect(!f.exists(f.profile.markdownPath(for: draft)))
  }

  @Test
  func unreferencedAndCodeExampleAttachmentsAreNotCopied() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown =
      "```markdown\n![example](\(image.relativePublishPath))\n```\n\n`![example](\(image.relativePublishPath))`"
    try FileManager.default.removeItem(atPath: try #require(image.sourceFilePath))
    let result = try f.store().write(draft: draft, profile: f.profile)
    #expect(result.writtenPaths == [f.profile.markdownPath(for: draft)])
    #expect(!f.exists(image.repositoryPath))
  }

  @Test
  func legacyCustomVideoAndUnmanagedAttachmentsStayMarkdownOnly() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    var legacy = try f.image(for: draft)
    legacy.repositoryPath = "static/images/2026/old.webp"
    legacy.relativePublishPath = "/images/2026/old.webp"
    var custom = try f.image(for: draft, filename: "custom.webp")
    custom.repositoryPath = "static/custom/custom.webp"
    custom.relativePublishPath = "/custom/custom.webp"
    let video = try f.image(for: draft, filename: "movie.mp4")
    let document = try f.image(for: draft, filename: "document.pdf")
    var unmanaged = try f.image(for: draft, filename: "unmanaged.webp")
    unmanaged.sourceFilePath = f.base.appendingPathComponent("external.webp").path
    draft.attachments = [legacy, custom, video, document, unmanaged]
    draft.bodyMarkdown = draft.attachments.map { "![test](\($0.relativePublishPath))" }.joined(
      separator: "\n")
    let result = try f.store().write(draft: draft, profile: f.profile)
    #expect(result.writtenPaths == [f.profile.markdownPath(for: draft)])
    for attachment in draft.attachments { #expect(!f.exists(attachment.repositoryPath)) }
  }

  @Test
  func explicitJinfangProfileDoesNotCopyIntoUnrecognizedProject() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    try FileManager.default.removeItem(at: f.root.appendingPathComponent("package.json"))
    let result = try f.store().write(draft: draft, profile: f.profile)
    #expect(result.writtenPaths == [f.profile.markdownPath(for: draft)])
    #expect(!f.exists(image.repositoryPath))
  }

  @Test
  func staleMarkdownRepairRequiresImagesToAlreadyMatch() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    let path = f.profile.markdownPath(for: draft)
    let intended = FrontMatterRenderer().renderDocument(draft: draft, profile: f.profile)
    try f.write(Data(intended.utf8), to: path)
    draft.recordProjectFile(
      profile: f.profile, repositoryPath: path,
      renderedContentDigest: String(repeating: "0", count: 64))
    #expect(throws: SiteDraftFileStoreError.projectFileChangedExternally(path)) {
      try f.store().write(draft: draft, profile: f.profile)
    }
    #expect(!f.exists(image.repositoryPath))
    try f.write(Fixture.bytes, to: image.repositoryPath)
    #expect(try f.store().write(draft: draft, profile: f.profile).writtenPaths.isEmpty)
  }

  @Test
  func changedMarkdownBaselineNeverCopiesPendingImage() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let store = f.store()
    let first = try store.write(draft: draft, profile: f.profile)
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    try f.write(Data("External edit".utf8), to: first.repositoryPath)
    #expect(throws: SiteDraftFileStoreError.projectFileChangedExternally(first.repositoryPath)) {
      try store.write(draft: draft, profile: f.profile)
    }
    #expect(!f.exists(image.repositoryPath))
  }

  @Test
  func preservedImageChangedDuringTransactionRollsBackMarkdown() throws {
    let f = try Fixture()
    defer { f.remove() }
    var draft = f.draft()
    let image = try f.image(for: draft)
    draft.attachments = [image]
    draft.bodyMarkdown = "![test](\(image.relativePublishPath))"
    let first = try f.store().write(draft: draft, profile: f.profile)
    let original = try Data(contentsOf: f.root.appendingPathComponent(first.repositoryPath))
    draft.bodyMarkdown += "\n\nPending body edit"
    let package = PublishPackageBuilder().build(draft: draft, profile: f.profile)
    let service = LocalPublishPreviewService()
    let preview = service.preview(package: package, rootURL: f.root)
    let externalImage = Data("Concurrent external image change".utf8)
    #expect(throws: LocalPublishPreviewError.previewOutdated(image.repositoryPath)) {
      try service.withRepositoryWriteLock(at: f.root, profile: f.profile) {
        try service.writeAfterRecoveryWhileLocked(
          package: package, rootURL: f.root, preview: preview, preservingUnchangedImages: true,
          afterDestinationIsolation: { target in
            if target.lastPathComponent.hasSuffix(".md") {
              try f.write(externalImage, to: image.repositoryPath)
            }
          })
      }
    }
    #expect(try Data(contentsOf: f.root.appendingPathComponent(first.repositoryPath)) == original)
    #expect(
      try Data(contentsOf: f.root.appendingPathComponent(image.repositoryPath)) == externalImage)
  }

  private struct Fixture {
    static let bytes = Data("Synthetic image bytes".utf8)
    let base: URL
    let root: URL
    let managedRoot: URL
    var profile: SiteProfile

    init(siteKind: SiteKind = .jinfang) throws {
      base = FileManager.default.temporaryDirectory.appendingPathComponent(
        "site-draft-images-\(UUID().uuidString)", isDirectory: true)
      root = base.appendingPathComponent("site", isDirectory: true)
      managedRoot = base.appendingPathComponent("ManagedAttachments", isDirectory: true)
      var configured = SiteProfile.defaultProfile
      configured.localRepositoryRootPath = root.path
      configured.siteKind = siteKind
      configured.contentRoot = "content"
      configured.assetRoot = "static"
      configured.markdownPathPattern = "content/posts/{slug}.md"
      configured.imagePathPattern = "static/images/{year}/{filename}"
      configured.publicImagePathPattern = "/images/{year}/{filename}"
      profile = configured
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
      try write(
        Data(
          #"{"name":"jinfang-site","scripts":{"build":"bash ./build.sh","dev":"node ./engine/dev.mjs","check":"bash ./scripts/check.sh","verify":"node ./scripts/verify-site.mjs public"}}"#
            .utf8), to: "package.json")
      for path in ["build.sh", "engine/build.mjs", "engine/dev.mjs"] {
        try write(Data("synthetic marker".utf8), to: path)
      }
    }

    func draft() -> ArticleDraft {
      var draft = ArticleDraft.empty(profile: profile)
      draft.title = "Synthetic attachment test"
      draft.slug = "synthetic-article"
      return draft
    }

    func image(for draft: ArticleDraft, filename: String = "test.webp") throws -> DraftAttachment {
      let id = UUID()
      let directory = managedRoot.appendingPathComponent(
        id.uuidString.lowercased(), isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let source = directory.appendingPathComponent(filename)
      try Self.bytes.write(to: source)
      let paths = try #require(profile.jinfangDefaultImagePaths(filename: filename, draft: draft))
      return DraftAttachment(
        id: id, originalFilename: filename, relativePublishPath: paths.publicPath,
        repositoryPath: paths.repositoryPath, byteSize: Int64(Self.bytes.count),
        sourceFilePath: source.path)
    }

    func write(_ bytes: Data, to path: String) throws {
      let target = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try bytes.write(to: target)
    }
    func exists(_ path: String) -> Bool {
      FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }
    func store() -> SiteDraftFileStore { SiteDraftFileStore(managedAttachmentRootURL: managedRoot) }
    func remove() { try? FileManager.default.removeItem(at: base) }
  }
}
