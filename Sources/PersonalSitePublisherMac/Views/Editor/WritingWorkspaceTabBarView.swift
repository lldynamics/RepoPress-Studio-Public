import SwiftUI

struct WritingTabDisplayItem: Identifiable, Equatable {
  let id: UUID
  let title: String
  let isPinned: Bool
  let isPreview: Bool
  let isPrimaryPane: Bool
  let isSecondaryPane: Bool
  let isActive: Bool
}

struct WritingSplitComparisonCandidate: Identifiable, Equatable {
  let id: UUID
  let title: String
  let isLinkedTranslation: Bool
}

/// Hugs short tab titles to their natural intrinsic width while capping long
/// titles even inside a horizontal ScrollView (which proposes infinite width).
struct WritingTabCappedTitleLayout: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    guard let first = subviews.first else { return .zero }
    let intrinsic = first.sizeThatFits(.unspecified)
    let proposedLimit = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? maxWidth
    let limit = max(0, min(maxWidth, proposedLimit))
    let width = min(intrinsic.width, limit)
    let measured = first.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    return CGSize(width: width, height: measured.height)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    subviews.first?.place(
      at: bounds.origin,
      anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
    )
  }
}

enum WritingTabPlacement {
  static func usesInlineControls(
    items: [WritingTabDisplayItem], isSplit: Bool, compactHeader: Bool
  ) -> Bool {
    !isSplit && !compactHeader && items.count == 1 && items[0].isActive && !items[0].isPinned
  }
}

private enum WritingTabAccessoryKey: EnvironmentKey {
  static let defaultValue: WritingWorkspaceTabBarView? = nil
}

extension EnvironmentValues {
  var writingTabAccessory: WritingWorkspaceTabBarView? {
    get { self[WritingTabAccessoryKey.self] }
    set { self[WritingTabAccessoryKey.self] = newValue }
  }
}

