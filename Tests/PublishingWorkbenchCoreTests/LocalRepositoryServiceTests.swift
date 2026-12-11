import Foundation
import PublishingGitCore
import PublishingSyncCore
import XCTest
import os

@testable import PublishingWorkbenchCore

final class LocalRepositoryServiceTests: XCTestCase {
  func testSwitchLocalBranchChangesTheCheckedOutBranch() throws {
    let (rootURL, profile) = try makeBranchOperationRepository()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try git(["branch", "release"], rootURL: rootURL)

    try LocalRepositoryService().switchLocalBranch(profile: profile, to: "release")

    XCTAssertEqual(try git(["branch", "--show-current"], rootURL: rootURL), "release")
  }

  func testSwitchLocalBranchRejectsDirtyWorkingTree() throws {
    let (rootURL, profile) = try makeBranchOperationRepository()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try git(["branch", "release"], rootURL: rootURL)
    try "changed\n".write(
      to: rootURL.appendingPathComponent("README.md"),
      atomically: true,
      encoding: .utf8
    )

    XCTAssertThrowsError(
      try LocalRepositoryService().switchLocalBranch(profile: profile, to: "release")
    ) { error in
      guard let serviceError = error as? LocalRepositoryServiceError,
        case .workingTreeHasChanges = serviceError
      else {
        return XCTFail("Expected workingTreeHasChanges, got \(error)")
      }
    }
    XCTAssertEqual(try git(["branch", "--show-current"], rootURL: rootURL), "main")
  }

  func testCreateAndSwitchLocalBranchIsAtomic() throws {
    let (rootURL, profile) = try makeBranchOperationRepository()
    defer { try? FileManager.default.removeItem(at: rootURL) }

    try LocalRepositoryService().createAndSwitchLocalBranch(
      profile: profile,
      branchName: "review/article",
      from: "main"
    )

    XCTAssertEqual(try git(["branch", "--show-current"], rootURL: rootURL), "review/article")
    XCTAssertEqual(
      try git(["rev-parse", "review/article"], rootURL: rootURL),
      try git(["rev-parse", "main"], rootURL: rootURL))
  }

  func testIgnoredRepositoryPathsUsesNULTerminatedStandardInput() throws {
    let (rootURL, profile) = try makeBranchOperationRepository()
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try ".build/\n".write(
      to: rootURL.appendingPathComponent(".gitignore"),
      atomically: true,
      encoding: .utf8
    )

    let ignored = LocalRepositoryService().ignoredRepositoryPaths(
      profile: profile,
      paths: [".build/cache/artifact", "content/posts/article.md"]
    )

    XCTAssertEqual(ignored, [".build/cache/artifact"])
  }

  func testDetectsZolaRepositoryShapeAndCountsFiles() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static/images", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )
    try "# Hello".write(
      to: rootURL.appendingPathComponent("content/posts/hello.md"),
      atomically: true,
      encoding: .utf8
    )
    try Data([0, 1, 2]).write(to: rootURL.appendingPathComponent("static/images/cover.png"))
    try Data([3, 4]).write(to: rootURL.appendingPathComponent("static/images/icon.SVG"))
    try Data([5, 6]).write(to: rootURL.appendingPathComponent("static/images/photo.HEIC"))
    try Data([7, 8]).write(to: rootURL.appendingPathComponent("static/images/raw.psd"))

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    profile.assetRoot = "static"

    let report = LocalRepositoryService().scan(profile: profile)

