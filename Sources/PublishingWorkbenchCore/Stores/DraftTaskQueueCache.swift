import Foundation

/// Retain preflight projections only for the current list selection.
@MainActor
final class DraftTaskQueueCache {
  private var states: [UUID: DraftTaskQueueState] = [:]

  func invalidateAll() { states.removeAll() }
  func invalidate(_ draftID: UUID) { states.removeValue(forKey: draftID) }

  /// The home view shows existing issues only. A cache miss here must not
  /// start a preflight or a site-wide link audit.
  func cachedState(for draft: ArticleDraft, profileID: UUID) -> DraftTaskQueueState? {
    guard let state = states[draft.id], state.signature.profileID == profileID,
      state.signature.updatedAt == draft.updatedAt, state.signature.isPrivate == draft.isPrivate
    else { return nil }
    return state
  }

  func project(_ drafts: [ArticleDraft], store: WorkbenchStore) -> [UUID: DraftTaskQueueState] {
    let imageIssueCounts = Dictionary(
      uniqueKeysWithValues: (store.cachedImageWorkbenchSiteSummary?.draftSummaries ?? []).map {
        summary in
        (summary.draftID, summary.issueCount)
      }
    )
    let repositoryReadinessFingerprint = [
      store.repositoryReport?.rootPath ?? "",
      store.repositoryReport?.statusTitle ?? "",
      store.repositoryReport?.syncStatusTitle ?? "",
      "\(store.repositoryReport?.changedFiles.count ?? 0)",
      "\(store.repositoryReport?.remoteChangedFiles.count ?? 0)",
    ].joined(separator: "|")
    // Callers may deliberately retain list-rendered snapshots while body
    // autosave keeps the list boundary silent. Treat the argument as an
    // identity selection and always evaluate current store values so a later
    // user-triggered "check failed" filter cannot inspect stale Markdown.
    let draftIDs = Set(drafts.map(\.id))
    let currentDrafts = store.drafts.filter { draftIDs.contains($0.id) }
    let preflightDrafts = store.drafts.filter { $0.belongs(toSiteProfileID: store.activeProfileID) }
    let preflightDuplicateIndex = PreflightDuplicateIndex(
      drafts: preflightDrafts,
      profile: store.activeProfile
    )
    let linkAuditReport = store.cachedSiteLinkAuditReport(
      drafts: preflightDrafts,
      profile: store.activeProfile
    )
    if linkAuditReport == nil {
      store.scheduleSiteLinkAuditSnapshotRefresh(
        drafts: preflightDrafts,
        profile: store.activeProfile
      )
    }
    states = states.filter { draftIDs.contains($0.key) }

    return Dictionary(
      uniqueKeysWithValues: currentDrafts.map { draft in
        let imageIssueCount = imageIssueCounts[draft.id] ?? 0
        let signature = DraftTaskQueueState.Signature(
          draft: draft,
          profileID: store.activeProfileID,
          imageIssueCount: imageIssueCount,
          repositoryReadinessFingerprint: repositoryReadinessFingerprint
        )
        if let cached = states[draft.id], cached.signature == signature {
          return (draft.id, cached)
        }

        let preflightIssues: [PreflightIssue]
        if let linkAuditReport {
          preflightIssues = store.publishingStore.preflightIssues(
            for: draft,
            includeRepositoryReadiness: true,
            allDrafts: preflightDrafts,
            duplicateIndex: preflightDuplicateIndex,
            linkAuditReport: linkAuditReport,
            store: store
          )
        } else {
          // The list deliberately consumes completed link snapshots only. A
          // cache miss has already scheduled the shared audit above; until it
          // completes, retain the inexpensive local preflight projection.
          preflightIssues = store.publishingStore.preflightService.run(
            draft: draft,
            allDrafts: preflightDrafts,
            profile: store.profile(for: draft),
            repositoryReport: store.repositoryReport(for: draft),
            includeRepositoryReadiness: true,
            duplicateIndex: preflightDuplicateIndex
          )
        }
        let state = DraftTaskQueueState(
          draftID: draft.id,
          signature: signature,
          preflightIssues: preflightIssues,
          hasImageIssues: imageIssueCount > 0
        )
        states[draft.id] = state
        return (draft.id, state)
      }
    )
  }
}
