import AppKit
import Foundation
import PublishingWorkbenchCore
import SwiftUI

/// Values used to keep the native toolbar readable while the workspace moves
/// through its three supported window-width bands. Keeping this presentation
/// policy independent of `ContentView` lets every toolbar placement use the
/// same visual language without observing editor state from the toolbar.
enum WorkspaceTopBarPresentation {
  enum Density: Equatable {
    case expanded
    case compact
    case minimal
  }

  struct PreviewAvailability: Equatable {
    enum DefaultAction: Equatable {
      case browser
      case inApp
    }

    let isLivePreviewRunning: Bool
    let isBrowserPreviewEnabled: Bool

    var defaultAction: DefaultAction {
      if isBrowserPreviewEnabled { return .browser }
      return .inApp
    }

    var accessibilityValue: String {
      switch defaultAction {
      case .browser: return String(localized: "在浏览器中预览当前文章")
      case .inApp:
        return isLivePreviewRunning ? String(localized: "正在运行") : String(localized: "准备就绪")
      }
    }
  }

  enum SidebarVisibility: Equatable {
    case visible
    case hidden

    var title: String {
      switch self {
      case .visible: return String(localized: "隐藏侧栏")
      case .hidden: return String(localized: "显示侧栏")
      }
    }

    var accessibilityValue: String {
      switch self {
      case .visible: return String(localized: "侧栏已显示")
      case .hidden: return String(localized: "侧栏已隐藏")
      }
    }
  }

  static let expandedMinimumWidth: CGFloat = 1_180
  static let compactMinimumWidth: CGFloat = 960

  static func density(for workspaceWidth: CGFloat) -> Density {
    if workspaceWidth >= expandedMinimumWidth {
      return .expanded
    }
    if workspaceWidth >= compactMinimumWidth {
      return .compact
    }
    return .minimal
  }

  static func density(for band: WorkspaceResponsiveLayoutSnapshot.Band) -> Density {
    switch band {
    case .constrained: .minimal
    case .compactInspector: .compact
    case .standardInspector: .expanded
    }
  }

  static func searchWidth(for density: Density, scale: CGFloat = 1) -> CGFloat {
    let base: CGFloat =
      switch density {
      case .expanded: 340
      case .compact: 216
      case .minimal: 32
      }
    guard scale != 1 else { return base }
    switch density {
    case .expanded: return min(420, (base * scale).rounded())
    case .compact: return min(272, (base * scale).rounded())
    case .minimal: return max(base, (base * scale).rounded())
    }
  }

  static func searchHeight(scale: CGFloat = 1) -> CGFloat {
    max(28, (28 * scale).rounded())
  }

  /// The toolbar may only report a healthy repository after every blocking
  /// condition in the scan has been ruled out. Order matters: a missing Git
  /// directory makes change counts meaningless, and blocking issues outrank
  /// pending local or remote changes.
  enum RepositoryScanStatus: Equatable {
    case missingGitDirectory
    case blockingIssues(count: Int)
    case remoteChanges(count: Int)
    case localChanges(count: Int)
    case ready
  }

  static func repositoryScanStatus(for report: RepositoryScanReport) -> RepositoryScanStatus {
    guard report.hasGitDirectory else { return .missingGitDirectory }
    let blockingCount = report.preflightIssues.filter { $0.severity == .error }.count
    if blockingCount > 0 { return .blockingIssues(count: blockingCount) }
    if !report.remoteChangedFiles.isEmpty {
      return .remoteChanges(count: report.remoteChangedFiles.count)
    }
    if !report.changedFiles.isEmpty { return .localChanges(count: report.changedFiles.count) }
    return .ready
  }
}

struct WorkspaceToolbarMenuLabel: View {
  let title: String
  let systemImage: String
  let showsTitle: Bool
  var iconColor: Color = WorkbenchTheme.secondaryText
  var siteKindDisplayName: String = ""
  var showsMenuChevron = false

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: systemImage)
        .foregroundStyle(iconColor)
      if showsTitle {
        Text(title)
          .foregroundStyle(.primary)
          .workbenchTruncatedTitle(title)
        if !siteKindDisplayName.isEmpty {
          Text(siteKindDisplayName)
            .font(.workbenchMetadata.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, WorkbenchSpacing.tight)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .foregroundStyle(.workbenchSecondary)
        }
        if showsMenuChevron {
          Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: WorkbenchIconSize.indicator, weight: .semibold))
            .foregroundStyle(.workbenchSecondary)
        }
      }
    }
    .font(.workbenchButtonLabel)
    .frame(minWidth: showsTitle ? nil : 28, minHeight: 24)
    .padding(.horizontal, showsTitle ? 6 : 0)
    .contentShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge, style: .continuous))
    .accessibilityHidden(true)
  }
}

