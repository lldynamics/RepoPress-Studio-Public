import Foundation
import PublishingGitCore
import XCTest

@testable import PublishingSyncCore

private struct StubSyncProfile: RepositorySyncProfile {
  var localRepositoryRootURL: URL?
  var branch: String
  var repoOwner: String
  var repoName: String
  var repositoryProvider: RepositoryProvider
  var customControlledExecution: Bool?

  var requiresControlledCommitExecution: Bool {
    if let customControlledExecution {
      return customControlledExecution
    }
    return false
  }
}

private struct DefaultExecutionSyncProfile: RepositorySyncProfile {
  var localRepositoryRootURL: URL?
  var branch: String
  var repoOwner: String
  var repoName: String
  var repositoryProvider: RepositoryProvider
}

final class PublishingSyncCoreModuleTests: XCTestCase {
  func testCommandBuilderMapsDecisionsAndQuotesHostileShellInputs() {
    let builder = RepositorySyncCommandBuilder()

    XCTAssertNil(
      builder.plan(
        input: RepositorySyncCommandInput(
          rootPath: "   ",
          hasGitDirectory: true,
          preferredBranch: "main"
        )
      )
    )

    let divergedPlan = builder.plan(
      input: RepositorySyncCommandInput(
        rootPath: "/tmp/My Site",
        hasGitDirectory: true,
        preferredBranch: "main",
        branchStatus: RepositoryBranchStatus(
          branchName: "main",
          upstreamName: "origin/main",
          aheadCount: 2,
          behindCount: 4
        )
      )
    )
    XCTAssertEqual(divergedPlan?.title, "先处理分叉")
    XCTAssertEqual(
      divergedPlan?.commands,
      [
        "cd '/tmp/My Site'",
        "git fetch --prune",
        "git status --short --branch",
        "git log --oneline --left-right --graph 'HEAD...@{upstream}'",
      ]
    )
    XCTAssertEqual(divergedPlan?.commandText, divergedPlan?.commands.joined(separator: "\n"))

    let detachedHostilePlan = builder.plan(
      input: RepositorySyncCommandInput(
        rootPath: "/tmp/$(touch /tmp/nope)",
        hasGitDirectory: true,
        preferredBranch: "release; rm -rf /",
        branchStatus: RepositoryBranchStatus(
          branchName: nil,
          upstreamName: nil,
          isDetached: true
        )
      )
    )
    XCTAssertEqual(detachedHostilePlan?.title, "切回发布分支")
    XCTAssertEqual(detachedHostilePlan?.commands.first, "cd '/tmp/$(touch /tmp/nope)'")
    XCTAssertEqual(detachedHostilePlan?.commands.last, "git switch 'release; rm -rf /'")
  }

  func testSyncProfileDefaultAndControlledCommitRebaseGuard() throws {
    let defaultProfile = DefaultExecutionSyncProfile(
      localRepositoryRootURL: URL(fileURLWithPath: "/tmp/site"),
      branch: "main",
      repoOwner: "repopress",
      repoName: "blog",
      repositoryProvider: .github
    )
    XCTAssertFalse(defaultProfile.requiresControlledCommitExecution)
    XCTAssertNoThrow(try defaultProfile.requireAutomaticRebaseAllowed())

    let controlledProfile = StubSyncProfile(
      localRepositoryRootURL: URL(fileURLWithPath: "/tmp/site"),
      branch: "main",
      repoOwner: "repopress",
      repoName: "blog",
      repositoryProvider: .github,
      customControlledExecution: true
    )
    XCTAssertThrowsError(try controlledProfile.requireAutomaticRebaseAllowed()) { error in
      XCTAssertEqual(error as? RepositoryControlledRebaseError, .requiresManualRebase)
      XCTAssertFalse((error.localizedDescription).isEmpty)
    }
  }

