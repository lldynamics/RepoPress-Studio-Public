import Foundation
import PublishingCoreSupport
import PublishingGitCore

/// Private execution state, never persisted or used as a diagnostic. In
/// particular executionURL may retain the SSH username required by Git.
struct LocalRepositoryUpstreamIdentity: Equatable, Sendable {
  let rootPath: String
  let localBranch: String
  let remoteName: String
  let executionURL: String
  let sourceReference: String
  let trackingReference: String

  var upstreamName: String { String(trackingReference.dropFirst("refs/remotes/".count)) }
}

struct LocalRepositoryUpstreamSnapshot: Equatable, Sendable {
  let identity: LocalRepositoryUpstreamIdentity
  let commitSHA: String
  let headSHA: String
}

struct LocalRepositoryUpstreamPreparation: Sendable {
  let fetch: RepositoryFetchResult
  let snapshot: LocalRepositoryUpstreamSnapshot?
}

private enum LocalRepositoryUpstreamError: Error {
  case unauthorized
  case changed
  case gitFailed
}

extension LocalRepositoryService {
  /// Fetch and import share the same profile authorization. Fetching an explicit
  /// URL/refspec avoids resolving a mutable remote name again at network use.
  func prepareAuthorizedUpstream(profile: SiteProfile, fetch: Bool)
    -> LocalRepositoryUpstreamPreparation
  {
    let unavailable = LocalRepositoryUpstreamPreparation(
      fetch: RepositoryFetchResult(
        status: .failed, remoteName: nil, upstreamName: nil,
        message: CoreL10n.text("远端来源未通过站点校验或已变化，已停止读取。")), snapshot: nil)
    return profile.withLocalRepositoryRootAccess { root in
      do {
        guard let identity = try authorizedUpstreamIdentity(profile: profile, root: root) else {
          return LocalRepositoryUpstreamPreparation(
            fetch: RepositoryFetchResult(
              status: .skipped, remoteName: nil, upstreamName: nil,
              message: CoreL10n.text("当前分支未设置 upstream，跳过远端 fetch。")), snapshot: nil)
        }
        if fetch {
          guard try authorizedUpstreamIdentity(profile: profile, root: root) == identity else {
            throw LocalRepositoryUpstreamError.changed
          }
          let result = runGitCommand(
            [
              "fetch", "--prune", "--no-tags", "--no-write-fetch-head", "--recurse-submodules=no",
              "--", identity.executionURL,
              "+\(identity.sourceReference):\(identity.trackingReference)",
            ], rootURL: root)
          guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
            // Git's diagnostics may contain credentials. The runner redacts
            // them, but this boundary only needs a stable, non-sensitive error.
            return LocalRepositoryUpstreamPreparation(
              fetch: RepositoryFetchResult(
                status: .failed, remoteName: identity.remoteName,
                upstreamName: identity.upstreamName,
                message: CoreL10n.format("fetch %@ 失败，已保留上次检查结果。", identity.remoteName)),
              snapshot: nil)
          }
        }
        let snapshot = LocalRepositoryUpstreamSnapshot(
          identity: identity,
          commitSHA: try upstreamCommit(identity.trackingReference, root: root),
          headSHA: try upstreamCommit("HEAD", root: root))
        guard validateAuthorizedUpstream(snapshot, profile: profile, root: root) else {
          throw LocalRepositoryUpstreamError.changed
        }
        return LocalRepositoryUpstreamPreparation(
          fetch: RepositoryFetchResult(
            status: fetch ? .succeeded : .skipped,
            remoteName: identity.remoteName, upstreamName: identity.upstreamName,
            message: fetch
              ? CoreL10n.format(
                "已 fetch %@，upstream %@ 已刷新。", identity.remoteName, identity.upstreamName)
              : CoreL10n.format("已校验 upstream %@，未执行 fetch。", identity.upstreamName)),
          snapshot: snapshot)
      } catch {
        return unavailable
      }
    }
      ?? LocalRepositoryUpstreamPreparation(
        fetch: RepositoryFetchResult(
          status: .skipped, remoteName: nil, upstreamName: nil,
          message: CoreL10n.text("未选择本地仓库，跳过远端 fetch。")), snapshot: nil)
  }

  func validateAuthorizedUpstream(
    _ snapshot: LocalRepositoryUpstreamSnapshot, profile: SiteProfile
  ) -> Bool {
    profile.withLocalRepositoryRootAccess { root in
      validateAuthorizedUpstream(snapshot, profile: profile, root: root)
    } ?? false
  }

  private func validateAuthorizedUpstream(
    _ snapshot: LocalRepositoryUpstreamSnapshot, profile: SiteProfile, root: URL
  ) -> Bool {
    do {
      return try authorizedUpstreamIdentity(profile: profile, root: root) == snapshot.identity
        && upstreamCommit(snapshot.identity.trackingReference, root: root) == snapshot.commitSHA
        && upstreamCommit("HEAD", root: root) == snapshot.headSHA
    } catch { return false }
  }

  /// Only resolved object IDs reach the diff/content readers. A moving tracking
  /// ref cannot mix files or version evidence from different commits.
  func authorizedRemoteChangedFiles(
    profile: SiteProfile, upstream: LocalRepositoryUpstreamSnapshot
  ) -> [RepositoryChangedFile]? {
    profile.withLocalRepositoryRootAccess { root in
      guard validateAuthorizedUpstream(upstream, profile: profile, root: root),
        let output = try? upstreamOutput(
          [
            "diff", "--no-ext-diff", "--no-textconv", "-M", "-C", "--name-status", "-z",
            "--end-of-options", "\(upstream.headSHA)...\(upstream.commitSHA)", "--",
          ], root: root),
        validateAuthorizedUpstream(upstream, profile: profile, root: root)
      else { return nil }
      return GitRepositoryOutputParser().parseNameStatus(output)
    } ?? nil
  }

  func authorizedRemoteFileSnapshots(
    profile: SiteProfile, repositoryPaths: [String], upstream: LocalRepositoryUpstreamSnapshot,
    cancellationCheck: @escaping @Sendable () -> Bool
  ) -> [RepositoryFileSnapshot] {
    profile.withLocalRepositoryRootAccess { root in
      guard validateAuthorizedUpstream(upstream, profile: profile, root: root) else { return [] }
      let snapshots = remoteFileSnapshots(
        rootURL: root, repositoryPaths: repositoryPaths,
        repositoryProvider: profile.repositoryProvider, cancellationCheck: cancellationCheck,
        upstreamName: upstream.identity.upstreamName, commitSHA: upstream.commitSHA)
      guard !cancellationCheck(), validateAuthorizedUpstream(upstream, profile: profile, root: root)
      else { return [] }
      return snapshots
    } ?? []
  }

  private func authorizedUpstreamIdentity(
    profile: SiteProfile, root: URL
  ) throws -> LocalRepositoryUpstreamIdentity? {
    let branchResult = runGitCommand(["symbolic-ref", "--quiet", "--short", "HEAD"], rootURL: root)
    guard !branchResult.didTimeOut, !branchResult.wasOutputTruncated else {
      throw LocalRepositoryUpstreamError.gitFailed
    }
    // A detached HEAD or a directory without Git metadata has no upstream;
    // local site scanning remains available in both cases.
    if branchResult.terminationStatus == 1 || branchResult.terminationStatus == 128 { return nil }
    guard branchResult.terminationStatus == 0 else { throw LocalRepositoryUpstreamError.gitFailed }
    let branch = branchResult.standardOutput.trimmedForPublishing
    guard !branch.isEmpty else { throw LocalRepositoryUpstreamError.unauthorized }
    let remoteValues = try upstreamConfigValues("branch.\(branch).remote", root: root)
    let mergeValues = try upstreamConfigValues("branch.\(branch).merge", root: root)
    if remoteValues.isEmpty && mergeValues.isEmpty { return nil }
    guard remoteValues.count == 1, mergeValues.count == 1,
      let remote = remoteValues.first, let merge = mergeValues.first,
      !profile.branch.trimmedForPublishing.isEmpty,
      merge == "refs/heads/\(profile.branch.trimmedForPublishing)",
      GitRemoteParser.remoteName(fromUpstreamName: "\(remote)/main") == remote,
      RepositoryRemoteDiffCommandPolicy().plan(
        for: RepositoryRemoteDiffCommandInput(
          upstreamName: "\(remote)/\(profile.branch.trimmedForPublishing)")) != nil
    else { throw LocalRepositoryUpstreamError.unauthorized }
    let tracking = try upstreamOutput(
      ["for-each-ref", "--format=%(upstream)", "refs/heads/\(branch)"], root: root
    )
    .trimmedForPublishing
    guard
      let plan = RepositoryRemoteDiffCommandPolicy().plan(
        for: RepositoryRemoteDiffCommandInput(upstreamName: tracking))
    else { throw LocalRepositoryUpstreamError.unauthorized }
    let urls = try upstreamOutput(["remote", "get-url", "--all", remote], root: root)
      .split(whereSeparator: { $0.isNewline }).map(String.init)
    guard urls.count == 1, let rawURL = urls.first else {
      throw LocalRepositoryUpstreamError.unauthorized
    }
    let executionURL = try authorizedUpstreamURL(rawURL, profile: profile, root: root)
    return LocalRepositoryUpstreamIdentity(
      rootPath: root.standardizedFileURL.resolvingSymlinksInPath().path,
      localBranch: branch, remoteName: remote, executionURL: executionURL,
      sourceReference: merge, trackingReference: plan.fullRef)
  }

  private func authorizedUpstreamURL(_ value: String, profile: SiteProfile, root: URL) throws
    -> String
  {
    let expectedBase = profile.repositoryBaseURL.trimmedForPublishing
    if let local = localUpstreamURL(value, root: root) {
      // Local transport is an explicit profile choice and binds the complete
      // destination. Repository basename matching alone is not authorization.
      guard let expected = URL(string: expectedBase), expected.isFileURL,
        expected.host == nil || expected.host == "" || expected.host == "localhost",
        let components = URLComponents(url: expected, resolvingAgainstBaseURL: false),
        components.user == nil, components.password == nil,
        components.query == nil, components.fragment == nil,
        expected.standardizedFileURL.resolvingSymlinksInPath().path == local.path
      else { throw LocalRepositoryUpstreamError.unauthorized }
      return local.path
    }
    guard let remote = GitRemoteParser.parseRepositoryRemote(value),
      remote.provider == profile.repositoryProvider,
      let actualBase = normalizedUpstreamBase(remote.repositoryBaseURL, provider: remote.provider),
      let authorizedBase = normalizedUpstreamBase(
        expectedBase, provider: profile.repositoryProvider),
      actualBase == authorizedBase,
      remote.owner.caseInsensitiveCompare(profile.repoOwner.trimmedForPublishing) == .orderedSame,
      remote.name.caseInsensitiveCompare(profile.repoName.trimmedForPublishing) == .orderedSame,
      let expected = URLComponents(string: expectedBase), expected.scheme?.lowercased() == "https",
      expected.user == nil, expected.password == nil, expected.query == nil,
      expected.fragment == nil
    else { throw LocalRepositoryUpstreamError.unauthorized }
    if value.contains("://") {
      guard let scheme = URLComponents(string: value)?.scheme?.lowercased(),
        scheme == "https" || scheme == "ssh"
      else { throw LocalRepositoryUpstreamError.unauthorized }
    }
    return value
  }

  private func localUpstreamURL(_ value: String, root: URL) -> URL? {
    if value.lowercased().hasPrefix("file://") {
      guard let url = URL(string: value), url.isFileURL,
        url.host == nil || url.host == "" || url.host == "localhost",
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        components.user == nil, components.password == nil,
        components.query == nil, components.fragment == nil
      else { return nil }
      return url.standardizedFileURL.resolvingSymlinksInPath()
    }
    guard value.hasPrefix("/") || value.hasPrefix("./") || value.hasPrefix("../") else {
      return nil
    }
    return URL(fileURLWithPath: value, relativeTo: root).standardizedFileURL
      .resolvingSymlinksInPath()
  }

  private func normalizedUpstreamBase(_ value: String, provider: RepositoryProvider) -> String? {
    guard var url = URLComponents(string: value.trimmedForPublishing),
      let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
    else { return nil }
    url.scheme = url.scheme?.lowercased()
    url.host = host.lowercased()
    if url.scheme == "https", url.port == 443 { url.port = nil }
    let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let apiPath = provider == .github ? "api/v3" : "api/v4"
    // The provider clients accept their explicit API suffix as well as a host
    // base. Other deployment paths are not represented by GitRemoteParser.
    guard path.isEmpty || path.lowercased() == apiPath else { return nil }
    url.path = ""
    return url.string?.lowercased()
  }

  private func upstreamConfigValues(_ key: String, root: URL) throws -> [String] {
    let result = runGitCommand(["config", "--get-all", key], rootURL: root)
    guard !result.didTimeOut, !result.wasOutputTruncated,
      result.terminationStatus == 0 || result.terminationStatus == 1
    else {
      throw LocalRepositoryUpstreamError.gitFailed
    }
    return result.standardOutput.split(whereSeparator: { $0.isNewline }).map(String.init)
  }

  private func upstreamOutput(_ arguments: [String], root: URL) throws -> String {
    let result = runGitCommand(arguments, rootURL: root)
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      throw LocalRepositoryUpstreamError.gitFailed
    }
    return result.standardOutput
  }

  private func upstreamCommit(_ reference: String, root: URL) throws -> String {
    let sha = try upstreamOutput(
      [
        "rev-parse", "--verify", "--end-of-options",
        "\(reference)^{commit}",
      ], root: root
    ).trimmedForPublishing
    guard [40, 64].contains(sha.utf8.count),
      sha.utf8.allSatisfy({
        (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
      })
    else { throw LocalRepositoryUpstreamError.gitFailed }
    return sha
  }
}
