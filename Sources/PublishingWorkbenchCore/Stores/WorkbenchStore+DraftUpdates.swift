import Foundation

struct PreparedDraftUpdate {
  let draft: ArticleDraft
  let hasUnsavedDraftChange: Bool
  let isListMetadataChange: Bool
}

extension PublishingStore {
  public func updateDraft(_ draft: ArticleDraft, store: WorkbenchStore) {
    let index = drafts.firstIndex { $0.id == draft.id }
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
    let hasUnsavedDraftChange = previous.map { $0 != updated } ?? true
    if let previous, previous.slug.trimmedForPublishing != updated.slug.trimmedForPublishing {
      let profile = store.profile(for: previous)
      let resolver = SiteArticleURLResolver()
      let previousRoute = resolver.relativeWebPath(
        from: profile.markdownPath(for: previous),
        profile: profile,
        permalink: previous.permalink
      )
      let nextRoute = resolver.relativeWebPath(
        from: profile.markdownPath(for: updated),
        profile: profile,
        permalink: updated.permalink
      )
      if previousRoute != nextRoute {
        updated.recordPendingSlugRedirectPath(previousRoute)
        updated.pendingSlugRedirectPaths.removeAll { $0 == nextRoute }
      }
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
      if scheduleSnapshotAutosave { store.scheduleAutosave() }
      store.scheduleSiteDraftFileAutosave(for: updated)
    }
  }
}

extension WorkbenchStore {
  public func updateDraft(_ draft: ArticleDraft) {
    let buffer = draftBodyEditorBuffer(for: draft.id)
    var bufferedDraft = draft
    if buffer.isDirty {
      bufferedDraft.bodyMarkdown = buffer.bodyMarkdown
    }

    let previousDraft = drafts.first { $0.id == bufferedDraft.id }
    publishingStore.updateDraft(bufferedDraft, store: self)
    finishDraftUpdate(from: previousDraft, to: bufferedDraft, buffer: buffer)
  }

  func finishDraftUpdate(
    from previousDraft: ArticleDraft?, to bufferedDraft: ArticleDraft, buffer: DraftBodyEditorBuffer
  ) {
    if bufferedDraft.wordCountNeedsRefresh {
      scheduleDraftWordCountRefresh(
        for: bufferedDraft.id,
        bodyMarkdown: bufferedDraft.bodyMarkdown
      )
    }
    if !buffer.isDirty, previousDraft?.bodyMarkdown != bufferedDraft.bodyMarkdown {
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
    flushDraftBodyEditorBuffer(for: draftID)
    return publishingStore.createManualVersion(for: draftID, store: self)
  }

  @discardableResult
  func recordVersionsBeforeBatchProcessing(
    draftIDs: Set<UUID>,
    persisting: Bool = true
  ) -> Int {
    flushDraftBodyEditorBuffers()
    return publishingStore.recordVersionsBeforeBatchProcessing(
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
