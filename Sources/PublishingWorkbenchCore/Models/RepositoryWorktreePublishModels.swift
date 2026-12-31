import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

public enum RepositoryWorktreePublishEntryKind: String, Hashable, Sendable {
  case added
  case modified
  case deleted
  case renamed
  case copied
  case typeChanged

  public var localizedName: String {
    switch self {
    case .added: CoreL10n.text("新增")
    case .modified: CoreL10n.text("修改")
    case .deleted: CoreL10n.text("删除")
    case .renamed: CoreL10n.text("重命名")
    case .copied: CoreL10n.text("复制")
    case .typeChanged: CoreL10n.text("类型变化")
    }
  }
}

/// One exact path state included in a repository-wide publish review.
/// Existing files freeze the Git blob and mode that must appear in the index;
/// deleted paths intentionally carry no target blob or mode.
public struct RepositoryWorktreePublishEntry: Hashable, Sendable, Identifiable {
  public let kind: RepositoryWorktreePublishEntryKind
  public let status: String
  public let path: String
  public let sourcePath: String?
  public let byteSize: Int64
  public let mode: String?
  public let blobOID: String?

  public var id: String {
    [status, sourcePath ?? "", path].joined(separator: "\u{1F}")
  }

  public init(
    kind: RepositoryWorktreePublishEntryKind,
    status: String,
    path: String,
    sourcePath: String? = nil,
    byteSize: Int64 = 0,
    mode: String? = nil,
    blobOID: String? = nil
  ) {
    self.kind = kind
    self.status = status
    self.path = path
    self.sourcePath = sourcePath
    self.byteSize = byteSize
    self.mode = mode
    self.blobOID = blobOID
  }
}

/// Read-only evidence shown to the user before any index, commit, or remote
/// mutation. Equality is the confirmation token: every field is recomputed
/// immediately before staging.
public struct RepositoryWorktreePublishSnapshot: Hashable, Sendable {
  public let repositoryRoot: String
  public let gitCommonDirectory: String
  public let branch: String
  public let headSHA: String
  public let originURL: String
  public let pushOriginURL: String
  public let remoteBranchSHA: String
  public let statusFingerprint: String
  public let entries: [RepositoryWorktreePublishEntry]
  public let outgoingHistory: RepositoryWorktreePushRetrySnapshot?

  public var paths: [String] {
    Array(
      Set(
        entries.flatMap { entry in
          [entry.path, entry.sourcePath].compactMap { $0 }
        })
    ).sorted()
  }

  public init(
    repositoryRoot: String,
    gitCommonDirectory: String,
    branch: String,
    headSHA: String,
    originURL: String,
    pushOriginURL: String? = nil,
    remoteBranchSHA: String,
    statusFingerprint: String,
    entries: [RepositoryWorktreePublishEntry],
    outgoingHistory: RepositoryWorktreePushRetrySnapshot? = nil
  ) {
    self.repositoryRoot = repositoryRoot
    self.gitCommonDirectory = gitCommonDirectory
    self.branch = branch
    self.headSHA = headSHA
    self.originURL = originURL
    self.pushOriginURL = pushOriginURL ?? originURL
    self.remoteBranchSHA = remoteBranchSHA
    self.statusFingerprint = statusFingerprint
    self.entries = entries
    self.outgoingHistory = outgoingHistory
  }
}

/// Immutable article identity captured alongside a repository-wide publish.
/// The target is intentionally independent from the mutable draft model so a
/// later deployment check can prove exactly which article was published.
public struct RepositoryWorktreeArticleVerificationTarget: Codable, Hashable, Sendable {
  public let draftID: UUID
  public let title: String
  public let summary: String
  public let coverAltText: String?
  public let markdownPath: String
  public let publicPath: String?
  public let publicURLText: String?
  public let sourceDocumentDigest: String?
  public let repositoryBlobOID: String?

  public init(
    draftID: UUID,
    title: String,
    summary: String,
    coverAltText: String? = nil,
    markdownPath: String,
    publicPath: String? = nil,
    publicURLText: String? = nil,
    sourceDocumentDigest: String? = nil,
    repositoryBlobOID: String? = nil
  ) {
    self.draftID = draftID
    self.title = title
    self.summary = summary
    self.coverAltText = coverAltText
    self.markdownPath = markdownPath
    self.publicPath = publicPath
    self.publicURLText = publicURLText
    self.sourceDocumentDigest = sourceDocumentDigest
    self.repositoryBlobOID = repositoryBlobOID
  }
}

