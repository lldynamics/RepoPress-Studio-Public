import Foundation
import PublishingGitCore
import XCTest
import os

@testable import PublishingSyncCore

private struct StubSyncProfile: RepositorySyncProfile {
  var localRepositoryRootURL: URL?
  var branch: String
  var repoOwner: String
  var repoName: String
  var repositoryProvider: RepositoryProvider
  var customControlledExecution: Bool?
  var repositoryBaseURL = RepositoryProvider.github.defaultBaseURL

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

private final class SyncRecoveryPhaseRecorder: Sendable {
  private let storedPhases = OSAllocatedUnfairLock<[RepositoryRebaseRecoveryContext.Phase]>(
    initialState: []
  )

  func record(_ context: RepositoryRebaseRecoveryContext) {
    storedPhases.withLock { $0.append(context.phase) }
  }

  var phases: [RepositoryRebaseRecoveryContext.Phase] {
    storedPhases.withLock { $0 }
  }
}

final class PublishingSyncCoreModuleTests: XCTestCase {
  func testBatchedTreeQueriesMatchLiteralPathsAndRejectIncompleteOrUnexpectedRecords() throws {
    let oid = String(repeating: "a", count: 40)
    let names = ["folder/[1]*.md", "tab\t中文.md"]
    let rows = names.map { "100644 blob \(oid)\t\($0)\0" }
    func queries(_ text: String) -> RepositorySyncFileQueries {
      RepositorySyncFileQueries(
        output: { _ in text }, invalidLocal: RepositorySafeSyncError.unsafeLocalChanges)
    }
    let entries = try queries(rows.reversed().joined()).entries(for: names, in: .tree(oid))
    XCTAssertEqual(entries[names[0]]?.blobOID, oid)
    XCTAssertEqual(entries[names[1]]?.mode, "100644")
    for malformed in [
      "", rows[0], rows[0] + rows[0], rows.joined() + rows[0],
      String(rows.joined().dropLast()), rows[0] + "broken\0",
      rows[0] + "120000 blob \(oid)\t\(names[1])\0",
      rows[0] + "100644 tree \(oid)\t\(names[1])\0",
      rows[0] + "100644 blob bad\t\(names[1])\0",
      rows[0] + "100644 blob \(oid)\tother.md\0",
    ] {
      XCTAssertThrowsError(try queries(malformed).entries(for: names, in: .tree(oid)))
    }
    XCTAssertThrowsError(
      try queries("100644 blob \(oid)\té.md\0").entries(for: ["e\u{301}.md"], in: .tree(oid)))
    let staged = try queries("100755 \(oid) 0\t\(names[0])\0").entries(for: names, in: .index)
    XCTAssertEqual(staged[names[0]]?.mode, "100755")
    XCTAssertNil(staged[names[1]])
    for invalid in ["100644 \(oid) 2", "160000 \(oid) 0", "100644 bad 0"] {
      XCTAssertThrowsError(
        try queries("\(invalid)\t\(names[0])\0").entries(for: names, in: .index))
    }
  }

  func testGitBatchBoundsAndByteDistinctPathsAcrossBatches() throws {
    var batches: [[String]] = []
    let oid = String(repeating: "a", count: 40)
    let queries = RepositorySyncFileQueries(
      output: { arguments in
        let paths = Array(arguments.dropFirst(5))
        batches.append(paths)
        return paths.map { "100644 blob \(oid)\t\($0)\0" }.joined()
      }, invalidLocal: RepositorySafeSyncError.unsafeLocalChanges)
    let long = String(repeating: "文", count: 6000)
    let first = "é.md"
    let second = "e\u{301}.md"
    let result = try queries.entries(for: [long, long, long + "2"], in: .tree(oid))
    XCTAssertEqual(result.count, 2)
    XCTAssertEqual(batches, [[long], [long + "2"]])
    batches.removeAll()
    XCTAssertThrowsError(try queries.entries(for: [long + long], in: .tree(oid)))
    XCTAssertTrue(batches.isEmpty)
    let distinct = [first] + (0..<128).map { "file\($0)" } + [second]
    XCTAssertThrowsError(try queries.entries(for: distinct, in: .tree(oid)))
    XCTAssertEqual(batches.map(\.count), [128])
  }

