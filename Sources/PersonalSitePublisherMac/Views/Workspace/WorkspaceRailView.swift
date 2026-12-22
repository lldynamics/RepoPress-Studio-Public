import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

/// The single primary-navigation rail used at every responsive width. Context
/// lists may yield to the editor or Inspector, but this route anchor stays in
/// the same place until focus mode deliberately removes workspace chrome.
struct WorkspacePrimaryNavigationRail: View {
  static let width = WorkbenchLayoutMode.primaryNavigationRailWidth
  static let primarySections = WorkspaceNavigationRouteDescriptor.primarySections

  @AppStorage("workspace.pinnedModule") private var pinned = ""
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction
  @ObservedObject private var activityStatus: WorkbenchActivityStatusFacade
  let selectedSection: WorkspaceSection
  let siteIssueCount: Int?
  let rssStore: RSSReaderStore?
  let isTaskCenterPresented: Bool
  let onSelectSection: (WorkspaceSection) -> Void
  let openTaskCenter: () -> Void
  @State private var hoveredSection: WorkspaceSection?
  @State private var isTaskCenterHovered = false
  @State private var isSettingsHovered = false

  init(
    store: WorkbenchStore,
    selectedSection: WorkspaceSection,
    siteIssueCount: Int?,
    rssStore: RSSReaderStore? = nil,
    isTaskCenterPresented: Bool = false,
    onSelectSection: @escaping (WorkspaceSection) -> Void,
    openTaskCenter: @escaping () -> Void
  ) {
    _activityStatus = ObservedObject(wrappedValue: store.activityStatus)
    self.selectedSection = selectedSection
    self.siteIssueCount = siteIssueCount
    self.rssStore = rssStore
    self.isTaskCenterPresented = isTaskCenterPresented
    self.onSelectSection = onSelectSection
    self.openTaskCenter = openTaskCenter
  }

  private var scaledWidth: CGFloat {
    max(Self.width, (Self.width * WorkbenchTextScale.current).rounded())
  }

  var body: some View {
    VStack(spacing: WorkbenchSpacing.tight) {
      let sections = moduleVisibility.primarySections
      let ordered =
        sections.filter { $0.rawValue == pinned } + sections.filter { $0.rawValue != pinned }
      ForEach(ordered) { section in
        sectionButton(section)
          .contextMenu {
            if pinned == section.rawValue {
              Button("取消置顶") { pinned = "" }
            } else {
              Button("置顶工作区") { pinned = section.rawValue }
            }
          }
      }

      Spacer(minLength: WorkbenchSpacing.control)

      taskCenterButton
      railSettingsButton
    }
    .padding(.horizontal, WorkbenchSpacing.tight)
    .padding(.vertical, WorkbenchSpacing.control)
    .frame(width: scaledWidth)
    .frame(maxHeight: .infinity)
    .background(WorkbenchSurface.sidebar)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("主要工作区")
    .accessibilityIdentifier("workspace-primary-navigation-rail")
  }