public struct RepositoryWorktreePublishConfirmation: Hashable, Sendable, Identifiable {
  public let snapshot: RepositoryWorktreePublishSnapshot
  public let commitMessage: String
  public let safetyReport: RepositoryPublishSafetyReport
  public let sitePreflightResult: RepositoryPublishPreflightResult?
  public let articleVerificationTarget: RepositoryWorktreeArticleVerificationTarget?
  public let fileReviews: [RepositoryWorktreeFileReview]
  public let executionPolicy: RepositoryGitExecutionPolicy?
  /// `nil` reviews every worktree change; otherwise only these exact paths
  /// are reviewed and committed, and other edits stay in the worktree.
  public let pathScope: [String]?

  public var articlePreflightIssues: [PreflightIssue] = []
  var draftPromotion: RepositoryDraftPromotion?

  public var isScoped: Bool { pathScope != nil }

  public var id: String {
    let policy = executionPolicy.map { String(describing: $0) } ?? ""
    let diagnostics = safetyReport.diagnostics.map(\.id).joined(separator: "\u{1D}")
    let outcome = sitePreflightResult.map { String(describing: $0.outcome) } ?? ""
    let articleID = articleVerificationTarget.map { $0.draftID.uuidString } ?? ""
    let scope = pathScope?.joined(separator: "\u{1D}") ?? ""
    let issues: [String] = articlePreflightIssues.map { issue in
      issue.severity.rawValue + issue.title + issue.message
    }
    let components: [String] = [
      snapshot.repositoryRoot,
      snapshot.headSHA,
      snapshot.remoteBranchSHA,
      snapshot.statusFingerprint,
      commitMessage,
      policy,
      diagnostics,
      outcome,
      articleID,
      scope,
      issues.joined(separator: "\u{1D}"),
    ]
    return components.joined(separator: "\u{1E}")
  }

  public init(
    snapshot: RepositoryWorktreePublishSnapshot,
    commitMessage: String,
    safetyReport: RepositoryPublishSafetyReport = RepositoryPublishSafetyReport(),
    sitePreflightResult: RepositoryPublishPreflightResult? = nil,
    articleVerificationTarget: RepositoryWorktreeArticleVerificationTarget? = nil,
    fileReviews: [RepositoryWorktreeFileReview] = [],
    executionPolicy: RepositoryGitExecutionPolicy? = nil,
    pathScope: [String]? = nil
  ) {
    self.snapshot = snapshot
    self.commitMessage = commitMessage
    self.safetyReport = safetyReport
    self.sitePreflightResult = sitePreflightResult
    self.articleVerificationTarget = articleVerificationTarget
    self.fileReviews = fileReviews
    self.executionPolicy = executionPolicy
    self.pathScope = pathScope
  }
}

public struct RepositoryWorktreePublishResult: Hashable, Sendable {
  public let commitSHA: String
  public let branch: String
  public let pushed: Bool
  public let remoteCommitSHA: String?
  public let committedPaths: [String]
  /// Set only after proving that this exact commit belongs to the observed
  /// branch history. An arbitrary mismatch is never sufficient evidence.
  private(set) var verifiedInHistory = false

  init(confirmedReceipt receipt: RepositoryWorktreePushRecoveryRecord, observedTip: String) {
    self.init(
      commitSHA: receipt.commitSHA, branch: receipt.branch, pushed: true,
      remoteCommitSHA: observedTip, committedPaths: receipt.committedPaths)
    verifiedInHistory = observedTip.caseInsensitiveCompare(receipt.commitSHA) != .orderedSame
  }

  public init(
    commitSHA: String,
    branch: String,
    pushed: Bool,
    remoteCommitSHA: String?,
    committedPaths: [String]
  ) {
    self.commitSHA = commitSHA
    self.branch = branch
    self.pushed = pushed
    self.remoteCommitSHA = remoteCommitSHA
    self.committedPaths = committedPaths
  }
}

