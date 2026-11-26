import Foundation
import PublishingKnowledgeCore

extension WorkbenchAIFeatureFacade {
  public func summarizeRSSArticle(
    _ article: RSSArticle,
    bodyTextOverride: String? = nil,
    targetProfile: SiteProfile? = nil
  ) async throws -> RSSArticleAISummary {
    try await store.aiStore.summarizeRSSArticle(
      article,
      bodyTextOverride: bodyTextOverride,
      targetProfile: targetProfile
    )
  }

  public func generateRSSDigestDraft(
    request: RSSDigestGenerationRequest
  ) async throws -> RSSDigestGeneratedDraft {
    try await store.aiStore.generateRSSDigestDraft(request: request)
  }

  @discardableResult
  public func createDraftFromRSSDigest(
    _ request: RSSDigestGenerationRequest,
    selectCreatedDraft: Bool = true
  ) async throws -> (draft: ArticleDraft, generated: RSSDigestGeneratedDraft) {
    try await store.createDraftFromRSSDigest(
      request,
      selectCreatedDraft: selectCreatedDraft
    )
  }
}
