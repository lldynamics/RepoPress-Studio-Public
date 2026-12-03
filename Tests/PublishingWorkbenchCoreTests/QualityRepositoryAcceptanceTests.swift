import Combine
import Foundation
import PublishingDomainContracts
import PublishingGitCore
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class RepositoryQualityAcceptanceTests: XCTestCase {
  func testCreateBranchUsesRequestedBaseAndKeepsProfileAlignedAfterFailure() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let initialHead = try fixture.git(["rev-parse", "HEAD"])
    try fixture.git(["branch", "base", initialHead])
    try fixture.git(["commit", "--allow-empty", "-m", "Advance main"])

    await store.createAndSwitchActiveProfileRepositoryBranch(name: " review ", from: "base")

    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "review")
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), initialHead)
    XCTAssertEqual(store.activeProfile.branch, "review")
    XCTAssertEqual(store.localRepositoryBranches.first(where: \.isCurrent)?.name, "review")
    XCTAssertEqual(store.publishActionFeedback?.status, .success)

    await store.createAndSwitchActiveProfileRepositoryBranch(name: "review")
    XCTAssertEqual(store.publishActionFeedback?.status, .failure)
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), initialHead)
    XCTAssertEqual(store.activeProfile.branch, "review")

    await store.switchActiveProfileRepositoryBranch(to: "missing")
    XCTAssertEqual(store.publishActionFeedback?.status, .failure)
    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "review")
    XCTAssertEqual(store.activeProfile.branch, "review")
    XCTAssertFalse(store.isLocalRepositoryBranchOperationRunning)
    XCTAssertFalse(store.isLocalRepositoryMutationRunning)
    await store.waitForPendingSave()
  }

  func testLocalBranchServiceReportsInvalidNamesAndUnconfiguredRepository() {
    let profile = SiteProfile.defaultProfile
    let service = LocalRepositoryService()
    XCTAssertThrowsError(try service.switchLocalBranch(profile: profile, to: " ")) { error in
      guard case LocalRepositoryServiceError.invalidBranchName = error else {
        return XCTFail("Unexpected switch error: \(error)")
      }
    }
    XCTAssertThrowsError(
      try service.createAndSwitchLocalBranch(
        profile: profile, branchName: "review", from: "bad..ref")
    ) { error in
      guard case LocalRepositoryServiceError.invalidBranchName = error else {
        return XCTFail("Unexpected source branch error: \(error)")
      }
    }
    XCTAssertThrowsError(
      try service.createAndSwitchLocalBranch(profile: profile, branchName: "bad..ref", from: nil)
    ) { error in
      guard case LocalRepositoryServiceError.invalidBranchName = error else {
        return XCTFail("Unexpected destination branch error: \(error)")
      }
    }
    XCTAssertThrowsError(try service.switchLocalBranch(profile: profile, to: "main")) { error in
      guard case LocalRepositoryServiceError.repositoryUnavailable = error else {
        return XCTFail("Unexpected unconfigured repository error: \(error)")
      }
    }
  }

  func testBranchCommandsAndManualAutoSyncRespectExistingMutation() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let profile = store.activeProfile
    let held = try XCTUnwrap(store.publishingStore.beginLocalRepositoryMutation(profile: profile))
    defer { store.publishingStore.finishLocalRepositoryMutation(held) }

    await store.createAndSwitchActiveProfileRepositoryBranch(name: "another")
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    await store.switchActiveProfileRepositoryBranch(to: "missing")
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    let didSync = await store.runRepositoryAutoSync()
    XCTAssertFalse(didSync)
    XCTAssertEqual(store.repositoryAutoSyncState.status, .idle)
    XCTAssertTrue(store.isLocalRepositoryMutationRunning)
    XCTAssertFalse(store.isLocalRepositoryBranchOperationRunning)
    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "main")
    XCTAssertEqual(try fixture.git(["branch", "--list", "another"]), "")
    XCTAssertEqual(store.activeProfile.branch, "main")
    await store.waitForPendingSave()
  }

  func testBranchCommandsCancelBeforeGitWhenTheActiveProfileChanges() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let original = store.activeProfile
    let secondary = store.createProfile(named: "Secondary")
    store.selectProfile(original.id)
    try fixture.git(["branch", "existing"])
    // This subscriber runs when the operation is admitted, before it can invoke Git.
    let observation = store.repositoryStore.$isLocalRepositoryBranchOperationRunning
      .filter { $0 }
      .sink { _ in store.selectProfile(secondary.id) }
    defer { observation.cancel() }

    await store.switchActiveProfileRepositoryBranch(to: "existing")
    XCTAssertEqual(store.activeProfile, secondary)
    XCTAssertEqual(store.profiles.first { $0.id == original.id }, original)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "main")

    store.selectProfile(original.id)
    await store.createAndSwitchActiveProfileRepositoryBranch(name: "new")
    XCTAssertEqual(store.activeProfile, secondary)
    XCTAssertEqual(store.profiles.first { $0.id == original.id }, original)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "main")
    XCTAssertEqual(try fixture.git(["branch", "--list", "new"]), "")
    XCTAssertFalse(store.isLocalRepositoryMutationRunning)
    XCTAssertFalse(store.isLocalRepositoryBranchOperationRunning)
    await store.waitForPendingSave()
  }

  func testBranchCreationCancelsWithoutRecreatingProfileRemovedBeforeGit() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let originalID = store.activeProfileID
    let secondary = store.createProfile(named: "Secondary")
    store.selectProfile(originalID)
    let observation = store.repositoryStore.$isLocalRepositoryBranchOperationRunning
      .filter { $0 }
      .sink { _ in
        let removed = store.deleteActiveProfile()
        XCTAssertEqual(removed?.profile.id, originalID)
      }
    defer { observation.cancel() }

    await store.createAndSwitchActiveProfileRepositoryBranch(name: "review")
    XCTAssertEqual(try fixture.git(["branch", "--show-current"]), "main")
    XCTAssertEqual(try fixture.git(["branch", "--list", "review"]), "")
    XCTAssertEqual(store.profiles, [secondary])
    XCTAssertEqual(store.activeProfile, secondary)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    XCTAssertFalse(store.isLocalRepositoryMutationRunning)
    XCTAssertFalse(store.isLocalRepositoryBranchOperationRunning)
    await store.waitForPendingSave()
  }

  func testRememberRepositoryRootBuildsReportAndPublicScanWaitsForSafeSync() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try TestWorkbenchFactory.makeStore(
      fileURL: fixture.rootURL.appendingPathComponent("workbench.json"))
    let repository = store.repositoryStore
    await repository.rememberRepositoryRootAsync(fixture.checkoutURL, store: store)
    let root = try XCTUnwrap(store.activeProfile.localRepositoryRootURL)
    XCTAssertEqual(root.standardizedFileURL.path, fixture.checkoutURL.standardizedFileURL.path)
    XCTAssertTrue(store.repository.report?.hasGitDirectory == true)
    let revision = store.repositoryReportRevision

    let completed = await repository.withRepositorySafeSyncOperation(
      store: store,
      unavailable: { false },
      perform: { _ in
        await store.refreshRepositoryReportAsync()
        XCTAssertEqual(store.repositoryReportRevision, revision)
        XCTAssertTrue(store.isLocalRepositoryMutationRunning)
        return true
      })
    XCTAssertTrue(completed)
    XCTAssertFalse(store.isLocalRepositoryMutationRunning)
    await store.waitForPendingSave()
  }

  func testBackgroundFetchClassifiesNewDeletedAndNonArticlePathsAndKeepsLastGoodQueue()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let removedPath = "content/posts/removed.md"
    let articlePath = "content/posts/remote.md"
    let assetPath = "static/images/remote.txt"
    try fixture.write("Old article", path: removedPath)
    try fixture.git(["add", removedPath])
    try fixture.git(["commit", "-m", "Track an article"])
    let remoteURL = try fixture.makeUpstream()

    // Publish through the local-only fixture's remote without advancing the checkout or its
    // tracking ref. A subsequent success must obtain upstream evidence from fetch.
    try fixture.git(["switch", "-c", "contributor"])
    try fixture.git(["rm", removedPath])
    try fixture.write(
      fixture.article(title: "Remote article", body: "Remote body."), path: articlePath)
    try fixture.write("Remote asset", path: assetPath)
    try fixture.git(["add", articlePath, assetPath])
    try fixture.git(["commit", "-m", "Update upstream content"])
    try fixture.git(["push", remoteURL.path, "HEAD:refs/heads/main"])
    try fixture.git(["switch", "main"])
    let initialHead = try fixture.git(["rev-parse", "HEAD"])

    let store = try fixture.makeStore()
    let activeID = store.activeProfileID
    let activeDrafts = store.drafts
    let secondaryID = store.createProfile(named: "Secondary").id
    store.updateActiveProfile { profile in
      fixture.configure(&profile)
      profile.repositoryBaseURL = remoteURL.absoluteString
    }
    store.selectProfile(activeID)
    store.updateRepositoryAutoSyncSettings(
      RepositoryAutoSyncSettings(
        isEnabled: true, intervalMinutes: 5, fetchBeforeScan: true,
        autoImportRemoteArticles: true),
      for: secondaryID
    )

    let firstRun = Date(timeIntervalSince1970: 1_800_000_000)
    let didRun = await store.runRepositoryAutoSync(for: secondaryID, now: firstRun)
    XCTAssertTrue(didRun)
    let state = store.repositoryAutoSyncState(for: secondaryID)
    XCTAssertEqual(state.status, .scanned)
    XCTAssertEqual(state.lastFetchAt, firstRun)
    XCTAssertEqual(state.fetchSucceeded, true)
    XCTAssertEqual(Set(state.remoteChangedPaths), [articlePath, removedPath, assetPath])
    XCTAssertEqual(state.remoteChangedFileCount, 3)
    XCTAssertEqual(state.importableRemoteArticleCount, 1)
    XCTAssertEqual(state.nonArticleRemoteChangedFileCount, 2)
    XCTAssertEqual(state.lastAutoImportedArticleCount, 0)
    XCTAssertEqual(store.activeProfileID, activeID)
    XCTAssertEqual(store.repositoryAutoSyncState, .idle)
    let remainingDrafts = store.drafts.filter { $0.siteProfileID == activeID }
    XCTAssertEqual(remainingDrafts.map(\.id), activeDrafts.map(\.id))
    XCTAssertEqual(remainingDrafts.map(\.title), activeDrafts.map(\.title))
    XCTAssertEqual(remainingDrafts.map(\.bodyMarkdown), activeDrafts.map(\.bodyMarkdown))
    XCTAssertEqual(remainingDrafts.map(\.repositoryBinding), activeDrafts.map(\.repositoryBinding))
    XCTAssertFalse(store.drafts.contains { $0.repositoryPath == articlePath })
    XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), initialHead)
    XCTAssertEqual(try fixture.git(["status", "--porcelain"]), "")

    // Reuse the refreshed tracking reference to exercise the same remote change through the UI.
    store.selectProfile(secondaryID)
    await store.refreshRepositoryReportAsync()
    let file = try XCTUnwrap(
      store.repository.report?.remoteChangedFiles.first { $0.displayPath == articlePath })
    let patch = await store.repository.loadLineDiff(for: file, isRemote: true)
    XCTAssertTrue(patch?.contains("+Remote body.") == true)
    XCTAssertEqual(
      store.repository.report?.remoteChangedFiles.first { $0.id == file.id }?.lineDiff, patch)
    store.selectProfile(activeID)

    try FileManager.default.moveItem(
      at: remoteURL, to: fixture.rootURL.appendingPathComponent("unavailable.git"))
    let secondRun = firstRun.addingTimeInterval(300)
    let didRunAgain = await store.runRepositoryAutoSync(for: secondaryID, now: secondRun)
    XCTAssertTrue(didRunAgain)
    let failed = store.repositoryAutoSyncState(for: secondaryID)
    XCTAssertEqual(failed.status, .fetchFailed)
    XCTAssertEqual(failed.lastFetchAt, secondRun)
    XCTAssertEqual(failed.fetchSucceeded, false)
    XCTAssertEqual(failed.remoteChangedPaths, state.remoteChangedPaths)
    XCTAssertEqual(failed.importableRemoteArticleCount, state.importableRemoteArticleCount)
    XCTAssertEqual(store.repositoryAutoSyncState, .idle)
    await store.waitForPendingSave()
  }

  #if DEBUG
    func testConcurrentManualChecksJoinOneSameProfileRun() async throws {
      let store = try TestWorkbenchFactory.makeStore(prefix: "RepositoryQualityAcceptanceJoin")
      store.updateRepositoryAutoSyncSettings(.init(isEnabled: true))
      let gate = QualityRepositoryAcceptanceGate(description: "First auto-sync started")
      var startCount = 0
      store.repositoryStore.repositoryAutoSyncBeforeRunTestHook = { _ in
        startCount += 1
        if startCount == 1 { await gate.wait() }
      }
      defer { store.repositoryStore.repositoryAutoSyncBeforeRunTestHook = nil }

      let originalTime = Date(timeIntervalSince1970: 1_800_000_000)
      let original = Task { await store.runRepositoryAutoSync(now: originalTime) }
      await fulfillment(of: [gate.entered], timeout: 5)
      let joined = Task {
        Task { gate.release() }
        return await store.runRepositoryAutoSync(now: originalTime.addingTimeInterval(300))
      }
      let originalResult = await original.value
      let joinedResult = await joined.value

      XCTAssertTrue(originalResult)
      XCTAssertTrue(joinedResult)
      XCTAssertEqual(startCount, 1)
      XCTAssertEqual(store.repositoryAutoSyncState.lastRunAt, originalTime)
      await store.waitForPendingSave()
    }

    func testForegroundAutoImportRejectsAnUpstreamRefChangedDuringScan() async throws {
      let fixture = try QualityRepositoryAcceptanceFixture()
      defer { fixture.remove() }
      let remote = try fixture.makeUpstream()
      let path = "content/posts/remote.md"
      try fixture.git(["switch", "-c", "incoming"])
      try fixture.write(fixture.article(title: "Incoming", body: "Body."), path: path)
      try fixture.git(["add", path])
      try fixture.git(["commit", "-m", "Incoming"])
      try fixture.git(["push", remote.path, "HEAD:refs/heads/main"])
      try fixture.git(["switch", "main"])
      let oldSHA = try fixture.git(["rev-parse", "HEAD"])

      let store = try fixture.makeStore()
      store.updateActiveProfile { $0.repositoryBaseURL = remote.absoluteString }
      store.updateRepositoryAutoSyncSettings(
        .init(isEnabled: true, fetchBeforeScan: true, autoImportRemoteArticles: true))
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = {
        do {
          try fixture.git(["update-ref", "refs/remotes/origin/main", oldSHA])
        } catch {
          XCTFail("Could not change the test tracking reference: \(error)")
        }
      }
      defer { store.repositoryStore.repositoryScanBeforeApplyingTestHook = nil }

      let performed = await store.runRepositoryAutoSync()
      XCTAssertTrue(performed)
      XCTAssertEqual(store.repositoryAutoSyncState.status, .fetchFailed)
      XCTAssertEqual(store.repositoryAutoSyncState.lastAutoImportedArticleCount, 0)
      XCTAssertFalse(store.drafts.contains { $0.repositoryPath == path })
      XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"]), oldSHA)
      await store.waitForPendingSave()
    }
  #endif

  func testForcedAutoSyncRejectsDisabledAndUnknownProfiles() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "RepositoryQualityAcceptanceDisabled")
    let activeID = store.activeProfileID
    let secondaryID = store.createProfile(named: "Secondary").id
    store.selectProfile(activeID)

    let foreground = await store.runRepositoryAutoSync()
    let background = await store.runRepositoryAutoSync(for: secondaryID)
    let unknownID = UUID()
    let unknown = await store.runRepositoryAutoSync(for: unknownID)

    XCTAssertFalse(foreground)
    XCTAssertFalse(background)
    XCTAssertFalse(unknown)
    XCTAssertEqual(store.repositoryAutoSyncState.status, .disabled)
    XCTAssertEqual(store.repositoryAutoSyncState(for: secondaryID).status, .disabled)
    XCTAssertEqual(store.repositoryAutoSyncState(for: unknownID), .idle)
    await store.waitForPendingSave()
  }

  func testAutoSyncReviewShowsImportHistoryAndRemovesOnlyPublishedPathsFromQueue() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "RepositoryQualityAcceptanceReview")
    let activeID = store.activeProfileID
    let secondaryID = store.createProfile(named: "Secondary").id
    store.selectProfile(activeID)
    let published = "content/posts/already-published.md"
    let pending = "content/posts/waiting.md"
    let asset = "static/images/manual.png"
    let otherState = RepositoryAutoSyncState(status: .scanned, remoteChangedPaths: [published])
    store.setRepositoryAutoSyncState(otherState, for: secondaryID)
    var state = RepositoryAutoSyncState(
      status: .scanned, remoteChangedFileCount: 3, remoteChangedPaths: [published, pending, asset])
    state.lastAutoImportAt = Date(timeIntervalSince1970: 1_800_000_000)
    state.lastAutoImportedArticleCount = 2
    state.lastAutoImportConflictCount = 1
    state.lastAutoImportDeletionCount = 3
    store.setRepositoryAutoSyncState(state)

    store.repositoryStore.recordRemoteRepositoryPublishInAutoSync(
      RemoteRepositoryPublishResult(
        provider: .github, mode: .directCommit, branchName: "main", targetBranch: "main",
        changedPaths: [published], commitSHA: "published"
      )
    )

    XCTAssertEqual(store.repositoryAutoSyncState.remoteChangedPaths, [pending, asset])
    XCTAssertEqual(store.repositoryAutoSyncState.remoteChangedFileCount, 2)
    XCTAssertEqual(store.repositoryAutoSyncState.importableRemoteArticleCount, 1)
    XCTAssertEqual(store.repositoryAutoSyncState.nonArticleRemoteChangedFileCount, 1)
    XCTAssertEqual(store.repositoryAutoSyncState(for: secondaryID), otherState)
    let review = store.repositoryAutoSyncReviewMarkdown
    XCTAssertTrue(review.contains("## 最近自动导入"))
    XCTAssertTrue(review.contains("- 导入文章：2"))
    XCTAssertTrue(review.contains("- 本地冲突：1"))
    XCTAssertTrue(review.contains("- 远端删除待确认：3"))
    XCTAssertTrue(review.contains("## 最近线上写入"))
    XCTAssertTrue(review.contains("- \(published)"))
  }

  func testApplyingADiffForAnUnknownRemoteFileLeavesReportUntouched() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    await store.refreshRepositoryReportAsync()
    let present = RepositoryChangedFile(
      status: "A", path: "content/posts/current.md", kind: .added)
    let deletedFromReport = RepositoryChangedFile(
      status: "A", path: "content/posts/stale.md", kind: .added)
    var report = try XCTUnwrap(store.repository.report)
    report.remoteChangedFiles = [present]
    store.setRepositoryReport(report)
    let revision = store.repositoryReportRevision

    store.repositoryStore.applyLineDiff("+Stale contents", to: deletedFromReport, isRemote: true)

    XCTAssertEqual(store.repository.report, report)
    XCTAssertEqual(store.repositoryReportRevision, revision)
    await store.waitForPendingSave()
  }

  func testRemoteLineDiffCachesEmptyResultsAndInvalidatesForTheNextReport() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    await store.refreshRepositoryReportAsync()
    let initial = try XCTUnwrap(store.repository.report)

    // A remote summary restored without upstream evidence cannot produce a patch.
    // Opening it a second time must still return an empty result.
    let files = (0..<49).map {
      RepositoryChangedFile(status: "A", path: "content/posts/file-\($0).md", kind: .added)
    }
    let first = try XCTUnwrap(files.first)
    var report = initial
    report.remoteChangedFiles = files
    store.setRepositoryReport(report)
    let before = store.repositoryStore.repositoryLineDiffReportRevision
    let firstResult = await store.repository.loadLineDiff(for: first, isRemote: true)
    let cachedResult = await store.repository.loadLineDiff(for: first, isRemote: true)
    XCTAssertNil(firstResult)
    XCTAssertNil(cachedResult)
    for file in files.dropFirst() {
      let result = await store.repository.loadLineDiff(for: file, isRemote: true)
      XCTAssertNil(result, file.displayPath)
    }
    XCTAssertEqual(store.repositoryStore.repositoryLineDiffReportRevision, before)
    XCTAssertEqual(store.repository.report?.remoteChangedFiles, files)

    await store.refreshRepositoryReportAsync()
    XCTAssertNotEqual(store.repositoryStore.repositoryLineDiffReportRevision, before)
    XCTAssertTrue(store.repository.report?.remoteChangedFiles.isEmpty == true)
    let removed = await store.repository.loadLineDiff(for: first, isRemote: true)
    XCTAssertNil(removed)
    await store.waitForPendingSave()
  }
}