  private func sectionButton(_ section: WorkspaceSection) -> some View {
    let title = WorkspaceNavigationRouteDescriptor.title(for: section)
    let isSelected =
      WorkspaceNavigationRouteDescriptor.primarySection(for: selectedSection) == section
    let isHovered = hoveredSection == section

    return Button {
      onSelectSection(section)
    } label: {
      VStack(spacing: 3) {
        Image(systemName: section.systemImage)
          .font(.system(size: WorkbenchIconSize.toolbar, weight: .semibold))
          .frame(height: 18)

        Text(WorkspaceNavigationRouteDescriptor.accessibilityLabel(for: section))
          .font(.workbenchMetadata)
          .lineLimit(1)
      }
      .foregroundStyle(
        isSelected
          ? workbenchAccentColor : (isHovered ? Color.primary : WorkbenchTheme.secondaryText)
      )
      .frame(maxWidth: .infinity, minHeight: 46)
      .overlay(alignment: .topTrailing) {
        if section == .sync, let count = siteIssueCount, count > 0 {
          issueBadge(count, color: WorkbenchTheme.warning)
            .padding(.top, 2)
            .padding(.trailing, 2)
        } else if section == .rss, let rssStore {
          WorkspaceRailRSSUnreadBadge(rssStore: rssStore, colorScheme: colorScheme)
            .padding(.top, 2)
            .padding(.trailing, 2)
        }
      }
      .background {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
          .fill(
            isSelected
              ? AnyShapeStyle(
                workbenchAccentColor.opacity(WorkbenchOpacity.accentBackground)
              )
              : (isHovered ? WorkbenchBackgroundStyle.subtle : AnyShapeStyle(Color.clear))
          )
      }
      .contentShape(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
      )
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .onHover { hovering in
      if hovering {
        hoveredSection = section
      } else if hoveredSection == section {
        hoveredSection = nil
      }
    }
    .help(
      [
        title + shortcutHint(for: section),
        WorkspaceNavigationRouteDescriptor.checksHint(for: section, issueCount: siteIssueCount),
      ]
      .filter { !$0.isEmpty }.joined(separator: "\n")
    )
    .accessibilityLabel(WorkspaceNavigationRouteDescriptor.accessibilityLabel(for: section))
    .accessibilityValue(sectionAccessibilityValue(for: section, isSelected: isSelected))
    .accessibilityHint(
      WorkspaceNavigationRouteDescriptor.checksHint(for: section, issueCount: siteIssueCount)
    )
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("workspace-sidebar-\(section.rawValue)")
  }

  private func sectionAccessibilityValue(for section: WorkspaceSection, isSelected: Bool) -> String
  {
    let selectionText = isSelected ? String(localized: "已选中") : String(localized: "未选中")
    if section == .rss, let unread = rssStore?.unreadCount, unread > 0 {
      return String(localized: "\(selectionText)，\(unread) 篇未读")
    }
    return selectionText
  }

  private var taskCenterButton: some View {
    Button(action: openTaskCenter) {
      VStack(spacing: 3) {
        Image(
          systemName: (activityStatus.activeTaskCount > 0 || isTaskCenterPresented)
            ? "list.bullet.rectangle.fill"
            : "list.bullet.rectangle"
        )
        .font(.system(size: WorkbenchIconSize.toolbar, weight: .semibold))
        .frame(height: 18)

        Text("任务")
          .font(.workbenchMetadata)
          .lineLimit(1)
      }
      .foregroundStyle(
        isTaskCenterPresented
          ? workbenchAccentColor
          : (isTaskCenterHovered ? Color.primary : WorkbenchTheme.secondaryText)
      )
      .frame(maxWidth: .infinity, minHeight: 46)
      .overlay(alignment: .topTrailing) {
        if activityStatus.failedTaskCount > 0 {
          issueBadge(activityStatus.failedTaskCount, color: WorkbenchTheme.risk)
            .padding(.top, 2)
            .padding(.trailing, 2)
        } else if activityStatus.activeTaskCount > 0 {
          issueBadge(activityStatus.activeTaskCount, color: WorkbenchTheme.progress)
            .padding(.top, 2)
            .padding(.trailing, 2)
        }
      }
      .background {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
          .fill(
            isTaskCenterPresented
              ? AnyShapeStyle(workbenchAccentColor.opacity(WorkbenchOpacity.accentBackground))
              : (isTaskCenterHovered ? WorkbenchBackgroundStyle.subtle : AnyShapeStyle(Color.clear))
          )
      }
      .contentShape(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
      )
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .onHover { isTaskCenterHovered = $0 }
    .help(String(localized: "任务中心（⌥⌘L）"))
    .accessibilityLabel("任务中心")
    .accessibilityValue(taskCenterAccessibilityValue)
    .accessibilityAddTraits(isTaskCenterPresented ? .isSelected : [])
    .accessibilityIdentifier("workspace-task-center-toggle")
  }

  private var railSettingsButton: some View {
    Button {
      if let settingsWorkspaceCommandAction {
        settingsWorkspaceCommandAction.open(nil)
      } else {
        openSettings()
      }
    } label: {
      VStack(spacing: 3) {
        Image(systemName: "gearshape")
          .font(.system(size: WorkbenchIconSize.toolbar, weight: .semibold))
          .frame(height: 18)
        Text("设置")
          .font(.workbenchMetadata)
          .lineLimit(1)
      }
      .foregroundStyle(isSettingsHovered ? Color.primary : WorkbenchTheme.secondaryText)
      .frame(maxWidth: .infinity, minHeight: 42)
      .background {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
          .fill(isSettingsHovered ? WorkbenchBackgroundStyle.subtle : AnyShapeStyle(Color.clear))
      }
      .contentShape(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
      )
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .onHover { isSettingsHovered = $0 }
    .help(String(localized: "设置（⌘,）"))
    .accessibilityLabel("设置")
    .accessibilityIdentifier("workspace-rail-settings-button")
  }

  private func issueBadge(_ count: Int, color: Color) -> some View {
    Text(verbatim: count > 99 ? "99+" : "\(count)")
      .font(.workbenchMetadata.weight(.bold).monospacedDigit())
      .foregroundStyle(colorScheme == .dark ? .black : .white)
      .padding(.horizontal, WorkbenchSpacing.tight)
      .frame(minWidth: 14, minHeight: 14)
      .background(color, in: Capsule())
      .fixedSize()
      .accessibilityHidden(true)
  }

  private var taskCenterAccessibilityValue: String {
    if activityStatus.activeTaskCount == 0, activityStatus.failedTaskCount == 0 {
      return String(localized: "无进行中或失败任务")
    }
    return String(
      localized: "进行中 \(activityStatus.activeTaskCount)，失败 \(activityStatus.failedTaskCount)"
    )
  }

  private func shortcutHint(for section: WorkspaceSection) -> String {
    guard
      WorkspaceNavigationPresentation.commandMenuItems.contains(where: {
        $0.section == section
      })
    else {
      return ""
    }
    return "（\(section.keyboardShortcutLabel)）"
  }
}

private struct WorkspaceRailRSSUnreadBadge: View {
  @ObservedObject var rssStore: RSSReaderStore
  let colorScheme: ColorScheme

  var body: some View {
    let count = rssStore.unreadCount
    if count > 0 {
      Text(verbatim: count > 99 ? "99+" : "\(count)")
        .font(.workbenchMetadata.weight(.bold).monospacedDigit())
        .foregroundStyle(colorScheme == .dark ? .black : .white)
        .padding(.horizontal, WorkbenchSpacing.tight)
        .frame(minWidth: 14, minHeight: 14)
        .background(WorkbenchTheme.info, in: Capsule())
        .fixedSize()
        .accessibilityHidden(true)
    }
  }
}
