import SwiftUI

struct SlashCommandItem: Identifiable, Equatable {
  let id: String
  let title: String
  let subtitle: String
  let systemImage: String
  let action: () -> Void

  static func == (lhs: SlashCommandItem, rhs: SlashCommandItem) -> Bool {
    lhs.id == rhs.id
  }
}

struct MarkdownSlashCommandMenu: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let filterText: String
  let items: [SlashCommandItem]
  @Binding var selectedIndex: Int
  let onSelect: (SlashCommandItem) -> Void
  let onDismiss: () -> Void

  var filteredItems: [SlashCommandItem] {
    Self.filteredItems(from: items, matching: filterText)
  }

  static func filteredItems(
    from items: [SlashCommandItem],
    matching filterText: String
  ) -> [SlashCommandItem] {
    guard !filterText.isEmpty else { return items }
    return items.filter {
      $0.title.localizedCaseInsensitiveContains(filterText)
        || $0.id.localizedCaseInsensitiveContains(filterText)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if filteredItems.isEmpty {
        VStack(spacing: 6) {
          Image(systemName: "magnifyingglass")
            .font(.workbenchTitle3)
            .foregroundStyle(.workbenchSecondary)
          Text(String(localized: "未找到匹配命令"))
            .font(.workbenchBody.weight(.medium))
            .foregroundStyle(.workbenchSecondary)
          Text(String(localized: "按 Esc 退出或继续输入正文"))
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, WorkbenchSpacing.content)
        .padding(.horizontal, WorkbenchSpacing.control)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 2) {
              ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                let isSelected = index == selectedIndex
                Button {
                  onSelect(item)
                } label: {
                  slashCommandItemLabel(item: item, isSelected: isSelected)
                }
                .buttonStyle(
                  WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control)
                )
                .onHover { hovering in
                  if hovering { selectedIndex = index }
                }
                .accessibilityLabel(item.title)
                .accessibilityValue(item.subtitle)
                .accessibilityIdentifier("markdown-slash-command-\(item.id)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .id(index)
              }
            }
            .padding(WorkbenchSpacing.tight)
          }
          .frame(maxHeight: 240)
          .onChange(of: selectedIndex) { _, index in
            guard filteredItems.indices.contains(index) else { return }
            proxy.scrollTo(index, anchor: .center)
          }
        }
      }
    }
    .frame(
      minWidth: 220,
      idealWidth: min(320, (250 * WorkbenchTextScale.current).rounded()),
      maxWidth: min(360, (280 * WorkbenchTextScale.current).rounded())
    )
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
        .strokeBorder(WorkbenchBorderStyle.stroke, lineWidth: 1)
    )
    .shadow(color: Color.black.opacity(0.15), radius: 8, x: 0, y: 4)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("斜杠命令菜单")
    .accessibilityIdentifier("markdown-slash-command-menu")
    .accessibilityAction(named: Text("关闭菜单")) {
      onDismiss()
    }
    .onChange(of: filterText) { _, _ in
      selectedIndex = 0
    }
  }

  @ViewBuilder
  private func slashCommandItemLabel(
    item: SlashCommandItem,
    isSelected: Bool
  ) -> some View {
    let iconColor =
      isSelected ? AnyShapeStyle(workbenchAccentColor) : AnyShapeStyle(WorkbenchTheme.secondaryText)
    HStack(spacing: 10) {
      Image(systemName: item.systemImage)
        .font(.system(size: WorkbenchIconSize.inline, weight: .medium))
        .frame(width: 24, height: 24)
        .foregroundStyle(iconColor)

      VStack(alignment: .leading, spacing: 1) {
        Text(item.title)
          .font(.workbenchBody.weight(isSelected ? .semibold : .regular))
          .foregroundStyle(Color.primary)

        Text(item.subtitle)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      Spacer()
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(
          isSelected ? workbenchAccentColor.opacity(WorkbenchOpacity.accentBackground) : Color.clear
        )
    )
  }
}

extension MacMarkdownTextView {
  func configureSlashCommandHandler(
    on textView: DroppableMarkdownTextView,
    coordinator: Coordinator
  ) {
    let handler = onSlashCommandKey
    textView.slashCommandKeyHandler = { [weak textView, weak coordinator] key in
      guard let textView, let coordinator, !textView.hasMarkedText() else { return false }
      let applier = MarkdownPopoverEditApplier(
        applySlashSnippet: { [weak textView, weak coordinator] snippet in
          guard let textView, let coordinator else { return false }
          return coordinator.applySlashCommand(snippet, in: textView)
        },
        applyCompletionCandidate: { [weak textView, weak coordinator] candidate in
          guard let textView, let coordinator else { return false }
          return coordinator.applyCompletionCandidate(candidate, in: textView)
        }
      )
      return handler(key, applier)
    }
  }
}
