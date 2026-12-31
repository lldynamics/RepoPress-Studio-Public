import Foundation
import PublishingMarkdownCore

public struct DraftBodyEditorBuffer: Hashable, Sendable {
  public var draftID: UUID
  public var bodyMarkdown: String
  public var revision: UInt64
  public var isDirty: Bool

  package func hasSameSource(as text: String) -> Bool {
    DraftMarkdownSnapshot.sameSource(bodyMarkdown, text)
  }

  public init(draftID: UUID, bodyMarkdown: String, revision: UInt64, isDirty: Bool) {
    self.draftID = draftID
    self.bodyMarkdown = bodyMarkdown
    self.revision = revision
    self.isDirty = isDirty
  }
}

public struct DraftBodyEditorBufferStageResult: Hashable, Sendable {
  public var buffer: DraftBodyEditorBuffer
  public var wasAccepted: Bool
  public var conflictRecovery: DraftBodyConflictRecovery?

  public init(
    buffer: DraftBodyEditorBuffer, wasAccepted: Bool,
    conflictRecovery: DraftBodyConflictRecovery? = nil
  ) {
    self.buffer = buffer
    self.wasAccepted = wasAccepted
    self.conflictRecovery = conflictRecovery
  }
}

struct DraftOperationBaseline: Equatable, Sendable {
  let draft: ArticleDraft
  let bodyRevision: UInt64
}

extension WorkbenchStore {
  /// A maximum-wait body commit can invalidate row checks in mid-keystroke.
  /// Keep the typing deadline across that commit, independent of dirty state.
  package func draftListCheckDeadline(
    for draftIDs: [UUID], now: ContinuousClock.Instant = .now
  ) -> ContinuousClock.Instant? {
    guard let edit = publishingStore.documentSession.lastLiveBodyEdit else { return nil }
    let deadline = edit.time.advanced(by: .milliseconds(240))
    return deadline > now && draftIDs.contains(edit.draftID) ? deadline : nil
  }

  func draftOperationBaseline(for draftID: UUID) -> DraftOperationBaseline? {
    guard let draft = draft(for: draftID) else { return nil }
    return DraftOperationBaseline(
      draft: draft,
      bodyRevision: draftBodyEditorBuffer(for: draftID).revision
    )
  }

  func draftStillMatchesOperationBaseline(_ baseline: DraftOperationBaseline) -> Bool {
    guard draft(for: baseline.draft.id) == baseline.draft else {
      return false
    }
    let buffer = draftBodyEditorBuffer(for: baseline.draft.id)
    return !buffer.isDirty && buffer.revision == baseline.bodyRevision
  }

  public func draftBodyEditorBuffer(for draftID: UUID) -> DraftBodyEditorBuffer {
    if let buffer = publishingStore.draftBodyEditorBuffers[draftID] {
      return buffer
    }

    return DraftBodyEditorBuffer(
      draftID: draftID,
      bodyMarkdown: draft(for: draftID)?.bodyMarkdown ?? "",
      revision: 0,
      isDirty: false
    )
  }

  /// Status-only snapshots include accepted edits before the debounced commit.
  /// This never flushes, persists, creates buffers, or mutates the draft list.
  public func draftsIncludingPendingBodyEdits(for draftIDs: Set<UUID>) -> [ArticleDraft] {
    drafts.compactMap { draft in
      guard draftIDs.contains(draft.id) else { return nil }
      guard let buffer = publishingStore.draftBodyEditorBuffers[draft.id], buffer.isDirty else {
        return draft
      }
      var current = draft
      current.bodyMarkdown = buffer.bodyMarkdown
      return current
    }
  }

