import Foundation

struct CloudflareGitHubCheck: Decodable, Sendable {
  struct App: Decodable, Sendable {
    let id: Int
    let slug: String
  }
  let id: Int
  let name: String
  let status: String
  let conclusion: String?
  let headSHA: String
  let detailsURL: String
  let externalID: String?
  let app: App
  enum CodingKeys: String, CodingKey {
    case id, name, status, conclusion, app
    case headSHA = "head_sha"
    case detailsURL = "details_url"
    case externalID = "external_id"
  }

  func matches(profile: SiteProfile, commit: String) -> Bool {
    guard app.id == 85455, app.slug == "cloudflare-workers-and-pages", name == "Cloudflare Pages",
      headSHA == commit, let account = profile.deploymentAccountID,
      let project = profile.deploymentProjectID, let deployment = externalID,
      !deployment.isEmpty, !deployment.contains("/"),
      let components = URLComponents(string: detailsURL), components.scheme == "https",
      components.host == "dash.cloudflare.com", components.user == nil, components.password == nil,
      components.port == nil, components.path == "/",
      components.queryItems?.filter({ $0.name == "to" }).count == 1
    else { return false }
    return components.queryItems?.first(where: { $0.name == "to" })?.value
      == "/\(account)/pages/view/\(project)/\(deployment)"
  }
}

extension DeploymentStatusService {
  /// The official GitHub App check identifies a successful project build.
  /// Online acceptance still additionally requires the configured public article's exact source version.
  /// Only the caller's repository credential store is read; without one the check is skipped.
  func cloudflareGitHubCheckSignal(
    profile: SiteProfile, record: ReleaseRecord?, repositoryTokenStore: KeychainTokenStore?
  ) async -> DeploymentStatusSignal? {
    guard let tokens = repositoryTokenStore, profile.repositoryProvider == .github,
      URLComponents(string: profile.repositoryBaseURL)?.host == "api.github.com",
      let record, !record.articleVerificationTargets.isEmpty,
      let commit = record.commitSHA, commit.count == 40
    else { return nil }
    do {
      guard let token = try tokens.repositoryToken(for: profile) else { return nil }
      let remote = RemoteRepositoryPublishService(transport: transport)
      let repository = try remote.remoteRepository(from: profile)
      let evidence = try await RepositoryRemotePublicationEvidenceService().verifyAvailableRemote(
        profile: profile, tokenStore: tokens, remoteService: remote)
      guard evidence.remoteSHA == commit, evidence.branch == record.deploymentBranchName else {
        return nil
      }
      struct Response: Decodable {
        let checkRuns: [CloudflareGitHubCheck]
        enum CodingKeys: String, CodingKey { case checkRuns = "check_runs" }
      }
      let response: Response = try await remote.send(
        remote.githubRequest(
          repository: repository, method: "GET",
          path:
            "/repos/\(remote.encodedPathComponent(repository.owner))/\(remote.encodedPathComponent(repository.name))/commits/\(commit)/check-runs",
          token: token, queryItems: [URLQueryItem(name: "per_page", value: "100")]))
      guard
        let check = response.checkRuns.filter({ $0.matches(profile: profile, commit: commit) })
          .max(by: { $0.id < $1.id }),
        check.status == "completed", check.conclusion == "success"
      else { return nil }
      return DeploymentStatusSignal(
        level: .success, title: "Cloudflare Pages · GitHub Checks",
        message: [
          CoreL10n.format("状态：%@", check.conclusion ?? ""),
          CoreL10n.format("分支：%@", evidence.branch), CoreL10n.format("提交：%@", commit),
        ].joined(separator: " · "),
        urlText: check.detailsURL, observedBranch: evidence.branch, observedCommitSHA: commit,
        attributionVerified: true)
    } catch { return nil }
  }
}
