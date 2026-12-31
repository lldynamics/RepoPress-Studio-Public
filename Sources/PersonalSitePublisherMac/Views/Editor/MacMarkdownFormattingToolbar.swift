import PublishingMarkdownCore
import SwiftUI

enum MarkdownFormattingToolbarPresentation {
  case standalone
  case integrated
}

struct MacMarkdownFormattingToolbar: View {
  let onApplyMarkdownFormatting: (MarkdownFormattingCommand) -> Void
  let onApplyAdvancedFormatting: (MarkdownAdvancedFormattingCommand) -> Void
  let onInsertCodeBlock: () -> Void
  let onInsertTable: () -> Void
  let onInsertHorizontalRule: () -> Void
  let onInsertInternalLink: () -> Void
  let onShowSnippets: () -> Void
  let onInsertImage: () -> Void
  let onInsertVideo: () -> Void
  var onFormatChineseTypography: (() -> Void)? = nil
  var presentation: MarkdownFormattingToolbarPresentation = .standalone
  var layout: MarkdownFormattingToolbarLayout = .automatic
  var tools = MarkdownFormattingToolSelection()
  @EnvironmentObject private var zenModeController: ZenModeController

  var body: some View {
    toolbarContent
      .frame(minHeight: 34)
      .buttonStyle(MarkdownEditorCompactToolbarButtonStyle())
      .padding(.horizontal, presentation == .integrated ? 0 : WorkbenchSpacing.control)
      .padding(.vertical, presentation == .integrated ? 0 : WorkbenchSpacing.icon)
      .background {
        if presentation == .standalone {
          Rectangle().fill(.bar)
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("格式工具栏")
      .accessibilityIdentifier("markdown-formatting-toolbar")
      .zenModeKeyboardNavigation(zenModeController)
  }

  func withLayout(_ layout: MarkdownFormattingToolbarLayout) -> Self {
    var toolbar = self
    toolbar.layout = layout
    return toolbar
  }

  @ViewBuilder
  private var toolbarContent: some View {
    switch layout {
    case .automatic:
      ViewThatFits(in: .horizontal) {
        formattingRow(items: tools.primary)
        scrollingFormattingRow
      }
    case .compact:
      formattingRow(items: tools.primary)
    case .essential:
      formattingRow(items: tools.pinned)
    case .scrollable:
      scrollingFormattingRow
    }
  }

  var overflowMenus: some View {
    ForEach(MarkdownToolbarLayout.overflowMenus) { item in
      formattingItem(item, showsTitle: true)
    }
  }

  private func formattingRow(items: [MarkdownToolbarFormattingItem]) -> some View {
    HStack(spacing: WorkbenchSpacing.tight) {
      ForEach(items) { item in
        if item != items.first && (item == .link || item == .insertMenu) {
          Divider().frame(height: 15).accessibilityHidden(true)
        }
        formattingItem(item, showsTitle: false)
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, WorkbenchSpacing.tight)
  }

  private var scrollingFormattingRow: some View {
    ScrollView(.horizontal, showsIndicators: true) {
      HStack(spacing: WorkbenchSpacing.tight) {
        ForEach(tools.primary) { item in
          formattingItem(item, showsTitle: false)
        }
      }
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, WorkbenchSpacing.tight)
    }
  }

  @ViewBuilder
  private func formattingItem(
    _ item: MarkdownToolbarFormattingItem,
    showsTitle: Bool
  ) -> some View {
    switch item {
    case .insertMenu:
      groupedMenu(
        title: "插入",
        systemName: "plus.square",
        help: String(localized: "插入代码块、表格、分隔线、视频、站内链接或组件"),
        identifier: "markdown-insert-menu",
        items: tools.insertItems, showsTitle: showsTitle
      )
    case .formatMenu:
      groupedMenu(
        title: "格式",
        systemName: "paintbrush.pointed",
        help: String(localized: "行内代码、引用、删除线与中英文排版"),
        identifier: "markdown-format-menu",
        items: tools.formatItems, showsTitle: showsTitle
      )
    default:
      individualTool(item, showsTitle: showsTitle)
    }
  }

  @ViewBuilder
  private func individualTool(
    _ item: MarkdownToolbarFormattingItem, showsTitle: Bool
  ) -> some View {
    switch item {
    case .headingMenu:
      headingMenuButton(showsTitle: showsTitle)
    case .listMenu:
      listMenuButton(showsTitle: showsTitle)
    case .callout:
      Menu {
        MarkdownCalloutMenuItems { kind in
          onApplyAdvancedFormatting(.callout(kind))
        }
      } label: {
        toolbarLabel(item, showsTitle: showsTitle)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .foregroundStyle(.workbenchSecondary)
      .help("插入或切换提示块 (Note / Tip / Important / Warning / Caution)")
      .accessibilityLabel(Text("提示块"))
    case .insertMenu, .formatMenu:
      EmptyView()
    default:
      Button {
        perform(item)
      } label: {
        toolbarLabel(item, showsTitle: showsTitle)
      }
      .disabled(item == .chineseTypography && onFormatChineseTypography == nil)
      .foregroundStyle(.workbenchSecondary)
      .help(item.help)
      .accessibilityLabel(Text(verbatim: item.display.title))
      .accessibilityIdentifier("markdown-formatting-" + item.rawValue)
    }
  }

  private func perform(_ item: MarkdownToolbarFormattingItem) {
    switch item {
    case .bold: onApplyMarkdownFormatting(.bold)
    case .italic: onApplyMarkdownFormatting(.italic)
    case .link: onApplyMarkdownFormatting(.link)
    case .image: onInsertImage()
    case .inlineCode: onApplyAdvancedFormatting(.inlineCode)
    case .blockquote: onApplyAdvancedFormatting(.blockquote)
    case .codeBlock: onInsertCodeBlock()
    case .strikethrough: onApplyAdvancedFormatting(.strikethrough)
    case .table: onInsertTable()
    case .horizontalRule: onInsertHorizontalRule()
    case .internalLink: onInsertInternalLink()
    case .snippets: onShowSnippets()
    case .video: onInsertVideo()
    case .chineseTypography: onFormatChineseTypography?()
    case .headingMenu, .listMenu, .callout, .insertMenu, .formatMenu: break
    }
  }

  private func groupedMenu(
    title: LocalizedStringKey,
    systemName: String,
    help: String,
    identifier: String,
    items: [MarkdownToolbarFormattingItem], showsTitle: Bool
  ) -> some View {
    let summary =
      tools.pinned == MarkdownToolbarLayout.essentialItems
      ? help : items.map { $0.display.title }.joined(separator: " · ")
    let hints = items.compactMap(\.pasteHint)
    return Menu {
      ForEach(items) { item in
        individualTool(item, showsTitle: true)
      }
    } label: {
      HStack(spacing: 3) {
        Image(systemName: systemName)
        if showsTitle || presentation == .standalone {
          Text(title).font(.workbenchButtonLabel)
        }
      }
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, WorkbenchSpacing.tight)
      .frame(minWidth: 28, minHeight: 28)
      // Without this the icon, title and chevron each surface as a separate
      // menu button to VoiceOver and UI tests.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(title))
      .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .foregroundStyle(.workbenchSecondary)
    .help(([summary] + hints).joined(separator: "\n"))
    .accessibilityLabel(Text(title))
    .accessibilityIdentifier(identifier)
  }

  private func headingMenuButton(showsTitle: Bool) -> some View {
    Menu {
      MarkdownHeadingMenuItems { level in
        onApplyMarkdownFormatting(.heading(level: level))
      }
    } label: {
      Group {
        if showsTitle {
          Label("标题", systemImage: "number")
        } else {
          HStack(spacing: 2) {
            Text("H")
              .font(.workbenchMetadata.weight(.semibold))
              .monospaced()
            Image(systemName: "chevron.down")
              .font(.system(size: WorkbenchIconSize.indicator, weight: .bold))
              .foregroundStyle(.workbenchSecondary)
          }
          .frame(minWidth: 28, minHeight: 28)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("标题层级")
        }
      }
      .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .foregroundStyle(.workbenchSecondary)
    .help("插入或切换标题 (H1-H6)")
    .accessibilityLabel("标题层级")
  }

  private func listMenuButton(showsTitle: Bool) -> some View {
    Menu {
      MarkdownListMenuItems(
        onSelectUnorderedList: { onApplyAdvancedFormatting(.unorderedList) },
        onSelectOrderedList: { onApplyAdvancedFormatting(.orderedList) },
        onSelectTaskList: { onApplyAdvancedFormatting(.taskList) }
      )
    } label: {
      Group {
        if showsTitle {
          Label("列表", systemImage: "list.bullet")
        } else {
          HStack(spacing: 2) {
            Image(systemName: "list.bullet")
              .font(.system(size: WorkbenchIconSize.inline, weight: .regular))
            Image(systemName: "chevron.down")
              .font(.system(size: WorkbenchIconSize.indicator, weight: .bold))
              .foregroundStyle(.workbenchSecondary)
          }
          .frame(minWidth: 28, minHeight: 28)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("列表")
        }
      }
      .modifier(MarkdownEditorToolbarSurface())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .foregroundStyle(.workbenchSecondary)
    .help("插入或切换列表（无序、有序、任务列表）")
    .accessibilityLabel("列表")
  }

  @ViewBuilder
  private func toolbarLabel(_ item: MarkdownToolbarFormattingItem, showsTitle: Bool) -> some View {
    let display = item.display
    if showsTitle {
      Label(display.title, systemImage: display.systemImage)
        .labelStyle(.titleAndIcon)
        .font(.workbenchButtonLabel)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, WorkbenchSpacing.icon)
        .frame(minHeight: 28)
    } else {
      Image(systemName: display.systemImage)
        .frame(width: 28, height: 28)
    }
  }
}

/// Focus-mode switches shown inside the editor's “更多” menu; the View menu
/// command keeps the global shortcut.
struct MarkdownFocusModeToggles: View {
  @Binding var isActive: Bool
  @AppStorage(MarkdownEditorComfortPreferences.paragraphFocusEnabledKey)
  private var isParagraphFocusEnabled =
    MarkdownEditorComfortPreferences.initialParagraphFocusEnabled()

  var body: some View {
    Toggle(isOn: $isActive) {
      Label("专注模式", systemImage: "leaf")
    }
    .help("收起侧栏并在打字时淡出工具栏")
    .accessibilityIdentifier("markdown-focus-mode-toggle")
    Toggle(isOn: $isParagraphFocusEnabled) {
      Label("段落专注", systemImage: "text.aligncenter")
    }
    .help("让光标居中并高亮当前段落")
    .accessibilityIdentifier("markdown-paragraph-focus-toggle")
  }
}
