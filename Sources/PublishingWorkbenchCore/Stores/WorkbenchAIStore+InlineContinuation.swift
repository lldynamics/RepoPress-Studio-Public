import Foundation
import PublishingMarkdownCore

extension WorkbenchAIStore {
  /// Binds inline completion to the unflushed body shown at the cursor.
  public func inlineContinuation(
    for draftID: UUID,
    body: String,
    bufferRevision: UInt64,
    cursorUTF16Location: Int
  ) async -> AIPublishingActionResult? {
    guard !Task.isCancelled, let draft = store.draft(for: draftID) else { return nil }
    let buffer = store.draftBodyEditorBuffer(for: draftID)
    guard buffer.revision == bufferRevision,
      buffer.bodyMarkdown.utf16.elementsEqual(body.utf16),
      let window = MarkdownInlineAIContextService().window(
        in: body, cursorUTF16Location: cursorUTF16Location
      )
    else { return nil }

    // A cursor or window boundary may cut through a credential or local path.
    // Scan the original covered lines before either split obscures its syntax.
    let source = body as NSString
    let coveredLines = source.substring(with: source.lineRange(for: window.sourceRange))
    guard AIOutboundPayloadPrivacyService().sanitize(coveredLines).text == coveredLines else {
      return nil
    }

    let lane = AIGenerationLane.inlineCompletion(draftID)
    let generation = beginAIRequest(lane, updatesPresentation: false)
    defer { finishAIRequest(lane, generation: generation) }
    let profile = store.profile(for: draft)
    let authorization = bindNonStreamingAuthorization(lane, profile: profile)
    guard !draft.isPrivate || authorization.config.isLocalEndpoint else {
      return nil
    }
    aiRequests[lane]?.contextCheck = { [weak self] in
      guard let self, let current = self.store.draft(for: draftID),
        current.scope == draft.scope,
        current.siteProfileID == draft.siteProfileID,
        current.title.utf16.elementsEqual(draft.title.utf16),
        current.isPrivate == draft.isPrivate,
        self.store.profile(for: current) == profile
      else { return false }
      let currentBuffer = self.store.draftBodyEditorBuffer(for: draftID)
      return currentBuffer.revision == bufferRevision
        && currentBuffer.bodyMarkdown.utf16.elementsEqual(body.utf16)
    }

    do {
      return try await awaitAIRequest(lane, generation: generation) { [self] in
        let apiKey = try aiChatAvailableAPIKey(for: profile)
        let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
          guard let self else { throw CancellationError() }
          try self.checkNonStreamingAuthorization(
            authorization, apiKey: apiKey, lane: lane, generation: generation
          )
        }
        try authorize()
        let assistant = aiPublishingAssistantService.authorizingNonStreamingRequests {
          @MainActor in try authorize()
        }
        let result = try await assistant.inlineContinuation(
          title: draft.title, window: window, config: authorization.config, apiKey: apiKey
        )
        try authorize()
        return result
      }
    } catch {
      // This passive suggestion never replaces explicit action status.
      return nil
    }
  }
}
