import Foundation
import PublishingCoreSupport
import PublishingGitCore
import XCTest
import os

@testable import PublishingWorkbenchCore

final class RepositoryPublishSafetyAnalyzerTests: XCTestCase {
  func testWarnsForStructuralDeleteWithoutBlocking() {
    let report = analyze([
      entry(.deleted, "content/posts/2026/_index.md")
    ])

    XCTAssertEqual(report.warnings.map(\.code), [.structuralDelete])
    XCTAssertTrue(report.canPublish)
  }

  func testWarnsForCrossSectionMoveWithoutBlocking() {
    let report = analyze([
      entry(
        .renamed,
        "content/posts/2026/gallery/index.md",
        sourcePath: "content/gallery/trip/index.md"
      )
    ])

    XCTAssertEqual(report.warnings.map(\.code), [.crossSectionMove])
    XCTAssertTrue(report.canPublish)
  }

  func testWarnsForMassDeleteWithoutBlocking() {
    let report = analyze(
      (0..<10).map {
        entry(.deleted, "content/projects/project-\($0).md")
      })

    XCTAssertEqual(report.warnings.map(\.code), [.massDelete])
    XCTAssertTrue(report.canPublish)
  }

  func testWarnsForMassContentRewriteWithoutBlocking() {
    let report = analyze(
      (0..<25).map {
        entry(.modified, "content/posts/post-\($0).md")
      })

    XCTAssertEqual(report.warnings.map(\.code), [.massContentRewrite])
    XCTAssertTrue(report.canPublish)
  }

  func testWarnsWhenContentAndGuardChangeTogether() {
    let report = analyze([
      entry(.modified, "content/posts/article.md"),
      entry(.modified, "scripts/check.sh"),
    ])

    XCTAssertEqual(report.warnings.map(\.code), [.publishGuardChanged])
  }

  func testAllowsOrdinaryArticleAndImageChanges() {
    let report = analyze([
      entry(.modified, "content/posts/article.md"),
      entry(.added, "static/images/photo.png"),
    ])

    XCTAssertTrue(report.diagnostics.isEmpty)
    XCTAssertTrue(report.canPublish)
  }

  private func analyze(
    _ entries: [RepositoryWorktreePublishEntry]
  ) -> RepositoryPublishSafetyReport {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.contentRoot = "content"
    let snapshot = RepositoryWorktreePublishSnapshot(
      repositoryRoot: "/tmp/site",
      gitCommonDirectory: "/tmp/site/.git",
      branch: "main",
      headSHA: "head",
      originURL: "https://example.com/owner/site.git",
      remoteBranchSHA: "head",
      statusFingerprint: "status",
      entries: entries
    )
    return RepositoryPublishSafetyAnalyzer().analyze(snapshot: snapshot, profile: profile)
  }

  private func entry(
    _ kind: RepositoryWorktreePublishEntryKind,
    _ path: String,
    sourcePath: String? = nil
  ) -> RepositoryWorktreePublishEntry {
    RepositoryWorktreePublishEntry(
      kind: kind,
      status: String(kind.rawValue.prefix(1)).uppercased(),
      path: path,
      sourcePath: sourcePath,
      byteSize: kind == .deleted ? 0 : 10,
      mode: kind == .deleted ? nil : "100644",
      blobOID: kind == .deleted ? nil : "blob"
    )
  }
}

final class RepositoryScopedPreflightTests: XCTestCase {
  func testSnapshotSizeAndSameSizeContentDriftStopBeforeSiteRunner() throws {
    let reviewedData = Data("reviewed\n".utf8)
    let replacements = [
      ("size drift", Data("reviewed with a later edit\n".utf8)),
      ("same-size content drift", Data("replaced\n".utf8)),
    ]
    for (scenario, replacement) in replacements {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.root) }
      let target = fixture.root.appendingPathComponent("content/posts/target.md")
      try reviewedData.write(to: target)
      let reviewedBlob = try git(["hash-object", target.path], at: fixture.root)
        .trimmedForPublishing
      let snapshot = fixture.snapshot(entries: [
        .init(
          kind: .modified, status: " M", path: "content/posts/target.md",
          byteSize: Int64(reviewedData.count), mode: "100644", blobOID: reviewedBlob)
      ])
      try replacement.write(to: target)
      let indexURL = fixture.root.appendingPathComponent(".git/index")
      let beforeStatus = try git(
        ["status", "--porcelain=v1", "--untracked-files=all"], at: fixture.root)
      let beforeIndex = try Data(contentsOf: indexURL)
      let called = LockedBool()
      let service = RepositoryPublishPreflightService(
        commandRunner: RepositoryPublishPreflightCommandRunner { _ in
          called.setTrue()
          return .init(termination: .exited, exitStatus: 0)
        }, authorizationProvider: { $0.authorize() }, trustedZolaExecutable: { "/usr/bin/true" })

