import Foundation
import PublishingCoreSupport

extension PublishingStore {
  @discardableResult
  public func createDraftWithContent(
    title: String,
    summary: String = "",
    bodyMarkdown: String,
    tags: [String] = [],
    categories: [String] = [],
    asGeneralDraft: Bool = false,
    targetProfile: SiteProfile? = nil,
    visibility: ArticleVisibility? = nil,
    selectCreatedDraft: Bool = true,
    store: WorkbenchStore
  ) -> ArticleDraft {
    let resolvedProfile = targetProfile ?? store.activeProfile
    var draft =
      asGeneralDraft
      ? ArticleDraft.emptyGeneralDraft(editingProfile: resolvedProfile)
      : ArticleDraft.empty(profile: resolvedProfile)
    let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !normalizedTitle.isEmpty {
      draft.title = normalizedTitle
      let candidateSlug = SlugService.slug(from: normalizedTitle)
      if !candidateSlug.isEmpty {
        draft.slug = candidateSlug
      }
    }
    let normalizedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
    if !normalizedSummary.isEmpty {
      draft.summary = normalizedSummary
    }
    draft.bodyMarkdown = bodyMarkdown
    if !tags.isEmpty {
      draft.tags = tags
    }
    if !categories.isEmpty {
      draft.categories = categories
    }
    let presetResult = NewArticleFrontMatterPreset.applying(
      store.newArticleFrontMatterPreset(),
      to: draft,
      profile: resolvedProfile
    )
    draft = presetResult.draft
    if let visibility { draft.visibility = visibility }
    store.newArticleFrontMatterPresetWarnings[draft.id] = presetResult.issue.map {
      CoreL10n.format("新文章已创建，但未应用自定义 Front Matter 预设：%@", $0.message)
    }
    if !normalizedTitle.isEmpty {
      draft.title = normalizedTitle
    }
    drafts.insert(draft, at: 0)
    if selectCreatedDraft {
      draftListContentScope = asGeneralDraft ? .general : .currentSite
      draftNavigationHistory.recordVisit(draft.id)
      selectedDraftID = draft.id
      selectedSection = .writing
      store.setAIPublishingAssistantPresented(false)
      store.restoreSEOSocialPreviewSnapshotForCurrentSelection()
      store.runPreflight()
      store.scheduleImageWorkbenchReportRefresh(for: draft)
    }
    store.save()
    store.scheduleDraftWordCountRefresh(for: draft.id, bodyMarkdown: draft.bodyMarkdown)
    return draft
  }
}
