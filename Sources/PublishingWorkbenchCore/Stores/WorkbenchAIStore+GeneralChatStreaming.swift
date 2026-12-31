import Foundation
import PublishingAICore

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
      historyAccess: attempt.historyAccess,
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
      historyAccess: attempt.historyAccess,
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
    let liveReply = beginStreamingReply(
      operationID: operationID, conversationID: conversationID, message: assistantMessage
    )
    defer { finishStreamingReply(liveReply) }
    if retry == nil {
      updateGeneralConversationMessages(conversationID) { $0.append(assistantMessage) }
    }
    // A retry keeps its previous reply until the first update arrives.
    var buffer = ChatStreamBuffer(interval: aiChatStreamPublishInterval, immediate: retry != nil)

    func publishStreamMessage(streaming: Bool) {
      if let retry {
        // Reveal the replacement once. Subsequent chunks belong to this
        // bubble alone and never enter the saved transcript before commit.
        liveReply.update(assistantMessage)
        if streamingReply === liveReply, generalChatRetryPreview?.operationID != operationID {
          generalChatRetryPreview = AIGeneralChatRetryPreview(attempt: retry, reply: liveReply)
        }
        return
      }
      if streaming {
        liveReply.update(assistantMessage)
        if workspace.replaceStreamingTail(
          assistantMessage, conversationID: conversationID, scope: .general
        ) {
          return
        }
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
      guard buffer.flush(into: &assistantMessage, force: force) else { return }
      publishStreamMessage(streaming: true)
      buffer.didPublish()
    }

    do {
      for try await update in replyStream.updates {
        try checkAIChatOperation(operationID)
        buffer.append(update, to: &assistantMessage)
        flushPendingStreamUpdate(force: update.isFinished)
      }
      try checkAIChatOperation(operationID)
      flushPendingStreamUpdate(force: true)
      try ChatStreamBuffer.finish(&assistantMessage)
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

/// Buffer content and the most recent usage together. Each caller owns the
/// publication target, authorization checks and handling of partial replies.
struct ChatStreamBuffer {
  private let interval: Duration
  private var nextPublishAt: ContinuousClock.Instant
  private var content = ""
  private var usage: AIChatTokenUsage?

  init(interval: Duration, immediate: Bool = false) {
    self.interval = interval
    nextPublishAt = .now.advanced(by: immediate ? .zero : interval)
  }

  mutating func append(_ update: AIChatStreamUpdate, to message: inout AIPublishingChatMessage) {
    content += update.contentDelta
    if let tokenUsage = update.tokenUsage { usage = tokenUsage }
    if update.isTruncated { message.isTruncated = true }
  }

  mutating func flush(into message: inout AIPublishingChatMessage, force: Bool) -> Bool {
    guard !content.isEmpty || usage != nil, force || .now >= nextPublishAt else { return false }
    message.content += content
    if let usage { message.tokenUsage = usage }
    content = ""
    usage = nil
    return true
  }

  mutating func didPublish() {
    nextPublishAt = .now.advanced(by: interval)
  }

  static func finish(_ message: inout AIPublishingChatMessage) throws {
    let text = message.content.trimmedForPublishing
    guard !text.isEmpty else {
      throw message.isTruncated
        ? AIChatCompletionClientError.outputLimitReachedBeforeContent
        : AIChatCompletionClientError.emptyContent
    }
    message.content = text
    message.allowsDraftAppend = !message.isTruncated
  }
}