  func testSafeSyncAndRebaseConfirmationIdentityAndChangeIdentifiers() {
    let changeA = RepositorySafeSyncChange(
      status: "R",
      path: "b/c.md",
      sourcePath: "a",
      blobOID: "111",
      mode: "100644"
    )
    let changeB = RepositorySafeSyncChange(
      status: "R",
      path: "c.md",
      sourcePath: "a/b",
      blobOID: "111",
      mode: "100644"
    )
    XCTAssertNotEqual(changeA.id, changeB.id)

    let safeSnapshot = RepositorySafeSyncSnapshot(
      repositoryRoot: "/tmp/site",
      gitCommonDirectory: "/tmp/site/.git",
      branch: "main",
      upstream: "origin/main",
      originURL: "https://github.com/repopress/site.git",
      localHeadSHA: "aaaa",
      remoteHeadSHA: "bbbb",
      behindCount: 2,
      rawStatusFingerprint: "status-fp",
      remoteDiffFingerprint: "diff-fp",
      localChanges: [changeA],
      remoteChanges: [],
      identicalUntrackedCollisions: [
        RepositorySafeSyncCollision(
          path: "notes.md",
          localBlobOID: "deadbeef",
          remoteBlobOID: "deadbeef",
          mode: "100644"
        )
      ],
      fingerprint: "safe-sync-fp-1"
    )
    let safeConfirmation = RepositorySafeSyncConfirmation(snapshot: safeSnapshot)
    XCTAssertEqual(safeConfirmation.id, "safe-sync-fp-1")

    let rebaseChange = RepositoryRebaseSyncChange(
      status: "M",
      path: "content/post.md",
      worktreeBlobOID: "222",
      worktreeMode: "100644",
      indexBlobOID: "333",
      indexMode: "100644"
    )
    let rebaseSnapshot = RepositoryRebaseSyncSnapshot(
      repositoryRoot: "/tmp/site",
      gitCommonDirectory: "/tmp/site/.git",
      branch: "main",
      upstream: "origin/main",
      originURL: "https://github.com/repopress/site.git",
      localHeadSHA: "aaaa",
      remoteHeadSHA: "bbbb",
      aheadCount: 1,
      behindCount: 1,
      rawStatusFingerprint: "status-fp",
      stagedDiffFingerprint: "staged-fp",
      unstagedDiffFingerprint: "unstaged-fp",
      localChanges: [rebaseChange],
      fingerprint: "rebase-fp-1"
    )
    let rebaseConfirmation = RepositoryRebaseSyncConfirmation(snapshot: rebaseSnapshot)
    XCTAssertEqual(rebaseConfirmation.id, "rebase-fp-1")
  }

  func testSafeSyncIsolationMovesOriginalAndRestoresCopyWithoutOverwriting() throws {
    let baseURL = try makeTemporaryDirectory(prefix: "sync-isolation")
    defer { removeTemporaryDirectory(baseURL) }

    let rootURL = baseURL.appendingPathComponent("worktree", isDirectory: true)
    let gitURL = rootURL.appendingPathComponent(".git", isDirectory: true)
    let recoveryURL = baseURL.appendingPathComponent("recovery", isDirectory: true)
    let nestedDir = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    try FileManager.default.createDirectory(at: gitURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: recoveryURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

    let relativePath = "content/posts/collision.md"
    let worktreeFile = rootURL.appendingPathComponent(relativePath)
    try Data("original-body\n".utf8).write(to: worktreeFile, options: .atomic)

    let isolation = try RepositorySafeSyncIsolation(
      root: rootURL,
      gitDirectory: gitURL,
      recoveryCopy: recoveryURL,
      paths: [relativePath]
    )
    try isolation.moveOriginal(relativePath, from: rootURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: worktreeFile.path))
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: isolation.isolatedURL(for: relativePath).path)
    )

    let restoredWhenMissing = try isolation.restoreCopyIfMissing(relativePath, to: rootURL)
    XCTAssertTrue(restoredWhenMissing)
    XCTAssertEqual(try String(contentsOf: worktreeFile, encoding: .utf8), "original-body\n")

    try Data("concurrent-replacement\n".utf8).write(to: worktreeFile, options: .atomic)
    let restoredWhenPresent = try isolation.restoreCopyIfMissing(relativePath, to: rootURL)
    XCTAssertFalse(restoredWhenPresent)
    XCTAssertEqual(
      try String(contentsOf: worktreeFile, encoding: .utf8),
      "concurrent-replacement\n"
    )
  }

  private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func removeTemporaryDirectory(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      return
    }
  }
}
