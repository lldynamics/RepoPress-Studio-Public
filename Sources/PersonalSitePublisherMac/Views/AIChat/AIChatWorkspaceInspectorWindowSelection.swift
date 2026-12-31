import Foundation
import PublishingWorkbenchCore

extension AIChatContextInspectorView {
  var availableChatContextReferences: [AIContextReference] {
    guard let windowID = workspaceWindowSession?.windowID else { return [] }
    if ai.chatContextMode == .general {
      return ai.availableGeneralChatContextReferences(
        windowID: windowID, connection: selectedGeneralConnectionProfile
      )
    }
    guard let draft = inspectorDraft else { return [] }
    return ai.availableChatContextReferences(
      for: draft,
      windowID: windowID
    )
  }

  func setInspectorSurfaceConversationID(_ conversationID: UUID?) {
    var updatedState = $surfaceState.wrappedValue
    updatedState.selectedConversationID = conversationID
    $surfaceState.wrappedValue = updatedState
  }

  func ensureInspectorSurfaceConversationSelection() {
    if ai.chatContextMode == .general {
      if let selectedConversationID = surfaceState.selectedConversationID,
        ai.generalChatConversation(
          withID: selectedConversationID,
          includingArchived: false
        ) != nil
      {
        return
      }
    } else if let draftID = inspectorDraft?.id {
      if let selectedConversationID = surfaceState.selectedConversationID,
        ai.chatConversations(for: draftID).contains(where: {
          $0.id == selectedConversationID
        })
      {
        return
      }
    }
    synchronizeInspectorSurfaceWithActiveConversation()
  }

  func synchronizeInspectorSurfaceWithActiveConversation(
    discarding discardedConversationID: UUID? = nil
  ) {
    var updatedState = $surfaceState.wrappedValue
    if let discardedConversationID {
      updatedState.discardState(for: discardedConversationID)
    }
    if ai.chatContextMode == .general {
      updatedState.selectedConversationID =
        ai.activeGeneralChatConversationID ?? inspectorTransientConversationID
    } else if let draftID = inspectorDraft?.id {
      updatedState.selectedConversationID =
        ai.activeChatConversationID(for: draftID) ?? draftID
    } else {
      updatedState.selectedConversationID = inspectorTransientConversationID
    }
    $surfaceState.wrappedValue = updatedState
  }

  func synchronizeInspectorConversationForContextMode(
    _ mode: AIPublishingChatContextMode
  ) {
    switch mode {
    case .general:
      let conversation =
        ai.activeGeneralChatConversation
        ?? ai.startNewGeneralChatConversation(
          connectionProfileID: ai.activeChatConnectionProfile.id
        )
      setInspectorSurfaceConversationID(
        conversation?.id ?? inspectorTransientConversationID
      )
    case .site:
      setInspectorSurfaceConversationID(nil)
      ensureInspectorSurfaceConversationSelection()
      synchronizeChatDraftWithSelection()
    }
    focusComposerIfAvailable()
  }

  @discardableResult
  func startNewInspectorConversation(draft: ArticleDraft?) -> AIConversation? {
    let conversation: AIConversation?
    if ai.chatContextMode == .general {
      conversation = ai.startNewGeneralChatConversation(
        connectionProfileID: ai.activeGeneralChatConnectionProfile.id
      )
    } else {
      conversation = ai.startNewChatConversation(draft: draft)
    }
    guard let conversation else {
      return nil
    }
    setInspectorSurfaceConversationID(conversation.id)
    return conversation
  }
}
