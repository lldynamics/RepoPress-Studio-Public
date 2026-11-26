import Foundation
import PublishingKnowledgeCore

extension WorkbenchAIStore {
  public func generateRSSDigestDraft(
    request: RSSDigestGenerationRequest
  ) async throws -> RSSDigestGeneratedDraft {
    try Task.checkCancellation()
    if !request.useAISynthesis {
      return try RSSDigestSynthesisService.buildOfflineDraft(request: request)
    }

    let lane = AIGenerationLane.rssDigest(UUID())
    let generation = beginAIRequest(lane, updatesPresentation: false)
    let profile = request.targetProfile ?? store.activeProfile
    let authorization = bindNonStreamingAuthorization(lane, profile: profile)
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
      return try await assistant.synthesizeRSSDigest(
        request: request,
        config: authorization.config,
        apiKey: apiKey
      )
    }
  }
}