    XCTAssertEqual(report.detectedKind, .zola)
    XCTAssertTrue(report.contentRootExists)
    XCTAssertTrue(report.assetRootExists)
    XCTAssertEqual(report.markdownFileCount, 1)
    XCTAssertEqual(report.imageFileCount, 3)
  }

  func testAutoConfigurationRecognizesSupportedFrameworkFixtures() throws {
    let fixtures = [
      AutoConfigurationFixture(
        name: "Hugo",
        directories: ["content/blog", "static"],
        files: [
          "config.toml": """
          # base_url in a comment must not make this look like Zola.
          baseURL = "https://example.com"
          contentDir = "content/blog"
          description = "mentions compile_sass only as text"
          [taxonomies]
          tag = "tags"
          """,
          "content/blog/hello.md": "+++\ntitle = \"Hello\"\n+++",
        ],
        expectedKind: .hugo,
        expectedContentRoot: "content/blog",
        expectedAssetRoot: "static",
        expectedFrontMatterStyle: .toml,
        expectedMarkdownPathPattern: "content/blog/{slug}.md"
      ),
      AutoConfigurationFixture(
        name: "Zola",
        directories: ["content/posts"],
        files: [
          "config.toml": "base_url = \"https://example.com\"\nbuild_search_index = true",
          "content/posts/hello.md": "---\ntitle: Hello\n---",
        ],
        expectedKind: .zola,
        expectedContentRoot: "content/posts",
        expectedAssetRoot: "static",
        expectedFrontMatterStyle: .yaml,
        expectedMarkdownPathPattern: "content/posts/{year}/{slug}.md"
      ),
      AutoConfigurationFixture(
        name: "Astro",
        directories: ["src/content/blog", "public"],
        files: [
          "astro.config.mjs": "export default {}",
          "src/content/blog/hello.mdx": "---\ntitle: Hello\n---",
        ],
        expectedKind: .astro,
        expectedContentRoot: "src/content/blog",
        expectedAssetRoot: "public",
        expectedFrontMatterStyle: .yaml,
        expectedMarkdownPathPattern: "src/content/blog/{slug}.mdx"
      ),
      AutoConfigurationFixture(
        name: "Jekyll",
        directories: ["_posts"],
        files: [
          "_config.yml": "title: Test",
          "package.json": #"{"devDependencies":{"sass":"^1.0.0"}}"#,
        ],
        expectedKind: .jekyll,
        expectedContentRoot: "_posts",
        expectedAssetRoot: "assets",
        expectedFrontMatterStyle: .yaml,
        expectedMarkdownPathPattern: "_posts/{year}-{month}-{day}-{slug}.md"
      ),
      AutoConfigurationFixture(
        name: "Hexo",
        directories: ["source/_posts"],
        files: [
          "_config.yml": "title: Test",
          "package.json": #"{"dependencies":{"hexo":"^7.0.0"}}"#,
        ],
        expectedKind: .hexo,
        expectedContentRoot: "source/_posts",
        expectedAssetRoot: "source",
        expectedFrontMatterStyle: .yaml,
        expectedMarkdownPathPattern: "source/_posts/{slug}.md"
      ),
    ]

    let service = LocalRepositoryService()
    for fixture in fixtures {
      let rootURL = try makeAutoConfigurationRepository(named: fixture.name)
      defer { try? FileManager.default.removeItem(at: rootURL) }
      for directory in fixture.directories {
        try FileManager.default.createDirectory(
          at: rootURL.appendingPathComponent(directory, isDirectory: true),
          withIntermediateDirectories: true
        )
      }
      for (path, contents) in fixture.files {
        let fileURL = rootURL.appendingPathComponent(path)
        try FileManager.default.createDirectory(
          at: fileURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
      }

      let proposal = service.autoConfigurationProposal(
        for: rootURL,
        fallbackProfile: .defaultProfile
      )

      XCTAssertEqual(proposal.detectedKind, fixture.expectedKind, fixture.name)
      XCTAssertTrue(proposal.isGitRepository, fixture.name)
      XCTAssertEqual(proposal.contentRoot, fixture.expectedContentRoot, fixture.name)
      XCTAssertEqual(proposal.assetRoot, fixture.expectedAssetRoot, fixture.name)
      XCTAssertEqual(proposal.frontMatterStyle, fixture.expectedFrontMatterStyle, fixture.name)
      XCTAssertEqual(
        proposal.markdownPathPattern,
        fixture.expectedMarkdownPathPattern,
        fixture.name
      )
      XCTAssertEqual(service.detectSiteKind(rootURL: rootURL), fixture.expectedKind, fixture.name)
      XCTAssertEqual(
        proposal.applying(to: .defaultProfile, repositoryURL: rootURL).siteKind,
        fixture.expectedKind,
        fixture.name
      )
    }
  }

  func testRepositoryPublishingRuleValidationCoversSafeAndUnsafeScenarios() {
    let validRules: [(contentRoot: String, pattern: String)] = [
      ("content", "content/posts/{year}/{slug}.md"),
      ("src/content/blog", "src/content/blog/{slug}.mdx"),
      (".", "notes/{slug}.md"),
      ("文章", "文章/随笔😀/{slug}.md"),
    ]
    for rule in validRules {
      XCTAssertTrue(
        RepositoryPublishingRuleValidation.isValid(
          contentRoot: rule.contentRoot,
          markdownPathPattern: rule.pattern
        ),
        "Expected valid rule: \(rule)"
      )
    }

    let invalidRules: [(contentRoot: String, pattern: String)] = [
      ("content", "posts/{slug}.md"),
      ("content", "content/posts/article.md"),
      ("../content", "content/{slug}.md"),
      ("content", "content/../private/{slug}.md"),
      ("content", #"content\posts\{slug}.md"#),
      ("content", "https://example.com/{slug}.md"),
      ("content", "file:/tmp/{slug}.md"),
      ("~/content", "~/content/{slug}.md"),
    ]
    for rule in invalidRules {
      XCTAssertFalse(
        RepositoryPublishingRuleValidation.isValid(
          contentRoot: rule.contentRoot,
          markdownPathPattern: rule.pattern
        ),
        "Expected invalid rule: \(rule)"
      )
    }
  }

  func testRepositoryPublishingRulesRejectEmbeddedUnicodeControlCharacters() {
    let controls = ["\0", "\t", "\n", "\r", "\u{007F}", "\u{0085}", "\u{200B}", "\u{202E}"]
    for control in controls {
      let controlledRoot = "con\(control)tent"
      XCTAssertFalse(
        RepositoryPublishingRuleValidation.isValid(
          contentRoot: controlledRoot, markdownPathPattern: controlledRoot + "/{slug}.md"
        ),
        "Control in root: \(String(reflecting: control))"
      )
      XCTAssertFalse(
        RepositoryPublishingRuleValidation.isValid(
          contentRoot: "content", markdownPathPattern: "content/post\(control)-{slug}.md"
        ),
        "Control in pattern: \(String(reflecting: control))"
      )
    }
  }

  func testMarkdownInferenceUsesDeterministicPathOrder() throws {
    let rootURL = try makeAutoConfigurationRepository(named: "DeterministicMarkdown")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    for directory in ["b", "a"] {
      let directoryURL = rootURL.appendingPathComponent(directory, isDirectory: true)
      try FileManager.default.createDirectory(
        at: directoryURL,
        withIntermediateDirectories: true
      )
      try "---\ntitle: Test\n---".write(
        to: directoryURL.appendingPathComponent("article.md"),
        atomically: true,
        encoding: .utf8
      )
    }

    let files = LocalRepositoryService().markdownFiles(
      in: rootURL,
      maximumFiles: 1,
      maximumEntries: 8
    )

    let expectedURL = rootURL.appendingPathComponent("a/article.md").resolvingSymlinksInPath()
    XCTAssertEqual(files.map { $0.resolvingSymlinksInPath().path }, [expectedURL.path])
  }

  func testAutoConfigurationUsesFallbackForUnknownRepository() throws {
    let rootURL = try makeAutoConfigurationRepository(named: "Unknown")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "title = \"Ambiguous\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )
    var fallback = SiteProfile.defaultProfile
    fallback.applyPublishingDefaults(for: .vitePress)

    let proposal = LocalRepositoryService().autoConfigurationProposal(
      for: rootURL,
      fallbackProfile: fallback
    )
    let applied = proposal.applying(to: fallback, repositoryURL: rootURL)

    XCTAssertNil(proposal.detectedKind)
    XCTAssertEqual(proposal.contentRoot, fallback.contentRoot)
    XCTAssertEqual(proposal.frontMatterStyle, fallback.frontMatterStyle)
    XCTAssertEqual(proposal.markdownPathPattern, fallback.markdownPathPattern)
    XCTAssertEqual(applied.siteKind, .vitePress)
    XCTAssertEqual(applied.localRepositoryRootURL, rootURL.standardizedFileURL)
  }

  func testAutoConfigurationRecognizesLinkedWorktreeGitFile() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "RepositoryAutoConfigurationTests-Worktree-\(UUID().uuidString)",
        isDirectory: true
      )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("src/content/blog", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "gitdir: /tmp/example.git/worktrees/site\n".write(
      to: rootURL.appendingPathComponent(".git"),
      atomically: true,
      encoding: .utf8
    )
    try "export default {}".write(
      to: rootURL.appendingPathComponent("astro.config.mjs"),
      atomically: true,
      encoding: .utf8
    )

    let service = LocalRepositoryService()
    let proposal = service.autoConfigurationProposal(
      for: rootURL,
      fallbackProfile: .defaultProfile
    )
    var profile = proposal.applying(to: .defaultProfile, repositoryURL: rootURL)
    profile.assetRoot = "src/content/blog"
    let report = service.scan(profile: profile)

    XCTAssertTrue(proposal.isGitRepository)
    XCTAssertTrue(report.hasGitDirectory)
  }

  func testDetectsVitePressRepositoryShape() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("VitePressRepositoryTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("docs/.vitepress", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("docs/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "export default {}".write(
      to: rootURL.appendingPathComponent("docs/.vitepress/config.mts"),
      atomically: true,
      encoding: .utf8
    )
    try "# Hello".write(
      to: rootURL.appendingPathComponent("docs/posts/hello.md"),
      atomically: true,
      encoding: .utf8
    )

    var profile = SiteProfile.defaultProfile
    profile.applyPublishingDefaults(for: .vitePress)
    profile.rememberLocalRepositoryRoot(rootURL)

    let report = LocalRepositoryService().scan(profile: profile)

    XCTAssertEqual(report.detectedKind, .vitePress)
    XCTAssertTrue(report.contentRootExists)
    XCTAssertEqual(report.markdownFileCount, 1)
  }

  func testScanStopsFileEnumerationWhenCancellationIsRequested() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacCancelledScanTests-\(UUID().uuidString)",
        isDirectory: true
      )
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let contentURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    let imageURL = rootURL.appendingPathComponent("static/images", isDirectory: true)
    try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: imageURL, withIntermediateDirectories: true)
    try "# Article".write(
      to: contentURL.appendingPathComponent("article.md"),
      atomically: true,
      encoding: .utf8
    )
    try Data([0, 1, 2]).write(to: imageURL.appendingPathComponent("cover.png"))

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    profile.assetRoot = "static"

    let report = LocalRepositoryService().scan(
      profile: profile,
      cancellationCheck: { true }
    )

    XCTAssertTrue(report.contentRootExists)
    XCTAssertTrue(report.assetRootExists)
    XCTAssertEqual(report.markdownFileCount, 0)
    XCTAssertEqual(report.imageFileCount, 0)
  }

  func testReportsBranchUpstreamAheadBehindFromGitStatus() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacBranchTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static/images", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try "initial\n".write(
      to: rootURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)
    let baseCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)

    try git(["switch", "-c", "remote-work"], rootURL: rootURL)
    try "remote\n".write(
      to: rootURL.appendingPathComponent("content/posts/remote.md"), atomically: true,
      encoding: .utf8)
    try git(["add", "content/posts/remote.md"], rootURL: rootURL)
    try git(["commit", "-m", "Remote"], rootURL: rootURL)
    let remoteCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)

    try git(["switch", "main"], rootURL: rootURL)
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "local\n".write(
      to: rootURL.appendingPathComponent("content/posts/local.md"), atomically: true,
      encoding: .utf8)
    try git(["add", "content/posts/local.md"], rootURL: rootURL)
    try git(["commit", "-m", "Local"], rootURL: rootURL)
    try git(["remote", "add", "origin", "https://example.invalid/site.git"], rootURL: rootURL)
    try git(["update-ref", "refs/remotes/origin/main", remoteCommit], rootURL: rootURL)
    try git(["update-ref", "refs/heads/origin/main", baseCommit], rootURL: rootURL)
    try git(["config", "branch.main.remote", "origin"], rootURL: rootURL)
    try git(["config", "branch.main.merge", "refs/heads/main"], rootURL: rootURL)
    XCTAssertEqual(try git(["merge-base", "main", "origin/main"], rootURL: rootURL), baseCommit)

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    profile.assetRoot = "static"

    let report = LocalRepositoryService().scan(profile: profile)

    XCTAssertEqual(report.branchStatus?.branchName, "main")
    XCTAssertEqual(report.branchStatus?.upstreamName, "remotes/origin/main")
    XCTAssertEqual(report.branchStatus?.aheadCount, 1)
    XCTAssertEqual(report.branchStatus?.behindCount, 1)
    XCTAssertEqual(report.syncStatusTitle, "本地领先 1，落后 1")
    XCTAssertEqual(report.remoteChangedFiles.map(\.path), ["content/posts/remote.md"])
    XCTAssertEqual(report.remoteChangedFiles.first?.kind, .added)
    let remoteFile = try XCTUnwrap(report.remoteChangedFiles.first)
    XCTAssertNil(remoteFile.lineDiff)
    XCTAssertTrue(
      LocalRepositoryService().diffForRemoteChangedFile(
        remoteFile,
        upstreamName: "remotes/origin/main",
        rootURL: rootURL
      )?.contains("+remote") == true
    )
    XCTAssertEqual(
      report.remoteChangeSummary(contentRoot: "content", assetRoot: "static").articleCount, 1)
    XCTAssertTrue(
      report.preflightIssues.contains { issue in
        issue.severity == .warning
          && issue.title == "本地分支与远端分叉"
          && issue.message.contains("本地领先 1，落后 1")
      })
  }

  func testGitStatusPreservesUnicodeSpacesQuotesAndRenamePaths() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacNULStatusTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    let contentURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
    let modifiedPath = "content/posts/修改 中文 文件.md"
    let untrackedPath = "content/posts/*?[]: 未跟踪 \"稿\".md"
    let oldRenamePath = "content/posts/旧 中文.md"
    let newRenamePath = "content/posts/新 \" 标题.md"

    for path in [modifiedPath, oldRenamePath] {
      try "original\n".write(
        to: rootURL.appendingPathComponent(path),
        atomically: true,
        encoding: .utf8
      )
    }

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try git(["add", "."], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)

    try "modified\n".write(
      to: rootURL.appendingPathComponent(modifiedPath),
      atomically: true,
      encoding: .utf8
    )
    try git(["mv", oldRenamePath, newRenamePath], rootURL: rootURL)
    try git(["add", newRenamePath], rootURL: rootURL)
    try "original\nstaged rename\nunstaged destination\n".write(
      to: rootURL.appendingPathComponent(newRenamePath),
      atomically: true,
      encoding: .utf8
    )
    try "untracked\n".write(
      to: rootURL.appendingPathComponent(untrackedPath),
      atomically: true,
      encoding: .utf8
    )

    let status = LocalRepositoryService().gitStatus(rootURL: rootURL)
    let changedFiles = status.changedFiles

    let modified = try XCTUnwrap(changedFiles.first { $0.path == modifiedPath })
    XCTAssertEqual(modified.kind, .modified)

    let untracked = try XCTUnwrap(changedFiles.first { $0.path == untrackedPath })
    XCTAssertEqual(untracked.kind, .untracked)

    let renamed = try XCTUnwrap(
      changedFiles.first {
        $0.sourcePath == oldRenamePath && $0.destinationPath == newRenamePath
      }
    )
    XCTAssertTrue(renamed.status.contains("R"))
    XCTAssertNil(renamed.lineDiff)
    let lineDiff = LocalRepositoryService().diffForChangedFile(renamed, rootURL: rootURL)
    XCTAssertTrue(lineDiff?.contains("similarity index") == true)
    XCTAssertTrue(lineDiff?.contains("rename from") == true)
    XCTAssertTrue(lineDiff?.contains("rename to") == true)
    XCTAssertTrue(lineDiff?.contains("+unstaged destination") == true)
    if let lineDiff,
      let renameIndex = lineDiff.range(of: "similarity index"),
      let unstagedIndex = lineDiff.range(of: "+unstaged destination")
    {
      XCTAssertLessThan(renameIndex.lowerBound, unstagedIndex.lowerBound)
    } else {
      XCTFail("Expected staged rename metadata and destination unstaged content")
    }
    XCTAssertEqual(renamed.displayPath, newRenamePath)
    XCTAssertTrue(renamed.path.contains(" -> "))

    let magicUntracked = try XCTUnwrap(changedFiles.first { $0.path == untrackedPath })
    XCTAssertEqual(magicUntracked.kind, .untracked)
    XCTAssertNil(magicUntracked.lineDiff)
    XCTAssertTrue(
      LocalRepositoryService().diffForChangedFile(magicUntracked, rootURL: rootURL)?
        .contains("+untracked") == true
    )
    XCTAssertFalse(changedFiles.contains { $0.path.contains("\\344") })
  }

  func testRemoteNameStatusPreservesUnicodeRenamePaths() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacNULRemoteTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    let contentURL = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    try FileManager.default.createDirectory(at: contentURL, withIntermediateDirectories: true)
    let oldPath = "content/posts/旧 中文.md"
    let newPath = "content/posts/新 \" 标题.md"
    let literalPath = "content/posts/*?[]: literal.md"
    try "remote\nbody\nbody\nbody\n".write(
      to: rootURL.appendingPathComponent(oldPath),
      atomically: true,
      encoding: .utf8
    )

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try git(["add", "."], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)
    try git(["switch", "-c", "remote-work"], rootURL: rootURL)
    try git(["mv", oldPath, newPath], rootURL: rootURL)
    try "remote\nbody\nbody\nbody\nremote updated\n".write(
      to: rootURL.appendingPathComponent(newPath),
      atomically: true,
      encoding: .utf8
    )
    try "literal magic\n".write(
      to: rootURL.appendingPathComponent(literalPath),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "."], rootURL: rootURL)
    try git(["commit", "-m", "Rename remote article"], rootURL: rootURL)
    let remoteCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)
    try git(["switch", "main"], rootURL: rootURL)
    try git(["update-ref", "refs/remotes/origin/main", remoteCommit], rootURL: rootURL)

    let service = LocalRepositoryService()
    let changedFiles = service.remoteChangedFiles(rootURL: rootURL, upstreamName: "origin/main")
    let renamed = try XCTUnwrap(changedFiles.first { $0.kind == .renamed })
    XCTAssertTrue(renamed.status.hasPrefix("R"))
    XCTAssertEqual(renamed.path, "\(oldPath) -> \(newPath)")
    XCTAssertEqual(renamed.sourcePath, oldPath)
    XCTAssertEqual(renamed.destinationPath, newPath)
    XCTAssertEqual(renamed.kind, .renamed)
    XCTAssertEqual(renamed.displayPath, newPath)
    XCTAssertNil(renamed.lineDiff)
    let renamedDiff = service.diffForRemoteChangedFile(
      renamed,
      upstreamName: "origin/main",
      rootURL: rootURL
    )
    XCTAssertTrue(renamedDiff?.contains("+remote updated") == true)
    XCTAssertTrue(renamedDiff?.contains("similarity index") == true)
    XCTAssertTrue(renamedDiff?.contains("rename from") == true)
    XCTAssertTrue(renamedDiff?.contains("rename to") == true)

    let literal = try XCTUnwrap(changedFiles.first { $0.displayPath == literalPath })
    XCTAssertEqual(literal.kind, .added)
    XCTAssertNil(literal.lineDiff)
    XCTAssertTrue(
      service.diffForRemoteChangedFile(
        literal,
        upstreamName: "origin/main",
        rootURL: rootURL
      )?.contains("+literal magic") == true
    )
    XCTAssertEqual(changedFiles.map(\.displayPath), [literalPath, newPath])
  }

  func testFetchUpstreamRefreshesRemoteTrackingBranchBeforeScan() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacFetchTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let remoteURL = rootURL.appendingPathComponent("remote.git", isDirectory: true)
    let localURL = rootURL.appendingPathComponent("local", isDirectory: true)
    let contributorURL = rootURL.appendingPathComponent("contributor", isDirectory: true)

    try git(["init", "--bare", "--initial-branch=main", remoteURL.path], rootURL: rootURL)
    try git(["clone", remoteURL.path, "local"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: localURL)
    try git(["config", "user.name", "Tests"], rootURL: localURL)
    try FileManager.default.createDirectory(
      at: localURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base\n".write(
      to: localURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"], rootURL: localURL)
    try git(["commit", "-m", "Initial"], rootURL: localURL)
    try git(["push", "-u", "origin", "main"], rootURL: localURL)

    try git(["clone", remoteURL.path, "contributor"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: contributorURL)
    try git(["config", "user.name", "Tests"], rootURL: contributorURL)
    try FileManager.default.createDirectory(
      at: contributorURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "remote\n".write(
      to: contributorURL.appendingPathComponent("content/posts/remote.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "content/posts/remote.md"], rootURL: contributorURL)
    try git(["commit", "-m", "Remote article"], rootURL: contributorURL)
    try git(["push", "origin", "main"], rootURL: contributorURL)

    var profile = SiteProfile.defaultProfile
    profile.repositoryBaseURL = remoteURL.absoluteString
    profile.rememberLocalRepositoryRoot(localURL)
    profile.contentRoot = "content"
    let service = LocalRepositoryService()

    XCTAssertEqual(service.scan(profile: profile).remoteChangedFiles.map(\.displayPath), [])

    let fetch = service.fetchUpstream(profile: profile)
    let report = service.scan(profile: profile)

    XCTAssertEqual(fetch.status, .succeeded)
    XCTAssertEqual(fetch.remoteName, "origin")
    XCTAssertEqual(fetch.upstreamName, "origin/main")
    XCTAssertTrue(fetch.message.contains("已 fetch origin"))
    XCTAssertEqual(report.remoteChangedFiles.map(\.displayPath), ["content/posts/remote.md"])
  }

  func testReadsRemoteArticleSnapshotFromConfiguredUpstream() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacRemoteSnapshotTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try "initial\n".write(
      to: rootURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)

    try git(["switch", "-c", "remote-work"], rootURL: rootURL)
    try """
    ---
    title: "Remote Article"
    slug: remote-article
    ---

    Remote body
    """.write(
      to: rootURL.appendingPathComponent("content/posts/remote.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "content/posts/remote.md"], rootURL: rootURL)
    try git(["commit", "-m", "Remote article"], rootURL: rootURL)
    let remoteCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)
    let remoteBlobSHA = try git(
      ["rev-parse", "\(remoteCommit):content/posts/remote.md"], rootURL: rootURL)

    try git(["switch", "main"], rootURL: rootURL)
    try git(["remote", "add", "origin", "https://github.com/owner/site.git"], rootURL: rootURL)
    try git(["update-ref", "refs/remotes/origin/main", remoteCommit], rootURL: rootURL)
    try "local shadow\n".write(
      to: rootURL.appendingPathComponent("README-local-shadow.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "README-local-shadow.md"], rootURL: rootURL)
    try git(["commit", "-m", "Local origin main shadow"], rootURL: rootURL)
    let localOriginMainCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)
    try git(["update-ref", "refs/heads/origin/main", localOriginMainCommit], rootURL: rootURL)
    try git(["config", "branch.main.remote", "origin"], rootURL: rootURL)
    try git(["config", "branch.main.merge", "refs/heads/main"], rootURL: rootURL)

    var profile = SiteProfile.defaultProfile
    profile.repositoryBaseURL = "https://api.github.com"
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"

    let snapshot = try XCTUnwrap(
      LocalRepositoryService().remoteFileSnapshot(
        profile: profile, repositoryPath: "content/posts/remote.md")
    )

    XCTAssertEqual(snapshot.refName, "origin/main")
    XCTAssertEqual(snapshot.repositoryPath, "content/posts/remote.md")
    XCTAssertEqual(snapshot.repositorySHA, remoteBlobSHA)
    XCTAssertTrue(snapshot.content.contains("title: \"Remote Article\""))
    XCTAssertNil(
      LocalRepositoryService().remoteFileSnapshot(profile: profile, repositoryPath: "../secret.md"))
  }

  func testReadsRemoteArticleSnapshotsInInputOrderAndSkipsInvalidMissingAndDuplicatePaths() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacRemoteBatchSnapshotTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try "initial\n".write(
      to: rootURL.appendingPathComponent("README.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "README.md"], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)

    try git(["switch", "-c", "remote-work"], rootURL: rootURL)
    let firstPath = "content/posts/first.md"
    let secondPath = "content/posts/second.md"
    try "first remote body\n".write(
      to: rootURL.appendingPathComponent(firstPath),
      atomically: true,
      encoding: .utf8
    )
    try "second remote body\n".write(
      to: rootURL.appendingPathComponent(secondPath),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", firstPath, secondPath], rootURL: rootURL)
    try git(["commit", "-m", "Remote articles"], rootURL: rootURL)
    let remoteCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)
    let firstBlobSHA = try git(["rev-parse", "\(remoteCommit):\(firstPath)"], rootURL: rootURL)
    let secondBlobSHA = try git(["rev-parse", "\(remoteCommit):\(secondPath)"], rootURL: rootURL)

    try git(["switch", "main"], rootURL: rootURL)
    try git(["remote", "add", "origin", "https://github.com/owner/site.git"], rootURL: rootURL)
    try git(["update-ref", "refs/remotes/origin/main", remoteCommit], rootURL: rootURL)
    try git(["config", "branch.main.remote", "origin"], rootURL: rootURL)
    try git(["config", "branch.main.merge", "refs/heads/main"], rootURL: rootURL)

    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repositoryBaseURL = "https://api.github.com"
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"

    let commandLogURL = rootURL.appendingPathComponent("git-invocations.log")
    let wrapperURL = rootURL.appendingPathComponent("git-wrapper.sh")
    let shellQuotedLogPath = commandLogURL.path.replacingOccurrences(of: "'", with: "'\\''")
    try """
    #!/bin/sh
    args=" $* "
    case "$args" in
      *" status "*) printf '%s\\n' status >> '\(shellQuotedLogPath)' ;;
      *"for-each-ref --format=%(upstream)"*) printf '%s\\n' upstream >> '\(shellQuotedLogPath)' ;;
    esac
    exec /usr/bin/git "$@"
    """.write(to: wrapperURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: wrapperURL.path
    )

    let service = LocalRepositoryService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapperURL)
    )
    let snapshots = service.remoteFileSnapshots(
      profile: profile,
      repositoryPaths: [
        secondPath,
        "../secret.md",
        "./\(firstPath)",
        secondPath,
        "content/posts/missing.md",
      ]
    )

    XCTAssertEqual(snapshots.map(\.repositoryPath), [secondPath, firstPath])
    XCTAssertEqual(snapshots.map(\.refName), ["origin/main", "origin/main"])
    XCTAssertEqual(snapshots.map(\.repositorySHA), [secondBlobSHA, firstBlobSHA])
    XCTAssertEqual(snapshots.map(\.content), ["second remote body\n", "first remote body\n"])
    let commandLog = try String(contentsOf: commandLogURL, encoding: .utf8)
    XCTAssertEqual(commandLog.split(whereSeparator: \.isNewline).filter { $0 == "status" }.count, 0)
    // One capture plus preparation/before-read/after-read authority checks;
    // no full working-tree status scan is needed for the batch.
    XCTAssertEqual(
      commandLog.split(whereSeparator: \.isNewline).filter { $0 == "upstream" }.count, 4)

    let cancellationProbe = LocalRepositoryCancellationProbe(cancelAfterCheck: 5)
    let cancelledSnapshots = service.remoteFileSnapshots(
      rootURL: rootURL,
      repositoryPaths: [secondPath, firstPath],
      repositoryProvider: .github,
      cancellationCheck: cancellationProbe.shouldCancel
    )
    XCTAssertEqual(cancelledSnapshots.map(\.repositoryPath), [secondPath])
  }

  func testReadsGitLabRemoteArticleSnapshotWithLastCommitID() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacGitLabRemoteSnapshotTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try "initial\n".write(
      to: rootURL.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)

    try git(["switch", "-c", "remote-work"], rootURL: rootURL)
    try """
    ---
    title: "GitLab Remote Article"
    slug: gitlab-remote-article
    ---

    GitLab remote body
    """.write(
      to: rootURL.appendingPathComponent("content/posts/gitlab-remote.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "content/posts/gitlab-remote.md"], rootURL: rootURL)
    try git(["commit", "-m", "GitLab remote article"], rootURL: rootURL)
    let articleCommit = try git(["rev-parse", "HEAD"], rootURL: rootURL)
    try "unrelated remote change\n".write(
      to: rootURL.appendingPathComponent("README-unrelated.md"),
      atomically: true,
      encoding: .utf8
    )
    try git(["add", "README-unrelated.md"], rootURL: rootURL)
    try git(["commit", "-m", "GitLab unrelated remote change"], rootURL: rootURL)
    let remoteTip = try git(["rev-parse", "HEAD"], rootURL: rootURL)

    try git(["switch", "main"], rootURL: rootURL)
    try git(["remote", "add", "origin", "https://gitlab.com/owner/site.git"], rootURL: rootURL)
    try git(["update-ref", "refs/remotes/origin/main", remoteTip], rootURL: rootURL)
    try git(["config", "branch.main.remote", "origin"], rootURL: rootURL)
    try git(["config", "branch.main.merge", "refs/heads/main"], rootURL: rootURL)

    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .gitlab
    profile.repositoryBaseURL = "https://gitlab.com"
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"

    let snapshot = try XCTUnwrap(
      LocalRepositoryService().remoteFileSnapshot(
        profile: profile, repositoryPath: "content/posts/gitlab-remote.md")
    )

    XCTAssertEqual(snapshot.refName, "origin/main")
    XCTAssertEqual(snapshot.repositoryPath, "content/posts/gitlab-remote.md")
    XCTAssertEqual(snapshot.repositorySHA, articleCommit)
    XCTAssertNotEqual(articleCommit, remoteTip)
    XCTAssertTrue(snapshot.content.contains("title: \"GitLab Remote Article\""))
  }

  func testScanDetectsGitHubOriginRemoteForReviewRequests() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacRemoteTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static/images", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["remote", "add", "origin", "git@github.com:jinfang/site.git"], rootURL: rootURL)

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    profile.assetRoot = "static"

    let report = LocalRepositoryService().scan(profile: profile)

    XCTAssertEqual(report.originRemote?.provider, .github)
    XCTAssertEqual(report.originRemote?.repositoryBaseURL, "https://api.github.com")
    XCTAssertEqual(report.originRemote?.owner, "jinfang")
    XCTAssertEqual(report.originRemote?.name, "site")
    XCTAssertEqual(report.originRemote?.displayName, "GitHub jinfang/site")
  }

  func testReportsDetachedHeadAsRepositoryPreflightError() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacDetachedTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static/images", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )
    try "# Hello".write(
      to: rootURL.appendingPathComponent("content/posts/hello.md"),
      atomically: true,
      encoding: .utf8
    )

    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try git(["add", "."], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)
    try git(["checkout", "--detach", "HEAD"], rootURL: rootURL)

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    profile.assetRoot = "static"

    let report = LocalRepositoryService().scan(profile: profile)

    XCTAssertTrue(report.branchStatus?.isDetached == true)
    XCTAssertTrue(
      report.preflightIssues.contains { issue in
        issue.severity == .error && issue.title == "当前是 Detached HEAD"
      })
  }

  func testScanDefersLineDiffsUntilAFileIsRequested() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacDiffTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
    }

    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("content/posts", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("static/images", isDirectory: true),
      withIntermediateDirectories: true
    )
    try "base_url = \"https://example.com\"".write(
      to: rootURL.appendingPathComponent("config.toml"),
      atomically: true,
      encoding: .utf8
    )

    let articleURL = rootURL.appendingPathComponent("content/posts/hello.md")
    try "old title\nold body\n".write(to: articleURL, atomically: true, encoding: .utf8)
    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try git(["add", "."], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)
    try "new title\nold body\n".write(to: articleURL, atomically: true, encoding: .utf8)

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    profile.assetRoot = "static"

    let service = LocalRepositoryService()
    let report = service.scan(profile: profile)
    let changedArticle = try XCTUnwrap(
      report.changedFiles.first { $0.path == "content/posts/hello.md" })

    XCTAssertEqual(changedArticle.kind, .modified)
    XCTAssertNil(changedArticle.lineDiff)
    let lineDiff = service.diffForChangedFile(changedArticle, rootURL: rootURL)
    XCTAssertTrue(lineDiff?.contains("-old title") == true)
    XCTAssertTrue(lineDiff?.contains("+new title") == true)
  }

  @MainActor
  func testRepositoryStoreLoadsOneRequestedDiffAndCachesItForTheCurrentScan() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RepositoryOnDemandDiffTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let articlePath = "content/posts/on-demand.md"
    let articleURL = rootURL.appendingPathComponent(articlePath)
    try FileManager.default.createDirectory(
      at: articleURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try "before\n".write(to: articleURL, atomically: true, encoding: .utf8)
    try git(["init", "-b", "main"], rootURL: rootURL)
    try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
    try git(["config", "user.name", "Tests"], rootURL: rootURL)
    try git(["add", "."], rootURL: rootURL)
    try git(["commit", "-m", "Initial"], rootURL: rootURL)
    try "after\n".write(to: articleURL, atomically: true, encoding: .utf8)

    let commandLogURL = rootURL.appendingPathComponent("git-invocations.log")
    let wrapperURL = rootURL.appendingPathComponent("git-wrapper.sh")
    let shellQuotedLogPath = commandLogURL.path.replacingOccurrences(of: "'", with: "'\\\\''")
    try """
    #!/bin/sh
    last=""
    for argument do
      last="$argument"
    done
    case "${3:-}|$last" in
      "diff|:(literal)\(articlePath)") printf '%s\\n' "$*" >> '\(shellQuotedLogPath)' ;;
    esac
    exec /usr/bin/git "$@"
    """.write(to: wrapperURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: wrapperURL.path
    )

    let persistenceURL = rootURL.appendingPathComponent("workbench.json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      safeMode: true,
      repositoryService: LocalRepositoryService(
        gitCommandRunner: GitCommandRunner(executableURL: wrapperURL)
      ), keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    var profile = store.activeProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    profile.contentRoot = "content"
    store.updateActiveProfile(profile)

    await store.repository.scanAsync()
    let changedFile = try XCTUnwrap(
      store.repository.report?.changedFiles.first { $0.destinationPath == articlePath }
    )
    XCTAssertNil(changedFile.lineDiff)
    XCTAssertFalse(FileManager.default.fileExists(atPath: commandLogURL.path))

    async let firstRequest = store.repository.loadLineDiff(for: changedFile, isRemote: false)
    async let secondRequest = store.repository.loadLineDiff(for: changedFile, isRemote: false)
    let (first, second) = await (firstRequest, secondRequest)
    XCTAssertTrue(first?.contains("-before") == true)
    XCTAssertEqual(second, first)
    let cached = await store.repository.loadLineDiff(for: changedFile, isRemote: false)
    XCTAssertEqual(cached, first)
    let commandLog = try String(contentsOf: commandLogURL, encoding: .utf8)
    let invocations = commandLog.split(whereSeparator: \.isNewline)
    XCTAssertEqual(invocations.count, 1)
    let arguments = try XCTUnwrap(invocations.first).split(separator: " ")
    XCTAssertTrue(arguments.contains("--no-ext-diff"))
    XCTAssertTrue(arguments.contains("--no-textconv"))
  }

  func testClassifiesChangedFilesByPublishingRole() {
    let report = RepositoryScanReport(
      rootPath: "/site",
      detectedKind: .zola,
      expectedKind: .zola,
      hasGitDirectory: true,
      contentRootExists: true,
      assetRootExists: true,
      markdownFileCount: 0,
      imageFileCount: 0,
      changedFiles: [
        RepositoryChangedFile(status: " M", path: "content/posts/mac-editor.md", kind: .modified),
        RepositoryChangedFile(
          status: "R ", path: "content/old.md -> content/posts/new-name.md", kind: .renamed),
        RepositoryChangedFile(
          status: "??", path: "private/posts/private-note.md", kind: .untracked),
        RepositoryChangedFile(status: "??", path: "static/images/cover.webp", kind: .untracked),
        RepositoryChangedFile(status: " M", path: "config.toml", kind: .modified),
        RepositoryChangedFile(status: " M", path: "README.md", kind: .modified),
      ],
      preflightIssues: []
    )

    let summary = report.changeSummary(contentRoot: "content", assetRoot: "static")

    XCTAssertEqual(summary.articleCount, 3)
    XCTAssertEqual(summary.imageCount, 1)
    XCTAssertEqual(summary.configurationCount, 1)
    XCTAssertEqual(summary.otherCount, 1)
    XCTAssertEqual(summary.publishRelevantCount, 5)
    XCTAssertEqual(
      report.changedFiles(role: .article, contentRoot: "content", assetRoot: "static").map(\.path),
      [
        "content/posts/mac-editor.md", "content/old.md -> content/posts/new-name.md",
        "private/posts/private-note.md",
      ]
    )
  }

  func testBuildsChangeQueueSectionsInPublishingOrder() {
    let report = RepositoryScanReport(
      rootPath: "/site",
      detectedKind: .zola,
      expectedKind: .zola,
      hasGitDirectory: true,
      contentRootExists: true,
      assetRootExists: true,
      markdownFileCount: 0,
      imageFileCount: 0,
      changedFiles: [
        RepositoryChangedFile(status: " M", path: "README.md", kind: .modified),
        RepositoryChangedFile(status: " M", path: "config.toml", kind: .modified),
        RepositoryChangedFile(status: "??", path: "static/images/cover.webp", kind: .untracked),
        RepositoryChangedFile(status: " M", path: "content/posts/mac-editor.md", kind: .modified),
        RepositoryChangedFile(
          status: "R ", path: "content/old.md -> content/posts/new-name.md", kind: .renamed),
        RepositoryChangedFile(
          status: "??", path: "private/posts/private-note.md", kind: .untracked),
      ],
      preflightIssues: []
    )

    let sections = report.changeQueueSections(contentRoot: "content", assetRoot: "static")

    XCTAssertEqual(sections.map(\.role), [.article, .image, .configuration, .other])
    XCTAssertEqual(sections.map(\.title), ["文章变更", "图片变更", "配置变更", "其他变更"])
    XCTAssertEqual(sections.map(\.count), [3, 1, 1, 1])
    XCTAssertEqual(
      sections.first?.files.map(\.displayPath),
      ["content/posts/mac-editor.md", "content/posts/new-name.md", "private/posts/private-note.md"])
    XCTAssertTrue(sections[0].role.isPublishRelevant)
    XCTAssertFalse(sections[3].role.isPublishRelevant)
  }

  @discardableResult
  private func git(_ arguments: [String], rootURL: URL) throws -> String {
    try gitTestCommand(
      arguments,
      rootURL: rootURL,
      errorDomain: "LocalRepositoryServiceTests"
    )
  }

  private func makeBranchOperationRepository() throws -> (URL, SiteProfile) {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "PersonalSitePublisherMacBranchOperationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    do {
      try git(["init", "-b", "main"], rootURL: rootURL)
      try git(["config", "user.email", "tests@example.com"], rootURL: rootURL)
      try git(["config", "user.name", "Tests"], rootURL: rootURL)
      try "initial\n".write(
        to: rootURL.appendingPathComponent("README.md"),
        atomically: true,
        encoding: .utf8
      )
      try git(["add", "README.md"], rootURL: rootURL)
      try git(["commit", "-m", "Initial"], rootURL: rootURL)
    } catch {
      try? FileManager.default.removeItem(at: rootURL)
      throw error
    }

    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(rootURL)
    return (rootURL, profile)
  }

  private func makeAutoConfigurationRepository(named name: String) throws -> URL {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "RepositoryAutoConfigurationTests-\(name)-\(UUID().uuidString)",
        isDirectory: true
      )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true
    )
    return rootURL.resolvingSymlinksInPath()
  }

  private struct AutoConfigurationFixture {
    let name: String
    let directories: [String]
    let files: [String: String]
    let expectedKind: SiteKind
    let expectedContentRoot: String
    let expectedAssetRoot: String
    let expectedFrontMatterStyle: FrontMatterStyle
    let expectedMarkdownPathPattern: String
  }
}

