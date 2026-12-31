import Foundation

struct PreparedDraftUpdate {
  let draft: ArticleDraft
  let hasUnsavedDraftChange: Bool
  let isListMetadataChange: Bool
}

extension PublishingStore {
  public func updateDraft(_ draft: ArticleDraft, store: WorkbenchStore) {
    let index = documents.draftIndex(for: draft.id)
    let previous = index.map { drafts[$0] }
    let update = prepareDraftUpdate(draft, replacing: previous, store: store)
    if update.hasUnsavedDraftChange, let previous {
      // DraftLifecycleService applies the time/size threshold before doing
      // the full content comparison. This keeps metadata keystrokes cheap
      // while still preserving a snapshot for a substantial body change.
      recordAutomaticVersionIfNeeded(for: previous)
    }
    installPreparedDraftUpdate(update, at: index, store: store)
  }

  func prepareDraftUpdate(
    _ draft: ArticleDraft, replacing previous: ArticleDraft?, store: WorkbenchStore
  ) -> PreparedDraftUpdate {
    var updated = draft
    if let previous {
      updated.recordLocalUpdate(replacing: previous)
    }
    let hasUnsavedDraftChange =
      previous.map {
        $0 != updated || !DraftMarkdownSnapshot.sameSource($0.bodyMarkdown, updated.bodyMarkdown)
      } ?? true
    if let previous, hasUnsavedDraftChange {
      SlugChangeRedirectService.recordRouteChange(
        from: previous, to: &updated, profile: store.profile(for: previous))
    }
    if hasUnsavedDraftChange, let previous,
      previous.softwareGuideID != nil,
      updated.softwareGuideID == previous.softwareGuideID
    {
      updated.softwareGuideTemplateVersion = 0
    }
    // Repository CAS state, attachments and other persistence details are
    // intentionally outside the list projection. They may still require
    // content/preflight invalidation, but only a list-visible metadata change
    // advances the list ordering timestamp and its observation boundary.
    let isListMetadataChange = previous.map { !$0.hasSameListMetadata(as: updated) } ?? true
    if hasUnsavedDraftChange {
      if let previous {
        updated.markUpdated(replacing: previous)
      } else {
        updated.markMetadataUpdated()
      }
    }
    return PreparedDraftUpdate(
      draft: updated,
      hasUnsavedDraftChange: hasUnsavedDraftChange,
      isListMetadataChange: isListMetadataChange
    )
  }

  func installPreparedDraftUpdate(
    _ update: PreparedDraftUpdate, at index: Int?, store: WorkbenchStore,
    scheduleSnapshotAutosave: Bool = true,
    invalidateDerivedCachesDuringPreflight: Bool = true
  ) {
    let updated = update.draft
    if let index {
      drafts[index] = updated
    } else {
      drafts.insert(updated, at: 0)
      draftNavigationHistory.recordVisit(updated.id)
      selectedDraftID = updated.id
      store.restoreSEOSocialPreviewSnapshotForCurrentSelection()
    }
    if automaticallyRefreshPreflightOnEdit {
      store.schedulePreflightRefresh(
        for: updated.id,
        notifyingDraftList: update.isListMetadataChange,
        invalidateDerivedCaches: invalidateDerivedCachesDuringPreflight
      )
    }
    if update.hasUnsavedDraftChange {
      store.persistenceStore.noteModifiedDraft(updated.id)
      if scheduleSnapshotAutosave { store.scheduleAutosave() }
      store.scheduleSiteDraftFileAutosave(for: updated)
    }
  }
}

extension WorkbenchStore {
  /// SwiftUI metadata bindings can carry an older copy of the body even
  /// when the metadata revision is current. Body edits use the revisioned
  /// editor buffer, including edits that are still waiting for autosave.
  @discardableResult
  public func updateDraftMetadataFromEditor(_ draft: ArticleDraft) -> Bool {
    applyEditorUpdate(draft, metadataOnly: true)
  }

  /// Whole-document callers such as template creation supply body content.
  @discardableResult
  public func updateDraftFromEditor(_ draft: ArticleDraft) -> Bool {
    applyEditorUpdate(draft, metadataOnly: false)
  }

  private func applyEditorUpdate(_ draft: ArticleDraft, metadataOnly: Bool) -> Bool {
    guard let current = self.draft(for: draft.id) else {
      setPublishActionMessage(
        CoreL10n.text("这篇文章已被删除或下线，旧编辑器的更改未写入。"),
        status: .warning
      )
      persistenceStore.markStatus("编辑冲突：已拒绝写入不存在的文章")
      return false
    }
    guard draft.editorMetadataRevision == current.editorMetadataRevision else {
      setPublishActionMessage(
        CoreL10n.text("另一窗口已更新这篇文章，刚才的陈旧元数据未写入；编辑器已同步到最新版本。"),
        status: .warning
      )
      persistenceStore.markStatus("编辑冲突：已保留另一窗口的最新版本")
      return false
    }
    var contentUpdate = draft
    if metadataOnly { contentUpdate.preserveEditorBodyState(from: current) }
    contentUpdate.preserveRepositoryState(from: current)
    updateDraft(contentUpdate)
    return true
  }

  public func updateDraft(_ draft: ArticleDraft) {
    let buffer = draftBodyEditorBuffer(for: draft.id)
    var bufferedDraft = draft
    if buffer.isDirty {
      bufferedDraft.bodyMarkdown = buffer.bodyMarkdown
    }

    let previousDraft = self.draft(for: bufferedDraft.id)
    publishingStore.updateDraft(bufferedDraft, store: self)
    finishDraftUpdate(from: previousDraft, to: bufferedDraft, buffer: buffer)
  }

  func finishDraftUpdate(
    from previousDraft: ArticleDraft?, to bufferedDraft: ArticleDraft, buffer: DraftBodyEditorBuffer
  ) {
    if bufferedDraft.wordCountNeedsRefresh {
      refreshWordCountIfNeeded(for: bufferedDraft.id)
    }
    if !buffer.isDirty,
      previousDraft.map({
        !DraftMarkdownSnapshot.sameSource($0.bodyMarkdown, bufferedDraft.bodyMarkdown)
      }) ?? true
    {
      synchronizeDraftBodyEditorBuffer(with: bufferedDraft)
    }
    switch DraftChangeImpact(previous: previousDraft, updated: bufferedDraft) {
    case .listMetadata:
      invalidateDraftDerivedCaches()
    case .editorMetadata:
      invalidateDraftDerivedCaches(notifyingDraftList: false)
    case .body(let imageReferencesChanged):
      invalidateBodyEditingDerivedCaches(
        for: bufferedDraft.id, imageInputsDidChange: imageReferencesChanged)
    }
  }

  public func versions(for draftID: UUID) -> [DraftVersionSnapshot] {
    publishingStore.versions(for: draftID)
  }

  @discardableResult
  public func createManualVersion(for draftID: UUID) -> Bool {
    publishingStore.createManualVersion(for: draftID, store: self)
  }

  @discardableResult
  func recordVersionsBeforeBatchProcessing(
    draftIDs: Set<UUID>,
    persisting: Bool = true
  ) -> Int {
    publishingStore.recordVersionsBeforeBatchProcessing(
      draftIDs: draftIDs,
      store: self,
      persisting: persisting
    )
  }

  @discardableResult
  public func restoreDraftVersion(_ versionID: UUID) -> Bool {
    flushDraftBodyEditorBuffers()
    let restored = publishingStore.restoreDraftVersion(versionID, store: self)
    if restored {
      invalidateDraftDerivedCaches()
    }
    return restored
  }
}