  @discardableResult
  public func stageDraftBody(
    _ bodyMarkdown: String,
    for draftID: UUID,
    baseRevision: UInt64,
    replacingBaseBody baseBodyMarkdown: String? = nil,
    notifyEditorObservers: Bool = true,
    preserveRejectedBody: Bool = false
  ) -> DraftBodyEditorBufferStageResult? {
    guard let draft = draft(for: draftID) else { return nil }

    let current = draftBodyEditorBuffer(for: draftID)
    let canRebaseUnchangedBody =
      baseBodyMarkdown.map { DraftMarkdownSnapshot.sameSource($0, current.bodyMarkdown) } == true
    let matchesCurrentBody = DraftMarkdownSnapshot.sameSource(bodyMarkdown, current.bodyMarkdown)
    let matchesEditorBase =
      !preserveRejectedBody || baseBodyMarkdown == nil || canRebaseUnchangedBody
    guard
      (baseRevision == current.revision && matchesEditorBase)
        || matchesCurrentBody
        || canRebaseUnchangedBody
    else {
      let recovery =
        preserveRejectedBody
        ? preserveRejectedDraftBody(bodyMarkdown, for: draftID) : nil
      return DraftBodyEditorBufferStageResult(
        buffer: current, wasAccepted: false, conflictRecovery: recovery)
    }

    guard !matchesCurrentBody else {
      return DraftBodyEditorBufferStageResult(buffer: current, wasAccepted: true)
    }

    let staged = DraftBodyEditorBuffer(
      draftID: draftID,
      bodyMarkdown: bodyMarkdown,
      revision: current.revision &+ 1,
      isDirty: true
    )
    recordDraftRecovery(for: draft, bodyMarkdown: bodyMarkdown)
    publishingStore.setDraftBodyEditorBuffer(
      staged,
      for: draftID,
      notifyObservers: notifyEditorObservers
    )
    persistenceStore.noteModifiedDraft(draftID)
    persistenceStore.markUnsavedChanges()
    scheduleDraftBodyCommit(for: draftID)
    return DraftBodyEditorBufferStageResult(buffer: staged, wasAccepted: true)
  }

  /// Restores a body captured while the document's Front Matter was invalid.
  /// Editor-buffer revisions are process-local and restart at zero, so the
  /// persisted body is the durable conflict baseline. WorkbenchStore is
  /// MainActor-isolated, making the comparison and stage one synchronous step.
  @discardableResult
  public func stageRecoveredDraftBody(
    _ bodyMarkdown: String,
    for draftID: UUID,
    matchingBaseBody baseBodyMarkdown: String,
    notifyEditorObservers: Bool = true
  ) -> DraftBodyEditorBufferStageResult? {
    guard draft(for: draftID) != nil else { return nil }
    let current = draftBodyEditorBuffer(for: draftID)
    guard DraftMarkdownSnapshot.sameSource(current.bodyMarkdown, baseBodyMarkdown) else {
      return DraftBodyEditorBufferStageResult(buffer: current, wasAccepted: false)
    }
    return stageDraftBody(
      bodyMarkdown,
      for: draftID,
      baseRevision: current.revision,
      replacingBaseBody: current.bodyMarkdown,
      notifyEditorObservers: notifyEditorObservers
    )
  }

  @discardableResult
  public func replaceDraftBody(
    _ bodyMarkdown: String,
    for draftID: UUID,
    expectedRevision: UInt64,
    notifyEditorObservers: Bool = true
  ) -> DraftBodyEditorBufferStageResult? {
    stageDraftBody(
      bodyMarkdown,
      for: draftID,
      baseRevision: expectedRevision,
      notifyEditorObservers: notifyEditorObservers
    )
  }

  public func flushDraftBodyEditorBuffer(for draftID: UUID) {
    draftBodyCommitTasks[draftID]?.cancel()
    draftBodyCommitTasks[draftID] = nil

    guard var buffer = publishingStore.draftBodyEditorBuffers[draftID], buffer.isDirty else {
      return
    }
    guard var draft = draft(for: draftID) else {
      publishingStore.removeDraftBodyEditorBuffer(for: draftID)
      return
    }

    let imageInputsDidChange =
      ImageWorkbenchMarkdownReferenceSignature(
        markdown: draft.bodyMarkdown
      ) != ImageWorkbenchMarkdownReferenceSignature(markdown: buffer.bodyMarkdown)
    draft.bodyMarkdown = buffer.bodyMarkdown
    publishingStore.updateDraft(draft, store: self)
    refreshWordCountIfNeeded(for: draftID)
    buffer.isDirty = false
    publishingStore.setDraftBodyEditorBuffer(buffer, for: draftID)
    invalidateBodyEditingDerivedCaches(
      for: draftID,
      imageInputsDidChange: imageInputsDidChange
    )
  }

  public func flushDraftBodyEditorBuffers() {
    for draftID in Array(publishingStore.draftBodyEditorBuffers.keys) {
      flushDraftBodyEditorBuffer(for: draftID)
    }
  }

  func discardDraftBodyEditorBuffer(for draftID: UUID) {
    draftBodyCommitTasks[draftID]?.cancel()
    draftBodyCommitTasks[draftID] = nil
    draftWordCountRefreshTasks[draftID]?.cancel()
    draftWordCountRefreshTasks[draftID] = nil
    publishingStore.removeDraftBodyEditorBuffer(for: draftID)
  }

  /// A local body save normally installs its count with the activity ledger.
  /// Only legacy or otherwise uncounted bodies need a background scan.
  func refreshWordCountIfNeeded(for id: UUID) {
    guard let current = draft(for: id), current.wordCountNeedsRefresh else {
      draftWordCountRefreshTasks.removeValue(forKey: id)?.cancel()
      return
    }
    scheduleDraftWordCountRefresh(for: id, bodyMarkdown: current.bodyMarkdown)
  }

