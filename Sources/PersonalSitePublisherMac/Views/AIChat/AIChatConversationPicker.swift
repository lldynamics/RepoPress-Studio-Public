import PublishingWorkbenchCore
import SwiftUI

struct AIChatConversationPicker: View {
  let draft: ArticleDraft?
  let conversations: [AIConversation]
  let activeConversationID: AIConversation.ID?
  let isBusy: Bool
  let selectConversation: (AIConversation.ID) -> Void
  let createConversation: () -> Void
  let renameConversation: (AIConversation.ID, String?) -> Void
  let archiveConversation: (AIConversation.ID) -> Void
  let restoreConversation: (AIConversation.ID) -> Void
  let deleteConversation: (AIConversation.ID) -> Void

  @State private var searchText = ""
  @State private var showsArchivedConversations = false
  @State private var conversationPendingRename: AIConversation?
  @State private var conversationPendingDeletion: AIConversation?
  @State private var renameText = ""
  @FocusState private var isRenameFieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Text(draft == nil ? "通用 AI 对话" : "当前文章对话")
          .font(.workbenchHeadline)

        Spacer(minLength: WorkbenchSpacing.icon)

        Button {
          createConversation()
        } label: {
          Label("新对话", systemImage: "square.and.pencil")
        }
        .controlSize(.small)
        .disabled(isBusy)
        .help(String(localized: "保留当前对话并新建"))
      }

      HStack(spacing: WorkbenchSpacing.icon) {
        TextField(String(localized: "搜索对话"), text: $searchText)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("搜索 AI 对话")
          .accessibilityIdentifier("ai-conversation-search")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("清空对话搜索")
          .accessibilityLabel("清空对话搜索")
          .accessibilityIdentifier("ai-conversation-search-clear")
        }
      }

      if filteredConversations.isEmpty {
        VStack(spacing: WorkbenchSpacing.control) {
          EmptyStateView(
            title: searchText.trimmedForPublishing.isEmpty ? "还没有对话" : "没有匹配的对话",
            message: searchText.trimmedForPublishing.isEmpty
              ? "新建对话后，当前对话会保留在这里。"
              : "尝试修改搜索内容。",
            systemImage: "bubble.left.and.text.bubble.right",
            density: .compactPane
          )
          if !searchText.trimmedForPublishing.isEmpty {
            Button("清空搜索") {
              searchText = ""
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
            .controlSize(.small)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 180)
      } else {
        ScrollView {
          LazyVStack(spacing: WorkbenchSpacing.tight) {
            ForEach(filteredActiveConversations) { conversation in
              conversationRow(conversation)
            }

            if !filteredArchivedConversations.isEmpty {
              Divider()
                .padding(.vertical, WorkbenchSpacing.tight)

              Button {
                showsArchivedConversations.toggle()
              } label: {
                HStack(spacing: WorkbenchSpacing.icon) {
                  Image(
                    systemName: showsArchivedConversations ? "chevron.down" : "chevron.right"
                  )
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
                  Label(String(localized: "已归档"), systemImage: "archivebox")
                    .font(.workbenchMetadata.weight(.semibold))
                    .foregroundStyle(.workbenchSecondary)
                  Spacer()
                  Text("\(filteredArchivedConversations.count)")
                    .font(.workbenchMetadata.monospacedDigit())
                    .foregroundStyle(.workbenchSecondary)
                }
                .contentShape(Rectangle())
              }
              .buttonStyle(.borderless)
              .padding(.horizontal, WorkbenchSpacing.control)
              .accessibilityIdentifier("ai-conversation-archived-toggle")

              if showsArchivedConversations {
                ForEach(filteredArchivedConversations) { conversation in
                  conversationRow(conversation)
                }
              }
            }
          }
          .padding(.vertical, 2)
        }
        .frame(maxHeight: 300)
      }

      Label(
        String(localized: "对话内容保存在本机；API Key 使用你在设置中选择的独立保存位置。"),
        systemImage: "lock"
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 360)
    .sheet(item: $conversationPendingRename) { conversation in
      renameSheet(conversation)
    }
    .confirmationDialog(
      String(localized: "删除这个对话？"),
      isPresented: Binding(
        get: { conversationPendingDeletion != nil },
        set: { isPresented in
          if !isPresented {
            conversationPendingDeletion = nil
          }
        }
      ),
      titleVisibility: .visible,
      presenting: conversationPendingDeletion
    ) { conversation in
      Button(String(localized: "删除对话"), role: .destructive) {
        deleteConversation(conversation.id)
        conversationPendingDeletion = nil
      }
      Button("取消", role: .cancel) {
        conversationPendingDeletion = nil
      }
    } message: { conversation in
      Text(
        String(
          format: String(localized: "“%@”及其中的消息将从本机删除。"),
          title(for: conversation)
        )
      )
    }
  }

  private var filteredConversations: [AIConversation] {
    let query = searchText.trimmedForPublishing
    guard !query.isEmpty else { return conversations }
    return conversations.filter { conversation in
      title(for: conversation).localizedCaseInsensitiveContains(query)
        || preview(for: conversation).localizedCaseInsensitiveContains(query)
        || conversation.selectedModel.localizedCaseInsensitiveContains(query)
    }
  }

  private var filteredActiveConversations: [AIConversation] {
    filteredConversations.filter { !$0.isArchived }
  }

  private var filteredArchivedConversations: [AIConversation] {
    filteredConversations.filter(\.isArchived)
  }

  private func conversationRow(_ conversation: AIConversation) -> some View {
    HStack(spacing: 6) {
      Button {
        selectConversation(conversation.id)
      } label: {
        HStack(alignment: .top, spacing: 9) {
          Image(
            systemName: conversation.isArchived
              ? "archivebox"
              : (conversation.id == activeConversationID ? "checkmark.circle.fill" : "bubble.left")
          )
          .foregroundStyle(
            conversation.id == activeConversationID
              ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText
          )
          .frame(width: 16)

          VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title(for: conversation))
              .font(.workbenchBody.weight(.medium))
              .foregroundStyle(.primary)
              .lineLimit(1)

            Text(verbatim: preview(for: conversation))
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)

            HStack(spacing: WorkbenchSpacing.tight) {
              Text(
                conversation.updatedAt.formatted(
                  .relative(presentation: .named, unitsStyle: .abbreviated)))
              let messageCountText = conversation.messages.count.formatted()
              Text("·")
              Text("\(messageCountText) 条消息")

              if !conversation.selectedModel.trimmedForPublishing.isEmpty {
                Text("·")
                Text(conversation.selectedModel)
                  .lineLimit(1)
              }
            }
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          }

          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .disabled(isBusy || conversation.isArchived)
      .accessibilityAddTraits(conversation.id == activeConversationID ? .isSelected : [])
      .accessibilityLabel(title(for: conversation))
      .accessibilityValue(
        conversation.isArchived
          ? String(localized: "已归档")
          : (conversation.id == activeConversationID
            ? String(localized: "当前对话")
            : preview(for: conversation))
      )

      Menu {
        if conversation.isArchived {
          Button {
            restoreConversation(conversation.id)
          } label: {
            Label(String(localized: "恢复"), systemImage: "arrow.uturn.backward")
          }
        } else {
          Button {
            renameText = title(for: conversation)
            conversationPendingRename = conversation
          } label: {
            Label(String(localized: "重命名"), systemImage: "pencil")
          }

          Button {
            archiveConversation(conversation.id)
          } label: {
            Label(String(localized: "归档"), systemImage: "archivebox")
          }
        }

        Button(role: .destructive) {
          conversationPendingDeletion = conversation
        } label: {
          Label("删除", systemImage: "trash")
        }
      } label: {
        Image(systemName: "ellipsis")
          .frame(width: 24, height: 24)
      }
      .menuIndicator(.hidden)
      .disabled(isBusy)
      .help(String(localized: "更多对话操作"))
      .accessibilityLabel(
        String(
          format: String(localized: "%@ 的更多操作"),
          title(for: conversation)
        )
      )
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.control)
    .background {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(
          conversation.id == activeConversationID
            ? WorkbenchTheme.primary.opacity(0.10)
            : Color.clear
        )
    }
  }

  private func renameSheet(_ conversation: AIConversation) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      Text("重命名对话")
        .font(.workbenchHeadline)

      TextField("对话名称", text: $renameText)
        .textFieldStyle(.roundedBorder)
        .focused($isRenameFieldFocused)
        .accessibilityLabel("对话名称")
        .onAppear {
          isRenameFieldFocused = true
        }
        .onSubmit {
          guard !renameText.trimmedForPublishing.isEmpty else { return }
          renameConversation(conversation.id, renameText)
          conversationPendingRename = nil
        }

      HStack {
        Button(String(localized: "恢复自动标题")) {
          renameConversation(conversation.id, nil)
          conversationPendingRename = nil
        }

        Spacer()

        Button("取消", role: .cancel) {
          conversationPendingRename = nil
        }
        .keyboardShortcut(.cancelAction)

        Button("保存") {
          renameConversation(conversation.id, renameText)
          conversationPendingRename = nil
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(renameText.trimmedForPublishing.isEmpty)
      }
    }
    .padding(WorkbenchSpacing.page)
    .workbenchSheetSize(.compact)
    .onExitCommand {
      conversationPendingRename = nil
    }
  }

  private func title(for conversation: AIConversation) -> String {
    if conversation.title?.trimmedForPublishing.nilIfEmpty == nil,
      !conversation.messages.contains(where: { $0.role == .user })
    {
      return String(localized: "新对话")
    }
    if let draft {
      return AIPublishingChatConversationPresentation.displayTitle(
        conversationTitle: conversation.title,
        messages: conversation.messages,
        draft: draft,
        emptyTitle: String(localized: "AI 对话")
      )
    }
    if let firstUserMessage = conversation.messages.first(where: { $0.role == .user }) {
      return AIPublishingChatConversationPresentation.title(
        fromUserText: AIPublishingChatMessageCompositionService.displayContent(
          for: firstUserMessage),
        fallbackTitle: String(localized: "通用 AI 对话")
      )
    }
    return String(localized: "通用 AI 对话")
  }

  private func preview(for conversation: AIConversation) -> String {
    conversation.messages.last
      .map(AIPublishingChatMessageCompositionService.displayContent(for:))?
      .trimmedForPublishing
      .nilIfEmpty
      ?? String(localized: "暂无消息")
  }
}