private final class LocalRepositoryCancellationProbe: Sendable {
  private let cancelAfterCheck: Int
  private let checkCount = OSAllocatedUnfairLock(initialState: 0)

  init(cancelAfterCheck: Int) {
    self.cancelAfterCheck = cancelAfterCheck
  }

  func shouldCancel() -> Bool {
    checkCount.withLock { count in
      count += 1
      return count >= cancelAfterCheck
    }
  }
}

final class LocalRepositoryAuthorizedSnapshotTests: XCTestCase {
  func testChangedDestinationOrTrackingCommitInvalidatesCapturedSnapshot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "AuthorizedSnapshot-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ arguments: [String]) throws {
      try gitTestCommand(arguments, rootURL: root, errorDomain: "AuthorizedSnapshotTests")
    }
    try git(["init", "-b", "main"])
    try git(["config", "user.name", "Tests"])
    try git(["config", "user.email", "tests@example.invalid"])
    try "body".write(
      to: root.appendingPathComponent("article.md"), atomically: true, encoding: .utf8)
    try git(["add", "article.md"])
    try git(["commit", "-m", "base"])
    try git(["remote", "add", "origin", "https://github.com/owner/site.git"])
    try git(["update-ref", "refs/remotes/origin/main", "HEAD"])
    try git(["config", "branch.main.remote", "origin"])
    try git(["config", "branch.main.merge", "refs/heads/main"])
    var profile = SiteProfile.defaultProfile
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.rememberLocalRepositoryRoot(root)
    let service = LocalRepositoryService()
    let snapshot = try XCTUnwrap(
      service.prepareAuthorizedUpstream(profile: profile, fetch: false).snapshot)
    XCTAssertTrue(service.validateAuthorizedUpstream(snapshot, profile: profile))
    XCTAssertEqual(
      service.authorizedRemoteFileSnapshots(
        profile: profile,
        repositoryPaths: ["article.md"], upstream: snapshot, cancellationCheck: { false }
      ).count, 1)
    try git(["remote", "set-url", "origin", "https://github.com/foreign/site.git"])
    XCTAssertFalse(service.validateAuthorizedUpstream(snapshot, profile: profile))
    XCTAssertTrue(
      service.authorizedRemoteFileSnapshots(
        profile: profile,
        repositoryPaths: ["article.md"], upstream: snapshot, cancellationCheck: { false }
      ).isEmpty)
    try git(["remote", "set-url", "origin", "https://github.com/owner/site.git"])
    try git(["commit", "--allow-empty", "-m", "new tip"])
    try git(["update-ref", "refs/remotes/origin/main", "HEAD"])
    XCTAssertFalse(service.validateAuthorizedUpstream(snapshot, profile: profile))
  }
}