public enum RepositoryWorktreePublishError: LocalizedError, Equatable, Sendable {
  case missingRepositoryRoot
  case invalidRepository(String)
  case dirtyIndex([String])
  case detachedHead
  case branchMismatch(expected: String, actual: String)
  case missingOrigin
  case originMismatch(String)
  case remoteBranchMissing(String)
  case remoteOutOfDate(local: String, remote: String)
  case unmergedPaths([String])
  case unsupportedPaths([String])
  case oversizedPaths([String])
  case sensitivePaths([String])
  case noChanges
  case incompleteReview
  case snapshotDrift
  case sitePreflightFailed(String)
  case stagedVerificationFailed
  case invalidCommitMessage
  case gitFailed(command: String, output: String)
  case commitSucceededButPushFailed(commitSHA: String, message: String)

  public var errorDescription: String? {
    switch self {
    case .missingRepositoryRoot:
      CoreL10n.text("未选择本地仓库。")
    case .invalidRepository(let value):
      CoreL10n.format("Git 仓库状态无效：%@", value)
    case .dirtyIndex(let paths):
      CoreL10n.format("已有暂存内容，不能整体发布：%@", paths.joined(separator: "、"))
    case .detachedHead:
      CoreL10n.text("当前处于 detached HEAD，不能发布。")
    case .branchMismatch(let expected, let actual):
      CoreL10n.format("当前分支 %@ 与目标分支 %@ 不一致。", actual, expected)
    case .missingOrigin:
      CoreL10n.text("当前本地仓库尚未配置 origin 远端。请先在 Git 中配置远端地址，再重新发布；本次尚未提交或推送。")
    case .originMismatch(let value):
      CoreL10n.format("origin 与当前站点仓库不匹配：%@", value)
    case .remoteBranchMissing(let branch):
      CoreL10n.format("远端分支 origin/%@ 不存在，不能把全文件发布当作首次推送。", branch)
    case .remoteOutOfDate(let local, let remote):
      CoreL10n.format(
        "本地 HEAD（%@）与远端（%@）不一致。请前往“站点 → 概览 → 同步建议”审阅并安全同步，然后重新发布。",
        String(local.prefix(8)),
        String(remote.prefix(8))
      )
    case .unmergedPaths(let paths):
      CoreL10n.format("存在未合并路径：%@", paths.joined(separator: "、"))
    case .unsupportedPaths(let paths):
      CoreL10n.format("包含符号链接、子模块、特殊文件或 Git LFS 路径，已停止发布：%@", paths.joined(separator: "、"))
    case .oversizedPaths(let paths):
      CoreL10n.format("包含超过 100 MB 的文件，已停止发布：%@", paths.joined(separator: "、"))
    case .sensitivePaths(let paths):
      CoreL10n.format("包含可能保存密钥或凭据的敏感路径，已停止发布：%@", paths.joined(separator: "、"))
    case .noChanges:
      CoreL10n.text("工作区没有可发布的变更。")
    case .incompleteReview:
      CoreL10n.text("无法读取此文件差异，请重新审阅。")
    case .snapshotDrift:
      CoreL10n.text("文件、分支或远端状态已变化，请重新打开完整清单确认。")
    case .sitePreflightFailed(let message):
      CoreL10n.format("站点发布前检查失败：%@", message)
    case .stagedVerificationFailed:
      CoreL10n.text("暂存结果与已审阅清单不一致；已停止提交并恢复空暂存区。")
    case .invalidCommitMessage:
      CoreL10n.text("提交说明不能为空。")
    case .gitFailed(let command, let output):
      CoreL10n.format("Git 命令失败：%@\n%@", command, output)
    case .commitSucceededButPushFailed(let commitSHA, let message):
      CoreL10n.format("本地提交 %@ 已完成，但没有确认推送成功：%@", String(commitSHA.prefix(8)), message)
    }
  }
}

/// The outcome of preparing one of the two Git publish actions: publish every
/// worktree change, or publish one article's files on their own. Preparation
/// never commits or pushes; a `.review` still needs the user's confirmation.
public enum RepositoryPublishPreparation: Sendable {
  case review(RepositoryWorktreePublishConfirmation)
  /// The article has blocking checks; it was not written to the repository.
  case blocked(draftID: UUID, issues: [PreflightIssue])
  case unavailable(message: String)
}
