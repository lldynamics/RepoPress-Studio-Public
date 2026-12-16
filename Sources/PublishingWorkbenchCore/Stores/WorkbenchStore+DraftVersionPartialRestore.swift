import Foundation

/// An immutable selection from the complete, aligned comparison. No text is
/// matched by value or taken from a context-collapsed diff.
public struct DraftVersionPartialRestore: Identifiable, Sendable {
  public let id = UUID()
  public let fields: [DraftVersionFieldChange]
  public let rows: [DraftVersionAlignedRow]
  public let source: DraftVersionSnapshot
  let current: ArticleDraft
  let bodyRevision: UInt64
  let restoredBody: String?

  public static let supportedFields: Set<DraftVersionEditableField> = [.title, .summary, .tags]

  public init?(
    source: DraftVersionSnapshot, current: ArticleDraft, bodyRevision: UInt64,
    comparison: DraftVersionComparison, fields: Set<DraftVersionEditableField>,
    rowIDs: Set<Int>
  ) {
    guard source.draftID == current.id, source.draft.id == current.id,
      !fields.isEmpty || !rowIDs.isEmpty, fields.isSubset(of: Self.supportedFields)
    else { return nil }
    self.source = source
    self.current = current
    self.bodyRevision = bodyRevision
    self.fields = comparison.fieldChanges.filter { fields.contains($0.field) }
    guard Set(self.fields.map(\.field)) == fields,
      fields.isEmpty
        || self.fields
          == DraftVersionComparisonService()
          .editableFieldChanges(previous: source.draft, current: current)
          .filter({ fields.contains($0.field) })
    else { return nil }

    if rowIDs.isEmpty {
      rows = []
      restoredBody = nil
    } else {
      let aligned = comparison.alignedBodyRows
      rows = aligned.filter { rowIDs.contains($0.id) }
      guard rows.count == rowIDs.count, Set(rows.map(\.id)) == rowIDs,
        rows.allSatisfy(\.hasChanges),
        aligned.compactMap({ $0.previous?.text }).joined(separator: "\n")
          .utf8.elementsEqual(source.draft.bodyMarkdown.utf8),
        aligned.compactMap({ $0.current?.text }).joined(separator: "\n")
          .utf8.elementsEqual(current.bodyMarkdown.utf8)
      else { return nil }
      // LF is the separator used by DraftVersionComparisonService. The CR
      // in CRLF and the final empty line belong to the corresponding rows.
      let body = aligned.compactMap { row in
        rowIDs.contains(row.id) ? row.previous?.text : row.current?.text
      }.joined(separator: "\n")
      guard !body.utf8.elementsEqual(current.bodyMarkdown.utf8) else { return nil }
      restoredBody = body
    }
  }

  func applying(to live: ArticleDraft) -> ArticleDraft {
    var result = live
    if let restoredBody { result.bodyMarkdown = restoredBody }
    for change in fields {
      switch change.field {
      case .title: result.title = source.draft.title
      case .summary: result.summary = source.draft.summary
      case .tags: result.tags = source.draft.tags
      default: break
      }
    }
    return result
  }
}

public enum DraftVersionPartialRestoreResult: Equatable, Sendable {
  case restored
  case stale
  case unavailable
  case saveFailed
}

extension WorkbenchStore {
  /// Persist the recovered draft and its rollback version together before
  /// updating any open editor or scheduling a bound project-file write.
  public func restoreDraftSelection(
    _ plan: DraftVersionPartialRestore
  ) -> DraftVersionPartialRestoreResult {
    let id = plan.current.id
    guard acceptsDraftEditorWrites, !siteDraftFileWritesInProgress.contains(id) else {
      return .unavailable
    }
    guard let index = drafts.firstIndex(where: { $0.id == id }),
      let version = draftVersions.first(where: { $0.id == plan.source.id }),
      version == plan.source,
      version.draft.bodyMarkdown.utf8.elementsEqual(plan.source.draft.bodyMarkdown.utf8)
    else { return .stale }

    let stored = drafts[index]
    let buffer = draftBodyEditorBuffer(for: id)
    guard buffer.revision == plan.bodyRevision,
      buffer.bodyMarkdown.utf8.elementsEqual(plan.current.bodyMarkdown.utf8),
      buffer.isDirty || stored.bodyMarkdown.utf8.elementsEqual(buffer.bodyMarkdown.utf8),
      stored.editorMetadataRevision == plan.current.editorMetadataRevision,
      stored.hasSameEditorMetadata(as: plan.current),
      stored.repositoryBinding == plan.current.repositoryBinding
    else { return .stale }

    // A debounce may still be pending. Include its text in the rollback
    // snapshot without publishing an intermediate draft or flushing other tabs.
    var current = stored
    if buffer.isDirty {
      current.bodyMarkdown = buffer.bodyMarkdown
      current = publishingStore.prepareDraftUpdate(current, replacing: stored, store: self).draft
    }
    let update = publishingStore.prepareDraftUpdate(
      plan.applying(to: current), replacing: current, store: self)
    guard update.hasUnsavedDraftChange else { return .stale }
    var input = persistenceStore.persistence.snapshotInput(from: self)
    input.drafts[index] = update.draft
    input.draftVersions = publishingStore.draftLifecycleService.recordingVersion(
      of: current, reason: .beforeRestore, in: draftVersions)
    // The service may reuse an equivalent snapshot or trim older entries.
    guard
      input.draftVersions.contains(where: {
        guard $0.draftID == id else { return false }
        var candidate = $0.draft
        candidate.updatedAt = current.updatedAt
        return candidate == current
          && candidate.bodyMarkdown.utf8.elementsEqual(current.bodyMarkdown.utf8)
      })
    else { return .unavailable }
    let hadUnsavedChanges = persistenceStore.hasUnsavedChanges
    persistenceStore.markUnsavedChanges()
    guard persistenceStore.flush(input: input), !isPersistenceRecoveryWriteProtected else {
      if hadUnsavedChanges {
        persistenceStore.resumeAutosaveAfterFailedCommit(input: { [weak self] in
          guard let self else { return nil }
          return self.persistenceStore.persistence.snapshotInput(from: self)
        })
      }
      return .saveFailed
    }

    publishingStore.draftVersions = input.draftVersions
    publishingStore.installPreparedDraftUpdate(
      update, at: index, store: self, scheduleSnapshotAutosave: false)
    if buffer.isDirty || plan.restoredBody != nil {
      synchronizeRecoveredDraftBodyEditorBuffer(with: update.draft)
    }
    finishDraftUpdate(from: stored, to: update.draft, buffer: buffer)
    if let recovery = draftRecoveryRecords[id],
      recovery.recoveredBodyMarkdown.utf8.elementsEqual(current.bodyMarkdown.utf8)
    {
      draftRecoveryRecords[id] = nil
      refreshPendingDraftRecoveries()
      scheduleDraftRecoveryJournalWrite()
    }
    if publishingStore.draftBodyEditorBuffers.values.contains(where: \.isDirty) {
      persistenceStore.markUnsavedChanges()
    }
    scheduleImageWorkbenchReportRefresh(for: update.draft)
    refreshPublishPreviewInBackground(for: id)
    return .restored
  }
}
