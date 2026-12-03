import Foundation
import PublishingGitCore
import XCTest

@testable import PublishingWorkbenchCore

final class RemoteRepositoryPublishOutcomeInvariantTests: XCTestCase {
  func testReviewSuccessRequiresNonEmptyReviewURL() throws {
    let result = makeResult(mode: .reviewRequest, changedPaths: ["index.md"], commitSHA: "abc123")
    XCTAssertNoThrow(
      try result.withReviewURL("https://github.com/owner/site/pull/1").validatedForSuccess())
    XCTAssertThrowsError(try result.validatedForSuccess()) { error in
      guard let publishError = error as? RemoteRepositoryPublishError else {
        return XCTFail("Expected RemoteRepositoryPublishError, got \(error)")
      }
      guard
        case .partialPublish(
          let provider, let mode, let branch, let target, let paths, let sha, _) = publishError
      else {
        return XCTFail("Expected partialPublish, got \(error)")
      }
      XCTAssertEqual(provider, .github)
      XCTAssertEqual(mode, .reviewRequest)
      XCTAssertEqual(branch, "codex/review")
      XCTAssertEqual(target, "main")
      XCTAssertEqual(paths, ["index.md"])
      XCTAssertEqual(sha, "abc123")
    }
  }

  func testReviewWithoutChangesOrURLRequiresRecovery() {
    let result = makeResult(mode: .reviewRequest, changedPaths: [], commitSHA: nil)
    XCTAssertThrowsError(try result.validatedForSuccess()) { error in
      guard let publishError = error as? RemoteRepositoryPublishError else {
        return XCTFail("Expected RemoteRepositoryPublishError, got \(error)")
      }
      guard case .reviewRecoveryUnavailable = publishError else {
        return XCTFail("Expected reviewRecoveryUnavailable, got \(error)")
      }
    }
  }

  func testReviewRejectsBlankAndNonHTTPURLs() {
    let result = makeResult(
      mode: .reviewRequest,
      changedPaths: ["index.md"],
      commitSHA: "abc123"
    )
    for invalidURL in ["   ", "pull/1", "javascript:alert(1)"] {
      XCTAssertThrowsError(try result.withReviewURL(invalidURL).validatedForSuccess()) { error in
        guard let publishError = error as? RemoteRepositoryPublishError,
          case .partialPublish = publishError
        else {
          return XCTFail("Expected partialPublish for \(invalidURL), got \(error)")
        }
      }
    }
  }

  func testNonReviewModesDoNotRequireReviewURL() throws {
    for mode in [RemoteRepositoryPublishMode.directCommit, .previewBranch] {
      XCTAssertNoThrow(
        try makeResult(mode: mode, changedPaths: ["index.md"], commitSHA: "abc123")
          .validatedForSuccess())
    }
  }

  func testCompletedMessagesPreserveLifecycleBoundaries() {
    XCTAssertTrue(
      RemoteRepositoryPublishMode.directCommit.completedProgressMessage.contains("部署待验证"))
    XCTAssertTrue(
      RemoteRepositoryPublishMode.reviewRequest.completedProgressMessage.contains("等待合并"))
    XCTAssertTrue(
      RemoteRepositoryPublishMode.reviewRequest.completedProgressMessage.contains("尚未部署"))
    XCTAssertTrue(
      RemoteRepositoryPublishMode.previewBranch.completedProgressMessage.contains("不影响正式分支"))
  }

  func testReviewRecoveryRejectsInvalidCreatedReviewResultsForBothProviders() async throws {
    for provider in RepositoryProvider.allCases {
      for reviewURL in invalidReviewURLs(provider: provider) {
        try await assertRecoveryRejectsInvalidResult(
          provider: provider, reviewURL: reviewURL, existing: false)
      }
    }
  }

  func testReviewRecoveryRejectsInvalidExistingReviewWithoutCreatingDuplicate() async throws {
    for provider in RepositoryProvider.allCases {
      for reviewURL in invalidReviewURLs(provider: provider) {
        try await assertRecoveryRejectsInvalidResult(
          provider: provider, reviewURL: reviewURL, existing: true)
      }
      for invalidHead in [nil, "", "different-head"] {
        try await assertRecoveryRejectsInvalidResult(
          provider: provider, reviewURL: validReviewURL(provider: provider), existing: true,
          reviewHeadSHA: invalidHead)
      }
      try await assertRecoveryRejectsInvalidResult(
        provider: provider, reviewURL: validReviewURL(provider: provider), existing: true,
        isOpen: false)
    }
  }

