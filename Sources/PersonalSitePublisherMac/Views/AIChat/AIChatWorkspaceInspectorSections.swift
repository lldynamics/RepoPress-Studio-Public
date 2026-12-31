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

struct AIChatStarterPromptItem: Identifiable {
  let id: String
  let title: LocalizedStringKey
  let systemImage: String
  let prompt: String

  static func items(hasDraft: Bool) -> [Self] {
    if hasDraft {
      return [
        Self(
          id: "summary-seo",
          title: "提炼摘要与 SEO 建议",
          systemImage: "sparkles",
          prompt: String(
            localized: "请结合当前文章内容，提炼一段 120 字以内的发布摘要，并给出 3–5 个建议标签与标题优化方向。"
          )
        ),
        Self(
          id: "structure-flow",
          title: "梳理结构与过渡逻辑",
          systemImage: "list.bullet.indent",
          prompt: String(
            localized: "请通读当前文章，检查段落结构与过渡是否顺畅，并指出最值得强化的部分。"
          )
        ),
        Self(
          id: "polish-opening",
          title: "润色开头段落",
          systemImage: "wand.and.stars",
          prompt: String(
            localized: "请帮我优化这篇文章的开头两段，使其更吸引读者继续往下读，同时保持我原有的语气风格。"
          )
        ),
        Self(
          id: "reader-critique",
          title: "站在读者视角挑刺",
          systemImage: "person.wave.2",
          prompt: String(
            localized: "请以目标读者的视角审读全文，指出可能存在理解门槛、论据不足或表述含糊的地方。"
          )
        ),
      ]
    }
    return [
      Self(
        id: "brainstorm-outline",
        title: "构思选题与大纲",
        systemImage: "lightbulb",
        prompt: String(
          localized: "我想写一篇新文章，请围绕以下主题帮我构思 3 个切入角度并给出推荐大纲："
        )
      ),
      Self(
        id: "notes-to-draft",
        title: "将零散想法整理成初稿",
        systemImage: "doc.badge.gearshape",
        prompt: String(
          localized: "请把下面这几条零散想法整理成结构清晰的 Markdown 初稿框架："
        )
      ),
      Self(
        id: "headline-options",
        title: "打磨标题与导语方案",
        systemImage: "textformat",
        prompt: String(
          localized: "请为以下文章主题提供 5 个不同风格的标题与导语方案："
        )
      ),
    ]
  }
}

/// This is the only view subscribed to the changing assistant message. Keep
/// header actions inside it so copying mid-stream uses the visible reply.
private struct AIChatStreamingMessageRow<Content: View>: View {
  @ObservedObject var reply: AIChatStreamingReply
  let onUpdate: (UUID) -> Void
  let content: (AIPublishingChatMessage) -> Content

  var body: some View {
    content(reply.message)
      .onChange(of: reply.message.content) { _, _ in onUpdate(reply.messageID) }
  }
}

struct AIChatConversationInspectorSection: View {
  @Environment(\.showPublishChecks) private var showPublishChecks
  let context: AIChatInspectorConversationContext
  let actions: AIChatContextInspectorActions
  let isAIKeyMissing: Bool
  let configureAIConnection: () -> Void
  let onStreamingUpdate: (UUID) -> Void
  @State private var copiedMessageID: UUID?

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if context.messages.isEmpty {
        if isAIKeyMissing {
          AIChatMissingKeyEmptyState(configureAIConnection: configureAIConnection)
            .frame(minHeight: 130)
        } else {
          VStack(spacing: WorkbenchSpacing.card) {
            EmptyStateView(
              title: "开始对话",
              message: context.draft == nil
                ? "在下方输入问题，AI 不会自动读取写作草稿。"
                : "在下方输入问题，AI 会结合上方所示的写作草稿回答。",
              systemImage: "bubble.left.and.text.bubble.right",
              density: .compactPane
            )
            .accessibilityIdentifier("ai-assistant-empty-state")
            .frame(minHeight: 110)

            if let populateInput = actions.populateInput {
              VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                ForEach(AIChatStarterPromptItem.items(hasDraft: context.draft != nil)) { item in
                  Button {
                    populateInput(item.prompt)
                  } label: {
                    HStack(spacing: WorkbenchSpacing.icon) {
                      Image(systemName: item.systemImage)
                        .font(.workbenchMetadata)
                        .foregroundStyle(.workbenchSecondary)
                        .frame(width: WorkbenchIconSize.toolbar)
                      Text(item.title)
                        .font(.workbenchSupporting)
                        .foregroundStyle(.primary)
                      Spacer(minLength: 0)
                      Image(systemName: "arrow.down.right")
                        .font(.workbenchMetadata)
                        .foregroundStyle(.workbenchSecondary)
                    }
                    .padding(.horizontal, WorkbenchSpacing.control)
                    .padding(.vertical, WorkbenchSpacing.icon)
                    .background(
                      WorkbenchBackgroundStyle.card,
                      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
                    )
                  }
                  .buttonStyle(
                    WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control)
                  )
                  .help(String(localized: "填入输入框，可微调后按 ⌘Return 发送"))
                  .accessibilityIdentifier("ai-starter-prompt-\(item.id)")
                }
              }
              .accessibilityElement(children: .contain)
              .accessibilityIdentifier("ai-assistant-starter-prompts")
            }
          }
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

