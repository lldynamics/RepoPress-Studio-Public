import CryptoKit
import Foundation

/// No article text, titles, paths or site settings are duplicated in the
/// receipt. Use the workspace date strategy so subsecond timestamps survive
/// the same round trip as the drafts they describe.
struct SlugReferenceCheckpoint: Codable, Hashable, Sendable {
  let id: UUID
  let profileID: UUID
  let versionIDs: [UUID]
  let digest: Data

  private struct Revision: Encodable {
    let metadata: ArticleDraftMetadataProjection
    let revision: UInt64
    let updatedAt: Date
    let body: String

    init(_ draft: ArticleDraft) {
      metadata = draft.metadataProjection
      revision = draft.editorMetadataRevision
      updatedAt = draft.updatedAt
      body = draft.bodyMarkdown
    }
  }

  init?(
    id: UUID = UUID(), profile: SiteProfile, targetID: UUID,
    originals: [UUID: DraftVersionSnapshot], applied: [ArticleDraft]
  ) {
    self.id = id
    profileID = profile.id
    let encoder = JSONEncoder.workbench
    var hasher = SHA256()
    guard let profileBytes = try? encoder.encode(profile) else { return nil }
    hasher.update(data: profileBytes)
    hasher.update(data: Data((id.uuidString + targetID.uuidString).utf8))
    var ids: [UUID] = []
    for draft in applied.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
      guard let original = originals[draft.id],
        let bytes = try? encoder.encode([Revision(original.draft), Revision(draft)])
      else { return nil }
      hasher.update(data: Data(original.id.uuidString.utf8))
      hasher.update(data: bytes)
      ids.append(original.id)
    }
    guard !ids.isEmpty, Set(ids).count == originals.count, ids.count == originals.count else {
      return nil
    }
    versionIDs = ids
    digest = Data(hasher.finalize())
  }
}

/// A reviewed receipt is tied to its store and editor revisions. Reopening
/// requires a fresh review of the persisted checkpoint and version history.
package final class SlugReferenceUndo: Hashable, Sendable {
  fileprivate let owner: ObjectIdentifier
  fileprivate let profile: SiteProfile
  fileprivate let targetID: UUID
  fileprivate let referenceCount: Int
  fileprivate let affectedDraftCount: Int
  fileprivate let versions: [UUID: DraftVersionSnapshot]
  fileprivate let applied: [DraftOperationBaseline]

  package var batchID: UUID? { versions[targetID]?.slugReferenceCheckpoint?.id }

  package func originalBody(for id: UUID) -> String? { versions[id]?.draft.bodyMarkdown }

  fileprivate init(
    owner: ObjectIdentifier, profile: SiteProfile, targetID: UUID, referenceCount: Int,
    affectedDraftCount: Int, versions: [UUID: DraftVersionSnapshot],
    applied: [DraftOperationBaseline]
  ) {
    self.owner = owner
    self.profile = profile
    self.targetID = targetID
    self.referenceCount = referenceCount
    self.affectedDraftCount = affectedDraftCount
    self.versions = versions
    self.applied = applied
  }

  package static func == (lhs: SlugReferenceUndo, rhs: SlugReferenceUndo) -> Bool { lhs === rhs }

  package func hash(into hasher: inout Hasher) {
    hasher.combine(ObjectIdentifier(self))
  }
}

extension WorkbenchStore {
  public func slugChangeImpact(for draftID: UUID) -> SlugChangeImpact? {
    guard let target = draft(for: draftID), !target.isGeneralDraft else { return nil }
    let sameSiteDrafts = draftsForSlugRedirectImpact(target: target)
    let overlaidDrafts = draftsOverlayingEditorBuffers(sameSiteDrafts)
    let profile = profile(for: target)
    return SlugChangeRedirectService().impact(
      target: target,
      drafts: overlaidDrafts,
      profile: profile,
      linkAuditReport: localSiteLinkAuditReport(
        drafts: overlaidDrafts,
        profile: profile
      )
    )
  }

