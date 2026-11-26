import PublishingMarkdownCore
import SwiftUI

/// Kept in its own Commands value so the main scene command builder stays
/// within SwiftUI's top-level command count limit.
struct PublishingConsoleMarkdownCommands: Commands {
  let installSoftwareGuides: () -> Void
  let exportRedactedDiagnostics: () -> Void
  @FocusedObject private var commandRouter: WorkspaceSceneCommandRouter?

  var body: some Commands {
    CommandMenu(String(localized: "格式")) {
      markdownEditingCommands
        .disabled(markdownEditorCommands == nil)
    }

    CommandGroup(after: .help) {
      Button(String(localized: "打开设置向导…")) {
        commandRouter?.workspaceFirstRunSetupCommandAction?.open()
      }
      .disabled(commandRouter?.workspaceFirstRunSetupCommandAction == nil)

      Button(String(localized: "查看快捷键说明")) {
        if let showShortcutHelp = commandRouter?.showShortcutHelp {
          showShortcutHelp()
        } else {
          markdownEditorCommands?.showKeyboardShortcuts()
        }
      }
      .keyboardShortcut("/", modifiers: [.command, .option])
      .disabled(commandRouter?.showShortcutHelp == nil && markdownEditorCommands == nil)

      Divider()

      Button(String(localized: "添加软件使用指南")) {
        installSoftwareGuides()
      }

      Button(String(localized: "导出脱敏诊断包…")) {
        exportRedactedDiagnostics()
      }
    }
  }

  private var markdownEditorCommands: MarkdownEditorCommandActions? {
    commandRouter?.markdownEditorCommandActions
  }

  @ViewBuilder
  private var markdownEditingCommands: some View {
    inlineFormattingCommands
    Divider()
    blockStructureCommands
    Divider()
    lineAndTypographyCommands
    Divider()
    mediaAndSnippetCommands
  }

  @ViewBuilder
  private var inlineFormattingCommands: some View {
    Button(String(localized: "Markdown 加粗")) {
      markdownEditorCommands?.applyFormatting(.bold)
    }
    .keyboardShortcut("b", modifiers: [.command])

    Button(String(localized: "Markdown 斜体")) {
      markdownEditorCommands?.applyFormatting(.italic)
    }
    .keyboardShortcut("i", modifiers: [.command])

    Button(String(localized: "删除线")) {
      markdownEditorCommands?.applyAdvancedFormatting(.strikethrough)
    }
    .keyboardShortcut("x", modifiers: [.command, .shift])

    Button(String(localized: "行内代码")) {
      markdownEditorCommands?.applyAdvancedFormatting(.inlineCode)
    }
    .keyboardShortcut("e", modifiers: [.command])

    Button(String(localized: "插入 Markdown 链接")) {
      markdownEditorCommands?.applyFormatting(.link)
    }
    .keyboardShortcut("k", modifiers: [.command])

    Button(String(localized: "清除格式")) {
      markdownEditorCommands?.applyAdvancedFormatting(.removeFormatting)
    }
    .keyboardShortcut("\\", modifiers: [.command])
  }

  @ViewBuilder
  private var blockStructureCommands: some View {
    Menu(String(localized: "Markdown 标题")) {
      Button(String(localized: "一级标题")) {
        markdownEditorCommands?.applyFormatting(.heading(level: 1))
      }
      .keyboardShortcut("1", modifiers: [.command, .option])

      Button(String(localized: "二级标题")) {
        markdownEditorCommands?.applyFormatting(.heading(level: 2))
      }
      .keyboardShortcut("2", modifiers: [.command, .option])

      Button(String(localized: "三级标题")) {
        markdownEditorCommands?.applyFormatting(.heading(level: 3))
      }
      .keyboardShortcut("3", modifiers: [.command, .option])

      Divider()

      Button(String(localized: "四级标题")) {
        markdownEditorCommands?.applyFormatting(.heading(level: 4))
      }

      Button(String(localized: "五级标题")) {
        markdownEditorCommands?.applyFormatting(.heading(level: 5))
      }

      Button(String(localized: "六级标题")) {
        markdownEditorCommands?.applyFormatting(.heading(level: 6))
      }
    }

    Button(String(localized: "折叠/展开当前章节")) {
      markdownEditorCommands?.toggleSectionFold()
    }
    .keyboardShortcut("[", modifiers: [.command, .option])

    Button(String(localized: "无序列表")) {
      markdownEditorCommands?.applyAdvancedFormatting(.unorderedList)
    }
    .keyboardShortcut("8", modifiers: [.command, .shift])

    Button(String(localized: "有序列表")) {
      markdownEditorCommands?.applyAdvancedFormatting(.orderedList)
    }
    .keyboardShortcut("7", modifiers: [.command, .shift])

    Button(String(localized: "任务列表")) {
      markdownEditorCommands?.applyAdvancedFormatting(.taskList)
    }

    Button(String(localized: "切换任务完成状态")) {
      markdownEditorCommands?.applyLineEditing(.toggleTaskCompletion)
    }

    Button(String(localized: "引用块")) {
      markdownEditorCommands?.applyAdvancedFormatting(.blockquote)
    }
    .keyboardShortcut(".", modifiers: [.command, .shift])

    Menu(String(localized: "插入提示块")) {
      MarkdownCalloutMenuItems { kind in
        markdownEditorCommands?.applyAdvancedFormatting(.callout(kind))
      }
    }

    Menu(String(localized: "Markdown 表格")) {
      tableEditingCommands
    }
  }

