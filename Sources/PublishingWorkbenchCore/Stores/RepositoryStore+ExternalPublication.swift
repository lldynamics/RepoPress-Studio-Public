import Foundation
import PublishingGitCore

extension RepositoryStore {
  func verifiedRemoteCommitSHAs(profile: SiteProfile) -> Set<String> {
    remotePublicationEvidence.flatMap { $0.profile == profile ? $0.reachableCommitSHAs : nil } ?? []
  }

  func supersededExternalLocalWrites(store: WorkbenchStore) -> Set<UUID> {
    guard let evidence = remotePublicationEvidence, evidence.profile == store.activeProfile else {
      return []
    }
    return ExternalPublicationActionResolution.resolvedIDs(
      records: store.releaseRecords, snapshots: store.deploymentStore.deploymentStatusSnapshots,
      drafts: store.drafts,
      dirtyDraftIDs: Set(
        store.drafts.filter { store.draftBodyEditorBuffer(for: $0.id).isDirty }.map(\.id)),
      evidence: evidence)
  }

  /// Reconciles an external push without writing the worktree or publishing again.
  func reconcileExternalPublications(store: WorkbenchStore, profile: SiteProfile) async {
    guard !store.isSafeMode, store.activeProfile == profile else { return }
    let drafts = store.drafts.filter {
      $0.belongs(toSiteProfileID: profile.id) && !$0.draft && $0.visibility == .public
        && $0.status != .published && !store.draftBodyEditorBuffer(for: $0.id).isDirty
    }
    let tokenStore = repositoryTokenStore
    let remoteService = remoteRepositoryPublishService
    let commits = localRepositoryRecentCommits.map(\.sha)
    let outcome = await Task.detached(priority: .utility) {
      let service = RepositoryRemotePublicationEvidenceService()
      guard
        let evidence = try? await service.verifyAvailableRemote(
          profile: profile, suppliedCommitSHAs: commits, tokenStore: tokenStore,
          remoteService: remoteService)
      else {
        return nil
          as (RepositoryRemotePublicationEvidence, [RepositoryWorktreeArticleVerificationTarget])?
      }
      let targets = drafts.compactMap { draft -> RepositoryWorktreeArticleVerificationTarget? in
        guard let path = draft.repositoryPath?.normalizedRelativePath(),
          profile.markdownPath(for: draft) == path,
          draft.repositoryBinding?.identity == DraftRepositoryIdentity(profile: profile),
          let blob = try? service.readUTF8Blob(path: path, from: evidence),
          ArticleDraft.repositoryDocumentDigest(blob.utf8)
            == draft.renderedRepositoryContentDigest(profile: profile),
          let local = try? BoundedFileReader.utf8String(
            at: evidence.root.appendingPathComponent(path), maximumByteCount: blob.utf8.utf8.count),
          local == blob.utf8
        else { return nil }
        let publicPath = SiteArticleURLResolver().relativeWebPath(
          from: path, profile: profile, permalink: draft.permalink)
        return RepositoryWorktreeArticleVerificationTarget(
          draftID: draft.id, title: draft.title, summary: draft.summary,
          coverAltText: draft.attachments.first(where: { $0.id == draft.coverAttachmentID })?
            .altText,
          markdownPath: path, publicPath: publicPath,
          publicURLText: DeploymentStatusService().publicArticleURL(
            profile: profile, publicPath: publicPath),
          sourceDocumentDigest: ArticleDraft.repositoryDocumentDigest(blob.utf8),
          repositoryBlobOID: blob.blobOID)
      }
      return (evidence, targets)
    }.value
    guard !Task.isCancelled, store.activeProfile == profile,
      let (evidence, targets) = outcome
    else { return }
    remotePublicationEvidence = evidence
    for target in targets {
      let matches = await Task.detached(priority: .utility) {
        guard
          let local = try? BoundedFileReader.utf8String(
            at: evidence.root.appendingPathComponent(target.markdownPath),
            maximumByteCount: 16 * 1_024 * 1_024)
        else { return false }
        return ArticleDraft.repositoryDocumentDigest(local) == target.sourceDocumentDigest
      }.value
      guard !Task.isCancelled, store.activeProfile == profile, matches,
        let original = drafts.first(where: { $0.id == target.draftID }),
        store.drafts.first(where: { $0.id == target.draftID }) == original,
        !store.draftBodyEditorBuffer(for: target.draftID).isDirty
      else { continue }
      store.recordConfirmedWorktreePush(
        RepositoryWorktreePublishResult(
          commitSHA: evidence.remoteSHA, branch: evidence.branch, pushed: true,
          remoteCommitSHA: evidence.remoteSHA, committedPaths: [target.markdownPath]),
        profile: profile, article: target, trackingRequested: true)
    }
  }
}

extension DeploymentStore {
  public func activeProfileReleaseLedger(store: WorkbenchStore) -> ReleaseLedger {
    let activeRecords = activeProfileReleaseRecords(store: store)
    return releaseLedgerService.ledger(
      releaseRecords: activeRecords,
      deploymentStatusSnapshots: activeProfileDeploymentStatusSnapshots(for: activeRecords),
      repositoryHistory: store.localRepositoryReleaseHistory,
      repositoryProfile: store.activeProfile,
      remoteCommitSHAs: store.repositoryStore.verifiedRemoteCommitSHAs(
        profile: store.activeProfile),
      supersededLocalWriteIDs: store.repositoryStore.supersededExternalLocalWrites(store: store)
    )
  }
  func activeProfileDeploymentStatusSnapshots(
    for activeRecords: [ReleaseRecord]
  ) -> [UUID: DeploymentStatusSnapshot] {
    let activeRecordIDs = Set(activeRecords.map(\.id))
    return deploymentStatusSnapshots.filter { activeRecordIDs.contains($0.key) }
  }

  public func releaseLedger(store: WorkbenchStore) -> ReleaseLedger {
    releaseLedgerService.ledger(
      releaseRecords: store.releaseRecords,
      deploymentStatusSnapshots: deploymentStatusSnapshots,
      supersededLocalWriteIDs: store.repositoryStore.supersededExternalLocalWrites(store: store)
    )
  }

}
