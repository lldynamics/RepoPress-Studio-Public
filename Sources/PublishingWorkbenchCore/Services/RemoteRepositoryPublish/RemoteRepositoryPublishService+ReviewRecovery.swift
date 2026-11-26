import Foundation

extension RemoteRepositoryPublishService {
  public func resumeReview(
    draft: RemoteRepositoryReviewRecoveryDraft,
    profile: SiteProfile,
    token: String?
  ) async throws -> RemoteRepositoryPublishResult {
    try draft.validateRepositoryIdentity(profile: profile)
    let token = try requiredToken(token)
    let repository = try remoteRepository(from: profile)

    do {
      let result: RemoteRepositoryPublishResult
      switch profile.repositoryProvider {
      case .github:
        result = try await resumeGitHubReview(
          draft: draft,
          repository: repository,
          token: token
        )
      case .gitlab:
        result = try await resumeGitLabReview(
          draft: draft,
          repository: repository,
          token: token
        )
      }
      // Recovery must retain the same success contract and partial-write evidence as publishing.
      return try result.validatedForSuccess()
    } catch {
      throw normalizedReviewCreationError(error, provider: profile.repositoryProvider)
    }
  }

  func reviewCreationFailureDescription(
    _ error: Error,
    provider: RepositoryProvider
  ) -> String {
    normalizedReviewCreationError(error, provider: provider).localizedDescription
  }

  private func normalizedReviewCreationError(
    _ error: Error,
    provider: RepositoryProvider
  ) -> Error {
    guard case RemoteRepositoryPublishError.httpStatus(403, let body) = error else {
      return error
    }
    return RemoteRepositoryPublishError.reviewCreationPermissionDenied(
      provider: provider,
      body: body
    )
  }

  private func resumeGitHubReview(
    draft: RemoteRepositoryReviewRecoveryDraft,
    repository: RemoteRepository,
    token: String
  ) async throws -> RemoteRepositoryPublishResult {
    let branchSHA = try await githubBranchSHA(
      repository: repository,
      branch: draft.branchName,
      token: token
    )
    guard branchSHA == draft.recordedCommitSHA else {
      throw RemoteRepositoryPublishError.reviewRecoveryUnavailable(
        CoreL10n.text("远端分支已偏离已记录的提交，请重新核对后再继续创建评审。"))
    }
    let reviewURL: String?
    if let existing = try await githubExistingPullRequestURL(
      repository: repository,
      sourceBranch: draft.branchName,
      targetBranch: draft.targetBranch,
      token: token, includeClosed: true
    ) {
      reviewURL = existing
    } else {
      let pull: GitHubPullRequestResponse = try await send(
        githubRequest(
          repository: repository,
          method: "POST",
          path:
            "/repos/\(encodedPathComponent(repository.owner))/\(encodedPathComponent(repository.name))/pulls",
          token: token,
          body: GitHubCreatePullRequestBody(
            title: draft.title,
            body: draft.body,
            head: draft.branchName,
            base: draft.targetBranch
          )
        )
      )
      reviewURL = pull.htmlURL
    }
    return RemoteRepositoryPublishResult(
      provider: .github,
      repositoryName: repository.displayName,
      apiBaseURL: normalizedAPIBaseURLString(repository.apiBaseURL),
      mode: .reviewRequest,
      branchName: draft.branchName,
      targetBranch: draft.targetBranch,
      changedPaths: draft.changedPaths,
      commitSHA: branchSHA,
      reviewNumber: reviewURL.flatMap { reviewNumber(from: $0, provider: .github) },
      reviewURL: reviewURL,
      reviewTitle: draft.title
    )
  }

  private func resumeGitLabReview(
    draft: RemoteRepositoryReviewRecoveryDraft,
    repository: RemoteRepository,
    token: String
  ) async throws -> RemoteRepositoryPublishResult {
    let branchSHA = try await gitLabBranchSHA(
      repository: repository, branch: draft.branchName, token: token)
    guard branchSHA == draft.recordedCommitSHA else {
      throw RemoteRepositoryPublishError.reviewRecoveryUnavailable(
        CoreL10n.text("远端分支已偏离已记录的提交，请重新核对后再继续创建评审。"))
    }
    let reviewURL: String?
    if let existing = try await gitLabExistingMergeRequestURL(
      repository: repository,
      sourceBranch: draft.branchName,
      targetBranch: draft.targetBranch,
      token: token, includeClosed: true
    ) {
      reviewURL = existing
    } else {
      let mergeRequest: GitLabMergeRequestResponse = try await send(
        gitLabRequest(
          repository: repository,
          method: "POST",
          path: "/projects/\(encodedPathComponent(repository.projectPath))/merge_requests",
          token: token,
          body: GitLabCreateMergeRequestBody(
            sourceBranch: draft.branchName,
            targetBranch: draft.targetBranch,
            title: draft.title,
            description: draft.body,
            removeSourceBranch: false
          )
        )
      )
      reviewURL = mergeRequest.webURL
    }
    return RemoteRepositoryPublishResult(
      provider: .gitlab,
      repositoryName: repository.displayName,
      apiBaseURL: normalizedAPIBaseURLString(repository.apiBaseURL),
      mode: .reviewRequest,
      branchName: draft.branchName,
      targetBranch: draft.targetBranch,
      changedPaths: draft.changedPaths,
      commitSHA: branchSHA,
      reviewNumber: reviewURL.flatMap { reviewNumber(from: $0, provider: .gitlab) },
      reviewURL: reviewURL,
      reviewTitle: draft.title
    )
  }
}

