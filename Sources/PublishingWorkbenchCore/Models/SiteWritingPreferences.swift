import Foundation
import Observation

/// Named views and prompts are shared with the paired writing surface.
/// These values contain no provider, endpoint, credentials or chat history.
public struct WritingSavedFilter: Codable, Equatable, Identifiable, Sendable {
  public var id: String { name }
  public let name: String
  public let query: String
  public let scope: String
  public let sort: String
  public let group: String

  public init(name: String, query: String, scope: String, sort: String, group: String) {
    self.name = name
    self.query = query
    self.scope = scope
    self.sort = sort
    self.group = group
  }

  var isValid: Bool {
    SiteWritingPreferences.validName(name) && query.utf16.count <= 2_048
      && [
        "all", "siteDraft", "article", "ready", "published", "pushed", "pendingChanges",
        "attention", "checkFailed", "localOnly", "private", "unsaved", "pinned",
      ].contains(scope)
      && ["updatedDesc", "updatedAsc", "dateDesc", "dateAsc", "titleAsc", "titleDesc"].contains(
        sort)
      && ["none", "folder", "date"].contains(group)
  }
}

public struct WritingAssistantPreset: Codable, Equatable, Identifiable, Sendable {
  public var id: String { name }
  public let name: String
  public let instruction: String
  public let example: String

  public init(name: String, instruction: String, example: String) {
    self.name = name
    self.instruction = instruction
    self.example = example
  }

  var isValid: Bool {
    SiteWritingPreferences.validName(name)
      && !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && instruction.utf16.count <= 4_000 && example.utf16.count <= 2_800
  }
}

public struct SiteWritingPreferences: Codable, Equatable, Sendable {
  public internal(set) var revision = "0"
  public var weekly = 0
  public var filters: [WritingSavedFilter] = []
  public var commands: [String] = []
  public var presets: [WritingAssistantPreset] = []

  public init() {}

  static func validName(_ name: String) -> Bool {
    !name.isEmpty && name.utf16.count <= 40
      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
      && name.rangeOfCharacter(from: .controlCharacters) == nil
  }

  public var isValid: Bool {
    (0...1_000_000).contains(weekly)
      && filters.count <= 16 && Set(filters.map(\.name)).count == filters.count
      && filters.allSatisfy(\.isValid)
      && presets.count <= 16 && Set(presets.map(\.name)).count == presets.count
      && presets.allSatisfy(\.isValid)
      && commands.count <= 24 && Set(commands).count == commands.count
      && commands.allSatisfy { id in
        !id.isEmpty && id.utf8.count <= 100
          && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
              || [45, 46, 58, 95].contains($0)
          }
      }
  }

  public mutating func toggleCommand(_ id: String) {
    if commands.contains(id) {
      commands.removeAll { $0 == id }
    } else {
      commands.insert(id, at: 0)
    }
  }
}

@MainActor
@Observable
public final class WritingPreferencesStore {
  private(set) var values: [UUID: SiteWritingPreferences]

  init(_ values: [UUID: SiteWritingPreferences]) {
    self.values = values
  }

  public subscript(siteID: UUID) -> SiteWritingPreferences {
    if let stored = values[siteID] { return stored }
    var initial = SiteWritingPreferences()
    // Older Mac versions used one goal across all calendars. It remains the
    // default until a site saves its own preferences, including an explicit zero.
    initial.weekly = min(
      1_000_000, max(0, UserDefaults.standard.integer(forKey: "writing.weekGoal")))
    return initial
  }

  func replace(_ value: SiteWritingPreferences?, for siteID: UUID) {
    values[siteID] = value
  }
}