/// Search only searches: live article statistics belong to the editor's
/// status bar, so the toolbar never duplicates them.
struct OmniCommandSearchBar: View {
  let density: WorkspaceTopBarPresentation.Density
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)

        switch density {
        case .expanded:
          Text("搜索草稿、标签与指令…")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        case .compact:
          Text("搜索…")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        case .minimal:
          EmptyView()
        }

        if density != .minimal {
          Spacer(minLength: 4)

          Text("⇧⌘K")
            .font(.workbenchMetadata.weight(.bold))
            .padding(.horizontal, WorkbenchSpacing.tight)
            .padding(.vertical, 1)
            .background(
              Color.primary.opacity(0.08),
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            )
            .foregroundStyle(.workbenchSecondary)
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .frame(width: WorkspaceTopBarPresentation.searchWidth(for: density))
      .frame(minHeight: 28)
      .background(
        Color.primary.opacity(0.06),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
      )
      .contentShape(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous))
    }
    .buttonStyle(
      WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control, lineWidth: 1.5)
    )
    .layoutPriority(1)
    .help(String(localized: "唤起命令面板与全局搜索 (⇧⌘K)"))
    .accessibilityLabel("全局搜索")
    .accessibilityIdentifier("workspace-command-search")
  }
}

enum WorkspaceToolbarButtonProminence: Equatable {
  case standard
  case primaryAction
}

struct WorkspaceToolbarIconButtonStyle: ButtonStyle {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Environment(\.workbenchProminentActionFill) private var workbenchProminentActionFill
  let isActive: Bool
  let showsTitle: Bool
  let prominence: WorkspaceToolbarButtonProminence

  @Environment(\.isFocused) private var isFocused
  // Custom button styles do not inherit AppKit's disabled appearance, so the
  // style must dim itself; otherwise disabled commands look actionable.
  @Environment(\.isEnabled) private var isEnabled

  init(
    isActive: Bool,
    showsTitle: Bool = false,
    prominence: WorkspaceToolbarButtonProminence = .standard
  ) {
    self.isActive = isActive
    self.showsTitle = showsTitle
    self.prominence = prominence
  }

  func makeBody(configuration: Configuration) -> some View {
    styledLabel(configuration.label)
      .font(.workbenchButtonLabel)
      .symbolVariant(isActive ? .fill : .none)
      .foregroundStyle(foregroundColor)
      .padding(.horizontal, showsTitle ? 8 : 4)
      .frame(minWidth: showsTitle ? nil : 28, minHeight: 28)
      .fixedSize(horizontal: showsTitle, vertical: false)
      .background {
        let shape = RoundedRectangle(
          cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
        WorkspaceToolbarHoverBackground(
          shape: shape,
          baseFill: backgroundColor(isPressed: configuration.isPressed),
          prominence: prominence,
          isEnabled: isEnabled,
          isActive: isActive,
          isPressed: configuration.isPressed
        )
      }
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
          .strokeBorder(
            isFocused ? workbenchAccentColor : Color.clear,
            lineWidth: isFocused ? 1.5 : 0
          )
      }
      .contentShape(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous))
  }

  @ViewBuilder
  private func styledLabel(_ label: Configuration.Label) -> some View {
    if showsTitle {
      label.labelStyle(.titleAndIcon)
    } else {
      label.labelStyle(.iconOnly)
    }
  }

  private var foregroundColor: Color {
    guard isEnabled else { return Color(nsColor: .tertiaryLabelColor) }
    switch prominence {
    case .standard:
      return isActive ? workbenchAccentColor : WorkbenchTheme.secondaryText
    case .primaryAction:
      return WorkbenchTheme.primaryActionForeground
    }
  }

  private func backgroundColor(isPressed: Bool) -> Color {
    if prominence == .primaryAction {
      guard isEnabled else { return Color.primary.opacity(0.08) }
      return isPressed ? workbenchProminentActionFill.opacity(0.88) : workbenchProminentActionFill
    }
    if isPressed {
      return Color.primary.opacity(0.08)
    }
    if isActive {
      return workbenchAccentColor.opacity(WorkbenchOpacity.selectionBackground)
    }
    return .clear
  }
}

