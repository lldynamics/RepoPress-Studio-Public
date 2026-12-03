import PublishingKnowledgeCore
import SwiftUI

struct ReaderTypographyMenu: View {
  @Binding var fontSize: Double
  @Binding var lineSpacing: Double
  @Binding var paragraphSpacing: Double
  @Binding var fontFamily: ReaderFontFamily
  @Binding var textAlignment: ReaderTextAlignment
  @Binding var codeHighlightTheme: ReaderCodeHighlightTheme
  var readingTheme: Binding<RSSReadingTheme>?
  let accessibilityIdentifier: String
  @State private var isPresented = false

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      Label("阅读排版", systemImage: "text.alignleft")
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .fixedSize()
    .help("调整字体、行距、段间距、对齐和代码高亮")
    .accessibilityLabel("阅读排版设置")
    .accessibilityIdentifier(accessibilityIdentifier)
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      ReaderTypographyPopoverContent(
        fontSize: $fontSize,
        lineSpacing: $lineSpacing,
        paragraphSpacing: $paragraphSpacing,
        fontFamily: $fontFamily,
        textAlignment: $textAlignment,
        codeHighlightTheme: $codeHighlightTheme,
        readingTheme: readingTheme
      )
    }
  }
}

struct ReaderTypographyPopoverContent: View {
  @Binding var fontSize: Double
  @Binding var lineSpacing: Double
  @Binding var paragraphSpacing: Double
  @Binding var fontFamily: ReaderFontFamily
  @Binding var textAlignment: ReaderTextAlignment
  @Binding var codeHighlightTheme: ReaderCodeHighlightTheme
  var readingTheme: Binding<RSSReadingTheme>?

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack {
        Text("阅读排版")
          .font(.workbenchHeadline)
        Spacer()
        Button("恢复默认") {
          fontSize = ReaderTypographyConfiguration.defaultFontSize
          lineSpacing = ReaderTypographyConfiguration.defaultLineSpacing
          paragraphSpacing = ReaderTypographyConfiguration.defaultParagraphSpacing
          fontFamily = ReaderTypographyConfiguration.defaultFontFamily
          textAlignment = ReaderTypographyConfiguration.defaultTextAlignment
          codeHighlightTheme = ReaderTypographyConfiguration.defaultCodeHighlightTheme
          readingTheme?.wrappedValue = .system
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .font(.workbenchMetadata)
      }

      if let readingTheme {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("阅读主题")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          Picker("阅读主题", selection: readingTheme) {
            ForEach(RSSReadingTheme.allCases) { theme in
              Text(theme.title).tag(theme)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .accessibilityLabel("阅读主题")
        }
      }

      LabeledContent("正文字体") {
        Picker("正文字体", selection: $fontFamily) {
          ForEach(ReaderFontFamily.allCases) { family in
            Text(family.title).tag(family)
          }
        }
        .labelsHidden()
        .accessibilityLabel("正文字体")
      }

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack {
          Text("正文字号")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          Spacer()
          Text("\(Int(fontSize)) pt")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
        }
        Slider(value: $fontSize, in: ReaderTypographyConfiguration.fontSizeRange, step: 1)
          .accessibilityLabel("正文字号")
      }

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack {
          Text("行距")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          Spacer()
          Text(String(format: "%.2f", lineSpacing))
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
        }
        Slider(value: $lineSpacing, in: ReaderTypographyConfiguration.lineSpacingRange, step: 0.05)
          .accessibilityLabel("行距")
      }

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack {
          Text("段间距")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          Spacer()
          Text(String(format: "%.2f em", paragraphSpacing))
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
        }
        Slider(
          value: $paragraphSpacing,
          in: ReaderTypographyConfiguration.paragraphSpacingRange,
          step: 0.05
        )
        .accessibilityLabel("段间距")
      }

      LabeledContent("段落对齐") {
        Picker("段落对齐", selection: $textAlignment) {
          ForEach(ReaderTextAlignment.allCases) { alignment in
            Text(alignment.title).tag(alignment)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("段落对齐")
      }

      LabeledContent("代码高亮") {
        Picker("代码高亮", selection: $codeHighlightTheme) {
          ForEach(ReaderCodeHighlightTheme.allCases) { theme in
            Text(theme.title).tag(theme)
          }
        }
        .labelsHidden()
        .accessibilityLabel("代码高亮")
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: min(360, (300 * WorkbenchTextScale.current).rounded()))
  }
}
