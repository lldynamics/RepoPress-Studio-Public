import Foundation
import RepoPressCore

/// Validates portable flat literal custom Front Matter fields carried across iOS and macOS.
public enum RPWorkspaceExchangePresetValidator {
  /// Normalized keys (`lowercased` without `_` or `-`) reserved by site/article metadata.
  public static let managedKeys: Set<String> = [
    "title", "date", "published", "publishdate", "created", "updated", "lastmod", "slug",
    "description", "summary", "excerpt", "socialdescription", "draft", "publish", "status",
    "visibility", "private", "permalink", "translationkey", "authors", "author", "aliases",
    "alias", "tags", "tag", "categories", "category", "taxonomies", "extra", "cover", "image",
    "socialimage", "ogpreviewimg", "coverimage", "pubdate", "publishedat", "publishedon",
    "publishat", "publisheddate", "publicationdate", "datepublished", "createdat", "updatedat",
    "isdraft", "draftflag", "ispublished", "isprivate", "ispublic", "publishstatus",
    "publicationstatus", "hidden", "unlisted", "scheduled",
  ]

  /// Ensures every key/value pair is a flat ASCII key with a portable literal value.
  public static func validatePreset(_ fields: [String: String]?) throws {
    guard let fields else { return }
    var seen = Set<String>()
    for (key, value) in fields {
      let normalized = normalizedKey(key)
      guard !key.isEmpty,
        !managedKeys.contains(normalized),
        seen.insert(normalized).inserted,
        isValidKey(key),
        !value.contains(where: \.isNewline),
        portableValue(value) != nil
      else {
        throw RPWorkspaceExchangeCodecError.unsafeFrontMatter
      }
    }
  }

  /// Canonicalizes a literal value valid in both YAML and TOML, or returns `nil` when unsafe.
  /// Arrays intentionally require JSON syntax so nested YAML, anchors, and implicit coercions cannot leak through.
  public static func portableValue(_ raw: String) -> String? {
    guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    if let text = decodedJSONString(raw) {
      return ImportedFrontMatter.quoted(text)
    }
    if raw == "true" || raw == "false" { return raw }
    if isFiniteJSONNumberLiteral(raw) { return raw }
    if raw.hasPrefix("["), raw.hasSuffix("]"), isJSONArray(raw) {
      return normalizedFlatArray(raw)
    }
    if raw.hasPrefix("'"), raw.hasSuffix("'"), raw.count >= 2 {
      let inner = String(raw.dropFirst().dropLast())
      guard !inner.replacingOccurrences(of: "''", with: "").contains("'") else { return nil }
      return ImportedFrontMatter.quoted(inner.replacingOccurrences(of: "''", with: "'"))
    }
    return isSafePlainScalar(raw) ? ImportedFrontMatter.quoted(raw) : nil
  }

  private static func decodedJSONString(_ raw: String) -> String? {
    do {
      return try JSONDecoder().decode(String.self, from: Data(raw.utf8))
    } catch {
      return nil
    }
  }

  private static func isJSONArray(_ raw: String) -> Bool {
    do {
      return try JSONSerialization.jsonObject(with: Data(raw.utf8)) is [Any]
    } catch {
      return false
    }
  }

  /// Normalizes a preset field key for duplicate and managed-field checks.
  public static func normalizedKey(_ key: String) -> String {
    key.lowercased().filter { $0 != "_" && $0 != "-" }
  }

  /// Checks whether a preset key uses only safe ASCII identifier characters.
  public static func isValidKey(_ key: String) -> Bool {
    !key.isEmpty
      && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
  }

  private static func isFiniteJSONNumberLiteral(_ raw: String) -> Bool {
    guard raw.range(
      of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#,
      options: .regularExpression
    ) != nil,
      let number = Double(raw),
      number.isFinite
    else { return false }
    return raw.contains(".") || raw.lowercased().contains("e") || Int64(raw) != nil
  }

  private static func normalizedFlatArray(_ raw: String) -> String? {
    let inner = String(raw.dropFirst().dropLast())
    if inner.trimmingCharacters(in: .whitespaces).isEmpty { return "[]" }
    var pieces: [String] = []
    var current = ""
    var quoted = false
    var escaped = false
    for character in inner {
      if escaped {
        current.append(character)
        escaped = false
        continue
      }
      if character == "\\", quoted {
        current.append(character)
        escaped = true
        continue
      }
      if character == "\"" { quoted.toggle() }
      if character == ",", !quoted {
        pieces.append(current)
        current = ""
      } else {
        current.append(character)
      }
    }
    pieces.append(current)
    var values: [String] = []
    for piece in pieces {
      let item = piece.trimmingCharacters(in: .whitespaces)
      guard !item.hasPrefix("["), let value = portableValue(item) else { return nil }
      values.append(value)
    }
    return "[" + values.joined(separator: ", ") + "]"
  }

  private static func isSafePlainScalar(_ raw: String) -> Bool {
    let disallowedPrefixes = [
      "\"", "'", "[", "{", "|", ">", "&", "*", "!", "%", "@", "`", "#", "-", "?",
    ]
    let implicitLiterals = [
      "null", "~", "yes", "no", "on", "off", ".nan", ".inf", "-.inf",
    ]
    return !disallowedPrefixes.contains(where: raw.hasPrefix)
      && !raw.contains(": ")
      && !raw.contains(" #")
      && !implicitLiterals.contains(raw.lowercased())
      && raw.first?.isNumber != true
  }
}
