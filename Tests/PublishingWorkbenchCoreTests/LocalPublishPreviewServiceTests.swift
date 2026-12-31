import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

private enum LocalPublishFixtureError: Error {
  case interrupted
  case timedOut
}

private final class LocalPublishAccessObserver: FileManager {
  let rootOpened = DispatchSemaphore(value: 0)
  let journalOpened = DispatchSemaphore(value: 0)
  private let root: URL
  private let journal: URL

  init(root: URL, journal: URL) {
    self.root = root
    self.journal = journal
    super.init()
  }

  override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
    if path == root.path { rootOpened.signal() }
    return try super.attributesOfItem(atPath: path)
  }

  override func fileExists(atPath path: String) -> Bool {
    if path == journal.path { journalOpened.signal() }
    return super.fileExists(atPath: path)
  }
}

private final class LocalPublishJournalRemovalFailure: FileManager {
  private let journal: URL

  init(journal: URL) {
    self.journal = journal
    super.init()
  }

  override func removeItem(at url: URL) throws {
    if url.path == journal.path { throw LocalPublishFixtureError.interrupted }
    try super.removeItem(at: url)
  }
}

final class LocalPublishPreviewServiceTests: XCTestCase {
  private let transactionStateDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("RepoPressPublishState-\(UUID().uuidString)", isDirectory: true)

  override func setUpWithError() throws {
    try super.setUpWithError()
    try FileManager.default.createDirectory(
      at: transactionStateDirectory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: transactionStateDirectory)
    try super.tearDownWithError()
  }

  private func makeService(fileManager: FileManager = .default) -> LocalPublishPreviewService {
    LocalPublishPreviewService(
      fileManager: fileManager, transactionStateDirectory: transactionStateDirectory)
  }

  func testStableFileResourceIdentifierDoesNotUseRandomizedHashing() {
    XCTAssertEqual(stableLocalPublishFileIdentifier(NSNumber(value: 42)), 42)
    XCTAssertEqual(
      stableLocalPublishFileIdentifier(Data("resource-id".utf8)),
      0x8D2C_84EB_1C1F_BB8B
    )
    XCTAssertNotEqual(
      stableLocalPublishFileIdentifier(Data("resource-id".utf8)),
      stableLocalPublishFileIdentifier(Data("other-resource-id".utf8))
    )
    XCTAssertEqual(stableLocalPublishFileIdentifier(NSObject()), 0)
  }

