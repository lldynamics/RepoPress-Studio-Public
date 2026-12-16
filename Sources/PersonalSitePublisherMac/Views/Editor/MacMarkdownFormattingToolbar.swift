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
      .onKeyPress(.tab) {
        zenModeController.beginKeyboardNavigation()
        return .ignored
      }
      .onKeyPress(.leftArrow) {
        zenModeController.beginKeyboardNavigation()
        return .ignored
      }
      .onKeyPress(.rightArrow) {
        zenModeController.beginKeyboardNavigation()
        return .ignored
      }
      .onKeyPress(.upArrow) {
        zenModeController.beginKeyboardNavigation()
        return .ignored
      }
      .onKeyPress(.downArrow) {
        zenModeController.beginKeyboardNavigation()
        return .ignored
      }
      .onExitCommand {
        zenModeController.endKeyboardNavigation()
      }
      .onDisappear {
        zenModeController.endKeyboardNavigation()
      }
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
        formattingRow(items: MarkdownToolbarLayout.primaryFormattingItems)
        scrollingFormattingRow
      }
    case .compact:
      formattingRow(items: MarkdownToolbarLayout.primaryFormattingItems)
    case .essential:
      formattingRow(items: MarkdownToolbarLayout.essentialItems)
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
        formattingItem(item, showsTitle: false)
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, WorkbenchSpacing.tight)
  }

  private var scrollingFormattingRow: some View {
    ScrollView(.horizontal, showsIndicators: true) {
      HStack(spacing: WorkbenchSpacing.tight) {
        ForEach(MarkdownToolbarLayout.primaryFormattingItems) { item in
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
    case .headingMenu:
      headingMenuButton(showsTitle: showsTitle)
    case .bold:
      toolbarButton(
        title: "粗体",
        help: "粗体（⌘B）",
        systemName: "bold",
        showsTitle: showsTitle
      ) {
        onApplyMarkdownFormatting(.bold)
      }
    case .italic:
      toolbarButton(
        title: "斜体",
        help: "斜体（⌘I）",
        systemName: "italic",
        showsTitle: showsTitle
      ) {
        onApplyMarkdownFormatting(.italic)
      }
    case .listMenu:
      listMenuButton(showsTitle: showsTitle)
    case .link:
      toolbarButton(
        title: "Markdown 链接",
        help: "插入链接（⌘K）",
        systemName: "link",
        showsTitle: showsTitle
      ) {
        onApplyMarkdownFormatting(.link)
      }
    case .image:
      toolbarButton(title: "插图", systemName: "photo", showsTitle: showsTitle) {
        onInsertImage()
      }
    case .insertMenu:
      groupedMenu(
        title: "插入",
        systemName: "plus.square",
        help: "插入代码块、表格、分隔线、视频、站内链接或组件",
        identifier: "markdown-insert-menu",
        items: MarkdownToolbarLayout.insertMenuItems, showsTitle: showsTitle
      )
    case .formatMenu:
      groupedMenu(
        title: "格式",
        systemName: "paintbrush.pointed",
        help: "行内代码、引用、删除线与中英文排版",
        identifier: "markdown-format-menu",
        items: MarkdownToolbarLayout.formatMenuItems, showsTitle: showsTitle
      )
    default:
      secondaryFormattingItem(item, showsTitle: showsTitle)
    }
  }

  @ViewBuilder
  private func secondaryFormattingItem(
    _ item: MarkdownToolbarFormattingItem,
    showsTitle: Bool
  ) -> some View {
    switch item {
    case .inlineCode:
      toolbarButton(
        title: "行内代码",
        help: "行内代码（⌘E）",
        systemName: "chevron.left.forwardslash.chevron.right",
        showsTitle: showsTitle
      ) {
        onApplyAdvancedFormatting(.inlineCode)
      }
    case .blockquote:
      toolbarButton(title: "引用", systemName: "text.quote", showsTitle: showsTitle) {
        onApplyAdvancedFormatting(.blockquote)
      }
    case .codeBlock:
      toolbarButton(title: "代码块", systemName: "curlybraces.square", showsTitle: showsTitle) {
        onInsertCodeBlock()
      }
    case .strikethrough:
      toolbarButton(title: "删除线", systemName: "strikethrough", showsTitle: showsTitle) {
        onApplyAdvancedFormatting(.strikethrough)
      }
    case .table:
      toolbarButton(title: "表格", systemName: "tablecells", showsTitle: showsTitle) {
        onInsertTable()
      }
    case .callout:
      Menu {
        MarkdownCalloutMenuItems { kind in
          onApplyAdvancedFormatting(.callout(kind))
        }
      } label: {
        toolbarLabel("提示块", systemName: "exclamationmark.bubble", showsTitle: showsTitle)
      }
      .foregroundStyle(.workbenchSecondary)
      .help("插入或切换提示块 (Note / Tip / Important / Warning / Caution)")
      .accessibilityLabel(Text("提示块"))
    case .horizontalRule:
      toolbarButton(title: "分隔线", systemName: "minus", showsTitle: showsTitle) {
        onInsertHorizontalRule()
      }
    case .internalLink:
      toolbarButton(title: "站内文章链接", systemName: "doc.on.doc", showsTitle: showsTitle) {
        onInsertInternalLink()
      }
    case .snippets:
      toolbarButton(title: "组件与片段", systemName: "rectangle.3.group", showsTitle: showsTitle) {
        onShowSnippets()
      }
    case .video:
      toolbarButton(title: "插入视频", systemName: "video", showsTitle: showsTitle) {
        onInsertVideo()
      }
    case .chineseTypography:
      toolbarButton(title: "中英文排版", systemName: "character.textbox", showsTitle: showsTitle) {
        onFormatChineseTypography?()
      }
    default:
      EmptyView()
    }
  }

  private func groupedMenu(
    title: LocalizedStringKey,
    systemName: String,
    help: LocalizedStringKey,
    identifier: String,
    items: [MarkdownToolbarFormattingItem], showsTitle: Bool
  ) -> some View {
    Menu {
      ForEach(items) { item in
        secondaryFormattingItem(item, showsTitle: true)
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
    .help(help)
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

  private func toolbarButton(
    title: LocalizedStringKey,
    help: LocalizedStringKey? = nil,
    systemName: String,
    showsTitle: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      toolbarLabel(title, systemName: systemName, showsTitle: showsTitle)
    }
    .foregroundStyle(.workbenchSecondary)
    .help(help ?? title)
    .accessibilityLabel(Text(title))
  }

  @ViewBuilder
  private func toolbarLabel(
    _ title: LocalizedStringKey,
    systemName: String,
    showsTitle: Bool
  ) -> some View {
    if showsTitle {
      Label(title, systemImage: systemName)
        .labelStyle(.titleAndIcon)
        .font(.workbenchButtonLabel)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, WorkbenchSpacing.icon)
        .frame(minHeight: 28)
    } else {
      Image(systemName: systemName)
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
