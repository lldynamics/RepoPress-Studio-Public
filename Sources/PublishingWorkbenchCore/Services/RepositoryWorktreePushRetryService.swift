import Foundation
import PublishingGitCore

/// Rebuilds and retries a non-force push when a reviewed local commit exists
/// but the earlier network push did not complete. Git is the durable source of
/// truth, so this flow also remains available after the app relaunches.
public struct RepositoryWorktreePushRetryService: Sendable {
  private static let maximumBlobByteCount: Int64 = 100 * 1_024 * 1_024

  private struct RawDiffEntry: Sendable {
    let kind: RepositoryWorktreePublishEntryKind
    let status: String
    let path: String
    let sourcePath: String?
  }

  let git: GitCommandRunner
  private let safetyAnalyzer: RepositoryPublishSafetyAnalyzer
  private let sitePreflightService: RepositoryPublishPreflightService

  public init(
    gitCommandRunner: GitCommandRunner = GitCommandRunner(timeout: 120),
    safetyAnalyzer: RepositoryPublishSafetyAnalyzer = RepositoryPublishSafetyAnalyzer(),
    sitePreflightService: RepositoryPublishPreflightService = RepositoryPublishPreflightService()
  ) {
    git = gitCommandRunner
    self.safetyAnalyzer = safetyAnalyzer
    self.sitePreflightService = sitePreflightService
  }

  public func prepare(
    profile: SiteProfile, buildAuthorization: RepositoryPublishBuildAuthorization? = nil
  ) throws -> RepositoryWorktreePushRetryConfirmation {
    let snapshot = try inspect(profile: profile)
    try RepositoryGitExecutionPolicyService(gitCommandRunner: git).validate(
      policy: profile.gitExecutionPolicy, rootURL: URL(fileURLWithPath: snapshot.repositoryRoot)
    )
    let safetyReport = safetyAnalyzer.analyze(
      snapshot: worktreeSafetySnapshot(from: snapshot),
      profile: profile
    )
    guard safetyReport.canPublish else {
      throw RepositoryPublishSafetyError.blocked(safetyReport.blockers)
    }
    let preflight = sitePreflightService.run(profile: profile, authorization: buildAuthorization)
    if let request = preflight.authorizationRequest {
      throw RepositoryPublishBuildAuthorizationError.required(request)
    }
    guard !preflight.blocksPublication else {
      throw RepositoryWorktreePublishError.sitePreflightFailed(preflight.message)
    }
    let fileReviews = RepositoryWorktreeReviewService(git: git).capture(
      entries: snapshot.entries,
      root: URL(fileURLWithPath: snapshot.repositoryRoot, isDirectory: true),
      baseRevision: snapshot.remoteBranchSHA,
      targetRevision: snapshot.localHeadSHA
    )
    guard try inspect(profile: profile) == snapshot else {
      throw RepositoryWorktreePublishError.snapshotDrift
    }
    return RepositoryWorktreePushRetryConfirmation(
      snapshot: snapshot,
      safetyReport: safetyReport,
      sitePreflightResult: preflight,
      fileReviews: fileReviews,
      executionPolicy: profile.gitExecutionPolicy
    )
  }

