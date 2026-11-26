import Foundation

extension WorkbenchAIStore {
  func updateGeneralConversationMessages(
    _ conversationID: UUID,
    streaming: Bool = false,
    update: (inout [AIPublishingChatMessage]) -> Void
  ) {
    if streaming {
      let conversations = aiConversations
      guard
        let index = conversations.firstIndex(where: {
          $0.id == conversationID && $0.scope == .general
        })
      else { return }
      // Keep a stream tick out of the collection-wide retention path. The
      // completed, cancelled, and error boundaries deliberately call this
      // method without `streaming` so their payload is normalised before it
      // can be persisted.
      var state = conversations[index].sessionState
      update(&state.messages)
      replaceAIConversationStreaming(at: index, with: state)
      return
    }
    _ = updateGeneralConversation(conversationID) { conversation in
      update(&conversation.messages)
    }
  }

  func generateCompleteGeneralAIChatReply(
    attempt: AIAuthorizedGeneralChatAttempt,
    conversationID: UUID,
    operationID: UUID,
    apiKey: String?,
    retry: AIGeneralChatRetryAttempt?
  ) async throws -> AIPublishingChatMessage {
    let config = attempt.providerConfig
    let connectionID = attempt.connectionProfileID
    let assistant = authorizedChatAssistant(
      operationID: operationID, config: config, connectionID: connectionID,
      knowledgeBindings: attempt.knowledgeAuthorizationBindings,
      knowledgePolicy: attempt.knowledgePolicy, apiKey: apiKey
    ) { [weak self] in
      guard let self else { throw CancellationError() }
      return try self.currentGeneralAIChatAPIKey(
        conversationID: conversationID, matching: config,
        connectionProfileID: connectionID
      )
    }
    let message = try await assistant.completePrepared(attempt.transport, apiKey: apiKey)
    try checkAIChatOperation(operationID)
    if retry == nil {
      updateGeneralConversationMessages(conversationID) { $0.append(message) }
    }
    return message
  }

  func generateStreamingGeneralAIChatReply(
    attempt: AIAuthorizedGeneralChatAttempt,
    conversationID: UUID,
    operationID: UUID,
    apiKey: String?,
    retry: AIGeneralChatRetryAttempt?
  ) async throws -> AIPublishingChatMessage {
    let providerConfig = attempt.providerConfig
    let connectionID = attempt.connectionProfileID
    let assistant = authorizedChatAssistant(
      operationID: operationID,
      config: providerConfig,
      connectionID: connectionID,
      knowledgeBindings: attempt.knowledgeAuthorizationBindings,
      knowledgePolicy: attempt.knowledgePolicy,
      apiKey: apiKey
    ) { [weak self] in
      guard let self else { throw CancellationError() }
      return try self.currentGeneralAIChatAPIKey(
        conversationID: conversationID,
        matching: providerConfig,
        connectionProfileID: connectionID
      )
    }
    let replyStream = try await assistant.streamPrepared(
      attempt.transport,
      apiKey: apiKey
    )
    try checkAIChatOperation(operationID)
    var assistantMessage = replyStream.initialMessage
    if retry == nil {
      updateGeneralConversationMessages(conversationID) { $0.append(assistantMessage) }
    }
    let clock = ContinuousClock()
    var pendingContent = ""
    var pendingTokenUsage: AIChatTokenUsage?
    // Keep the old reply visible until the retry has its first stream update.
    var nextPublishAt =
      retry == nil ? clock.now.advanced(by: aiChatStreamPublishInterval) : clock.now

    func publishStreamMessage(streaming: Bool) {
      if let retry {
        generalChatRetryPreview = AIGeneralChatRetryPreview(
          operationID: operationID, attempt: retry, message: assistantMessage
        )
        return
      }
      updateGeneralConversationMessages(conversationID, streaming: streaming) { messages in
        if let index = messages.firstIndex(where: { $0.id == assistantMessage.id }) {
          messages[index] = assistantMessage
        }
      }
    }

    func discardStreamMessage() {
      guard retry == nil else { return }
      updateGeneralConversationMessages(conversationID) { messages in
        messages.removeAll { $0.id == assistantMessage.id }
      }
    }

    func flushPendingStreamUpdate(force: Bool = false) {
      guard !pendingContent.isEmpty || pendingTokenUsage != nil else { return }
      guard force || clock.now >= nextPublishAt else { return }
      assistantMessage.content += pendingContent
      pendingContent = ""
      if let tokenUsage = pendingTokenUsage {
        assistantMessage.tokenUsage = tokenUsage
        pendingTokenUsage = nil
      }
      publishStreamMessage(streaming: true)
      nextPublishAt = clock.now.advanced(by: aiChatStreamPublishInterval)
    }

    do {
      for try await update in replyStream.updates {
        try checkAIChatOperation(operationID)
        pendingContent += update.contentDelta
        if let tokenUsage = update.tokenUsage { pendingTokenUsage = tokenUsage }
        if update.isTruncated { assistantMessage.isTruncated = true }
        flushPendingStreamUpdate(force: update.isFinished)
      }
      try checkAIChatOperation(operationID)
      flushPendingStreamUpdate(force: true)
      let finalContent = assistantMessage.content.trimmedForPublishing
      guard !finalContent.isEmpty else {
        throw assistantMessage.isTruncated
          ? AIChatCompletionClientError.outputLimitReachedBeforeContent
          : AIChatCompletionClientError.emptyContent
      }
      assistantMessage.content = finalContent
      assistantMessage.allowsDraftAppend = !assistantMessage.isTruncated
      assistantMessage = assistantMessage.blockingTruncatedApplications
      if retry == nil { publishStreamMessage(streaming: false) }
      return assistantMessage
    } catch is CancellationError {
      flushPendingStreamUpdate(force: true)
      let finalContent = assistantMessage.content.trimmedForPublishing
      guard !finalContent.isEmpty else {
        discardStreamMessage()
        throw CancellationError()
      }
      assistantMessage.content = finalContent
      publishStreamMessage(streaming: false)
      throw CancellationError()
    } catch let error as AIChatCompletionClientError where error.didReceivePartialContent {
      flushPendingStreamUpdate(force: true)
      let finalContent = assistantMessage.content.trimmedForPublishing
      guard !finalContent.isEmpty else {
        discardStreamMessage()
        throw error
      }
      assistantMessage.content = finalContent
      publishStreamMessage(streaming: false)
      throw error
    } catch {
      discardStreamMessage()
      throw error
    }
  }
}