private struct WorkspaceToolbarHoverBackground: View {
  let shape: RoundedRectangle
  let baseFill: Color
  let prominence: WorkspaceToolbarButtonProminence
  let isEnabled: Bool
  let isActive: Bool
  let isPressed: Bool
  @State private var isHovered = false

  var body: some View {
    shape
      .fill(baseFill)
      .overlay {
        if isEnabled {
          if prominence == .primaryAction {
            if isPressed {
              shape.fill(Color.black.opacity(0.12))
            } else if isHovered {
              shape.fill(Color.white.opacity(0.08))
            }
          } else if isHovered && !isPressed && !isActive {
            shape.fill(Color.primary.opacity(0.06))
          }
        }
      }
      .onHover { isHovered = $0 }
  }
}

/// A standalone sidebar command for the native navigation placement. The
/// parent owns the actual split-view visibility, while this component keeps
/// the selected/hidden state available to VoiceOver.
struct WorkspaceSidebarToggleToolbarButton: View {
  let visibility: WorkspaceTopBarPresentation.SidebarVisibility
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(visibility.title, systemImage: "sidebar.left")
    }
    .buttonStyle(
      WorkspaceToolbarIconButtonStyle(
        isActive: visibility == .visible,
        showsTitle: false
      )
    )
    .help(visibility.title)
    .accessibilityLabel(String(localized: "侧栏"))
    .accessibilityValue(visibility.accessibilityValue)
    .accessibilityIdentifier("workspace-sidebar-toggle")
  }
}

struct WorkspacePreviewToolbarButton: View {
  let availability: WorkspaceTopBarPresentation.PreviewAvailability
  let showsTitle: Bool
  let openLivePreview: () -> Void
  let openBrowserPreview: () -> Void
  var stopLivePreview: (() -> Void)? = nil

  var body: some View {
    Menu {
      Button(action: openBrowserPreview) {
        Label(String(localized: "在浏览器打开当前文章"), systemImage: "safari")
      }
      .disabled(!availability.isBrowserPreviewEnabled)

      Button(action: openLivePreview) {
        Label(
          availability.isLivePreviewRunning
            ? String(localized: "打开应用内实时预览（运行中）")
            : String(localized: "在应用内预览"),
          systemImage: availability.isLivePreviewRunning ? "play.rectangle.fill" : "play.rectangle"
        )
      }

      if availability.isLivePreviewRunning, let stopLivePreview {
        Divider()
        Button(action: stopLivePreview) {
          Label(String(localized: "停止本地预览服务"), systemImage: "stop.circle")
        }
      }
    } label: {
      // Menus ignore the toolbar ButtonStyle, so the title visibility must be
      // chosen on the label itself.
      Group {
        if showsTitle {
          previewLabel.labelStyle(.titleAndIcon)
        } else {
          previewLabel.labelStyle(.iconOnly)
        }
      }
      .overlay(alignment: .topTrailing) {
        if availability.isLivePreviewRunning {
          Circle()
            .fill(WorkbenchTheme.success)
            .frame(width: 6, height: 6)
            .offset(x: 3, y: -1)
            .accessibilityHidden(true)
        }
      }
    } primaryAction: {
      switch availability.defaultAction {
      case .browser: openBrowserPreview()
      case .inApp: openLivePreview()
      }
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.visible)
    .help(
      availability.defaultAction == .browser
        ? String(localized: "在系统浏览器中打开当前文章；按住可打开菜单")
        : String(localized: "在 RepoPress Studio 中打开实时预览")
    )
    .accessibilityLabel(String(localized: "预览"))
    .accessibilityValue(availability.accessibilityValue)
    .accessibilityIdentifier("workspace-preview")
  }

  private var previewLabel: Label<Text, Image> {
    Label(
      String(localized: "预览"),
      systemImage: availability.defaultAction == .browser ? "safari" : "play.rectangle"
    )
  }
}

struct WorkspaceToolbarLeadingContent: View {
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction
  let store: WorkbenchStore
  @ObservedObject private var shell: WorkbenchShellFeatureFacade
  @ObservedObject private var publishStatus: WorkbenchPublishStatusFeatureFacade
  let isCompact: Bool
  let openSiteSettings: () -> Void

