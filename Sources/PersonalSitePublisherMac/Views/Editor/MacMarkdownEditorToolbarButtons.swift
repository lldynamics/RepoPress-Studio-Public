import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownEditorToolbar {
  @ViewBuilder
  func editorActionLabel(
    _ title: LocalizedStringKey,
    systemName: String,
    showsTitle: Bool
  ) -> some View {
    if showsTitle {
      Label(title, systemImage: systemName)
        .labelStyle(.titleAndIcon)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    } else {
      Image(systemName: systemName)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
  }

  func exportButton(
    _ title: LocalizedStringKey,
    systemImage: String,
    format: MarkdownDocumentExportFormat
  ) -> some View {
    Button {
      actions.onExportDocument(format)
    } label: {
      Label(title, systemImage: systemImage)
    }
  }

  @ViewBuilder
  func splitPreviewButton(showsTitle: Bool) -> some View {
    if let onToggleSplitPreview = actions.onToggleSplitPreview {
      Button(action: onToggleSplitPreview) {
        editorActionLabel(
          actions.isSplitPreviewPresented ? "关闭分栏预览" : "分栏预览",
          systemName: "rectangle.split.2x1",
          showsTitle: showsTitle
        )
      }
      .buttonStyle(
        MarkdownEditorToolbarButtonStyle(
          showsTitle: showsTitle,
          isSelected: actions.isSplitPreviewPresented
        )
      )
      .keyboardShortcut(
        actions.isActiveEditorPane ? KeyboardShortcut("p", modifiers: [.command, .control]) : nil
      )
      .help(
        actions.isSplitPreviewPresented
          ? String(localized: "关闭内建左右分栏实时预览（⌃⌘P）")
          : String(localized: "开启内建左右分栏实时预览与同步滚动（⌃⌘P）")
      )
      .accessibilityLabel(
        actions.isSplitPreviewPresented
          ? String(localized: "关闭分栏预览")
          : String(localized: "分栏预览")
      )
      .accessibilityValue(
        actions.isSplitPreviewPresented ? String(localized: "已开启") : String(localized: "已关闭")
      )
      .accessibilityIdentifier("markdown-split-preview-button")
    }
  }

  func inlineAICompletionButton(showsTitle: Bool) -> some View {
    Button {
      actions.onRequestInlineAICompletion()
    } label: {
      editorActionLabel("行内续写（⌥\\）", systemName: "text.append", showsTitle: showsTitle)
    }
    .buttonStyle(
      MarkdownEditorToolbarButtonStyle(
        showsTitle: showsTitle,
        isSelected: false
      )
    )
    .foregroundStyle(.workbenchSecondary)
    .help(String(localized: "请求 AI 续写（Option + 反斜杠）"))
    .accessibilityLabel(String(localized: "AI 操作：续写"))
    .accessibilityValue(String(localized: "按需触发"))
    .accessibilityIdentifier("markdown-inline-ai-completion")
    .disabled(!actions.canRequestInlineAICompletion)
  }
  var convergedRewriteAction: some View {
    let isRewriteEnabled = actions.selectionAvailability(for: .rewriteSelection).isEnabled
    return Menu {
      Section("风格") {
        ForEach(AIPublishingRewriteStyle.allCases) { style in
          Button {
            actions.onPerformConvergedSelectionAIAction(
              .rewriteSelection(AIPublishingRewriteConfiguration(style: style))
            )
          } label: {
            Label(
              style.localizedDisplayName,
              systemImage: "sparkles"
            )
          }
          .disabled(!isRewriteEnabled)
        }
      }

      Divider()

      Section("处理") {
        ForEach(AIPublishingRewriteOperation.allCases.filter { $0 != .rewrite }) { operation in
          Button {
            actions.onPerformConvergedSelectionAIAction(
              .rewriteSelection(AIPublishingRewriteConfiguration(operation: operation))
            )
          } label: {
            Label(operation.localizedDisplayName, systemImage: operation.systemImage)
          }
          .disabled(!isRewriteEnabled)
        }
      }
    } label: {
      Label("改写", systemImage: "wand.and.sparkles")
    }
    .disabled(!isRewriteEnabled)
    .help("对选中文本执行改写、润色、扩写、压缩或简化")
    .accessibilityIdentifier("ai-converged-rewrite-menu")
  }

}
