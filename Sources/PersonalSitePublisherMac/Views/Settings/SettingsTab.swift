import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

@MainActor
struct SettingsContext {
  let store: WorkbenchStore
  let rssStore: RSSReaderStore?
  let launchCoordinator: WorkbenchLaunchCoordinator
  let activeProfileBinding: Binding<SiteProfile>
  let autoRunPreflightBinding: Binding<Bool>
  let scanRepositoryOnLaunch: Binding<Bool>
  let siteKindBinding: Binding<SiteKind>
  let healthDestination: SettingsConfigurationHealthDestination?
  let healthNavigationRequestID: UUID
  let navigationDestination: SettingsDestination?
  let navigationRequestID: UUID
  let selectedSubsection: SettingsSubsection
  let selectConfigurationHealthDestination: (SettingsConfigurationHealthDestination) -> Void
  let selectSettingsDestination: (SettingsDestination) -> Void
  var updateController: AppUpdateController? = nil
  var revokeActiveBrowserSessions: (() -> Void)? = nil

  var actions: SettingsStoreActions {
    SettingsStoreActions(store: store)
  }
}

enum SettingsTab: Hashable, CaseIterable, Identifiable, Sendable {
  case defaultRules
  case token
  case ai
  case appearance
  case editor
  case rss
  case dataManagement

  var id: String {
    switch self {
    case .defaultRules:
      return "defaultRules"
    case .token:
      return "token"
    case .ai:
      return "ai"
    case .appearance:
      return "appearance"
    case .editor:
      return "editor"
    case .rss:
      return "rss"
    case .dataManagement:
      return "dataManagement"
    }
  }

  var title: String {
    switch self {
    case .defaultRules:
      return String(localized: "内容与路径")
    case .token:
      return String(localized: "发布配置")
    case .ai:
      return String(localized: "AI 与写作")
    case .appearance:
      return String(localized: "通用与外观")
    case .editor:
      return String(localized: "编辑器偏好")
    case .rss:
      return String(localized: "RSS 阅读")
    case .dataManagement:
      return String(localized: "数据与备份")
    }
  }

  var systemImage: String {
    switch self {
    case .defaultRules:
      return "slider.horizontal.3"
    case .token:
      return "link"
    case .ai:
      return "sparkles"
    case .appearance:
      return "paintpalette"
    case .editor:
      return "pencil.line"
    case .rss:
      return "dot.radiowaves.left.and.right"
    case .dataManagement:
      return "externaldrive"
    }
  }

  var subtitle: String {
    switch self {
    case .defaultRules:
      return String(localized: "设置当前站点的文章头信息、文件名和路径模板。")
    case .token:
      return String(localized: "连接代码仓库和部署平台。")
    case .ai:
      return String(localized: "管理所有站点共用的 AI 连接；站点连接选择和写作偏好可分别设置。")
    case .appearance:
      return String(localized: "设置启动行为、主题和强调色。")
    case .editor:
      return String(localized: "管理文章编辑、写作体验与所有站点共用的新文章预设。")
    case .rss:
      return String(localized: "管理 RSS 正文离线保存、OPML、内网访问和历史文章清理。")
    case .dataManagement:
      return String(localized: "管理草稿生命周期、工作区备份、恢复和内容迁移。")
    }
  }

  var isSiteScoped: Bool {
    switch self {
    case .defaultRules, .token:
      return true
    case .ai, .appearance, .editor, .rss, .dataManagement:
      return false
    }
  }

  var scopePresentation: SettingsScopePresentation {
    switch self {
    case .defaultRules, .token:
      return .currentSite
    case .ai:
      return .sharedConnection
    case .appearance, .editor, .rss, .dataManagement:
      return .shared
    }
  }

  var contentMaxWidth: CGFloat {
    switch self {
    case .appearance, .editor, .rss:
      return WorkbenchSettingsMetrics.focusedContentWidth
    case .ai, .dataManagement:
      return WorkbenchSettingsMetrics.detailedContentWidth
    case .defaultRules, .token:
      return .infinity
    }
  }

  /// AI connections are global. Its site-only preferences own their local selector.
  var showsSiteSwitcher: Bool {
    isSiteScoped
  }

  static var visibleTabs: [SettingsTab] { applicationSettings + siteSettings }

  static let siteSettings: [SettingsTab] = [.defaultRules, .token]
  static let applicationSettings: [SettingsTab] = [
    .appearance, .editor, .ai, .rss, .dataManagement,
  ]

  static func tab(forRequestedID id: String) -> SettingsTab? {
    SettingsDestination(requestedID: id)?.tab
  }

  @ViewBuilder
  @MainActor
  func makeContent(context: SettingsContext) -> some View {
    SettingsTabContentFactory.makeContent(for: self, context: context)
  }
}
