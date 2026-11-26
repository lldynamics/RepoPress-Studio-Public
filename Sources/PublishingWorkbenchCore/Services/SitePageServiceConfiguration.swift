import Foundation
import PublishingDomainContracts

/// Site-layout parameters that allow `JinfangSitePageService` to discover, read,
/// edit, and create standalone pages across any supported SSG while preserving
/// strict Jinfang defaults.
public struct SitePageServiceConfiguration: Equatable, Hashable, Sendable {
  public var siteKind: SiteKind
  public var contentRoot: String
  public var frontMatterStyle: FrontMatterStyle
  public var sectionNames: Set<String>
  public var enforcesJinfangReservedRoutes: Bool

  public init(
    siteKind: SiteKind = .jinfang,
    contentRoot: String = "content",
    frontMatterStyle: FrontMatterStyle = .toml,
    sectionNames: Set<String> = ["posts", "notes", "projects", "gallery"],
    enforcesJinfangReservedRoutes: Bool = true
  ) {
    self.siteKind = siteKind
    let normalized = contentRoot.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    self.contentRoot = normalized.isEmpty ? "content" : normalized
    self.frontMatterStyle = frontMatterStyle
    self.sectionNames = sectionNames
    self.enforcesJinfangReservedRoutes = enforcesJinfangReservedRoutes
  }

  public static let jinfangDefault = SitePageServiceConfiguration()

  public init(profile: SiteProfile) {
    let isJinfang = profile.siteKind == .jinfang
    let rawRoot = profile.contentRoot.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    let resolvedRoot = rawRoot.isEmpty ? "content" : rawRoot
    let defaultSections: Set<String> =
      isJinfang
      ? ["posts", "notes", "projects", "gallery"]
      : ["posts", "blog", "notes", "projects", "gallery", "docs", "pages", "articles"]
    self.init(
      siteKind: profile.siteKind,
      contentRoot: resolvedRoot,
      frontMatterStyle: isJinfang ? .toml : profile.frontMatterStyle,
      sectionNames: defaultSections,
      enforcesJinfangReservedRoutes: isJinfang
    )
  }

  /// Renders initial front matter for a newly created standalone draft page.
  public func initialDraftFrontMatter(title: String) -> String {
    switch frontMatterStyle {
    case .toml:
      return "+++\ntitle = \"" + Self.escapedQuotedString(title) + "\"\ndraft = true\n+++\n\n"
    case .yaml:
      return "---\ntitle: \"" + Self.escapedQuotedString(title) + "\"\ndraft: true\n---\n\n"
    }
  }

  /// Parses YAML `---` front matter metadata (title, draft, private/visibility)
  /// without mutating or re-serializing the source file.
  static func parseYAMLMetadata(from text: String) -> (
    title: String, isDraft: Bool, isPrivate: Bool
  )? {
    var source = text
    if source.first == "\u{FEFF}" { source.removeFirst() }
    let lines = source.trimmingCharacters(in: .whitespacesAndNewlines)
      .components(separatedBy: .newlines)
    guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }

    var title = ""
    var isDraft = false
    var isPrivate = false
    var index = 1

    while index < lines.count {
      let rawLine = lines[index]
      index += 1
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      if trimmed == "---" || trimmed == "..." { break }
      if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
      // Only inspect top-level scalar keys to avoid misreading nested lists.
      if rawLine.first == " " || rawLine.first == "\t" { continue }
      guard let colon = trimmed.firstIndex(of: ":") else { continue }
      let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
      var value = String(trimmed[trimmed.index(after: colon)...])
        .trimmingCharacters(in: .whitespaces)
      if let commentIdx = Self.unquotedYAMLCommentIndex(in: value) {
        value = String(value[..<commentIdx]).trimmingCharacters(in: .whitespaces)
      }
      let unquoted = Self.unquoteYAMLScalar(value)

      switch key {
      case "title":
        title = unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
      case "draft":
        isDraft = unquoted.lowercased() == "true"
      case "private":
        if unquoted.lowercased() == "true" { isPrivate = true }
      case "visibility":
        let lowered = unquoted.lowercased()
        if lowered == "private" || lowered == "unlisted" { isPrivate = true }
      default:
        break
      }
    }
    return (title: title, isDraft: isDraft, isPrivate: isPrivate)
  }

  private static func unquotedYAMLCommentIndex(in value: String) -> String.Index? {
    var quote: Character?
    var escaped = false
    for idx in value.indices {
      let ch = value[idx]
      if escaped {
        escaped = false
        continue
      }
      if quote == "\"", ch == "\\" {
        escaped = true
        continue
      }
      if let current = quote {
        if ch == current { quote = nil }
      } else if ch == "\"" || ch == "'" {
        quote = ch
      } else if ch == "#", idx == value.startIndex || value[value.index(before: idx)] == " " {
        return idx
      }
    }
    return nil
  }

  private static func unquoteYAMLScalar(_ value: String) -> String {
    if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
      return String(value.dropFirst().dropLast())
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\\\", with: "\\")
    }
    if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
      return String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
    }
    return value
  }

  private static func escapedQuotedString(_ value: String) -> String {
    value.unicodeScalars.map { scalar in
      switch scalar.value {
      case 34: return "\\\""
      case 92: return "\\\\"
      case 0...31, 127: return String(format: "\\u%04X", scalar.value)
      default: return String(scalar)
      }
    }.joined()
  }
}
