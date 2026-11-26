import Foundation
import PublishingCoreSupport

public struct RepositoryRebaseSyncChange: Hashable, Sendable, Identifiable {
  public let status: String
  public let path: String
  public let sourcePath: String?
  public let worktreeBlobOID: String?
  public let worktreeMode: String?
  public let indexBlobOID: String?
  public let indexMode: String?

  public var id: String {
    [status, sourcePath ?? "", path, worktreeBlobOID ?? "", indexBlobOID ?? ""]
      .joined(separator: "\u{1F}")
  }

  public init(
    status: String,
    path: String,
    sourcePath: String? = nil,
    worktreeBlobOID: String? = nil,
    worktreeMode: String? = nil,
    indexBlobOID: String? = nil,
    indexMode: String? = nil
  ) {
    self.status = status
    self.path = path
    self.sourcePath = sourcePath
    self.worktreeBlobOID = worktreeBlobOID
    self.worktreeMode = worktreeMode
    self.indexBlobOID = indexBlobOID
    self.indexMode = indexMode
  }
}

/// Immutable review evidence for the guarded stash/rebase/restore preset.
public struct RepositoryRebaseSyncSnapshot: Hashable, Sendable {
  public let repositoryRoot: String
  public let gitCommonDirectory: String
  public let branch: String
  public let upstream: String
  public let originURL: String
  public let localHeadSHA: String
  public let remoteHeadSHA: String
  public let aheadCount: Int
  public let behindCount: Int
  public let rawStatusFingerprint: String
  public let stagedDiffFingerprint: String
  public let unstagedDiffFingerprint: String
  public let localChanges: [RepositoryRebaseSyncChange]
  public let fingerprint: String

  public init(
    repositoryRoot: String,
    gitCommonDirectory: String,
    branch: String,
    upstream: String,
    originURL: String,
    localHeadSHA: String,
    remoteHeadSHA: String,
    aheadCount: Int,
    behindCount: Int,
    rawStatusFingerprint: String,
    stagedDiffFingerprint: String,
    unstagedDiffFingerprint: String,
    localChanges: [RepositoryRebaseSyncChange],
    fingerprint: String
  ) {
    self.repositoryRoot = repositoryRoot
    self.gitCommonDirectory = gitCommonDirectory
    self.branch = branch
    self.upstream = upstream
    self.originURL = originURL
    self.localHeadSHA = localHeadSHA
    self.remoteHeadSHA = remoteHeadSHA
    self.aheadCount = aheadCount
    self.behindCount = behindCount
    self.rawStatusFingerprint = rawStatusFingerprint
    self.stagedDiffFingerprint = stagedDiffFingerprint
    self.unstagedDiffFingerprint = unstagedDiffFingerprint
    self.localChanges = localChanges
    self.fingerprint = fingerprint
  }
}

public struct RepositoryRebaseSyncConfirmation: Hashable, Sendable, Identifiable {
  public let snapshot: RepositoryRebaseSyncSnapshot
  public var id: String { snapshot.fingerprint }

  public init(snapshot: RepositoryRebaseSyncSnapshot) {
    self.snapshot = snapshot
  }
}

public enum RepositoryRebaseSyncPreparation: Hashable, Sendable {
  case alreadySynchronized(branch: String, headSHA: String)
  case confirmation(RepositoryRebaseSyncConfirmation)
}

public struct RepositoryRebaseSyncResult: Hashable, Sendable {
  public let branch: String
  public let previousHeadSHA: String
  public let rebasedHeadSHA: String
  public let restoredLocalChanges: [String]
  public let stashWasCreated: Bool
  public let stashWasRetained: Bool

