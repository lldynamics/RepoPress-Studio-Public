import Foundation
import PublishingGitCore
import PublishingSyncCore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class RepositoryQualityAcceptanceRecoveryTests: XCTestCase {
  func testScanningInstallsMatchingRecoveryAndRejectsWrongBranchAndCorruptRecords()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let profile = store.activeProfile
    let archive = store.persistenceStore.persistence.recoveryArchiveDirectoryURL
    let recoveryStore = RepositoryRebaseRecoveryStore(recoveryArchiveDirectoryURL: archive)
    let matching = try recoveryContext(
      fixture: fixture, profile: profile, branch: "main", phase: .completed)
    try recoveryStore.save(matching, profileID: profile.id)

    await store.refreshRepositoryReportAsync()
    XCTAssertEqual(store.repositoryRebaseRecoveryContext, matching)
    XCTAssertNil(store.repositoryRebaseRecoveryDiagnostic)

    let finished = await store.finishRepositoryStashConflictRecovery()
    XCTAssertTrue(finished)
    XCTAssertNil(store.repositoryRebaseRecoveryContext)
    XCTAssertNil(try recoveryStore.load(profileID: profile.id))

    let wrongBranch = try recoveryContext(
      fixture: fixture, profile: profile, branch: "other", phase: .completed)
    try recoveryStore.save(wrongBranch, profileID: profile.id)
    await store.refreshRepositoryReportAsync()
    XCTAssertNil(store.repositoryRebaseRecoveryContext)
    XCTAssertTrue(store.repositoryRebaseRecoveryDiagnostic?.contains("不匹配") == true)

    let recordURL =
      archive
      .appendingPathComponent("RepositoryRebaseRecovery", isDirectory: true)
      .appendingPathComponent(profile.id.uuidString.lowercased() + ".json")
    try Data("not-json".utf8).write(to: recordURL, options: .atomic)
    await store.refreshRepositoryReportAsync()
    XCTAssertNil(store.repositoryRebaseRecoveryContext)
    XCTAssertTrue(store.repositoryRebaseRecoveryDiagnostic?.contains("无法读取") == true)

    let before = try fixture.git(["status", "--porcelain"])
    let discarded = await store.discardRepositoryRebaseRecoveryRecord()
    XCTAssertTrue(discarded)
    XCTAssertNil(store.repositoryRebaseRecoveryDiagnostic)
    XCTAssertFalse(FileManager.default.fileExists(atPath: recordURL.path))
    XCTAssertEqual(try fixture.git(["status", "--porcelain"]), before)
    await store.waitForPendingSave()
  }

  func testRecoveryRefusesToDiscardOrReplayWhileMergeIsOpen()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let profile = store.activeProfile
    let head = try fixture.git(["rev-parse", "HEAD"])
    try makePausedMerge(in: fixture)
    let context = try recoveryContext(
      fixture: fixture, profile: profile, branch: "main", phase: .rebaseCompleted)
    let recoveryStore = RepositoryRebaseRecoveryStore(
      recoveryArchiveDirectoryURL: store.persistenceStore.persistence.recoveryArchiveDirectoryURL)
    try recoveryStore.save(context, profileID: profile.id)

    await store.refreshRepositoryReportAsync()
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .merge)
    let discarded = await store.discardRepositoryRebaseRecoveryRecord()
    let restored = await store.restoreRepositoryRebaseWIP()
    XCTAssertFalse(discarded)
    XCTAssertFalse(restored)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .merge)
    XCTAssertEqual(try recoveryStore.load(profileID: profile.id), context)

    try recoveryStore.remove(profileID: profile.id)
    await store.refreshRepositoryReportAsync()
    let aborted = await store.abortRepositoryOperation()
    XCTAssertTrue(aborted)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, RepositoryOperationLifecycleKind.none)
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), head)
    XCTAssertEqual(try fixture.git(["status", "--porcelain"]), "")
    await store.waitForPendingSave()
  }

  func testCompletingMergeRefreshesBothLifecycleAndCommitInventory() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    try makePausedMerge(in: fixture)
    await store.refreshRepositoryReportAsync()
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .merge)
    let completed = await store.completeRepositoryOperation(mergeMessage: "Reviewed merge")
    XCTAssertTrue(completed)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, RepositoryOperationLifecycleKind.none)
    XCTAssertEqual(store.localRepositoryRecentCommits.first?.message, "Reviewed merge")
    XCTAssertEqual(try fixture.git(["status", "--porcelain"]), "")
    let parents = try fixture.git(["rev-list", "--parents", "-n", "1", "HEAD"])
    XCTAssertEqual(parents.split(separator: " ").count, 3)
    await store.waitForPendingSave()
  }

  func testExternallyAbortedMergeMakesStaleCompletionRefreshAndReject() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let initialHead = try fixture.git(["rev-parse", "HEAD"])

    try makePausedMerge(in: fixture)
    await store.refreshRepositoryReportAsync()
    try fixture.git(["merge", "--abort"])
    let completed = await store.completeRepositoryOperation(mergeMessage: "Stale result")
    XCTAssertFalse(completed)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, RepositoryOperationLifecycleKind.none)

    try fixture.git(["merge", "--no-ff", "--no-commit", "incoming"])
    await store.refreshRepositoryReportAsync()
    try fixture.git(["merge", "--abort"])
    let aborted = await store.abortRepositoryOperation()
    XCTAssertFalse(aborted)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, RepositoryOperationLifecycleKind.none)
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), initialHead)
    await store.waitForPendingSave()
  }

  func testConflictResolutionRescansAfterStaleAndValidContent() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let path = "README.md"
    try fixture.git(["switch", "-c", "incoming"])
    try commit("Incoming text\n", path: path, in: fixture)
    try fixture.git(["switch", "main"])
    try commit("Local text\n", path: path, in: fixture)
    XCTAssertThrowsError(try fixture.git(["merge", "incoming"]))
    await store.refreshRepositoryReportAsync()
    let stale = try XCTUnwrap(
      store.repositoryMergeConflictSession?.conflicts.first?.resolutionExpectation)
    try fixture.write("Edited outside the workbench\n", path: path)
    do {
      try await store.resolveRepositoryMergeConflict(
        request: .init(expectation: stale, resolution: .finalText("Stale resolution\n")))
      XCTFail("Expected rejection of stale conflict content")
    } catch {
      XCTAssertEqual(error as? RepositoryMergeConflictError, .repositoryChanged)
    }
    let fresh = try XCTUnwrap(
      store.repositoryMergeConflictSession?.conflicts.first?.resolutionExpectation)
    XCTAssertNotEqual(fresh, stale)
    try await store.resolveRepositoryMergeConflict(
      request: .init(expectation: fresh, resolution: .finalText("Reviewed resolution\n")))

    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .merge)
    XCTAssertEqual(store.repositoryOperationLifecycle?.unresolvedConflictCount, 0)
    XCTAssertEqual(try fixture.git(["show", ":README.md"]), "Reviewed resolution")
    await store.waitForPendingSave()
  }

  func testFastForwardSyncReplacesThePreSyncReport() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let remote = try fixture.makeUpstream()
    try fixture.git(["switch", "-c", "incoming"])
    try commit("Remote content\n", path: "incoming.txt", in: fixture)
    let remoteHead = try fixture.git(["rev-parse", "HEAD"])
    try fixture.git(["push", remote.path, "HEAD:refs/heads/main"])
    try fixture.git(["switch", "main"])

    let store = try fixture.makeStore()
    configureUpstream(remote, store: store)
    await store.refreshRepositoryReportAsync()
    let originalRevision = store.repositoryReportRevision
    guard case .confirmation(let confirmation)? = await store.prepareRepositorySafeSync() else {
      return XCTFail(
        "Expected a fast-forward confirmation: \(store.publishActionMessage ?? "none")")
    }
    let result = await store.applyRepositorySafeSync(confirmation)

    XCTAssertNotNil(result)
    XCTAssertNotEqual(store.repositoryReportRevision, originalRevision)
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), remoteHead)
    XCTAssertEqual(store.repository.report?.branchStatus?.behindCount, 0)
    XCTAssertEqual(store.publishActionFeedback?.status, .success)
    await store.waitForPendingSave()
  }

  func testRebaseRejectsAChangedWorktreeThenRefreshesAfterApplyingNewConfirmation()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let remote = try fixture.makeUpstream()
    try fixture.git(["switch", "-c", "incoming"])
    try commit("Remote content\n", path: "incoming.txt", in: fixture)
    let remoteHead = try fixture.git(["rev-parse", "HEAD"])
    try fixture.git(["push", remote.path, "HEAD:refs/heads/main"])
    try fixture.git(["switch", "main"])
    try commit("Local content\n", path: "local.txt", in: fixture)
    let localHead = try fixture.git(["rev-parse", "HEAD"])
    let store = try fixture.makeStore()
    configureUpstream(remote, store: store)
    let originalRevision = store.repositoryReportRevision

    guard case .confirmation(let stale)? = await store.prepareRepositoryRebaseSync() else {
      return XCTFail("Expected a rebase confirmation: \(store.publishActionMessage ?? "none")")
    }
    try fixture.write("New work in progress\n", path: "notes.txt")
    let rejected = await store.applyRepositoryRebaseSync(stale)
    XCTAssertNil(rejected)
    XCTAssertNotEqual(store.repositoryReportRevision, originalRevision)
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), localHead)
    XCTAssertTrue(
      store.repository.report?.changedFiles.contains { $0.displayPath == "notes.txt" } == true)
    let rejectedRevision = store.repositoryReportRevision

    guard case .confirmation(let fresh)? = await store.prepareRepositoryRebaseSync() else {
      return XCTFail("Expected an updated rebase confirmation")
    }
    let applied = await store.applyRepositoryRebaseSync(fresh)
    XCTAssertNotNil(applied)
    XCTAssertNotEqual(store.repositoryReportRevision, rejectedRevision)
    XCTAssertEqual(try fixture.git(["merge-base", "HEAD", remoteHead]), remoteHead)
    XCTAssertEqual(store.repository.report?.branchStatus?.behindCount, 0)
    XCTAssertEqual(
      try String(
        contentsOf: fixture.checkoutURL.appendingPathComponent("notes.txt"), encoding: .utf8),
      "New work in progress\n"
    )
    XCTAssertNil(store.repositoryRebaseRecoveryContext)
    await store.waitForPendingSave()
  }

  func testRebaseCompletionRefreshesEachConflictStep() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let firstPath = "first.txt"
    let secondPath = "second.txt"
    try fixture.write("One original\n", path: firstPath)
    try fixture.write("Two original\n", path: secondPath)
    try fixture.git(["add", firstPath, secondPath])
    try fixture.git(["commit", "-m", "Two common files"])
    try fixture.git(["switch", "-c", "upstream"])
    try fixture.write("One upstream\n", path: firstPath)
    try fixture.write("Two upstream\n", path: secondPath)
    try fixture.git(["add", firstPath, secondPath])
    try fixture.git(["commit", "-m", "Upstream changes both"])
    try fixture.git(["switch", "main"])
    try commit("One local\n", path: firstPath, in: fixture)
    try commit("Two local\n", path: secondPath, in: fixture)
    XCTAssertThrowsError(try fixture.git(["rebase", "upstream"]))

    let store = try fixture.makeStore()
    await store.refreshRepositoryReportAsync()
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .rebase)
    XCTAssertEqual(
      store.repositoryMergeConflictSession?.conflicts.map(\.repositoryPath), [firstPath])

    try fixture.write("One resolved\n", path: firstPath)
    try fixture.git(["add", firstPath])
    await store.refreshRepositoryReportAsync()
    let advanced = await store.completeRepositoryOperation()
    XCTAssertTrue(advanced)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .rebase)
    XCTAssertEqual(
      store.repositoryMergeConflictSession?.conflicts.map(\.repositoryPath), [secondPath])

    try fixture.write("Two resolved\n", path: secondPath)
    try fixture.git(["add", secondPath])
    await store.refreshRepositoryReportAsync()
    let completed = await store.completeRepositoryOperation()
    XCTAssertTrue(completed)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, RepositoryOperationLifecycleKind.none)
    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "main")
    XCTAssertEqual(try fixture.git(["show", "HEAD:first.txt"]), "One resolved")
    XCTAssertEqual(try fixture.git(["show", "HEAD:second.txt"]), "Two resolved")
    await store.waitForPendingSave()
  }

  func testStashConflictAcknowledgmentLeavesRecoveryWhileGitOperationIsOpen()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    try makePausedMerge(in: fixture)
    let profile = store.activeProfile
    let context = try recoveryContext(
      fixture: fixture, profile: profile, branch: "main", phase: .stashRestoreConflict)
    let recoveryStore = RepositoryRebaseRecoveryStore(
      recoveryArchiveDirectoryURL: store.persistenceStore.persistence.recoveryArchiveDirectoryURL)
    try recoveryStore.save(context, profileID: profile.id)
    await store.refreshRepositoryReportAsync()

    let finished = await store.finishRepositoryStashConflictRecovery()
    XCTAssertFalse(finished)
    XCTAssertEqual(store.repositoryOperationLifecycle?.kind, .merge)
    XCTAssertEqual(try recoveryStore.load(profileID: profile.id), context)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    await store.waitForPendingSave()
  }

  func testStashRecoveryRetainsRecordOnMissingObjectAndRestoresExactStash()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let remote = try fixture.makeUpstream()
    let store = try fixture.makeStore()
    configureUpstream(remote, store: store)
    let profile = store.activeProfile
    let head = try fixture.git(["rev-parse", "HEAD"])
    let path = "notes.txt"
    try fixture.write("Preserve this draft\n", path: path)
    try fixture.git(["stash", "push", "--include-untracked", "-m", "Paused edits"])
    let stashSHA = try fixture.git(["rev-parse", "refs/stash"])

    let archive = store.persistenceStore.persistence.recoveryArchiveDirectoryURL
    let recoveryStore = RepositoryRebaseRecoveryStore(recoveryArchiveDirectoryURL: archive)
    let missing = try recoveryContext(
      fixture: fixture, profile: profile, branch: "main", phase: .rebaseCompleted,
      stashSHA: String(repeating: "1", count: 40))
    try recoveryStore.save(missing, profileID: profile.id)
    await store.refreshRepositoryReportAsync()
    let failed = await store.restoreRepositoryRebaseWIP()
    XCTAssertFalse(failed)
    XCTAssertEqual(store.repositoryRebaseRecoveryContext, missing)
    XCTAssertEqual(try fixture.git(["rev-parse", "refs/stash"]), stashSHA)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: fixture.checkoutURL.appendingPathComponent(path).path))

    let available = try recoveryContext(
      fixture: fixture, profile: profile, branch: "main", phase: .rebaseCompleted,
      stashSHA: stashSHA)
    try recoveryStore.save(available, profileID: profile.id)
    await store.refreshRepositoryReportAsync()
    let restored = await store.restoreRepositoryRebaseWIP()
    XCTAssertTrue(restored)
    XCTAssertNil(try recoveryStore.load(profileID: profile.id))
    XCTAssertNil(store.repositoryRebaseRecoveryContext)
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), head)
    XCTAssertEqual(
      try String(contentsOf: fixture.checkoutURL.appendingPathComponent(path), encoding: .utf8),
      "Preserve this draft\n"
    )
    XCTAssertTrue(store.repository.report?.changedFiles.contains { $0.displayPath == path } == true)
    await store.waitForPendingSave()
  }

  func testStashRecoveryCleanupFailureLeavesCompletedRecordForAcknowledgment()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let remote = try fixture.makeUpstream()
    let store = try fixture.makeStore()
    configureUpstream(remote, store: store)
    let profile = store.activeProfile
    let path = "notes.txt"
    try fixture.write("Restored content\n", path: path)
    try fixture.git(["stash", "push", "--include-untracked", "-m", "Pending edits"])
    let stashSHA = try fixture.git(["rev-parse", "refs/stash"])
    let archive = store.persistenceStore.persistence.recoveryArchiveDirectoryURL
    let recoveryStore = RepositoryRebaseRecoveryStore(recoveryArchiveDirectoryURL: archive)
    let recovery = try recoveryContext(
      fixture: fixture, profile: profile, branch: "main", phase: .rebaseCompleted,
      stashSHA: stashSHA)
    try recoveryStore.save(recovery, profileID: profile.id)
    await store.refreshRepositoryReportAsync()

    let restored = await store.repositoryStore.restoreRepositoryRebaseWIP(store: store) { target in
      XCTAssertEqual(target, profile)
      XCTAssertEqual(try recoveryStore.load(profileID: target.id)?.phase, .completed)
      throw CocoaError(.fileWriteNoPermission)
    }

    XCTAssertTrue(restored)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    XCTAssertEqual(store.repositoryRebaseRecoveryContext?.phase, .completed)
    let restoredFile = fixture.checkoutURL.appendingPathComponent(path)
    XCTAssertEqual(try String(contentsOf: restoredFile, encoding: .utf8), "Restored content\n")

    try fixture.write("Later editor change\n", path: path)
    let acknowledged = await store.finishRepositoryStashConflictRecovery()
    XCTAssertTrue(acknowledged)
    XCTAssertNil(try recoveryStore.load(profileID: profile.id))
    XCTAssertNil(store.repositoryRebaseRecoveryContext)
    XCTAssertEqual(try String(contentsOf: restoredFile, encoding: .utf8), "Later editor change\n")
    await store.waitForPendingSave()
  }

  private func configureUpstream(_ remote: URL, store: WorkbenchStore) {
    store.updateActiveProfile {
      $0.repositoryBaseURL = remote.absoluteString
      $0.repoName = remote.deletingPathExtension().lastPathComponent
      $0.repoOwner = remote.deletingLastPathComponent().lastPathComponent
    }
  }

  private func commit(
    _ text: String, path: String, in fixture: QualityRepositoryAcceptanceFixture
  ) throws {
    try fixture.write(text, path: path)
    try fixture.git(["add", "--", path])
    try fixture.git(["commit", "-m", "Update " + path])
  }

  private func makePausedMerge(in fixture: QualityRepositoryAcceptanceFixture) throws {
    try fixture.git(["switch", "-c", "incoming"])
    try fixture.write("Incoming change\n", path: "incoming.txt")
    try fixture.git(["add", "incoming.txt"])
    try fixture.git(["commit", "-m", "Incoming"])
    try fixture.git(["switch", "main"])
    try fixture.git(["merge", "--no-ff", "--no-commit", "incoming"])
  }

  private func recoveryContext(
    fixture: QualityRepositoryAcceptanceFixture,
    profile: SiteProfile,
    branch: String,
    phase: RepositoryRebaseRecoveryContext.Phase,
    stashSHA: String? = nil
  ) throws -> RepositoryRebaseRecoveryContext {
    let root = try XCTUnwrap(profile.localRepositoryRootURL)
    let head = try fixture.git(["rev-parse", "HEAD"])
    return RepositoryRebaseRecoveryContext(
      repositoryRoot: root.standardizedFileURL.path,
      gitCommonDirectory: root.appendingPathComponent(".git").path,
      branch: branch, originalHeadSHA: head, reviewedRemoteHeadSHA: head,
      stashCommitSHA: stashSHA ?? head, phase: phase,
      createdAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
  }
}
