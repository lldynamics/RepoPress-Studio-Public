import Foundation

package struct MetadataBatchReview {
  package var unavailable: [UUID] = []
  package var conflicts: [UUID] = []
}

extension WorkbenchStore {
  /// Recheck the same visibility rules for the candidates menu, the preview
  /// and the final write, including when a second window changes site or mask.
  package func metadataBatchCandidates(in ids: Set<UUID>) -> [ArticleDraft] {
    let knownProfileIDs = Set(profiles.map(\.id))
    return drafts.filter {
      ids.contains($0.id) && knownProfileIDs.contains($0.siteProfileID)
        && ($0.isGeneralDraft || $0.belongs(toSiteProfileID: activeProfileID))
        && !privateContentDisplay(for: $0).isMasked
    }
  }

  package func reviewMetadataBatch(_ plan: MetadataBatchMaintenancePlan) -> MetadataBatchReview {
    let previews = plan.applicablePreviews
    let ids = Set(previews.map(\.documentID))
    let candidates = metadataBatchCandidates(in: ids)
    return reviewMetadataBatch(
      previews, field: plan.field,
      currentByID: Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) }))
  }

  private func reviewMetadataBatch(
    _ previews: [MetadataBatchMaintenancePreview], field: MetadataBatchMaintenanceField,
    currentByID: [UUID: ArticleDraft]
  ) -> MetadataBatchReview {
    let service = MetadataBatchMaintenanceService()
    var review = MetadataBatchReview()
    for preview in previews {
      guard let current = currentByID[preview.documentID],
        current.siteProfileID == preview.siteProfileID, current.scope == preview.scope
      else {
        review.unavailable.append(preview.documentID)
        continue
      }
      if service.values(for: current, field: field) != preview.originalValues {
        review.conflicts.append(preview.documentID)
      }
    }
    return review
  }

  /// Applies a frozen metadata-only plan after re-reading every affected field.
  /// A conflict in any selected article rejects the batch before versions or
  /// writes are created; callers must create a fresh preview.
  @discardableResult
  public func applyMetadataBatchMaintenance(
    _ plan: MetadataBatchMaintenancePlan,
    selectedDraftIDs: Set<UUID>
  ) -> MetadataBatchMaintenanceApplyOutcome {
    let previews = plan.applicablePreviews.filter { selectedDraftIDs.contains($0.documentID) }
    guard !previews.isEmpty else { return .noChanges }

    // Do not mix this batch with a prior unsaved workspace state. In
    // particular, versions are meaningful only after their baseline has been
    // synchronously committed.
    guard flushPendingChanges() else { return .preflightPersistenceFailed }

    let currentByID = Dictionary(
      uniqueKeysWithValues: metadataBatchCandidates(in: selectedDraftIDs).map { ($0.id, $0) })
    let review = reviewMetadataBatch(previews, field: plan.field, currentByID: currentByID)
    guard review.unavailable.isEmpty else { return .unavailable(review.unavailable) }
    guard review.conflicts.isEmpty else { return .conflicts(review.conflicts) }

    var updatedByID: [UUID: ArticleDraft] = [:]
    for preview in previews {
      guard let original = currentByID[preview.documentID] else {
        return .unavailable([preview.documentID])
      }
      var draft = original
      switch plan.field {
      case .tags: draft.tags = preview.proposedValues
      case .categories: draft.categories = preview.proposedValues
      }
      draft.markUpdated(replacing: original)
      updatedByID[draft.id] = draft
    }
    let changedIDs = Set(updatedByID.keys)

    guard let versionCount = prepareRetainedBatchRecoveryVersions(for: changedIDs) else {
      return .insufficientRecoveryVersions
    }
    guard flushPendingChanges() else { return .recoveryVersionPersistenceFailed }

    publishingStore.drafts = publishingStore.drafts.map { updatedByID[$0.id] ?? $0 }
    for draft in publishingStore.drafts where changedIDs.contains(draft.id) {
      // Metadata mutation deliberately leaves a dirty body buffer untouched.
      scheduleSiteDraftFileAutosave(for: draft)
    }
    invalidateDraftDerivedCaches()
    refreshPreflightForSelection()
    // Direct collection replacement deliberately bypasses PublishingStore's
    // normal autosave hook. Schedule a snapshot before the forced flush.
    save()

    guard flushPendingChanges() else {
      // Do not restore an old draft array here: some site Markdown files may
      // already have been written, and replacing whole drafts could erase a
      // newer repository binding. The synchronously persisted recovery version
      // remains the only safe, explicit recovery path.
      return .persistenceFailed(recoveryVersionCount: versionCount)
    }
    return .applied(changedCount: changedIDs.count, versionCount: versionCount)
  }
}
