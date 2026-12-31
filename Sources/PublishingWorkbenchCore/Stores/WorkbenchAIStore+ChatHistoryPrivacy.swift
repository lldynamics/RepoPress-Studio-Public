import Foundation
import PublishingAICore

/// Keep the original provenance across approval, message retention and stream
/// setup. Filtering a reference cannot remove an earlier answer quoting it.
struct AIChatHistoryAccess: Sendable {
  let id: UUID
  let scope: AIConversationScope
  let requiresLocalModel: Bool
  let references: [AIContextReference]

  init(_ conversation: AIConversation) {
    id = conversation.id
    scope = conversation.scope
    requiresLocalModel = conversation.requiresLocalModel
    references = conversation.messages.flatMap(\.contextReferences)
  }
}

extension WorkbenchAIStore {
  private func requiresLocalHistory(_ history: AIChatHistoryAccess) -> Bool {
    if history.requiresLocalModel { return true }
    if let id = history.scope.draftID, store.draft(for: id)?.isPrivate != false { return true }
    return history.references.contains { !permitsChatReference($0, localEndpoint: false) }
  }

  func requiresLocalHistory(_ conversation: AIConversation?) -> Bool {
    guard let conversation else { return false }
    return requiresLocalHistory(AIChatHistoryAccess(conversation))
  }

  func allowsArticleHistory(for draft: ArticleDraft) -> Bool {
    let config = store.aiProviderConfig(for: store.profile(for: draft))
    return allowsChatHistory(activeAIChatConversation(for: draft.id), config: config)
  }

  /// Run before appending a message, which can evict the original reference.
  func allowsChatHistory(_ conversation: AIConversation?, config: AIProviderConfig) -> Bool {
    guard let conversation, requiresLocalHistory(conversation) else { return true }
    // A legacy transcript can first be encountered during a blocked rebind.
    // Persist that evidence before the article can be made public or removed.
    if !conversation.messages.isEmpty { markChatHistoryLocal(conversation.id) }
    guard config.isLocalEndpoint else {
      store.setAIChatMessage(
        PrivateRemoteAIError.localHistoryRequiresLocalModel.localizedDescription)
      return false
    }
    return true
  }

  func markChatHistoryLocal(_ conversationID: UUID) {
    guard let index = aiConversations.firstIndex(where: { $0.id == conversationID }),
      !aiConversations[index].requiresLocalModel
    else { return }
    aiConversations[index].requiresLocalModel = true
    store.scheduleAutosave()
  }

  func requireChatHistoryAccess(
    _ history: AIChatHistoryAccess, config: AIProviderConfig
  ) throws {
    guard
      let current = aiConversations.first(where: {
        $0.id == history.id && $0.scope == history.scope && !$0.isArchived
      })
    else { throw AIOutboundPayloadConfirmationError.drifted }
    guard requiresLocalHistory(history) || requiresLocalHistory(current) else { return }
    markChatHistoryLocal(history.id)
    guard config.isLocalEndpoint else { throw PrivateRemoteAIError.localHistoryRequiresLocalModel }
  }
}
