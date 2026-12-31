import Foundation

extension WorkbenchStore {
  static func mergedRecoveryRecords(from records: [DraftRecoveryRecord]) -> [UUID:
    DraftRecoveryRecord]
  {
    Dictionary(
      records.map { ($0.draftID, $0) },
      uniquingKeysWith: { lhs, rhs in
        lhs.capturedAt >= rhs.capturedAt ? lhs : rhs
      }
    )
  }

  func recordDraftRecovery(for draft: ArticleDraft, bodyMarkdown: String) {
    if let existing = draftRecoveryRecords[draft.id],
      pendingDraftRecoveries.contains(where: { $0.draftID == draft.id })
    {
      if existing.matchesRecoveredBody(bodyMarkdown) {
        // The editor has adopted the pending text. Retire the old panel row
        // without treating the next keystroke as a second recovery conflict.
        pendingDraftRecoveries.removeAll { $0.draftID == draft.id }
      } else if !materializePendingRecoveryBeforeEditing(existing) {
        return
      }
    }

    // An undo may return to an in-memory body that is still waiting for its
    // primary save. Keep that body recoverable until a durable checkpoint.
    guard
      !DraftMarkdownSnapshot.sameSource(bodyMarkdown, draft.bodyMarkdown)
        || persistenceStore.hasUnsavedChanges
    else {
      removeDraftRecovery(draftID: draft.id, persistImmediately: false)
      return
    }

    draftRecoveryRecords[draft.id] = DraftRecoveryRecord(
      draft: draft,
      recoveredBodyMarkdown: bodyMarkdown
    )
    scheduleDraftRecoveryJournalWrite()
  }

  @discardableResult
  public func restoreDraftRecovery(_ record: DraftRecoveryRecord) -> Bool {
    // A panel may remain open while another window replaces this draft's journal entry.
    guard let currentRecord = draftRecoveryRecords[record.draftID], currentRecord == record else {
      return false
    }

    if let currentIndex = publishingStore.documents.draftIndex(for: currentRecord.draftID) {
      let currentDraft = drafts[currentIndex]
      let buffer = draftBodyEditorBuffer(for: currentRecord.draftID)
      if buffer.isDirty, !currentRecord.matchesRecoveredBody(buffer.bodyMarkdown) {
        // A previous attempt to save the deferred copy may have failed.
        // Preserve both versions without replacing or committing the live buffer.
        guard materializePendingRecoveryBeforeEditing(currentRecord) else { return false }
        recordDraftRecovery(for: currentDraft, bodyMarkdown: buffer.bodyMarkdown)
        return flushDraftRecoveryJournal(pruningResolvedRecords: false)
      }
      if currentRecord.matchesRecoveredBody(currentDraft.bodyMarkdown) {
        synchronizeRecoveredDraftBodyEditorBuffer(with: currentDraft)
        guard persistRestoredDraftBeforeRemovingRecovery() else { return false }
        removeDraftRecovery(draftID: currentRecord.draftID, persistImmediately: true)
        return true
      }

      if DraftMarkdownSnapshot.sameSource(
        currentDraft.bodyMarkdown, currentRecord.baselineBodyMarkdown)
      {
        var restored = currentDraft
        restored.bodyMarkdown = currentRecord.recoveredBodyMarkdown
        publishingStore.updateDraft(restored, store: self)
        synchronizeRecoveredDraftBodyEditorBuffer(with: restored)
        guard persistRestoredDraftBeforeRemovingRecovery() else { return false }
        removeDraftRecovery(draftID: currentRecord.draftID, persistImmediately: true)
        return true
      }

      let previousSelectedDraftID = selectedDraftID
      let recoveredCopy = makeRecoveredDraft(
        from: currentRecord,
        titleSuffix: CoreL10n.text("（恢复副本）")
      )
      publishingStore.drafts.insert(recoveredCopy, at: 0)
      _ = publishingStore.focusDraft(recoveredCopy.id, section: .writing, store: self)
      guard persistRestoredDraftBeforeRemovingRecovery() else {
        publishingStore.drafts.removeAll { $0.id == recoveredCopy.id }
        if let previousSelectedDraftID {
          _ = publishingStore.focusDraft(previousSelectedDraftID, section: .writing, store: self)
        }
        return false
      }
      removeDraftRecovery(draftID: currentRecord.draftID, persistImmediately: true)
      return true
    }

    let previousSelectedDraftID = selectedDraftID
    let recoveredDraft = makeRecoveredDraft(
      from: currentRecord,
      titleSuffix: CoreL10n.text("（恢复草稿）")
    )
    publishingStore.drafts.insert(recoveredDraft, at: 0)
    _ = publishingStore.focusDraft(recoveredDraft.id, section: .writing, store: self)
    guard persistRestoredDraftBeforeRemovingRecovery() else {
      publishingStore.drafts.removeAll { $0.id == recoveredDraft.id }
      if let previousSelectedDraftID {
        _ = publishingStore.focusDraft(previousSelectedDraftID, section: .writing, store: self)
      }
      return false
    }
    removeDraftRecovery(draftID: currentRecord.draftID, persistImmediately: true)
    return true
  }

