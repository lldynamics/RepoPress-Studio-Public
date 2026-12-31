import PublishingKnowledgeCore
import SwiftUI

/// RSS has its own reading-oriented native toolbar items. Each button stays a
/// direct toolbar child at the call site so AppKit preserves its AX target.
struct WorkspaceRSSReadingToolbar: View {
  @ObservedObject private var rssStore: RSSReaderStore
  @ObservedObject private var commandRouter: WorkspaceSceneCommandRouter

  init(
    rssStore: RSSReaderStore,
    commandRouter: WorkspaceSceneCommandRouter
  ) {
    _rssStore = ObservedObject(wrappedValue: rssStore)
    _commandRouter = ObservedObject(wrappedValue: commandRouter)
  }

  var body: some View {
    Group {
      WorkspaceToolbarActionButton(
        title: String(localized: "刷新"),
        systemImage: rssStore.refreshingFeedIDs.isEmpty
          ? "arrow.clockwise" : "arrow.triangle.2.circlepath.circle.fill",
        accessibilityIdentifier: "workspace-rss-refresh",
        isActive: !rssStore.refreshingFeedIDs.isEmpty,
        isEnabled: rssStore.refreshingFeedIDs.isEmpty,
        help: String(localized: "刷新 RSS 订阅")
      ) {
        Task { await rssStore.refreshAll() }
      }

      WorkspaceToolbarActionButton(
        title: String(localized: "上一篇文章"),
        systemImage: "arrow.left",
        accessibilityIdentifier: "workspace-rss-previous-article",
        isEnabled: commandRouter.rssReaderCommandActions?.canNavigatePrevious ?? false,
        help: String(localized: "阅读上一篇文章（⌃⌘←）")
      ) {
        commandRouter.rssReaderCommandActions?.navigatePrevious()
      }

      WorkspaceToolbarActionButton(
        title: String(localized: "下一篇文章"),
        systemImage: "arrow.right",
        accessibilityIdentifier: "workspace-rss-next-article",
        isEnabled: commandRouter.rssReaderCommandActions?.canNavigateNext ?? false,
        help: String(localized: "阅读下一篇文章（⌃⌘→）")
      ) {
        commandRouter.rssReaderCommandActions?.navigateNext()
      }

      WorkspaceToolbarActionButton(
        title: String(localized: "切换已读状态"),
        systemImage: "checkmark.circle",
        accessibilityIdentifier: "workspace-rss-toggle-read",
        isEnabled: commandRouter.rssReaderCommandActions?.canActOnArticle ?? false,
        help: String(localized: "切换当前文章的已读状态（⌃⌘U）")
      ) {
        commandRouter.rssReaderCommandActions?.toggleRead()
      }
    }
  }
}

struct WorkspaceImagesToolbar: View {
  @ObservedObject private var session: RepositoryImageBrowserSession
  let profileID: UUID
  let rescanAction: () -> Void

  init(session: RepositoryImageBrowserSession, profileID: UUID, rescanAction: @escaping () -> Void)
  {
    _session = ObservedObject(wrappedValue: session)
    self.profileID = profileID
    self.rescanAction = rescanAction
  }

  var body: some View {
    SiteImagePresetControls(profileID: profileID)
      .id(profileID)
      .accessibilityIdentifier("workspace-images-import-preset")
    WorkspaceToolbarActionButton(
      title: String(localized: "重新扫描图片"),
      systemImage: session.isLoading
        ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise",
      accessibilityIdentifier: "workspace-images-rescan",
      isActive: session.isLoading,
      isEnabled: !session.isLoading,
      help: String(localized: "重新扫描当前站点仓库图片与资源")
    ) {
      rescanAction()
    }
  }
}

/// A single, independently accessible toolbar action. It deliberately stays
/// a `Button` so callers can place several instances in one native
/// `ToolbarItemGroup(.primaryAction)` without turning the action row into a
/// custom hit target or menu.
struct WorkspaceToolbarActionButton: View {
  let title: String
  let systemImage: String
  let accessibilityIdentifier: String
  let isActive: Bool
  let isEnabled: Bool
  let showsTitle: Bool
  let help: String
  let action: () -> Void

  init(
    title: String,
    systemImage: String,
    accessibilityIdentifier: String,
    isActive: Bool = false,
    isEnabled: Bool = true,
    showsTitle: Bool = false,
    help: String? = nil,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.systemImage = systemImage
    self.accessibilityIdentifier = accessibilityIdentifier
    self.isActive = isActive
    self.isEnabled = isEnabled
    self.showsTitle = showsTitle
    self.help = help ?? title
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Label(title, systemImage: systemImage)
    }
    .buttonStyle(
      WorkspaceToolbarIconButtonStyle(
        isActive: isActive,
        showsTitle: showsTitle
      )
    )
    .disabled(!isEnabled)
    .help(help)
    .accessibilityLabel(title)
    .accessibilityIdentifier(accessibilityIdentifier)
  }
}

struct WorkspaceKnowledgeToolbar: View {
  @ObservedObject var commandRouter: WorkspaceSceneCommandRouter

  var body: some View {
    WorkspaceToolbarActionButton(
      title: String(localized: "导入资料"),
      systemImage: "square.and.arrow.down",
      accessibilityIdentifier: "workspace-library-import",
      isEnabled: commandRouter.knowledgeLibraryCommandActions != nil,
      action: { commandRouter.knowledgeLibraryCommandActions?.importSources() }
    )
  }
}