  func testPreviewReportsModifiedMarkdownFile() throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"

    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Updated",
      slug: "existing",
      draft: false,
      bodyMarkdown: "Updated body that should produce a modified file."
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)

    let preview = makeService().preview(package: package, profile: profile)
    let markdownDiff = try XCTUnwrap(preview.fileDiffs.first(where: { $0.kind == .markdown }))

    XCTAssertEqual(markdownDiff.status, .modified)
    XCTAssertTrue(markdownDiff.lineDiff?.contains("-old content") == true)
    XCTAssertTrue(markdownDiff.lineDiff?.contains("+title = \"Updated\"") == true)
  }

  func testPreviewShowsChangesToTheExactUnicodeSpellingOfMarkdown() throws {
    let root = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(root)
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let old = "Caf\u{e9}"
    let new = "Cafe\u{301}"
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Accent", slug: "existing", draft: false, bodyMarkdown: new)
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)
    let content = try XCTUnwrap(package.files.first(where: { $0.kind == .markdown })?.content)
    let previous = content.replacingOccurrences(of: new, with: old, options: .literal)
    XCTAssertEqual(previous, content)
    XCTAssertNotEqual(Data(previous.utf8), Data(content.utf8))
    let url = root.appendingPathComponent(package.markdownPath)
    try Data(previous.utf8).write(to: url)
    let result = makeService().preview(package: package, profile: profile)
    let diff = try XCTUnwrap(result.fileDiffs.first { $0.kind == .markdown })
    XCTAssertEqual(diff.status, .modified)
    let lines = Data(try XCTUnwrap(diff.lineDiff).utf8)
    XCTAssertNotNil(lines.range(of: Data(("-" + old).utf8)))
    XCTAssertNotNil(lines.range(of: Data(("+" + new).utf8)))
  }

  func testPreviewBlocksUnreadableExistingMarkdownInsteadOfTreatingItAsEmpty() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let invalidUTF8 = Data([0xFF, 0xFE, 0xFD])
    try invalidUTF8.write(to: destinationURL)
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/existing.md",
          content: "replacement content"
        )
      ]
    )
    let service = makeService()

    let preview = service.preview(package: package, rootURL: rootURL)
    let diff = try XCTUnwrap(preview.fileDiffs.first)

    XCTAssertEqual(diff.status, .modified)
    XCTAssertNil(diff.lineDiff)
    XCTAssertNil(diff.baselineState)
    XCTAssertTrue(
      preview.issues.contains {
        $0.severity == .error
          && $0.title == "无法读取现有 Markdown 文件"
          && $0.field == "repositoryPath"
      })
    XCTAssertThrowsError(try service.write(preview: preview, rootURL: rootURL)) { error in
      guard case .invalidPreview("content/posts/existing.md")? = error as? LocalPublishPreviewError
      else {
        return XCTFail("Expected invalidPreview, got \(error)")
      }
    }
    XCTAssertEqual(try Data(contentsOf: destinationURL), invalidUTF8)
  }

  func testPreviewUsesStoredRepositoryPath() throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = rootURL.path
    profile.markdownPathPattern = "content/posts/{slug}.md"

    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Updated",
      slug: "existing",
      draft: false,
      bodyMarkdown: "Updated body that should produce a modified file."
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)

    let preview = makeService().preview(package: package, profile: profile)

    XCTAssertTrue(preview.issues.isEmpty)
    XCTAssertEqual(preview.fileDiffs.first(where: { $0.kind == .markdown })?.status, .modified)
  }

  func testPreviewDiffCollapsesLongUnchangedRegions() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/large.md")
    let oldLines = (0..<200).map { "line-\($0)" }
    var newLines = oldLines
    newLines[100] = "changed-line"
    try oldLines.joined(separator: "\n").write(
      to: destinationURL, atomically: true, encoding: .utf8)
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/large.md",
          content: newLines.joined(separator: "\n")
        )
      ]
    )

    let preview = makeService().preview(package: package, rootURL: rootURL)
    let lineDiff = try XCTUnwrap(preview.fileDiffs.first?.lineDiff)

    XCTAssertTrue(lineDiff.contains("-line-100"))
    XCTAssertTrue(lineDiff.contains("+changed-line"))
    XCTAssertTrue(lineDiff.contains("unchanged line(s)"))
    XCTAssertLessThan(lineDiff.components(separatedBy: "\n").count, 20)
  }

  func testPreviewAsyncMatchesSynchronousPreview() async throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"

    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Async Preview",
      slug: "existing",
      draft: false,
      bodyMarkdown: "Updated body that should produce the same preview off the caller's executor."
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)
    let service = makeService()

    let synchronousPreview = service.preview(package: package, profile: profile)
    let asynchronousPreview = await service.previewAsync(package: package, profile: profile)

    assertEquivalentPreview(asynchronousPreview, synchronousPreview)
  }

  func testPreviewAsyncMatchesSynchronousPreviewForUnsafeAndMissingFiles() async throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    let package = publishPackage(
      files: [
        .init(kind: .markdown, repositoryPath: "../outside.md", content: "must not escape"),
        .init(
          kind: .image,
          repositoryPath: "images/missing.jpg",
          sourceFilePath: rootURL.appendingPathComponent("does-not-exist.jpg").path
        ),
      ]
    )
    let service = makeService()

    let synchronousPreview = service.preview(package: package, profile: profile)
    let asynchronousPreview = await service.previewAsync(package: package, profile: profile)

    assertEquivalentPreview(asynchronousPreview, synchronousPreview)
    XCTAssertEqual(asynchronousPreview.fileDiffs.map(\.status), [.unsafePath, .missingSource])
  }

  func testPreviewAsyncMatchesSynchronousPreviewWhenRepositoryIsMissing() async {
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = ""
    let package = publishPackage(
      files: [.init(kind: .markdown, repositoryPath: "content/posts/test.md", content: "test")]
    )
    let service = makeService()

    let synchronousPreview = service.preview(package: package, profile: profile)
    let asynchronousPreview = await service.previewAsync(package: package, profile: profile)

    assertEquivalentPreview(asynchronousPreview, synchronousPreview)
    XCTAssertEqual(asynchronousPreview.fileDiffs.first?.status, .unsafePath)
    XCTAssertEqual(asynchronousPreview.issues.first?.field, "repository")
  }

  func testWritePackageCreatesMarkdownFileInsideRepository() throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"

    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "New Draft",
      slug: "new-draft",
      draft: false,
      bodyMarkdown: "New body that should be written to the repository."
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)

    let written = try makeService().write(package: package, profile: profile)
    let targetURL = rootURL.appendingPathComponent("content/posts/new-draft.md")
    let content = try String(contentsOf: targetURL, encoding: .utf8)

    XCTAssertEqual(written, ["content/posts/new-draft.md"])
    XCTAssertTrue(content.contains("title = \"New Draft\""))
  }

  func testWritePackageAsyncCreatesMarkdownFileInsideRepository() async throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"

    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Async Draft",
      slug: "async-draft",
      draft: false,
      bodyMarkdown: "New body that should be written outside the main actor."
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)

    let written = try await makeService().writeAsync(
      package: package, profile: profile)
    let targetURL = rootURL.appendingPathComponent("content/posts/async-draft.md")
    let content = try String(contentsOf: targetURL, encoding: .utf8)

    XCTAssertEqual(written, ["content/posts/async-draft.md"])
    XCTAssertTrue(content.contains("title = \"Async Draft\""))
  }

  func testProfileWriteRejectsDirectoryWithoutGitBeforeCreatingContentOrTransaction() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacNonGitWrite-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/rejected.md",
          content: "must not be written"
        )
      ]
    )
    let service = makeService()

    XCTAssertThrowsError(try service.write(package: package, profile: profile)) { error in
      guard case .notGitRepositoryRoot(let path)? = error as? LocalPublishPreviewError,
        path == rootURL.path
      else {
        return XCTFail("Expected notGitRepositoryRoot, got \(error)")
      }
    }
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent("content/posts/rejected.md").path
      )
    )
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: service.localPublishTransactionURL(for: rootURL).path
      )
    )
    XCTAssertFalse(
      (try FileManager.default.contentsOfDirectory(atPath: rootURL.path))
        .contains { $0.hasPrefix(".repopress-local-publish-rollback-") }
    )
  }

  func testPathMigrationPreviewAndWriteCreateNewFileAndDeleteOldFile() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Moved Draft",
      slug: "moved-draft",
      draft: false,
      bodyMarkdown: "Updated body for the moved draft lifecycle test.",
      repositoryPath: "content/posts/existing.md",
      repositorySHA: "old-remote-sha"
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)
    let service = makeService()

    let preview = service.preview(package: package, profile: profile)

    XCTAssertEqual(preview.fileDiffs.map(\.status), [.added, .deleted])
    XCTAssertTrue(preview.fileDiffs[1].lineDiff?.contains("-old content") == true)

    let changedPaths = try service.write(package: package, profile: profile)

    XCTAssertEqual(changedPaths, ["content/posts/moved-draft.md", "content/posts/existing.md"])
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent("content/posts/moved-draft.md").path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent("content/posts/existing.md").path))
  }

  func testProtectedWriteRejectsExternalModificationAfterPreview() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/existing.md",
          content: "publisher content"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    guard case .fileDigest(_)? = preview.fileDiffs.first?.baselineState else {
      return XCTFail("Expected the preview to record the existing file digest")
    }
    try "external editor content".write(to: destinationURL, atomically: true, encoding: .utf8)

    XCTAssertThrowsError(try service.write(preview: preview, rootURL: rootURL)) { error in
      guard case .previewOutdated("content/posts/existing.md")? = error as? LocalPublishPreviewError
      else {
        return XCTFail("Expected previewOutdated, got \(error)")
      }
    }
    XCTAssertEqual(
      try String(contentsOf: destinationURL, encoding: .utf8),
      "external editor content"
    )
  }

  func testProtectedWriteRejectsFileCreatedAfterPreview() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/new-after-preview.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/new-after-preview.md",
          content: "publisher content"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    XCTAssertEqual(preview.fileDiffs.first?.baselineState, .missing)
    try "external new file".write(to: destinationURL, atomically: true, encoding: .utf8)

    XCTAssertThrowsError(try service.write(preview: preview, rootURL: rootURL)) { error in
      guard
        case .previewOutdated("content/posts/new-after-preview.md")? = error
          as? LocalPublishPreviewError
      else {
        return XCTFail("Expected previewOutdated, got \(error)")
      }
    }
    XCTAssertEqual(try String(contentsOf: destinationURL, encoding: .utf8), "external new file")
  }

  func testProtectedWriteAcceptsUnchangedPreviewBaseline() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/existing.md",
          content: "publisher content"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)

    XCTAssertEqual(
      try service.write(preview: preview, rootURL: rootURL),
      ["content/posts/existing.md"]
    )
    XCTAssertEqual(try String(contentsOf: destinationURL, encoding: .utf8), "publisher content")
  }

  func testWriteWithEvidenceRejectsExistingMarkdownModifiedAfterFinalValidation() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/existing.md",
          content: "publisher content"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    let externalBytes = Data("late external markdown edit".utf8)
    var hookCalls = 0

    XCTAssertThrowsError(
      try service.writeWithEvidence(
        package: package,
        rootURL: rootURL,
        preview: preview,
        beforeDestinationIsolation: { url in
          hookCalls += 1
          try externalBytes.write(to: url, options: .atomic)
        },
        afterDestinationIsolation: nil
      )
    )
    XCTAssertEqual(hookCalls, 1)
    XCTAssertEqual(try Data(contentsOf: destinationURL), externalBytes)
  }

  func testWriteWithEvidenceRejectsFileCreatedAfterFinalValidation() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/late-created.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/late-created.md",
          content: "publisher content"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    XCTAssertEqual(preview.fileDiffs.first?.baselineState, .missing)
    let externalBytes = Data("late external creation".utf8)
    var hookCalls = 0

    XCTAssertThrowsError(
      try service.writeWithEvidence(
        package: package,
        rootURL: rootURL,
        preview: preview,
        beforeDestinationIsolation: { url in
          hookCalls += 1
          try externalBytes.write(to: url, options: .atomic)
        },
        afterDestinationIsolation: nil
      )
    )
    XCTAssertEqual(hookCalls, 1)
    XCTAssertEqual(try Data(contentsOf: destinationURL), externalBytes)
  }

  func testWriteWithEvidenceRejectsFileCreatedAfterDestinationIsolation() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/existing.md",
          content: "publisher content"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    let originalBytes = Data("old content\n".utf8)
    let externalBytes = Data("late isolated creation".utf8)
    var hookCalls = 0

    XCTAssertThrowsError(
      try service.writeWithEvidence(
        package: package,
        rootURL: rootURL,
        preview: preview,
        beforeDestinationIsolation: nil,
        afterDestinationIsolation: { url in
          hookCalls += 1
          try externalBytes.write(to: url, options: .atomic)
        }
      )
    )
    XCTAssertEqual(hookCalls, 1)
    XCTAssertEqual(try Data(contentsOf: destinationURL), externalBytes)
    let rollbackDirectories = try FileManager.default.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: [.isDirectoryKey]
    ).filter {
      $0.lastPathComponent.hasPrefix(".repopress-local-publish-rollback-")
    }
    XCTAssertTrue(
      rollbackDirectories.contains { directory in
        guard
          let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        else { return false }
        return files.compactMap { $0 as? URL }.contains { file in
          (try? Data(contentsOf: file)) == originalBytes
        }
      }
    )
  }

  func testWriteWithEvidenceDoesNotDeleteModificationBeforeDestinationIsolation() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          operation: .delete,
          repositoryPath: "content/posts/existing.md"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    let externalBytes = Data("late external delete edit".utf8)
    var hookCalls = 0

    XCTAssertThrowsError(
      try service.writeWithEvidence(
        package: package,
        rootURL: rootURL,
        preview: preview,
        beforeDestinationIsolation: { url in
          hookCalls += 1
          try externalBytes.write(to: url, options: .atomic)
        },
        afterDestinationIsolation: nil
      )
    )
    XCTAssertEqual(hookCalls, 1)
    XCTAssertEqual(try Data(contentsOf: destinationURL), externalBytes)
  }

  func testWriteWithEvidenceDoesNotDeleteLateExternalModification() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          operation: .delete,
          repositoryPath: "content/posts/existing.md"
        )
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    let externalBytes = Data("late external delete replacement".utf8)
    var hookCalls = 0

    XCTAssertThrowsError(
      try service.writeWithEvidence(
        package: package,
        rootURL: rootURL,
        preview: preview,
        beforeDestinationIsolation: nil,
        afterDestinationIsolation: { url in
          hookCalls += 1
          try externalBytes.write(to: url, options: .atomic)
        }
      )
    )
    XCTAssertEqual(hookCalls, 1)
    XCTAssertEqual(try Data(contentsOf: destinationURL), externalBytes)
  }

  func testWriteWithEvidenceAppliesNormalMultiFileTransaction() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("cover.jpg")
    try Data("image bytes".utf8).write(to: sourceURL)
    let package = publishPackage(
      files: [
        .init(
          kind: .markdown,
          repositoryPath: "content/posts/transaction.md",
          content: "publisher content"
        ),
        .init(
          kind: .image,
          repositoryPath: "images/cover.jpg",
          sourceFilePath: sourceURL.path
        ),
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)

    let written = try service.writeWithEvidence(
      package: package,
      rootURL: rootURL,
      preview: preview,
      beforeDestinationIsolation: nil,
      afterDestinationIsolation: nil
    )

    XCTAssertEqual(written.writtenPaths, ["content/posts/transaction.md", "images/cover.jpg"])
    XCTAssertEqual(
      try String(
        contentsOf: rootURL.appendingPathComponent("content/posts/transaction.md"),
        encoding: .utf8
      ),
      "publisher content"
    )
    XCTAssertEqual(
      try Data(contentsOf: rootURL.appendingPathComponent("images/cover.jpg")),
      Data("image bytes".utf8)
    )
  }

  func testConcurrentWritesAndAutosaveWaitForRollbackAcrossRepositoryAliases() throws {
    for usesAutosave in [false, true] {
      try verifyConcurrentWriteWaitsForRollback(usesAutosave: usesAutosave)
    }
  }

  private func verifyConcurrentWriteWaitsForRollback(usesAutosave: Bool) throws {
    let root = try makeRepositoryFixture()
    let otherRoot = try makeRepositoryFixture()
    let aliases = try temporaryDirectoryURL(prefix: "RepoPressPublishAliases")
    let parentAlias = aliases.appendingPathComponent("alias")
    let aliasedRoot = parentAlias.appendingPathComponent(root.lastPathComponent, isDirectory: true)
    try FileManager.default.createSymbolicLink(
      at: parentAlias, withDestinationURL: root.deletingLastPathComponent())

    let target = root.appendingPathComponent("content/posts/existing.md")
    let first = publishPackage(files: [
      .init(kind: .markdown, repositoryPath: "content/posts/existing.md", content: "interim bytes"),
      .init(kind: .markdown, repositoryPath: "pause.md", content: "interrupted second write"),
    ])
    let second = publishPackage(files: [
      .init(kind: .markdown, repositoryPath: "content/posts/existing.md", content: "final bytes")
    ])
    var profile = SiteProfile.defaultProfile
    profile.localRepositoryRootPath = aliasedRoot.path
    let aliasedProfile = profile
    var draft = ArticleDraft.empty(profile: profile)
    draft.title = "Autosave"
    draft.slug = "autosave"
    draft.bodyMarkdown = "Autosave content"
    let autosaveDraft = draft
    let service = makeService()
    let secondPreview = service.preview(package: second, profile: profile)
    let journal = service.localPublishTransactionURL(for: root)
    let aliasedJournal = service.localPublishTransactionURL(for: aliasedRoot)
    let observer = LocalPublishAccessObserver(root: aliasedRoot, journal: aliasedJournal)
    let otherService = makeService(fileManager: observer)
    let independentService = makeService()
    let firstPaused = DispatchSemaphore(value: 0)
    let releaseFirst = DispatchSemaphore(value: 0)
    let otherRepositoryFinished = DispatchSemaphore(value: 0)
    let group = DispatchGroup()
    defer {
      releaseFirst.signal()
      if group.wait(timeout: .now() + 10) == .success {
        for directory in [root, otherRoot, aliases] {
          try? FileManager.default.removeItem(at: directory)
        }
      } else {
        XCTFail("Repository writes did not finish")
      }
    }

    group.enter()
    DispatchQueue.global().async {
      defer { group.leave() }
      do {
        _ = try service.writeWithEvidence(
          package: first, rootURL: root,
          beforeDestinationIsolation: { destination in
            guard destination.lastPathComponent == "pause.md" else { return }
            firstPaused.signal()
            guard releaseFirst.wait(timeout: .now() + 8) == .success else {
              throw LocalPublishFixtureError.timedOut
            }
            throw LocalPublishFixtureError.interrupted
          })
        XCTFail("First writer should roll back after the injected interruption")
      } catch {
        XCTAssertEqual(error as? LocalPublishFixtureError, .interrupted)
      }
    }
    XCTAssertEqual(firstPaused.wait(timeout: .now() + 3), .success)
    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "interim bytes")
    let applyingJournal = try Data(contentsOf: journal)

    group.enter()
    Task.detached {
      defer { group.leave() }
      do {
        if usesAutosave {
          let result = try SiteDraftFileStore(previewService: otherService)
            .write(draft: autosaveDraft, profile: aliasedProfile)
          XCTAssertEqual(result.writtenPaths, [aliasedProfile.markdownPath(for: autosaveDraft)])
        } else {
          let written = try await otherService.writeAsync(
            preview: secondPreview, profile: aliasedProfile)
          XCTAssertEqual(written, ["content/posts/existing.md"])
        }
      } catch {
        XCTFail("Second writer should proceed after rollback: \(error)")
      }
    }

    XCTAssertEqual(observer.rootOpened.wait(timeout: .now() + 3), .success)
    group.enter()
    DispatchQueue.global().async {
      defer {
        otherRepositoryFinished.signal()
        group.leave()
      }
      do {
        let written = try independentService.write(package: second, rootURL: otherRoot)
        XCTAssertEqual(written, ["content/posts/existing.md"])
      } catch {
        XCTFail("Writing to the independent repository should succeed: \(error)")
      }
    }
    XCTAssertEqual(otherRepositoryFinished.wait(timeout: .now() + 3), .success)
    XCTAssertEqual(observer.journalOpened.wait(timeout: .now() + 0.25), .timedOut)
    XCTAssertEqual(try Data(contentsOf: journal), applyingJournal)
    XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "interim bytes")

    releaseFirst.signal()
    XCTAssertEqual(group.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(
      try String(contentsOf: target, encoding: .utf8),
      usesAutosave ? "old content\n" : "final bytes"
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("pause.md").path))
    if usesAutosave {
      let autosaveURL = root.appendingPathComponent(profile.markdownPath(for: draft))
      XCTAssertTrue(
        try String(contentsOf: autosaveURL, encoding: .utf8).contains("Autosave content"))
    }
  }

  func testDeleteOperationRejectsRepositorySymlink() throws {
    let rootURL = try makeRepositoryFixture()
    let outsideURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("PersonalSitePublisherMacDeleteOutside-\(UUID().uuidString).md")
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: outsideURL)
    }
    try "outside content".write(to: outsideURL, atomically: true, encoding: .utf8)
    let linkURL = rootURL.appendingPathComponent("content/posts/delete-link.md")
    try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: outsideURL)
    let package = publishPackage(
      files: [
        .init(kind: .markdown, operation: .delete, repositoryPath: "content/posts/delete-link.md")
      ]
    )

    let preview = makeService().preview(package: package, rootURL: rootURL)

    XCTAssertEqual(preview.fileDiffs.first?.status, .unsafePath)
    XCTAssertThrowsError(try makeService().write(package: package, rootURL: rootURL))
    XCTAssertEqual(try String(contentsOf: outsideURL, encoding: .utf8), "outside content")
  }

  func testPreviewRejectsUnsafeImageAttachmentPath() throws {
    let rootURL = try makeRepositoryFixture()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    let imageURL = rootURL.appendingPathComponent("source-cover.jpg")
    try "fake image".write(to: imageURL, atomically: true, encoding: .utf8)

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.markdownPathPattern = "content/posts/{slug}.md"
    let attachment = DraftAttachment(
      originalFilename: "cover.jpg",
      relativePublishPath: "/images/2026/cover.jpg",
      repositoryPath: "/tmp/cover.jpg",
      altText: "Cover image",
      sourceFilePath: imageURL.path
    )
    let draft = ArticleDraft(
      siteProfileID: profile.id,
      title: "Unsafe Image",
      slug: "unsafe-image",
      draft: false,
      bodyMarkdown: "Body with enough content for a publish package.",
      attachments: [attachment]
    )
    let package = PublishPackageBuilder().build(draft: draft, profile: profile)

    let preview = makeService().preview(package: package, profile: profile)
    let imageDiff = try XCTUnwrap(preview.fileDiffs.first(where: { $0.kind == .image }))

    XCTAssertEqual(imageDiff.status, .unsafePath)
    XCTAssertTrue(
      preview.issues.contains { $0.title == "发布路径不安全" && $0.message == "/tmp/cover.jpg" })
  }

  func testPreviewMarksIdenticalExistingImageAsUnchanged() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source-cover.jpg")
    let destinationDirectory = rootURL.appendingPathComponent("images", isDirectory: true)
    let destinationURL = destinationDirectory.appendingPathComponent("cover.jpg")
    try FileManager.default.createDirectory(
      at: destinationDirectory, withIntermediateDirectories: true)
    let imageData = Data("identical image bytes".utf8)
    try imageData.write(to: sourceURL)
    try imageData.write(to: destinationURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )

    let preview = makeService().preview(package: package, rootURL: rootURL)

    XCTAssertEqual(preview.fileDiffs.first?.status, .unchanged)
    XCTAssertTrue(preview.changedFileDiffs.isEmpty)
  }

  func testMediaPreviewRecordsSourceHashSizeAndFileIdentity() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source-cover.jpg")
    let sourceData = Data("source identity bytes".utf8)
    try sourceData.write(to: sourceURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )

    let preview = makeService().preview(package: package, rootURL: rootURL)
    let sourceState = try XCTUnwrap(preview.fileDiffs.first?.sourceState)

    XCTAssertEqual(sourceState.byteSize, Int64(sourceData.count))
    XCTAssertEqual(
      sourceState.sha256,
      try BoundedFileReader.sha256(
        at: sourceURL,
        maximumByteCount: WorkbenchFileReadLimits.maximumLocalPublishTrackedFileByteCount
      )
    )
    XCTAssertNotEqual(sourceState.fileIdentifier, 0)
  }

  func testProtectedMediaWriteRejectsSourceContentChangedAfterPreview() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source-cover.jpg")
    try Data("first image bytes".utf8).write(to: sourceURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    try Data("other image bytes".utf8).write(to: sourceURL)

    XCTAssertThrowsError(try service.write(preview: preview, rootURL: rootURL)) { error in
      guard case .sourcePreviewOutdated("images/cover.jpg")? = error as? LocalPublishPreviewError
      else {
        return XCTFail("Expected sourcePreviewOutdated, got \(error)")
      }
    }
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent("images/cover.jpg").path))
  }

  func testProtectedMediaWriteRejectsSameBytesFromDifferentFileIdentity() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("source-cover.jpg")
    let replacementURL = rootURL.appendingPathComponent("replacement-cover.jpg")
    let sourceData = Data("same image bytes".utf8)
    try sourceData.write(to: sourceURL)
    try sourceData.write(to: replacementURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    try FileManager.default.removeItem(at: sourceURL)
    try FileManager.default.moveItem(at: replacementURL, to: sourceURL)

    XCTAssertThrowsError(try service.write(preview: preview, rootURL: rootURL)) { error in
      guard case .sourcePreviewOutdated("images/cover.jpg")? = error as? LocalPublishPreviewError
      else {
        return XCTFail("Expected sourcePreviewOutdated, got \(error)")
      }
    }
  }

  func testProtectedMediaWriteRejectsSourceReplacedBySymlinkAfterPreview() throws {
    let rootURL = try makeRepositoryFixture()
    let outsideURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("PersonalSitePublisherMediaSource-\(UUID().uuidString).jpg")
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: outsideURL)
    }
    let sourceURL = rootURL.appendingPathComponent("source-cover.jpg")
    try Data("preview image bytes".utf8).write(to: sourceURL)
    try Data("outside image bytes".utf8).write(to: outsideURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )
    let service = makeService()
    let preview = service.preview(package: package, rootURL: rootURL)
    try FileManager.default.removeItem(at: sourceURL)
    try FileManager.default.createSymbolicLink(at: sourceURL, withDestinationURL: outsideURL)

    XCTAssertThrowsError(try service.write(preview: preview, rootURL: rootURL)) { error in
      guard case .unsafeSource("images/cover.jpg")? = error as? LocalPublishPreviewError else {
        return XCTFail("Expected unsafeSource, got \(error)")
      }
    }
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: rootURL.appendingPathComponent("images/cover.jpg").path))
  }

  func testDirectMediaWriteRejectsSymlinkSource() throws {
    let rootURL = try makeRepositoryFixture()
    let outsideURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("PersonalSitePublisherDirectMedia-\(UUID().uuidString).jpg")
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: outsideURL)
    }
    try Data("outside image bytes".utf8).write(to: outsideURL)
    let sourceURL = rootURL.appendingPathComponent("source-link.jpg")
    try FileManager.default.createSymbolicLink(at: sourceURL, withDestinationURL: outsideURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )

    XCTAssertThrowsError(try makeService().write(package: package, rootURL: rootURL)) { error in
      guard case .unsafeSource("images/cover.jpg")? = error as? LocalPublishPreviewError else {
        return XCTFail("Expected unsafeSource, got \(error)")
      }
    }
  }

  func testWriteRejectsRepositorySymlinkBeforeWritingOutsideRoot() throws {
    let rootURL = try makeRepositoryFixture()
    let outsideURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacOutside-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: outsideURL)
    }
    try FileManager.default.createDirectory(at: outsideURL, withIntermediateDirectories: true)
    try FileManager.default.removeItem(at: rootURL.appendingPathComponent("content"))
    try FileManager.default.createSymbolicLink(
      at: rootURL.appendingPathComponent("content"),
      withDestinationURL: outsideURL
    )

    let package = publishPackage(
      files: [
        .init(
          kind: .markdown, repositoryPath: "content/posts/escape.md", content: "must not escape")
      ]
    )
    let service = makeService()

    let preview = service.preview(package: package, rootURL: rootURL)
    XCTAssertEqual(preview.fileDiffs.first?.status, .unsafePath)
    XCTAssertThrowsError(try service.write(package: package, rootURL: rootURL))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: outsideURL.appendingPathComponent("posts/escape.md").path))
  }

  func testWriteRejectsSymlinkBeforeDeletingImageOutsideRoot() throws {
    let rootURL = try makeRepositoryFixture()
    let outsideURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacOutside-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: outsideURL)
    }
    try FileManager.default.createDirectory(at: outsideURL, withIntermediateDirectories: true)
    let sourceURL = rootURL.appendingPathComponent("source.jpg")
    try "replacement image".write(to: sourceURL, atomically: true, encoding: .utf8)
    let outsideImageURL = outsideURL.appendingPathComponent("cover.jpg")
    try "outside original".write(to: outsideImageURL, atomically: true, encoding: .utf8)
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("images"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: rootURL.appendingPathComponent("images/cover.jpg"),
      withDestinationURL: outsideImageURL
    )

    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )

    XCTAssertThrowsError(try makeService().write(package: package, rootURL: rootURL))
    XCTAssertEqual(try String(contentsOf: outsideImageURL, encoding: .utf8), "outside original")
  }

  func testWritePrevalidatesEveryDestinationBeforeChangingEarlierFiles() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let existingURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let sourceURL = rootURL.appendingPathComponent("source.jpg")
    try "replacement image".write(to: sourceURL, atomically: true, encoding: .utf8)
    try "not a directory".write(
      to: rootURL.appendingPathComponent("blocked"),
      atomically: true,
      encoding: .utf8
    )
    let package = publishPackage(
      files: [
        .init(kind: .markdown, repositoryPath: "content/posts/existing.md", content: "new content"),
        .init(kind: .image, repositoryPath: "blocked/image.jpg", sourceFilePath: sourceURL.path),
      ]
    )

    XCTAssertThrowsError(try makeService().write(package: package, rootURL: rootURL))
    XCTAssertEqual(try String(contentsOf: existingURL, encoding: .utf8), "old content\n")
  }

  func testWriteRecoversDurableInterruptedTransactionBeforeApplyingNextPublish() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let destinationURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let rollbackDirectory = rootURL.appendingPathComponent(
      ".repopress-local-publish-rollback-fixture",
      isDirectory: true
    )
    try FileManager.default.createDirectory(
      at: rollbackDirectory, withIntermediateDirectories: true)
    try Data("old content\n".utf8).write(
      to: rollbackDirectory.appendingPathComponent("0-backup")
    )
    try "partially applied content".write(
      to: destinationURL,
      atomically: true,
      encoding: .utf8
    )
    let service = makeService()
    let transaction = LocalPublishTransaction(
      phase: .applying,
      rollbackDirectoryPath: rollbackDirectory.path,
      entries: [
        LocalPublishTransactionEntry(
          repositoryPath: "content/posts/existing.md",
          backupFileName: "0-backup",
          originalState: try localPublishFileState(
            at: rollbackDirectory.appendingPathComponent("0-backup"), fileManager: .default),
          intendedState: try localPublishFileState(at: destinationURL, fileManager: .default)
        )
      ]
    )
    let transactionURL = service.localPublishTransactionURL(for: rootURL)
    try JSONEncoder().encode(transaction).write(to: transactionURL, options: .atomic)

    let package = publishPackage(files: [
      .init(
        kind: .markdown,
        repositoryPath: "content/posts/existing.md",
        content: "final published content"
      )
    ])
    let preview = service.preview(package: package, rootURL: rootURL)
    XCTAssertTrue(
      preview.issues.contains {
        $0.severity == .warning && $0.title == "发现未完成的本地发布事务"
      })
    _ = try service.write(package: package, rootURL: rootURL)

    XCTAssertEqual(
      try String(contentsOf: destinationURL, encoding: .utf8),
      "final published content"
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: transactionURL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: rollbackDirectory.path))
  }

  func testTerminalJournalCleanupRetriesAfterBackupsAreGone() throws {
    for rollsBack in [false, true] {
      let root = try makeRepositoryFixture()
      defer { try? FileManager.default.removeItem(at: root) }
      let repositoryPath = "content/posts/existing.md"
      let target = root.appendingPathComponent(repositoryPath)
      let retryService = makeService()
      let journal = retryService.localPublishTransactionURL(for: root)
      let interruptedService = makeService(
        fileManager: LocalPublishJournalRemovalFailure(journal: journal))
      let package = publishPackage(files: [
        .init(kind: .markdown, repositoryPath: repositoryPath, content: "published bytes"),
        .init(kind: .markdown, repositoryPath: "pause.md", content: "second file"),
      ])
      XCTAssertThrowsError(
        try interruptedService.writeWithEvidence(
          package: package, rootURL: root,
          beforeDestinationIsolation: { destination in
            if rollsBack && destination.lastPathComponent == "pause.md" {
              throw LocalPublishFixtureError.interrupted
            }
          })
      )

      let transaction = try JSONDecoder().decode(
        LocalPublishTransaction.self, from: Data(contentsOf: journal))
      XCTAssertEqual(transaction.phase, rollsBack ? .rolledBack : .committed)
      XCTAssertEqual(transaction.entries.first?.backupFileName, "0-backup")
      XCTAssertFalse(FileManager.default.fileExists(atPath: transaction.rollbackDirectoryPath))
      XCTAssertEqual(
        try String(contentsOf: target, encoding: .utf8),
        rollsBack ? "old content\n" : "published bytes"
      )
      try Data("later user edit".utf8).write(to: target)
      try retryService.recoverInterruptedTransaction(at: root)
      try retryService.recoverInterruptedTransaction(at: root)
      XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
      XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "later user edit")
    }
  }

  func testRecoveryPreservesSaveBetweenValidationAndIsolationOrRestore() throws {
    for afterIsolation in [false, true] {
      for originallyExisted in [false, true] {
        let root = try makeRepositoryFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("article.md")
        let archive = root.appendingPathComponent(".repopress-local-publish-rollback-race")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let backup = archive.appendingPathComponent("0-backup")
        if originallyExisted { try Data("original".utf8).write(to: backup) }
        try Data("published".utf8).write(to: target)
        let service = makeService()
        let journal = service.localPublishTransactionURL(for: root)
        try service.persistLocalPublishTransaction(
          LocalPublishTransaction(
            phase: .applying, rollbackDirectoryPath: archive.path,
            entries: [
              .init(
                repositoryPath: "article.md", backupFileName: originallyExisted ? "0-backup" : nil,
                originalState: try localPublishFileState(at: backup, fileManager: .default),
                intendedState: try localPublishFileState(at: target, fileManager: .default)
              )
            ]
          ), at: journal
        )
        let externalSave: (URL) throws -> Void = {
          try Data("concurrent user edit".utf8).write(to: $0, options: .atomic)
        }
        do {
          try service.recoverInterruptedTransaction(
            at: root,
            beforeDestinationIsolation: afterIsolation ? nil : externalSave,
            afterDestinationIsolation: afterIsolation ? externalSave : nil
          )
          XCTAssertTrue(afterIsolation && !originallyExisted)
        } catch {
          XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "concurrent user edit")
      }
    }
  }

  func testRecoveryKeepsInterruptedIsolationEvidenceEvenWhenTargetLooksRestored() throws {
    let root = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appendingPathComponent(".repopress-local-publish-rollback-isolated")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    let isolated = archive.appendingPathComponent("recovery-current-interrupted")
    try Data("unverified user edit".utf8).write(to: isolated)
    let service = makeService()
    let journal = service.localPublishTransactionURL(for: root)
    try service.persistLocalPublishTransaction(
      LocalPublishTransaction(
        phase: .applying, rollbackDirectoryPath: archive.path,
        entries: [
          .init(
            repositoryPath: "new.md", backupFileName: nil,
            originalState: .missing, intendedState: .missing
          )
        ]
      ), at: journal
    )
    XCTAssertThrowsError(try service.recoverInterruptedTransaction(at: root))
    XCTAssertEqual(try String(contentsOf: isolated, encoding: .utf8), "unverified user edit")
    XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
  }

  func testRecoveryPreservesExternalEditsAndKeepsEvidence() throws {
    for legacy in [false, true] {
      for originallyExisted in [false, true] {
        let root = try makeRepositoryFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("article.md")
        let archive = root.appendingPathComponent(".repopress-local-publish-rollback-conflict")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let backup = archive.appendingPathComponent("0-backup")
        if originallyExisted { try Data("original".utf8).write(to: backup) }
        try Data("interrupted publish".utf8).write(to: target)
        let intended = try localPublishFileState(at: target, fileManager: .default)
        let original = try localPublishFileState(at: backup, fileManager: .default)
        let service = makeService()
        let journal = service.localPublishTransactionURL(for: root)
        try JSONEncoder().encode(
          LocalPublishTransaction(
            phase: .applying,
            rollbackDirectoryPath: archive.path,
            entries: [
              LocalPublishTransactionEntry(
                repositoryPath: "article.md",
                backupFileName: originallyExisted ? "0-backup" : nil,
                originalState: legacy ? nil : original,
                intendedState: legacy ? nil : intended
              )
            ]
          )
        ).write(to: journal)
        try Data("later user edit".utf8).write(to: target)

        XCTAssertThrowsError(try service.recoverInterruptedTransaction(at: root)) { error in
          guard case .rollbackConflict = error as? LocalPublishPreviewError else {
            return XCTFail("Expected a preserved conflict, got \(error)")
          }
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "later user edit")
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
      }
    }
  }

  func testRecoveryRejectsAllPathsBeforeRestoringAnyAndDetectsBackupChanges() throws {
    for changedBackup in [false, true] {
      let root = try makeRepositoryFixture()
      defer { try? FileManager.default.removeItem(at: root) }
      let archive = root.appendingPathComponent(".repopress-local-publish-rollback-prevalidate")
      try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
      var entries: [LocalPublishTransactionEntry] = []
      for index in 0..<2 {
        let target = root.appendingPathComponent("article-\(index).md")
        let backup = archive.appendingPathComponent("\(index)-backup")
        try Data("original-\(index)".utf8).write(to: backup)
        try Data("published-\(index)".utf8).write(to: target)
        entries.append(
          LocalPublishTransactionEntry(
            repositoryPath: target.lastPathComponent,
            backupFileName: backup.lastPathComponent,
            originalState: try localPublishFileState(at: backup, fileManager: .default),
            intendedState: try localPublishFileState(at: target, fileManager: .default)
          )
        )
      }
      let service = makeService()
      try JSONEncoder().encode(
        LocalPublishTransaction(
          phase: .applying, rollbackDirectoryPath: archive.path, entries: entries)
      ).write(to: service.localPublishTransactionURL(for: root))
      let conflict =
        changedBackup
        ? archive.appendingPathComponent("0-backup") : root.appendingPathComponent("article-0.md")
      try Data("external edit".utf8).write(to: conflict)

      XCTAssertThrowsError(try service.recoverInterruptedTransaction(at: root))
      XCTAssertEqual(
        try String(contentsOf: root.appendingPathComponent("article-1.md"), encoding: .utf8),
        "published-1")
      XCTAssertEqual(try String(contentsOf: conflict, encoding: .utf8), "external edit")
    }
  }

  func testRecoveryHandlesCreatedDeletedAndAlreadyRestoredFiles() throws {
    let root = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appendingPathComponent(".repopress-local-publish-rollback-restart")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    var entries: [LocalPublishTransactionEntry] = []
    for (index, original) in [nil, "deleted original", "already restored"].enumerated() {
      let target = root.appendingPathComponent("article-\(index).md")
      let backup = archive.appendingPathComponent("\(index)-backup")
      if let original { try Data(original.utf8).write(to: backup) }
      if index != 1 { try Data("published".utf8).write(to: target) }
      entries.append(
        LocalPublishTransactionEntry(
          repositoryPath: target.lastPathComponent,
          backupFileName: original == nil ? nil : backup.lastPathComponent,
          originalState: try localPublishFileState(at: backup, fileManager: .default),
          intendedState: try localPublishFileState(at: target, fileManager: .default)
        )
      )
      if index == 2 { try Data("already restored".utf8).write(to: target) }
    }
    let service = makeService()
    let journal = service.localPublishTransactionURL(for: root)
    try JSONEncoder().encode(
      LocalPublishTransaction(
        phase: .applying, rollbackDirectoryPath: archive.path, entries: entries)
    ).write(to: journal)

    try service.recoverInterruptedTransaction(at: root)
    try service.recoverInterruptedTransaction(at: root)

    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("article-0.md").path))
    XCTAssertEqual(
      try String(contentsOf: root.appendingPathComponent("article-1.md"), encoding: .utf8),
      "deleted original")
    XCTAssertEqual(
      try String(contentsOf: root.appendingPathComponent("article-2.md"), encoding: .utf8),
      "already restored")
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
  }

  func testLegacyRecoveryOnlyCleansUpAlreadyRestoredFiles() throws {
    let root = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = root.appendingPathComponent(".repopress-local-publish-rollback-legacy")
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    try Data("original".utf8).write(to: archive.appendingPathComponent("0-backup"))
    try Data("original".utf8).write(to: root.appendingPathComponent("article.md"))
    let service = makeService()
    let journal = service.localPublishTransactionURL(for: root)
    try JSONEncoder().encode(
      LocalPublishTransaction(
        phase: .applying, rollbackDirectoryPath: archive.path,
        entries: [.init(repositoryPath: "article.md", backupFileName: "0-backup")]
      )
    ).write(to: journal)
    try service.recoverInterruptedTransaction(at: root)
    XCTAssertEqual(
      try String(contentsOf: root.appendingPathComponent("article.md"), encoding: .utf8), "original"
    )
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
  }

  func testRecoveryPrevalidatesEveryBackupBeforeChangingAnyDestination() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let firstURL = rootURL.appendingPathComponent("content/posts/existing.md")
    let secondURL = rootURL.appendingPathComponent("content/posts/second.md")
    try "first current".write(to: firstURL, atomically: true, encoding: .utf8)
    try "second current".write(to: secondURL, atomically: true, encoding: .utf8)
    let rollbackDirectory = rootURL.appendingPathComponent(
      ".repopress-local-publish-rollback-missing-backup",
      isDirectory: true
    )
    try FileManager.default.createDirectory(
      at: rollbackDirectory, withIntermediateDirectories: true)
    try "first original".write(
      to: rollbackDirectory.appendingPathComponent("0-backup"),
      atomically: true,
      encoding: .utf8
    )
    let service = makeService()
    let transaction = LocalPublishTransaction(
      phase: .applying,
      rollbackDirectoryPath: rollbackDirectory.path,
      entries: [
        LocalPublishTransactionEntry(
          repositoryPath: "content/posts/existing.md",
          backupFileName: "0-backup"
        ),
        LocalPublishTransactionEntry(
          repositoryPath: "content/posts/second.md",
          backupFileName: "1-backup"
        ),
      ]
    )
    try JSONEncoder().encode(transaction).write(
      to: service.localPublishTransactionURL(for: rootURL),
      options: .atomic
    )

    XCTAssertThrowsError(try service.recoverInterruptedTransaction(at: rootURL))
    XCTAssertEqual(try String(contentsOf: firstURL, encoding: .utf8), "first current")
    XCTAssertEqual(try String(contentsOf: secondURL, encoding: .utf8), "second current")
  }

  func testWriteAtomicallyReplacesExistingImage() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let imagesURL = rootURL.appendingPathComponent("images", isDirectory: true)
    try FileManager.default.createDirectory(at: imagesURL, withIntermediateDirectories: true)
    let destinationURL = imagesURL.appendingPathComponent("cover.jpg")
    let sourceURL = rootURL.appendingPathComponent("replacement.jpg")
    try Data("old image".utf8).write(to: destinationURL)
    try Data("new image".utf8).write(to: sourceURL)
    let package = publishPackage(
      files: [
        .init(kind: .image, repositoryPath: "images/cover.jpg", sourceFilePath: sourceURL.path)
      ]
    )

    let written = try makeService().write(package: package, rootURL: rootURL)

    XCTAssertEqual(written, ["images/cover.jpg"])
    XCTAssertEqual(try Data(contentsOf: destinationURL), Data("new image".utf8))
    XCTAssertFalse(
      try FileManager.default.contentsOfDirectory(atPath: imagesURL.path)
        .contains(where: { $0.contains("publisher-stage") })
    )
  }

  func testPreviewAndWriteCopyVideoAsBinaryData() throws {
    let rootURL = try makeRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let sourceURL = rootURL.appendingPathComponent("walkthrough.mp4")
    let videoData = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0xFF, 0x00])
    try videoData.write(to: sourceURL)
    let package = publishPackage(
      files: [
        .init(
          kind: .video,
          repositoryPath: "static/videos/walkthrough.mp4",
          sourceFilePath: sourceURL.path,
          byteSize: Int64(videoData.count)
        )
      ]
    )
    let service = makeService()

    let preview = service.preview(package: package, rootURL: rootURL)
    let written = try service.write(package: package, rootURL: rootURL)
    let destinationURL = rootURL.appendingPathComponent("static/videos/walkthrough.mp4")

    XCTAssertEqual(preview.fileDiffs.first?.kind, .video)
    XCTAssertEqual(preview.fileDiffs.first?.status, .added)
    XCTAssertEqual(written, ["static/videos/walkthrough.mp4"])
    XCTAssertEqual(try Data(contentsOf: destinationURL), videoData)
  }

  private func publishPackage(files: [PublishPackageFile]) -> PublishPackage {
    PublishPackage(
      draftID: UUID(),
      title: "Test",
      markdownPath: files.first?.repositoryPath ?? "content/posts/test.md",
      files: files,
      commitMessage: "test",
      reviewBranchName: "test",
      reviewTitle: "test",
      reviewChecklist: []
    )
  }

  private func assertEquivalentPreview(
    _ actual: LocalPublishPreview,
    _ expected: LocalPublishPreview,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    // Each independently generated preview records its own wall-clock time.
    // Independently constructed issues also receive fresh identity values.
    // Normalize only those generated metadata fields; every semantic field
    // must otherwise match exactly.
    XCTAssertEqual(actual.issues.count, expected.issues.count, file: file, line: line)
    var normalizedActual = actual
    normalizedActual.generatedAt = expected.generatedAt
    for index in normalizedActual.issues.indices where expected.issues.indices.contains(index) {
      normalizedActual.issues[index].id = expected.issues[index].id
    }
    XCTAssertEqual(normalizedActual, expected, file: file, line: line)
  }

  private func makeRepositoryFixture() throws -> URL {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacPublishTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "old content\n".write(
      to: rootURL.appendingPathComponent("content/posts/existing.md"),
      atomically: true,
      encoding: .utf8
    )
    return rootURL
  }
}
