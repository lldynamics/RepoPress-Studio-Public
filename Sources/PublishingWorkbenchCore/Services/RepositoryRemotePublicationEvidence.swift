import Foundation
import PublishingCoreSupport
import PublishingGitCore

/// Read-only evidence that a configured remote branch was queried and that
/// selected local commit objects are ancestors of the exact remote tip.
public struct RepositoryRemotePublicationEvidence: Hashable, Sendable {
  public let profile: SiteProfile
  public let root: URL
  public let branch: String
  /// The worktree's current commit, retained for comparison and diagnostics.
  public let headSHA: String
  /// The branch tip returned by a fresh `git ls-remote` query.
  public let remoteSHA: String
  public let reachableCommitSHAs: Set<String>

  public init(
    profile: SiteProfile,
    root: URL,
    branch: String,
    headSHA: String,
    remoteSHA: String,
    reachableCommitSHAs: Set<String>
  ) {
    self.profile = profile
    self.root = root
    self.branch = branch
    self.headSHA = headSHA
    self.remoteSHA = remoteSHA
    self.reachableCommitSHAs = reachableCommitSHAs
  }
}

public struct RepositoryRemoteArticleBlobEvidence: Hashable, Sendable {
  public let path: String
  public let blobOID: String
  public let utf8: String

  public init(path: String, blobOID: String, utf8: String) {
    self.path = path
    self.blobOID = blobOID
    self.utf8 = utf8
  }
}

public enum RepositoryRemotePublicationEvidenceError: LocalizedError, Equatable, Sendable {
  case missingRepositoryRoot
  case invalidRepository(String)
  case detachedHead
  case branchMismatch(expected: String, actual: String)
  case originMismatch(String)
  case remoteBranchMissing(String)
  case invalidSHA(String)
  case missingObject(String)
  case gitFailed(command: String, output: String)
  case unsupportedPath(String)
  case invalidUTF8(String)

  public var errorDescription: String? {
    switch self {
    case .missingRepositoryRoot: return CoreL10n.text("未选择本地仓库。")
    case .invalidRepository(let value): return CoreL10n.format("Git 仓库状态无效：%@", value)
    case .detachedHead: return CoreL10n.text("当前处于 detached HEAD。")
    case .branchMismatch(let expected, let actual):
      return CoreL10n.format("当前分支 %@ 与目标分支 %@ 不一致。", actual, expected)
    case .originMismatch(let value): return CoreL10n.format("origin 与当前站点仓库不匹配：%@", value)
    case .remoteBranchMissing(let branch): return CoreL10n.format("远端分支 origin/%@ 不存在。", branch)
    case .invalidSHA(let value): return CoreL10n.format("不是有效的完整提交 SHA：%@", value)
    case .missingObject(let value): return CoreL10n.format("本地缺少提交对象：%@", value)
    case .gitFailed(let command, let output):
      return CoreL10n.format("Git 命令失败：%@\n%@", command, output)
    case .unsupportedPath(let value): return CoreL10n.format("不支持的仓库路径：%@", value)
    case .invalidUTF8(let value): return CoreL10n.format("仓库 blob 不是有效 UTF-8：%@", value)
    }
  }
}

/// Performs only read-only Git commands. In particular, this service never
/// fetches, writes refs or the index, invokes hooks, or pushes.
public struct RepositoryRemotePublicationEvidenceService: Sendable {
  private let git: GitCommandRunner
  private let permitsLocalFixtureOrigin: Bool

  public init(gitCommandRunner: GitCommandRunner = GitCommandRunner(timeout: 15)) {
    git = gitCommandRunner
    permitsLocalFixtureOrigin = false
  }

  internal init(localFixtureRunner: GitCommandRunner) {
    git = localFixtureRunner
    permitsLocalFixtureOrigin = true
  }

  func verifyAvailableRemote(
    profile: SiteProfile, suppliedCommitSHAs: [String] = [],
    tokenStore: KeychainTokenStore = KeychainTokenStore(
      service: KeychainCredentialServices.repository, accountPrefix: "repository-provider"),
    remoteService: RemoteRepositoryPublishService = RemoteRepositoryPublishService()
  ) async throws -> RepositoryRemotePublicationEvidence {
    do {
      return try verify(profile: profile, suppliedCommitSHAs: suppliedCommitSHAs)
    } catch {
      guard case RepositoryRemotePublicationEvidenceError.gitFailed(let command, _) = error,
        command.contains("'ls-remote'")
      else { throw error }
      guard let token = try tokenStore.repositoryToken(for: profile), !token.isEmpty else {
        throw error
      }
      let repository = try remoteService.remoteRepository(from: profile)
      let sha: String
      switch profile.repositoryProvider {
      case .github:
        sha = try await remoteService.githubBranchSHA(
          repository: repository, branch: profile.branch, token: token)
      case .gitlab:
        sha = try await remoteService.gitLabBranchSHA(
          repository: repository, branch: profile.branch, token: token)
      }
      return try verify(
        profile: profile, suppliedCommitSHAs: suppliedCommitSHAs, observedRemoteSHA: sha)
    }
  }

