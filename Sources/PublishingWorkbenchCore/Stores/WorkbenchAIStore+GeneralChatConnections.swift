import Foundation
import PublishingAICore

extension WorkbenchAIStore {
  @discardableResult
  public func startNewGeneralAIChatConversation(
    connectionProfileID: UUID? = nil
  ) -> AIConversation? {
    guard !isAIChatRunning else {
      aiChatMessage = "请先停止当前 AI 回复，再新建对话。"
      return nil
    }
    let connection: AIConnectionProfile
    if let connectionProfileID {
      guard let requestedConnection = store.aiConnectionProfile(for: connectionProfileID) else {
        aiChatMessage = "找不到指定的 AI 连接档案，未创建通用对话。"
        return nil
      }
      connection = requestedConnection
    } else {
      connection = store.activeAIConnectionProfile
    }
    guard !connection.config.isRetiredAccountConnection else {
      aiChatMessage = AIChatCompletionClientError.retiredAccountConnection.localizedDescription
      return nil
    }
    let now = Date()
    let conversation = AIConversation(
      scope: .general,
      connectionProfileID: connection.id,
      contextMode: .general,
      createdAt: now
    )
    aiConversations.append(conversation)
    activeAIConversationIDsByScope[generalConversationScopeKey] = conversation.id
    aiGeneralChatManualRetryState = nil
    aiChatMessage = "已新建通用 AI 对话。"
    store.save()
    return conversation
  }

  @discardableResult
  public func setGeneralAIChatConnectionProfile(
    _ connectionProfileID: UUID,
    conversationID: UUID? = nil
  ) -> Bool {
    guard !isAIChatRunning else {
      aiChatMessage = "请先停止当前 AI 回复，再切换连接档案。"
      return false
    }
    guard let connection = store.aiConnectionProfile(for: connectionProfileID) else {
      aiChatMessage = "当前通用对话绑定的 AI 连接档案已不存在，请先重新绑定。"
      return false
    }
    guard !connection.config.isRetiredAccountConnection else {
      aiChatMessage = AIChatCompletionClientError.retiredAccountConnection.localizedDescription
      return false
    }
    let resolvedID = conversationID ?? activeGeneralAIChatConversationID
    guard let resolvedID,
      let index = aiConversations.firstIndex(where: {
        $0.id == resolvedID && $0.scope == .general
      })
    else { return false }
    guard allowsChatHistory(aiConversations[index], config: connection.config) else { return false }
    var updated = aiConversations
    updated[index].connectionProfileID = connectionProfileID
    updated[index].updatedAt = Date()
    aiConversations = updated
    aiChatMessage = "已切换通用 AI 连接档案。"
    store.save()
    return true
  }
}
