import Foundation
import PublishingKnowledgeCore

extension WorkbenchStore {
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
    selectCreatedDraft: Bool = true
  ) -> ArticleDraft {
    publishingStore.createDraftWithContent(
      title: title,
      summary: summary,
      bodyMarkdown: bodyMarkdown,
      tags: tags,
      categories: categories,
      asGeneralDraft: asGeneralDraft,
      targetProfile: targetProfile,
      visibility: visibility,
      selectCreatedDraft: selectCreatedDraft,
      store: self
    )
  }

  @discardableResult
  public func createDraftFromRSSDigest(
    _ request: RSSDigestGenerationRequest,
    selectCreatedDraft: Bool = true
  ) async throws -> (draft: ArticleDraft, generated: RSSDigestGeneratedDraft) {
    let generated = try await aiStore.generateRSSDigestDraft(request: request)
    let draft = createDraftWithContent(
      title: generated.title,
      summary: generated.summary,
      bodyMarkdown: generated.bodyMarkdown,
      tags: generated.tags,
      categories: generated.categories,
      asGeneralDraft: request.saveAsGeneralDraft,
      targetProfile: request.targetProfile,
      selectCreatedDraft: selectCreatedDraft
    )
    return (draft, generated)
  }

  public func findRelatedContent(
    for article: RSSArticle,
    bodyPlainText: String? = nil,
    limit: Int = 5
  ) async -> RSSSemanticRelatedResult {
    await RSSSemanticRelatedService.findRelated(
      for: article,
      bodyPlainText: bodyPlainText,
      in: self,
      limit: limit
    )
  }

  @discardableResult
  public func syncRSSArticleToKnowledgeNote(
    _ article: RSSArticle,
    feedTitle: String,
    bodyPlainText: String? = nil,
    highlights: [RSSArticleHighlight] = []
  ) async throws -> RSSKnowledgeNoteSyncOutcome {
    try await RSSSemanticRelatedService.syncArticleToKnowledgeNote(
      article,
      feedTitle: feedTitle,
      bodyPlainText: bodyPlainText,
      highlights: highlights,
      knowledgeStore: knowledge
    )
  }
}