      XCTAssertThrowsError(
        try RepositoryScopedPreflight.run(
          profile: fixture.profile, snapshot: snapshot, git: GitCommandRunner(), service: service),
        scenario
      ) {
        XCTAssertEqual($0 as? RepositoryWorktreePublishError, .snapshotDrift, scenario)
      }
      XCTAssertFalse(called.value, scenario)
      XCTAssertEqual(try Data(contentsOf: target), replacement, scenario)
      XCTAssertEqual(try Data(contentsOf: indexURL), beforeIndex, scenario)
      XCTAssertEqual(
        try git(["status", "--porcelain=v1", "--untracked-files=all"], at: fixture.root),
        beforeStatus, scenario)
      XCTAssertEqual(
        try git(["rev-parse", "HEAD"], at: fixture.root).trimmedForPublishing, fixture.head,
        scenario)
    }
  }

  func testNodePreflightCopiesInstalledDependenciesWithoutUnreviewedSourceEdits() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let packageURL = fixture.root.appendingPathComponent("package.json")
    let committedPackage = Data("{\"name\":\"scoped-fixture\",\"private\":true}\n".utf8)
    try committedPackage.write(to: packageURL)
    try Data("node_modules/\n".utf8).write(to: fixture.root.appendingPathComponent(".gitignore"))
    _ = try git(["add", "--", "package.json", ".gitignore"], at: fixture.root)
    _ = try git(["commit", "-m", "Astro fixture"], at: fixture.root)
    let head = try git(["rev-parse", "HEAD"], at: fixture.root).trimmedForPublishing
    let dependencyDirectory = fixture.root.appendingPathComponent("node_modules/.bin")
    try FileManager.default.createDirectory(
      at: dependencyDirectory, withIntermediateDirectories: true)
    let dependencyData = Data("installed fixture dependency\n".utf8)
    let dependencyURL = dependencyDirectory.appendingPathComponent("astro")
    try dependencyData.write(to: dependencyURL)
    let target = fixture.root.appendingPathComponent("content/posts/target.md")
    let reviewedData = Data("reviewed article\n".utf8)
    try reviewedData.write(to: target)
    let blob = try git(["hash-object", target.path], at: fixture.root).trimmedForPublishing
    let snapshot = fixture.snapshot(
      entries: [
        .init(
          kind: .modified, status: " M", path: "content/posts/target.md",
          byteSize: Int64(reviewedData.count), mode: "100644", blobOID: blob)
      ], head: head)
    let unreviewedPackage = Data("{\"name\":\"unreviewed-config\"}\n".utf8)
    try unreviewedPackage.write(to: packageURL)
    let sibling = fixture.root.appendingPathComponent("content/posts/unrelated.md")
    let siblingData = Data("unreviewed sibling\n".utf8)
    try siblingData.write(to: sibling)
    let indexURL = fixture.root.appendingPathComponent(".git/index")
    let beforeStatus = try git(
      ["status", "--porcelain=v1", "--untracked-files=all"], at: fixture.root)
    let beforeIndex = try Data(contentsOf: indexURL)
    let seen = LockedStringSet()
    let stages = LockedStringSet()
    let runner = RepositoryPublishPreflightCommandRunner { command in
      seen.insert(command.workingDirectoryPath)
      stages.insert(command.stage.rawValue)
      let staged = URL(fileURLWithPath: command.workingDirectoryPath)
      XCTAssertNotEqual(staged.path, fixture.root.resolvingSymlinksInPath().path)
      XCTAssertFalse(staged.path.hasPrefix(fixture.root.resolvingSymlinksInPath().path + "/"))
      do {
        let stagedDependency = try Data(
          contentsOf: staged.appendingPathComponent("node_modules/.bin/astro"))
        let stagedPackage = try Data(contentsOf: staged.appendingPathComponent("package.json"))
        let stagedArticle = try Data(
          contentsOf: staged.appendingPathComponent("content/posts/target.md"))
        XCTAssertEqual(stagedDependency, dependencyData)
        XCTAssertEqual(stagedPackage, committedPackage)
        XCTAssertEqual(stagedArticle, reviewedData)
      } catch {
        XCTFail("Unable to inspect staged preflight inputs: \(error)")
        return .init(termination: .launchFailed)
      }
      XCTAssertFalse(
        FileManager.default.fileExists(
          atPath: staged.appendingPathComponent("content/posts/unrelated.md").path))
      return .init(termination: .exited, exitStatus: 0)
    }
    let service = RepositoryPublishPreflightService(
      commandRunner: runner,
      authorizationProvider: { $0.authorize() }, trustedExecutable: { _ in "/usr/bin/true" })
    var profile = fixture.profile
    profile.siteKind = .astro

    let result = try RepositoryScopedPreflight.run(
      profile: profile, snapshot: snapshot, git: GitCommandRunner(), service: service)

    XCTAssertEqual(result.outcome, .passed)
    XCTAssertEqual(stages.values, Set(["check", "build"]))
    XCTAssertEqual(seen.values.count, 1)
    for path in seen.values { XCTAssertFalse(FileManager.default.fileExists(atPath: path)) }
    XCTAssertEqual(try Data(contentsOf: target), reviewedData)
    XCTAssertEqual(try Data(contentsOf: packageURL), unreviewedPackage)
    XCTAssertEqual(try Data(contentsOf: sibling), siblingData)
    XCTAssertEqual(try Data(contentsOf: dependencyURL), dependencyData)
    XCTAssertEqual(try Data(contentsOf: indexURL), beforeIndex)
    XCTAssertEqual(
      try git(["status", "--porcelain=v1", "--untracked-files=all"], at: fixture.root),
      beforeStatus)
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.root).trimmedForPublishing, head)
    XCTAssertTrue(try git(["ls-files", "--", "node_modules"], at: fixture.root).isEmpty)
  }

  func testPreflightUsesSnapshotOverlayAndExcludesUnrelatedDirtyFiles() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let target = fixture.root.appendingPathComponent("content/posts/target.md")
    try Data("updated target\n".utf8).write(to: target)
    let invalidSibling = fixture.root.appendingPathComponent("content/posts/unrelated.md")
    try Data("invalid sibling\n".utf8).write(to: invalidSibling)
    try Data("invalid config\n".utf8).write(
      to: fixture.root.appendingPathComponent("unrelated.toml"))
    let targetData = try Data(contentsOf: target)
    let targetBlob = try git(["hash-object", target.path], at: fixture.root).trimmedForPublishing
    let snapshot = fixture.snapshot(entries: [
      .init(
        kind: .modified, status: " M", path: "content/posts/target.md",
        byteSize: Int64(targetData.count), mode: "100644", blobOID: targetBlob)
    ])
    let seen = LockedStringSet()
    let runner = RepositoryPublishPreflightCommandRunner { command in
      seen.insert(command.workingDirectoryPath)
      let root = URL(fileURLWithPath: command.workingDirectoryPath)
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: root.appendingPathComponent("config.toml").path))
      XCTAssertEqual(
        try? String(
          contentsOf: root.appendingPathComponent("content/posts/target.md"), encoding: .utf8),
        "updated target\n")
      XCTAssertFalse(
        FileManager.default.fileExists(
          atPath: root.appendingPathComponent("content/posts/unrelated.md").path))
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: root.appendingPathComponent("unrelated.toml").path))
      return .init(termination: .exited, exitStatus: 0)
    }
    let service = RepositoryPublishPreflightService(
      commandRunner: runner,
      authorizationProvider: { $0.authorize() }, trustedZolaExecutable: { "/usr/bin/true" })

    let result = try RepositoryScopedPreflight.run(
      profile: fixture.profile, snapshot: snapshot, git: GitCommandRunner(), service: service)

    XCTAssertEqual(result.outcome, .passed)
    XCTAssertEqual(seen.values.count, 1)
  }

  func testFailingRunnerBlocksPublicationAndLeavesWorktreeAndIndexUnchanged() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let target = fixture.root.appendingPathComponent("content/posts/target.md")
    try Data("updated target\n".utf8).write(to: target)
    try Data("staged sibling\n".utf8).write(to: fixture.root.appendingPathComponent("staged.md"))
    _ = try git(["add", "--", "staged.md"], at: fixture.root)
    let indexDiff = ["diff", "--cached", "--binary", "--no-ext-diff", "--no-textconv", "--"]
    let beforeIndex = try git(indexDiff, at: fixture.root)
    let beforeStatus = try git(
      ["status", "--porcelain=v1", "--untracked-files=all"], at: fixture.root)
    let targetData = try Data(contentsOf: target)
    let blob = try git(["hash-object", target.path], at: fixture.root).trimmedForPublishing
    let snapshot = fixture.snapshot(entries: [
      .init(
        kind: .modified, status: " M", path: "content/posts/target.md",
        byteSize: Int64(targetData.count), mode: "100644", blobOID: blob)
    ])
    let service = RepositoryPublishPreflightService(
      commandRunner: RepositoryPublishPreflightCommandRunner { _ in
        .init(termination: .exited, exitStatus: 1, standardError: "rejected")
      }, authorizationProvider: { $0.authorize() }, trustedZolaExecutable: { "/usr/bin/true" })

    let result = try RepositoryScopedPreflight.run(
      profile: fixture.profile, snapshot: snapshot, git: GitCommandRunner(), service: service)

    XCTAssertTrue(result.blocksPublication)
    XCTAssertEqual(result.outcome, .failed(.checkFailed))
    XCTAssertEqual(try git(indexDiff, at: fixture.root), beforeIndex)
    XCTAssertEqual(
      try git(["status", "--porcelain=v1", "--untracked-files=all"], at: fixture.root), beforeStatus
    )
    XCTAssertEqual(
      try git(["rev-parse", "HEAD"], at: fixture.root).trimmedForPublishing, fixture.head)
  }

  func testSnapshotDeletionRemovesTargetFromOverlay() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let snapshot = fixture.snapshot(entries: [
      .init(kind: .deleted, status: " D", path: "content/posts/target.md")
    ])
    let runner = RepositoryPublishPreflightCommandRunner { command in
      let root = URL(fileURLWithPath: command.workingDirectoryPath)
      XCTAssertFalse(
        FileManager.default.fileExists(
          atPath: root.appendingPathComponent("content/posts/target.md").path))
      return .init(termination: .exited, exitStatus: 0)
    }
    let service = RepositoryPublishPreflightService(
      commandRunner: runner,
      authorizationProvider: { $0.authorize() }, trustedZolaExecutable: { "/usr/bin/true" })

    let result = try RepositoryScopedPreflight.run(
      profile: fixture.profile, snapshot: snapshot, git: GitCommandRunner(), service: service)

    XCTAssertEqual(result.outcome, .passed)
  }

  func testBaselineSymlinkIsRejectedBeforeSiteRunner() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try FileManager.default.createSymbolicLink(
      at: fixture.root.appendingPathComponent("content/posts/escape.md"),
      withDestinationURL: URL(fileURLWithPath: "/tmp/outside.md"))
    _ = try git(["add", "--", "content/posts/escape.md"], at: fixture.root)
    _ = try git(["commit", "-m", "symlink"], at: fixture.root)
    let currentHead = try git(["rev-parse", "HEAD"], at: fixture.root).trimmedForPublishing
    let snapshot = fixture.snapshot(entries: [], head: currentHead)
    let called = LockedBool()
    let service = RepositoryPublishPreflightService(
      commandRunner: RepositoryPublishPreflightCommandRunner { _ in
        called.setTrue()
        return .init(termination: .exited, exitStatus: 0)
      }, authorizationProvider: { $0.authorize() }, trustedZolaExecutable: { "/usr/bin/true" })

    XCTAssertThrowsError(
      try RepositoryScopedPreflight.run(
        profile: fixture.profile, snapshot: snapshot, git: GitCommandRunner(), service: service)
    ) {
      XCTAssertEqual(
        $0 as? RepositoryWorktreePublishError,
        .invalidRepository("单篇构建快照不能包含符号链接或未展开的子模块。"))
    }
    XCTAssertFalse(called.value)
  }

  private struct Fixture {
    let root: URL
    let profile: SiteProfile
    let head: String

    func snapshot(entries: [RepositoryWorktreePublishEntry], head: String? = nil)
      -> RepositoryWorktreePublishSnapshot
    {
      .init(
        repositoryRoot: root.path, gitCommonDirectory: root.appendingPathComponent(".git").path,
        branch: "main", headSHA: head ?? self.head, originURL: "https://example.invalid/site.git",
        remoteBranchSHA: head ?? self.head, statusFingerprint: "", entries: entries)
    }
  }

  private func makeFixture() throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "repopress-scoped-preflight-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let posts = root.appendingPathComponent("content/posts", isDirectory: true)
    try FileManager.default.createDirectory(at: posts, withIntermediateDirectories: true)
    try Data("base_url = \"https://example.invalid\"\n".utf8).write(
      to: root.appendingPathComponent("config.toml"))
    try Data("original target\n".utf8).write(to: posts.appendingPathComponent("target.md"))
    let git = GitCommandRunner()
    XCTAssertEqual(git.run(["init", "-b", "main"], rootURL: root).terminationStatus, 0)
    XCTAssertEqual(
      git.run(["config", "user.email", "tests@example.invalid"], rootURL: root).terminationStatus, 0
    )
    XCTAssertEqual(git.run(["config", "user.name", "Tests"], rootURL: root).terminationStatus, 0)
    XCTAssertEqual(git.run(["add", "."], rootURL: root).terminationStatus, 0)
    XCTAssertEqual(git.run(["commit", "-m", "fixture"], rootURL: root).terminationStatus, 0)
    let head = git.run(["rev-parse", "HEAD"], rootURL: root).standardOutput.trimmedForPublishing
    return Fixture(
      root: root, profile: SiteProfile(name: "Zola", localRepositoryRootPath: root.path), head: head
    )
  }

  private func git(_ arguments: [String], at root: URL) throws -> String {
    let result = GitCommandRunner().run(arguments, rootURL: root)
    guard result.terminationStatus == 0 else {
      throw NSError(
        domain: "RepositoryScopedPreflightTests", code: Int(result.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: result.output])
    }
    return result.standardOutput
  }
}

