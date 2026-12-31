import Foundation
import SwiftUI

struct AIChatContextInspectorContent: View {
  let state: AIChatContextInspectorState
  let actions: AIChatContextInspectorActions
  let isAIKeyMissing: Bool
  let configureAIConnection: () -> Void
  let onStreamingUpdate: (UUID) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let conversation = state.conversation {
        AIChatConversationInspectorSection(
          context: conversation,
          actions: actions,
          isAIKeyMissing: isAIKeyMissing,
          configureAIConnection: configureAIConnection,
          onStreamingUpdate: onStreamingUpdate
        )
        AIChatRelatedSuggestionsInspectorSection(context: conversation, actions: actions)
      } else if isAIKeyMissing {
        AIChatMissingKeyEmptyState(configureAIConnection: configureAIConnection)
          .frame(minHeight: 130)
      } else {
        EmptyStateView(
          title: "没有上下文",
          message: "选择文章后，这里显示 AI 对话上下文。",
          systemImage: "sparkles",
          density: .compactPane
        )
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct AIChatInspectorSection<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(verbatim: title)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