  func scheduleDraftWordCountRefresh(for draftID: UUID, bodyMarkdown: String) {
    draftWordCountRefreshTasks[draftID]?.cancel()
    draftWordCountRefreshTasks[draftID] = Task { [weak self] in
      let count = await Task.detached(priority: .utility) {
        MarkdownWritingStatisticsService.statistics(in: bodyMarkdown).writingUnitCount
      }.value
      guard !Task.isCancelled, let self else { return }
      // Do not invalidate an explicit save that is already committing the body snapshot.
      await self.persistenceStore.waitForCurrentBackgroundSave()
      guard !Task.isCancelled else { return }
      self.draftWordCountRefreshTasks[draftID] = nil
      self.publishingStore.updateDraftWordCount(
        count,
        for: draftID,
        matching: bodyMarkdown,
        store: self
      )
    }
  }

  func scheduleDirtyDraftWordCountRefreshes(for draftsToRefresh: [ArticleDraft]) {
    let inputs = draftsToRefresh.compactMap { draft in
      draft.wordCountNeedsRefresh ? (draft.id, draft.bodyMarkdown) : nil
    }
    guard !inputs.isEmpty else { return }
    draftWordCountBackfillTask?.cancel()
    draftWordCountBackfillTask = Task { [weak self] in
      guard let self else { return }
      for (draftID, bodyMarkdown) in inputs {
        guard !Task.isCancelled else { return }
        let count = await Task.detached(priority: .utility) {
          MarkdownWritingStatisticsService.statistics(in: bodyMarkdown).writingUnitCount
        }.value
        guard !Task.isCancelled else { return }
        await self.persistenceStore.waitForCurrentBackgroundSave()
        guard !Task.isCancelled else { return }
        self.publishingStore.updateDraftWordCount(
          count,
          for: draftID,
          matching: bodyMarkdown,
          store: self
        )
      }
      self.draftWordCountBackfillTask = nil
    }
  }

  func waitForPendingDraftWordCountRefreshes() async {
    while true {
      let refreshTasks = Array(draftWordCountRefreshTasks.values)
      let backfillTask = draftWordCountBackfillTask
      guard !refreshTasks.isEmpty || backfillTask != nil else { return }

      for task in refreshTasks {
        await task.value
      }
      await backfillTask?.value
      await Task.yield()

      if draftWordCountRefreshTasks.isEmpty && draftWordCountBackfillTask == nil {
        return
      }
    }
  }

  private func scheduleDraftBodyCommit(for draftID: UUID) {
    let timer =
      draftBodyCommitTasks[draftID]
      ?? WorkbenchSaveDebouncer(idle: .milliseconds(1_500), maximumWait: .seconds(5))
    draftBodyCommitTasks[draftID] = timer
    timer.schedule { [weak self] in
      self?.draftBodyCommitTasks[draftID] = nil
      self?.flushDraftBodyEditorBuffer(for: draftID)
    }
  }

  func synchronizeDraftBodyEditorBuffer(with draft: ArticleDraft) {
    guard var buffer = publishingStore.draftBodyEditorBuffers[draft.id] else {
      publishingStore.setDraftBodyEditorBuffer(
        DraftBodyEditorBuffer(
          draftID: draft.id,
          bodyMarkdown: draft.bodyMarkdown,
          revision: 1,
          isDirty: false
        ), for: draft.id)
      return
    }
    guard !buffer.isDirty,
      !DraftMarkdownSnapshot.sameSource(buffer.bodyMarkdown, draft.bodyMarkdown)
    else {
      return
    }
    buffer.bodyMarkdown = draft.bodyMarkdown
    buffer.revision &+= 1
    publishingStore.setDraftBodyEditorBuffer(buffer, for: draft.id)
  }

  /// A recovery replaces the persisted draft body outside the normal editor
  /// staging path. Give any already-open editor a newer buffer revision so an
  /// input event captured before recovery cannot be accepted afterward.
  func synchronizeRecoveredDraftBodyEditorBuffer(with draft: ArticleDraft) {
    draftBodyCommitTasks[draft.id]?.cancel()
    draftBodyCommitTasks[draft.id] = nil

    let priorRevision = publishingStore.draftBodyEditorBuffers[draft.id]?.revision ?? 0
    publishingStore.setDraftBodyEditorBuffer(
      DraftBodyEditorBuffer(
        draftID: draft.id,
        bodyMarkdown: draft.bodyMarkdown,
        revision: priorRevision &+ 1,
        isDirty: false
      ),
      for: draft.id
    )
  }
}