private final class LockedStringSet: Sendable {
  private let stored = OSAllocatedUnfairLock<Set<String>>(initialState: [])
  var values: Set<String> { stored.withLock { $0 } }
  func insert(_ value: String) { _ = stored.withLock { $0.insert(value) } }
}

private final class LockedBool: Sendable {
  private let stored = OSAllocatedUnfairLock(initialState: false)
  var value: Bool { stored.withLock { $0 } }
  func setTrue() { stored.withLock { $0 = true } }
}

final class RepositoryDraftSourceReviewTests: XCTestCase {
  func testDraftSourceIsWarnedAsPublicRepositoryContent() throws {
    let fixture = try makeFixture(frontMatter: "draft: true")
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    let diagnostics = try RepositoryDraftSourceReview.diagnostics(
      snapshot: fixture.snapshot(path: "content/posts/draft.md"))

    XCTAssertEqual(diagnostics.map(\.code), [.draftSourcePublication])
    XCTAssertEqual(diagnostics.first?.severity, .warning)
    XCTAssertEqual(diagnostics.first?.paths, ["content/posts/draft.md"])
  }

  func testPublishedSourceHasNoDraftSourceWarning() throws {
    let fixture = try makeFixture(frontMatter: "draft: false")
    defer { try? FileManager.default.removeItem(at: fixture.root) }

    XCTAssertTrue(
      try RepositoryDraftSourceReview.diagnostics(
        snapshot: fixture.snapshot(path: "content/posts/draft.md")
      ).isEmpty)
  }

