import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingGitCore

struct RepositoryGitStatus {
  var branchStatus: RepositoryBranchStatus?
  var changedFiles: [RepositoryChangedFile]
  var remoteChangedFiles: [RepositoryChangedFile]
}
extension LocalRepositoryService {
  func gitStatus(rootURL: URL) -> RepositoryGitStatus {
    // Background scans must not refresh the on-disk index: its optional lock
    // and rewrite generate file events that can schedule another scan.
    let result = gitCommandRunner.run(
      ["--no-optional-locks", "status", "--porcelain=v1", "--branch", "-z"],
      rootURL: rootURL,
      preserveStandardOutputWhitespace: true
    )
    guard result.terminationStatus == 0 else {
      return RepositoryGitStatus(branchStatus: nil, changedFiles: [], remoteChangedFiles: [])
    }

    let output = result.standardOutput
    guard !output.isEmpty else {
      return RepositoryGitStatus(branchStatus: nil, changedFiles: [], remoteChangedFiles: [])
    }

    let parsedStatus = GitRepositoryOutputParser().parsePorcelainV1Status(output)
    let branchStatus = parsedStatus.branchStatus
    // Status is a summary path.  Do not launch one diff process per file;
    // callers that need a patch load it explicitly through the detail API.
    let changedFiles = parsedStatus.changedFiles

    let remoteChangedFiles =
      branchStatus?.upstreamName.flatMap {
        self.remoteChangedFiles(rootURL: rootURL, upstreamName: $0)
      } ?? []

    return RepositoryGitStatus(
      branchStatus: branchStatus,
      changedFiles: changedFiles,
      remoteChangedFiles: remoteChangedFiles
    )
  }

  func remoteChangedFiles(rootURL: URL, upstreamName: String) -> [RepositoryChangedFile] {
    let policy = RepositoryRemoteDiffCommandPolicy()
    guard
      let plan = policy.plan(
        for: RepositoryRemoteDiffCommandInput(upstreamName: upstreamName)
      )
    else {
      return []
    }
    var safeArguments = plan.changedFilesArguments
    if safeArguments.first == "diff" {
      safeArguments.insert(contentsOf: ["--no-ext-diff", "--no-textconv"], at: 1)
    }
    guard let output = runGitOutput(safeArguments, rootURL: rootURL) else {
      return []
    }

    // Keep remoteChangedFiles cheap as well.  The name/status batch is the
    // summary; line-level diffs remain opt-in via the existing policy plan.
    return GitRepositoryOutputParser().parseNameStatus(output)
  }

  func remoteFileSnapshot(
    rootURL: URL,
    repositoryPath: String,
    repositoryProvider: RepositoryProvider
  ) -> RepositoryFileSnapshot? {
    remoteFileSnapshots(
      rootURL: rootURL,
      repositoryPaths: [repositoryPath],
      repositoryProvider: repositoryProvider
    ).first
  }

