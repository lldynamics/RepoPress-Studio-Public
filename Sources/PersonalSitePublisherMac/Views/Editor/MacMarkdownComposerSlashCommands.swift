import Foundation
import PublishingMarkdownCore
import SwiftUI

extension MacMarkdownComposerView {
  func buildDefaultSlashCommands(
    applySnippet: ((String) -> Bool)? = nil
  ) -> [SlashCommandItem] {
    let apply = applySnippet ?? { snippet in applySlashCommand(snippet) }
    return [
      SlashCommandItem(
        id: "h1",
        title: String(localized: "一级标题"),
        subtitle: String(localized: "# 大标题"),
        systemImage: "number"
      ) {
        _ = apply("# ")
      },
      SlashCommandItem(
        id: "h2",
        title: String(localized: "二级标题"),
        subtitle: String(localized: "## 中标题"),
        systemImage: "number"
      ) {
        _ = apply("## ")
      },
      SlashCommandItem(
        id: "h3",
        title: String(localized: "三级标题"),
        subtitle: String(localized: "### 小标题"),
        systemImage: "number"
      ) {
        _ = apply("### ")
      },
      SlashCommandItem(
        id: "code",
        title: String(localized: "代码块"),
        subtitle: String(localized: "``` 代码语法高亮"),
        systemImage: "curlybraces.square"
      ) {
        _ = apply("```swift\n\n```")
      },
      SlashCommandItem(
        id: "table",
        title: String(localized: "表格"),
        subtitle: String(localized: "| 表头 |"),
        systemImage: "tablecells"
      ) {
        _ = apply("| 列 1 | 列 2 |\n| --- | --- |\n| 内容 | 内容 |")
      },
      SlashCommandItem(
        id: "quote",
        title: String(localized: "引用块"),
        subtitle: String(localized: "> 引用文本"),
        systemImage: "text.quote"
      ) {
        _ = apply("> ")
      },
      SlashCommandItem(
        id: "callout-note",
        title: String(localized: "提示块：备注"),
        subtitle: String(localized: "> [!NOTE] 补充说明"),
        systemImage: "info.circle"
      ) {
        _ = apply("> [!NOTE]\n> ")
      },
      SlashCommandItem(
        id: "callout-warning",
        title: String(localized: "提示块：警告"),
        subtitle: String(localized: "> [!WARNING] 注意事项"),
        systemImage: "exclamationmark.triangle"
      ) {
        _ = apply("> [!WARNING]\n> ")
      },
      SlashCommandItem(
        id: "math",
        title: String(localized: "数学公式块"),
        subtitle: String(localized: "$$ LaTeX 公式 $$"),
        systemImage: "function"
      ) {
        _ = apply("$$\n\n$$")
      },
      SlashCommandItem(
        id: "task",
        title: String(localized: "任务列表"),
        subtitle: String(localized: "- [ ] 待办事项"),
        systemImage: "checklist"
      ) {
        _ = apply("- [ ] ")
      },
      SlashCommandItem(
        id: "hr",
        title: String(localized: "分隔线"),
        subtitle: String(localized: "--- 分隔线"),
        systemImage: "minus"
      ) {
        _ = apply("\n---\n")
      },
      SlashCommandItem(
        id: "ai",
        title: String(localized: "AI 操作：续写"),
        subtitle: String(localized: "使用 AI 自动生成段落"),
        systemImage: "sparkles"
      ) {
        if let applySnippet {
          guard applySnippet("") else { return }
          performArticleAIAction(.continueArticle)
        } else {
          _ = applySlashCommand("", startsAIContinuation: true)
        }
      },
    ]
  }

  func checkSlashCommandTrigger() {
    let selection = editorSessionState.selectedRange
    guard selection.length == 0,
      let query = MarkdownSlashCommandText.query(
        in: editorBody,
        caretUTF16Location: selection.location
      )
    else {
      isSlashMenuPresented = false
      return
    }

    slashCommandQuery = query
    isSlashMenuPresented = true
  }

  func applySlashCommand(_ snippet: String, startsAIContinuation: Bool = false) -> Bool {
    let location = editorSessionState.selectedRange.location
    guard
      let replaceRange = MarkdownSlashCommandText.replacementRange(
        in: editorBody,
        caretUTF16Location: location
      )
    else { return false }

    let request = MarkdownTextEditRequest(
      expectedText: editorBody,
      edit: MarkdownSmartEdit(
        replacedRange: replaceRange,
        replacement: snippet,
        selectedRange: NSRange(
          location: replaceRange.location + (snippet as NSString).length, length: 0
        )
      )
    )
    pendingSlashAIRequest = startsAIContinuation ? (request.id, draft.id) : nil
    editorEditRequest = request
    dismissSlashCommandMenu()
    return true
  }

