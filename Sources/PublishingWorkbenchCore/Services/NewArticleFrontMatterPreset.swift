import Foundation
import PublishingCoreSupport
import RepoPressCore

/// A deliberately small, portable YAML subset. Never feed unvalidated settings
/// text into the source-preserving envelope or reinterpret it as article body.
public enum NewArticleFrontMatterPreset {
  public static let preferenceKey = "customFrontMatterPreset"
  public static let recommended = "featured_image: \"\"\ntoc: true\nmath: true"

  public enum Issue: Error, Equatable, Sendable {
    case unsupportedLine(Int)
    case duplicateKey(String)
    case managedField(String)
    case existingDocument
    case unsafeEnvelope

    public var message: String {
      switch self {
      case .unsupportedLine(let line):
        CoreL10n.format("第 %lld 行无法安全应用；请使用受支持的平面字段和值。", Int64(line))
      case .duplicateKey(let key):
        CoreL10n.format("字段 %@ 重复，请保留一个定义。", key)
      case .managedField(let key):
        CoreL10n.format("字段 %@ 由文章或站点设置管理，请从自定义预设中移除。", key)
      case .existingDocument:
        CoreL10n.text("模板正文已包含 Front Matter，已保留模板原文并跳过预设。")
      case .unsafeEnvelope:
        CoreL10n.text("无法安全合并此预设，已保留原有文章内容。")
      }
    }
  }

  public static func validationIssue(_ source: String) -> Issue? {
    do {
      _ = try fields(source)
      return nil
    } catch let issue as Issue { return issue } catch { return .unsafeEnvelope }
  }

  public static func applying(
    _ source: String, to draft: ArticleDraft, profile: SiteProfile
  ) -> (draft: ArticleDraft, issue: Issue?) {
    do {
      let fields = try fields(source)
      guard !fields.isEmpty else { return (draft, nil) }
      guard ImportedFrontMatter.split(draft.bodyMarkdown).frontMatter == nil else {
        return (draft, .existingDocument)
      }
      guard let original = draft.importedFrontMatter else {
        var updated = draft
        var merged = draft.customFrontMatterPresetFields ?? [:]
        for (key, value) in fields where merged[key] == nil { merged[key] = value }
        // Check the complete result before committing any field. These remain
        // portable article data, never a pinned imported source envelope.
        _ = try validatedFields(merged)
        updated.customFrontMatterPresetFields = merged
        return (updated, nil)
      }
      // Even custom fields already supplied by a template are authoritative.
      let additions = fields.filter { original.value(for: $0.key) == nil }
      guard !additions.isEmpty else { return (draft, nil) }
      let merged = ImportedFrontMatter(
        rawBlock: try original.replacing(additions), syntax: original.syntax)
      _ = try merged.replacing([:])
      var updated = draft
      updated.importedFrontMatter = ArticleFrontMatterPreservation.capturing(
        merged, draft: draft, profile: profile)
      updated.customFrontMatterPresetFields = nil
      guard FrontMatterRenderer().preservationIssue(draft: updated, profile: profile) == nil else {
        return (draft, .unsafeEnvelope)
      }
      return (updated, nil)
    } catch let issue as Issue { return (draft, issue) } catch { return (draft, .unsafeEnvelope) }
  }

  static func addingCustomFields(
    from draft: ArticleDraft, to block: String, profile: SiteProfile
  ) throws -> String {
    guard draft.importedFrontMatter == nil,
      let fields = draft.customFrontMatterPresetFields, !fields.isEmpty
    else { return block }
    let validated = try validatedFields(fields)
    let source = ImportedFrontMatter(
      rawBlock: block, syntax: profile.frontMatterStyle == .yaml ? .yaml : .toml)
    return try source.replacing(validated.filter { source.value(for: $0.key) == nil })
  }

  private static func validatedFields(_ values: [String: String]) throws -> [String: String] {
    try fields(
      values.sorted { $0.key < $1.key }.map { $0.key + ": " + $0.value }.joined(separator: "\n"))
  }

  private static let managedKeys: Set<String> = [
    "title", "date", "published", "publishdate", "created", "updated", "lastmod", "slug",
    "description", "summary", "excerpt", "socialdescription", "draft", "publish", "status",
    "visibility", "private", "permalink", "translationkey", "authors", "author", "aliases",
    "alias", "tags", "tag", "categories", "category", "taxonomies", "extra", "cover", "image",
    "socialimage", "ogpreviewimg", "coverimage", "pubdate", "publishedat", "publishedon",
    "publishat", "publisheddate", "publicationdate", "datepublished", "createdat", "updatedat",
    "isdraft", "draftflag", "ispublished", "isprivate", "ispublic", "publishstatus",
    "publicationstatus", "hidden", "unlisted", "scheduled",
  ]

  private static func fields(_ source: String) throws -> [String: String] {
    var result: [String: String] = [:]
    var seen = Set<String>()
    let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    for (offset, rawLine) in lines.enumerated() {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix("#") { continue }
      let issue = Issue.unsupportedLine(offset + 1)
      guard rawLine.first?.isWhitespace != true, let colon = line.firstIndex(of: ":") else {
        throw issue
      }
      let key = String(line[..<colon])
      guard !key.isEmpty,
        key.allSatisfy({
          $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
        })
      else { throw issue }
      let normalized = key.lowercased().filter { $0 != "_" && $0 != "-" }
      guard !managedKeys.contains(normalized) else { throw Issue.managedField(key) }
      guard seen.insert(normalized).inserted else { throw Issue.duplicateKey(key) }
      let raw = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
      guard let value = portableValue(raw) else { throw issue }
      result[key] = value
    }
    return result
  }

  /// Canonical literals valid in both YAML and TOML; arrays intentionally use
  /// JSON syntax so nested YAML, anchors and implicit date/null coercions cannot leak through.
  private static func portableValue(_ raw: String) -> String? {
    guard !raw.isEmpty else { return nil }
    if let text = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) {
      return ImportedFrontMatter.quoted(text)
    }
    if raw == "true" || raw == "false" { return raw }
    if raw.range(
      of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#,
      options: .regularExpression) != nil,
      let number = Double(raw), number.isFinite,
      raw.contains(".") || raw.lowercased().contains("e") || Int64(raw) != nil
    {
      return raw
    }
    if raw.hasPrefix("["), raw.hasSuffix("]"),
      (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) is [Any]
    {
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
    if raw.hasPrefix("'") && raw.hasSuffix("'") && raw.count >= 2 {
      let inner = String(raw.dropFirst().dropLast())
      guard !inner.replacingOccurrences(of: "''", with: "").contains("'") else { return nil }
      return ImportedFrontMatter.quoted(inner.replacingOccurrences(of: "''", with: "'"))
    }
    // Plain text is always quoted rather than allowing YAML-specific implicit types.
    guard
      !["\"", "'", "[", "{", "|", ">", "&", "*", "!", "%", "@", "`", "#", "-", "?"].contains(
        where: raw.hasPrefix),
      !raw.contains(": "), !raw.contains(" #"),
      !["null", "~", "yes", "no", "on", "off", ".nan", ".inf", "-.inf"].contains(raw.lowercased()),
      raw.first?.isNumber != true
    else { return nil }
    return ImportedFrontMatter.quoted(raw)
  }

}
