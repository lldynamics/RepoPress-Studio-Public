import SwiftUI

extension MarkdownToolbarFormattingItem {
  var display: (title: String, systemImage: String) {
    switch self {
    case .headingMenu: (String(localized: "标题层级"), "number")
    case .bold: (String(localized: "粗体"), "bold")
    case .italic: (String(localized: "斜体"), "italic")
    case .listMenu: (String(localized: "列表"), "list.bullet")
    case .link: (String(localized: "Markdown 链接"), "link")
    case .image: (String(localized: "插图"), "photo")
    case .insertMenu: (String(localized: "插入"), "plus.square")
    case .formatMenu: (String(localized: "格式"), "paintbrush.pointed")
    case .inlineCode: (String(localized: "行内代码"), "chevron.left.forwardslash.chevron.right")
    case .blockquote: (String(localized: "引用"), "text.quote")
    case .codeBlock: (String(localized: "代码块"), "curlybraces.square")
    case .strikethrough: (String(localized: "删除线"), "strikethrough")
    case .table: (String(localized: "表格"), "tablecells")
    case .callout: (String(localized: "提示块"), "exclamationmark.bubble")
    case .horizontalRule: (String(localized: "分隔线"), "minus")
    case .internalLink: (String(localized: "站内文章链接"), "doc.on.doc")
    case .snippets: (String(localized: "组件与片段"), "rectangle.3.group")
    case .video: (String(localized: "插入视频"), "video")
    case .chineseTypography: (String(localized: "中英文排版"), "character.textbox")
    }
  }

  var pasteHint: String? {
    switch self {
    case .link: String(localized: "选中文字后粘贴网址，自动生成链接。")
    case .table: String(localized: "粘贴至少两行两列的 CSV/TSV 数据，自动生成表格。")
    default: nil
    }
  }

  var help: String {
    let title =
      switch self {
      case .bold: String(localized: "粗体（⌘B）")
      case .italic: String(localized: "斜体（⌘I）")
      case .link: String(localized: "插入链接（⌘K）")
      case .inlineCode: String(localized: "行内代码（⌘E）")
      default: display.title
      }
    return [title, pasteHint].compactMap { $0 }.joined(separator: "\n")
  }
}

struct MarkdownFormattingToolsPopover: View {
  @Environment(\.dismiss) private var dismiss
  @Binding var data: Data
  private typealias Item = MarkdownToolbarFormattingItem
  private typealias Selection = MarkdownFormattingToolSelection

  var body: some View {
    let selection = Selection(data: data)
    let full = selection.pinned.count == Selection.maximumCount
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack {
        Text("自定义写作工具")
          .font(.workbenchHeadline)
        Spacer()
        Text(verbatim: "\(selection.pinned.count) / \(Selection.maximumCount)")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }
      if full {
        Text("已固定六项。先取消一项，再添加新工具。")
          .font(.workbenchBody)
      } else {
        Text("按选择顺序固定，最多六项。其余工具仍可从菜单使用。")
          .font(.workbenchBody)
      }
      if !selection.pinned.isEmpty {
        VStack(spacing: WorkbenchSpacing.tight) {
          ForEach(selection.pinned) { item in
            pinnedRow(item, selection: selection)
          }
        }
      }
      Divider()
      ScrollView {
        LazyVGrid(
          columns: [GridItem(.flexible()), GridItem(.flexible())],
          alignment: .leading, spacing: WorkbenchSpacing.control
        ) {
          ForEach(selection.remaining) { item in
            Button {
              update { $0.toggle(item) }
            } label: {
              Label(item.display.title, systemImage: item.display.systemImage)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("markdown-pin-tool-" + item.rawValue)
          }
        }
        .disabled(full)
        .padding(.horizontal, WorkbenchSpacing.tight)
      }
      .frame(height: 164)
      HStack {
        Button("恢复默认") { data = Data() }
          .disabled(selection.pinned == MarkdownToolbarLayout.essentialItems)
          .accessibilityIdentifier("markdown-reset-formatting-tools")
        Spacer()
        Button("完成") { dismiss() }
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 364)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("markdown-formatting-tools-popover")
  }

  private func pinnedRow(_ item: Item, selection: Selection) -> some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Label(item.display.title, systemImage: item.display.systemImage)
        .lineLimit(1)
      Spacer()
      actionButton(item, title: String(localized: "上移"), icon: "chevron.up") {
        update { $0.move(item, by: -1) }
      }
      .disabled(item == selection.pinned.first)
      actionButton(item, title: String(localized: "下移"), icon: "chevron.down") {
        update { $0.move(item, by: 1) }
      }
      .disabled(item == selection.pinned.last)
      actionButton(item, title: String(localized: "取消固定"), icon: "pin.slash") {
        update { $0.toggle(item) }
      }
    }
  }

  private func actionButton(
    _ item: Item, title: String, icon: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: icon)
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle())
    .help(title)
    .accessibilityLabel(Text(verbatim: title + " · " + item.display.title))
    .accessibilityIdentifier("markdown-tool-" + icon + "-" + item.rawValue)
  }

  private func update(_ change: (inout Selection) -> Void) {
    var selection = Selection(data: data)
    change(&selection)
    data = selection.data
  }
}