struct QualityRepositoryAcceptanceFixture {
  let rootURL: URL
  let checkoutURL: URL

  init() throws {
    rootURL = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "RepositoryQualityAcceptance")
    checkoutURL = rootURL.appendingPathComponent("checkout", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: checkoutURL, withIntermediateDirectories: true)
      try git(["init", "--initial-branch=main"])
      try git(["config", "user.email", "tests@example.com"])
      try git(["config", "user.name", "Tests"])
      try write("Initial\n", path: "README.md")
      try git(["add", "README.md"])
      try git(["commit", "-m", "Initial"])
    } catch {
      remove()
      throw error
    }
  }

  @MainActor
  func makeStore() throws -> WorkbenchStore {
    let store = try TestWorkbenchFactory.makeStore(
      fileURL: rootURL.appendingPathComponent("workbench.json"))
    store.updateActiveProfile { configure(&$0) }
    return store
  }

  func configure(_ profile: inout SiteProfile) {
    profile.rememberLocalRepositoryRoot(checkoutURL)
    profile.branch = "main"
    profile.contentRoot = "content"
    profile.assetRoot = "static"
    profile.markdownPathPattern = "content/posts/{slug}.md"
  }

  func remove() {
    try? FileManager.default.removeItem(at: rootURL)
  }

  @discardableResult
  func git(_ arguments: [String]) throws -> String {
    try gitTestCommand(arguments, rootURL: checkoutURL, errorDomain: "RepositoryQualityAcceptance")
  }

  func makeUpstream() throws -> URL {
    let remote = rootURL.appendingPathComponent("remote.git", isDirectory: true)
    try git(["init", "--bare", "--initial-branch=main", remote.path])
    try git(["remote", "add", "origin", remote.path])
    try git(["push", "-u", "origin", "main"])
    return remote
  }

  func write(_ text: String, path: String) throws {
    let url = checkoutURL.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  func article(title: String, body: String) -> String {
    """
    ---
    title: \(title)
    ---

    \(body)
    """
  }
}

#if DEBUG
  @MainActor
  final class QualityRepositoryAcceptanceGate {
    let entered: XCTestExpectation
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(description: String) {
      entered = XCTestExpectation(description: description)
    }

    func wait() async {
      entered.fulfill()
      guard !released else { return }
      await withCheckedContinuation { continuation = $0 }
    }

    func release() {
      released = true
      continuation?.resume()
      continuation = nil
    }
  }
#endif
