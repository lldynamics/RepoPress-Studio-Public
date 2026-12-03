import PublishingKnowledgeCore
import SwiftUI

struct RSSReaderAnnotationSummaryPopover: View {
  let article: RSSArticle
  let highlights: [RSSArticleHighlight]
  let onEditTags: () -> Void
  let onDeleteHighlight: (UUID) -> Void
  let onClose: () -> Void
  var onSelectHighlight: (RSSArticleHighlight) -> Void = { _ in }
  var onUpdateHighlightColor: (UUID, RSSHighlightColor) -> Void = { _, _ in }
  var onOpenHighlightCompilation: (() -> Void)? = nil

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
        HStack(spacing: WorkbenchSpacing.control) {
          Label("标签、高亮与批注", systemImage: "highlighter")
            .font(.workbenchHeadline)
          Spacer()
          if let onOpenHighlightCompilation {
            Button("多篇汇总成稿…", systemImage: "doc.badge.plus", action: onOpenHighlightCompilation)
              .buttonStyle(.bordered)
              .help("勾选多篇文章的高亮批注，一键合成结构化读书或周刊草稿")
              .accessibilityLabel("勾选多篇文章高亮批注汇总成稿")
              .accessibilityIdentifier("rss-annotation-compile-draft")
          }
          Button {
            onClose()
          } label: {
            Image(systemName: "xmark")
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("关闭标签与高亮")
          .accessibilityLabel("关闭标签与高亮")
          .accessibilityIdentifier("rss-annotation-close")
        }
        articleTagSummary
        Divider()
        if highlights.isEmpty {
          EmptyStateView(
            title: "暂无高亮与批注",
            message: "在正文中选择文字后，可以添加多色语义高亮或批注。",
            systemImage: "highlighter",
            density: .compactPane
          )
        } else {
          highlightList
        }
      }
      .padding(WorkbenchSpacing.card)
    }
    .frame(
      minWidth: 400,
      idealWidth: 430,
      maxWidth: 460,
      minHeight: 200,
      idealHeight: 380,
      maxHeight: 520
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("当前文章的标签、高亮与批注")
  }

  private var articleTagSummary: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Label("文章标签", systemImage: "tag")
          .font(.workbenchHeadline)
        Spacer()
        Button("编辑标签", action: onEditTags)
          .buttonStyle(.bordered)
          .accessibilityIdentifier("rss-annotation-edit-tags")
      }
      if article.tags.isEmpty {
        Text("还没有标签")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        Text(article.tags.map { "#\($0)" }.joined(separator: "  "))
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .textSelection(.enabled)
      }
    }
  }

  private var highlightList: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Label("本篇高亮与批注", systemImage: "highlighter")
          .font(.workbenchHeadline)
        Spacer()
        Text("点击条目定位正文")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      ForEach(highlights) { highlight in
        highlightRow(highlight)
      }
    }
  }

  private func highlightRow(_ highlight: RSSArticleHighlight) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(spacing: WorkbenchSpacing.tight) {
        Circle()
          .fill(highlight.color.swatchColor)
          .frame(width: 10, height: 10)
          .accessibilityHidden(true)

        Menu {
          ForEach(RSSHighlightColor.allCases) { paletteColor in
            Button {
              onUpdateHighlightColor(highlight.id, paletteColor)
            } label: {
              if highlight.color == paletteColor {
                Label(paletteColor.displayTitle, systemImage: "checkmark")
              } else {
                Text(paletteColor.displayTitle)
              }
            }
          }
        } label: {
          Text(highlight.color.shortSemanticLabel)
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(.workbenchSecondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("切换该条高亮的语义颜色")
        .accessibilityLabel("切换高亮语义颜色")
        .accessibilityValue(highlight.color.displayTitle)
        .accessibilityIdentifier("rss-annotation-color-\(highlight.id.uuidString)")

        Spacer()

        Button {
          onSelectHighlight(highlight)
        } label: {
          Label("定位正文", systemImage: "arrow.up.right.circle")
            .font(.workbenchMetadata)
        }
        .buttonStyle(.borderless)
        .help("滚动定位回文章正文对应段落")
        .accessibilityLabel("定位到正文段落：\(highlight.text)")
        .accessibilityIdentifier("rss-annotation-locate-\(highlight.id.uuidString)")
      }

      Button {
        onSelectHighlight(highlight)
      } label: {
        Text(highlight.text)
          .font(.workbenchBody.weight(.medium))
          .foregroundStyle(.primary)
          .multilineTextAlignment(.leading)
          .lineLimit(4)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .help("点击滚动定位回正文对应段落")
      .accessibilityLabel("点击定位高亮正文：\(highlight.text)")
      .accessibilityIdentifier("rss-annotation-item-\(highlight.id.uuidString)")

      if !highlight.note.isEmpty {
        Text(highlight.note)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(3)
      }
      if !highlight.tags.isEmpty {
        Text(highlight.tags.map { "#\($0)" }.joined(separator: "  "))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      HStack {
        Spacer()
        Button("删除高亮") {
          onDeleteHighlight(highlight.id)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(WorkbenchTheme.risk)
        .accessibilityLabel("删除高亮：\(highlight.text)")
        .accessibilityIdentifier("rss-annotation-delete-\(highlight.id.uuidString)")
      }
    }
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay(alignment: .leading) {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(highlight.color.swatchColor)
        .frame(width: 3)
        .padding(.vertical, WorkbenchSpacing.tight)
        .accessibilityHidden(true)
    }
  }
}