  var activeCompletionPopoverContext: MarkdownCompletionContext? {
    guard !isSlashMenuPresented,
      let completion = markdownCursorCompletion,
      completion.kind != .slashCommand,
      !completion.candidates.isEmpty,
      dismissedCompletionTriggerLocation != completion.triggerRange.location
    else {
      return nil
    }
    return completion
  }

  @ViewBuilder
  var slashAndCompletionPopoverOverlay: some View {
    if isSlashMenuPresented {
      if let placement = contextualPopoverPlacement(
        contentSize: CGSize(width: 280, height: 250),
        preferredEdge: .below
      ) {
        MarkdownSlashCommandMenu(
          filterText: slashCommandQuery ?? "",
          items: buildDefaultSlashCommands(),
          selectedIndex: $slashCommandSelectedIndex,
          onSelect: { item in
            selectSlashCommand(item)
          },
          onDismiss: {
            dismissSlashCommandMenu()
          }
        )
        .frame(width: placement.frame.width, height: placement.frame.height)
        .position(x: placement.frame.midX, y: placement.frame.midY)
      }
    } else if let completionContext = activeCompletionPopoverContext {
      if let placement = contextualPopoverPlacement(
        contentSize: CGSize(width: 300, height: 245),
        preferredEdge: .below
      ) {
        MarkdownCursorCompletionPopover(
          context: completionContext,
          selectedIndex: $completionPopoverSelectedIndex,
          onSelect: { candidate in
            applyMarkdownCompletion(candidate)
            completionPopoverSelectedIndex = 0
          },
          onDismiss: {
            dismissCompletionPopover(for: completionContext)
          }
        )
        .frame(width: placement.frame.width, height: placement.frame.height)
        .position(x: placement.frame.midX, y: placement.frame.midY)
      }
    }
  }

  func dismissCompletionPopover(for context: MarkdownCompletionContext) {
    dismissedCompletionTriggerLocation = context.triggerRange.location
    completionPopoverSelectedIndex = 0
  }

  func syncCompletionPopoverDismissalState() {
    if let dismissedLocation = dismissedCompletionTriggerLocation,
      markdownCursorCompletion?.triggerRange.location != dismissedLocation
    {
      dismissedCompletionTriggerLocation = nil
      completionPopoverSelectedIndex = 0
    }
  }

  func handleSlashCommandKey(
    _ key: MarkdownSlashCommandKey,
    applier: MarkdownPopoverEditApplier
  ) -> Bool {
    if isSlashMenuPresented {
      let items = MarkdownSlashCommandMenu.filteredItems(
        from: buildDefaultSlashCommands(applySnippet: applier.applySlashSnippet),
        matching: slashCommandQuery ?? ""
      )
      switch MarkdownSlashCommandSelection.resolveKey(
        key, isPresented: true, currentIndex: slashCommandSelectedIndex,
        filteredItemCount: items.count
      ) {
      case .notPresented, .passThroughAndDismiss:
        dismissSlashCommandMenu()
        return false
      case .moveSelection(let nextIndex):
        slashCommandSelectedIndex = nextIndex
      case .selectItem(let index):
        selectSlashCommand(items[index])
      case .dismiss:
        dismissSlashCommandMenu()
      }
      return true
    }

    guard let completionContext = activeCompletionPopoverContext else {
      return false
    }
    let candidates = completionContext.candidates
    switch MarkdownSlashCommandSelection.resolveKey(
      key,
      isPresented: true,
      currentIndex: completionPopoverSelectedIndex,
      filteredItemCount: candidates.count
    ) {
    case .notPresented, .passThroughAndDismiss:
      dismissCompletionPopover(for: completionContext)
      return false
    case .moveSelection(let nextIndex):
      completionPopoverSelectedIndex = nextIndex
    case .selectItem(let index):
      let chosen = candidates[index]
      if applier.applyCompletionCandidate(chosen) {
        recordKnowledgeCompletionBacklinkIfNeeded(for: chosen)
        selectionActionMessage = String(localized: "已插入\(chosen.title)。")
      } else {
        applyMarkdownCompletion(chosen)
      }
      completionPopoverSelectedIndex = 0
    case .dismiss:
      dismissCompletionPopover(for: completionContext)
    }
    return true
  }

  func selectSlashCommand(_ item: SlashCommandItem) {
    item.action()
    dismissSlashCommandMenu()
  }

  func dismissSlashCommandMenu() {
    isSlashMenuPresented = false
    slashCommandQuery = nil
    slashCommandSelectedIndex = 0
  }
}