  public func discardDraftRecovery(_ record: DraftRecoveryRecord) {
    guard draftRecoveryRecords[record.draftID] == record else { return }
    // Discarding one entry says nothing about whether other drafts reached disk.
    flushDraftRecoveryJournal(pruningResolvedRecords: false, discarding: record.draftID)
  }

  private func removeDraftRecovery(draftID: UUID, persistImmediately: Bool) {
    guard draftRecoveryRecords.removeValue(forKey: draftID) != nil else { return }
    refreshPendingDraftRecoveries()
    if persistImmediately {
      flushDraftRecoveryJournal(pruningResolvedRecords: false)
    } else {
      scheduleDraftRecoveryJournalWrite()
    }
  }

  private func persistRestoredDraftBeforeRemovingRecovery() -> Bool {
    persistenceStore.markUnsavedChanges()
    let didPersist = persistenceStore.flush(
      snapshot: persistenceStore.persistence.snapshot(from: self)
    )
    return didPersist && !persistenceStore.isRecoveryWriteProtected
  }

  private func materializePendingRecoveryBeforeEditing(
    _ record: DraftRecoveryRecord
  ) -> Bool {
    let recoveredCopy = makeRecoveredDraft(
      from: record,
      titleSuffix: CoreL10n.text("（恢复副本）")
    )
    publishingStore.drafts.insert(recoveredCopy, at: 0)
    persistenceStore.markUnsavedChanges()
    let didPersist = persistenceStore.flush(
      snapshot: persistenceStore.persistence.snapshot(from: self)
    )
    guard didPersist, !persistenceStore.isRecoveryWriteProtected else {
      publishingStore.drafts.removeAll { $0.id == recoveredCopy.id }
      return false
    }

    draftRecoveryRecords.removeValue(forKey: record.draftID)
    refreshPendingDraftRecoveries()
    scheduleDraftRecoveryJournalWrite()
    return true
  }

  private func makeRecoveredDraft(
    from record: DraftRecoveryRecord,
    titleSuffix: String
  ) -> ArticleDraft {
    var recoveredDraft = record.makeDraft()
    let referencedProfileExists: Bool
    switch recoveredDraft.scope {
    case .site(let profileID):
      referencedProfileExists = profiles.contains { $0.id == profileID }
    case .general:
      referencedProfileExists = profiles.contains { $0.id == recoveredDraft.siteProfileID }
    }
    if !referencedProfileExists {
      // Keep the original recovery record intact while Profile deletion can
      // still be undone. If the user restores first, use the active Profile
      // only as an editing context and remove every repository binding.
      recoveredDraft.assignToGeneralDraft(editingProfileID: activeProfileID)
    }
    recoveredDraft.title = "\(record.title)\(titleSuffix)"
    recoveredDraft.detachFromRepository()
    return recoveredDraft
  }

  func refreshPendingDraftRecoveries() {
    let next = draftRecoveryRecords.values
      .filter { record in
        if let buffer = publishingStore.draftBodyEditorBuffers[record.draftID],
          buffer.isDirty, record.matchesRecoveredBody(buffer.bodyMarkdown)
        {
          return false
        }
        return !record.matchesRecoveredBody(draft(for: record.draftID)?.bodyMarkdown)
      }
      .sorted { $0.capturedAt > $1.capturedAt }
    guard next != pendingDraftRecoveries else { return }
    pendingDraftRecoveries = next
  }
}
