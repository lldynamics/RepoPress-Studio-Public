import Foundation
import PublishingDomainContracts
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class ArticlePublishTrackingStoreTests: XCTestCase {
  func testCloudflareRepositoryCheckRequiresScopedCredentialsAndConfiguration() throws {
    let tokens = KeychainTokenStore(
      service: "tracking-test", accountPrefix: "repository-provider", inMemory: true)
    let deployment = DeploymentStore(
      deploymentTokenStore: .inMemoryDeployment(), repositoryTokenStore: tokens)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repositoryBaseURL = "https://api.github.com"
    profile.deploymentProvider = .cloudflarePages
    profile.deploymentAccountID = "account"
    profile.deploymentProjectID = "site"
    XCTAssertFalse(deployment.repositoryCloudflareCheckAvailable(profile: profile))
    try tokens.saveRepositoryToken("fixture-token", for: profile)
    XCTAssertTrue(deployment.repositoryCloudflareCheckAvailable(profile: profile))
    profile.deploymentProjectID = nil
    XCTAssertFalse(deployment.repositoryCloudflareCheckAvailable(profile: profile))
    profile.deploymentProjectID = "site"
    profile.repositoryBaseURL = "https://github.example"
    XCTAssertFalse(deployment.repositoryCloudflareCheckAvailable(profile: profile))
  }

  func testAutomaticFollowupWorksWithSitePollingDisabledAndPersistsCompletion() async throws {
    let (store, transport, url) = try fixture()
    defer { stop(store) }
    let record = trackedRecord(store)
    store.setReleaseRecords([record])

    let didRun = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())

    XCTAssertTrue(didRun)
    XCTAssertFalse(store.deploymentPollingSettings.isEnabled)
    let completed = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertEqual(store.articlePublishProgress(for: completed)?.phase, .online)
    XCTAssertNotNil(completed.articlePublishTrackingRequest?.completedSnapshot)
    XCTAssertFalse(store.hasPendingArticlePublishTracking)
    let requests = await transport.requests()
    XCTAssertTrue(requests.contains { $0.url?.path == "/status" })
    XCTAssertTrue(
      requests.contains {
        $0.url?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "article"
      })

    await store.waitForPendingSave()
    let restored = makeStore(url: url, transport: transport)
    defer { stop(restored) }
    let restoredRecord = try XCTUnwrap(restored.releaseRecords.first)
    let restoredRequest = try XCTUnwrap(restoredRecord.articlePublishTrackingRequest)
    let originalRequest = try XCTUnwrap(completed.articlePublishTrackingRequest)
    XCTAssertEqual(restoredRequest.target, originalRequest.target)
    XCTAssertEqual(
      restoredRequest.startedAt.timeIntervalSince1970,
      originalRequest.startedAt.timeIntervalSince1970, accuracy: 1)
    XCTAssertEqual(
      restoredRequest.deadline.timeIntervalSince1970,
      originalRequest.deadline.timeIntervalSince1970, accuracy: 1)
    XCTAssertEqual(restoredRequest.completedSnapshot?.id, originalRequest.completedSnapshot?.id)
    XCTAssertEqual(restored.articlePublishProgress(for: restoredRecord)?.phase, .online)
    let before = await transport.requests().count
    let ranAgain = await restored.deploymentStore.tickArticlePublishTracking(
      store: restored, now: Date())
    XCTAssertFalse(ranAgain)
    let after = await transport.requests().count
    XCTAssertEqual(before, after)
  }

  func testCompletedTaskSurvivesLaterUnknownCheckUntilExplicitRecheck() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    store.setReleaseRecords([trackedRecord(store)])
    _ = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    let completed = try XCTUnwrap(store.releaseRecords.first)
    await transport.setMode(.offline)
    _ = await store.refreshDeploymentStatus(for: completed)
    XCTAssertEqual(
      store.articlePublishProgress(for: try XCTUnwrap(store.releaseRecords.first))?.phase, .online)

    await store.recheckArticlePublication(completed)
    let renewed = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertNil(renewed.articlePublishTrackingRequest?.completedSnapshot)
    XCTAssertTrue(store.articlePublishProgress(for: renewed)?.isPending == true)
    XCTAssertEqual(renewed.commitSHA, completed.commitSHA)
    XCTAssertEqual(renewed.sourceDocumentDigest, completed.sourceDocumentDigest)
    XCTAssertEqual(store.releaseRecords.count, 1)
  }

  func testPendingRequestResumesAfterReloadWithoutChangingPollingPreference() async throws {
    let (store, transport, url) = try fixture()
    defer { stop(store) }
    let record = trackedRecord(store)
    store.setReleaseRecords([record])
    store.save()
    await store.waitForPendingSave()
    let restored = makeStore(url: url, transport: transport)
    defer { stop(restored) }
    XCTAssertTrue(restored.hasPendingArticlePublishTracking)
    XCTAssertTrue(restored.operationalPollingClientIDs.isEmpty)
    XCTAssertNotNil(restored.operationalPollingTask)
    for _ in 0..<200 where restored.hasPendingArticlePublishTracking {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertFalse(restored.hasPendingArticlePublishTracking)
    XCTAssertEqual(
      restored.articlePublishProgress(for: try XCTUnwrap(restored.releaseRecords.first))?.phase,
      .online)
    XCTAssertFalse(restored.deploymentPollingSettings.isEnabled)
  }

  func testClosingLastWindowKeepsPendingFollowupAlive() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    await transport.setMode(.building)
    store.setReleaseRecords([trackedRecord(store)])
    let client = UUID()
    store.startOperationalPolling(clientID: client)
    let generation = store.operationalPollingGeneration
    store.stopOperationalPolling(clientID: client)
    XCTAssertTrue(store.operationalPollingClientIDs.isEmpty)
    XCTAssertNotNil(store.operationalPollingTask)
    XCTAssertEqual(store.operationalPollingGeneration, generation)
    for _ in 0..<200 {
      if await transport.requests().isEmpty == false { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let requests = await transport.requests()
    XCTAssertFalse(requests.isEmpty)
  }

  func testConcurrentTicksCoalesceAndRespectCheckInterval() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    await transport.setMode(.building, delay: true)
    store.setReleaseRecords([trackedRecord(store)])
    let now = Date()
    let first = Task {
      await store.deploymentStore.tickArticlePublishTracking(store: store, now: now)
    }
    for _ in 0..<200 {
      if await transport.requests().isEmpty == false { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let second = await store.deploymentStore.tickArticlePublishTracking(store: store, now: now)
    XCTAssertFalse(second)
    let didRun = await first.value
    XCTAssertTrue(didRun)
    let before = await transport.requests().count
    let tooSoon = await store.deploymentStore.tickArticlePublishTracking(
      store: store, now: now.addingTimeInterval(1))
    XCTAssertFalse(tooSoon)
    let after = await transport.requests().count
    XCTAssertEqual(before, after)
  }

  func testTransientArticle404KeepsFollowingAndThenCompletes() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    await transport.setMode(.articleMissing)
    store.setReleaseRecords([trackedRecord(store)])
    _ = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    let waiting = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertEqual(store.articlePublishProgress(for: waiting)?.phase, .verifyingArticle)
    XCTAssertNil(waiting.articlePublishTrackingRequest?.completedSnapshot)
    await transport.setMode(.ready)
    _ = await store.deploymentStore.tickArticlePublishTracking(
      store: store, now: Date().addingTimeInterval(16))
    XCTAssertEqual(
      store.articlePublishProgress(for: try XCTUnwrap(store.releaseRecords.first))?.phase, .online)
  }

  func testBackgroundTrackingUsesOriginalProfileAndRejectsDeletedOrChangedTarget() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    let profileA = store.activeProfile
    let record = trackedRecord(store)
    store.setReleaseRecords([record])
    var profileB = profileA
    profileB.id = UUID()
    profileB.deploymentStatusEndpointURL = "https://other.example/status"
    store.publishingStore.profiles.append(profileB)
    store.selectProfile(profileB.id)
    _ = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    let requests = await transport.requests()
    XCTAssertFalse(requests.isEmpty)
    XCTAssertTrue(requests.allSatisfy { $0.url?.host == "tracking.example" })
    XCTAssertEqual(store.activeProfileID, profileB.id)

    store.setReleaseRecords([record])
    store.publishingStore.profiles.removeAll { $0.id == profileA.id }
    XCTAssertEqual(store.articlePublishProgress(for: record)?.phase, .needsAttention)
    XCTAssertFalse(store.canRecheckArticlePublication(record))
    XCTAssertFalse(store.canCheckDeploymentStatus(for: record))
    let deletedRefresh = await store.refreshDeploymentStatus(for: record)
    XCTAssertNil(deletedRefresh)
    let ranDeleted = await store.deploymentStore.tickArticlePublishTracking(
      store: store, now: Date().addingTimeInterval(20))
    XCTAssertFalse(ranDeleted)
    var changed = profileA
    changed.deploymentStatusEndpointURL = "https://changed.example/status"
    store.publishingStore.profiles.append(changed)
    XCTAssertFalse(store.canCheckDeploymentStatus(for: record))
    let changedRefresh = await store.refreshDeploymentStatus(for: record)
    XCTAssertNil(changedRefresh)
    let ranChanged = await store.deploymentStore.tickArticlePublishTracking(
      store: store, now: Date().addingTimeInterval(40))
    XCTAssertFalse(ranChanged)
    let after = await transport.requests()
    XCTAssertEqual(after.count, requests.count)
  }

  func testExpiredAndUnconfiguredRequestsDoNotFetch() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    var record = trackedRecord(store)
    record.articlePublishTrackingRequest = ArticlePublishTrackingRequest(
      profile: store.activeProfile, now: Date().addingTimeInterval(-1801))
    store.setReleaseRecords([record])
    let expired = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    XCTAssertFalse(expired)
    XCTAssertEqual(store.articlePublishProgress(for: record)?.phase, .needsAttention)
    store.updateActiveProfile {
      $0.deploymentStatusEndpointURL = nil
      $0.deploymentSiteURL = nil
    }
    record = trackedRecord(store)
    store.setReleaseRecords([record])
    let unconfigured = await store.deploymentStore.tickArticlePublishTracking(
      store: store, now: Date())
    XCTAssertFalse(unconfigured)
    XCTAssertEqual(store.articlePublishProgress(for: record)?.phase, .needsAttention)
    let requests = await transport.requests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testMissingCloudflareTokenWithSiteURLNeedsAttentionAndDoesNotPoll() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    store.updateActiveProfile {
      $0.deploymentProvider = .cloudflarePages
      $0.deploymentAccountID = "account"
      $0.deploymentProjectID = "site"
      $0.deploymentSiteURL = "https://tracking.example/"
      $0.deploymentStatusEndpointURL = nil
    }
    let record = trackedRecord(store)
    store.setReleaseRecords([record])

    XCTAssertTrue(store.canCheckDeploymentStatus(for: record))
    XCTAssertEqual(store.articlePublishProgress(for: record)?.phase, .needsAttention)
    XCTAssertTrue(
      store.articlePublishProgress(for: record)?.message.contains("Cloudflare") == true)
    let didRun = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    XCTAssertFalse(didRun)
    let requests = await transport.requests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testManualRecheckWithMissingCloudflareTokenStillChecksArticlePage() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    store.updateActiveProfile {
      $0.deploymentProvider = .cloudflarePages
      $0.deploymentAccountID = "account"
      $0.deploymentProjectID = "site"
      $0.deploymentSiteURL = "https://tracking.example/"
      $0.deploymentStatusEndpointURL = nil
    }
    let record = trackedRecord(store)
    store.setReleaseRecords([record])
    _ = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    let automaticRequests = await transport.requests()
    XCTAssertTrue(automaticRequests.isEmpty)

    await store.recheckArticlePublication(record)
    let requests = await transport.requests()
    XCTAssertTrue(requests.contains { $0.url?.path == "/article" })
  }

  func testMissingVersionMarkerStopsAutomaticTrackingAfterAttributedDeployment() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    await transport.setMode(.missingMarker)
    let record = trackedRecord(store)
    store.setReleaseRecords([record])

    let didRun = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    XCTAssertTrue(didRun)
    let current = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertEqual(store.articlePublishProgress(for: current)?.phase, .needsAttention)
    XCTAssertFalse(store.hasPendingArticlePublishTracking)
    XCTAssertNil(current.articlePublishTrackingRequest?.completedSnapshot)
  }

  func testChangedProfileDuringCheckDropsResponse() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    await transport.setMode(.ready, delay: true)
    let record = trackedRecord(store)
    store.setReleaseRecords([record])
    let check = Task {
      await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    }
    for _ in 0..<200 {
      if await transport.requests().isEmpty == false { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    store.updateActiveProfile { $0.deploymentStatusEndpointURL = "https://changed.example/status" }
    _ = await check.value
    XCTAssertNil(store.deploymentStatusSnapshot(for: record))
    XCTAssertNil(store.releaseRecords.first?.articlePublishTrackingRequest?.completedSnapshot)
  }

  func testExpiredRequestCannotCompleteFromLaterManualCheck() async throws {
    let (store, _, _) = try fixture()
    defer { stop(store) }
    var record = trackedRecord(store)
    record.articlePublishTrackingRequest = ArticlePublishTrackingRequest(
      profile: store.activeProfile, now: Date().addingTimeInterval(-1801))
    store.setReleaseRecords([record])
    let snapshot = await store.refreshDeploymentStatus(for: record)
    XCTAssertTrue(snapshot?.verifiesAllArticles(in: record) == true)
    let current = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertNil(current.articlePublishTrackingRequest?.completedSnapshot)
    XCTAssertEqual(store.articlePublishProgress(for: current)?.phase, .needsAttention)
  }

  func testAttributedPlatformFailureIsPersistedAsTerminalEvidence() async throws {
    let (store, transport, _) = try fixture()
    defer { stop(store) }
    await transport.setMode(.platformFailed)
    store.setReleaseRecords([trackedRecord(store)])
    _ = await store.deploymentStore.tickArticlePublishTracking(store: store, now: Date())
    let failed = try XCTUnwrap(store.releaseRecords.first)
    XCTAssertEqual(failed.articlePublishTrackingRequest?.completedSnapshot?.platformLevel, .failed)
    XCTAssertEqual(store.articlePublishProgress(for: failed)?.phase, .needsAttention)
    XCTAssertFalse(store.hasPendingArticlePublishTracking)
  }

  private func fixture() throws -> (WorkbenchStore, ArticleTrackingTransport, URL) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("workbench.json")
    let transport = ArticleTrackingTransport()
    let store = makeStore(url: url, transport: transport)
    store.updateActiveProfile {
      $0.branch = "main"
      $0.deploymentProvider = .custom
      $0.deploymentSiteURL = "https://tracking.example/"
      $0.deploymentStatusEndpointURL = "https://tracking.example/status"
    }
    return (store, transport, url)
  }

  private func makeStore(url: URL, transport: ArticleTrackingTransport) -> WorkbenchStore {
    WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url),
      deploymentStatusService: DeploymentStatusService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
  }

  private func trackedRecord(_ store: WorkbenchStore) -> ReleaseRecord {
    ReleaseRecord(
      kind: .remoteDirectCommit, title: "Article", summary: "",
      siteProfileID: store.activeProfileID,
      draftID: UUID(), draftTitle: "Article", publicPath: "/article/",
      publicURLText: "https://tracking.example/article/",
      sourceDocumentDigest: ArticleDraft.repositoryDocumentDigest("article"),
      markdownPath: "content/posts/article.md", branchName: "main", commitSHA: "release-sha",
      articlePublishTrackingRequest: ArticlePublishTrackingRequest(profile: store.activeProfile))
  }

  private func stop(_ store: WorkbenchStore) {
    store.operationalPollingClientIDs.removeAll()
    store.operationalPollingTask?.cancel()
    store.operationalPollingTask = nil
    store.operationalPollingTickTask?.cancel()
    store.operationalPollingTickTask = nil
  }
}

