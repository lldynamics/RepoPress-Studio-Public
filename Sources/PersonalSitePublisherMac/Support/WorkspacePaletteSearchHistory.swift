import CryptoKit
import Foundation
import PublishingDomainContracts
import PublishingWorkbenchCore

/// Search history belongs to this Mac, unlike explicitly saved site filters.
/// Store the submitted text and scopes only, never result titles or snippets.
struct WorkspacePaletteSearchHistory {
  struct Entry: Codable, Equatable, Identifiable {
    let query: String
    let scope: WorkspaceUnifiedSearchScope
    let articleScope: DraftFullTextSearchScope

    var id: String { query }
    var scopeTitle: String {
      scope == .articles ? articleScope.localizedDisplayName : scope.title
    }
  }

  private static let limit = 8
  private var sites: [String: [Entry]]
  private let siteKey: String

  static func storageKey(workspacePath: String) -> String {
    let digest = SHA256.hash(data: Data(workspacePath.utf8))
      .map { String(format: "%02x", $0) }.joined()
    return "workspaceCommandPaletteRecentSearches.v1." + digest
  }

  init(data: Data, siteID: UUID) {
    siteKey = siteID.uuidString
    sites = WorkbenchPreferenceJSON.decode([String: [Entry]].self, from: data) ?? [:]
  }

  var entries: [Entry] { sites[siteKey] ?? [] }

  mutating func record(
    _ query: String, scope: WorkspaceUnifiedSearchScope, articleScope: DraftFullTextSearchScope
  ) {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 256, !text.contains(where: \.isNewline),
      !DraftFullTextSearchQuery(text).visibilities.contains(.private)
    else { return }
    let entry = Entry(query: text, scope: scope, articleScope: articleScope)
    let prior = entries.filter { $0.query != text }
    sites[siteKey] = [entry] + Array(prior.prefix(Self.limit - 1))
  }

  mutating func remove(_ entry: Entry?) {
    let remaining = entry.map { item in entries.filter { $0 != item } } ?? []
    sites[siteKey] = remaining.isEmpty ? nil : remaining
  }

  var encoded: Data? {
    if sites.isEmpty { return Data() }
    return WorkbenchPreferenceJSON.encode(sites)
  }
}

/// Settings and AI prompts share the comma-separated local recents format.
enum WorkspacePaletteRecentIDs {
  static func list(_ stored: String) -> [String] {
    var seen = Set<Substring>()
    return stored.split(separator: ",").filter { seen.insert($0).inserted }.map(String.init)
  }

  static func recording(_ id: String, in stored: String) -> String {
    ([id] + list(stored).filter { $0 != id }).prefix(12).joined(separator: ",")
  }
}