  @discardableResult
  public func updateReferencesForPendingSlugChange(
    draftID: UUID,
    expectedImpact: SlugChangeImpact? = nil,
    expectedTargetSlug: String? = nil
  ) -> SlugChangeApplicationResult {
    guard let initialTarget = draft(for: draftID), !initialTarget.isGeneralDraft else {
      return slugChangeFailure("目标文章不存在或不是站点稿件。")
    }
    let initialDrafts = draftsOverlayingEditorBuffers(
      draftsForSlugRedirectImpact(target: initialTarget)
    )
    let initialProfile = profile(for: initialTarget)
    guard
      let initialImpact = SlugChangeRedirectService().impact(
        target: initialTarget,
        drafts: initialDrafts,
        profile: initialProfile,
        linkAuditReport: localSiteLinkAuditReport(
          drafts: initialDrafts,
          profile: initialProfile
        )
      )
    else {
      return slugChangeFailure("没有待处理的 Slug 变更。")
    }
    guard !initialImpact.hasAmbiguousLinks else {
      return slugChangeFailure(CoreL10n.text("链接地址对应多篇文章，请先处理冲突，再重新审阅。"))
    }
    guard expectedImpact.map({ $0 == initialImpact }) ?? true,
      expectedTargetSlug.map({ $0 == initialTarget.slug }) ?? true
    else {
      return slugChangeFailure(CoreL10n.text("引用或目标地址在审阅后发生变化，请重新审阅；未更新任何引用。"))
    }

    let affectedIDs = Set(initialImpact.references.map(\.sourceDraftID)).union([draftID])
    guard acceptsDraftEditorWrites, activeProfile == initialProfile,
      affectedIDs.allSatisfy({ canUpdateSlugReferences(in: $0) })
    else { return slugReferenceUnavailable() }
    for affectedID in affectedIDs {
      flushDraftBodyEditorBuffer(for: affectedID)
    }
    guard let target = draft(for: draftID) else {
      return slugChangeFailure("目标文章在应用前已发生变化。")
    }
    let sameSiteDrafts = draftsForSlugRedirectImpact(target: target)
    let targetProfile = profile(for: target)
    guard
      let impact = SlugChangeRedirectService().impact(
        target: target,
        drafts: sameSiteDrafts,
        profile: targetProfile,
        linkAuditReport: localSiteLinkAuditReport(
          drafts: sameSiteDrafts,
          profile: targetProfile
        )
      ),
      let replacementBodies = SlugChangeRedirectService().replacementBodies(
        for: impact,
        target: target,
        drafts: sameSiteDrafts
      )
    else {
      return slugChangeFailure("文章在预览后发生变化，未更新任何引用。")
    }
    guard expectedImpact.map({ $0 == impact }) ?? true,
      expectedTargetSlug.map({ $0 == target.slug }) ?? true
    else {
      return slugChangeFailure(CoreL10n.text("引用或目标地址在审阅后发生变化，请重新审阅；未更新任何引用。"))
    }

    guard affectedIDs == Set(replacementBodies.keys).union([draftID]),
      activeProfile == targetProfile
    else { return slugReferenceUnavailable() }
    var updates: [UUID: ArticleDraft] = [draftID: target]
    for (id, body) in replacementBodies {
      guard let original = draft(for: id) else { return slugReferenceUnavailable() }
      updates[id] = original
      updates[id]?.bodyMarkdown = body
    }
    updates[draftID]?.clearPendingSlugRedirectPaths()
    guard
      let versions = commitSlugReferenceChanges(
        updates, reason: .beforeBatchProcessing,
        linkTarget: replacementBodies.isEmpty ? nil : draftID)
    else {
      return slugReferenceUnavailable()
    }
    let message =
      impact.referenceCount == 0
      ? "已确认不需要更新站内引用。"
      : "已更新 \(impact.affectedDraftCount) 篇文章中的 \(impact.referenceCount) 处旧 Slug 引用。"
    setPublishActionMessage(message, status: .success)
    var result = SlugChangeApplicationResult(
      wasApplied: true,
      affectedDraftCount: impact.affectedDraftCount,
      referenceCount: impact.referenceCount,
      message: message
    )
    if !replacementBodies.isEmpty {
      result.undo = SlugReferenceUndo(
        owner: ObjectIdentifier(self), profile: targetProfile, targetID: draftID,
        referenceCount: impact.referenceCount, affectedDraftCount: impact.affectedDraftCount,
        versions: versions,
        applied: affectedIDs.compactMap { draftOperationBaseline(for: $0) })
    }
    return result
  }