private actor ArticleTrackingTransport: RemoteRepositoryHTTPTransport {
  enum Mode: Equatable {
    case ready, building, articleMissing, missingMarker, offline, platformFailed
  }
  private var mode = Mode.ready
  private var delay = false
  private var captured: [URLRequest] = []
  func setMode(_ mode: Mode, delay: Bool = false) {
    self.mode = mode
    self.delay = delay
  }
  func requests() -> [URLRequest] { captured }
  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    captured.append(request)
    if delay { try await Task.sleep(for: .milliseconds(60)) }
    if mode == .offline { throw URLError(.notConnectedToInternet) }
    let url = try XCTUnwrap(request.url)
    let isStatus = url.path == "/status"
    let status = mode == .building ? "running" : mode == .platformFailed ? "failed" : "success"
    let body =
      isStatus
      ? "{\"status\":\"\(status)\",\"branch\":\"main\",\"commit_sha\":\"release-sha\"}"
      : mode == .missingMarker
        ? "<html><head><link rel=canonical href=\(url.absoluteString)></head><h1>Article</h1></html>"
        : "<html><head><meta name=repopress:source-digest content=\(ArticleDraft.repositoryDocumentDigest("article"))><link rel=canonical href=\(url.absoluteString)></head><h1>Article</h1></html>"
    let response = try XCTUnwrap(
      HTTPURLResponse(
        url: url, statusCode: !isStatus && mode == .articleMissing ? 404 : 200,
        httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
}

@MainActor
final class ExternalPublicationRecordingTests: XCTestCase {
  func testTwoDifferentArticleTargetsAtTheSameCommitAreBothRecorded() throws {
    let (store, profile) = try fixture()
    defer { stop(store) }
    let commit = "commit-shared"
    let first = target(path: "content/first.md", digest: "digest-first")
    let second = target(path: "content/second.md", digest: "digest-second")
    let result = result(commit: commit, paths: [first.markdownPath, second.markdownPath])

    store.recordConfirmedWorktreePush(result, profile: profile, article: first)
    store.recordConfirmedWorktreePush(result, profile: profile, article: second)

    XCTAssertEqual(store.releaseRecords.count, 2)
    XCTAssertEqual(
      Set(store.releaseRecords.compactMap(\.draftID)), [first.draftID, second.draftID])
    XCTAssertTrue(store.releaseRecords.allSatisfy { $0.commitSHA == commit })
  }

  func testRepeatedSameArticleTargetAtTheSameCommitIsDeduplicated() throws {
    let (store, profile) = try fixture()
    defer { stop(store) }
    let article = target(path: "content/repeated.md", digest: "digest-repeated")
    let result = result(commit: "commit-repeat", paths: [article.markdownPath])

    store.recordConfirmedWorktreePush(result, profile: profile, article: article)
    let firstID = try XCTUnwrap(store.releaseRecords.first?.id)
    store.recordConfirmedWorktreePush(result, profile: profile, article: article)

    XCTAssertEqual(store.releaseRecords.count, 1)
    XCTAssertEqual(store.releaseRecords.first?.id, firstID)
  }

  func testRepeatedArticleReconciliationPersistsRepairedBinding() async throws {
    let (store, profile) = try fixture()
    defer { stop(store) }
    let article = target(path: "content/repaired.md", digest: "digest-repaired")
    let draft = ArticleDraft(
      id: article.draftID, siteProfileID: profile.id, title: "Repair", draft: false,
      bodyMarkdown: "Body", status: .ready, repositoryPath: article.markdownPath)
    store.publishingStore.drafts.append(draft)
    let result = result(commit: "commit-repair", paths: [article.markdownPath])
    store.recordConfirmedWorktreePush(result, profile: profile, article: article)
    let index = try XCTUnwrap(store.publishingStore.drafts.firstIndex { $0.id == article.draftID })
    store.publishingStore.drafts[index] = draft
    store.save()
    store.recordConfirmedWorktreePush(result, profile: profile, article: article)
    await store.waitForPendingSave()
    let snapshot = try XCTUnwrap(store.persistenceStore.persistence.load())
    XCTAssertNotNil(snapshot.drafts.first { $0.id == article.draftID }?.repositoryBinding)
    XCTAssertEqual(store.releaseRecords.count, 1)
  }

  func testMatchingLocalWriteRetiresItsPublishActionButLaterDifferentDigestRemains() throws {
    let (store, profile) = try fixture()
    defer { stop(store) }
    let article = target(path: "content/article.md", digest: "frozen-digest")
    let result = result(commit: "commit-retirement", paths: [article.markdownPath])
    store.recordConfirmedWorktreePush(
      result, profile: profile, article: article, trackingRequested: true)
    let remote = try XCTUnwrap(store.releaseRecords.first)
    let frozenDigest = try XCTUnwrap(remote.sourceDocumentDigest)
    let matching = localWrite(
      from: remote, digest: frozenDigest, createdAt: Date(timeIntervalSince1970: 1))
    let later = localWrite(
      from: remote, digest: "later-digest", createdAt: Date().addingTimeInterval(10))

    let ledger = ReleaseLedgerService().ledger(
      releaseRecords: [matching, later, remote], deploymentStatusSnapshots: [:])

    XCTAssertTrue(ledger.entries.contains { $0.id == matching.id && $0.status == .localOnly })
    XCTAssertTrue(
      ledger.actionItems.contains { $0.recordID == later.id && $0.kind == .publishLocalChanges })
    XCTAssertFalse(ledger.actionItems.contains { $0.recordID == matching.id })
    XCTAssertEqual(ledger.summary.localPendingCount, 1)
  }

  func testDraftRemainsUnpublishedWithoutVerifiedArticleSnapshot() throws {
    let (store, profile) = try fixture()
    defer { stop(store) }
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Unverified draft", draft: true,
      bodyMarkdown: "Body", status: .ready, repositoryPath: "content/unverified.md")
    store.publishingStore.drafts.append(draft)
    let result = result(commit: "commit-without-target", paths: ["content/unverified.md"])

    store.recordConfirmedWorktreePush(result, profile: profile, article: nil)

    let recorded = try XCTUnwrap(store.releaseRecords.first)
    let recordedDraft = try XCTUnwrap(
      store.publishingStore.drafts.first(where: { $0.id == draft.id }))
    XCTAssertNil(recorded.draftID)
    XCTAssertNil(recorded.markdownPath)
    XCTAssertEqual(recordedDraft.status, .ready)
    XCTAssertTrue(recordedDraft.draft)
  }

  private func fixture() throws -> (WorkbenchStore, SiteProfile) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("external-publication-recording-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: directory.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile {
      $0.name = "External recording test"
      $0.branch = "main"
      $0.repoOwner = "owner"
      $0.repoName = "site"
      $0.deploymentProvider = nil
      $0.deploymentSiteURL = nil
      $0.deploymentStatusEndpointURL = nil
    }
    return (store, store.activeProfile)
  }

  private func target(path: String, digest: String) -> RepositoryWorktreeArticleVerificationTarget {
    RepositoryWorktreeArticleVerificationTarget(
      draftID: UUID(), title: path, summary: "Summary", markdownPath: path,
      sourceDocumentDigest: digest, repositoryBlobOID: "blob-\(digest)")
  }

  private func result(commit: String, paths: [String]) -> RepositoryWorktreePublishResult {
    RepositoryWorktreePublishResult(
      commitSHA: commit, branch: "main", pushed: true, remoteCommitSHA: commit,
      committedPaths: paths)
  }

  private func localWrite(from remote: ReleaseRecord, digest: String, createdAt: Date)
    -> ReleaseRecord
  {
    ReleaseRecord(
      kind: .localWrite, title: "Local edit", summary: "",
      siteProfileID: remote.siteProfileID, draftID: remote.draftID,
      sourceDocumentDigest: digest,
      markdownPath: remote.markdownPath, changedPaths: remote.changedPaths,
      repositoryProvider: remote.repositoryProvider,
      repositoryBaseURL: remote.repositoryBaseURL, repoOwner: remote.repoOwner,
      repoName: remote.repoName, branchName: remote.branchName, createdAt: createdAt)
  }

  private func stop(_ store: WorkbenchStore) {
    store.operationalPollingClientIDs.removeAll()
    store.operationalPollingTask?.cancel()
    store.operationalPollingTask = nil
    store.operationalPollingTickTask?.cancel()
    store.operationalPollingTickTask = nil
  }
}
