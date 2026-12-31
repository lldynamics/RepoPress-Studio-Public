import Foundation
import PublishingCoreSupport
import PublishingGitCore
import PublishingSyncCore
import XCTest

final class RepositorySafeSyncServiceTests: XCTestCase {
  private struct Fixture {
    let base: URL
    let worktree: URL
    let remote: URL
    let profile: RepositorySyncTestProfile
  }

  func testBothSyncModesInspectOperationMarkersInTheSelectedLinkedWorktree() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let linked = fixture.base.appendingPathComponent("linked", isDirectory: true)
    _ = try git(["switch", "-c", "other"], at: fixture.worktree)
    _ = try git(["worktree", "add", linked.path, "main"], at: fixture.worktree)
    let linkedProfile = RepositorySyncTestProfile(
      localRepositoryRootURL: linked, repositoryBaseURL: fixture.profile.repositoryBaseURL,
      repoOwner: "owner", repoName: "site", branch: "main")
    let gitDir = try git(["rev-parse", "--absolute-git-dir"], at: linked).trimmedForPublishing
    let linkedMarker = URL(fileURLWithPath: gitDir).appendingPathComponent("CHERRY_PICK_HEAD")
    let head = try git(["rev-parse", "HEAD"], at: linked)
    try Data(head.utf8).write(to: linkedMarker)
    let safe = RepositorySafeSyncService()
    let rebase = RepositoryRebaseSyncService()
    XCTAssertThrowsError(try safe.prepare(profile: linkedProfile)) {
      guard case .invalidRepository = $0 as? RepositorySafeSyncError else {
        return XCTFail("Unexpected error: \($0)")
      }
    }
    XCTAssertThrowsError(try rebase.prepare(profile: linkedProfile)) {
      XCTAssertEqual($0 as? RepositoryRebaseSyncError, .operationInProgress("cherry-pick"))
    }