  func testReviewRecoveryRejectsEmptyHeadEvenWhenItMatchesRecordedDraft() async throws {
    for provider in RepositoryProvider.allCases {
      try await assertRecoveryRejectsInvalidResult(
        provider: provider, reviewURL: validReviewURL(provider: provider), existing: true,
        commitSHA: "")
    }
  }

  func testReviewRecoveryAcceptsCreatedAndExistingReviewsForBothProviders() async throws {
    for provider in RepositoryProvider.allCases {
      for existing in [false, true] {
        let reviewURL = validReviewURL(provider: provider)
        let (service, transport, profile, draft) = try recoveryScenario(
          provider: provider, reviewURL: reviewURL, existing: existing)

        let result = try await service.resumeReview(
          draft: draft, profile: profile, token: "fixture-token")

        XCTAssertEqual(result.provider, provider)
        XCTAssertEqual(result.mode, .reviewRequest)
        XCTAssertEqual(result.reviewURL, reviewURL)
        XCTAssertEqual(result.reviewNumber, 21)
        XCTAssertEqual(result.commitSHA, draft.recordedCommitSHA)
        XCTAssertEqual(result.changedPaths, draft.changedPaths)
        XCTAssertEqual(result.branchName, draft.branchName)
        XCTAssertEqual(result.targetBranch, draft.targetBranch)
        try await assertRecoveryRequests(transport, provider: provider, existing: existing)
      }
    }
  }

  func testReviewRecoveryRejectsChangedRepositoryBeforeAnyRequestForBothProviders() async throws {
    for provider in RepositoryProvider.allCases {
      let (service, transport, original, draft) = try recoveryScenario(
        provider: provider, reviewURL: validReviewURL(provider: provider), existing: true)
      var otherOwner = original
      otherOwner.repoOwner = "another-owner"
      var otherRepository = original
      otherRepository.repoName = "another-site"
      var otherProvider = original
      otherProvider.repositoryProvider = provider == .github ? .gitlab : .github
      var otherEndpoint = original
      otherEndpoint.repositoryBaseURL = "https://different.example.test"
      var otherEndpointPath = original
      otherEndpointPath.repositoryBaseURL = original.repositoryBaseURL + "/OtherAPI"
      var otherBranch = original
      otherBranch.branch = "other-target"
      for changed in [
        otherOwner, otherRepository, otherProvider, otherEndpoint, otherEndpointPath,
        otherBranch,
      ] {
        do {
          _ = try await service.resumeReview(draft: draft, profile: changed, token: "fixture-token")
          XCTFail("Accepted a different repository with the same branch and commit")
        } catch let error as RemoteRepositoryPublishError {
          guard case .reviewRecoveryUnavailable = error else {
            return XCTFail("Expected repository identity rejection, got \(error)")
          }
        }
      }
      let requests = await transport.capturedRequests()
      XCTAssertTrue(requests.isEmpty)
    }
  }

  func testReviewRecoveryNormalizesHostAndGitHubCoordinatesButPreservesGitLabCase() async throws {
    for provider in RepositoryProvider.allCases {
      let (service, transport, original, draft) = try recoveryScenario(
        provider: provider, reviewURL: validReviewURL(provider: provider), existing: true)
      var equivalent = original
      equivalent.repositoryBaseURL = original.repositoryBaseURL.uppercased() + "/"
      if provider == .github {
        equivalent.repoOwner = "OWNER"
        equivalent.repoName = "SITE"
      }
      let result = try await service.resumeReview(
        draft: draft, profile: equivalent, token: "fixture-token")
      XCTAssertEqual(result.reviewNumber, 21)
      let requests = await transport.capturedRequests()
      XCTAssertEqual(requests.count, 2)

      if provider == .gitlab {
        var changedCase = original
        changedCase.repoOwner = "OWNER"
        do {
          _ = try await service.resumeReview(
            draft: draft, profile: changedCase, token: "fixture-token")
          XCTFail("GitLab namespace case must retain the review-status identity boundary")
        } catch let error as RemoteRepositoryPublishError {
          guard case .reviewRecoveryUnavailable = error else { return XCTFail("\(error)") }
        }
        let afterRejection = await transport.capturedRequests()
        XCTAssertEqual(afterRejection.count, 2)
      }
    }
  }

