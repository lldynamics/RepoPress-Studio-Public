import Foundation

public struct AIMetadataApplyResult: Equatable, Sendable {
  public let draft: ArticleDraft
  public let recordID: UUID
  public let appliedFields: [AIPublishingMetadataField]
  /// The bound project file follows its standard write queue after the workbench commit.
  public let projectFileSaveState: SiteDraftFileSaveState?
}

public struct AIMetadataRestoreResult: Equatable, Sendable {
  public let restoredFields: [AIPublishingMetadataField]
  public let keptFields: [AIPublishingMetadataField]
  public let message: String
  public let isCompleted: Bool
  public let projectFileSaveState: SiteDraftFileSaveState?

  public var didRestore: Bool { !restoredFields.isEmpty }

  init(
    restoredFields: [AIPublishingMetadataField] = [], keptFields: [AIPublishingMetadataField] = [],
    message: String, isCompleted: Bool = false, projectFileSaveState: SiteDraftFileSaveState? = nil
  ) {
    self.restoredFields = restoredFields
    self.keptFields = keptFields
    self.message = message
    self.isCompleted = isCompleted
    self.projectFileSaveState = projectFileSaveState
  }
}

extension WorkbenchStore {
  public func metadataSuggestionForReview(draftID: UUID, reviewID: UUID) -> (
    suggestion: AIPublishingMetadataSuggestion, draft: ArticleDraft
  )? {
    guard let entry = aiStore.aiDraftSuggestionEntries[draftID], entry.reviewID == reviewID,
      aiStore.draftOperationStillMatches(entry.baseline, profile: entry.profile)
    else { return nil }
    return (entry.suggestion, entry.baseline.draft)
  }

  @discardableResult
  public func applyReviewedAIMetadataSuggestion(
    _ suggestion: AIPublishingMetadataSuggestion, draft: ArticleDraft, reviewID: UUID
  ) -> AIMetadataApplyResult? {
    if let blocker = metadataReviewWriteBlocker(for: draft.id) {
      aiStore.aiActionMessage = blocker
      return nil
    }
    guard
      let current = aiStore.currentDraftForAIMetadataApplication(
        suggestion, requestedDraft: draft, reviewID: reviewID
      )
    else { return nil }
    guard current.isGeneralDraft || profiles.contains(where: { $0.id == current.siteProfileID })
    else {
      aiStore.aiActionMessage = CoreL10n.text("找不到原站点，文章信息未更新。")
      return nil
    }
    guard let application = AIPublishingMetadataApplicationRecord.applying(suggestion, to: current)
    else {
      aiStore.aiActionMessage = CoreL10n.text("AI 元数据建议没有可应用的新内容。")
      return nil
    }

    let record = application.record
    let records = [record] + aiMetadataApplicationRecords
    guard
      let updated = commitReviewedAIMetadataChange(
        application.draft, replacing: current, records: records, recordID: record.id
      )
    else {
      aiStore.aiActionMessage = CoreL10n.text("工作台保存失败，文章信息未应用。")
      return nil
    }
    aiStore.consumeAIMetadataSuggestion(suggestion, for: updated)
    let names = record.fields.map(\.displayName).joined(separator: "、")
    aiStore.aiActionMessage = CoreL10n.format("已应用 AI 元数据建议：%@。", names)
    return AIMetadataApplyResult(
      draft: updated, recordID: record.id, appliedFields: record.fields,
      projectFileSaveState: siteDraftFileSaveStates[updated.id])
  }

