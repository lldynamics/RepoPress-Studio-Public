import Foundation
import PublishingDomainContracts

/// Kept only until the ref transition. The actual imported bytes can differ
/// from the renderer's output even when the editor has no unsaved changes.
struct AppliedDraftPromotion: Sendable {
  let ready: ArticleDraft
  let original: String
  let binding: DraftRepositoryBinding

  fileprivate init(ready: ArticleDraft, original: String, binding: DraftRepositoryBinding) {
    self.ready = ready
    self.original = original
    self.binding = binding
  }
}

extension WorkbenchStore {
  func draftReviewPackage(_ package: PublishPackage, profile: SiteProfile) throws -> PublishPackage
  {
    guard let draft = draft(for: package.draftID),
      let binding = draft.repositoryBinding,
      binding.identity == DraftRepositoryIdentity(profile: profile),
      binding.repositoryPath == package.markdownPath, let root = profile.localRepositoryRootURL,
      let index = package.files.firstIndex(where: {
        $0.kind == .markdown && $0.operation == .upsert
          && $0.repositoryPath == binding.repositoryPath
      }), let rendered = package.files[index].content,
      binding.projectFileRenderedContentDigest == ArticleDraft.repositoryDocumentDigest(rendered),
      binding.projectFileContentDigest != binding.projectFileRenderedContentDigest
    else { return package }
    let source = try RepositoryDraftPromotion.validateFile(binding, at: root)
    var preserved = package
    preserved.files[index].content = source
    preserved.files[index].byteSize = Int64(source.utf8.count)
    return preserved
  }

  /// The initial materialization may add a new draft but must never adopt an
  /// existing external file as the baseline for an overwrite.
  func canPrepareDraftPromotion(draftID: UUID, preview: LocalPublishPreview) -> Bool {
    guard let draft = draft(for: draftID), draft.articleState == .draft else { return false }
    for diff in preview.changedFileDiffs where diff.kind == .markdown {
      switch diff.baselineState {
      case .missing:
        guard draft.repositoryBinding?.repositoryPath != diff.path else { return false }
      case .fileDigest(let digest):
        guard let binding = draft.repositoryBinding,
          binding.identity == DraftRepositoryIdentity(profile: activeProfile),
          binding.repositoryPath == diff.path,
          binding.projectFileContentDigest == digest.map({ String(format: "%02x", $0) }).joined()
        else { return false }
      case nil: return false
      }
    }
    return true
  }

  /// Called only after the native confirmation and while the repository
  /// mutation reservation is held. SiteDraftFileStore rechecks the binding
  /// under its write lock before changing any bytes on disk.
  func applyConfirmedDraftPromotion(_ promotion: RepositoryDraftPromotion) -> AppliedDraftPromotion?
  {
    let draftID = promotion.draftID
    guard !Task.isCancelled, acceptsDraftEditorWrites,
      activeProfile == promotion.profile, let root = activeProfile.localRepositoryRootURL,
      let draft = draft(for: draftID), draft.articleState == .draft,
      draft.repositoryBinding == promotion.binding,
      draft.editorMetadataRevision == promotion.metadataRevision,
      draft.repositoryContentFingerprint == promotion.fingerprint,
      !draftBodyEditorBuffer(for: draftID).isDirty,
      !siteDraftFileWritesInProgress.contains(draftID)
    else { return nil }
    let original: String
    do { original = try promotion.validateOriginal(at: root) } catch { return nil }
    setArticleState(.ready, for: draftID)
    guard self.draft(for: draftID)?.articleState == .ready else { return nil }
    let saved = saveDraftImmediately(draftID: draftID)
    guard let ready = self.draft(for: draftID) else { return nil }
    let applied = AppliedDraftPromotion(
      ready: ready, original: original, binding: promotion.binding)
    guard saved else {
      // A failed workspace checkpoint may follow a successful file write.
      setArticleState(.draft, for: draftID)
      _ = saveDraftImmediately(draftID: draftID, restoring: applied)
      return nil
    }
    return applied
  }

  /// Compensate only our own promotion. Both dirty editor buffers and changes
  /// from another process take precedence over the previously reviewed draft.
  func undoDraftPromotion(
    _ promotion: RepositoryDraftPromotion, ifUnchanged applied: AppliedDraftPromotion
  ) -> Bool {
    let id = promotion.draftID
    let promoted = applied.ready
    guard acceptsDraftEditorWrites, activeProfile == promotion.profile,
      let root = activeProfile.localRepositoryRootURL,
      // Background statistics are not editor changes. Preserve them by
      // changing only the state on the live draft, never replacing the draft.
      let current = draft(for: id), current.articleState == .ready, current.id == promoted.id,
      current.editorMetadataRevision == promoted.editorMetadataRevision,
      current.repositoryContentFingerprint == promoted.repositoryContentFingerprint,
      let binding = current.repositoryBinding, let saved = promoted.repositoryBinding,
      binding.identity == saved.identity, binding.remoteRevision == saved.remoteRevision,
      binding.projectFileContentDigest == saved.projectFileContentDigest,
      binding.repositoryPath == promotion.binding.repositoryPath,
      !draftBodyEditorBuffer(for: id).isDirty, !siteDraftFileWritesInProgress.contains(id)
    else { return false }
    do {
      try RepositoryDraftPromotion.validateFile(binding, at: root)
      setArticleState(.draft, for: id)
      guard draft(for: id)?.articleState == .draft,
        saveDraftImmediately(draftID: id, restoring: applied)
      else {
        return false
      }
      try promotion.validateOriginal(at: root)
      return true
    } catch {
      return false
    }
  }
}
