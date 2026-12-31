import Foundation
import PublishingWorkbenchCore

enum RepositoryWorktreePublishConfirmationPresentationPolicy {
  /// This is only a presentation choice. The original confirmation, including
  /// the snapshot and execution policy, still goes through the full Git gate.
  @MainActor
  static func compactUpdate(
    for confirmation: RepositoryWorktreePublishConfirmation,
    target: WorkspacePublishSession.Target, clearedDraftFlag: Bool, store: WorkbenchStore
  ) -> CompactArticleUpdate? {
    let snapshot = confirmation.snapshot
    guard case .article(let id) = target, !clearedDraftFlag,
      let draft = store.draft(for: id), !draft.draft, draft.visibility == .public,
      draft.belongs(toSiteProfileID: store.activeProfileID),
      let article = confirmation.articleVerificationTarget, article.draftID == id,
      let pathScope = confirmation.pathScope, pathScope.contains(article.markdownPath),
      snapshot.outgoingHistory == nil, !snapshot.headSHA.isEmpty,
      snapshot.remoteBranchSHA == snapshot.headSHA,
      snapshot.entries.count == 1, let entry = snapshot.entries.first,
      entry.kind == .modified, entry.sourcePath == nil, entry.path == article.markdownPath,
      !store.activeProfile.isPrivateContentPath(entry.path.lowercased()),
      entry.mode == "100644", let blob = entry.blobOID, !blob.isEmpty,
      article.repositoryBlobOID == blob, article.sourceDocumentDigest?.isEmpty == false,
      confirmation.safetyReport.diagnostics.isEmpty,
      confirmation.articlePreflightIssues.allSatisfy({ $0.severity == .info }),
      let preflight = confirmation.sitePreflightResult, preflight.outcome == .passed,
      preflight.authorizationRequest == nil,
      confirmation.executionPolicy == store.activeProfile.gitExecutionPolicy,
      !preflight.diagnostics.contains(where: {
        $0.range(
          of: #"(?i)\b(warn(ing)?s?|error|fatal)\b|警告|告警|错误"#, options: .regularExpression
        ) != nil
      }),
      RepositoryWorktreeFileReview.isComplete(
        entries: snapshot.entries, reviews: confirmation.fileReviews),
      let review = confirmation.fileReviews.first, review.imageData == nil,
      let firstHunk = review.patch.range(of: "\n@@ ")
    else { return nil }

    // A checked-in site draft or an untracked new article is not an update.
    // Worktree pushes keep their publication evidence on the release record.
    let previous = ArticlePublicationStatusPresentation.latestRecord(
      draftID: id, profile: store.activeProfile, records: store.releaseRecords)
    guard
      draft.articleState == .published
        || previous?.articleVerificationTargets.contains(where: {
          $0.draftID == id && $0.markdownPath == entry.path
        }) == true
    else { return nil }
    let header = review.patch[..<firstHunk.lowerBound]
    guard !header.contains("\nold mode "), !header.contains("\nnew mode ") else { return nil }
    let body = review.patch[review.patch.index(after: firstHunk.lowerBound)...]
    let diff = RepositoryDiffPresentation.parse(String(body), hunksOnly: true)
    guard diff.addedCount > 0 || diff.removedCount > 0 else { return nil }
    return CompactArticleUpdate(
      profileID: store.activeProfileID, draftID: id, site: store.activeProfile.name,
      title: article.title, path: entry.path, branch: snapshot.branch, diff: diff)
  }

  static func blockingIssues(from issues: [PreflightIssue]) -> [PreflightIssue] {
    issues.filter { PublishCheckClassification.classify($0) == .blocking || $0.severity == .error }
  }

  static func warningIssues(from issues: [PreflightIssue]) -> [PreflightIssue] {
    issues.filter { PublishCheckClassification.classify($0) == .warning }
  }

  static func optionalIssues(from issues: [PreflightIssue]) -> [PreflightIssue] {
    issues.filter { PublishCheckClassification.classify($0) == .optionalOptimization }
  }

  static func isFailed(_ result: RepositoryPublishPreflightResult?) -> Bool {
    guard let result else { return false }
    if case .failed = result.outcome { return true }
    return false
  }

  static func isSkipped(_ result: RepositoryPublishPreflightResult?) -> Bool {
    guard let result else { return false }
    if case .skipped = result.outcome { return true }
    return false
  }

  static func requiresAcknowledgement(
    safetyWarningCount: Int,
    articleWarningCount: Int,
    sitePreflight: RepositoryPublishPreflightResult?
  ) -> Bool {
    safetyWarningCount > 0 || articleWarningCount > 0 || isFailed(sitePreflight)
  }

  static func canConfirm(
    isPublishing: Bool,
    isReviewComplete: Bool,
    requiresAcknowledgement: Bool,
    acknowledgementGiven: Bool,
    historyReviewComplete: Bool = true,
    historyAcknowledgementGiven: Bool = true,
    hasBlockingIssue: Bool = false
  ) -> Bool {
    !hasBlockingIssue && !isPublishing && isReviewComplete && historyReviewComplete
      && historyAcknowledgementGiven
      && (!requiresAcknowledgement || acknowledgementGiven)
  }
}
