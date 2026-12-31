import Foundation
import PublishingAICore

struct AIGeneralChatRetryAttempt: Equatable {
  let previousState: AIGeneralChatManualRetryState
  let previousTailID: UUID?
  let replacesLastMessage: Bool

  func removeReplacedMessage(from messages: inout [AIPublishingChatMessage]) {
    guard replacesLastMessage, messages.last?.id == previousTailID else { return }
    messages.removeLast()
  }

  func appendReply(_ reply: AIPublishingChatMessage, to messages: inout [AIPublishingChatMessage]) {
    removeReplacedMessage(from: &messages)
    messages.append(reply)
  }
}

/// Stream updates for a regeneration are visible in chat without changing the saved transcript.
@MainActor
struct AIGeneralChatRetryPreview {
  let attempt: AIGeneralChatRetryAttempt
  let reply: AIChatStreamingReply

  var operationID: UUID { reply.operationID }
  var message: AIPublishingChatMessage { reply.message }

  func applying(to conversation: AIConversation) -> AIConversation {
    guard !conversation.isArchived, conversation.id == attempt.previousState.conversationID,
      conversation.messages.last?.id == attempt.previousTailID
    else { return conversation }
    var displayed = conversation
    attempt.appendReply(message, to: &displayed.messages)
    return displayed
  }
}

extension WorkbenchAIStore {
  func clearGeneralChatRetryPreview(operationID: UUID) {
    if generalChatRetryPreview?.operationID == operationID {
      generalChatRetryPreview = nil
    }
  }

  func generalChatPartialReply(
    conversationID: UUID, operationID: UUID, retry: AIGeneralChatRetryAttempt?
  ) -> AIPublishingChatMessage? {
    if retry != nil {
      guard let preview = generalChatRetryPreview, preview.operationID == operationID,
        !preview.message.content.trimmedForPublishing.isEmpty
      else { return nil }
      return preview.message
    }
    return aiConversations.first(where: { $0.id == conversationID })?.messages.last {
      $0.role == .assistant
    }
  }

  func commitGeneralChatRetryReply(
    _ reply: AIPublishingChatMessage, retry: AIGeneralChatRetryAttempt
  ) throws {
    let conversationID = retry.previousState.conversationID
    guard
      let conversation = aiConversations.first(where: {
        $0.id == conversationID && $0.scope == .general && !$0.isArchived
      }), conversation.messages.last?.id == retry.previousTailID
    else {
      throw CancellationError()
    }
    updateGeneralConversationMessages(conversationID) { retry.appendReply(reply, to: &$0) }
  }

  @discardableResult
  public func retryLastFailedGeneralAIChatReply(
    confirmingPossibleDuplicateCharge: Bool = false,
    conversationID: UUID? = nil,
    operationID: UUID? = nil,
    ownerToken: UUID? = nil
  ) async -> AIPublishingChatMessage? {
    guard !Task.isCancelled else { return nil }
    guard let retryState = aiGeneralChatManualRetryState else {
      store.setAIChatMessage("当前没有可重试的通用 AI 请求。")
      return nil
    }
    if let conversationID, retryState.conversationID != conversationID {
      store.setAIChatMessage("当前对话没有可重试的通用 AI 请求。")
      return nil
    }
    if let operationID, retryState.operationID != operationID {
      store.setAIChatMessage("当前通用 AI 请求已变化，未执行旧任务重试。")
      return nil
    }
    guard
      let conversation = aiConversations.first(where: {
        $0.id == retryState.conversationID && $0.scope == .general && !$0.isArchived
      })
    else {
      store.setAIChatMessage("请先切回发生错误的通用 AI 对话，再重试回复。")
      return nil
    }
    if let retryAfter = retryState.retryAfter, retryAfter > Date() {
      let remainingSeconds = max(1, Int(ceil(retryAfter.timeIntervalSinceNow)))
      store.setAIChatMessage("服务器要求稍后重试，请等待约 \(remainingSeconds) 秒。")
      return nil
    }
    if retryState.requiresDuplicateChargeConfirmation,
      !confirmingPossibleDuplicateCharge
    {
      store.setAIChatMessage(CoreL10n.text("再次生成可能产生重复内容和费用，请确认后手动重新生成。"))
      return nil
    }
    guard let boundConnectionProfileID = conversation.connectionProfileID,
      let connection = store.aiConnectionProfile(for: boundConnectionProfileID)
    else {
      store.setAIChatMessage("当前通用对话绑定的 AI 连接档案已不存在，请先重新绑定。")
      return nil
    }
    guard allowsChatHistory(conversation, config: connection.config) else { return nil }
    do {
      _ = try aiChatAvailableAPIKey(for: connection)
    } catch {
      store.setAIChatFailureMessage(CoreL10n.format("AI 通用对话失败：%@", error.localizedDescription))
      return nil
    }
    guard
      let operationID = beginAIChatOperation(
        statusMessage: "AI 正在重新生成回复...",
        clearsManualRetryState: false,
        ownerToken: ownerToken,
        target: .generalAIConversation(conversation.id)
      )
    else {
      return nil
    }

    let retry = AIGeneralChatRetryAttempt(
      previousState: retryState,
      previousTailID: conversation.messages.last?.id,
      replacesLastMessage: conversation.messages.last?.role == .assistant
    )
    aiGeneralChatManualRetryState = nil

    return await runAIChatRequestTask(operationID: operationID) { [weak self] in
      guard let self else { return nil }
      return await self.generateGeneralAIChatReply(
        conversationID: conversation.id, operationID: operationID, config: connection.config,
        retry: retry
      )
    }
  }

  func settleGeneralChatFailure(
    _ error: AIChatCompletionClientError?,
    conversationID: UUID,
    operationID: UUID,
    retry: AIGeneralChatRetryAttempt?,
    cancelledAfterPartialContent: Bool
  ) {
    guard aiChatOperationCoordinator.currentOperationID == operationID,
      generalAIChatConversation(withID: conversationID, includingArchived: false) != nil
    else { return }

    let previous = retry?.previousState
    if let error {
      guard error.supportsManualRetry else { return }
      aiGeneralChatManualRetryState = AIGeneralChatManualRetryState(
        conversationID: conversationID,
        operationID: operationID,
        requiresDuplicateChargeConfirmation: error.requiresDuplicateChargeConfirmation
          || previous?.requiresDuplicateChargeConfirmation == true,
        retryAfter: error.retryAfterSeconds.map { Date().addingTimeInterval($0) }
      )
    } else if let previous {
      aiGeneralChatManualRetryState =
        cancelledAfterPartialContent
        ? AIGeneralChatManualRetryState(
          conversationID: conversationID, operationID: operationID,
          requiresDuplicateChargeConfirmation: true, retryAfter: previous.retryAfter
        ) : previous
    }
  }
}