struct WritingWorkspaceTabBarView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let items: [WritingTabDisplayItem]
  let comparisonCandidates: [WritingSplitComparisonCandidate]
  let isSplitActive: Bool
  @Binding var isDualScrollSyncEnabled: Bool
  @Binding var isCompactHeaderEnabled: Bool
  let onSelectTab: (UUID) -> Void
  let onTogglePin: (UUID) -> Void
  let onCloseTab: (UUID) -> Void
  let onCloseUnpinned: () -> Void
  let onCloseOthers: (UUID) -> Void
  let onOpenInSplit: (UUID) -> Void
  let onSwapSplitPanes: () -> Void
  let onCloseSplit: () -> Void
  var onCreateNewDraft: (() -> Void)? = nil
  var inline = false

  @State private var hoveredTabID: UUID?

  private var activeItem: WritingTabDisplayItem? {
    items.first(where: \.isActive)
  }

  private var translationCandidates: [WritingSplitComparisonCandidate] {
    comparisonCandidates.filter(\.isLinkedTranslation)
  }

  private var regularCandidates: [WritingSplitComparisonCandidate] {
    comparisonCandidates.filter { !$0.isLinkedTranslation }
  }

  private var adaptiveMaxTitleWidth: CGFloat {
    if items.count <= 2 { return 380 }
    if items.count <= 4 { return 280 }
    return 220
  }

  var body: some View {
    if inline {
      trailingControls
    } else {
      tabBar
    }
  }

  private var tabBar: some View {
    HStack(spacing: WorkbenchSpacing.icon) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: WorkbenchSpacing.tight) {
            ForEach(items) { item in
              tabChip(for: item)
                .id(item.id)
            }
            if let onCreateNewDraft {
              Button(action: onCreateNewDraft) {
                Image(systemName: "plus")
                  .font(.workbenchMetadata.weight(.semibold))
                  .foregroundStyle(.workbenchSecondary)
                  .frame(width: WorkbenchIconSize.section, height: WorkbenchIconSize.section)
                  .contentShape(Rectangle())
              }
              .buttonStyle(
                WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control)
              )
              .help(String(localized: "新建文章（⌘N）"))
              .accessibilityLabel(String(localized: "新建文章"))
              .accessibilityIdentifier("writing-tabbar-new-draft")
            }
          }
          .padding(.vertical, 2)
        }
        .onChange(of: activeItem?.id, initial: true) { _, id in
          if let id { proxy.scrollTo(id) }
        }
      }

      trailingControls
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, 2)
    .background(WorkbenchSurface.sidebar.opacity(0.55))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "文章标签栏"))
    .accessibilityIdentifier("writing-workspace-tab-bar")
  }

  private func tabChip(for item: WritingTabDisplayItem) -> some View {
    let isHovered = hoveredTabID == item.id
    return HStack(spacing: WorkbenchSpacing.tight) {
      if item.isPinned {
        Button {
          onTogglePin(item.id)
        } label: {
          Image(systemName: "pin.fill")
            .font(.workbenchMetadata)
            .foregroundStyle(workbenchAccentColor)
            .frame(width: WorkbenchIconSize.toolbar, height: WorkbenchIconSize.toolbar)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(String(localized: "取消固定标签页"))
        .accessibilityLabel(String(localized: "取消固定标签页"))
        .accessibilityIdentifier("writing-tab-pin-\(item.id.uuidString)")
      }

      Button {
        onSelectTab(item.id)
      } label: {
        HStack(spacing: WorkbenchSpacing.tight) {
          if isSplitActive, item.isPrimaryPane || item.isSecondaryPane {
            Text(item.isPrimaryPane ? "左" : "右")
              .font(.workbenchMetadata.weight(.semibold))
              .foregroundStyle(item.isActive ? workbenchAccentColor : WorkbenchTheme.secondaryText)
              .padding(.horizontal, WorkbenchSpacing.tight)
              .background(
                WorkbenchBackgroundStyle.control,
                in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
              )
          }
          WritingTabCappedTitleLayout(maxWidth: adaptiveMaxTitleWidth) {
            Text(item.title)
              .font(
                item.isActive
                  ? .workbenchMetadata.weight(.semibold)
                  : (item.isPreview ? .workbenchMetadata.italic() : .workbenchMetadata)
              )
              .foregroundStyle(item.isActive ? Color.primary : WorkbenchTheme.secondaryText)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .help(item.title)
      .accessibilityLabel(item.title)
      .accessibilityAddTraits(item.isActive ? .isSelected : [])
      .accessibilityValue(
        item.isPinned ? String(localized: "已固定") : (item.isPreview ? String(localized: "预览标签") : "")
      )
      .accessibilityIdentifier("writing-tab-select-\(item.id.uuidString)")

      if items.count > 1 || !item.isPinned {
        Button {
          onCloseTab(item.id)
        } label: {
          Image(systemName: "xmark")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .frame(width: WorkbenchIconSize.toolbar, height: WorkbenchIconSize.toolbar)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .opacity(item.isActive || isHovered ? 1 : 0.45)
        .help(String(localized: "关闭标签页"))
        .accessibilityLabel(String(localized: "关闭标签页"))
        .accessibilityIdentifier("writing-tab-close-\(item.id.uuidString)")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.icon)
    .padding(.vertical, 2)
    .background(
      item.isActive
        ? WorkbenchBackgroundStyle.card
        : (isHovered ? AnyShapeStyle(Color.primary.opacity(0.05)) : AnyShapeStyle(Color.clear)),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .strokeBorder(
          item.isActive
            ? workbenchAccentColor.opacity(0.6) : Color(nsColor: .separatorColor).opacity(0.3),
          lineWidth: item.isActive ? 1.15 : 0.65
        )
    }
    .onHover { hovering in
      hoveredTabID = hovering ? item.id : (hoveredTabID == item.id ? nil : hoveredTabID)
    }
    .contextMenu {
      Button {
        onTogglePin(item.id)
      } label: {
        Label(
          item.isPinned ? "取消固定标签页" : "固定标签页",
          systemImage: item.isPinned ? "pin.slash" : "pin"
        )
      }

      if !item.isPrimaryPane {
        Button {
          onOpenInSplit(item.id)
        } label: {
          Label("在右侧并排对照", systemImage: "rectangle.split.2x1")
        }
      }

      Divider()

      Button {
        onCloseTab(item.id)
      } label: {
        Label("关闭标签页", systemImage: "xmark")
      }

      Button {
        onCloseOthers(item.id)
      } label: {
        Label("关闭其他未固定标签页", systemImage: "xmark.square")
      }

      Button {
        onCloseUnpinned()
      } label: {
        Label("关闭全部未固定标签页", systemImage: "rectangle.stack.badge.minus")
      }
    }
  }

  private var trailingControls: some View {
    HStack(spacing: 2) {
      Button {
        isCompactHeaderEnabled.toggle()
      } label: {
        Image(
          systemName: isCompactHeaderEnabled
            ? "rectangle.expand.vertical" : "rectangle.compress.vertical"
        )
        .font(.workbenchMetadata.weight(.medium))
        .frame(width: WorkbenchIconSize.section, height: WorkbenchIconSize.section)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .foregroundStyle(isCompactHeaderEnabled ? workbenchAccentColor : WorkbenchTheme.secondaryText)
      .help(
        isCompactHeaderEnabled
          ? String(localized: "展开文章标题与信息胶囊")
          : String(localized: "紧凑视图：收起标题区以显示更多正文")
      )
      .accessibilityLabel(
        isCompactHeaderEnabled
          ? String(localized: "展开文章标题区")
          : String(localized: "收起文章标题区")
      )
      .accessibilityValue(
        isCompactHeaderEnabled ? String(localized: "已收起") : String(localized: "已展开")
      )
      .accessibilityIdentifier("writing-tabbar-compact-header-toggle")

      if isSplitActive {
        Toggle(isOn: $isDualScrollSyncEnabled) {
          Label(
            "同步滚动",
            systemImage: isDualScrollSyncEnabled
              ? "arrow.up.and.down.circle.fill" : "arrow.up.and.down.circle"
          )
          .labelStyle(.titleAndIcon)
          .font(.workbenchMetadata)
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .help(scrollSyncHint)
        .accessibilityLabel("双文档同步滚动")
        .accessibilityHint(Text(verbatim: scrollSyncHint))
        .accessibilityIdentifier("writing-split-scroll-sync")
      }
      splitComparisonMenu
    }
  }

  private var scrollSyncHint: String {
    isDualScrollSyncEnabled
      ? String(localized: "两篇文章会按标题顺序对齐，无法对齐时按比例滚动。点按可独立滚动。")
      : String(localized: "开启后，滚动任一篇文章，另一篇会跟随滚动。")
  }

  private var splitComparisonMenu: some View {
    Menu {
      if inline, let onCreateNewDraft {
        Button("新建文章", action: onCreateNewDraft)
          .accessibilityIdentifier("writing-tabbar-new-draft")
      }
      if let activeItem {
        if inline {
          Button("关闭标签页") { onCloseTab(activeItem.id) }
        }
        Button {
          onTogglePin(activeItem.id)
        } label: {
          Label(
            activeItem.isPinned ? "取消固定当前标签页" : "固定当前标签页",
            systemImage: activeItem.isPinned ? "pin.slash" : "pin"
          )
        }
        Divider()
      }

      if isSplitActive {
        Toggle(isOn: $isDualScrollSyncEnabled) {
          Label("双文档同步滚动", systemImage: "arrow.up.and.down.circle")
        }
        .help(scrollSyncHint)

        Button(action: onSwapSplitPanes) {
          Label("交换左右并排文档", systemImage: "arrow.left.arrow.right")
        }

        Button(action: onCloseSplit) {
          Label("关闭并排对照", systemImage: "xmark.rectangle.portrait")
        }

        Divider()
      }

      if comparisonCandidates.isEmpty {
        Text("暂无其他可并排对照的文章")
      } else {
        if !translationCandidates.isEmpty {
          Section("多语言译文对照") {
            ForEach(translationCandidates) { candidate in
              Button {
                onOpenInSplit(candidate.id)
              } label: {
                Label(candidate.title, systemImage: "character.book.closed")
              }
            }
          }
        }
        if !regularCandidates.isEmpty {
          Section("选择右侧对照文章") {
            ForEach(regularCandidates) { candidate in
              Button {
                onOpenInSplit(candidate.id)
              } label: {
                Label(candidate.title, systemImage: "doc.text")
              }
            }
          }
        }
      }
    } label: {
      Image(systemName: isSplitActive ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
        .font(.workbenchMetadata.weight(.medium))
        .foregroundStyle(isSplitActive ? workbenchAccentColor : WorkbenchTheme.secondaryText)
        .frame(width: WorkbenchIconSize.section, height: WorkbenchIconSize.section)
        .overlay(alignment: .topTrailing) {
          if !isSplitActive, !translationCandidates.isEmpty {
            Circle()
              .fill(workbenchAccentColor)
              .frame(width: 5, height: 5)
              .offset(x: -2, y: 2)
              .accessibilityHidden(true)
          }
        }
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(
      isSplitActive
        ? String(localized: "并排对照选项：同步滚动、交换左右、切换或关闭对照")
        : String(localized: "在右侧并排打开另一篇文章，便于系列文章引用或译文对照")
    )
    .accessibilityLabel(isSplitActive ? String(localized: "切换并排对照文章") : String(localized: "并排对照"))
    .accessibilityIdentifier("writing-split-comparison-menu")
  }
}