public struct RemoteRepositoryReviewRecoveryDraft: Codable, Hashable, Sendable {
  public var recordID: UUID
  public var branchName: String
  public var targetBranch: String
  public var title: String
  public var body: String
  public var changedPaths: [String]
  public var recordedCommitSHA: String
  /// Frozen coordinates from the partial publish record. Legacy drafts decode
  /// without this evidence but cannot authorize recovery against a new target.
  public var repositoryIdentity: RemoteRepositoryRollbackIdentity?

  public init(
    recordID: UUID,
    branchName: String,
    targetBranch: String,
    title: String,
    body: String,
    changedPaths: [String],
    recordedCommitSHA: String,
    repositoryIdentity: RemoteRepositoryRollbackIdentity? = nil
  ) {
    self.recordID = recordID
    self.branchName = branchName
    self.targetBranch = targetBranch
    self.title = title
    self.body = body
    self.changedPaths = changedPaths
    self.recordedCommitSHA = recordedCommitSHA
    self.repositoryIdentity = repositoryIdentity
  }
}

extension RemoteRepositoryReviewRecoveryDraft {
  public static func make(record: ReleaseRecord) throws -> RemoteRepositoryReviewRecoveryDraft {
    guard record.kind == .remotePublishFailure,
      let branchName = record.branchName?.trimmedForPublishing.nilIfEmpty,
      let targetBranch = record.targetBranch?.trimmedForPublishing.nilIfEmpty,
      let commitSHA = record.commitSHA?.trimmedForPublishing.nilIfEmpty,
      branchName != targetBranch
    else {
      throw RemoteRepositoryPublishError.reviewRecoveryUnavailable(
        CoreL10n.text("记录中没有可恢复的 Review 分支、目标分支或 commit。")
      )
    }

    guard let provider = record.repositoryProvider,
      let baseURL = record.repositoryBaseURL?.trimmedForPublishing.nilIfEmpty,
      let owner = record.repoOwner?.trimmedForPublishing.nilIfEmpty,
      let name = record.repoName?.trimmedForPublishing.nilIfEmpty
    else {
      throw RemoteRepositoryPublishError.reviewRecoveryUnavailable(
        CoreL10n.text("发布记录缺少完整仓库身份，无法安全继续创建 PR/MR。"))
    }
    var recordedProfile = SiteProfile.defaultProfile
    recordedProfile.repositoryProvider = provider
    recordedProfile.repositoryBaseURL = baseURL
    recordedProfile.repoOwner = owner
    recordedProfile.repoName = name
    recordedProfile.branch = targetBranch
    let identity = try RemoteRepositoryRollbackIdentity(profile: recordedProfile)

    let title: String
    if let recordedTitle = record.reviewTitle?.trimmedForPublishing.nilIfEmpty {
      title = recordedTitle
    } else if !record.batchItems.isEmpty {
      title = "Publish \(record.batchItems.count) articles"
    } else {
      title = CoreL10n.format("发布：%@", record.draftTitle ?? record.title)
    }

    var bodyLines: [String] = [
      CoreL10n.text("## 恢复发布"),
      CoreL10n.format("- 站点：%@", record.siteName ?? CoreL10n.text("未命名站点")),
      CoreL10n.format("- 目标分支：%@", targetBranch),
      CoreL10n.format("- 发布分支：%@", branchName),
      CoreL10n.format("- Commit：%@", commitSHA),
      "",
      CoreL10n.text("该分支的文件和 commit 已在之前的发布中写入；本次仅继续创建或获取 PR/MR，不重新上传文件。"),
    ]

    if !record.batchItems.isEmpty {
      bodyLines.append(contentsOf: ["", CoreL10n.text("## 文章")])
      bodyLines.append(
        contentsOf: record.batchItems.map { "- \($0.draftTitle): `\($0.markdownPath)`" })
    }
    if !record.changedPaths.isEmpty {
      bodyLines.append(contentsOf: ["", CoreL10n.text("## 文件")])
      bodyLines.append(contentsOf: record.changedPaths.map { "- `\($0)`" })
    }

    return RemoteRepositoryReviewRecoveryDraft(
      recordID: record.id,
      branchName: branchName,
      targetBranch: targetBranch,
      title: title,
      body: bodyLines.joined(separator: "\n"),
      changedPaths: record.changedPaths,
      recordedCommitSHA: commitSHA,
      repositoryIdentity: identity
    )
  }

  public func validateRepositoryIdentity(profile: SiteProfile) throws {
    guard let recorded = repositoryIdentity,
      !recorded.baseURL.trimmedForPublishing.isEmpty,
      !recorded.owner.trimmedForPublishing.isEmpty,
      !recorded.repository.trimmedForPublishing.isEmpty,
      !recorded.branch.trimmedForPublishing.isEmpty
    else {
      throw RemoteRepositoryPublishError.reviewRecoveryUnavailable(
        CoreL10n.text("发布记录缺少完整仓库身份，无法安全继续创建 PR/MR。"))
    }
    let current = try RemoteRepositoryRollbackIdentity(profile: profile)
    let coordinatesMatch: Bool
    switch recorded.provider {
    case .github:
      coordinatesMatch =
        recorded.owner.caseInsensitiveCompare(current.owner) == .orderedSame
        && recorded.repository.caseInsensitiveCompare(current.repository) == .orderedSame
    case .gitlab:
      coordinatesMatch =
        recorded.owner == current.owner && recorded.repository == current.repository
    }
    guard recorded.provider == current.provider,
      recorded.baseURL == current.baseURL,
      coordinatesMatch,
      recorded.branch == current.branch,
      targetBranch.trimmedForPublishing == recorded.branch
    else {
      throw RemoteRepositoryPublishError.reviewRecoveryUnavailable(
        CoreL10n.text("站点的仓库、API 端点或目标分支与发布记录不一致，无法继续创建 PR/MR。"))
    }
  }
}