  func testReviewRecoveryPreservesAPIPathCaseForBothProviders() async throws {
    for provider in RepositoryProvider.allCases {
      let transport = SequencedRemoteRepositoryTransport(responses: [])
      let service = RemoteRepositoryPublishService(transport: transport)
      var recordedProfile = SiteProfile.defaultProfile
      recordedProfile.repositoryProvider = provider
      recordedProfile.repositoryBaseURL = "https://enterprise.example.test/CaseSensitive"
      recordedProfile.repoOwner = "owner"
      recordedProfile.repoName = "site"
      recordedProfile.branch = "main"
      let draft = RemoteRepositoryReviewRecoveryDraft(
        recordID: UUID(), branchName: "publish/recovery", targetBranch: "main",
        title: "Recover", body: "Original commit", changedPaths: ["article.md"],
        recordedCommitSHA: "same-head",
        repositoryIdentity: try RemoteRepositoryRollbackIdentity(profile: recordedProfile))
      var differentPath = recordedProfile
      differentPath.repositoryBaseURL = "https://enterprise.example.test/casesensitive"
      do {
        _ = try await service.resumeReview(
          draft: draft, profile: differentPath, token: "fixture-token")
        XCTFail("API path case must remain part of the repository identity")
      } catch let error as RemoteRepositoryPublishError {
        guard case .reviewRecoveryUnavailable = error else { return XCTFail("\(error)") }
      }
      if provider == .gitlab {
        var explicitAPIPath = recordedProfile
        explicitAPIPath.repositoryBaseURL += "/api/v4/"
        XCTAssertNoThrow(try draft.validateRepositoryIdentity(profile: explicitAPIPath))
      }
      let requests = await transport.capturedRequests()
      XCTAssertTrue(requests.isEmpty)
    }
  }

