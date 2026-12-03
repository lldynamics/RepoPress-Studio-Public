import Foundation
import PublishingKnowledgeCore

extension WorkbenchAIStore {
  public func summarizeRSSArticle(
    _ article: RSSArticle,
    bodyTextOverride: String? = nil,
    targetProfile: SiteProfile? = nil
  ) async throws -> RSSArticleAISummary {
    try Task.checkCancellation()
    let lane = AIGenerationLane.rssSummary(UUID())
    let generation = beginAIRequest(lane, updatesPresentation: false)
    let profile = targetProfile ?? store.activeProfile
    let authorization = bindNonStreamingAuthorization(lane, profile: profile)
    let taxonomy = siteTaxonomyTagsAndCategories(for: profile)
    defer { finishAIRequest(lane, generation: generation) }
    return try await awaitAIRequest(lane, generation: generation) { [self] in
      let apiKey = try aiChatAvailableAPIKey(for: profile)
      let assistant = aiPublishingAssistantService.authorizingNonStreamingRequests {
        @MainActor [weak self] in
        guard let self else { throw CancellationError() }
        try self.checkNonStreamingAuthorization(
          authorization,
          apiKey: apiKey,
          lane: lane,
          generation: generation
        )
      }
      return try await assistant.summarizeRSSArticle(
        article: article,
        bodyTextOverride: bodyTextOverride,
        availableSiteTags: taxonomy.tags,
        availableSiteCategories: taxonomy.categories,
        config: authorization.config,
        apiKey: apiKey
      )
    }
  }

  func siteTaxonomyTagsAndCategories(
    for profile: SiteProfile
  ) -> (tags: [String], categories: [String]) {
    var tags: [String] = profile.defaultTags
    var categories: [String] = profile.defaultCategories
    for draft in store.drafts where !draft.isPrivate && draft.belongs(toSiteProfileID: profile.id) {
      tags.append(contentsOf: draft.tags)
      categories.append(contentsOf: draft.categories)
    }
    return (
      tags: RSSArticle.normalizedTags(tags),
      categories: RSSArticle.normalizedTags(categories)
    )
  }
}