  @discardableResult
  public func restoreAIMetadataApplication(
    _ recordID: UUID, draftID: UUID, siteProfileID: UUID
  ) -> AIMetadataRestoreResult {
    var records = aiMetadataApplicationRecords
    guard
      let index = records.firstIndex(where: {
        $0.id == recordID && $0.draftID == draftID && $0.siteProfileID == siteProfileID
      }), records[index].restoredAt == nil
    else {
      return AIMetadataRestoreResult(message: CoreL10n.text("这次应用已撤销或已不在记录中。"))
    }
    guard let original = draft(for: draftID) else {
      return AIMetadataRestoreResult(message: CoreL10n.text("找不到原文章，未撤销。"))
    }
    guard let recordedScope = records[index].draftScope else {
      return AIMetadataRestoreResult(message: CoreL10n.text("无法确认原文章归属，未撤销。"))
    }
    guard original.siteProfileID == siteProfileID, recordedScope == original.scope,
      original.isGeneralDraft || profiles.contains(where: { $0.id == siteProfileID })
    else {
      return AIMetadataRestoreResult(message: CoreL10n.text("文章归属已变更，未撤销。"))
    }
    if let blocker = metadataReviewWriteBlocker(for: draftID) {
      return AIMetadataRestoreResult(message: blocker)
    }

    // Keep the latest body from this article when saving the undo. Other editor
    // buffers stay queued and keep their local revisions and recovery records.
    flushDraftBodyEditorBuffer(for: draftID)
    guard let current = draft(for: draftID) else {
      return AIMetadataRestoreResult(message: CoreL10n.text("找不到原文章，未撤销。"))
    }
    var updated = current
    let restored = records[index].restoreFields(in: &updated)
    let kept = records[index].fields.filter { !restored.contains($0) }
    records[index].restoredAt = Date()
    records[index].restoredFields = restored
    guard
      commitReviewedAIMetadataChange(
        restored.isEmpty ? nil : updated, replacing: current, records: records, recordID: recordID
      ) != nil
    else {
      return AIMetadataRestoreResult(message: CoreL10n.text("工作台保存失败，文章信息未撤销。"))
    }

    let message: String
    let names = { (fields: [AIPublishingMetadataField]) in
      fields.map(\.displayName).joined(separator: "、")
    }
    if restored.isEmpty {
      message = CoreL10n.format("%@ 之后已被修改，保留当前值，未撤销。", names(kept))
    } else if kept.isEmpty {
      message = CoreL10n.format("已撤销本次应用：%@ 恢复为原值。", names(restored))
    } else {
      message = CoreL10n.format(
        "已撤销：%@ 恢复为原值；%@ 之后已被修改，保留当前值。", names(restored), names(kept))
    }
    return AIMetadataRestoreResult(
      restoredFields: restored, keptFields: kept, message: message, isCompleted: true,
      projectFileSaveState: restored.isEmpty ? nil : siteDraftFileSaveStates[draftID])
  }

  private func metadataReviewWriteBlocker(for draftID: UUID) -> String? {
    if isPersistenceRecoveryWriteProtected {
      return CoreL10n.text("工作台处于恢复保护中，文章信息未更新。")
    }
    if isPreparingSafeTermination || isRetryingProjectFileWrites
      || siteDraftFileWritesInProgress.contains(draftID)
    {
      return CoreL10n.text("工作台正在保存，请稍后重试。")
    }
    return nil
  }

  /// The workbench snapshot owns the draft, undo record and SEO preview. Publish
  /// those values only after the revision-ordered snapshot write commits them.
  private func commitReviewedAIMetadataChange(
    _ updated: ArticleDraft?, replacing current: ArticleDraft,
    records: [AIPublishingMetadataApplicationRecord], recordID: UUID
  ) -> ArticleDraft? {
    guard metadataReviewWriteBlocker(for: current.id) == nil,
      let index = drafts.firstIndex(where: { $0.id == current.id }),
      WorkbenchSnapshot.limitedMetadataApplicationRecords(records).contains(where: {
        $0.id == recordID
      })
    else { return nil }

    let update = updated.map {
      publishingStore.prepareDraftUpdate($0, replacing: current, store: self)
    }
    var input = persistenceStore.persistence.snapshotInput(from: self)
    input.aiMetadataApplicationRecords = records
    let preview: SEOSocialPreviewSnapshot?
    if let update {
      input.drafts[index] = update.draft
      input.draftVersions = publishingStore.draftLifecycleService.recordingVersion(
        of: current, reason: .automatic, in: draftVersions)
      let snapshot = aiStore.seoSocialPreviewService.snapshot(
        draft: update.draft, profile: profile(for: update.draft))
      input.seoSocialPreviewSnapshots[current.id] = snapshot
      preview = snapshot
    } else {
      preview = nil
    }

    let hadUnsavedChanges = persistenceStore.hasUnsavedChanges
    persistenceStore.markUnsavedChanges()
    guard persistenceStore.flush(input: input), !isPersistenceRecoveryWriteProtected else {
      if hadUnsavedChanges {
        persistenceStore.resumeAutosaveAfterFailedCommit(input: { [weak self] in
          guard let self else { return nil }
          return self.persistenceStore.persistence.snapshotInput(from: self)
        })
      }
      return nil
    }

    aiStore.aiMetadataApplicationRecords = records
    if let update, let preview {
      publishingStore.draftVersions = input.draftVersions
      // finishDraftUpdate invalidates the metadata caches in this commit.
      // The delayed automatic preflight can reuse the scoped checks that follow.
      publishingStore.installPreparedDraftUpdate(
        update, at: index, store: self, scheduleSnapshotAutosave: false,
        invalidateDerivedCachesDuringPreflight: false)
      finishDraftUpdate(
        from: current, to: update.draft, buffer: draftBodyEditorBuffer(for: current.id))
      aiStore.seoSocialPreviewSnapshots[current.id] = preview
      if selectedDraftID == current.id {
        aiStore.seoSocialPreviewSnapshot = preview
        aiStore.seoSocialPreviewMessage = CoreL10n.text("AI 元数据变更后，SEO 社交预览已同步刷新。")
      }
    }
    if publishingStore.draftBodyEditorBuffers.values.contains(where: \.isDirty) {
      persistenceStore.markUnsavedChanges()
    }
    return update?.draft ?? current
  }
}
