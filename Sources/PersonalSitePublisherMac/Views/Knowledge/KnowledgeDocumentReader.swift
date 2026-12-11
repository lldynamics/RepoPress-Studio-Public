import AppKit
import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeDocumentReader: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let blocks: [KnowledgeDocumentBlock]
  let isLoading: Bool
  let errorMessage: String?
  let highlightedBlockID: Int?
  let highlightTerms: [String]
  let fontSize: Double
  let lineSpacing: Double
  let paragraphSpacing: Double
  let fontFamily: ReaderFontFamily
  let textAlignment: ReaderTextAlignment
  let codeHighlightTheme: ReaderCodeHighlightTheme
  let retry: () -> Void
  let onAnnotateBlock: (KnowledgeDocumentBlock) -> Void
  let onCopyBlockCitation: (KnowledgeDocumentBlock) -> Void
  @State private var copiedCodeBlockID: KnowledgeDocumentBlock.ID?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    Group {
      if isLoading {
        ProgressView("正在读取…")
          .accessibilityLabel("正在读取…")
      } else if let errorMessage {
        VStack(alignment: .leading, spacing: 8) {
          Label("正文读取失败", systemImage: "exclamationmark.triangle")
            .font(.workbenchHeadline)
            .foregroundStyle(WorkbenchTheme.risk)
          Text(errorMessage)
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
          Button("重新读取", action: retry)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } else if blocks.isEmpty {
        EmptyStateView(
          title: "没有可显示正文",
          message: "资料已保存，但正文为空。可以检查来源版本或重新导入。",
          systemImage: "doc.text.magnifyingglass",
          density: .inline
        )
      } else {
        LazyVStack(
          alignment: .leading,
          spacing: max(8, normalizedParagraphSpacing * normalizedFontSize)
        ) {
          ForEach(blocks) { block in
            blockView(block)
              .padding(.horizontal, block.id == highlightedBlockID ? 10 : 0)
              .padding(.vertical, block.id == highlightedBlockID ? 7 : 0)
              .background {
                if block.id == highlightedBlockID {
                  RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
                    .fill(WorkbenchTheme.star.opacity(0.14))
                    .overlay {
                      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
                        .stroke(workbenchAccentColor.opacity(0.45), lineWidth: 1)
                    }
                }
              }
              .accessibilityAddTraits(block.id == highlightedBlockID ? .isSelected : [])
              .contextMenu {
                Button {
                  onAnnotateBlock(block)
                } label: {
                  Label("将本段添加为笔记…", systemImage: "note.text.badge.plus")
                }
                Button {
                  onCopyBlockCitation(block)
                } label: {
                  Label("复制本段为引用", systemImage: "quote.opening")
                }
              }
              .id(block.id)
          }
        }
        .tint(workbenchAccentColor)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("正文")
      }
    }
    .environment(
      \.openURL,
      OpenURLAction { url in
        _ = ExternalURLOpener.open(url)
        return .handled
      }
    )
  }

  @ViewBuilder
  private func blockView(_ block: KnowledgeDocumentBlock) -> some View {
    switch block.kind {
    case .heading(let level):
      inlineText(block.text, isHighlighted: block.id == highlightedBlockID)
        .font(headingFont(level))
        .padding(.top, level <= 2 ? 8 : 4)
        .accessibilityHeading(accessibilityHeadingLevel(level))

    case .paragraph:
      readerBodyText(
        block.text,
        isHighlighted: block.id == highlightedBlockID,
        foregroundColor: .labelColor
      )

    case .quote:
      readerBodyText(
        block.text,
        isHighlighted: block.id == highlightedBlockID,
        foregroundColor: NSColor(WorkbenchTheme.secondaryText)
      )
      .padding(.leading, WorkbenchSpacing.card)
      .overlay(alignment: .leading) {
        Rectangle()
          .fill(Color.primary.opacity(0.24))
          .frame(width: 2)
          .accessibilityHidden(true)
      }
      .accessibilityLabel("引用：\(block.text)")

    case .unorderedListItem:
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: "circle.fill")
          .font(.system(size: WorkbenchIconSize.bullet))
          .accessibilityHidden(true)
        readerBodyText(
          block.text,
          isHighlighted: block.id == highlightedBlockID,
          foregroundColor: .labelColor
        )
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("列表项：\(block.text)")

    case .orderedListItem(let number):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(verbatim: number.map { "\($0)." } ?? "•")
          .foregroundStyle(.workbenchSecondary)
          .frame(minWidth: 20, alignment: .trailing)
          .accessibilityHidden(true)
        readerBodyText(
          block.text,
          isHighlighted: block.id == highlightedBlockID,
          foregroundColor: .labelColor
        )
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("列表项：\(block.text)")

    case .code(let language):
      let palette = ReaderCodePalette.resolve(
        theme: codeHighlightTheme,
        colorScheme: colorScheme
      )
      VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
        HStack {
          if let language, !language.isEmpty {
            Text(language.uppercased())
              .font(.workbenchMetadata.weight(.semibold))
              .foregroundStyle(palette.comment)
          }
          Spacer()
          Button {
            ClipboardWriter.copy(block.text, successMessage: String(localized: "已复制代码块。")) {
              EditorAccessibilityAnnouncementCenter.announce($0)
            }
            copiedCodeBlockID = block.id
            Task { @MainActor in
              do { try await Task.sleep(for: .seconds(1.5)) } catch {}
              if copiedCodeBlockID == block.id { copiedCodeBlockID = nil }
            }
          } label: {
            if copiedCodeBlockID == block.id {
              Label("已复制", systemImage: "checkmark")
                .foregroundStyle(WorkbenchTheme.success)
            } else {
              Label("复制代码", systemImage: "doc.on.doc")
                .foregroundStyle(.workbenchSecondary)
            }
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .font(.workbenchMetadata)
        }
        ScrollView(.horizontal, showsIndicators: true) {
          codeText(block, language: language)
            .font(fontFamily.swiftUIFont(size: max(12, normalizedFontSize - 1)).monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(WorkbenchSpacing.card)
      .background(
        palette.background, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
          .stroke(palette.border, lineWidth: 1)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("代码块：\(block.text)")

    case .locator:
      Label(block.text, systemImage: "mappin.and.ellipse")
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(.workbenchSecondary)
        .accessibilityLabel("原文位置：\(block.text)")

    case .separator:
      Divider()
        .accessibilityHidden(true)
    }
  }

  private func inlineText(
    _ text: String,
    isHighlighted: Bool
  ) -> Text {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace
    )
    var attributed: AttributedString
    do {
      attributed = try AttributedString(markdown: text, options: options)
    } catch {
      attributed = AttributedString(text)
    }
    guard !highlightTerms.isEmpty, isHighlighted || highlightedBlockID == nil else {
      return Text(attributed)
    }
    Self.applyHighlightTerms(highlightTerms, to: &attributed, accentColor: workbenchAccentColor)
    return Text(attributed)
  }

  private static func applyHighlightTerms(
    _ terms: [String],
    to attributed: inout AttributedString,
    accentColor: Color
  ) {
    let plain = String(attributed.characters)
    for rawTerm in terms {
      let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !term.isEmpty else { continue }
      var remaining = plain.startIndex..<plain.endIndex
      while let match = plain.range(
        of: term,
        options: [.caseInsensitive, .diacriticInsensitive],
        range: remaining,
        locale: .current
      ) {
        if let lower = AttributedString.Index(match.lowerBound, within: attributed),
          let upper = AttributedString.Index(match.upperBound, within: attributed)
        {
          attributed[lower..<upper].backgroundColor = WorkbenchTheme.star.opacity(0.28)
          attributed[lower..<upper].foregroundColor = accentColor
        }
        guard match.upperBound < plain.endIndex else { break }
        remaining = match.upperBound..<plain.endIndex
      }
    }
  }

  @ViewBuilder
  private func readerBodyText(
    _ text: String,
    isHighlighted: Bool,
    foregroundColor: NSColor
  ) -> some View {
    if textAlignment == .justified {
      ReaderJustifiedText(
        markdown: text,
        fontFamily: fontFamily,
        fontSize: normalizedFontSize,
        fontWeight: .regular,
        lineHeightMultiple: normalizedLineSpacing,
        foregroundColor: foregroundColor,
        highlightTerms: (isHighlighted || highlightedBlockID == nil) ? highlightTerms : []
      )
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      inlineText(text, isHighlighted: isHighlighted)
        .font(fontFamily.swiftUIFont(size: normalizedFontSize))
        .lineSpacing(max(0, normalizedFontSize * (normalizedLineSpacing - 1)))
        .foregroundStyle(Color(nsColor: foregroundColor))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func codeText(
    _ block: KnowledgeDocumentBlock,
    language: String?
  ) -> Text {
    var highlighted = ReaderCodeSyntaxHighlighter.attributedString(
      block.text,
      language: language,
      theme: codeHighlightTheme,
      colorScheme: colorScheme
    )
    if block.id == highlightedBlockID || !highlightTerms.isEmpty {
      Self.applyHighlightTerms(highlightTerms, to: &highlighted, accentColor: workbenchAccentColor)
    }
    return Text(highlighted)
  }

  private func headingFont(_ level: Int) -> Font {
    switch level {
    case 1:
      fontFamily.swiftUIFont(size: max(24, normalizedFontSize * 1.55), weight: .semibold)
    case 2:
      fontFamily.swiftUIFont(size: max(21, normalizedFontSize * 1.32), weight: .semibold)
    case 3:
      fontFamily.swiftUIFont(size: max(18, normalizedFontSize * 1.12), weight: .semibold)
    default: fontFamily.swiftUIFont(size: normalizedFontSize, weight: .semibold)
    }
  }

  private var normalizedFontSize: Double {
    ReaderTypographyConfiguration.normalizedFontSize(fontSize)
  }

  private var normalizedLineSpacing: Double {
    ReaderTypographyConfiguration.normalizedLineSpacing(lineSpacing)
  }

  private var normalizedParagraphSpacing: Double {
    ReaderTypographyConfiguration.normalizedParagraphSpacing(paragraphSpacing)
  }

  private func accessibilityHeadingLevel(_ level: Int) -> AccessibilityHeadingLevel {
    switch level {
    case 1: .h1
    case 2: .h2
    case 3: .h3
    case 4: .h4
    case 5: .h5
    default: .h6
    }
  }
}