        messageRows { message in
          AIChatMessageSurface(
            role: message.role,
            timestamp: message.createdAt,
            headerAccessory: {
              AnyView(messageHeaderAccessory(for: message))
            }
          ) {
            if message.role == .assistant {
              let presentation = AIChatAssistantMessagePresentationPolicy.mode(
                role: message.role,
                messageID: message.id,
                latestMessageID: latestMessageID,
                isChatRunning: context.streamingReply != nil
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

            if message.role == .assistant, message.automationPlan == nil,
              !message.isTruncated, context.draft != nil,
              let index = context.messages.firstIndex(where: { $0.id == message.id }),
              let request = context.messages[..<index].last(where: { $0.role == .user }),
              ["审稿", "发布前", "发布风险", "review", "proofread"].contains(where: {
                request.content.localizedCaseInsensitiveContains($0)
              })
            {
              HStack {
                Button("复制建议") { actions.copyReply(message) }
                if let showPublishChecks {
                  Button("查看发布检查", action: showPublishChecks)
                }
              }.controlSize(.small)
            } else if message.role == .assistant,
              message.automationPlan == nil,
              message.allowsDraftAppend,
              !message.isTruncated,
              !context.isChatRunning,
              let draft = context.draft
            {
              HStack(spacing: WorkbenchSpacing.control) {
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

  private func messageRows<Row: View>(
    @ViewBuilder content: @escaping (AIPublishingChatMessage) -> Row
  ) -> some View {
    ForEach(context.messages) { message in
      if let reply = context.streamingReply, reply.messageID == message.id {
        AIChatStreamingMessageRow(reply: reply, onUpdate: onStreamingUpdate, content: content)
      } else {
        content(message)
      }
    }
  }

  @ViewBuilder
  private func messageHeaderAccessory(for message: AIPublishingChatMessage) -> some View {
    let isCopied = copiedMessageID == message.id
    HStack(spacing: WorkbenchSpacing.tight) {
      if message.role == .user, let populateInput = actions.populateInput {
        Button {
          populateInput(AIPublishingChatMessageCompositionService.displayContent(for: message))
        } label: {
          Image(systemName: "arrow.uturn.down")
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .foregroundStyle(.workbenchSecondary)
        .help(String(localized: "填入输入框重新编辑"))
        .accessibilityLabel(String(localized: "填入输入框重新编辑"))
        .accessibilityIdentifier("ai-message-reuse-\(message.id.uuidString)")
      }

      Button {
        actions.copyReply(message)
        copiedMessageID = message.id
        let currentID = message.id
        Task { @MainActor in
          do {
            try await Task.sleep(for: .seconds(1.5))
            if copiedMessageID == currentID {
              copiedMessageID = nil
            }
          } catch {}
        }
      } label: {
        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .foregroundStyle(isCopied ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
      .help(isCopied ? String(localized: "已复制") : String(localized: "复制"))
      .accessibilityLabel(String(localized: "复制"))
    }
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
