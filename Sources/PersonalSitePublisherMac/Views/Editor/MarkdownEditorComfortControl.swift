import SwiftUI

/// This button stays outside ViewThatFits so changing the text width keeps the popover open.
struct MarkdownEditorComfortControl: View {
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction
  @State private var isPresented = false

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      ViewThatFits(in: .horizontal) {
        Label("编辑器设置…", systemImage: "textformat.size")
          .labelStyle(.titleAndIcon)
          .fixedSize(horizontal: true, vertical: false)
        Image(systemName: "textformat.size")
      }
    }
    .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: false, isSelected: isPresented))
    .help("调整编辑器排版和写作辅助")
    .accessibilityLabel("编辑器设置")
    .accessibilityIdentifier("markdown-editor-settings")
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      MarkdownEditorComfortPopover {
        isPresented = false
        SettingsNavigation.present(
          destination: .tab(.editor), workspaceAction: settingsWorkspaceCommandAction
        ) {
          openSettings()
        }
      }
    }
  }
}

struct MarkdownEditorComfortPopover: View {
  private typealias Preferences = MarkdownEditorComfortPreferences
  private typealias Configuration = MarkdownEditorComfortConfiguration

  @AppStorage(Preferences.bodyFontStyleKey)
  private var fontStyle = MarkdownEditorBodyFontStyle.defaultStyle.rawValue
  @AppStorage(Preferences.fontSizeKey) private var fontSize = Configuration.defaultFontSize
  @AppStorage(Preferences.lineSpacingKey) private var lineSpacing = Configuration.defaultLineSpacing
  @AppStorage(Preferences.bodyWidthKey) private var bodyWidth = Configuration.defaultBodyWidth
  @AppStorage(Preferences.warmPaperBackgroundEnabledKey)
  private var warmPaper = Configuration.defaultWarmPaperBackgroundEnabled
  @AppStorage(Preferences.paragraphFocusEnabledKey)
  private var paragraphFocus = Configuration.defaultParagraphFocusEnabled
  @AppStorage(Preferences.liveBlockPreviewsEnabledKey) private var liveBlockPreviews = false

  let showAllPreferences: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      Text("文字与版式").font(.workbenchBody.weight(.semibold))
      Picker("正文字体", selection: $fontStyle) {
        ForEach(MarkdownEditorBodyFontStyle.allCases) { style in
          Text(style.title).tag(style.rawValue)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .help("代码与代码块始终使用等宽字体。")
      .accessibilityIdentifier("editor-comfort-font-style")

      Grid(alignment: .leading, horizontalSpacing: WorkbenchSpacing.control) {
        slider(
          "字号", value: $fontSize, range: Configuration.fontSizeRange, id: "editor-comfort-font-size"
        )
        slider(
          "行距", value: $lineSpacing, range: Configuration.lineSpacingRange,
          id: "editor-comfort-line-spacing")
        slider(
          "正文宽度", value: $bodyWidth, range: Configuration.bodyWidthRange, step: 20,
          id: "editor-comfort-body-width")
      }

      Divider()
      Toggle("柔和纸张背景", isOn: $warmPaper)
        .accessibilityIdentifier("editor-comfort-warm-paper")
      Toggle("段落专注", isOn: $paragraphFocus)
        .help("让光标居中并高亮当前段落")
        .accessibilityIdentifier("editor-comfort-paragraph-focus")
      Toggle("局部渲染预览", isOn: $liveBlockPreviews)
        .help("离开表格、图表或公式后显示预览，点击即可编辑源码；短代码仅显示摘要。")
        .accessibilityIdentifier("editor-comfort-live-block-previews")
      Divider()
      Button("更多编辑器偏好…", action: showAllPreferences)
        .buttonStyle(.link)
        .accessibilityIdentifier("editor-comfort-more")
    }
    .toggleStyle(.switch)
    .controlSize(.small)
    .frame(width: 304)
    .padding(WorkbenchSpacing.content)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-comfort-popover")
  }

  private func slider(
    _ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>,
    step: Double = 1, id: String
  ) -> some View {
    GridRow {
      Text(title).fixedSize()
      Slider(value: value, in: range, step: step) { Text(title) }
        .labelsHidden()
        .accessibilityIdentifier(id)
      Text("\(value.wrappedValue.formatted(.number.precision(.fractionLength(0)))) pt")
        .monospacedDigit()
        .foregroundStyle(.workbenchSecondary)
        .gridColumnAlignment(.trailing)
        .fixedSize()
    }
  }
}
