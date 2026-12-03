import Foundation

extension PublishingStore {
  @discardableResult
  public func restoreDraftVersion(
    _ versionID: UUID, store: WorkbenchStore, selectRestored: Bool = true
  ) -> Bool {
    guard let version = draftVersions.first(where: { $0.id == versionID }) else {
      return false
    }
    store.flushDraftBodyEditorBuffer(for: version.draftID)
    guard let currentIndex = drafts.firstIndex(where: { $0.id == version.draftID }) else {
      return false
    }

    let currentDraft = drafts[currentIndex]
    guard
      DraftVersionComparisonService.canRestoreExchangeMetadata(
        from: version.draft, into: currentDraft)
    else {
      store.setPublishActionMessage(
        CoreL10n.text("旧版本未记录跨设备文章头和自定义字段，无法安全恢复。请先保留当前副本并审阅原文。"),
        status: .warning)
      return false
    }
    draftVersions = draftLifecycleService.recordingVersion(
      of: currentDraft,
      reason: .beforeRestore,
      in: draftVersions
    )
    var restored = DraftVersionComparisonService().restoringContent(
      from: version.draft,
      into: currentDraft
    )
    if restored.isGeneralDraft,
      !profiles.contains(where: { $0.id == restored.siteProfileID })
    {
      restored.assignToGeneralDraft(editingProfileID: activeProfileID)
    }
    restored.markUpdated(replacing: currentDraft)
    restored.recordLocalBodySave(replacing: currentDraft)
    drafts[currentIndex] = restored
    if selectRestored { selectedDraftID = restored.id }
    if selectRestored && restored.isGeneralDraft {
      draftListContentScope = .general
    } else if selectRestored {
      activeProfileID = restored.siteProfileID
      draftListContentScope = .currentSite
    }
    store.synchronizeRecoveredDraftBodyEditorBuffer(with: restored)
    store.invalidateDraftDerivedCaches()
    store.runPreflight()
    store.scheduleImageWorkbenchReportRefresh(for: restored)
    store.refreshPublishPreviewInBackground(for: restored)
    store.scheduleSiteDraftFileAutosave(for: restored, immediate: !selectRestored)
    store.setPublishActionMessage(
      CoreL10n.format(
        "已恢复到 %@ 的版本。",
        version.capturedAt.formatted(date: .abbreviated, time: .shortened)
      ),
      status: .success
    )
    if selectRestored {
      store.save()
    } else {
      store.scheduleAutosave()
    }
    return true
  }
}
