import Foundation
import PublishingCoreSupport

extension PublishingStore {
  /// Called exclusively at insertion time. Existing selections, imports and
  /// recovery payloads never pass through global new-article defaults.
  func applyingNewArticleFrontMatterPreset(
    to draft: ArticleDraft, store: WorkbenchStore
  ) -> ArticleDraft {
    let result = NewArticleFrontMatterPreset.applying(
      store.newArticleFrontMatterPreset(), to: draft, profile: store.activeProfile)
    store.newArticleFrontMatterPresetWarnings[draft.id] = result.issue.map {
      CoreL10n.format("新文章已创建，但未应用自定义 Front Matter 预设：%@", $0.message)
    }
    return result.draft
  }
}

extension WorkbenchStore {
  public func dismissNewArticleFrontMatterPresetWarning(for draftID: UUID) {
    newArticleFrontMatterPresetWarnings.removeValue(forKey: draftID)
  }
}