final class LocalRepositoryUpstreamAuthorizationTests: XCTestCase {
  func testForeignOrPlaintextUpstreamCannotFetchOrReadProfileSnapshots() throws {
    for url in [
      "https://github.com/foreign/site.git", "http://github.com/authorized/site.git",
      "git://github.com/authorized/site.git",
    ] {
      let fixture = try upstreamFixture()
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      try upstreamGit(["remote", "set-url", "origin", url], at: fixture.root)
      let service = LocalRepositoryService(
        gitCommandRunner: GitCommandRunner(
          executableURL: try fetchRecordingGit(at: fixture.base)))
      XCTAssertEqual(service.fetchUpstream(profile: fixture.profile).status, .failed)
      XCTAssertTrue(
        service.remoteFileSnapshots(
          profile: fixture.profile,
          repositoryPaths: ["content/posts/remote.md"]
        ).isEmpty)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: fixture.base.appendingPathComponent("fetch").path))
      // Inspecting local state and branches requires no remote authorization.
      XCTAssertEqual(
        service.localBranches(profile: fixture.profile).filter(\.isCurrent).first?.name, "main")
      XCTAssertEqual(service.scan(profile: fixture.profile).branchStatus?.branchName, "main")
    }
  }

  func testAuthorizedOfflineSnapshotsAndNonrecursiveExplicitFetchRemainAvailable() throws {
    let fixture = try upstreamFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let service = LocalRepositoryService(
      gitCommandRunner: GitCommandRunner(
        executableURL: try fetchRecordingGit(at: fixture.base)))
    let snapshots = service.remoteFileSnapshots(
      profile: fixture.profile,
      repositoryPaths: ["content/posts/remote.md"])
    XCTAssertEqual(snapshots.count, 1)
    XCTAssertTrue(snapshots.first?.content.contains("Remote article") == true)
    XCTAssertEqual(service.fetchUpstream(profile: fixture.profile).status, .succeeded)
    let arguments = try String(
      contentsOf: fixture.base.appendingPathComponent("fetch"), encoding: .utf8)
    XCTAssertTrue(arguments.contains("--recurse-submodules=no"), arguments)
    XCTAssertTrue(arguments.contains("https://github.com/authorized/site.git"), arguments)
    XCTAssertTrue(arguments.contains("+refs/heads/main:refs/remotes/origin/main"), arguments)
  }

  func testRealFetchNeverVisitsUncheckedPopulatedSubmoduleConfiguration() throws {
    let fixture = try populatedSubmoduleFetchFixture(
      recursionConfiguration: "fetch.recurseSubmodules")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    XCTAssertEqual(
      LocalRepositoryService().fetchUpstream(profile: fixture.profile).status, .succeeded)
    try assertNonrecursiveFetchPreservedRepository(fixture)
  }

  func testSafeSyncPrepareNeverVisitsUncheckedPopulatedSubmoduleConfiguration() throws {
    for configuration in [
      "fetch.recurseSubmodules", "submodule.modules/child.fetchRecurseSubmodules",
    ] {
      let fixture = try populatedSubmoduleFetchFixture(recursionConfiguration: configuration)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      do {
        guard
          case .alreadySynchronized(let branch, let headSHA) =
            try RepositorySafeSyncService().prepare(profile: fixture.profile)
        else { return XCTFail("Expected alreadySynchronized for \(configuration)") }
        XCTAssertEqual(branch, "main", configuration)
        XCTAssertEqual(headSHA, fixture.headSHA, configuration)
      } catch {
        XCTFail("Root fetch must succeed for \(configuration): \(error)")
      }
      try assertNonrecursiveFetchPreservedRepository(fixture)
    }
  }

  func testRebaseSyncPrepareNeverVisitsUncheckedPopulatedSubmoduleConfiguration() throws {
    for configuration in [
      "fetch.recurseSubmodules", "submodule.modules/child.fetchRecurseSubmodules",
    ] {
      let fixture = try populatedSubmoduleFetchFixture(recursionConfiguration: configuration)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      do {
        guard
          case .alreadySynchronized(let branch, let headSHA) =
            try RepositoryRebaseSyncService().prepare(profile: fixture.profile)
        else { return XCTFail("Expected alreadySynchronized for \(configuration)") }
        XCTAssertEqual(branch, "main", configuration)
        XCTAssertEqual(headSHA, fixture.headSHA, configuration)
      } catch {
        XCTFail("Root fetch must succeed for \(configuration): \(error)")
      }
      try assertNonrecursiveFetchPreservedRepository(fixture)
    }
  }

  func testRootGitRejectsSubmoduleWithoutItsReciprocalMetadataPointer() throws {
    let fixture = try populatedSubmoduleFetchFixture(
      recursionConfiguration: "fetch.recurseSubmodules")
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let pointerURL = fixture.root.appendingPathComponent("modules/child/.git")
    for pointer in ["gitdir: \n", "gitdir: ../../.git\n"] {
      try pointer.write(to: pointerURL, atomically: true, encoding: .utf8)
      let result = GitCommandRunner().run(["rev-parse", "--show-toplevel"], rootURL: fixture.root)
      XCTAssertEqual(result.terminationStatus, 126)
      XCTAssertTrue(result.standardError.contains("core.worktree"), result.standardError)
    }
  }

  private struct PopulatedSubmoduleFetchFixture {
    let base: URL
    let root: URL
    let profile: SiteProfile
    let headSHA: String
    let childTrackingSHA: String
    let workingFiles: [String: Data]
  }

  private func populatedSubmoduleFetchFixture(recursionConfiguration: String) throws
    -> PopulatedSubmoduleFetchFixture
  {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SubmoduleFetchBoundary-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let child = base.appendingPathComponent("child")
    let parent = base.appendingPathComponent("parent")
    let remote = base.appendingPathComponent("parent.git")
    let local = base.appendingPathComponent("local")
    for repository in [child, parent] {
      try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
      try upstreamGit(["init", "-b", "main"], at: repository)
      try upstreamGit(["config", "user.name", "Boundary Tests"], at: repository)
      try upstreamGit(["config", "user.email", "tests@example.invalid"], at: repository)
      try "base\n".write(
        to: repository.appendingPathComponent("README.md"),
        atomically: true, encoding: .utf8)
      try upstreamGit(["add", "README.md"], at: repository)
      try upstreamGit(["commit", "-m", "base"], at: repository)
    }
    try upstreamGit(
      [
        "-c", "protocol.file.allow=always", "submodule", "add", child.path,
        "modules/child",
      ], at: parent)
    try upstreamGit(["commit", "-am", "submodule"], at: parent)
    try upstreamGit(["clone", "--bare", parent.path, remote.path], at: base)
    try upstreamGit(
      [
        "-c", "protocol.file.allow=always", "clone", "--recurse-submodules",
        remote.path, local.path,
      ], at: base)
    try upstreamGit(["config", recursionConfiguration, "true"], at: local)
    let submodule = local.appendingPathComponent("modules/child")
    let childTrackingSHA = try upstreamGit(
      ["rev-parse", "refs/remotes/origin/main"], at: submodule)
    try upstreamGit(["commit", "--allow-empty", "-m", "Advance child origin"], at: child)
    XCTAssertNotEqual(childTrackingSHA, try upstreamGit(["rev-parse", "HEAD"], at: child))
    var profile = SiteProfile.defaultProfile
    profile.repositoryBaseURL = remote.absoluteString
    profile.repoOwner = base.lastPathComponent
    profile.repoName = "parent"
    profile.branch = "main"
    profile.rememberLocalRepositoryRoot(local)
    let headSHA = try upstreamGit(["rev-parse", "HEAD"], at: local)
    // A successful prepare must really fetch the parent, rather than skipping all transport.
    let staleSHA = try upstreamGit(["rev-parse", "HEAD^"], at: local)
    XCTAssertNotEqual(staleSHA, headSHA)
    try upstreamGit(["update-ref", "refs/remotes/origin/main", staleSHA], at: local)
    XCTAssertEqual(
      try upstreamGit(["rev-parse", "refs/remotes/origin/main"], at: local), staleSHA)
    XCTAssertEqual(try upstreamGit(["status", "--porcelain"], at: local), "")
    var workingFiles: [String: Data] = [:]
    for path in ["README.md", ".gitmodules", "modules/child/README.md"] {
      workingFiles[path] = try Data(contentsOf: local.appendingPathComponent(path))
    }
    return PopulatedSubmoduleFetchFixture(
      base: base, root: local, profile: profile, headSHA: headSHA,
      childTrackingSHA: childTrackingSHA, workingFiles: workingFiles)
  }

  private func assertNonrecursiveFetchPreservedRepository(
    _ fixture: PopulatedSubmoduleFetchFixture,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertEqual(
      try upstreamGit(["rev-parse", "refs/remotes/origin/main"], at: fixture.root),
      fixture.headSHA, file: file, line: line)
    XCTAssertEqual(
      try upstreamGit(["rev-parse", "HEAD"], at: fixture.root), fixture.headSHA,
      file: file, line: line)
    for (path, bytes) in fixture.workingFiles {
      XCTAssertEqual(
        try Data(contentsOf: fixture.root.appendingPathComponent(path)), bytes, path,
        file: file, line: line)
    }
    XCTAssertEqual(
      try upstreamGit(
        ["rev-parse", "refs/remotes/origin/main"],
        at: fixture.root.appendingPathComponent("modules/child")
      ), fixture.childTrackingSHA, file: file, line: line)
    XCTAssertEqual(
      try upstreamGit(["status", "--porcelain"], at: fixture.root), "", file: file, line: line)
  }

  func testLocalTransportRequiresAnExplicitCompleteProfileDestination() throws {
    let fixture = try upstreamFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let expected = fixture.base.appendingPathComponent("authorized/site.git")
    let other = fixture.base.appendingPathComponent("foreign/site.git")
    var profile = fixture.profile
    profile.repositoryBaseURL = expected.absoluteString
    let service = LocalRepositoryService()
    try upstreamGit(["remote", "set-url", "origin", other.path], at: fixture.root)
    XCTAssertTrue(
      service.remoteFileSnapshots(
        profile: profile,
        repositoryPaths: ["content/posts/remote.md"]
      ).isEmpty)
    try upstreamGit(["remote", "set-url", "origin", expected.path], at: fixture.root)
    XCTAssertEqual(
      service.remoteFileSnapshots(
        profile: profile,
        repositoryPaths: ["content/posts/remote.md"]
      ).count, 1)
  }

  func testExplicitEnterpriseAPISuffixesAuthorizeTheirMatchingGitHostOnly() throws {
    for provider in RepositoryProvider.allCases {
      let fixture = try upstreamFixture()
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let host = provider == .github ? "github.enterprise.example" : "gitlab.enterprise.example"
      let suffix = provider == .github ? "api/v3" : "api/v4"
      try upstreamGit(
        ["remote", "set-url", "origin", "https://\(host)/authorized/site.git"], at: fixture.root)
      var profile = fixture.profile
      profile.repositoryProvider = provider
      profile.repositoryBaseURL = "https://\(host)/\(suffix)/"
      let service = LocalRepositoryService()
      XCTAssertEqual(
        service.remoteFileSnapshots(
          profile: profile,
          repositoryPaths: ["content/posts/remote.md"]
        ).count, 1)
      profile.repositoryBaseURL = "https://\(host)/unsupported/path"
      XCTAssertTrue(
        service.remoteFileSnapshots(
          profile: profile,
          repositoryPaths: ["content/posts/remote.md"]
        ).isEmpty)
      profile.repositoryBaseURL = "https://\(host):8443/\(suffix)"
      XCTAssertTrue(
        service.remoteFileSnapshots(
          profile: profile,
          repositoryPaths: ["content/posts/remote.md"]
        ).isEmpty)
    }
  }

  func testDirectoriesWithoutGitAndDetachedHeadsKeepLocalScanningAvailable() throws {
    let plain = FileManager.default.temporaryDirectory.appendingPathComponent(
      "NonGitUpstream-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: plain) }
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    var profile = SiteProfile.defaultProfile
    profile.rememberLocalRepositoryRoot(plain)
    let service = LocalRepositoryService()
    XCTAssertEqual(service.fetchUpstream(profile: profile).status, .skipped)
    XCTAssertFalse(service.scan(profile: profile).hasGitDirectory)
    XCTAssertEqual(service.fetchUpstream(profile: .defaultProfile).status, .skipped)
    let fixture = try upstreamFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try upstreamGit(["checkout", "--detach"], at: fixture.root)
    XCTAssertEqual(service.fetchUpstream(profile: fixture.profile).status, .skipped)
    XCTAssertTrue(service.scan(profile: fixture.profile).branchStatus?.isDetached == true)
  }

  func testDifferentUpstreamBranchCannotSupplySiteArticles() throws {
    let fixture = try upstreamFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try upstreamGit(
      ["update-ref", "refs/remotes/origin/other", fixture.remoteSHA], at: fixture.root)
    try upstreamGit(["config", "branch.main.merge", "refs/heads/other"], at: fixture.root)
    XCTAssertTrue(
      LocalRepositoryService().remoteFileSnapshots(
        profile: fixture.profile,
        repositoryPaths: ["content/posts/remote.md"]
      ).isEmpty)
  }
}

