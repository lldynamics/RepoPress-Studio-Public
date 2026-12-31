import PublishingAICore
import PublishingWorkbenchCore
import SwiftUI

extension AIChatContextInspectorView {
  var conversationNavigationTitle: String {
    AIChatInspectorHeaderPresentation.conversationTitle(state.conversation?.conversationTitle)
  }

  var displayedGeneralConversation: AIConversation? {
    ai.generalChatConversation(withID: inspectorSurfaceConversationID)
      ?? ai.activeGeneralChatConversation
  }

  var selectedGeneralConnectionProfile: AIConnectionProfile? {
    guard let conversation = displayedGeneralConversation else {
      guard ai.activeGeneralChatConversationID == nil,
        surfaceState.selectedConversationID == nil
          || surfaceState.selectedConversationID == inspectorTransientConversationID
      else { return nil }
      return ai.activeChatConnectionProfile
    }
    guard let connectionProfileID = conversation.connectionProfileID else { return nil }
    return ai.chatConnectionProfiles.first { $0.id == connectionProfileID }
  }

  var currentChatConnectionProfile: AIConnectionProfile? {
    ai.chatContextMode == .general
      ? selectedGeneralConnectionProfile
      : inspectorDraft.map { ai.chatConnectionProfile(for: $0) }
  }

  func refreshCurrentChatKeyAvailability() {
    guard let connection = currentChatConnectionProfile else { return }
    ai.refreshKeyAvailability(forConnectionProfileID: connection.id)
  }

  var currentAIProviderConfig: AIProviderConfig {
    if ai.chatContextMode == .general {
      return selectedGeneralConnectionProfile?.config ?? AIProviderConfig()
    }
    guard let draft = inspectorDraft else { return AIProviderConfig() }
    return ai.chatProviderConfig(for: draft)
  }

  var supportsSelectableReasoningLevel: Bool {
    if ai.chatContextMode == .general {
      guard let config = selectedGeneralConnectionProfile?.config,
        displayedGeneralConversation != nil
      else { return false }
      return AIChatInspectorHeaderPresentation.supportsSelectableReasoningLevel(
        config: config,
        hasDraft: true
      )
    }
    return AIChatInspectorHeaderPresentation.supportsSelectableReasoningLevel(
      config: currentAIProviderConfig,
      hasDraft: inspectorDraft != nil
    )
  }

  func localizedReasoningLevelTitle(_ level: AIChatReasoningLevel) -> String {
    switch level {
    case .quick:
      return String(localized: "快速")
    case .standard:
      return String(localized: "标准")
    case .deep:
      return String(localized: "深度")
    }
  }

  func localizedKnowledgePolicyTitle(_ policy: KnowledgeRetrievalPolicy) -> String {
    switch policy {
    case .off:
      return String(localized: "关闭资料库")
    case .automatic:
      return String(localized: "自动检索")
    case .pinnedOnly:
      return String(localized: "仅固定资料")
    }
  }

  func openAISettings() {
    SettingsNavigation.present(
      destination: .ai(.connection),
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }

  func openAICredentialsSettings() {
    SettingsNavigation.present(
      destination: .ai(.credentials),
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }

  var contextModeBinding: Binding<AIPublishingChatContextMode> {
    Binding(
      get: { ai.chatContextMode },
      set: { mode in
        guard mode != ai.chatContextMode, !isChatBusy else { return }
        ai.setChatContextMode(mode)
        synchronizeInspectorConversationForContextMode(mode)
      }
    )
  }

  var knowledgePolicyBinding: Binding<KnowledgeRetrievalPolicy> {
    Binding(
      get: {
        ai.chatContextMode == .general
          ? (displayedGeneralConversation?.knowledgePolicy ?? .automatic)
          : ai.chatKnowledgePolicy
      },
      set: {
        if ai.chatContextMode == .general {
          _ = ai.setGeneralChatKnowledgePolicy(
            $0,
            conversationID: displayedGeneralConversation?.id
          )
        } else {
          ai.setChatKnowledgePolicy($0)
        }
      }
    )
  }

}
