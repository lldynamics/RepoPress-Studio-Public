import Foundation
import PublishingGitCore

extension RepositoryWorktreePublishService {
  func validatedOrigin(
    _ rawOrigin: String,
    profile: SiteProfile,
    root: URL
  ) throws -> String {
    if let remote = GitRemoteParser.parseRepositoryRemote(rawOrigin) {
      guard remote.provider == profile.repositoryProvider,
        normalizedRepositoryBaseURL(remote.repositoryBaseURL)
          == normalizedRepositoryBaseURL(profile.repositoryBaseURL),
        remote.owner.caseInsensitiveCompare(profile.repoOwner.trimmedForPublishing) == .orderedSame,
        remote.name.caseInsensitiveCompare(profile.repoName.trimmedForPublishing) == .orderedSame
      else {
        throw RepositoryWorktreePublishError.originMismatch(remote.displayName)
      }
      return remote.remoteURL
    }

    guard let localURL = localRemoteURL(rawOrigin, root: root) else {
      throw RepositoryWorktreePublishError.originMismatch(
        GitCommandRunner.redactedDiagnosticText(rawOrigin)
      )
    }
    let repositoryName = localURL.deletingPathExtension().lastPathComponent
    let expectedName = profile.repoName.trimmedForPublishing
    let expectedOwner =
      profile.repoOwner.trimmedForPublishing
      .split(separator: "/").last.map(String.init) ?? ""
    guard !expectedName.isEmpty,
      repositoryName.caseInsensitiveCompare(expectedName) == .orderedSame,
      expectedOwner.isEmpty
        || localURL.deletingLastPathComponent().lastPathComponent
          .caseInsensitiveCompare(expectedOwner) == .orderedSame
    else {
      throw RepositoryWorktreePublishError.originMismatch(localURL.path)
    }
    return localURL.path
  }

  func validatedPushOrigin(profile: SiteProfile, root: URL) throws -> String {
    let raw = try output(
      ["remote", "get-url", "--push", "--all", "origin"],
      root: root
    )
    let values = raw.split(whereSeparator: { $0.isNewline }).map(String.init)
    guard values.count == 1, let value = values.first else {
      throw RepositoryWorktreePublishError.originMismatch(
        "origin 必须只有一个经过审阅的推送地址。"
      )
    }
    return try validatedOrigin(value, profile: profile, root: root)
  }

  private func normalizedRepositoryBaseURL(_ value: String) -> String {
    value.trimmedForPublishing.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      .lowercased()
  }

  func requiredRemoteSHA(branch: String, root: URL) throws -> String {
    let text = try output(
      ["ls-remote", "--heads", "origin", "refs/heads/\(branch)"],
      root: root
    )
    guard let sha = text.split(whereSeparator: { $0.isWhitespace }).first.map(String.init),
      !sha.isEmpty
    else {
      throw RepositoryWorktreePublishError.remoteBranchMissing(branch)
    }
    return sha
  }
}
