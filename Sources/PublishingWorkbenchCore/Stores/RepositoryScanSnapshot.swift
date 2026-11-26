import Foundation
import PublishingCoreSupport
import PublishingGitCore
import PublishingSyncCore

struct RepositoryScanSnapshot: Sendable {
  var report: RepositoryScanReport
  var branches: [RepositoryBranch]
  var recentCommits: [RepositoryCommitInfo]
  var releaseHistory: RepositoryReleaseHistorySnapshot
  var mergeConflictSession: RepositoryMergeConflictSession
  var rebaseRecoveryContext: RepositoryRebaseRecoveryContext?
  var rebaseRecoveryDiagnostic: String?

  /// Builds the snapshot on the caller's worker task after any previous scan has exited.
  static func scan(
    profile: SiteProfile,
    repositoryService: LocalRepositoryService,
    recoveryArchiveDirectoryURL: URL
  ) -> RepositoryScanSnapshot? {
    guard !Task.isCancelled else { return nil }
    let report = repositoryService.scan(
      profile: profile,
      cancellationCheck: {
        withUnsafeCurrentTask { $0?.isCancelled == true }
      }
    )
    guard !Task.isCancelled else { return nil }
    var mergeConflictSession = repositoryService.mergeConflictSession(profile: profile)
    mergeConflictSession.operationLifecycle = repositoryService.operationLifecycle(
      profile: profile)
    guard !Task.isCancelled else { return nil }
    let rebaseRecoveryContext: RepositoryRebaseRecoveryContext?
    let rebaseRecoveryDiagnostic: String?
    do {
      let candidate = try RepositoryRebaseRecoveryStore(
        recoveryArchiveDirectoryURL: recoveryArchiveDirectoryURL
      ).load(profileID: profile.id)
      if let candidate,
        let rootURL = profile.localRepositoryRootURL,
        candidate.repositoryRoot == rootURL.standardizedFileURL.path,
        candidate.branch == profile.branch.trimmedForPublishing
      {
        rebaseRecoveryContext = candidate
        rebaseRecoveryDiagnostic = nil
      } else if candidate != nil {
        rebaseRecoveryContext = nil
        rebaseRecoveryDiagnostic = CoreL10n.text(
          "变基恢复记录与当前仓库或分支不匹配，已停止自动恢复。"
        )
      } else {
        rebaseRecoveryContext = nil
        rebaseRecoveryDiagnostic = nil
      }
    } catch {
      rebaseRecoveryContext = nil
      rebaseRecoveryDiagnostic = CoreL10n.format(
        "无法读取变基恢复记录：%@",
        error.localizedDescription
      )
    }
    guard !Task.isCancelled else { return nil }
    let branches = repositoryService.localBranches(profile: profile)
    guard !Task.isCancelled else { return nil }
    let releaseHistory = repositoryService.releaseHistory(profile: profile)
    guard !Task.isCancelled else { return nil }
    return RepositoryScanSnapshot(
      report: report,
      branches: branches,
      recentCommits: releaseHistory.commits,
      releaseHistory: releaseHistory,
      mergeConflictSession: mergeConflictSession,
      rebaseRecoveryContext: rebaseRecoveryContext,
      rebaseRecoveryDiagnostic: rebaseRecoveryDiagnostic
    )
  }
}