  @ViewBuilder
  private var tableEditingCommands: some View {
    Button(String(localized: "插入表格")) {
      markdownEditorCommands?.insertTable()
    }

    Button(String(localized: "格式化表格")) {
      markdownEditorCommands?.applyTableEditing(.format)
    }

    Menu(String(localized: "列对齐")) {
      Button(String(localized: "默认对齐")) {
        markdownEditorCommands?.applyTableEditing(.alignColumn(.none))
      }
      Button(String(localized: "左对齐")) {
        markdownEditorCommands?.applyTableEditing(.alignColumn(.left))
      }
      Button(String(localized: "居中对齐")) {
        markdownEditorCommands?.applyTableEditing(.alignColumn(.center))
      }
      Button(String(localized: "右对齐")) {
        markdownEditorCommands?.applyTableEditing(.alignColumn(.right))
      }
    }

    Divider()

    Button(String(localized: "在上方插入行")) {
      markdownEditorCommands?.applyTableEditing(.insertRowAbove)
    }
    Button(String(localized: "在下方插入行")) {
      markdownEditorCommands?.applyTableEditing(.insertRowBelow)
    }
    Button(String(localized: "上移当前行")) {
      markdownEditorCommands?.applyTableEditing(.moveRowUp)
    }
    Button(String(localized: "下移当前行")) {
      markdownEditorCommands?.applyTableEditing(.moveRowDown)
    }
    Button(String(localized: "删除当前行")) {
      markdownEditorCommands?.applyTableEditing(.deleteRow)
    }

    Divider()

    Button(String(localized: "在左侧插入列")) {
      markdownEditorCommands?.applyTableEditing(.insertColumnBefore)
    }
    Button(String(localized: "在右侧插入列")) {
      markdownEditorCommands?.applyTableEditing(.insertColumnAfter)
    }
    Button(String(localized: "左移当前列")) {
      markdownEditorCommands?.applyTableEditing(.moveColumnLeft)
    }
    Button(String(localized: "右移当前列")) {
      markdownEditorCommands?.applyTableEditing(.moveColumnRight)
    }
    Button(String(localized: "删除当前列")) {
      markdownEditorCommands?.applyTableEditing(.deleteColumn)
    }
  }

  @ViewBuilder
  private var lineAndTypographyCommands: some View {
    Button(String(localized: "上移当前行")) {
      markdownEditorCommands?.applyLineEditing(.moveUp)
    }
    .keyboardShortcut(.upArrow, modifiers: [.control, .shift])

    Button(String(localized: "下移当前行")) {
      markdownEditorCommands?.applyLineEditing(.moveDown)
    }
    .keyboardShortcut(.downArrow, modifiers: [.control, .shift])

    Button(String(localized: "向下复制当前行")) {
      markdownEditorCommands?.applyLineEditing(.duplicateBelow)
    }
    .keyboardShortcut(.downArrow, modifiers: [.option, .shift])

    Button(String(localized: "删除当前行")) {
      markdownEditorCommands?.applyLineEditing(.deleteLine)
    }
    .keyboardShortcut("k", modifiers: [.control, .shift])

    Button(String(localized: "切换注释")) {
      markdownEditorCommands?.applyLineEditing(.toggleComment)
    }
    .keyboardShortcut("/", modifiers: [.command])

    Divider()

    Button(String(localized: "中英文排版")) {
      markdownEditorCommands?.formatChineseTypography()
    }
  }

  @ViewBuilder
  private var mediaAndSnippetCommands: some View {
    Button(String(localized: "插入图片到当前文章")) {
      markdownEditorCommands?.insertImages()
    }
    .keyboardShortcut(commandRouter?.knowledgeLibraryCommandActions == nil ? .insertImages : nil)

    Button(String(localized: "模板与片段")) {
      markdownEditorCommands?.showSnippets()
    }
    .keyboardShortcut("s", modifiers: [.command, .option])
  }
}