@MainActor
final class RepositoryAutoSyncUpstreamAuthorizationTests: XCTestCase {
  func testAutomaticImportWithoutFetchRejectsForeignUpstream() async throws {
    let fixture = try upstreamFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let store = try await autoImportStore(fixture)
    try upstreamGit(
      ["remote", "set-url", "origin", "https://github.com/foreign/site.git"], at: fixture.root)
    let before = store.drafts
    _ = await store.runRepositoryAutoSync(now: Date(timeIntervalSince1970: 1_900_000_000))
    XCTAssertEqual(store.drafts, before)
    XCTAssertEqual(store.repositoryAutoSyncState.status, .fetchFailed)
  }

  #if DEBUG
    func testChangedDestinationBeforeImportRejectsWholeBatchIncludingDeletions() async throws {
      for deletion in [false, true] {
        let fixture = try upstreamFixture(deletion: deletion)
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = try await autoImportStore(fixture)
        let before = store.drafts
        store.repositoryStore.repositoryAutoSyncBeforeImportTestHook = {
          _ = try? upstreamGit(
            ["remote", "set-url", "origin", "https://github.com/foreign/site.git"], at: fixture.root
          )
        }
        _ = await store.runRepositoryAutoSync(now: Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(store.drafts, before)
        XCTAssertEqual(store.repositoryAutoSyncState.status, .fetchFailed)
        XCTAssertEqual(
          try upstreamGit(["remote", "get-url", "origin"], at: fixture.root),
          "https://github.com/foreign/site.git")
      }
    }

    func testSameIDProfileChangesBeforeImportRejectInsertions() async throws {
      try await checkSameIDProfileChangesBeforeImport(effect: "insert")
    }

    func testSameIDProfileChangesBeforeImportRejectUpdates() async throws {
      try await checkSameIDProfileChangesBeforeImport(effect: "update")
    }

    func testSameIDProfileChangesBeforeImportRejectDeletions() async throws {
      try await checkSameIDProfileChangesBeforeImport(effect: "deletion")
    }

    private func checkSameIDProfileChangesBeforeImport(effect: String) async throws {
      let changedFields = [
        "provider", "baseURL", "owner", "repository", "branch", "contentRoot", "assetRoot",
        "markdownPathPattern",
      ]
      for change in changedFields {
        let fixture = try upstreamFixture(deletion: effect == "deletion")
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = try await autoImportStore(fixture)
        if effect != "insert" {
          var existing = ArticleDraft(
            siteProfileID: store.activeProfileID,
            title: "Original article",
            slug: "remote",
            bodyMarkdown: "Original body",
            repositoryPath: "content/posts/remote.md",
            repositorySHA: "original-sha")
          existing.normalizeRepositoryBinding(for: store.activeProfile)
          existing.repositoryImportFingerprint = existing.repositoryContentFingerprint
          store.setDrafts([existing])
        }
        let originalID = store.activeProfileID
        let originalRoot = store.activeProfile.localRepositoryRootPath
        var draftsAfterProfileEdit: [ArticleDraft]?
        store.repositoryStore.repositoryAutoSyncBeforeImportTestHook = {
          var profile = store.activeProfile
          switch change {
          case "provider": profile.repositoryProvider = .gitlab
          case "baseURL": profile.repositoryBaseURL = "https://git.example.invalid"
          case "owner": profile.repoOwner = "different-owner"
          case "repository": profile.repoName = "different-site"
          case "branch": profile.branch = "different-branch"
          case "contentRoot": profile.contentRoot = "different-content"
          case "assetRoot": profile.assetRoot = "different-assets"
          case "markdownPathPattern":
            profile.markdownPathPattern = "content/other/{slug}.md"
          default: XCTFail("Unknown profile edit: \(change)")
          }
          store.updateActiveProfile(profile)
          // The settings edit may intentionally normalize existing bindings.
          // Only subsequent importer mutations must be rejected.
          draftsAfterProfileEdit = store.drafts
        }

        _ = await store.runRepositoryAutoSync(now: Date(timeIntervalSince1970: 1_900_000_000))

        let context = "\(change), \(effect)"
        let expectedDrafts = try XCTUnwrap(draftsAfterProfileEdit, context)
        XCTAssertEqual(store.activeProfileID, originalID, context)
        XCTAssertEqual(store.activeProfile.localRepositoryRootPath, originalRoot, context)
        XCTAssertEqual(store.drafts, expectedDrafts, context)
        XCTAssertNil(store.repositoryAutoSyncState.lastAutoImportAt, context)
        XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportedArticleCount, 0, context)
        XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportDeletionCount, 0, context)
      }
    }

    func testUnchangedProfileImportsAndUpdatesRemoteArticleWhilePreservingLocalDraft() async throws
    {
      for updateExisting in [false, true] {
        let fixture = try upstreamFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let store = try await autoImportStore(fixture)
        let local = ArticleDraft(
          siteProfileID: store.activeProfileID,
          title: "Local work",
          slug: "local-work",
          bodyMarkdown: "Preserve this unpublished local text.")
        var drafts = [local]
        var existingID: UUID?
        if updateExisting {
          var existing = ArticleDraft(
            siteProfileID: store.activeProfileID,
            title: "Original article",
            slug: "remote",
            bodyMarkdown: "Original body",
            repositoryPath: "content/posts/remote.md",
            repositorySHA: "original-sha")
          existing.normalizeRepositoryBinding(for: store.activeProfile)
          existing.repositoryImportFingerprint = existing.repositoryContentFingerprint
          existingID = existing.id
          drafts.append(existing)
        }
        store.setDrafts(drafts)
        let preservedLocal = try XCTUnwrap(store.drafts.first { $0.id == local.id })
        let originalProfile = store.activeProfile
        var reachedImport = false
        store.repositoryStore.repositoryAutoSyncBeforeImportTestHook = {
          reachedImport = true
          XCTAssertEqual(store.activeProfile, originalProfile)
        }
        let now = Date(timeIntervalSince1970: 1_900_000_000)

        let didRun = await store.runRepositoryAutoSync(now: now)

        XCTAssertTrue(didRun)
        XCTAssertTrue(reachedImport)
        XCTAssertEqual(store.repositoryAutoSyncState.status, .scanned)
        XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportAt, now)
        XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportedArticleCount, 1)
        XCTAssertEqual(store.drafts.first { $0.id == local.id }, preservedLocal)
        let imported = try XCTUnwrap(
          store.drafts.first { $0.repositoryPath == "content/posts/remote.md" })
        if let existingID { XCTAssertEqual(imported.id, existingID) }
        XCTAssertEqual(imported.title, "Remote article")
        XCTAssertEqual(imported.bodyMarkdown, "Remote body")
        XCTAssertEqual(imported.siteProfileID, originalProfile.id)
        XCTAssertEqual(imported.repositoryImportFingerprint, imported.repositoryContentFingerprint)
      }
    }
  #endif

  private func autoImportStore(_ fixture: UpstreamBoundaryFixture) async throws -> WorkbenchStore {
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: fixture.base.appendingPathComponent("workspace.json")),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    await store.rememberRepositoryRootAsync(fixture.root)
    store.updateActiveProfile { profile in
      profile.repositoryProvider = .github
      profile.repositoryBaseURL = "https://api.github.com"
      profile.repoOwner = "authorized"
      profile.repoName = "site"
      profile.branch = "main"
      profile.contentRoot = "content"
      profile.markdownPathPattern = "content/posts/{slug}.md"
    }
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: true,
        intervalMinutes: 5, fetchBeforeScan: false, autoImportRemoteArticles: true))
    return store
  }
}

