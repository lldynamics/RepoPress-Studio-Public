import Foundation

enum SettingsRulesDestination: String, Hashable, Sendable {
  case paths
}

enum SettingsTokenDestination: String, Hashable, Sendable {
  case repository
  case deployment
}

enum SettingsAIDestination: String, Hashable, Sendable {
  case connection
  case credentials
  case writingStyle
}

enum SettingsDataDestination: String, Hashable, Sendable {
  case drafts
  case backup
  case migration
}

/// A one-shot navigation target carried across the main and Settings scenes.
///
/// Top-level selection is persisted separately. Structured destinations are
/// intentionally consumed and cleared so a stale subsection request cannot
/// become the user's reopening preference.
enum SettingsDestination: Hashable, Identifiable, Sendable {
  case tab(SettingsTab)
  case articleDefaults
  case rssNetwork
  case rules(SettingsRulesDestination)
  case token(SettingsTokenDestination)
  case ai(SettingsAIDestination)
  case data(SettingsDataDestination)

  var id: String {
    switch self {
    case .tab(let tab):
      return tab.id
    case .articleDefaults:
      return "appearance.defaults"
    case .rssNetwork:
      return "rss.network"
    case .rules(let destination):
      return "rules.\(destination.rawValue)"
    case .token(let destination):
      return "token.\(destination.rawValue)"
    case .ai(let destination):
      return "ai.\(destination.rawValue)"
    case .data(let destination):
      return "data.\(destination.rawValue)"
    }
  }

  var tab: SettingsTab {
    switch self {
    case .tab(let tab):
      return tab
    case .articleDefaults:
      return .editor
    case .rssNetwork:
      return .rss
    case .rules:
      return .defaultRules
    case .token:
      return .token
    case .ai:
      return .ai
    case .data:
      return .dataManagement
    }
  }

  init?(requestedID: String) {
    switch requestedID {
    case "configurationStatus", "configurationReadiness", "status.repo", "status.health":
      self = .tab(.token)
    case "privacy", "privacy.quickHide", "privacy.masking", "privacy.maskingToggle",
      "privacy.status",
      "privacyMasking", "privacyStatus":
      self = .tab(.appearance)
    case "editor.preview", "editorPreview":
      self = .tab(.editor)
    case "appearance.interfaceDensity":
      self = .tab(.appearance)
    case "rules.paths":
      self = .rules(.paths)
    case "token.repository":
      self = .token(.repository)
    case "token.deployment":
      self = .token(.deployment)
    case "token.analytics":
      self = .tab(.token)
    case "ai.connection":
      self = .ai(.connection)
    case "ai.credentials":
      self = .ai(.credentials)
    case "ai.writingStyle":
      self = .ai(.writingStyle)
    case "siteAI":
      self = .tab(.ai)
    case "data.drafts":
      self = .data(.drafts)
    case "data.backup":
      self = .data(.backup)
    case "data.migration":
      self = .data(.migration)
    case "appearance.defaults":
      self = .articleDefaults
    case "rss.network":
      self = .rssNetwork
    case "storage", "data":
      self = .tab(.dataManagement)
    default:
      guard let tab = SettingsTab.allCases.first(where: { $0.id == requestedID }) else {
        return nil
      }
      self = .tab(tab)
    }
  }
}

enum SettingsNavigation {
  static let requestedTabStorageKey = "settingsRequestedTabID"
  static let lastViewedTabStorageKey = "settingsLastViewedTabID"
  static let tabRecoveryURL = WorkbenchPreferenceRecovery.location(
    home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
    bundleID: Bundle.main.bundleIdentifier, name: "unsaved-settings-tab")

  static func restoredRoute(defaults: UserDefaults, recoveryURL: URL) -> SettingsRoute {
    let tabID =
      defaults.string(forKey: lastViewedTabStorageKey)
      ?? WorkbenchPreferenceRecovery.read(recoveryURL)
    return WorkspaceModuleVisibility.load(defaults: defaults).resolvedSettingsRoute(
      SettingsRoute.restored(lastViewedID: tabID))
  }

  static func initialTab(lastViewedTabID: String?) -> SettingsTab {
    SettingsTab.tab(forRequestedID: lastViewedTabID ?? "") ?? .token
  }

  static func open(tab: SettingsTab? = nil, openSettings: () -> Void) {
    open(destination: tab.map(SettingsDestination.tab), openSettings: openSettings)
  }

  static func open(
    destination: SettingsDestination?,
    defaults: UserDefaults = .standard,
    openSettings: () -> Void
  ) {
    request(destination: destination, defaults: defaults)
    openSettings()
  }

  @MainActor
  static func present(
    destination: SettingsDestination?,
    workspaceAction: SettingsWorkspaceCommandAction?,
    openSettings: () -> Void
  ) {
    if let workspaceAction {
      workspaceAction.open(destination)
    } else {
      open(destination: destination, openSettings: openSettings)
    }
  }

  static func request(destination: SettingsDestination?, defaults: UserDefaults = .standard) {
    defaults.set(destination?.id ?? "", forKey: requestedTabStorageKey)
  }
}
