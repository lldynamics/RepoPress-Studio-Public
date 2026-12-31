import Foundation
import PublishingCoreSupport
import PublishingMarkdownCore
import PublishingWorkbenchCore

/// A snapshot of access, without titles or bodies. Capturing this separately
/// from the text plan lets a privacy or site change invalidate either task.
struct MarkdownBatchReplaceScope: Equatable {
  private struct Access: Equatable {
    let siteID: UUID
    let isPrivate: Bool

    init(_ draft: ArticleDraft) {
      siteID = draft.siteProfileID
      isPrivate = draft.isPrivate
    }
  }

  private let siteProfileID: UUID?
  private let masksPrivateContent: Bool
  private let allowed: [UUID: Access]

  init(drafts: [ArticleDraft], siteProfileID: UUID?, masksPrivateContent: Bool) {
    self.siteProfileID = siteProfileID
    self.masksPrivateContent = masksPrivateContent
    allowed = drafts.reduce(into: [:]) { result, draft in
      guard !draft.isGeneralDraft, !masksPrivateContent || !draft.isPrivate,
        siteProfileID.map({ draft.belongs(toSiteProfileID: $0) }) ?? true
      else { return }
      result[draft.id] = Access(draft)
    }
  }

  func contains(_ draft: ArticleDraft) -> Bool {
    !draft.isGeneralDraft && allowed[draft.id] == Access(draft)
  }

  @MainActor
  func allows(_ id: UUID, in store: WorkbenchStore) -> Bool {
    guard store.privacySettings.masksPrivateContent == masksPrivateContent,
      siteProfileID == nil || store.activeProfileID == siteProfileID,
      let draft = store.draft(for: id)
    else { return false }
    return contains(draft)
  }

  @MainActor
  func documents(in store: WorkbenchStore, selecting ids: Set<UUID>? = nil)
    -> [MarkdownBatchReplaceDocument]
  {
    store.drafts.compactMap { draft in
      guard ids?.contains(draft.id) != false, allows(draft.id, in: store) else { return nil }
      return MarkdownBatchReplaceDocument(
        id: draft.id,
        title: draft.title.nilIfEmpty ?? String(localized: "未命名文章"),
        markdown: store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown)
    }
  }
}

struct MarkdownBatchVisibleSelection {
  let previews: [MarkdownBatchReplacePreview]
  let applicableIDs: Set<UUID>
  let selected: [MarkdownBatchReplacePreview]

  init(
    plan: MarkdownBatchReplacePlan?, searchText: String, applicableOnly: Bool,
    selectedIDs: Set<UUID>
  ) {
    let filtered = MarkdownBatchReplaceHelper.filteredPreviews(
      plan?.previews ?? [], searchText: searchText, applicableOnly: applicableOnly)
    previews = filtered
    applicableIDs = Set(filtered.filter(\.canApply).map(\.documentID))
    selected = filtered.filter { $0.canApply && selectedIDs.contains($0.documentID) }
  }

  var allSelected: Bool { !applicableIDs.isEmpty && selected.count == applicableIDs.count }

  func togglingAll(in ids: Set<UUID>) -> Set<UUID> {
    allSelected ? ids.subtracting(applicableIDs) : ids.union(applicableIDs)
  }
}

extension MarkdownBatchBodyTransaction {
  static func perform(
    _ changes: [Change], in store: WorkbenchStore, scope: MarkdownBatchReplaceScope
  ) -> Outcome {
    let result = perform(
      changes,
      revisionMatching: {
        guard scope.allows($0, in: store) else { return nil }
        let buffer = store.draftBodyEditorBuffer(for: $0)
        return buffer.hasSameSource(as: $1) ? buffer.revision : nil
      },
      prepareRecovery: { ids in
        guard ids.count <= DraftLifecycleService.maximumTotalVersions else {
          return String(localized: "所选文章超过版本保留上限。请分批操作，本次未修改正文。")
        }
        guard store.checkpointBatchRecoveryVersions(for: ids) else {
          return String(localized: "无法为全部文章保存恢复版本。请检查保存状态或减少选择，本次未修改正文。")
        }
        return nil
      },
      write: {
        guard scope.allows($0, in: store),
          let result = store.replaceDraftBody($1, for: $0, expectedRevision: $2),
          result.wasAccepted
        else { return nil }
        return result.buffer.revision
      })
    for (change, state) in zip(changes, result.states)
    where state == .applied || state == .restored || state == .needsReview {
      store.flushDraftBodyEditorBuffer(for: change.id)
    }
    return result
  }
}
