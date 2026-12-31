import Foundation

/// Uses complete snapshots (except edit timestamps) so recovery coverage cannot
/// be inferred from a count that stays constant at the retention limit.
enum BatchRecoveryCoverage {
  static func count(drafts: [ArticleDraft], versions: [DraftVersionSnapshot]) -> Int {
    let byDraft = Dictionary(grouping: versions, by: \.draftID)
    return drafts.count { draft in
      byDraft[draft.id]?.contains {
        DraftLifecycleService.draftsHaveEquivalentContent(draft, $0.draft)
      } == true
    }
  }
}

extension WorkbenchStore {
  /// In-memory edits have no external files to recheck after saving the versions.
  func applyReviewedDraftBatch(_ updates: [UUID: ArticleDraft]) -> Bool {
    applyReviewedDraftBatch(updates, revalidate: {})
  }

  /// Returns nil without changing the retained version collection if its limit
  /// would evict any article's recovery point before this batch starts.
  func prepareRetainedBatchRecoveryVersions(for draftIDs: Set<UUID>) -> Int? {
    guard let versions = retainedRecoveryVersions(for: draftIDs) else { return nil }
    publishingStore.draftVersions = versions
    save()
    return draftIDs.count
  }

  /// Commit the recovery state before a multi-editor change. Failed checkpoints
  /// must not publish speculative history or flush unrelated project files.
  public func checkpointBatchRecoveryVersions(for draftIDs: Set<UUID>) -> Bool {
    guard acceptsDraftEditorWrites, !draftIDs.isEmpty,
      let versions = retainedRecoveryVersions(for: draftIDs)
    else { return false }
    return commitVersionHistory(versions)
  }

  /// Keep the previous collection visible until the persistence layer accepts
  /// this exact candidate, including any evictions caused by a retention limit.
  func commitVersionHistory(_ versions: [DraftVersionSnapshot]) -> Bool {
    guard acceptsDraftEditorWrites else { return false }
    var input = persistenceStore.persistence.snapshotInput(from: self)
    input.draftVersions = versions
    let hadUnsavedChanges = persistenceStore.hasUnsavedChanges
    persistenceStore.markUnsavedChanges()
    guard persistenceStore.flush(input: input), !isPersistenceRecoveryWriteProtected else {
      if hadUnsavedChanges {
        persistenceStore.resumeAutosaveAfterFailedCommit(input: { [weak self] in
          guard let self else { return nil }
          return self.persistenceStore.persistence.snapshotInput(from: self)
        })
      }
      return false
    }
    publishingStore.draftVersions = versions
    return true
  }

  private func retainedRecoveryVersions(for draftIDs: Set<UUID>) -> [DraftVersionSnapshot]? {
    guard draftIDs.count <= DraftLifecycleService.maximumTotalVersions else { return nil }
    for id in draftIDs { flushDraftBodyEditorBuffer(for: id) }
    let originals = drafts.filter { draftIDs.contains($0.id) }
    guard originals.count == draftIDs.count, Set(originals.map(\.id)) == draftIDs else {
      return nil
    }
    let batch = publishingStore.draftLifecycleService.recordingBatch(
      of: originals, in: draftVersions)
    guard
      BatchRecoveryCoverage.count(drafts: originals, versions: batch.versions) == originals.count
    else { return nil }
    return batch.versions
  }
}
