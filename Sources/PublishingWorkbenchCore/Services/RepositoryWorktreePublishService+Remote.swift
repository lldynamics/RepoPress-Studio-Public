import Foundation
import PublishingGitCore

extension RepositoryWorktreePublishService {
  func validatedOrigin(
    _ rawOrigin: String,
    profile: SiteProfile,
    root: URL
  ) throws -> String {
    do {
      return try GitOriginAuthorizationPolicy.validateOrigin(
        rawOrigins: rawOrigin.split(whereSeparator: \.isNewline).map(String.init),
        provider: profile.repositoryProvider,
        repositoryBaseURL: profile.repositoryBaseURL,
        repoOwner: profile.repoOwner,
        repoName: profile.repoName,
        root: root
      )
    } catch GitOriginAuthorizationPolicy.ValidationError.mismatch(let detail) {
      throw RepositoryWorktreePublishError.originMismatch(detail)
    }
  }

  func validatedPushOrigin(profile: SiteProfile, root: URL) throws -> String {
    let raw = try output(
      ["remote", "get-url", "--push", "--all", "origin"],
      root: root
    )
    let urls = raw.split(whereSeparator: \.isNewline)
      .map { String($0).trimmedForPublishing }
      .filter { !$0.isEmpty }
    guard urls.count == 1 else {
      throw RepositoryWorktreePublishError.originMismatch(
        CoreL10n.text("origin 必须只有一个经过审阅的推送地址。")
      )
    }
    return try validatedOrigin(urls[0], profile: profile, root: root)
  }

  func requiredRemoteSHA(branch: String, root: URL) throws -> String {
    let text = try output(
      ["ls-remote", "--heads", "origin", "refs/heads/\(branch)"],
      root: root
    )
    guard let sha = RepositoryRemotePublicationEvidenceService.exactBranchSHA(text, branch: branch)
    else {
      throw RepositoryWorktreePublishError.remoteBranchMissing(branch)
    }
    return sha
  }
}