  func testLegacyReviewRecoveryDraftDecodesButCannotAuthorizeRemoteRequests() async throws {
    let (service, transport, profile, draft) = try recoveryScenario(
      provider: .github, reviewURL: validReviewURL(provider: .github), existing: true)
    let encoded = try JSONEncoder().encode(draft)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "repositoryIdentity")
    let legacy = try JSONDecoder().decode(
      RemoteRepositoryReviewRecoveryDraft.self,
      from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(legacy.repositoryIdentity)
    do {
      _ = try await service.resumeReview(draft: legacy, profile: profile, token: "fixture-token")
      XCTFail("Legacy branch and SHA alone cannot authorize recovery")
    } catch let error as RemoteRepositoryPublishError {
      guard case .reviewRecoveryUnavailable = error else { return XCTFail("\(error)") }
    }
    let requests = await transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  private func invalidReviewURLs(provider: RepositoryProvider) -> [String?] {
    let validURL = validReviewURL(provider: provider)
    return [
      nil, "", " \n", "/owner/site/pull/21", "javascript:alert(1)",
      validURL.replacingOccurrences(of: "https:", with: "ftp:"),
      String(validURL.dropLast(2)),
      String(validURL.dropLast(2)) + "0",
      String(validURL.dropLast(2)) + "-1",
      String(validURL.dropLast(2)) + "unknown",
    ]
  }

  private func validReviewURL(provider: RepositoryProvider) -> String {
    switch provider {
    case .github: "https://github.com/owner/site/pull/21"
    case .gitlab: "https://gitlab.com/owner/site/-/merge_requests/21"
    }
  }

  private func recoveryScenario(
    provider: RepositoryProvider, reviewURL: String?, existing: Bool,
    commitSHA: String = "recorded-head", reviewHeadSHA: String? = "recorded-head",
    isOpen: Bool = true
  ) throws -> (
    RemoteRepositoryPublishService, SequencedRemoteRepositoryTransport,
    SiteProfile, RemoteRepositoryReviewRecoveryDraft
  ) {
    let urlKey = provider == .github ? "html_url" : "web_url"
    var reviewObject: [String: Any] = reviewURL.map { [urlKey: $0] } ?? [:]
    reviewObject["state"] = isOpen ? openReviewState(provider: provider) : "closed"
    if let reviewHeadSHA {
      switch provider {
      case .github: reviewObject["head"] = ["sha": reviewHeadSHA]
      case .gitlab: reviewObject["sha"] = reviewHeadSHA
      }
    }
    let reviewJSON = String(
      decoding: try JSONSerialization.data(withJSONObject: reviewObject), as: UTF8.self)
    let headJSON =
      provider == .github
      ? #"{"object":{"sha":"\#(commitSHA)"}}"#
      : #"{"commit":{"id":"\#(commitSHA)"}}"#
    var responses = [
      response(json: headJSON), response(json: existing ? "[\(reviewJSON)]" : "[]"),
    ]
    if !existing { responses.append(response(json: reviewJSON)) }
    let transport = SequencedRemoteRepositoryTransport(responses: responses)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = provider
    profile.repositoryBaseURL = provider.defaultBaseURL
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.branch = "main"
    let draft = RemoteRepositoryReviewRecoveryDraft(
      recordID: UUID(), branchName: "publish/recovery", targetBranch: "main",
      title: "Recover review", body: "Keep the previously uploaded commit",
      changedPaths: ["content/posts/article.md"], recordedCommitSHA: commitSHA,
      repositoryIdentity: try RemoteRepositoryRollbackIdentity(profile: profile))
    return (RemoteRepositoryPublishService(transport: transport), transport, profile, draft)
  }

  private func assertRecoveryRejectsInvalidResult(
    provider: RepositoryProvider, reviewURL: String?, existing: Bool,
    commitSHA: String = "recorded-head", reviewHeadSHA: String? = "recorded-head",
    isOpen: Bool = true, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let (service, transport, profile, draft) = try recoveryScenario(
      provider: provider, reviewURL: reviewURL, existing: existing, commitSHA: commitSHA,
      reviewHeadSHA: reviewHeadSHA, isOpen: isOpen)
    do {
      _ = try await service.resumeReview(draft: draft, profile: profile, token: "fixture-token")
      XCTFail(
        "Accepted incomplete \(provider) recovery: \(reviewURL ?? "nil")", file: file, line: line)
    } catch let error as RemoteRepositoryPublishError {
      guard
        case .partialPublish(
          let actualProvider, let mode, let branch, let target, let paths, let sha, _) = error
      else {
        return XCTFail(
          "Expected retained partial-publish evidence, got \(error)", file: file, line: line)
      }
      XCTAssertEqual(actualProvider, provider, file: file, line: line)
      XCTAssertEqual(mode, .reviewRequest, file: file, line: line)
      XCTAssertEqual(branch, draft.branchName, file: file, line: line)
      XCTAssertEqual(target, draft.targetBranch, file: file, line: line)
      XCTAssertEqual(paths, draft.changedPaths, file: file, line: line)
      XCTAssertEqual(sha, draft.recordedCommitSHA, file: file, line: line)
    }
    if commitSHA.isEmpty {
      let requests = await transport.capturedRequests()
      XCTAssertEqual(requests.map(\.httpMethod), ["GET"], file: file, line: line)
    } else {
      try await assertRecoveryRequests(
        transport, provider: provider, existing: existing, file: file, line: line)
    }
  }

  private func assertRecoveryRequests(
    _ transport: SequencedRemoteRepositoryTransport, provider: RepositoryProvider, existing: Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let requests = await transport.capturedRequests()
    XCTAssertEqual(
      requests.map(\.httpMethod), existing ? ["GET", "GET"] : ["GET", "GET", "POST"],
      file: file, line: line)
    let endpoint = provider == .github ? "pulls" : "merge_requests"
    XCTAssertTrue(
      requests.dropFirst().allSatisfy { $0.url?.lastPathComponent == endpoint },
      "Recovery may only look up or create the review, never upload files", file: file, line: line)
    let lookupURL = try XCTUnwrap(requests.dropFirst().first?.url, file: file, line: line)
    let query = URLComponents(url: lookupURL, resolvingAgainstBaseURL: false)?.queryItems
    XCTAssertEqual(
      query?.first(where: { $0.name == "state" })?.value,
      openReviewState(provider: provider), file: file, line: line)
  }

  private func openReviewState(provider: RepositoryProvider) -> String {
    provider == .github ? "open" : "opened"
  }

  private func makeResult(
    mode: RemoteRepositoryPublishMode,
    changedPaths: [String],
    commitSHA: String?
  ) -> RemoteRepositoryPublishResult {
    RemoteRepositoryPublishResult(
      provider: .github,
      mode: mode,
      branchName: mode == .directCommit ? "main" : "codex/review",
      targetBranch: "main",
      changedPaths: changedPaths,
      commitSHA: commitSHA
    )
  }
}

extension RemoteRepositoryPublishResult {
  fileprivate func withReviewURL(_ reviewURL: String) -> Self {
    var copy = self
    copy.reviewURL = reviewURL
    copy.reviewNumber = 1
    return copy
  }
}