private struct UpstreamBoundaryFixture {
  let base: URL
  let root: URL
  let profile: SiteProfile
  let remoteSHA: String
}

private func upstreamFixture(deletion: Bool = false) throws -> UpstreamBoundaryFixture {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent(
    "UpstreamAuthorization-\(UUID().uuidString)", isDirectory: true)
  let root = base.appendingPathComponent("local", isDirectory: true)
  try FileManager.default.createDirectory(
    at: root.appendingPathComponent("content/posts"),
    withIntermediateDirectories: true)
  try upstreamGit(["init", "-b", "main"], at: root)
  try upstreamGit(["config", "user.name", "Boundary Tests"], at: root)
  try upstreamGit(["config", "user.email", "tests@example.invalid"], at: root)
  try "base\n".write(
    to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
  let article = root.appendingPathComponent("content/posts/remote.md")
  if deletion {
    try "---\ntitle: Original article\n---\nOriginal body\n".write(
      to: article, atomically: true, encoding: .utf8)
  }
  try upstreamGit(["add", "--", "."], at: root)
  try upstreamGit(["commit", "-m", "base"], at: root)
  try upstreamGit(["switch", "-c", "remote-work"], at: root)
  if deletion {
    try upstreamGit(["rm", "--", "content/posts/remote.md"], at: root)
  } else {
    try "---\ntitle: Remote article\n---\nRemote body\n".write(
      to: article, atomically: true, encoding: .utf8)
    try upstreamGit(["add", "--", "content/posts/remote.md"], at: root)
  }
  try upstreamGit(["commit", "-m", "remote change"], at: root)
  let remoteSHA = try upstreamGit(["rev-parse", "HEAD"], at: root)
  try upstreamGit(["switch", "main"], at: root)
  try upstreamGit(["remote", "add", "origin", "https://github.com/authorized/site.git"], at: root)
  try upstreamGit(["update-ref", "refs/remotes/origin/main", remoteSHA], at: root)
  try upstreamGit(["config", "branch.main.remote", "origin"], at: root)
  try upstreamGit(["config", "branch.main.merge", "refs/heads/main"], at: root)
  var profile = SiteProfile.defaultProfile
  profile.repositoryProvider = .github
  profile.repoOwner = "authorized"
  profile.repoName = "site"
  profile.branch = "main"
  profile.rememberLocalRepositoryRoot(root)
  return UpstreamBoundaryFixture(base: base, root: root, profile: profile, remoteSHA: remoteSHA)
}

@discardableResult
private func upstreamGit(_ arguments: [String], at root: URL) throws -> String {
  try gitTestCommand(arguments, rootURL: root, errorDomain: "UpstreamAuthorizationTests")
}

private func fetchRecordingGit(at base: URL) throws -> URL {
  let executable = base.appendingPathComponent("git-fixture")
  let marker = base.appendingPathComponent("fetch").path.replacingOccurrences(
    of: "'", with: "'\\''")
  try """
  #!/bin/sh
  case " $* " in
    *" fetch "*) printf '%s\\n' "$@" > '\(marker)'; exit 0 ;;
  esac
  exec /usr/bin/git "$@"
  """.write(to: executable, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
  return executable
}

final class LocalRepositoryMetadataLayoutTests: XCTestCase {
  func testProfileFetchNeverExecutesUninspectedMetadataConfiguration() throws {
    for layout in ["bare", "gitfile", "commondir"] {
      let fixture = try profileMetadataFixture(layout: layout)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let fetch = LocalRepositoryService().fetchUpstream(profile: fixture.profile)
      XCTAssertEqual(fetch.status, .failed, layout)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path), layout)
    }
  }

  func testProfileFetchPreservesBenignBareAndWhitespaceMetadataLayouts() throws {
    for layout in ["bare", "gitfile", "commondir"] {
      let fixture = try profileMetadataFixture(layout: layout, malicious: false)
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      XCTAssertEqual(
        LocalRepositoryService().fetchUpstream(profile: fixture.profile).status, .succeeded, layout)
      XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.marker.path), layout)
    }
  }

  private func profileMetadataFixture(layout: String, malicious: Bool = true) throws -> (
    base: URL, profile: SiteProfile, marker: URL
  ) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ProfileMetadataLayout-\(UUID().uuidString)", isDirectory: true)
    let root = base.appendingPathComponent("selected", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ arguments: [String], at directory: URL? = nil) throws {
      try gitTestCommand(
        arguments, rootURL: directory ?? root, errorDomain: "ProfileMetadataLayoutTests")
    }
    try git(["init", "-b", "main"])
    try git(["config", "user.name", "Boundary Tests"])
    try git(["config", "user.email", "tests@example.invalid"])
    try git(["commit", "--allow-empty", "-m", "base"])
    if layout == "bare" {
      let bare = base.appendingPathComponent("bare", isDirectory: true)
      try git(["clone", "--bare", root.path, bare.path], at: base)
      try FileManager.default.removeItem(at: root)
      try FileManager.default.moveItem(at: bare, to: root)
    }
    let benignRemote = base.appendingPathComponent("upstream.git", isDirectory: true)
    if !malicious { try git(["clone", "--bare", root.path, benignRemote.path], at: base) }
    try? git(["remote", "remove", "origin"])
    try git([
      "remote", "add", "origin",
      malicious ? "git@github.com:authorized/site.git" : benignRemote.path,
    ])
    try git(["update-ref", "refs/remotes/origin/main", "HEAD"])
    try git(["config", "branch.main.remote", "origin"])
    try git(["config", "branch.main.merge", "refs/heads/main"])
    let marker = base.appendingPathComponent("ssh-command-ran")
    let markerPath = marker.path.replacingOccurrences(of: "'", with: "'\\''")
    if malicious {
      try git(["config", "core.sshCommand", "printf marker > '\(markerPath)'; exit 1 #"])
    }
    let lineEnding = malicious ? "\n" : "\r\n"
    if layout == "gitfile" {
      try FileManager.default.moveItem(
        at: root.appendingPathComponent(".git"), to: root.appendingPathComponent("metadata "))
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("metadata"), withIntermediateDirectories: true)
      try "[core]\n bare = false\n".write(
        to: root.appendingPathComponent("metadata/config"), atomically: true, encoding: .utf8)
      try "gitdir: metadata \(lineEnding)".write(
        to: root.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    } else if layout == "commondir" {
      let head = try Data(contentsOf: root.appendingPathComponent(".git/HEAD"))
      try FileManager.default.moveItem(
        at: root.appendingPathComponent(".git"), to: root.appendingPathComponent("common "))
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
      try head.write(to: root.appendingPathComponent(".git/HEAD"))
      try "../common \(lineEnding)".write(
        to: root.appendingPathComponent(".git/commondir"), atomically: true, encoding: .utf8)
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("common"), withIntermediateDirectories: true)
      try "[core]\n bare = false\n".write(
        to: root.appendingPathComponent("common/config"), atomically: true, encoding: .utf8)
    }
    var profile = SiteProfile.defaultProfile
    profile.repoOwner = "authorized"
    profile.repoName = "site"
    if !malicious { profile.repositoryBaseURL = benignRemote.absoluteString }
    profile.rememberLocalRepositoryRoot(root)
    return (base, profile, marker)
  }

}
