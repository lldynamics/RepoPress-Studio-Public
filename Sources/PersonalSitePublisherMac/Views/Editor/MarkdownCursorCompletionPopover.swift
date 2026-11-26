import PublishingMarkdownCore
import SwiftUI

struct MarkdownPopoverEditApplier {
  let applySlashSnippet: (String) -> Bool
  let applyCompletionCandidate: (MarkdownCompletionCandidate) -> Bool
}

struct MarkdownCursorCompletionPopover: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let context: MarkdownCompletionContext
  @Binding var selectedIndex: Int
  let onSelect: (MarkdownCompletionCandidate) -> Void
  let onDismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      headerRow
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 2) {
            ForEach(Array(context.candidates.enumerated()), id: \.element.id) { index, candidate in
              let isSelected = index == clampedIndex
              Button {
                onSelect(candidate)
              } label: {
                candidateRow(candidate: candidate, isSelected: isSelected)
              }
              .buttonStyle(
                WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control)
              )
              .accessibilityLabel(candidate.title)
              .accessibilityValue(candidate.detail)
              .accessibilityIdentifier("markdown-completion-candidate-\(candidate.id)")
              .accessibilityAddTraits(isSelected ? .isSelected : [])
              .id(index)
            }
          }
          .padding(WorkbenchSpacing.tight)
        }
        .frame(maxHeight: 210)
        .onChange(of: selectedIndex) { _, index in
          guard context.candidates.indices.contains(index) else { return }
          proxy.scrollTo(index, anchor: .center)
        }
      }
    }
    .frame(minWidth: 240, idealWidth: 290, maxWidth: 320)
    .background(
      .thinMaterial,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
    )
    .shadow(color: Color.black.opacity(0.15), radius: 8, x: 0, y: 4)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "自动补全建议"))
    .accessibilityIdentifier("markdown-cursor-completion-menu")
    .accessibilityAction(named: Text("关闭菜单")) {
      onDismiss()
    }
    .onChange(of: context.query) { _, _ in
      selectedIndex = 0
    }
    .onChange(of: context.kind) { _, _ in
      selectedIndex = 0
    }
  }

  private var clampedIndex: Int {
    guard !context.candidates.isEmpty else { return 0 }
    return min(max(0, selectedIndex), context.candidates.count - 1)
  }

  private var headerRow: some View {
    HStack(spacing: WorkbenchSpacing.icon) {
      Image(systemName: iconName(for: context.kind))
        .font(.system(size: WorkbenchIconSize.inline, weight: .semibold))
        .foregroundStyle(workbenchAccentColor)
      Text(title(for: context.kind))
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
      Spacer()
      Text("↑↓ · ↵ / Tab")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.top, WorkbenchSpacing.control)
  }

  @ViewBuilder
  private func candidateRow(
    candidate: MarkdownCompletionCandidate,
    isSelected: Bool
  ) -> some View {
    let iconColor =
      isSelected ? AnyShapeStyle(workbenchAccentColor) : AnyShapeStyle(WorkbenchTheme.secondaryText)
    let titleColor =
      isSelected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.workbenchSecondary)
    HStack(spacing: 8) {
      Image(systemName: rowIconName(for: candidate.kind))
        .font(.system(size: WorkbenchIconSize.inline, weight: .medium))
        .frame(width: 20, height: 20)
        .foregroundStyle(iconColor)

      VStack(alignment: .leading, spacing: 1) {
        Text(candidate.title)
          .font(.workbenchBody.weight(isSelected ? .semibold : .regular))
          .foregroundStyle(titleColor)
          .lineLimit(1)
        if !candidate.detail.isEmpty {
          Text(candidate.detail)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(isSelected ? Color.primary.opacity(0.08) : Color.clear)
    )
  }

  private func title(for kind: MarkdownCompletionKind) -> String {
    switch kind {
    case .slashCommand:
      String(localized: "块命令")
    case .internalLink:
      String(localized: "站内文章与标题锚点")
    case .codeLanguage:
      String(localized: "代码块语言")
    case .knowledgeReference:
      String(localized: "资料库引用")
    case .assetPath:
      String(localized: "文章图片与附件")
    }
  }

  private func iconName(for kind: MarkdownCompletionKind) -> String {
    switch kind {
    case .slashCommand: "slash.circle"
    case .internalLink: "link"
    case .codeLanguage: "chevron.left.forwardslash.chevron.right"
    case .knowledgeReference: "books.vertical"
    case .assetPath: "photo"
    }
  }

  private func rowIconName(for kind: MarkdownCompletionKind) -> String {
    switch kind {
    case .slashCommand: "command"
    case .internalLink: "doc.text"
    case .codeLanguage: "curlybraces"
    case .knowledgeReference: "quote.bubble"
    case .assetPath: "photo.on.rectangle"
    }
  }
}
