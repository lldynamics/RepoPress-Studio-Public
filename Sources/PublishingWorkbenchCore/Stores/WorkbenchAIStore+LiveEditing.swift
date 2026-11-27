import Foundation
import PublishingAICore

extension WorkbenchAIStore {
  /// Captures only the latest unflushed body. Session consent and the request
  /// count belong to the editor controller; provider consent is rechecked here.
  public func requestLiveEditing(
    snapshot: AILiveEditingSnapshot,
    operationID: UUID
  ) async throws -> AILiveEditingResult {
    try Task.checkCancellation()
    try AILiveEditingService.validateSnapshot(snapshot)
    guard let draft = store.draft(for: snapshot.documentID) else {
      throw AILiveEditingError.unavailable
    }
    let profile = store.profile(for: draft)
    let lane = AIGenerationLane.liveEditing(snapshot.documentID)
    let generation = beginAIRequest(lane, updatesPresentation: false)
    aiRequests[lane]?.liveEditingOperationID = operationID
    let authorization = bindNonStreamingAuthorization(lane, profile: profile)
    defer { finishAIRequest(lane, generation: generation) }
    let currentSnapshot: @MainActor @Sendable () -> AILiveEditingSnapshot? = { [weak self] in
      guard let self, let current = self.store.draft(for: draft.id),
        self.store.profile(for: current) == profile,
        current.isPrivate == draft.isPrivate
      else { return nil }
      let buffer = self.store.draftBodyEditorBuffer(for: draft.id)
      return AILiveEditingSnapshot(
        documentID: draft.id, revision: buffer.revision, text: buffer.bodyMarkdown,
        selectedRange: snapshot.selectedRange, isComposing: false)
    }
    // This context does not use a persisted-body baseline: dirty editor buffers
    // are the source of truth. Revision also detects edit/revert during a send.
    aiRequests[lane]?.contextCheck = {
      guard let current = currentSnapshot() else { return false }
      return current.revision == snapshot.revision
        && current.text.utf16.elementsEqual(snapshot.text.utf16)
    }
    guard !draft.isPrivate || authorization.config.isLocalEndpoint else {
      throw AILiveEditingError.privateRemoteContent
    }
    if !authorization.config.isLocalEndpoint,
      AIOutboundPayloadPrivacyService().sanitize(snapshot.text).text != snapshot.text
    {
      return AILiveEditingResult(
        snapshot: snapshot,
        document: AIStructuredEditDocument(schemaVersion: 1, changes: [])
      )
    }
    try checkAIRequest(lane, generation: generation)
    let consent = aiDataSharingConsentStore.presentation(for: authorization.config)
    guard consent.isGranted else {
      throw AIPublishingAssistantError.dataSharingConsentRequired(
        providerName: consent.providerName, destination: consent.destination)
    }
    let apiKey = try aiChatAvailableAPIKey(for: profile)
    let modelBudget = modelBudgetForPreview(
      connectionID: authorization.connectionID, siteID: profile.id, config: authorization.config
    ).flatMap { budget in
      modelBudgetMatchesCredential(
        budget, connectionID: authorization.connectionID, config: authorization.config,
        apiKey: apiKey
      ) ? budget : nil
    }
    let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
      guard let self else { throw CancellationError() }
      try self.checkNonStreamingAuthorization(
        authorization, apiKey: apiKey, lane: lane, generation: generation)
    }
    let client = aiPublishingAssistantService.client.disablingAutomaticRecovery()
      .authorizingNonStreamingRequests { @MainActor in try authorize() }
    let service = AILiveEditingService { request in
      // Utility purpose ignores custom interactive system prompts and context.
      let prepared = try client.prepareRequest(
        request, config: authorization.config, purpose: .utilityTask, mode: .nonStreaming,
        modelBudget: modelBudget)
      guard prepared.normalizedRequest.messages == request.messages,
        let output = prepared.normalizedRequest.maximumOutputTokens,
        output > 0, output <= AILiveEditingService.maximumCompletionTokens,
        prepared.normalizedRequest.tools == nil
      else { throw AILiveEditingError.inputLimitExceeded }
      return try await client.completePrepared(
        prepared, config: authorization.config, apiKey: apiKey)
    }
    return try await awaitAIRequest(lane, generation: generation) {
      try await service.request(
        snapshot: snapshot, model: authorization.config.normalizedModel,
        authorize: authorize, currentSnapshot: currentSnapshot)
    }
  }

  public func cancelLiveEditing(documentID: UUID, operationID: UUID) {
    let lane = AIGenerationLane.liveEditing(documentID)
    guard let request = aiRequests[lane], request.liveEditingOperationID == operationID else {
      return
    }
    cancelAIRequest(lane, generation: request.generation)
  }
}