  public func verify(
    profile: SiteProfile,
    suppliedCommitSHAs: [String] = []
  ) throws -> RepositoryRemotePublicationEvidence {
    try verify(profile: profile, suppliedCommitSHAs: suppliedCommitSHAs, observedRemoteSHA: nil)
  }

  private func verify(
    profile: SiteProfile, suppliedCommitSHAs: [String], observedRemoteSHA: String?
  ) throws -> RepositoryRemotePublicationEvidence {
    guard let configuredRoot = profile.localRepositoryRootURL else {
      throw RepositoryRemotePublicationEvidenceError.missingRepositoryRoot
    }
    let root = configuredRoot.standardizedFileURL
    let topLevel = try output(["rev-parse", "--show-toplevel"], root: root)
    guard URL(fileURLWithPath: topLevel, isDirectory: true).standardizedFileURL.path == root.path
    else { throw RepositoryRemotePublicationEvidenceError.invalidRepository("配置目录不是 Git 工作树根目录。") }

    let branchResult = git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], rootURL: root)
    guard !branchResult.didTimeOut, !branchResult.wasOutputTruncated else {
      throw gitError(branchResult, arguments: ["symbolic-ref", "--quiet", "--short", "HEAD"])
    }
    guard branchResult.terminationStatus == 0 else {
      throw RepositoryRemotePublicationEvidenceError.detachedHead
    }
    let branch = branchResult.standardOutput.trimmedForPublishing
    let expectedBranch = profile.branch.trimmedForPublishing
    guard !expectedBranch.isEmpty, branch == expectedBranch else {
      throw RepositoryRemotePublicationEvidenceError.branchMismatch(
        expected: expectedBranch, actual: branch)
    }

    let rawOrigin = try output(["remote", "get-url", "origin"], root: root)
    guard permitsLocalFixtureOrigin || GitRemoteParser.parseRepositoryRemote(rawOrigin) != nil
    else {
      throw RepositoryRemotePublicationEvidenceError.originMismatch("origin 不是托管平台仓库地址。")
    }
    do {
      _ = try RepositoryWorktreePushRetryService(gitCommandRunner: git)
        .validatedOrigin(rawOrigin, profile: profile, root: root)
    } catch {
      throw RepositoryRemotePublicationEvidenceError.originMismatch(error.localizedDescription)
    }

    let headSHA = try output(["rev-parse", "--verify", "HEAD"], root: root)
    try validateSHA(headSHA)
    let remoteSHA = try observedRemoteSHA ?? requiredRemoteSHA(branch: branch, root: root)
    try validateSHA(remoteSHA)
    try requireCommitObject(headSHA, root: root)
    try requireCommitObject(remoteSHA, root: root)

    var reachable = Set<String>()
    for supplied in suppliedCommitSHAs {
      let sha = supplied.trimmedForPublishing
      try validateSHA(sha)
      try requireCommitObject(sha, root: root)
      if try isAncestor(sha, of: remoteSHA, root: root) { reachable.insert(sha) }
    }
    return RepositoryRemotePublicationEvidence(
      profile: profile, root: root, branch: branch, headSHA: headSHA,
      remoteSHA: remoteSHA, reachableCommitSHAs: reachable)
  }

  /// Only queried objects already available locally are considered. A
  /// missing tip must not trigger a fetch during receipt reconciliation.
  func verifiesAncestor(_ sha: String, of remoteSHA: String, root: URL) throws -> Bool {
    try validateSHA(sha)
    try validateSHA(remoteSHA)
    try requireCommitObject(sha, root: root)
    try requireCommitObject(remoteSHA, root: root)
    return try isAncestor(sha, of: remoteSHA, root: root)
  }

  private func isAncestor(_ sha: String, of remoteSHA: String, root: URL) throws -> Bool {
    let arguments = ["merge-base", "--is-ancestor", sha, remoteSHA]
    let result = git.run(arguments, rootURL: root)
    guard !result.didTimeOut, !result.wasOutputTruncated, [0, 1].contains(result.terminationStatus)
    else { throw gitError(result, arguments: arguments) }
    return result.terminationStatus == 0
  }

  public func readUTF8Blob(
    path: String,
    from evidence: RepositoryRemotePublicationEvidence
  ) throws -> RepositoryRemoteArticleBlobEvidence {
    try validateRelativePath(path)
    let revision = "\(evidence.remoteSHA):\(path)"
    let oid = try output(["rev-parse", "--verify", revision], root: evidence.root)
    try validateSHA(oid)
    let treeArguments = ["ls-tree", "-z", evidence.remoteSHA, "--", path]
    let treeResult = git.run(treeArguments, rootURL: evidence.root)
    guard treeResult.terminationStatus == 0, !treeResult.didTimeOut,
      !treeResult.wasOutputTruncated
    else { throw gitError(treeResult, arguments: treeArguments) }
    let treeEntries = treeResult.standardOutput.split(
      separator: "\0", omittingEmptySubsequences: true)
    guard treeEntries.count == 1,
      let tab = treeEntries[0].firstIndex(of: "\t")
    else { throw RepositoryRemotePublicationEvidenceError.invalidRepository("无法确认 \(path) 的远端树项。") }
    let metadata = String(treeEntries[0][..<tab]).split(separator: " ")
    let treePath = String(treeEntries[0][treeEntries[0].index(after: tab)...])
    guard metadata.count == 3, treePath == path, metadata[1] == "blob",
      metadata[0] != "120000"
    else {
      throw RepositoryRemotePublicationEvidenceError.invalidRepository("\(path) 不是可读取的普通 blob。")
    }
    guard String(metadata[2]) == oid else {
      throw RepositoryRemotePublicationEvidenceError.invalidRepository("\(path) 的 blob OID 不一致。")
    }
    let result = git.run(
      ["cat-file", "blob", oid], rootURL: evidence.root, preserveStandardOutputWhitespace: true)
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      throw gitError(result, arguments: ["cat-file", "blob", oid])
    }
    guard !result.standardOutput.contains("\u{FFFD}"),
      let data = result.standardOutput.data(using: .utf8),
      String(data: data, encoding: .utf8) != nil
    else { throw RepositoryRemotePublicationEvidenceError.invalidUTF8(path) }
    return RepositoryRemoteArticleBlobEvidence(
      path: path, blobOID: oid, utf8: result.standardOutput)
  }

  private func requiredRemoteSHA(branch: String, root: URL) throws -> String {
    let arguments = ["ls-remote", "--heads", "origin", "refs/heads/\(branch)"]
    let result = git.run(arguments, rootURL: root)
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      throw gitError(result, arguments: arguments)
    }
    guard let sha = Self.exactBranchSHA(result.standardOutput, branch: branch) else {
      throw RepositoryRemotePublicationEvidenceError.remoteBranchMissing(branch)
    }
    return sha
  }

  static func exactBranchSHA(_ output: String, branch: String) -> String? {
    let rows = output.split(whereSeparator: \.isNewline)
    guard rows.count == 1 else { return nil }
    let fields = rows[0].split(whereSeparator: { $0 == " " || $0 == "\t" })
    guard fields.count == 2, fields[1] == "refs/heads/\(branch)",
      [40, 64].contains(fields[0].utf8.count),
      fields[0].allSatisfy({ $0.isASCII && $0.isHexDigit })
    else { return nil }
    return String(fields[0])
  }

  private func output(_ arguments: [String], root: URL) throws -> String {
    let result = git.run(arguments, rootURL: root)
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      if arguments.first == "ls-remote", result.terminationStatus == 0 {
        throw RepositoryRemotePublicationEvidenceError.remoteBranchMissing(arguments.last ?? "")
      }
      throw gitError(result, arguments: arguments)
    }
    return result.standardOutput.trimmedForPublishing
  }

  private func requireCommitObject(_ sha: String, root: URL) throws {
    let arguments = ["cat-file", "-t", sha]
    let result = git.run(arguments, rootURL: root)
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      if [1, 128].contains(result.terminationStatus), !result.didTimeOut, !result.wasOutputTruncated
      {
        throw RepositoryRemotePublicationEvidenceError.missingObject(sha)
      }
      throw gitError(result, arguments: arguments)
    }
    guard result.standardOutput.trimmedForPublishing == "commit" else {
      throw RepositoryRemotePublicationEvidenceError.invalidSHA(sha)
    }
  }

  private func validateSHA(_ value: String) throws {
    let lower = value.lowercased()
    guard lower.count == 40 || lower.count == 64,
      lower.unicodeScalars.allSatisfy({
        (48...57).contains($0.value) || (97...102).contains($0.value)
      })
    else {
      throw RepositoryRemotePublicationEvidenceError.invalidSHA(value)
    }
  }

  private func validateRelativePath(_ path: String) throws {
    guard !path.isEmpty, path == path.normalizedRelativePath(), !path.hasPrefix("/"),
      !path.contains("\\"), !path.split(separator: "/").contains(".."),
      !path.unicodeScalars.contains(where: { $0.value < 32 }),
      path != ".git", !path.hasPrefix(".git/")
    else { throw RepositoryRemotePublicationEvidenceError.unsupportedPath(path) }
  }

  private func gitError(_ result: GitCommandResult, arguments: [String])
    -> RepositoryRemotePublicationEvidenceError
  {
    .gitFailed(
      command: GitCommandRunner.redactedCommandDescription(arguments), output: result.output)
  }
}
