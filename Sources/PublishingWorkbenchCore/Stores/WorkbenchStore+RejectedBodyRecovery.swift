import Foundation

/// A separate local draft. Persistence failure never means that the body was
/// saved; the in-memory copy stays visible and can be copied or retried.
public struct DraftBodyConflictRecovery: Hashable, Sendable {
  public let draftID: UUID
  public let isPersisted: Bool
}

extension WorkbenchStore {
  func preserveRejectedDraftBody(
    _ bodyMarkdown: String, for sourceDraftID: UUID
  ) -> DraftBodyConflictRecovery? {
    let recoveryID: UUID
    if let existing = drafts.first(where: {
      $0.isGeneralDraft && $0.rejectedBodyRecoverySourceDraftID == sourceDraftID
        && draftBodyEditorBuffer(for: $0.id).bodyMarkdown.utf8.elementsEqual(bodyMarkdown.utf8)
    }) {
      // Never update an existing copy. Different or subsequently edited text
      // gets its own draft, while equivalent callbacks can retry this save.
      recoveryID = existing.id
    } else {
      guard
        let source = draft(for: sourceDraftID)
          ?? drafts.first(where: { $0.rejectedBodyRecoverySourceDraftID == sourceDraftID })
      else { return nil }
      var recovery = source
      recovery.id = UUID()
      recovery.assignToGeneralDraft()
      recovery.rejectedBodyRecoverySourceDraftID = sourceDraftID
      recovery.title =
        source.rejectedBodyRecoverySourceDraftID == sourceDraftID
        ? source.title : source.title + CoreL10n.text("（未采用修改恢复副本）")
      recovery.bodyMarkdown = bodyMarkdown
      recovery.softwareGuideID = nil
      recovery.softwareGuideTemplateVersion = nil
      recovery.reusedFromSourceSnapshot = nil
      recovery.translationLink = nil
      recovery.writingActivity = nil
      recovery.workspaceExchangeMetadata = nil
      recovery.publishReminderAt = nil
      recovery.reviewDueAt = nil
      recovery.reviewIntervalDays = nil
      recovery.seriesName = nil
      recovery.seriesPosition = nil
      recovery.createdAt = Date()
      recovery.markMetadataUpdated(at: recovery.createdAt)
      recoveryID = recovery.id
      // Insert without a navigation or focus request. General drafts have no
      // site-file target and use the existing local workbench persistence.
      publishingStore.drafts.insert(recovery, at: 0)
    }
    return DraftBodyConflictRecovery(
      draftID: recoveryID,
      isPersisted: persistRejectedDraftBodyRecoverySnapshot())
  }

  @discardableResult
  public func retryRejectedDraftBodyRecoverySave(
    draftID: UUID, expectedBodyMarkdown: String
  ) -> DraftBodyConflictRecovery? {
    guard let sourceID = draft(for: draftID)?.rejectedBodyRecoverySourceDraftID else { return nil }
    // A recovery draft can itself be edited in another window. Revalidate the
    // exact original body and create a fresh copy if that draft has moved on.
    return preserveRejectedDraftBody(expectedBodyMarkdown, for: sourceID)
  }

  private func persistRejectedDraftBodyRecoverySnapshot() -> Bool {
    persistenceStore.markUnsavedChanges()
    // The shared snapshot input includes the conflict's live body buffers. No
    // body commit, automatic recovery restore, or site-file save occurs here.
    return persistenceStore.flush(
      input: persistenceStore.persistence.snapshotInput(from: self)
    ) && !persistenceStore.isRecoveryWriteProtected
  }
}
