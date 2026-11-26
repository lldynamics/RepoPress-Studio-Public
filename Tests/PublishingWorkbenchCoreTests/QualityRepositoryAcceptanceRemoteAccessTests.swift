import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class RepositoryQualityAcceptanceRemoteAccessTests: XCTestCase {
  func testDeletingRepositoryTokenClearsCachedPermissionAndAvailability() async throws {
    let transport = SequencedWorkbenchRemoteRepositoryTransport(responses: [
      workbenchRemoteResponse(
        json: #"{"full_name":"owner/site","default_branch":"main","permissions":{"push":true}}"#)
    ])
    let store = try makeStore(transport: transport)
    let profile = store.activeProfile

    store.refreshRepositoryTokenAvailability(updatesMessage: true)
    XCTAssertEqual(store.repositoryTokenAvailability.accessState, .missing)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)

    XCTAssertTrue(store.saveRepositoryAccessToken("fixture-token"))
    store.refreshRepositoryTokenAvailability(updatesMessage: true)
    XCTAssertEqual(store.repositoryTokenAvailability.accessState, .available)
    XCTAssertEqual(store.publishActionFeedback?.status, .success)

    let authorized = await store.ensureRemoteRepositoryWriteAccess(for: profile)
    XCTAssertTrue(authorized)
    XCTAssertEqual(store.activeRemoteRepositoryAccessCheck?.canWrite, true)

    store.deleteRepositoryAccessToken()
    XCTAssertEqual(store.repositoryTokenAvailability.accessState, .missing)
    XCTAssertNil(store.activeRemoteRepositoryAccessCheck)
    XCTAssertNil(store.remoteRepositoryAccessCheck)
    XCTAssertEqual(store.publishActionFeedback?.status, .success)
    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.map(\.httpMethod), ["GET"])
    await store.waitForPendingSave()
  }

  func testCredentialMutationReportsFailureForInvalidRepositoryOrigin() async throws {
    let transport = CountingRemoteRepositoryTransport()
    let store = try makeStore(transport: transport)
    store.updateActiveProfile { $0.repositoryBaseURL = "http://insecure.example.test" }

    XCTAssertFalse(store.saveRepositoryAccessToken("fixture-token"))
    XCTAssertEqual(store.publishActionFeedback?.status, .failure)
    XCTAssertTrue(store.publishActionMessage?.contains("保存失败") == true)

    store.deleteRepositoryAccessToken()
    XCTAssertEqual(store.publishActionFeedback?.status, .failure)
    XCTAssertTrue(store.publishActionMessage?.contains("删除失败") == true)
    let requests = await transport.requestCount()
    XCTAssertEqual(requests, 0)
    await store.waitForPendingSave()
  }

  func testWritePermissionRechecksReadOnlyTokenAndRejectsAnotherSiteWithoutRequests()
    async throws
  {
    let transport = SequencedWorkbenchRemoteRepositoryTransport(responses: [
      workbenchRemoteResponse(
        json: #"{"full_name":"owner/site","default_branch":"main","permissions":{"push":false}}"#)
    ])
    let store = try makeStore(transport: transport)
    XCTAssertTrue(store.saveRepositoryAccessToken("fixture-token"))
    var otherProfile = store.activeProfile
    otherProfile.id = UUID()
    let invalidSite = await store.ensureRemoteRepositoryWriteAccess(for: otherProfile)
    XCTAssertFalse(invalidSite)
    XCTAssertEqual(store.publishActionFeedback?.status, .warning)
    let initialRequests = await transport.capturedRequests()
    XCTAssertTrue(initialRequests.isEmpty)

    let accepted = await store.ensureRemoteRepositoryWriteAccess(for: store.activeProfile)
    XCTAssertFalse(accepted)
    XCTAssertEqual(store.activeRemoteRepositoryAccessCheck?.canRead, true)
    XCTAssertEqual(store.activeRemoteRepositoryAccessCheck?.canWrite, false)
    XCTAssertEqual(store.publishActionFeedback?.status, .failure)

    let acceptedCached = await store.ensureRemoteRepositoryWriteAccess(for: store.activeProfile)
    XCTAssertFalse(acceptedCached)
    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.map(\.httpMethod), ["GET"])
    await store.waitForPendingSave()
  }

  func testConcurrentPermissionCheckDoesNotReplaceTheInFlightResult() async throws {
    let transport = SuspendedWorkbenchRemoteRepositoryTransport(
      response: workbenchRemoteResponse(
        json: #"{"full_name":"owner/site","default_branch":"main","permissions":{"push":true}}"#))
    let store = try makeStore(transport: transport)
    XCTAssertTrue(store.saveRepositoryAccessToken("fixture-token"))
    let running = Task { await store.checkRepositoryTokenAccess() }
    await transport.waitUntilRequestArrives()
    let duplicate = await store.checkRepositoryTokenAccess()
    let duplicateStatus = store.publishActionFeedback?.status
    await transport.resume()
    let completed = await running.value

    XCTAssertNil(duplicate)
    XCTAssertEqual(duplicateStatus, .warning)
    XCTAssertEqual(completed?.canWrite, true)
    XCTAssertEqual(store.activeRemoteRepositoryAccessCheck, completed)
    let requests = await transport.requestCount()
    XCTAssertEqual(requests, 1)
    await store.waitForPendingSave()
  }

  func testLegacyPermissionCheckWithoutAPIOriginStillExpires() async throws {
    let transport = CountingRemoteRepositoryTransport()
    let store = try makeStore(transport: transport)
    var legacy = RemoteRepositoryAccessCheck(
      provider: .github, repositoryName: "owner/site", defaultBranch: "main",
      canRead: true, canWrite: true, message: "Legacy proof")
    store.setRemoteRepositoryAccessCheck(legacy)
    XCTAssertEqual(store.activeRemoteRepositoryAccessCheck, legacy)
    XCTAssertFalse(store.hasStaleRemoteRepositoryAccessCheckForActiveProfile)

    legacy.checkedAt = Date(timeIntervalSince1970: 1)
    store.setRemoteRepositoryAccessCheck(legacy)
    XCTAssertNil(store.activeRemoteRepositoryAccessCheck)
    XCTAssertTrue(store.hasStaleRemoteRepositoryAccessCheckForActiveProfile)
    await store.waitForPendingSave()
  }

  func testFailedPublishRefreshRetainsPreviousReportAndItsRevision() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let remote = try fixture.makeUpstream()
    let store = try fixture.makeStore()
    store.updateActiveProfile { $0.repositoryBaseURL = remote.absoluteString }
    await store.refreshRepositoryReportAsync()
    let report = try XCTUnwrap(store.repository.report)
    let scanState = store.repository.scanState

    try FileManager.default.moveItem(
      at: remote, to: fixture.rootURL.appendingPathComponent("unavailable.git"))
    let fetch = await store.refreshRepositoryStateForPublishing()
    XCTAssertEqual(fetch?.status, .failed)
    XCTAssertEqual(store.repository.report, report)
    XCTAssertEqual(store.repository.scanState, scanState)
    XCTAssertFalse(store.isLocalRepositoryMutationRunning)
    await store.waitForPendingSave()
  }

  #if DEBUG
    func testCancelledPublishRefreshReturnsNoResultAfterScanStarts() async throws {
      let fixture = try QualityRepositoryAcceptanceFixture()
      defer { fixture.remove() }
      let store = try fixture.makeStore()
      let report = store.repository.report
      let gate = QualityRepositoryAcceptanceGate(description: "Publish refresh is scanning")
      store.repositoryStore.repositoryScanBeforeApplyingTestHook = { await gate.wait() }
      defer { store.repositoryStore.repositoryScanBeforeApplyingTestHook = nil }

      let refresh = Task { await store.refreshRepositoryStateForPublishing() }
      await fulfillment(of: [gate.entered], timeout: 5)
      refresh.cancel()
      gate.release()
      let result = await refresh.value

      XCTAssertNil(result)
      XCTAssertEqual(store.repository.report, report)
      XCTAssertFalse(store.isLocalRepositoryMutationRunning)
      await store.waitForPendingSave()
    }
  #endif

  func testAlreadyCancelledPublishRefreshSkipsScanAndReleasesMutation() async throws {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    let store = try fixture.makeStore()
    let scanState = store.repository.scanState
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await store.refreshRepositoryStateForPublishing()
    }
    let result = await task.value

    XCTAssertNil(result)
    XCTAssertEqual(store.repository.scanState, scanState)
    XCTAssertNil(store.repository.report)
    XCTAssertFalse(store.isLocalRepositoryMutationRunning)
    await store.waitForPendingSave()
  }

  func testPermissionCheckWithoutScanPreservesIncompleteConfiguration() async throws {
    let transport = CountingRemoteRepositoryTransport()
    let store = try makeStore(transport: transport)
    store.updateActiveProfile { $0.repoName = "" }
    XCTAssertTrue(store.saveRepositoryAccessToken("fixture-token"))
    XCTAssertNil(store.repository.report)
    let configured = store.activeProfile

    let check = await store.checkRepositoryTokenAccess()

    XCTAssertNil(check)
    XCTAssertEqual(store.activeProfile, configured)
    XCTAssertNil(store.activeRemoteRepositoryAccessCheck)
    XCTAssertEqual(store.publishActionFeedback?.status, .failure)
    let requests = await transport.requestCount()
    XCTAssertEqual(requests, 0)
    await store.waitForPendingSave()
  }

  func testIncompleteRepositoryIdentityConflictingWithOriginIsNotFilledAutomatically()
    async throws
  {
    let fixture = try QualityRepositoryAcceptanceFixture()
    defer { fixture.remove() }
    try fixture.git(["remote", "add", "origin", "https://github.com/detected/site.git"])
    let transport = CountingRemoteRepositoryTransport()
    let store = try makeStore(transport: transport)
    store.updateActiveProfile {
      fixture.configure(&$0)
      $0.repoOwner = "configured"
      $0.repoName = ""
    }
    await store.refreshRepositoryReportAsync()
    XCTAssertEqual(store.repository.report?.originRemote?.owner, "detected")
    XCTAssertTrue(store.saveRepositoryAccessToken("fixture-token"))

    let check = await store.checkRepositoryTokenAccess()
    XCTAssertNil(check)
    XCTAssertEqual(store.activeProfile.repoOwner, "configured")
    XCTAssertEqual(store.activeProfile.repoName, "")
    let requests = await transport.requestCount()
    XCTAssertEqual(requests, 0)
    await store.waitForPendingSave()
  }

  func testCredentialProofRejectsItsOldAPIOriginWhenConfigurationBecomesInvalid() async throws {
    let transport = CountingRemoteRepositoryTransport()
    let store = try makeStore(transport: transport)
    let old = RemoteRepositoryAccessCheck(
      provider: .github, repositoryName: "owner/site", apiBaseURL: "https://api.github.com",
      defaultBranch: "main", canRead: true, canWrite: true, message: "Proof")
    store.updateActiveProfile { $0.repositoryBaseURL = "http://insecure.example.test" }
    // A persisted proof can outlive malformed configuration loaded from disk.
    store.setRemoteRepositoryAccessCheck(old)

    XCTAssertNil(store.activeRemoteRepositoryAccessCheck)
    XCTAssertTrue(store.hasStaleRemoteRepositoryAccessCheckForActiveProfile)
    let requests = await transport.requestCount()
    XCTAssertEqual(requests, 0)
    await store.waitForPendingSave()
  }

  private func makeStore(transport: any RemoteRepositoryHTTPTransport) throws -> WorkbenchStore {
    let store = WorkbenchStore(
      persistence: try TestWorkbenchFactory.persistence(prefix: "RepositoryQualityAccess"),
      remoteRepositoryPublishService: RemoteRepositoryPublishService(transport: transport),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment()
    )
    store.updateActiveProfile {
      $0.repositoryProvider = .github
      $0.repositoryBaseURL = RepositoryProvider.github.defaultBaseURL
      $0.repoOwner = "owner"
      $0.repoName = "site"
      $0.branch = "main"
      $0.repositoryPublishStrategy = .direct
    }
    return store
  }
}
