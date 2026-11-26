import PublishingWorkbenchCore
import SwiftUI

struct AIChatMissingKeyEmptyState: View {
  let configureAIConnection: () -> Void

  var body: some View {
    VStack(spacing: WorkbenchSpacing.control) {
      Label(String(localized: "未配置 API Key"), systemImage: "key.horizontal")
        .font(.workbenchHeadline)
      Text("先配置 AI 连接，再返回此处继续对话；当前输入会保留。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      Button(String(localized: "配置 AI 连接")) {
        configureAIConnection()
      }
      .workbenchProminentActionStyle()
      .accessibilityIdentifier("ai-assistant-configure-connection")
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, WorkbenchSpacing.card)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ai-assistant-missing-key-empty-state")
  }
}

struct AIChatConversationInspectorSection: View {
  let context: AIChatInspectorConversationContext
  let actions: AIChatContextInspectorActions
  let isAIKeyMissing: Bool
  let configureAIConnection: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if context.messages.isEmpty {
        if isAIKeyMissing {
          AIChatMissingKeyEmptyState(configureAIConnection: configureAIConnection)
            .frame(minHeight: 130)
        } else {
          ContentUnavailableView(
            String(localized: "开始对话"),
            systemImage: "bubble.left.and.text.bubble.right",
            description: Text(
              context.draft == nil
                ? String(localized: "在下方输入问题，AI 不会自动读取写作草稿。")
                : String(localized: "在下方输入问题，AI 会结合上方所示的写作草稿回答。")
            )
          )
          .accessibilityIdentifier("ai-assistant-empty-state")
          .frame(minHeight: 130)
        }
      } else {
        if context.totalMessageCount > context.messages.count {
          Button {
            actions.loadEarlierMessages()
          } label: {
            Label(
              String(
                format: String(localized: "加载更早消息（已显示 %lld/%lld）"),
                Int64(context.messages.count),
                Int64(context.totalMessageCount)
              ),
              systemImage: "clock.arrow.circlepath"
            )
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        }

        ForEach(context.messages) { message in
          AIChatMessageSurface(
            role: message.role,
            timestamp: message.createdAt,
            headerAccessory: message.role == .assistant
              ? {
                AnyView(
                  Button {
                    actions.copyReply(message)
                  } label: {
                    Image(systemName: "doc.on.doc")
                  }
                  .buttonStyle(
                    WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control)
                  )
                  .foregroundStyle(.workbenchSecondary)
                  .help(String(localized: "复制"))
                  .accessibilityLabel(String(localized: "复制"))
                )
              }
              : nil
          ) {
            if message.role == .assistant {
              let presentation = AIChatAssistantMessagePresentationPolicy.mode(
                role: message.role,
                messageID: message.id,
                latestMessageID: latestMessageID,
                isChatRunning: context.isChatRunning
              )
              AIChatAssistantMessageContent(
                content: AIPublishingChatMessageCompositionService.displayContent(for: message),
                presentation: presentation,
                actions: actions,
                draft: context.draft
              )
              .equatable()
              if message.isTruncated {
                Label(AIPublishingTruncationNotice.marker, systemImage: "exclamationmark.triangle")
                  .font(.workbenchMetadata.weight(.medium))
                  .foregroundStyle(WorkbenchTheme.warning)
                  .fixedSize(horizontal: false, vertical: true)
                  .accessibilityIdentifier("ai-chat-truncated-marker")
              }
            } else {
              Text(verbatim: AIPublishingChatMessageCompositionService.displayContent(for: message))
                .font(.workbenchBody)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            }

            if !message.contextReferences.isEmpty {
              Label(
                AIChatContextReferencePresentation.summary(
                  for: message.contextReferences
                ),
                systemImage: "at"
              )
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .fixedSize(horizontal: false, vertical: true)
            }

            if !message.knowledgeCitations.isEmpty {
              knowledgeCitations(message.knowledgeCitations)
            }

            if !message.toolRuns.isEmpty {
              AIChatToolRunCard(runs: message.toolRuns)
            }

            if !message.isTruncated, let payload = message.structuredEditPayload,
              let draft = context.draft
            {
              AIChatStructuredEditReviewCard(
                message: message,
                payload: payload,
                preview: { review in
                  actions.previewStructuredEdits(
                    message,
                    review,
                    draft
                  )
                },
                recordDecision: actions.recordStructuredEditFeedback
              )
            }

            if !message.isTruncated, let plan = message.translationDraftPlan {
              AIChatTranslationDraftCard(plan: plan) {
                actions.createTranslationDraft(plan)
              }
            }

            if !message.isTruncated, let plan = message.automationPlan,
              let draft = context.draft
            {
              AIChatAutomationPlanCard(
                message: message,
                plan: plan,
                conversationID: context.conversationID,
                currentDraft: draft,
                isChatRunning: context.isChatRunning,
                isAutomationRunning: context.isAutomationRunning,
                latestRunRecord: context.automationRunRecords.first {
                  $0.planID == plan.id && ($0.hasRollback || $0.rolledBackAt != nil)
                } ?? context.automationRunRecords.first { $0.planID == plan.id },
                actions: actions
              )
            }

            if message.id == latestAssistantMessageID,
              !message.followUpSuggestions.isEmpty,
              let draft = context.draft
            {
              AIChatFollowUpSuggestionsView(
                suggestions: message.followUpSuggestions,
                isChatRunning: context.isChatRunning,
                draft: draft
              ) { suggestion in
                actions.sendMessage(suggestion.prompt, draft)
              }
            }

            if message.role == .assistant {
              HStack(spacing: 8) {
                if message.id == latestAssistantMessageID,
                  message.automationPlan == nil,
                  message.allowsDraftAppend,
                  !message.isTruncated,
                  !context.isChatRunning,
                  let draft = context.draft
                {
                  Button {
                    actions.appendReply(message, draft)
                  } label: {
                    Label(
                      message.knowledgeCitations.isEmpty
                        ? String(localized: "预览并追加")
                        : String(localized: "预览并附引用"),
                      systemImage: "rectangle.split.2x1"
                    )
                  }
                  .controlSize(.small)
                }

              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          .id(message.id)
          .contextMenu {
            if let draft = context.draft {
              Button {
                actions.branchConversation(message.id, draft)
              } label: {
                Label("从这条消息处分支对话", systemImage: "arrow.triangle.branch")
              }
              .disabled(context.isChatRunning)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var latestAssistantMessageID: AIPublishingChatMessage.ID? {
    context.messages.last(where: { $0.role == .assistant })?.id
  }

  private var latestMessageID: AIPublishingChatMessage.ID? {
    context.messages.last?.id
  }

  @ViewBuilder
  private func knowledgeCitations(_ citations: [KnowledgeCitation]) -> some View {
    Divider()
    VStack(alignment: .leading, spacing: 5) {
      Label(String(localized: "资料库引用"), systemImage: "books.vertical")
        .font(.workbenchCardTitle)
        .foregroundStyle(.workbenchSecondary)

      ForEach(citations) { citation in
        VStack(alignment: .leading, spacing: 4) {
          HStack(alignment: .firstTextBaseline) {
            Text("[\(citation.id)] \(citation.title)")
              .font(.workbenchItemTitle)
            Spacer(minLength: 8)
            Button {
              actions.openCitation(citation)
            } label: {
              Label(String(localized: "打开原文"), systemImage: "arrow.up.forward.square")
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
            .font(.workbenchButtonLabel)
            .foregroundStyle(.workbenchSecondary)
          }
          if let locator = citation.locator?.nilIfEmpty {
            Text(locator)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          Text(citation.excerpt)
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(3)
            .textSelection(.enabled)
        }
      }
    }
  }
}

struct AIChatRelatedSuggestionsInspectorSection: View {
  let context: AIChatInspectorConversationContext
  let actions: AIChatContextInspectorActions

  var body: some View {
    if let draft = context.draft, !context.relatedSuggestions.isEmpty {
      AIChatInspectorSection(String(localized: "关联文章建议")) {
        ForEach(context.relatedSuggestions) { suggestion in
          VStack(alignment: .leading, spacing: 5) {
            Text(suggestion.targetTitle)
              .font(.workbenchItemTitle)
              .workbenchTruncatedTitle(suggestion.targetTitle)
            Text(suggestion.reason)
              .font(.workbenchSupporting)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(2)
            Text(suggestion.targetPath)
              .font(.workbenchMetadata.monospaced())
              .foregroundStyle(.workbenchSecondary)
              .workbenchTruncatedIdentity(suggestion.targetPath)

            HStack {
              Button {
                actions.sendMessage(suggestion.prompt, draft)
              } label: {
                Label(
                  String(localized: "让 AI 写内链段落"),
                  systemImage: "sparkles"
                )
              }
              .disabled(context.isChatRunning)

              Button {
                actions.selectDraft(suggestion.targetDraftID)
              } label: {
                Label(String(localized: "打开目标"), systemImage: "arrow.forward.circle")
              }
            }
            .controlSize(.small)
          }

          if suggestion.id != context.relatedSuggestions.last?.id {
            Divider()
          }
        }
      }
    }
  }
}