  private struct Fixture {
    let root: URL
    let head: String

    func snapshot(path: String) -> RepositoryWorktreePublishSnapshot {
      .init(
        repositoryRoot: root.path, gitCommonDirectory: root.appendingPathComponent(".git").path,
        branch: "main", headSHA: head, originURL: "https://example.invalid/site.git",
        remoteBranchSHA: head, statusFingerprint: "",
        entries: [.init(kind: .modified, status: " M", path: path)])
    }
  }

  private func makeFixture(frontMatter: String) throws -> Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "repopress-draft-source-review-\(UUID().uuidString)", isDirectory: true)
    let article = root.appendingPathComponent("content/posts/draft.md")
    try FileManager.default.createDirectory(
      at: article.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "---\ntitle: Article\n\(frontMatter)\n---\n\nBody\n".write(
      to: article, atomically: true, encoding: .utf8)
    let git = GitCommandRunner()
    XCTAssertEqual(git.run(["init", "-b", "main"], rootURL: root).terminationStatus, 0)
    XCTAssertEqual(git.run(["add", "."], rootURL: root).terminationStatus, 0)
    XCTAssertEqual(
      git.run(
        [
          "-c", "user.email=tests@example.invalid", "-c", "user.name=Tests", "commit", "-m",
          "fixture",
        ], rootURL: root
      ).terminationStatus, 0)
    return Fixture(
      root: root,
      head: git.run(["rev-parse", "HEAD"], rootURL: root).standardOutput.trimmedForPublishing)
  }
}