  public init(
    branch: String,
    previousHeadSHA: String,
    rebasedHeadSHA: String,
    restoredLocalChanges: [String],
    stashWasCreated: Bool,
    stashWasRetained: Bool
  ) {
    self.branch = branch
    self.previousHeadSHA = previousHeadSHA
    self.rebasedHeadSHA = rebasedHeadSHA
    self.restoredLocalChanges = restoredLocalChanges
    self.stashWasCreated = stashWasCreated
    self.stashWasRetained = stashWasRetained
  }
}

/// The minimum durable evidence required to restore a verified WIP stash after
/// a rebase has completed or the user has explicitly aborted its sequencer.
/// This deliberately contains repository identity rather than a `SiteProfile`
/// so a Store can persist it without serializing credentials or profile state.
public struct RepositoryRebaseRecoveryContext: Codable, Hashable, Sendable, Identifiable {
  public enum Phase: String, Codable, Hashable, Sendable {
    /// The WIP stash has been verified and durably recorded, but Git has not
    /// yet proven whether the rebase started or completed.
    case stashedBeforeRebase
    /// A rebase stopped on conflicts. The caller must finish or abort its
    /// sequencer before an exact stash restore can be attempted.
    case rebaseConflict
    /// Rebase reached a new HEAD and the automatic stash restore is pending.
    case rebaseCompleted
    /// The exact stash is about to be applied. A crash in this phase is
    /// intentionally fail-closed because repeating `stash apply` is unsafe.
    case stashRestoreInProgress
    /// Applying the exact stash conflicted. The stash remains recoverable and
    /// the conflict must be resolved before another restore attempt.
    case stashRestoreConflict
    /// Git returned an inconclusive failure; do not attempt automatic restore.
    case incomplete
    /// The exact stash was already applied. A leftover record is cleanup-only
    /// and must never cause the stash to be applied again.
    case completed
  }

  public let repositoryRoot: String
  public let gitCommonDirectory: String
  public let branch: String
  public let originalHeadSHA: String
  public let reviewedRemoteHeadSHA: String
  public let stashCommitSHA: String
  public let phase: Phase
  public let createdAt: Date

  public var id: String {
    [repositoryRoot, branch, stashCommitSHA, phase.rawValue].joined(separator: "\u{1F}")
  }

  public init(
    repositoryRoot: String,
    gitCommonDirectory: String,
    branch: String,
    originalHeadSHA: String,
    reviewedRemoteHeadSHA: String,
    stashCommitSHA: String,
    phase: Phase,
    createdAt: Date = Date()
  ) {
    self.repositoryRoot = repositoryRoot
    self.gitCommonDirectory = gitCommonDirectory
    self.branch = branch
    self.originalHeadSHA = originalHeadSHA
    self.reviewedRemoteHeadSHA = reviewedRemoteHeadSHA
    self.stashCommitSHA = stashCommitSHA
    self.phase = phase
    self.createdAt = createdAt
  }

  public func changingPhase(to phase: Phase) -> Self {
    Self(
      repositoryRoot: repositoryRoot,
      gitCommonDirectory: gitCommonDirectory,
      branch: branch,
      originalHeadSHA: originalHeadSHA,
      reviewedRemoteHeadSHA: reviewedRemoteHeadSHA,
      stashCommitSHA: stashCommitSHA,
      phase: phase,
      createdAt: createdAt
    )
  }
}

public struct RepositoryRebaseRecoveryResult: Hashable, Sendable {
  public let branch: String
  public let restoredHeadSHA: String
  public let restoredLocalChanges: [String]
  public let stashWasRetained: Bool

  public init(
    branch: String,
    restoredHeadSHA: String,
    restoredLocalChanges: [String],
    stashWasRetained: Bool
  ) {
    self.branch = branch
    self.restoredHeadSHA = restoredHeadSHA
    self.restoredLocalChanges = restoredLocalChanges
    self.stashWasRetained = stashWasRetained
  }
}