  @discardableResult
  public func addAliasesForPendingSlugChange(
    draftID: UUID
  ) -> SlugChangeApplicationResult {
    guard let target = draft(for: draftID), !target.isGeneralDraft else {
      return slugChangeFailure("没有待处理的 Slug 变更。")
    }
    let sameSiteDrafts = draftsForSlugRedirectImpact(target: target)
    let targetProfile = profile(for: target)
    guard
      let impact = SlugChangeRedirectService().impact(
        target: target,
        drafts: sameSiteDrafts,
        profile: targetProfile,
        linkAuditReport: localSiteLinkAuditReport(
          drafts: sameSiteDrafts,
          profile: targetProfile
        )
      )
    else {
      return slugChangeFailure("没有待处理的 Slug 变更。")
    }
    guard impact.conflictingAliasRoutes.isEmpty else {
      return slugChangeFailure(
        "旧地址已被其他文章占用：\(impact.conflictingAliasRoutes.joined(separator: "、"))。"
      )
    }
    flushDraftBodyEditorBuffer(for: draftID)
    _ = publishingStore.recordVersionsBeforeBatchProcessing(
      draftIDs: Set([draftID]),
      store: self
    )
    guard var refreshedTarget = draft(for: draftID) else {
      return slugChangeFailure("目标文章在提交时消失，未写入 aliases。")
    }
    let existing = Set(
      refreshedTarget.aliases.map {
        $0.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      })
    refreshedTarget.aliases.append(
      contentsOf: impact.oldRoutes.filter {
        !existing.contains($0.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
      })
    refreshedTarget.clearPendingSlugRedirectPaths()
    updateDraft(refreshedTarget)
    let message = "已将旧地址写入 Front Matter 的 aliases；实际跳转由站点框架或重定向插件生成。"
    setPublishActionMessage(message, status: .success)
    return SlugChangeApplicationResult(
      wasApplied: true,
      affectedDraftCount: 1,
      referenceCount: impact.oldRoutes.count,
      message: message
    )
  }

  private func draftsForSlugRedirectImpact(target: ArticleDraft) -> [ArticleDraft] {
    drafts.filter { $0.belongs(toSiteProfileID: target.siteProfileID) }
  }

  private func draftsOverlayingEditorBuffers(_ source: [ArticleDraft]) -> [ArticleDraft] {
    source.map { draft in
      let buffer = draftBodyEditorBuffer(for: draft.id)
      guard buffer.isDirty else { return draft }
      var overlaid = draft
      overlaid.bodyMarkdown = buffer.bodyMarkdown
      return overlaid
    }
  }

  private var savedSlugReferenceVersion: DraftVersionSnapshot? {
    let targets = draftVersions.filter { $0.slugReferenceCheckpoint?.profileID == activeProfileID }
    guard targets.count == 1, let target = targets.first,
      target.draft.belongs(toSiteProfileID: activeProfileID),
      let current = draft(for: target.draftID), !privateContentDisplay(for: current).isMasked
    else { return nil }
    return target
  }

  package var savedSlugReferenceUpdateID: UUID? {
    savedSlugReferenceVersion?.slugReferenceCheckpoint?.id
  }

  /// Only a user-requested review scans the bodies. Rebuild the forward
  /// change from the retained originals to verify its exact scope and text.
  package func reviewSavedSlugReferenceUpdate()
    -> (application: SlugChangeApplicationResult, impact: SlugChangeImpact)?
  {
    guard acceptsDraftEditorWrites, let anchor = savedSlugReferenceVersion,
      let checkpoint = anchor.slugReferenceCheckpoint,
      checkpoint.versionIDs.count <= DraftLifecycleService.maximumTotalVersions
    else { return nil }
    let ids = Set(checkpoint.versionIDs)
    var originals: [UUID: DraftVersionSnapshot] = [:]
    var baselines: [DraftOperationBaseline] = []
    for version in draftVersions where ids.contains(version.id) {
      let id = version.draftID
      let buffer = draftBodyEditorBuffer(for: id)
      guard originals[id] == nil, version.draft.id == id,
        version.draft.belongs(toSiteProfileID: activeProfileID),
        !privateContentDisplay(for: version.draft).isMasked, canUpdateSlugReferences(in: id),
        let baseline = draftOperationBaseline(for: id), !buffer.isDirty,
        buffer.bodyMarkdown.utf8.elementsEqual(baseline.draft.bodyMarkdown.utf8)
      else { return nil }
      originals[id] = version
      baselines.append(baseline)
    }
    let target = anchor.draft
    guard originals[target.id]?.id == anchor.id,
      SlugReferenceCheckpoint(
        id: checkpoint.id, profile: activeProfile, targetID: target.id,
        originals: originals, applied: baselines.map(\.draft)) == checkpoint
    else { return nil }
    let restored = draftsOverlayingEditorBuffers(draftsForSlugRedirectImpact(target: target))
      .map { originals[$0.id]?.draft ?? $0 }
    let service = SlugChangeRedirectService()
    guard let impact = service.impact(target: target, drafts: restored, profile: activeProfile),
      impact.referenceCount > 0, impact.conflictingAliasRoutes.isEmpty,
      let rewritten = service.replacementBodies(for: impact, target: target, drafts: restored),
      Set(rewritten.keys).union([target.id]) == Set(originals.keys),
      baselines.allSatisfy({ baseline in
        let current = baseline.draft
        let expected = rewritten[current.id] ?? target.bodyMarkdown
        return current.bodyMarkdown.utf8.elementsEqual(expected.utf8)
      })
    else { return nil }
    var application = SlugChangeApplicationResult(
      wasApplied: true, affectedDraftCount: impact.affectedDraftCount,
      referenceCount: impact.referenceCount,
      message: CoreL10n.text("已核对上次引用更新。可查看受影响的文章及恢复版本，或撤销整批更新。"))
    application.undo = SlugReferenceUndo(
      owner: ObjectIdentifier(self), profile: activeProfile, targetID: target.id,
      referenceCount: impact.referenceCount, affectedDraftCount: impact.affectedDraftCount,
      versions: originals, applied: baselines)
    return (application, impact)
  }

  @discardableResult
  package func undoSlugReferenceUpdate(_ receipt: SlugReferenceUndo) -> SlugChangeApplicationResult
  {
    guard receipt.owner == ObjectIdentifier(self), activeProfile == receipt.profile,
      let batchID = receipt.batchID, batchID == savedSlugReferenceUpdateID,
      receipt.applied.count == receipt.versions.count, acceptsDraftEditorWrites
    else { return slugReferenceUnavailable() }

    var updates: [UUID: ArticleDraft] = [:]
    for baseline in receipt.applied {
      let applied = baseline.draft
      let buffer = draftBodyEditorBuffer(for: applied.id)
      guard canUpdateSlugReferences(in: applied.id), var current = draft(for: applied.id),
        let original = receipt.versions[applied.id],
        let retained = draftVersions.first(where: { $0.id == original.id }),
        retained == original,
        retained.draft.bodyMarkdown.utf8.elementsEqual(original.draft.bodyMarkdown.utf8),
        original.draftID == applied.id, original.draft.id == applied.id,
        !buffer.isDirty, buffer.revision == baseline.bodyRevision,
        buffer.bodyMarkdown.utf8.elementsEqual(applied.bodyMarkdown.utf8),
        current.bodyMarkdown.utf8.elementsEqual(applied.bodyMarkdown.utf8),
        current.editorMetadataRevision == applied.editorMetadataRevision,
        current.hasSameEditorMetadata(as: applied), current.updatedAt == applied.updatedAt
      else { return slugReferenceUnavailable() }

      // Keep the live binding and activity ledger, including a completed
      // project-file autosave or derived word-count change since the update.
      current.bodyMarkdown = original.draft.bodyMarkdown
      if applied.id == receipt.targetID {
        current.pendingSlugRedirectPaths = original.draft.pendingSlugRedirectPaths
      }
      updates[applied.id] = current
    }
    guard let target = updates[receipt.targetID] else { return slugReferenceUnavailable() }
    let restored = draftsOverlayingEditorBuffers(draftsForSlugRedirectImpact(target: target))
      .map { updates[$0.id] ?? $0 }
    guard
      let impact = SlugChangeRedirectService().impact(
        target: target, drafts: restored, profile: receipt.profile),
      !impact.hasAmbiguousLinks, impact.conflictingAliasRoutes.isEmpty,
      commitSlugReferenceChanges(updates, reason: .beforeRestore) != nil
    else { return slugReferenceUnavailable() }
    let message = CoreL10n.text("已撤销本次引用更新。文章地址保持不变，旧地址已恢复为待处理。")
    setPublishActionMessage(message, status: .success)
    return SlugChangeApplicationResult(
      wasApplied: true, affectedDraftCount: receipt.affectedDraftCount,
      referenceCount: receipt.referenceCount, message: message)
  }

  private func canUpdateSlugReferences(in id: UUID) -> Bool {
    guard let draft = draft(for: id), draft.belongs(toSiteProfileID: activeProfileID),
      !privateContentDisplay(for: draft).isMasked,
      !siteDraftFileWritesInProgress.contains(id), siteDraftFileSaveFailures[id] == nil
    else { return false }
    return true
  }

  /// As in partial version restore, commit the rollback snapshots and the
  /// reviewed state together. No editor observes a partial write on failure.
  private func commitSlugReferenceChanges(
    _ updates: [UUID: ArticleDraft], reason: DraftVersionReason, linkTarget: UUID? = nil
  ) -> [UUID: DraftVersionSnapshot]? {
    guard acceptsDraftEditorWrites, !updates.isEmpty,
      updates.count <= DraftLifecycleService.maximumTotalVersions
    else { return nil }
    var input = persistenceStore.persistence.snapshotInput(from: self)
    var revised = drafts
    var originals: [ArticleDraft] = []
    for (index, current) in drafts.enumerated() {
      guard let proposed = updates[current.id] else { continue }
      let buffer = draftBodyEditorBuffer(for: current.id)
      guard canUpdateSlugReferences(in: current.id), !buffer.isDirty,
        buffer.bodyMarkdown.utf8.elementsEqual(current.bodyMarkdown.utf8)
      else { return nil }
      originals.append(current)
      input.draftVersions = publishingStore.draftLifecycleService.recordingVersion(
        of: current, reason: reason, in: input.draftVersions)
      let prepared = publishingStore.prepareDraftUpdate(proposed, replacing: current, store: self)
      revised[index] = prepared.draft
      input.drafts[index] = prepared.draft
    }
    var versions: [UUID: DraftVersionSnapshot] = [:]
    for current in originals {
      guard
        let recovery = input.draftVersions.first(where: { snapshot in
          guard snapshot.draftID == current.id else { return false }
          var candidate = snapshot.draft
          candidate.updatedAt = current.updatedAt
          return candidate == current
            && candidate.bodyMarkdown.utf8.elementsEqual(current.bodyMarkdown.utf8)
        })
      else { return nil }
      versions[current.id] = recovery
    }
    guard originals.count == updates.count, versions.count == updates.count else { return nil }
    if linkTarget != nil || reason == .beforeRestore {
      for index in input.draftVersions.indices
      where input.draftVersions[index].slugReferenceCheckpoint?.profileID == activeProfileID {
        input.draftVersions[index].slugReferenceCheckpoint = nil
      }
    }
    if let linkTarget {
      guard let versionID = versions[linkTarget]?.id,
        let index = input.draftVersions.firstIndex(where: { $0.id == versionID }),
        let checkpoint = SlugReferenceCheckpoint(
          profile: activeProfile, targetID: linkTarget, originals: versions,
          applied: revised.filter { updates[$0.id] != nil })
      else { return nil }
      input.draftVersions[index].slugReferenceCheckpoint = checkpoint
      versions[linkTarget] = input.draftVersions[index]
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
    publishingStore.draftVersions = input.draftVersions
    publishingStore.drafts = revised
    for draft in revised where updates[draft.id] != nil {
      synchronizeDraftBodyEditorBuffer(with: draft)
      if draft.wordCountNeedsRefresh {
        scheduleDraftWordCountRefresh(for: draft.id, bodyMarkdown: draft.bodyMarkdown)
      }
      scheduleSiteDraftFileAutosave(for: draft)
    }
    if publishingStore.draftBodyEditorBuffers.values.contains(where: \.isDirty) {
      persistenceStore.markUnsavedChanges()
    }
    invalidateDraftDerivedCaches()
    if let selectedDraftID {
      schedulePreflightRefresh(
        for: selectedDraftID, notifyingDraftList: false, invalidateDerivedCaches: false)
    }
    return versions
  }

  private func slugReferenceUnavailable() -> SlugChangeApplicationResult {
    slugChangeFailure(
      CoreL10n.text("文章或站点状态已变化，或无法保存完整恢复版本。未修改引用，请检查后重试。"))
  }

  private func slugChangeFailure(_ message: String) -> SlugChangeApplicationResult {
    setPublishActionMessage(message, status: .warning)
    return SlugChangeApplicationResult(wasApplied: false, message: message)
  }
}
