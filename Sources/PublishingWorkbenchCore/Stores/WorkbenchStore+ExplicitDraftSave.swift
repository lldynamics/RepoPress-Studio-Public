import Foundation

extension WorkbenchStore {
  @discardableResult
  func applyImageBatchDraftUpdates(_ updates: [UUID: ArticleDraft]) -> Bool {
    applyReviewedDraftBatch(updates)
  }

  /// Mutations from a secondary editor must not enter during recovery or shutdown.
  public var acceptsDraftEditorWrites: Bool {
    !isPreparingSafeTermination && !isRetryingProjectFileWrites
      && !persistenceStore.isRecoveryWriteProtected
  }

  /// Commits one editor buffer and only that draft's already-bound file writes.
  /// Other drafts retain their queued tasks, failures, and unsaved editor text.
  @discardableResult
  public func saveDraftImmediately(draftID: UUID) -> Bool {
    saveDraftImmediately(draftID: draftID, restoring: nil)
  }

  func saveDraftImmediately(draftID: UUID, restoring applied: AppliedDraftPromotion?) -> Bool {
    guard prepareExplicitDraftSave(draftID: draftID) else { return false }
    let siteFilesSucceeded = flushPendingSiteDraftFileWrites(
      targetDraftID: draftID, restoring: applied)
    let snapshotSucceeded =
      persistenceStore.flush(
        input: persistenceStore.persistence.snapshotInput(from: self)
      ) && !persistenceStore.isRecoveryWriteProtected
    return finishExplicitDraftSave(
      siteFilesSucceeded: siteFilesSucceeded, snapshotSucceeded: snapshotSucceeded)
  }

  /// The bound article file is scoped to this command; the much larger
  /// workspace checkpoint is prepared and committed away from MainActor.
  @discardableResult
  public func saveDraft(draftID: UUID) async -> Bool {
    guard !Task.isCancelled else { return false }
    if siteDraftFileWritesInProgress.contains(draftID) {
      await waitForPendingSiteDraftFileWrites(draftIDs: [draftID])
      guard !Task.isCancelled else { return false }
    }
    guard prepareExplicitDraftSave(draftID: draftID),
      let savedDraft = draft(for: draftID)
    else { return false }
    let savedBufferRevision = draftBodyEditorBuffer(for: draftID).revision
    let siteFilesSucceeded: Bool
    if savedDraft.repositoryPath?.nilIfEmpty != nil, !savedDraft.isGeneralDraft {
      switch siteDraftFileSaveStates[draftID] {
      case .pending, .failed:
        siteDraftFileFlushFailureIDs.remove(draftID)
        siteDraftFileSaveFailures[draftID] = nil
        scheduleSiteDraftFileAutosave(for: savedDraft, immediate: true)
        await waitForPendingSiteDraftFileWrites(draftIDs: [draftID])
        if case .saved = siteDraftFileSaveStates[draftID] {
          siteFilesSucceeded = true
        } else {
          siteDraftFileFlushFailureIDs.insert(draftID)
          siteFilesSucceeded = false
        }
      case .saved, nil:
        siteFilesSucceeded = true
      }
    } else {
      siteFilesSucceeded = flushPendingSiteDraftFileWrites(targetDraftID: draftID)
    }
    let savedBinding = draft(for: draftID)?.repositoryBinding
    // A normal body commit already knows its count. Drain any outstanding
    // legacy or template count before freezing the checkpoint.
    if savedDraft.wordCountNeedsRefresh, draftWordCountRefreshTasks[draftID] == nil {
      scheduleDraftWordCountRefresh(for: draftID, bodyMarkdown: savedDraft.bodyMarkdown)
    }
    await draftWordCountRefreshTasks[draftID]?.value
    func stillSavingSameDraft() -> Bool {
      guard !Task.isCancelled, acceptsDraftEditorWrites,
        let current = draft(for: draftID),
        DraftMarkdownSnapshot.sameSource(current.bodyMarkdown, savedDraft.bodyMarkdown),
        current.hasSameEditorMetadata(as: savedDraft),
        current.siteProfileID == savedDraft.siteProfileID,
        current.repositoryBinding == savedBinding
      else { return false }
      let buffer = draftBodyEditorBuffer(for: draftID)
      return !buffer.isDirty && buffer.revision == savedBufferRevision
    }

    // Other workspace activity can supersede a frozen snapshot while this
    // article remains unchanged. Refresh the snapshot once, without repeating
    // the file write or treating an actual I/O failure as a successful save.
    var snapshotSucceeded = false
    for _ in 0..<2 {
      guard stillSavingSameDraft() else { break }
      let result = await persistenceStore.checkpointInBackground(
        input: persistenceStore.persistence.snapshotInput(from: self))
      if result == .superseded && siteFilesSucceeded { continue }
      snapshotSucceeded = result == .saved && stillSavingSameDraft()
      break
    }
    return finishExplicitDraftSave(
      siteFilesSucceeded: siteFilesSucceeded, snapshotSucceeded: snapshotSucceeded)
  }

  private func prepareExplicitDraftSave(draftID: UUID) -> Bool {
    guard acceptsDraftEditorWrites,
      draft(for: draftID) != nil,
      !siteDraftFileWritesInProgress.contains(draftID)
    else { return false }

    // An explicit retry must create a persistence attempt even if
    // an earlier background save had already cleared the dirty indicator.
    persistenceStore.markUnsavedChanges()
    flushDraftBodyEditorBuffer(for: draftID)

    return true
  }

  private func finishExplicitDraftSave(siteFilesSucceeded: Bool, snapshotSucceeded: Bool) -> Bool {
    let journalSucceeded = flushDraftRecoveryJournal(
      pruningResolvedRecords: siteFilesSucceeded && snapshotSucceeded
    )
    return siteFilesSucceeded && snapshotSucceeded && journalSucceeded
  }
}