    try FileManager.default.removeItem(at: linkedMarker)
    try write(head, to: fixture.worktree, path: ".git/CHERRY_PICK_HEAD")
    XCTAssertEqual(
      try safe.prepare(profile: linkedProfile),
      .alreadySynchronized(branch: "main", headSHA: head.trimmedForPublishing))
    XCTAssertEqual(
      try rebase.prepare(profile: linkedProfile),
      .alreadySynchronized(branch: "main", headSHA: head.trimmedForPublishing))
  }

  func testPrepareUsesBoundedLiteralQueriesAndReusesCheckedCollisionBlobs() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let files = (0..<129).map { ("docs/中文 [\($0)].md", "body \($0)\n") }
    try advanceRemote(fixture, files: files)
    for (path, text) in files.prefix(4) { try write(text, to: fixture.worktree, path: path) }
    let wrapper = fixture.base.appendingPathComponent("git-counts.sh")
    let script = """
      #!/bin/sh
      root="$2"
      shift 2
      case "$1" in
        --literal-pathspecs) echo "$2" >> "$root/../calls" ;;
        check-attr|hash-object) echo "$1" >> "$root/../calls" ;;
      esac
      exec /usr/bin/git -C "$root" "$@"
      """
    try Data(script.utf8).write(to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper))
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    XCTAssertEqual(review.snapshot.remoteChanges.count, files.count)
    XCTAssertEqual(review.snapshot.identicalUntrackedCollisions.count, 4)
    let calls = try content(fixture.base, path: "calls").split(separator: "\n")
    XCTAssertEqual(calls.filter { $0 == "ls-tree" }.count, 2)
    XCTAssertEqual(calls.filter { $0 == "check-attr" }.count, 1)
    XCTAssertEqual(calls.filter { $0 == "hash-object" }.count, 1)
  }

  func testIdenticalUntrackedCollisionFastForwardsAndPreservesOtherDirtyFile() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "same\n")
    try write("same\n", to: fixture.worktree, path: "incoming.md")
    try write("preserve me\n", to: fixture.worktree, path: "local.md")

    let service = RepositorySafeSyncService()
    let confirmation = try confirmation(from: service.prepare(profile: fixture.profile))
    let recovery = fixture.base.appendingPathComponent("recovery", isDirectory: true)
    let result = try service.apply(
      profile: fixture.profile,
      confirmation: confirmation,
      recoveryRootURL: recovery
    )

    XCTAssertEqual(result.reconciledCollisionPaths, ["incoming.md"])
    XCTAssertEqual(try content(fixture.worktree, path: "local.md"), "preserve me\n")
    XCTAssertEqual(try content(fixture.worktree, path: "incoming.md"), "same\n")
    XCTAssertNotNil(result.recoveryArchiveURL)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: result.recoveryArchiveURL!.appendingPathComponent("manifest.json").path
      ))
    XCTAssertEqual(
      try content(result.recoveryArchiveURL!, path: "files/incoming.md"), "same\n")
    XCTAssertEqual(
      try git(["rev-parse", "HEAD"], at: fixture.worktree).trimmedForPublishing,
      try git(["rev-parse", "refs/heads/main"], at: fixture.remote).trimmedForPublishing
    )
  }

  func testMetadataDirectoryDriftAfterRecoveryCopyStopsBeforeIsolatingOriginals() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "same\n")
    try write("same\n", to: fixture.worktree, path: "incoming.md")
    let recovery = fixture.base.appendingPathComponent("recovery")
    let wrapper = fixture.base.appendingPathComponent("changed-metadata.sh")
    try """
    #!/bin/sh
    if [ "$3" = "rev-parse" ] && [ "$4" = "--absolute-git-dir" ]; then
      for manifest in "$2"/../recovery/RepoPress-SafeSync-*/manifest.json; do
        if [ -f "$manifest" ]; then echo "$2/../another.git"; exit 0; fi
      done
    fi
    exec /usr/bin/git "$@"
    """.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper))
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    XCTAssertThrowsError(
      try service.apply(profile: fixture.profile, confirmation: review, recoveryRootURL: recovery)
    ) { XCTAssertEqual($0 as? RepositorySafeSyncError, .snapshotDrift) }
    XCTAssertEqual(
      try git(["rev-parse", "HEAD"], at: fixture.worktree).trimmedForPublishing,
      review.snapshot.localHeadSHA)
    XCTAssertEqual(try content(fixture.worktree, path: "incoming.md"), "same\n")
    let copies = try FileManager.default.contentsOfDirectory(
      at: recovery, includingPropertiesForKeys: nil)
    XCTAssertEqual(try content(XCTUnwrap(copies.first), path: "files/incoming.md"), "same\n")
  }

  func testEditAfterRecoveryCopyIsPreservedAndStopsFastForward() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "same\n")
    try write("same\n", to: fixture.worktree, path: "incoming.md")
    let wrapper = fixture.base.appendingPathComponent("late-edit.sh")
    try """
    #!/bin/sh
    root="$2"
    shift 2
    marker="$root/../injected"
    if [ "$1" = "hash-object" ] && [ ! -f "$marker" ]; then
      case "$4" in
        */RepoPress-SafeSync-*/files/*)
          /usr/bin/git -C "$root" "$@" || exit $?
          printf 'late edit after backup\n' > "$root/incoming.md"
          : > "$marker"
          exit 0
          ;;
      esac
    fi
    exec /usr/bin/git -C "$root" "$@"
    """.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper))
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    let oldHead = try git(["rev-parse", "HEAD"], at: fixture.worktree)
    var heldURL: URL?
    XCTAssertThrowsError(
      try service.apply(
        profile: fixture.profile, confirmation: review,
        recoveryRootURL: fixture.base.appendingPathComponent("recovery"))
    ) { error in
      guard case .recoveryRequired(let path, _) = error as? RepositorySafeSyncError else {
        return XCTFail("Unexpected error: \(error)")
      }
      heldURL = URL(fileURLWithPath: path, isDirectory: true)
    }
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: fixture.base.appendingPathComponent("injected").path))
    XCTAssertEqual(try content(fixture.worktree, path: "incoming.md"), "late edit after backup\n")
    XCTAssertEqual(
      try content(try XCTUnwrap(heldURL), path: "files/incoming.md"), "late edit after backup\n")
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktree), oldHead)
    let worktreeEntries = try FileManager.default.contentsOfDirectory(atPath: fixture.worktree.path)
    XCTAssertFalse(worktreeEntries.contains { $0.hasPrefix(".repopress-safe-sync-verify-") })
  }

  func testNewFileAtOriginalPathDuringMergeIsNotOverwrittenOnRecovery() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "same\n")
    try write("same\n", to: fixture.worktree, path: "incoming.md")
    let wrapper = fixture.base.appendingPathComponent("recreate-at-merge.sh")
    try """
    #!/bin/sh
    root="$2"
    shift 2
    if [ "$1" = "merge" ]; then
      printf 'new file after isolation\n' > "$root/incoming.md"
      echo 'forced merge failure' >&2
      exit 85
    fi
    exec /usr/bin/git -C "$root" "$@"
    """.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper))
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    let oldHead = try git(["rev-parse", "HEAD"], at: fixture.worktree)
    var heldURL: URL?
    XCTAssertThrowsError(
      try service.apply(
        profile: fixture.profile, confirmation: review,
        recoveryRootURL: fixture.base.appendingPathComponent("recovery"))
    ) { error in
      guard case .partial(let path, let message) = error as? RepositorySafeSyncError else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertTrue(message.contains("incoming.md"))
      heldURL = URL(fileURLWithPath: path, isDirectory: true)
    }
    XCTAssertEqual(try content(fixture.worktree, path: "incoming.md"), "new file after isolation\n")
    XCTAssertEqual(try content(try XCTUnwrap(heldURL), path: "files/incoming.md"), "same\n")
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktree), oldHead)
  }

  func testOpenFileHandleWritingAfterIsolationRemainsInReturnedHold() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "same\n")
    try write("same\n", to: fixture.worktree, path: "incoming.md")
    let ready = fixture.base.appendingPathComponent("writer-ready")
    let trigger = fixture.base.appendingPathComponent("writer-trigger")
    let done = fixture.base.appendingPathComponent("writer-done")
    let writer = fixture.base.appendingPathComponent("open-writer.py")
    try """
    import os, sys, time
    path, ready, trigger, done = sys.argv[1:]
    with open(path, 'r+b', buffering=0) as handle:
        open(ready, 'w').close()
        limit = time.monotonic() + 10
        while not os.path.exists(trigger):
            if time.monotonic() > limit: sys.exit(85)
            time.sleep(0.01)
        handle.seek(0)
        handle.write(b'late open-handle edit\\n')
        handle.truncate()
        open(done, 'w').close()
    """.write(to: writer, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [
      writer.path, fixture.worktree.appendingPathComponent("incoming.md").path,
      ready.path, trigger.path, done.path,
    ]
    try process.run()
    defer {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
    }
    try waitForFile(ready)
    let wrapper = fixture.base.appendingPathComponent("wait-for-open-writer.sh")
    try """
    #!/bin/sh
    root="$2"
    shift 2
    if [ "$1" = "merge" ]; then
      : > "$root/../writer-trigger"
      count=0
      while [ ! -f "$root/../writer-done" ]; do
        count=$((count + 1))
        if [ "$count" -gt 1000 ]; then exit 86; fi
        sleep 0.01
      done
    fi
    exec /usr/bin/git -C "$root" "$@"
    """.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper))
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    let result = try service.apply(
      profile: fixture.profile, confirmation: review,
      recoveryRootURL: fixture.base.appendingPathComponent("recovery"))
    try waitForFile(done)
    XCTAssertEqual(try content(fixture.worktree, path: "incoming.md"), "same\n")
    XCTAssertEqual(
      try content(try XCTUnwrap(result.recoveryArchiveURL), path: "files/incoming.md"),
      "late open-handle edit\n")
  }

  func testRejectsDifferentUntrackedCollisionBeforeApply() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "remote\n")
    try write("local\n", to: fixture.worktree, path: "incoming.md")

    XCTAssertThrowsError(try RepositorySafeSyncService().prepare(profile: fixture.profile)) {
      error in
      XCTAssertEqual(error as? RepositorySafeSyncError, .collisionMismatch(["incoming.md"]))
    }
  }

  func testRejectsCaseOnlyAliasOnCaseInsensitiveVolume() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "remote\n")
    try write("local\n", to: fixture.worktree, path: "Incoming.md")
    let sensitive = try fixture.worktree.resourceValues(forKeys: [
      .volumeSupportsCaseSensitiveNamesKey
    ])
    if sensitive.volumeSupportsCaseSensitiveNames == true {
      _ = try RepositorySafeSyncService().prepare(profile: fixture.profile)
    } else {
      XCTAssertThrowsError(try RepositorySafeSyncService().prepare(profile: fixture.profile))
    }
    XCTAssertEqual(try content(fixture.worktree, path: "Incoming.md"), "local\n")
  }

  func testRejectsStagedChangesWithoutChangingIndex() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "remote.md", contents: "remote\n")
    try write("staged\n", to: fixture.worktree, path: "base.md")
    _ = try git(["add", "--", "base.md"], at: fixture.worktree)
    let before = try git(["diff", "--cached", "--", "base.md"], at: fixture.worktree)

    XCTAssertThrowsError(try RepositorySafeSyncService().prepare(profile: fixture.profile)) {
      error in
      guard case .stagedChanges(let paths) = error as? RepositorySafeSyncError else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(paths, ["base.md"])
    }
    XCTAssertEqual(try git(["diff", "--cached", "--", "base.md"], at: fixture.worktree), before)
  }

  func testRejectsLocalSnapshotDriftAfterReview() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "remote.md", contents: "remote\n")
    try write("reviewed\n", to: fixture.worktree, path: "local.md")
    let confirmation = try confirmation(
      from: RepositorySafeSyncService().prepare(profile: fixture.profile))
    try write("changed after review\n", to: fixture.worktree, path: "local.md")

    XCTAssertThrowsError(
      try RepositorySafeSyncService().apply(
        profile: fixture.profile,
        confirmation: confirmation,
        recoveryRootURL: fixture.base.appendingPathComponent("recovery", isDirectory: true)
      )
    ) { error in
      XCTAssertEqual(error as? RepositorySafeSyncError, .snapshotDrift)
    }
  }

  func testFastForwardsNonOverlappingRemoteChangeWithoutRecoveryArchive() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "remote.md", contents: "remote\n")
    try write("local\n", to: fixture.worktree, path: "local.md")
    let service = RepositorySafeSyncService()
    let confirmation = try confirmation(from: service.prepare(profile: fixture.profile))
    let result = try service.apply(
      profile: fixture.profile,
      confirmation: confirmation,
      recoveryRootURL: fixture.base.appendingPathComponent("recovery", isDirectory: true)
    )

    XCTAssertEqual(result.preservedLocalPaths, ["local.md"])
    XCTAssertNil(result.recoveryArchiveURL)
    XCTAssertEqual(try content(fixture.worktree, path: "remote.md"), "remote\n")
    XCTAssertEqual(try content(fixture.worktree, path: "local.md"), "local\n")
  }

  func testFastForwardsCleanBehindRepository() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "remote.md", contents: "remote\n")

    let service = RepositorySafeSyncService()
    let confirmation = try self.confirmation(from: service.prepare(profile: fixture.profile))
    let result = try service.apply(
      profile: fixture.profile,
      confirmation: confirmation,
      recoveryRootURL: fixture.base.appendingPathComponent("recovery", isDirectory: true)
    )

    XCTAssertEqual(result.preservedLocalPaths, [])
    XCTAssertEqual(result.reconciledCollisionPaths, [])
    XCTAssertNil(result.recoveryArchiveURL)
    XCTAssertEqual(try content(fixture.worktree, path: "remote.md"), "remote\n")
    XCTAssertEqual(
      try git(["status", "--porcelain=v1"], at: fixture.worktree).trimmedForPublishing,
      ""
    )
  }

  func testRejectsDivergedRepositoryWithoutStartingFastForward() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try write("local\n", to: fixture.worktree, path: "local.md")
    _ = try git(["add", "--", "local.md"], at: fixture.worktree)
    _ = try git(["commit", "-m", "local"], at: fixture.worktree)
    try advanceRemote(fixture, path: "remote.md", contents: "remote\n")
    let originalHead = try git(["rev-parse", "HEAD"], at: fixture.worktree)

    XCTAssertThrowsError(try RepositorySafeSyncService().prepare(profile: fixture.profile)) {
      error in
      XCTAssertEqual(error as? RepositorySafeSyncError, .notBehind(ahead: 1, behind: 1))
    }
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktree), originalHead)
  }

  func testPreservesOriginalAndRecoveryDiagnosticsWhenRestoreVerificationFails() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "incoming.md", contents: "same\n")
    try write("same\n", to: fixture.worktree, path: "incoming.md")

    try advanceRemote(fixture, path: "second.md", contents: "more\n")
    try write("more\n", to: fixture.worktree, path: "second.md")
    let wrapper = try makeRestoreVerificationFailingGitWrapper(in: fixture.base)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper)
    )
    let confirmation = try self.confirmation(from: service.prepare(profile: fixture.profile))

    XCTAssertThrowsError(
      try service.apply(
        profile: fixture.profile,
        confirmation: confirmation,
        recoveryRootURL: fixture.base.appendingPathComponent("recovery", isDirectory: true)
      )
    ) { error in
      guard case .partial(_, let message) = error as? RepositorySafeSyncError else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertTrue(message.contains("forced merge failure"))
      XCTAssertTrue(message.contains("forced restore hash failure"))
      XCTAssertTrue(message.contains("incoming.md"))
      XCTAssertTrue(message.contains("second.md"))
    }
  }

  func testRejectsIgnoredFileAndDirectoryCollisionsWithoutChangingLocalData() throws {
    for path in ["draft.md", "私有目录/nested/draft.md", "cache"] {
      let fixture = try makeFixture()
      defer { try? FileManager.default.removeItem(at: fixture.base) }
      let ignoredPath = path == "cache" ? "cache/local.md" : path
      try write("local only\n", to: fixture.worktree, path: ignoredPath)
      try write("draft.md\n私有目录/\ncache/\n", to: fixture.worktree, path: ".git/info/exclude")
      try advanceRemote(fixture, path: path, contents: "remote\n")
      let head = try git(["rev-parse", "HEAD"], at: fixture.worktree)
      XCTAssertThrowsError(try RepositorySafeSyncService().prepare(profile: fixture.profile)) {
        guard case .unsafeLocalChanges = $0 as? RepositorySafeSyncError else {
          return XCTFail("Unexpected error: \($0)")
        }
      }
      XCTAssertEqual(try content(fixture.worktree, path: ignoredPath), "local only\n")
      XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktree), head)
    }
  }

  func testIgnoredCollisionCreatedAfterReviewIsRejectedAndUnrelatedIgnoredDataIsPreserved() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "draft.md", contents: "remote\n")
    try write("draft.md\ncache/\n", to: fixture.worktree, path: ".git/info/exclude")
    try write("unrelated\n", to: fixture.worktree, path: "cache/local.md")
    let service = RepositorySafeSyncService()
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    try write("late local\n", to: fixture.worktree, path: "draft.md")
    XCTAssertThrowsError(
      try service.apply(
        profile: fixture.profile, confirmation: review,
        recoveryRootURL: fixture.base.appendingPathComponent("recovery")))
    XCTAssertEqual(try content(fixture.worktree, path: "draft.md"), "late local\n")
    try FileManager.default.removeItem(at: fixture.worktree.appendingPathComponent("draft.md"))
    _ = try service.apply(
      profile: fixture.profile, confirmation: review,
      recoveryRootURL: fixture.base.appendingPathComponent("recovery"))
    XCTAssertEqual(try content(fixture.worktree, path: "cache/local.md"), "unrelated\n")
  }

  func testGitLayerRejectsIgnoredFileCreatedAtMergeBoundary() throws {
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    try advanceRemote(fixture, path: "draft.md", contents: "remote\n")
    try write("draft.md\n", to: fixture.worktree, path: ".git/info/exclude")
    let wrapper = fixture.base.appendingPathComponent("late-ignored.sh")
    try """
    #!/bin/sh
    root="$2"
    shift 2
    if [ "$1" = "merge" ]; then
      printf 'created during merge\\n' > "$root/draft.md"
    fi
    exec /usr/bin/git -C "$root" "$@"
    """.write(to: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = RepositorySafeSyncService(
      gitCommandRunner: GitCommandRunner(executableURL: wrapper))
    let review = try confirmation(from: service.prepare(profile: fixture.profile))
    let head = try git(["rev-parse", "HEAD"], at: fixture.worktree)
    XCTAssertThrowsError(
      try service.apply(
        profile: fixture.profile, confirmation: review,
        recoveryRootURL: fixture.base.appendingPathComponent("recovery")))
    XCTAssertEqual(try content(fixture.worktree, path: "draft.md"), "created during merge\n")
    XCTAssertEqual(try git(["rev-parse", "HEAD"], at: fixture.worktree), head)
  }

  private func confirmation(
    from preparation: RepositorySafeSyncPreparation
  ) throws -> RepositorySafeSyncConfirmation {
    guard case .confirmation(let confirmation) = preparation else {
      throw NSError(domain: "RepositorySafeSyncServiceTests", code: 1)
    }
    return confirmation
  }

  private func makeFixture() throws -> Fixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "repopress-safe-sync-\(UUID().uuidString)", isDirectory: true
    )
    let worktree = base.appendingPathComponent("worktree", isDirectory: true)
    let owner = base.appendingPathComponent("owner", isDirectory: true)
    let remote = owner.appendingPathComponent("site.git", isDirectory: true)
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
    _ = try git(["init", "--bare", "-b", "main", remote.path], at: base)
    _ = try git(["init", "-b", "main"], at: worktree)
    _ = try git(["config", "user.email", "local@example.com"], at: worktree)
    _ = try git(["config", "user.name", "Local"], at: worktree)
    try write("base\n", to: worktree, path: "base.md")
    _ = try git(["add", "--", "base.md"], at: worktree)
    _ = try git(["commit", "-m", "base"], at: worktree)
    _ = try git(["remote", "add", "origin", remote.path], at: worktree)
    _ = try git(["push", "-u", "origin", "main"], at: worktree)
    return Fixture(
      base: base,
      worktree: worktree,
      remote: remote,
      profile: RepositorySyncTestProfile(
        localRepositoryRootURL: worktree,
        repositoryBaseURL: remote.absoluteString,
        repoOwner: "owner",
        repoName: "site",
        branch: "main"
      )
    )
  }

  private func advanceRemote(_ fixture: Fixture, path: String, contents: String) throws {
    try advanceRemote(fixture, files: [(path, contents)])
  }

  private func advanceRemote(_ fixture: Fixture, files: [(String, String)]) throws {
    let peer = fixture.base.appendingPathComponent("peer-\(UUID().uuidString)", isDirectory: true)
    _ = try git(["clone", fixture.remote.path, peer.path], at: fixture.base)
    _ = try git(["config", "user.email", "peer@example.com"], at: peer)
    _ = try git(["config", "user.name", "Peer"], at: peer)
    for (path, contents) in files { try write(contents, to: peer, path: path) }
    _ = try git(["--literal-pathspecs", "add", "--"] + files.map { $0.0 }, at: peer)
    _ = try git(["commit", "-m", "remote advance"], at: peer)
    _ = try git(["push", "origin", "main"], at: peer)
  }

  private func write(_ value: String, to root: URL, path: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(value.utf8).write(to: url)
  }

  private func content(_ root: URL, path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  private func waitForFile(_ url: URL) throws {
    let deadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: url.path) {
      guard Date() < deadline else {
        throw NSError(
          domain: "RepositorySafeSyncServiceTests", code: 2,
          userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for \(url.lastPathComponent)"])
      }
      Thread.sleep(forTimeInterval: 0.01)
    }
  }

  private func makeRestoreVerificationFailingGitWrapper(in root: URL) throws -> URL {
    let wrapper = root.appendingPathComponent("restore-verification-wrapper.sh")
    let script = """
      #!/bin/sh
      root="$2"
      shift 2
      marker="$root/.repopress-force-restore-verification-failure"
      if [ "$1" = "merge" ] && [ "$2" = "--ff-only" ]; then
        : > "$marker"
        echo "forced merge failure" >&2
        exit 85
      fi
      if [ "$1" = "hash-object" ] && [ -f "$marker" ]; then
        echo "forced restore hash failure" >&2
        exit 84
      fi
      exec /usr/bin/git -C "$root" "$@"
      """
    try Data(script.utf8).write(to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    return wrapper
  }

  @discardableResult
  private func git(_ arguments: [String], at root: URL) throws -> String {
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
      decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let standardError = String(
      decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard process.terminationStatus == 0 else {
      throw NSError(
        domain: "RepositorySafeSyncServiceTests.Git",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: standardError]
      )
    }
    return standardOutput
  }
}

struct RepositorySyncTestProfile: RepositorySyncProfile {
  let localRepositoryRootURL: URL?
  var repositoryBaseURL = RepositoryProvider.github.defaultBaseURL
  let repoOwner: String
  let repoName: String
  let branch: String
  let repositoryProvider: RepositoryProvider = .github
}