  /// Builds remote snapshots without constructing the full working-tree
  /// report. Resolving the configured upstream is one lightweight Git call;
  /// each requested path then performs only its safe content/version reads.
  /// This is intentionally shared by the single-file and batch entry points.
  func remoteFileSnapshots(
    rootURL: URL,
    repositoryPaths: [String],
    repositoryProvider: RepositoryProvider,
    cancellationCheck: @escaping @Sendable () -> Bool = { false },
    upstreamName frozenUpstreamName: String? = nil,
    commitSHA: String? = nil
  ) -> [RepositoryFileSnapshot] {
    guard !cancellationCheck() else {
      return []
    }
    guard let upstreamName = frozenUpstreamName ?? configuredUpstreamName(rootURL: rootURL) else {
      return []
    }

    let policy = RepositoryFileSnapshotCommandPolicy()
    var seenPaths = Set<String>()
    var snapshots: [RepositoryFileSnapshot] = []
    snapshots.reserveCapacity(repositoryPaths.count)

    for repositoryPath in repositoryPaths {
      guard !cancellationCheck() else {
        return snapshots
      }
      let input =
        commitSHA.map {
          RepositoryFileSnapshotCommandInput(
            provider: repositoryProvider, commitSHA: $0,
            exactRepositoryPath: repositoryPath)
        }
        ?? RepositoryFileSnapshotCommandInput(
          provider: repositoryProvider,
          upstreamName: upstreamName, exactRepositoryPath: repositoryPath)
      guard let plan = policy.plan(for: input),
        seenPaths.insert(plan.repositoryPath).inserted
      else {
        continue
      }
      guard
        let content = runGitOutput(
          plan.contentArguments,
          rootURL: rootURL,
          preserveStandardOutputWhitespace: true
        )
      else {
        continue
      }
      guard !cancellationCheck() else {
        return snapshots
      }
      let repositorySHA = runGitOutput(plan.versionArguments, rootURL: rootURL)?
        .trimmedForPublishing
        .nilIfEmpty
      guard !cancellationCheck() else {
        return snapshots
      }
      snapshots.append(
        RepositoryFileSnapshot(
          refName: upstreamName,
          repositoryPath: plan.repositoryPath,
          content: content,
          repositorySHA: repositorySHA
        )
      )
    }

    return snapshots
  }

  private func configuredUpstreamName(rootURL: URL) -> String? {
    guard
      let rawName = runGitOutput(
        ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"],
        rootURL: rootURL
      )?.trimmedForPublishing.nilIfEmpty
    else {
      return nil
    }

    if rawName.hasPrefix("refs/remotes/") {
      return String(rawName.dropFirst("refs/remotes/".count))
    }
    if rawName.hasPrefix("remotes/") {
      return String(rawName.dropFirst("remotes/".count))
    }
    return rawName
  }

  func gitOriginRemote(rootURL: URL) -> RepositoryRemote? {
    guard
      let remoteURL = runGitOutput(["remote", "get-url", "origin"], rootURL: rootURL)?
        .trimmedForPublishing
        .nilIfEmpty
    else {
      return nil
    }

    return parseRepositoryRemote(remoteURL)
  }

  func branchSyncIssues(_ branchStatus: RepositoryBranchStatus?) -> [PreflightIssue] {
    guard let branchStatus else {
      return [
        .init(
          severity: .warning,
          title: CoreL10n.text("未识别 Git 分支"),
          message: CoreL10n.text("无法读取当前分支同步状态；发布前建议在终端确认 git status。"),
          field: "repository"
        )
      ]
    }

    if branchStatus.isDetached {
      return [
        .init(
          severity: .error,
          title: CoreL10n.text("当前是 Detached HEAD"),
          message: CoreL10n.text("请切回可发布分支后再写入、提交或创建 PR/MR。"),
          field: "repository"
        )
      ]
    }

    guard branchStatus.upstreamName != nil else {
      return [
        .init(
          severity: .info,
          title: CoreL10n.text("未设置上游分支"),
          message: CoreL10n.text("可以继续本地写入；创建 PR/MR 或判断远端差异前建议设置 upstream。"),
          field: "repository"
        )
      ]
    }

    if branchStatus.aheadCount > 0 && branchStatus.behindCount > 0 {
      return [
        .init(
          severity: .warning,
          title: CoreL10n.text("本地分支与远端分叉"),
          message: CoreL10n.format(
            "%@ 本地领先 %d，落后 %d；发布前建议先同步远端变更。",
            branchStatus.displayName,
            branchStatus.aheadCount,
            branchStatus.behindCount
          ),
          field: "repository"
        )
      ]
    }

    if branchStatus.behindCount > 0 {
      return [
        .init(
          severity: .warning,
          title: CoreL10n.text("本地分支落后远端"),
          message: CoreL10n.format(
            "%@ 落后远端 %d 个提交；发布前建议先拉取最新站点内容。",
            branchStatus.displayName,
            branchStatus.behindCount
          ),
          field: "repository"
        )
      ]
    }

    return []
  }
}
