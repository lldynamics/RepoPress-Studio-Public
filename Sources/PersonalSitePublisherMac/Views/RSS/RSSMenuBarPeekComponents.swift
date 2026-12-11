import SwiftUI

struct RSSMenuBarPeekRow: View {
  let item: RSSMenuBarPeekItem
  let onOpen: () -> Void
  let onOpenWeb: (() -> Void)?
  let onToggleStar: () -> Void
  let onMarkRead: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      Button(action: onOpen) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(item.title)
            .font(.workbenchBody.weight(.medium))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
          HStack(spacing: WorkbenchSpacing.tight) {
            Text(item.feedTitle)
            Text("·")
              .accessibilityHidden(true)
            Text(RSSArticleDatePresentation.string(for: item.publishedAt, now: Date()))
          }
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .accessibilityIdentifier("rss-menu-bar-item-\(item.id)")

      HStack(spacing: WorkbenchSpacing.tight) {
        Button(action: onToggleStar) {
          Image(systemName: item.isStarred ? "star.fill" : "star")
            .font(.system(size: WorkbenchIconSize.inline))
            .foregroundStyle(
              item.isStarred ? WorkbenchTheme.star : WorkbenchTheme.secondaryText
            )
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(item.isStarred ? "取消星标" : "加入星标")
        .accessibilityLabel(
          item.isStarred ? "取消星标：\(item.title)" : "加入星标：\(item.title)"
        )
        .accessibilityIdentifier("rss-menu-bar-star-\(item.id)")

        if let onOpenWeb {
          Button(action: onOpenWeb) {
            Image(systemName: "safari")
              .font(.system(size: WorkbenchIconSize.inline))
              .foregroundStyle(.workbenchSecondary)
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("在默认浏览器中打开原文")
          .accessibilityLabel("在浏览器中打开原文：\(item.title)")
          .accessibilityIdentifier("rss-menu-bar-open-web-\(item.id)")
        }

        Button(action: onMarkRead) {
          Image(systemName: "checkmark.circle")
            .font(.system(size: WorkbenchIconSize.inline))
            .foregroundStyle(.workbenchSecondary)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help("标为已读")
        .accessibilityLabel("标为已读：\(item.title)")
        .accessibilityIdentifier("rss-menu-bar-mark-read-\(item.id)")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(Color.primary.opacity(isHovered ? 0.06 : 0))
    )
    .onHover { hovering in
      isHovered = hovering
    }
    .contextMenu {
      Button("在阅读器中打开", action: onOpen)
      if let onOpenWeb {
        Button("在浏览器中打开原文", action: onOpenWeb)
      }
      Button(item.isStarred ? "取消星标" : "加入星标", action: onToggleStar)
      Divider()
      Button("标为已读", action: onMarkRead)
    }
  }
}

@MainActor
struct RSSMenuBarPeekScene: Scene {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @ObservedObject var coordinator: WorkbenchLaunchCoordinator
  let accentPalette: WorkbenchAccentPalette
  let appearanceMode: WorkbenchAppearanceMode
  @Binding var isInserted: Bool
  let openWorkbench: () -> Void

  init(
    coordinator: WorkbenchLaunchCoordinator,
    accentPalette: WorkbenchAccentPalette,
    appearanceMode: WorkbenchAppearanceMode = .system,
    isInserted: Binding<Bool>,
    openWorkbench: @escaping () -> Void
  ) {
    self.coordinator = coordinator
    self.accentPalette = accentPalette
    self.appearanceMode = appearanceMode
    _isInserted = isInserted
    self.openWorkbench = openWorkbench
  }

  var body: some Scene {
    MenuBarExtra(
      isInserted: RSSMenuBarPeekInsertionBinding.effective(
        preference: $isInserted,
        isModuleEnabled: moduleVisibility.rssEnabled
      )
    ) {
      RSSMenuBarPeekView(
        rssStore: coordinator.rssStore,
        openWorkbench: openWorkbench,
        quickCaptureWithID: coordinator.store.map { store in
          { body, isPrivate in
            store.captureQuickNote(
              bodyMarkdown: body,
              isPrivate: isPrivate,
              selectCreatedDraft: false
            )
          }
        },
        pasteboard: .general
      )
      .workbenchTypography()
      .tint(accentPalette.tint)
      .environment(\.workbenchAccentColor, accentPalette.color)
      .environment(\.workbenchProminentActionFill, accentPalette.prominentActionFill)
      .preferredColorScheme(appearanceMode.colorScheme)
    } label: {
      RSSMenuBarStatusLabel(rssStore: coordinator.rssStore)
    }
    .menuBarExtraStyle(.window)
  }
}

/// MenuBarExtra may echo its current insertion state while reconciling scenes.
/// Do not write that unchanged value back to AppStorage: a defaults notification
/// can invalidate the containing scenes and cause another reconciliation.
@MainActor
enum RSSMenuBarPeekInsertionBinding {
  static func idempotent(_ source: Binding<Bool>) -> Binding<Bool> {
    effective(preference: source, isModuleEnabled: true)
  }

  static func effective(
    preference: Binding<Bool>,
    isModuleEnabled: Bool
  ) -> Binding<Bool> {
    Binding(
      get: { isModuleEnabled && preference.wrappedValue },
      set: { requested in
        guard isModuleEnabled, preference.wrappedValue != requested else { return }
        preference.wrappedValue = requested
      })
  }
}