public enum RepositoryRebaseSyncError: Error, LocalizedError, Hashable, Sendable {
  case missingRepositoryRoot
  case invalidRepository(String)
  case detachedHead
  case branchMismatch(expected: String, actual: String)
  case originMismatch(String)
  case upstreamMismatch(expected: String, actual: String)
  case remoteBranchMissing(String)
  case notDiverged(ahead: Int, behind: Int)
  case operationInProgress(String)
  case unsupportedLocalChanges([String])
  case mergeHistoryRequiresReview
  case snapshotDrift
  case gitFailed(command: String, output: String)
  case invalidRecoveryContext(String)
  case recoveryStashUnavailable(RepositoryRebaseRecoveryContext)
  case rebaseConflict(recovery: RepositoryRebaseRecoveryContext?, paths: [String])
  case stashRestoreConflict(recovery: RepositoryRebaseRecoveryContext, paths: [String])
  case partial(recovery: RepositoryRebaseRecoveryContext?, message: String)

  public var errorDescription: String? {
    switch self {
    case .missingRepositoryRoot: CoreL10n.text("未选择本地仓库。")
    case .invalidRepository(let message): CoreL10n.format("Git 仓库状态无效：%@", message)
    case .detachedHead: CoreL10n.text("当前处于 detached HEAD，不能安全变基。")
    case .branchMismatch(let expected, let actual):
      CoreL10n.format("当前分支 %@ 与目标分支 %@ 不一致。", actual, expected)
    case .originMismatch(let value): CoreL10n.format("origin 与当前站点仓库不匹配：%@", value)
    case .upstreamMismatch(let expected, let actual):
      CoreL10n.format("upstream 必须是 %@，当前为 %@。", expected, actual)
    case .remoteBranchMissing(let branch): CoreL10n.format("远端分支 origin/%@ 不存在。", branch)
    case .notDiverged(let ahead, let behind):
      CoreL10n.format("变基预设仅用于本地与远端已分叉（领先 %lld，落后 %lld）。", Int64(ahead), Int64(behind))
    case .operationInProgress(let operation):
      CoreL10n.format("仓库正在进行 %@，请先完成或中止后再同步。", operation)
    case .unsupportedLocalChanges(let paths):
      CoreL10n.format("存在无法安全封存的本地改动：%@", paths.joined(separator: "、"))
    case .mergeHistoryRequiresReview:
      CoreL10n.text("待同步历史包含合并提交，自动变基可能丢失合并时的修改。请先在 Git 工具中审阅并处理合并历史，本地提交和改动已保留。")
    case .snapshotDrift: CoreL10n.text("审阅后的仓库、远端或本地改动已变化，请重新确认。")
    case .gitFailed(let command, let output):
      CoreL10n.format("Git 命令失败：%@\n%@", command, output)
    case .invalidRecoveryContext(let message): CoreL10n.format("恢复上下文无效：%@", message)
    case .recoveryStashUnavailable(let recovery):
      CoreL10n.format(
        "恢复 stash %@ 不再位于 refs/stash，未执行恢复或删除。",
        String(recovery.stashCommitSHA.prefix(12))
      )
    case .rebaseConflict(let recovery, let paths):
      CoreL10n.format(
        "变基遇到冲突：%@。本地改动尚未恢复%@。",
        paths.joined(separator: "、"),
        stashDescription(recovery?.stashCommitSHA)
      )
    case .stashRestoreConflict(let recovery, let paths):
      CoreL10n.format(
        "变基已完成，恢复本地改动时遇到冲突：%@。恢复 stash %@ 已保留。",
        paths.joined(separator: "、"),
        String(recovery.stashCommitSHA.prefix(12))
      )
    case .partial(let recovery, let message):
      CoreL10n.format("变基同步未完整结束：%@%@", message, stashDescription(recovery?.stashCommitSHA))
    }
  }

  private func stashDescription(_ sha: String?) -> String {
    guard let sha else { return "" }
    return CoreL10n.format("；恢复 stash %@ 已保留", String(sha.prefix(12)))
  }
}
