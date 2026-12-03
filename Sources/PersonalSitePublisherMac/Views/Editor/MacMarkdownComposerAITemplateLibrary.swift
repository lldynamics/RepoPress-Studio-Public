import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  var aiTemplateLibrary: some View {
    AIPublishingTemplateLibraryView(
      draft: previewDraft,
      selectedText: selectedText(in: editorBody),
      availabilityForAction: { kind in
        if isSelectionAIAction(kind) {
          selectionAIActionAvailability(kind, respectActiveAction: false)
        } else {
          articleAIActionAvailability(kind, respectActiveAction: false)
        }
      },
      onPerformAction: performTemplateLibraryAction,
      onUsePrompt: openTemplateLibraryPrompt
    )
  }

  func performTemplateLibraryAction(_ kind: AIPublishingActionKind) {
    if kind.articleInfoFields != nil {
      presentationState.pendingArticleInfoTemplate = kind
    } else if isSelectionAIAction(kind) {
      performSelectionAIAction(kind)
    } else {
      performArticleAIAction(kind)
    }
  }

  func handleAITemplateLibraryDismiss() {
    aiChatWorkspaceCommandAction?.sheetDidDismiss?()
    guard let kind = presentationState.pendingArticleInfoTemplate else { return }
    presentationState.pendingArticleInfoTemplate = nil
    performArticleAIAction(kind)
  }

  func openTemplateLibraryPrompt(_ prompt: AIPublishingQuickPrompt) {
    if let aiChatWorkspaceCommandAction {
      let open =
        aiChatWorkspaceCommandAction.openAfterSheetDismissal
        ?? aiChatWorkspaceCommandAction.open
      open(draft.id, prompt)
    } else {
      aiActions.openChatWorkspace(
        for: draft.id, quickPrompt: prompt, ownerWindowID: workspaceWindowSession?.windowID)
    }
  }

}

struct MarkdownInternalLinkPicker: View {
  @Environment(\.dismiss) private var dismiss
  let draft: ArticleDraft
  let drafts: [ArticleDraft]
  let profile: SiteProfile
  let selectedText: String
  let onInsert: (MarkdownInternalLinkSuggestion) -> Void
  let onOpenBacklink: (ArticleDraft.ID) -> Void
  let onInsertExternalLink: () -> Void
  @State private var query = ""
  @FocusState private var isQueryFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      panelHeader(title: "插入站内链接", systemImage: "link.badge.plus")
      Divider()
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
        TextField("搜索标题、Slug、标签或摘要", text: $query)
          .textFieldStyle(.plain)
          .focused($isQueryFocused)
          .accessibilityLabel("搜索标题、Slug、标签或摘要")
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("清空站内链接搜索")
          .accessibilityIdentifier("markdown-internal-link-search-clear")
        }
      }
      .padding(WorkbenchSpacing.card)
      Divider()

      HSplitView {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
          Text("可链接文章")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          if suggestions.isEmpty {
            EmptyStateView(
              title: "没有匹配文章",
              systemImage: "link.badge.plus",
              density: .compactPane
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            List(suggestions) { suggestion in
              Button {
                onInsert(suggestion)
                dismiss()
              } label: {
                VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                  Text(suggestion.title)
                    .foregroundStyle(.primary)
                  Text(suggestion.destination)
                    .font(.workbenchMetadata.monospaced())
                    .foregroundStyle(.workbenchSecondary)
                  if !suggestion.summary.isEmpty {
                    Text(suggestion.summary)
                      .font(.workbenchMetadata)
                      .foregroundStyle(.workbenchSecondary)
                      .lineLimit(2)
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle())
            }
            .listStyle(.inset)
          }
        }
        .padding(WorkbenchSpacing.card)
        .frame(minWidth: 360)

        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Text("反向链接")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          if backlinks.isEmpty {
            Text("还没有其他文章链接到当前文章。")
              .font(.workbenchBody)
              .foregroundStyle(.workbenchSecondary)
          } else {
            ForEach(backlinks) { backlink in
              Button {
                onOpenBacklink(backlink.sourceDraftID)
                dismiss()
              } label: {
                Label(backlink.sourceTitle, systemImage: "arrow.turn.down.left")
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle())
            }
          }
          Spacer()
          Button {
            onInsertExternalLink()
            dismiss()
          } label: {
            Label("插入外部链接模板", systemImage: "globe")
          }
        }
        .padding(WorkbenchSpacing.content)
        .frame(minWidth: 220, maxWidth: 280, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .workbenchSheetSize(.detail)
    .onAppear { isQueryFocused = true }
    .onExitCommand { dismiss() }
    .accessibilityLabel("站内链接选择器")
  }

  private var suggestions: [MarkdownInternalLinkSuggestion] {
    MarkdownInternalLinkService.suggestions(
      for: draft,
      among: drafts,
      profile: profile,
      query: query
    )
  }

  private var backlinks: [MarkdownBacklink] {
    MarkdownInternalLinkService.backlinks(to: draft, among: drafts, profile: profile)
  }

  private func panelHeader(title: String, systemImage: String) -> some View {
    HStack {
      Label(title, systemImage: systemImage)
        .font(.workbenchHeadline)
      Spacer()
      Button("完成") { dismiss() }
        .keyboardShortcut(.cancelAction)
    }
    .padding(WorkbenchSpacing.content)
  }
}
