import Foundation

/// Retires obsolete actions for an article's currently verified edition. This
/// does not claim that an older local write's bytes or unknown branch were published.
enum ExternalPublicationActionResolution {
  static func resolvedIDs(
    records: [ReleaseRecord], snapshots: [UUID: DeploymentStatusSnapshot],
    drafts: [ArticleDraft], dirtyDraftIDs: Set<UUID>,
    evidence: RepositoryRemotePublicationEvidence
  ) -> Set<UUID> {
    let profile = evidence.profile
    let identity = DraftRepositoryIdentity(profile: profile)
    let verified = records.filter { record in
      guard record.kind == .remoteDirectCommit, record.siteProfileID == profile.id,
        record.commitSHA == evidence.remoteSHA,
        record.repositoryProvider == profile.repositoryProvider,
        record.repositoryBaseURL == profile.repositoryBaseURL,
        record.repoOwner == profile.repoOwner, record.repoName == profile.repoName,
        record.branchName == profile.branch, record.targetBranch == profile.branch,
        let request = record.articlePublishTrackingRequest,
        request.target == ArticlePublishTrackingRequest.Target(profile: profile),
        let cutoff = record.localWriteResolutionCutoff, cutoff <= request.startedAt,
        cutoff <= record.createdAt,
        let snapshot = snapshots[record.id], snapshot.checkedAt >= cutoff,
        record.articleVerificationTargets.count == 1,
        let target = record.articleVerificationTargets.first,
        snapshot.verifiesArticle(target, in: record),
        let draft = drafts.first(where: { $0.id == target.draftID }),
        !dirtyDraftIDs.contains(draft.id), !draft.draft, draft.visibility == .public,
        draft.belongs(toSiteProfileID: profile.id), draft.repositoryBinding?.identity == identity,
        draft.repositoryPath == target.markdownPath,
        draft.renderedRepositoryContentDigest(profile: profile) == target.sourceDocumentDigest
      else { return false }
      return true
    }
    return Set(
      records.filter { local in
        guard local.kind == .localWrite, local.siteProfileID == profile.id,
          local.repositoryProvider == profile.repositoryProvider,
          local.repositoryBaseURL == profile.repositoryBaseURL,
          local.repoOwner == profile.repoOwner, local.repoName == profile.repoName,
          local.branchName == nil || local.branchName == profile.branch,
          let path = local.markdownPath, Set(local.changedPaths) == [path]
        else { return false }
        return verified.contains { remote in
          guard let cutoff = remote.localWriteResolutionCutoff else { return false }
          return local.createdAt <= cutoff && local.draftID == remote.draftID
            && local.markdownPath == remote.markdownPath
        }
      }.map(\.id))
  }
}