  func testWorktreeBatchRequiresExactAttributeAndHashReplies() throws {
    let oid = String(repeating: "b", count: 64)
    let paths = ["a.md", "b.md"]
    let attrs = paths.map { "\($0)\0filter\0unspecified\0\($0)\0working-tree-encoding\0unset\0" }
    func blobs(_ attributes: String, _ hashes: String) throws -> [String: String] {
      let queries = RepositorySyncFileQueries(
        output: { $0.first == "check-attr" ? attributes : hashes },
        invalidLocal: RepositorySafeSyncError.unsafeLocalChanges)
      return try queries.worktreeBlobs(paths)
    }
    let complete = "\(oid)\n\(oid)\n"
    XCTAssertEqual(try blobs(attrs.joined(), complete), ["a.md": oid, "b.md": oid])
    for bad in [
      attrs[0], attrs.reversed().joined(), attrs.joined() + attrs[0],
      attrs.joined().replacingOccurrences(of: "unset", with: "set"),
    ] {
      XCTAssertThrowsError(try blobs(bad, complete))
    }
    for bad in ["\(oid)\n", "\(oid)\nbad\n", complete + "\(oid)\n", String(complete.dropLast())] {
      XCTAssertThrowsError(try blobs(attrs.joined(), bad))
    }
  }

  func testPathIndexMatchesExactAncestorsDescendantsAndVolumeCaseRules() throws {
    let root = FileManager.default.temporaryDirectory
    let comparison = try RepositorySyncPathComparison(root: root)
    let paths = ["docs", "docs.md", "Docs/new.md", "docs/new.md", "docs/new.md/inside", "other"]
    let index = try RepositorySyncPathComparison.Index(paths: paths, root: root)
    for probe in ["docs/", "docs/new.md", "docs/v1", "docs2", "dOcs/new.md", "other"] {
      let key = comparison.key(probe)
      let expected = paths.indices.filter {
        let other = comparison.key(paths[$0])
        return key == other || key.hasPrefix(other + "/") || other.hasPrefix(key + "/")
      }
      XCTAssertEqual(index.overlappingIndices(for: probe), expected)
    }
  }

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

  func testRebaseSyncServiceIsSHAAcceptsSHA1AndSHA256AndRejectsInvalidValues() {
    let service = RepositoryRebaseSyncService()
    XCTAssertTrue(service.isSHA(String(repeating: "a", count: 40)))
    XCTAssertTrue(service.isSHA(String(repeating: "0123456789abcdef", count: 4)))
    XCTAssertFalse(service.isSHA(String(repeating: "a", count: 39)))
    XCTAssertFalse(service.isSHA(String(repeating: "a", count: 41)))
    XCTAssertFalse(service.isSHA(String(repeating: "a", count: 63)))
    XCTAssertFalse(service.isSHA(String(repeating: "a", count: 65)))
    XCTAssertFalse(service.isSHA(String(repeating: "g", count: 64)))
    XCTAssertFalse(service.isSHA(String(repeating: "０", count: 64)))
  }