  init(store: WorkbenchStore, isCompact: Bool, openSiteSettings: @escaping () -> Void = {}) {
    self.store = store
    _shell = ObservedObject(wrappedValue: store.shell)
    _publishStatus = ObservedObject(wrappedValue: store.publishStatus)
    self.isCompact = isCompact
    self.openSiteSettings = openSiteSettings
  }

  private var trimmedRepositoryPath: String? {
    let trimmed = shell.activeProfile.localRepositoryRootPath
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private var resolvedDeploymentSiteURL: URL? {
    guard
      let raw = shell.activeProfile.deploymentSiteURL?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    else { return nil }
    return URL(string: raw)
  }

  var body: some View {
    Menu {
      Picker(
        String(localized: "切换个人网站"),
        selection: Binding(
          get: { shell.activeProfileID },
          set: { store.selectProfile($0) }
        )
      ) {
        ForEach(shell.publishingProfiles) { profile in
          Text(profile.name).tag(profile.id)
        }
      }
      Divider()
      Button {
        Task { await store.repository.scanAsync() }
      } label: {
        Label(String(localized: "重新扫描仓库"), systemImage: "arrow.clockwise")
      }
      .disabled(trimmedRepositoryPath == nil)

      Button {
        guard let trimmedRepositoryPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: trimmedRepositoryPath)]
        )
      } label: {
        Label(String(localized: "在访达中显示仓库"), systemImage: "folder")
      }
      .disabled(trimmedRepositoryPath == nil)

      if let liveURL = resolvedDeploymentSiteURL {
        Button {
          NSWorkspace.shared.open(liveURL)
        } label: {
          Label(String(localized: "打开线上网站主页"), systemImage: "safari")
        }
      }

      Divider()
      Button {
        if let settingsWorkspaceCommandAction {
          settingsWorkspaceCommandAction.open(.tab(.defaultRules))
        } else {
          openSiteSettings()
        }
      } label: {
        Label(String(localized: "内容与路径设置…"), systemImage: "slider.horizontal.3")
      }
      Button(action: openSiteSettings) {
        Label(String(localized: "站点设置…"), systemImage: "network")
      }
    } label: {
      WorkspaceToolbarMenuLabel(
        title: shell.activeProfile.name,
        systemImage: "globe",
        showsTitle: !isCompact,
        siteKindDisplayName: shell.activeProfile.siteKind.localizedDisplayName,
        showsMenuChevron: !isCompact
      )
      .overlay(alignment: .topLeading) {
        Circle()
          .fill(siteSyncStatus.color)
          .frame(width: 7, height: 7)
          .offset(x: 16, y: 1)
          .accessibilityHidden(true)
      }
      .frame(
        minWidth: isCompact ? 30 : nil,
        maxWidth: isCompact ? 30 : 220,
        minHeight: 28,
        alignment: .leading
      )
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .help(
      String(
        localized:
          "个人网站：\(shell.activeProfile.name) · \(shell.activeProfile.siteKind.localizedDisplayName) · \(siteSyncStatus.label)"
      )
    )
    .accessibilityLabel("切换个人网站")
    .accessibilityValue("\(shell.activeProfile.name)，\(siteSyncStatus.label)")
    .accessibilityIdentifier("workspace-profile-menu")
  }

  private var siteSyncStatus: (color: Color, label: String) {
    let profile = publishStatus.activeProfile
    if profile.purpose.requiresRepositoryReadiness,
      profile.localRepositoryRootPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      return (WorkbenchTheme.risk, String(localized: "仓库未配置"))
    }
    guard let report = publishStatus.repositoryReport else {
      return (WorkbenchTheme.neutral, String(localized: "站点待扫描"))
    }
    switch WorkspaceTopBarPresentation.repositoryScanStatus(for: report) {
    case .missingGitDirectory:
      return (WorkbenchTheme.risk, String(localized: "未发现 Git 仓库"))
    case .blockingIssues(let count):
      return (WorkbenchTheme.risk, String(localized: "仓库有 \(count) 个阻断项"))
    case .remoteChanges(let count):
      return (WorkbenchTheme.info, String(localized: "远端有 \(count) 项变化"))
    case .localChanges(let count):
      return (WorkbenchTheme.warning, String(localized: "本地有 \(count) 项变化"))
    case .ready:
      return (WorkbenchTheme.success, String(localized: "站点已同步"))
    }
  }
}
