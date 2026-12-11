import Foundation
import PublishingCoreSupport
import PublishingGitCore

/// Repository identity required to validate a guarded synchronization.
/// App profile state stays in the composition layer.
public protocol RepositorySyncProfile: Sendable {
  var localRepositoryRootURL: URL? { get }
  var branch: String { get }
  var repoOwner: String { get }
  var repoName: String { get }
  var repositoryProvider: RepositoryProvider { get }
  var repositoryBaseURL: String { get }
  var requiresControlledCommitExecution: Bool { get }
}

extension RepositorySyncProfile {
  public var repositoryBaseURL: String { repositoryProvider.defaultBaseURL }
  public var requiresControlledCommitExecution: Bool { false }
}

protocol RepositorySyncContextError: Error {
  static var missingRepositoryRoot: Self { get }
  static var detachedHead: Self { get }
  static func invalidRepository(_ detail: String) -> Self
  static func branchMismatch(expected: String, actual: String) -> Self
  static func upstreamMismatch(expected: String, actual: String) -> Self
  static func originMismatch(_ detail: String) -> Self
}

extension RepositorySafeSyncError: RepositorySyncContextError {}
extension RepositoryRebaseSyncError: RepositorySyncContextError {}

struct RepositorySyncContext: Sendable {
  let root: URL
  let branch: String
  let upstream: String
  let originURL: String
  let commonDirectory: String
  let worktreeDirectory: URL

  init<Failure: RepositorySyncContextError>(
    validating profile: any RepositorySyncProfile, git: GitCommandRunner, errors: Failure.Type,
    output: ([String], URL) throws -> String
  ) throws {
    guard let configuredRoot = profile.localRepositoryRootURL else {
      throw Failure.missingRepositoryRoot
    }
    let root = configuredRoot.standardizedFileURL.resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: root.path) else {
      throw Failure.invalidRepository("本地仓库目录不存在。")
    }
    let top = try output(["rev-parse", "--show-toplevel"], root).trimmedForPublishing
    let topURL = URL(fileURLWithPath: top, isDirectory: true).standardizedFileURL
    guard topURL.resolvingSymlinksInPath().path == root.path else {
      throw Failure.invalidRepository("配置目录不是 Git 工作树根目录。")
    }
    let commonRaw = try output(["rev-parse", "--git-common-dir"], root).trimmedForPublishing
    let common = URL(fileURLWithPath: commonRaw, relativeTo: root).standardizedFileURL
    guard !commonRaw.isEmpty, FileManager.default.fileExists(atPath: common.path) else {
      throw Failure.invalidRepository("无法确认 Git 共用元数据目录。")
    }
    let branchResult = git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], rootURL: root)
    guard branchResult.terminationStatus == 0 else { throw Failure.detachedHead }
    let branch = branchResult.standardOutput.trimmedForPublishing
    let expectedBranch = profile.branch.trimmedForPublishing
    guard !expectedBranch.isEmpty, branch == expectedBranch else {
      throw Failure.branchMismatch(expected: expectedBranch, actual: branch)
    }
    let originRaw = try output(["remote", "get-url", "--all", "origin"], root)
    let origin: String
    do {
      origin = try GitOriginAuthorizationPolicy.validateOrigin(
        rawOrigins: originRaw.split(whereSeparator: \.isNewline).map(String.init),
        provider: profile.repositoryProvider, repositoryBaseURL: profile.repositoryBaseURL,
        repoOwner: profile.repoOwner, repoName: profile.repoName, root: root)
    } catch GitOriginAuthorizationPolicy.ValidationError.mismatch(let detail) {
      throw Failure.originMismatch(detail)
    }
    let upstream = try output(
      ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], root
    ).trimmedForPublishing
    let expectedUpstream = "origin/\(branch)"
    guard upstream == expectedUpstream else {
      throw Failure.upstreamMismatch(expected: expectedUpstream, actual: upstream)
    }
    let worktreeDirectory = try output(["rev-parse", "--absolute-git-dir"], root)
      .trimmedForPublishing
    guard worktreeDirectory.hasPrefix("/") else {
      throw Failure.invalidRepository("无法确认 Git 共用元数据目录。")
    }
    self.root = root
    self.branch = branch
    self.upstream = upstream
    originURL = origin
    commonDirectory = common.path
    self.worktreeDirectory = URL(fileURLWithPath: worktreeDirectory, isDirectory: true)
  }

  // A linked worktree has its own sequencer and operation markers.
  var operationInProgress: String? {
    let markers = [
      ("rebase-apply", "rebase"), ("rebase-merge", "rebase"),
      ("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"),
      ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect"), ("sequencer", "sequencer"),
    ]
    return markers.first {
      FileManager.default.fileExists(atPath: worktreeDirectory.appendingPathComponent($0.0).path)
    }?.1
  }
}
