import Foundation

public enum WorkspaceSection: String, CaseIterable, Codable, Identifiable, Sendable {
  case writing
  case library
  case rss
  case sync
  case images
  case contentHealth

  /// Retired wizard routes in saved automation data open the existing site workspace.
  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let value = try container.decode(String.self)
    if value == "siteStarter" {
      self = .sync
    } else if let section = Self(rawValue: value) {
      self = section
    } else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Unknown workspace section: \(value)")
    }
  }

  public var id: String { rawValue }

  public var localizationKey: String {
    "workspace.\(rawValue)"
  }

  public var displayNameLocalizationKey: String {
    localizationKey
  }

  public var detailLocalizationKey: String {
    "\(localizationKey).detail"
  }

  public var systemImage: String {
    switch self {
    case .writing:
      return "square.and.pencil"
    case .library:
      return "books.vertical"
    case .rss:
      return "dot.radiowaves.left.and.right"
    case .sync:
      return "globe"
    case .contentHealth:
      return "checklist"
    case .images:
      return "photo.on.rectangle"
    }
  }

  public var keyboardShortcutKey: Character {
    switch self {
    case .writing:
      return "1"
    case .library:
      return "2"
    case .rss:
      return "3"
    case .sync:
      return "4"
    case .images:
      return "6"
    case .contentHealth:
      return "5"
    }
  }

  public var keyboardShortcutLabel: String {
    "⌘\(keyboardShortcutKey)"
  }
}

/// The three durable, user-facing groups in the workspace navigator. The
/// atomic `WorkspaceSection` remains the selected/persisted route; areas only
/// describe how those routes are presented and grouped in navigation.
public enum WorkspaceArea: String, CaseIterable, Identifiable, Sendable {
  case writing
  case resources
  case site

  public var id: String { rawValue }

  public var localizationKey: String {
    "workspace.area.\(rawValue)"
  }

  public var systemImage: String {
    switch self {
    case .writing:
      return "square.and.pencil"
    case .resources:
      return "books.vertical"
    case .site:
      return "globe"
    }
  }

  public var sections: [WorkspaceSection] {
    switch self {
    case .writing:
      return [.writing]
    case .resources:
      return [.library, .rss]
    case .site:
      return [.sync, .contentHealth, .images]
    }
  }

  public var defaultSection: WorkspaceSection {
    switch self {
    case .writing:
      return .writing
    case .resources:
      return .library
    case .site:
      return .sync
    }
  }

  public static func area(for section: WorkspaceSection) -> Self {
    allCases.first(where: { $0.sections.contains(section) }) ?? .writing
  }
}

public enum WorkspaceCenterSurface: String, CaseIterable, Sendable {
  case editor
  case knowledgeLibrary
  case rssReader
  case repository
  case images
  case contentHealth
}

public enum WorkspaceInspectorRoute: String, CaseIterable, Sendable {
  case articleMetadata
  case articleChecks
  case articleImages
  case knowledgeLibrary
  case rssLibrary
  case repository
  case aiAssistant
  case unavailable
}

/// Keeps Inspector routing testable outside SwiftUI. Parent-workspace subpages
/// can suppress the Inspector without introducing placeholder workspace cases.
public enum WorkspaceInspectorPresentation {
  /// Resolves the visible Inspector state without changing the user's stored
  /// preference while SwiftUI is measuring or rearranging the workspace.
  public static func isPresented(
    requested: Bool,
    supportsInspector: Bool,
    isFocusMode: Bool,
    allowsInspector: Bool = true
  ) -> Bool {
    requested && supportsInspector && !isFocusMode && allowsInspector
  }

  public static func route(
    for section: WorkspaceSection,
    isAIAssistantPresented: Bool = false,
    isRepositoryHistoryPresented: Bool = false,
    isMaintenancePresented: Bool = false
  ) -> WorkspaceInspectorRoute {
    if isAIAssistantPresented && section == .writing {
      return .aiAssistant
    }

    switch section {
    case .writing:
      return .articleMetadata
    case .library:
      return .knowledgeLibrary
    case .rss:
      return .rssLibrary
    case .contentHealth:
      return isMaintenancePresented ? .unavailable : .articleChecks
    case .images:
      return .articleImages
    case .sync:
      return isRepositoryHistoryPresented ? .unavailable : .repository
    }
  }

  public static func supportsInspector(
    for section: WorkspaceSection,
    isAIAssistantPresented: Bool = false,
    isRepositoryHistoryPresented: Bool = false,
    isMaintenancePresented: Bool = false
  ) -> Bool {
    route(
      for: section,
      isAIAssistantPresented: isAIAssistantPresented,
      isRepositoryHistoryPresented: isRepositoryHistoryPresented,
      isMaintenancePresented: isMaintenancePresented
    ) != .unavailable
  }
}

extension WorkspaceSection {
  public var centerSurface: WorkspaceCenterSurface {
    switch self {
    case .writing: .editor
    case .library: .knowledgeLibrary
    case .rss: .rssReader
    case .sync: .repository
    case .images: .images
    case .contentHealth: .contentHealth
    }
  }

  public var requiresEditableDraftForCenterSurface: Bool {
    self == .writing
  }
}

public struct WorkspaceNavigationItem: Identifiable, Hashable, Sendable {
  public var id: WorkspaceSection { section }
  public let section: WorkspaceSection
  public let displayNameLocalizationKey: String
  public let detailLocalizationKey: String
  public let systemImage: String
  public let keyboardShortcutKey: Character

  public var keyboardShortcutLabel: String {
    "⌘\(keyboardShortcutKey)"
  }

  public init(section: WorkspaceSection) {
    self.section = section
    self.displayNameLocalizationKey = section.displayNameLocalizationKey
    self.detailLocalizationKey = section.detailLocalizationKey
    self.systemImage = section.systemImage
    self.keyboardShortcutKey = section.keyboardShortcutKey
  }
}

public enum WorkspaceVisibilityPolicy {
  /// Primary navigation is an explicit allowlist. New enum cases must never
  /// become user-facing merely because they were added to `WorkspaceSection`.
  public static let commandMenuPrimarySections: [WorkspaceSection] = [
    .writing,
    .library,
    .rss,
    .sync,
    .contentHealth,
    .images,
  ]

  public static let commandPaletteSections = commandMenuPrimarySections
}

public enum WorkspaceNavigationPresentation {
  public static let defaultSection: WorkspaceSection = .writing
  public static let primaryAreas = WorkspaceArea.allCases
  public static let commandMenuItems = WorkspaceVisibilityPolicy.commandMenuPrimarySections.map(
    WorkspaceNavigationItem.init(section:)
  )
  public static let commandPaletteSections = WorkspaceVisibilityPolicy.commandPaletteSections
}

public struct EditorFocusRequest: Identifiable, Equatable, Sendable {
  public var id: UUID
  public var draftID: UUID
  public var field: String?
  public var query: String?
  public var selectedRange: NSRange?

  public init(
    id: UUID = UUID(),
    draftID: UUID,
    field: String?,
    query: String? = nil,
    selectedRange: NSRange? = nil
  ) {
    self.id = id
    self.draftID = draftID
    self.field = field
    self.query = query
    self.selectedRange = selectedRange
  }
}

public struct ImageInspectorFocusRequest: Identifiable, Equatable, Sendable {
  public var id: UUID
  public var draftID: UUID
  public var attachmentID: UUID

  public init(id: UUID = UUID(), draftID: UUID, attachmentID: UUID) {
    self.id = id
    self.draftID = draftID
    self.attachmentID = attachmentID
  }
}