  public func push(
    profile: SiteProfile,
    confirmation: RepositoryWorktreePushRetryConfirmation,
    buildAuthorization: RepositoryPublishBuildAuthorization? = nil
  ) throws -> RepositoryWorktreePublishResult {
    guard confirmation.executionPolicy == profile.gitExecutionPolicy else {
      throw RepositoryWorktreePublishError.snapshotDrift
    }
    guard confirmation.snapshot.isHistoryReviewComplete,
      RepositoryWorktreeFileReview.isComplete(
        entries: confirmation.snapshot.entries, reviews: confirmation.fileReviews
      )
    else { throw RepositoryWorktreePublishError.incompleteReview }
    let current = try prepare(profile: profile, buildAuthorization: buildAuthorization)
    guard current.snapshot == confirmation.snapshot,
      current.safetyReport == confirmation.safetyReport,
      current.sitePreflightResult?.outcome == confirmation.sitePreflightResult?.outcome
    else {
      throw RepositoryWorktreePublishError.snapshotDrift
    }
    let snapshot = confirmation.snapshot
    let rootURL = URL(fileURLWithPath: snapshot.repositoryRoot, isDirectory: true)
    let pushOriginBeforePush = try validatedPushOrigin(profile: profile, root: rootURL)
    guard pushOriginBeforePush == snapshot.pushOriginURL else {
      throw RepositoryWorktreePublishError.snapshotDrift
    }
    // Uncommitted local edits may exist and are never pushed, but a hook must
    // not change them while the reviewed commits are on their way out.
    let worktreeBeforeHooks = try output(
      ["status", "--porcelain=v1", "-z", "--untracked-files=all"], root: rootURL,
      preserveWhitespace: true)
    do {
      try RepositoryWorktreeGitExecutionPolicyService(git: git).prePush(
        policy: confirmation.executionPolicy, branch: snapshot.branch, root: rootURL,
        commitSHA: snapshot.localHeadSHA, remoteSHA: snapshot.remoteBranchSHA,
        origin: pushOriginBeforePush
      ) {
        guard try inspect(profile: profile) == snapshot,
          try output(
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"], root: rootURL,
            preserveWhitespace: true) == worktreeBeforeHooks
        else {
          throw RepositoryGitExecutionPolicyError.reviewedContentChanged
        }
      }
    } catch {
      throw RepositoryWorktreePublishError.commitSucceededButPushFailed(
        commitSHA: snapshot.localHeadSHA, message: error.localizedDescription
      )
    }
    let result = git.run(
      [
        "push", "--porcelain", "--no-follow-tags", "--recurse-submodules=no", "origin",
        "\(snapshot.localHeadSHA):refs/heads/\(snapshot.branch)",
      ],
      rootURL: rootURL
    )
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      throw RepositoryWorktreePublishError.commitSucceededButPushFailed(
        commitSHA: snapshot.localHeadSHA,
        message: result.output.nilIfEmpty
          ?? CoreL10n.text("推送未完成，请检查网络或仓库权限后重试。")
      )
    }
    let remoteAfterPush = try Self.verifiedRemoteAfterPush(commitSHA: snapshot.localHeadSHA) {
      try requiredRemoteSHA(branch: snapshot.branch, root: rootURL)
    }
    return RepositoryWorktreePublishResult(
      commitSHA: snapshot.localHeadSHA,
      branch: snapshot.branch,
      pushed: true,
      remoteCommitSHA: remoteAfterPush,
      committedPaths: snapshot.paths
    )
  }

  /// A failed read after a successful push command cannot establish whether
  /// the commit arrived. Keep the original commit available for verification.
  static func verifiedRemoteAfterPush(
    commitSHA: String, readRemote: () throws -> String
  ) throws -> String {
    let remote: String
    do {
      remote = try readRemote()
    } catch {
      throw RepositoryWorktreePublishError.commitSucceededButPushFailed(
        commitSHA: commitSHA, message: CoreL10n.text("待核对远端"))
    }
    guard remote.caseInsensitiveCompare(commitSHA) == .orderedSame else {
      throw RepositoryWorktreePublishError.commitSucceededButPushFailed(
        commitSHA: commitSHA, message: "推送完成后远端分支又发生变化，未将其误报为精确推送成功。")
    }
    return remote
  }

  func inspect(profile: SiteProfile) throws -> RepositoryWorktreePushRetrySnapshot {
    guard let rootURL = profile.localRepositoryRootURL else {
      throw RepositoryWorktreePublishError.missingRepositoryRoot
    }
    let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    try RepositoryWorktreePublishTransitionCoordinator(gitCommandRunner: git)
      .recoverIfNeeded(profile: profile, root: root)
    let topLevel = try output(["rev-parse", "--show-toplevel"], root: root)
      .trimmedForPublishing
    guard
      URL(fileURLWithPath: topLevel, isDirectory: true).standardizedFileURL
        .resolvingSymlinksInPath().path == root.path
    else {
      throw RepositoryWorktreePublishError.invalidRepository("配置目录不是 Git 工作树根目录。")
    }
    let branchResult = git.run(
      ["symbolic-ref", "--quiet", "--short", "HEAD"],
      rootURL: root
    )
    guard branchResult.terminationStatus == 0 else {
      throw RepositoryWorktreePublishError.detachedHead
    }
    let branch = branchResult.standardOutput.trimmedForPublishing
    let expectedBranch = profile.branch.trimmedForPublishing.nilIfEmpty ?? "main"
    guard branch == expectedBranch else {
      throw RepositoryWorktreePublishError.branchMismatch(
        expected: expectedBranch,
        actual: branch.nilIfEmpty ?? "detached HEAD"
      )
    }
    let originRaw = try output(["remote", "get-url", "--all", "origin"], root: root)
    let originURL = try validatedOrigin(originRaw, profile: profile, root: root)
    let pushOriginURL = try validatedPushOrigin(profile: profile, root: root)
    let commonDirectoryOutput = try output(["rev-parse", "--git-common-dir"], root: root)
      .trimmedForPublishing
    guard !commonDirectoryOutput.isEmpty else {
      throw RepositoryWorktreePublishError.invalidRepository("无法确认 Git 元数据目录。")
    }
    let commonDirectory = URL(
      fileURLWithPath: commonDirectoryOutput,
      relativeTo: root
    ).standardizedFileURL.path

    let stagedPaths = try output(
      ["diff", "--cached", "--name-only", "-z", "HEAD", "--"],
      root: root,
      preserveWhitespace: true
    ).split(separator: "\0").map(String.init).sorted()
    // Only reviewed commits are pushed. Unstaged edits and untracked files
    // stay local, which a scoped single-article publish routinely leaves.
    guard stagedPaths.isEmpty else {
      throw RepositoryWorktreePublishError.dirtyIndex(stagedPaths)
    }

    let localHeadSHA = try output(["rev-parse", "--verify", "HEAD"], root: root)
      .trimmedForPublishing
    let localTreeSHA = try output(["rev-parse", "HEAD^{tree}"], root: root)
      .trimmedForPublishing
    let remoteBranchSHA = try requiredRemoteSHA(branch: branch, root: root)
    guard localHeadSHA.caseInsensitiveCompare(remoteBranchSHA) != .orderedSame else {
      throw RepositoryWorktreePublishError.noChanges
    }
    let ancestor = git.run(
      ["merge-base", "--is-ancestor", remoteBranchSHA, localHeadSHA],
      rootURL: root
    )
    guard ancestor.terminationStatus == 0 else {
      throw RepositoryWorktreePublishError.remoteOutOfDate(
        local: localHeadSHA,
        remote: remoteBranchSHA
      )
    }
    let commitCountText = try output(
      ["rev-list", "--count", "\(remoteBranchSHA)..\(localHeadSHA)"],
      root: root
    ).trimmedForPublishing
    guard let commitCount = Int(commitCountText), commitCount > 0 else {
      throw RepositoryWorktreePublishError.invalidRepository("无法确认待推送的本地提交。")
    }
    let commitReviews = try validateOutgoingHistory(
      base: remoteBranchSHA, head: localHeadSHA, count: commitCount, root: root)
    let rawDiff = try output(
      [
        "diff", "--name-status", "-z", "--find-renames",
        remoteBranchSHA, localHeadSHA, "--",
      ],
      root: root,
      preserveWhitespace: true
    )
    let entries = try parseDiff(rawDiff).map { try frozenEntry($0, head: localHeadSHA, root: root) }
      .sorted { lhs, rhs in
        if lhs.path == rhs.path { return (lhs.sourcePath ?? "") < (rhs.sourcePath ?? "") }
        return lhs.path < rhs.path
      }
    let lfsPaths = try entries.compactMap { entry -> String? in
      guard entry.kind != .deleted else { return nil }
      return try usesGitLFS(path: entry.path, root: root) ? entry.path : nil
    }
    guard lfsPaths.isEmpty else {
      throw RepositoryWorktreePublishError.unsupportedPaths(lfsPaths.sorted())
    }
    let allPaths = entries.flatMap { entry in
      [entry.path, entry.sourcePath].compactMap { $0 }
    }
    let sensitivePaths = Array(Set(allPaths.filter(isSensitive))).sorted()
    guard sensitivePaths.isEmpty else {
      throw RepositoryWorktreePublishError.sensitivePaths(sensitivePaths)
    }
    let oversizedPaths = entries.filter {
      $0.byteSize > Self.maximumBlobByteCount
    }.map(\.path)
    guard oversizedPaths.isEmpty else {
      throw RepositoryWorktreePublishError.oversizedPaths(oversizedPaths)
    }
    return RepositoryWorktreePushRetrySnapshot(
      repositoryRoot: root.path,
      gitCommonDirectory: commonDirectory,
      branch: branch,
      originURL: originURL,
      pushOriginURL: pushOriginURL,
      remoteBranchSHA: remoteBranchSHA,
      localHeadSHA: localHeadSHA,
      localTreeSHA: localTreeSHA,
      commitCount: commitCount,
      entries: entries,
      commitReviews: commitReviews
    )
  }

  /// A clean final tree can still transmit deleted secrets or unsupported blobs
  /// through earlier commits. Walk every outgoing commit, including merge
  /// parent differences, and fail closed if the bounded inspection is incomplete.
  private func validateOutgoingHistory(base: String, head: String, count: Int, root: URL) throws
    -> [RepositoryWorktreePushRetryCommitReview]
  {
    guard count <= 500 else {
      throw RepositoryWorktreePublishError.invalidRepository(
        CoreL10n.text("待推送提交超过 500 个，请先在 Git 工具中审阅历史。"))
    }
    let commits = try output(["rev-list", "\(base)..\(head)"], root: root)
      .split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard commits.count == count else {
      throw RepositoryWorktreePublishError.invalidRepository(CoreL10n.text("待推送历史不完整，已停止推送。"))
    }
    var checkedBlobs: Set<String> = []
    var reviews: [RepositoryWorktreePushRetryCommitReview] = []
    var remainingReviewBytes = 32 * 1_024 * 1_024
    for commit in commits {
      let changes = try parseDiff(
        output(
          [
            "diff-tree", "--root", "-m", "--no-commit-id", "--no-renames", "--name-status", "-r",
            "-z", commit, "--",
          ],
          root: root, preserveWhitespace: true
        ))
      let sensitive = Array(Set(changes.map(\.path).filter(isSensitive))).sorted()
      guard sensitive.isEmpty else {
        throw RepositoryWorktreePublishError.sensitivePaths(sensitive)
      }
      for change in changes where change.kind != .deleted {
        let entry = try frozenEntry(change, head: commit, root: root)
        guard entry.byteSize <= Self.maximumBlobByteCount else {
          throw RepositoryWorktreePublishError.oversizedPaths([entry.path])
        }
        // Pointer detection uses the committed blob, not current worktree attributes.
        if let oid = entry.blobOID, entry.byteSize <= 1_024, checkedBlobs.insert(oid).inserted {
          let contents = try output(
            ["cat-file", "blob", oid], root: root, preserveWhitespace: true)
          if contents.hasPrefix("version https://git-lfs.github.com/spec/v1\n") {
            throw RepositoryWorktreePublishError.unsupportedPaths([entry.path])
          }
        }
      }
      let parentLine = try output(["rev-list", "--parents", "-n", "1", commit], root: root)
        .trimmedForPublishing
      let revTokens = parentLine.split(whereSeparator: \.isWhitespace).map(String.init)
      let parents = Array(revTokens.dropFirst())
      let emptyTreeSHA = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
      let reviewParents = parents.isEmpty ? [emptyTreeSHA] : parents
      var combinedEntries: [RepositoryWorktreePublishEntry] = []
      var combinedReviews: [RepositoryWorktreeFileReview] = []
      var seenEntryKeys = Set<String>()
      var seenReviewKeys = Set<String>()
      for reviewBase in reviewParents {
        let reviewDiff = try output(
          ["diff", "--name-status", "--no-renames", "-z", reviewBase, commit, "--"], root: root,
          preserveWhitespace: true
        )
        let parentEntries = try parseDiff(reviewDiff).map {
          try frozenEntry($0, head: commit, root: root)
        }
        let parentFileReviews = RepositoryWorktreeReviewService(git: git).capture(
          entries: parentEntries, root: root, baseRevision: reviewBase, targetRevision: commit
        )
        guard
          RepositoryWorktreeFileReview.isComplete(
            entries: parentEntries, reviews: parentFileReviews)
        else {
          throw RepositoryWorktreePublishError.incompleteReview
        }
        for entry in parentEntries
        where seenEntryKeys.insert("\(entry.kind.rawValue)|\(entry.path)").inserted {
          combinedEntries.append(entry)
        }
        for review in parentFileReviews
        where seenReviewKeys.insert("\(review.entryID)|\(review.patch)").inserted {
          combinedReviews.append(review)
        }
      }
      remainingReviewBytes -= combinedReviews.reduce(0) { $0 + $1.patch.utf8.count }
      guard remainingReviewBytes >= 0 else {
        throw RepositoryWorktreePublishError.incompleteReview
      }
      reviews.append(
        RepositoryWorktreePushRetryCommitReview(
          commitSHA: commit, parentSHA: reviewParents[0],
          entries: combinedEntries, fileReviews: combinedReviews))
    }
    return reviews
  }

  private func parseDiff(_ value: String) throws -> [RawDiffEntry] {
    let tokens = value.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    var index = 0
    var entries: [RawDiffEntry] = []
    while index < tokens.count {
      let status = tokens[index]
      index += 1
      guard let code = status.first else {
        throw RepositoryWorktreePublishError.invalidRepository("无法解析待重试推送的文件清单。")
      }
      let kind: RepositoryWorktreePublishEntryKind
      switch code {
      case "A": kind = .added
      case "M": kind = .modified
      case "D": kind = .deleted
      case "R": kind = .renamed
      case "C": kind = .copied
      case "T": kind = .typeChanged
      default:
        throw RepositoryWorktreePublishError.invalidRepository("待推送提交包含不支持的 Git 状态：\(status)")
      }
      if code == "R" || code == "C" {
        guard index + 1 < tokens.count else {
          throw RepositoryWorktreePublishError.invalidRepository("无法解析重命名文件清单。")
        }
        let sourcePath = tokens[index]
        let path = tokens[index + 1]
        index += 2
        try validateRelativePath(sourcePath)
        try validateRelativePath(path)
        entries.append(
          RawDiffEntry(kind: kind, status: status, path: path, sourcePath: sourcePath)
        )
      } else {
        guard index < tokens.count else {
          throw RepositoryWorktreePublishError.invalidRepository("无法解析待推送文件清单。")
        }
        let path = tokens[index]
        index += 1
        try validateRelativePath(path)
        entries.append(RawDiffEntry(kind: kind, status: status, path: path, sourcePath: nil))
      }
    }
    return entries
  }

  private func frozenEntry(
    _ raw: RawDiffEntry,
    head: String,
    root: URL
  ) throws -> RepositoryWorktreePublishEntry {
    guard raw.kind != .deleted else {
      return RepositoryWorktreePublishEntry(
        kind: raw.kind,
        status: raw.status,
        path: raw.path,
        sourcePath: raw.sourcePath
      )
    }
    let treeEntry = try output(
      ["--literal-pathspecs", "ls-tree", "-z", head, "--", raw.path],
      root: root,
      preserveWhitespace: true
    )
    let records = treeEntry.split(separator: "\0", omittingEmptySubsequences: true)
    guard records.count == 1, let record = records.first,
      let tab = record.firstIndex(of: "\t"),
      String(record[record.index(after: tab)...]) == raw.path
    else {
      throw RepositoryWorktreePublishError.invalidRepository("无法读取待推送文件：\(raw.path)")
    }
    let header = record[..<tab].split(separator: " ")
    guard header.count == 3, header[1] == "blob" else {
      throw RepositoryWorktreePublishError.unsupportedPaths([raw.path])
    }
    let mode = String(header[0])
    let blobOID = String(header[2])
    guard mode == "100644" || mode == "100755" else {
      throw RepositoryWorktreePublishError.unsupportedPaths([raw.path])
    }
    let sizeText = try output(["cat-file", "-s", blobOID], root: root)
      .trimmedForPublishing
    guard let byteSize = Int64(sizeText), byteSize >= 0 else {
      throw RepositoryWorktreePublishError.invalidRepository(
        "无法确认待推送文件大小：\(raw.path)"
      )
    }
    return RepositoryWorktreePublishEntry(
      kind: raw.kind,
      status: raw.status,
      path: raw.path,
      sourcePath: raw.sourcePath,
      byteSize: byteSize,
      mode: mode,
      blobOID: blobOID
    )
  }

  private func worktreeSafetySnapshot(
    from snapshot: RepositoryWorktreePushRetrySnapshot
  ) -> RepositoryWorktreePublishSnapshot {
    RepositoryWorktreePublishSnapshot(
      repositoryRoot: snapshot.repositoryRoot,
      gitCommonDirectory: snapshot.gitCommonDirectory,
      branch: snapshot.branch,
      headSHA: snapshot.remoteBranchSHA,
      originURL: snapshot.originURL,
      pushOriginURL: snapshot.pushOriginURL,
      remoteBranchSHA: snapshot.remoteBranchSHA,
      statusFingerprint: "retry:\(snapshot.remoteBranchSHA):\(snapshot.localHeadSHA)",
      entries: snapshot.entries
    )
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
      root: root,
      preserveWhitespace: true
    )
    return try validatedOrigin(raw, profile: profile, root: root)
  }

  private func localRemoteURL(_ value: String, root: URL) -> URL? {
    if value.lowercased().hasPrefix("file://") {
      return URL(string: value)?.standardizedFileURL
    }
    guard value.hasPrefix("/") || value.hasPrefix("./") || value.hasPrefix("../") else {
      return nil
    }
    return URL(fileURLWithPath: value, relativeTo: root).standardizedFileURL
  }

  func validateRelativePath(_ path: String) throws {
    guard !path.isEmpty,
      path == path.normalizedRelativePath(),
      !path.hasPrefix("/"),
      !path.contains("\\"),
      !path.split(separator: "/").contains(".."),
      path != ".git",
      !path.hasPrefix(".git/")
    else {
      throw RepositoryWorktreePublishError.unsupportedPaths([path])
    }
  }

  private func isSensitive(_ path: String) -> Bool {
    let components = path.lowercased().split(separator: "/").map(String.init)
    guard let filename = components.last else { return true }
    if components.contains(where: { [".ssh", ".aws", ".gnupg"].contains($0) }) {
      return true
    }
    if filename == ".env" || filename.hasPrefix(".env.") {
      return true
    }
    if [
      ".npmrc", ".pypirc", ".netrc", "credentials", "credentials.json",
      "id_rsa", "id_ed25519",
    ].contains(filename) {
      return true
    }
    if filename.hasPrefix("service-account") && filename.hasSuffix(".json") {
      return true
    }
    return ["pem", "key", "p12", "pfx", "mobileprovision"]
      .contains((filename as NSString).pathExtension)
  }

  private func usesGitLFS(path: String, root: URL) throws -> Bool {
    let attributes = try output(
      ["check-attr", "-z", "filter", "--", path],
      root: root,
      preserveWhitespace: true
    ).split(separator: "\0", omittingEmptySubsequences: false)
    return attributes.count >= 3 && attributes[2].lowercased() == "lfs"
  }

}