  func testRestoreAfterRebaseRejectsDirtyWorktreeAndSkipsSecondApplyAfterTimeoutOrTruncation()
    throws
  {
    let fixture = try makeStashRecoveryFixture()
    defer { removeTemporaryDirectory(fixture.baseURL) }

    let dirtyLogURL = fixture.baseURL.appendingPathComponent("dirty-apply.log")
    let dirtyWrapper = try makeStashApplyWrapper(
      mode: "truncate",
      logURL: dirtyLogURL,
      in: fixture.baseURL
    )
    try Data("unclean\n".utf8).write(
      to: fixture.localURL.appendingPathComponent("dirty.md"),
      options: .atomic
    )
    let dirtyService = RepositoryRebaseSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: dirtyWrapper, timeout: 5)
    )
    XCTAssertThrowsError(
      try dirtyService.restoreAfterRebase(profile: fixture.profile, recovery: fixture.recovery)
    ) { error in
      guard case .invalidRecoveryContext(let message) = error as? RepositoryRebaseSyncError else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertTrue(message.contains("保持干净"))
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: dirtyLogURL.path))
    try FileManager.default.removeItem(at: fixture.localURL.appendingPathComponent("dirty.md"))

    let cases: [(mode: String, timeout: TimeInterval, maxBytes: Int, expectedHint: String)] = [
      ("timeout", 1.0, 1_048_576, "Git 命令超时"),
      ("truncate", 5, 128, "Git 输出超过安全上限"),
    ]
    for entry in cases {
      let logURL = fixture.baseURL.appendingPathComponent("apply-\(entry.mode).log")
      let wrapper = try makeStashApplyWrapper(
        mode: entry.mode,
        logURL: logURL,
        in: fixture.baseURL
      )
      let recorder = SyncRecoveryPhaseRecorder()
      let runner = GitCommandRunner(
        executableURL: wrapper,
        timeout: entry.timeout,
        maximumOutputBytes: entry.maxBytes
      )
      let service = RepositoryRebaseSyncService(
        gitCommandRunner: runner,
        recoveryRecorder: { recorder.record($0) }
      )
      XCTAssertThrowsError(
        try service.restoreAfterRebase(profile: fixture.profile, recovery: fixture.recovery)
      ) { error in
        guard case .partial(let incomplete, let message) = error as? RepositoryRebaseSyncError
        else {
          return XCTFail("Unexpected error for \(entry.mode): \(error)")
        }
        XCTAssertEqual(incomplete?.phase, .incomplete, entry.mode)
        XCTAssertTrue(message.contains(entry.expectedHint), "\(entry.mode): \(message)")
      }
      XCTAssertEqual(recorder.phases, [.stashRestoreInProgress, .incomplete], entry.mode)
      let recordedCalls = try String(contentsOf: logURL, encoding: .utf8)
        .split(separator: "\n", omittingEmptySubsequences: true)
        .map(String.init)
      XCTAssertEqual(
        recordedCalls,
        ["stash apply --index \(fixture.recovery.stashCommitSHA)"],
        entry.mode
      )
    }
  }

  private func makeStashRecoveryFixture() throws -> (
    baseURL: URL,
    localURL: URL,
    profile: StubSyncProfile,
    recovery: RepositoryRebaseRecoveryContext
  ) {
    let rawBase = try makeTemporaryDirectory(prefix: "sync-rebase-recovery")
    let baseURL = rawBase.standardizedFileURL.resolvingSymlinksInPath()
    let remoteURL = baseURL.appendingPathComponent("owner/site.git", isDirectory: true)
    let localURL = baseURL.appendingPathComponent("local", isDirectory: true)
    try FileManager.default.createDirectory(
      at: remoteURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    _ = try runSystemGit(["init", "--bare", "-b", "main", remoteURL.path], at: baseURL)
    _ = try runSystemGit(["init", "-b", "main", localURL.path], at: baseURL)
    _ = try runSystemGit(["config", "user.email", "tests@example.com"], at: localURL)
    _ = try runSystemGit(["config", "user.name", "Tests"], at: localURL)
    try Data("base\n".utf8).write(to: localURL.appendingPathComponent("base.md"), options: .atomic)
    _ = try runSystemGit(["add", "--", "base.md"], at: localURL)
    _ = try runSystemGit(["commit", "-m", "base"], at: localURL)
    _ = try runSystemGit(["remote", "add", "origin", remoteURL.path], at: localURL)
    _ = try runSystemGit(["push", "-u", "origin", "main"], at: localURL)
    let headSHA = try runSystemGit(["rev-parse", "HEAD"], at: localURL)
    try Data("draft\n".utf8).write(
      to: localURL.appendingPathComponent("draft.md"),
      options: .atomic
    )
    _ = try runSystemGit(["stash", "push", "--include-untracked", "-m", "wip"], at: localURL)
    let stashSHA = try runSystemGit(["rev-parse", "refs/stash"], at: localURL)
    let profile = StubSyncProfile(
      localRepositoryRootURL: localURL,
      branch: "main",
      repoOwner: "owner",
      repoName: "site",
      repositoryProvider: .github,
      repositoryBaseURL: remoteURL.absoluteString
    )
    let recovery = RepositoryRebaseRecoveryContext(
      repositoryRoot: localURL.path,
      gitCommonDirectory: localURL.appendingPathComponent(".git").path,
      branch: "main",
      originalHeadSHA: headSHA,
      reviewedRemoteHeadSHA: headSHA,
      stashCommitSHA: stashSHA,
      phase: .rebaseCompleted
    )
    return (baseURL, localURL, profile, recovery)
  }

  private func makeStashApplyWrapper(
    mode: String,
    logURL: URL,
    in directory: URL
  ) throws -> URL {
    let wrapperURL = directory.appendingPathComponent("stash-wrapper-\(mode).sh")
    let quotedLog = "'" + logURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let body: String
    if mode == "timeout" {
      body = """
        sleep 2
        exit 0
        """
    } else {
      body = """
        i=0
        while [ "$i" -lt 20 ]; do
          printf '0123456789abcdef'
          i=$((i + 1))
        done
        printf '\\n'
        exit 1
        """
    }
    let script = """
      #!/bin/sh
      root="$2"
      shift 2
      if [ "$1" = "stash" ] && [ "$2" = "apply" ]; then
        printf '%s\\n' "$*" >> \(quotedLog)
        \(body)
      fi
      exec /usr/bin/git -C "$root" "$@"
      """
    try Data(script.utf8).write(to: wrapperURL, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapperURL.path)
    return wrapperURL
  }

  @discardableResult
  private func runSystemGit(_ arguments: [String], at root: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    let output = Pipe()
    let error = Pipe()
    process.standardOutput = output
    process.standardError = error
    try process.run()
    process.waitUntilExit()
    let standardOutput = String(
      decoding: output.fileHandleForReading.readDataToEndOfFile(),
      as: UTF8.self
    )
    let standardError = String(
      decoding: error.fileHandleForReading.readDataToEndOfFile(),
      as: UTF8.self
    )
    guard process.terminationStatus == 0 else {
      throw NSError(
        domain: "PublishingSyncCoreModuleTests.Git",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: standardOutput + standardError]
      )
    }
    return standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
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
