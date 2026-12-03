import Foundation
import PublishingCoreSupport

public enum RSSHighlightColor: String, Codable, CaseIterable, Identifiable, Sendable {
  case amber
  case emerald
  case sapphire
  case coral
  case violet

  public var id: String { rawValue }

  public var displayTitle: String {
    displayTitle(locale: .autoupdatingCurrent)
  }

  public func displayTitle(locale: Locale) -> String {
    switch self {
    case .amber:
      CoreL10n.text("琥珀黄 · 核心观点", locale: locale)
    case .emerald:
      CoreL10n.text("翡翠绿 · 论据数据", locale: locale)
    case .sapphire:
      CoreL10n.text("晴空蓝 · 延伸思考", locale: locale)
    case .coral:
      CoreL10n.text("珊瑚粉 · 存疑反驳", locale: locale)
    case .violet:
      CoreL10n.text("鸢尾紫 · 金句摘录", locale: locale)
    }
  }

  public var shortSemanticLabel: String {
    shortSemanticLabel(locale: .autoupdatingCurrent)
  }

  public func shortSemanticLabel(locale: Locale) -> String {
    switch self {
    case .amber:
      CoreL10n.text("核心观点", locale: locale)
    case .emerald:
      CoreL10n.text("论据数据", locale: locale)
    case .sapphire:
      CoreL10n.text("延伸思考", locale: locale)
    case .coral:
      CoreL10n.text("存疑反驳", locale: locale)
    case .violet:
      CoreL10n.text("金句摘录", locale: locale)
    }
  }

  public static func normalized(rawValue: String?) -> RSSHighlightColor {
    guard
      let cleaned = rawValue?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased(),
      !cleaned.isEmpty
    else {
      return .amber
    }
    if let exact = RSSHighlightColor(rawValue: cleaned) {
      return exact
    }
    switch cleaned {
    case "yellow", "gold":
      return .amber
    case "green":
      return .emerald
    case "blue":
      return .sapphire
    case "pink", "red", "rose":
      return .coral
    case "purple":
      return .violet
    default:
      return .amber
    }
  }
}

public struct RSSArticleHighlight: Codable, Hashable, Identifiable, Sendable {
  public var id: UUID
  public var articleID: String
  public var text: String
  public var note: String
  public var tags: [String]
  public var color: RSSHighlightColor
  public var sourceOffset: Int?
  public var sourceVersion: String?
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(),
    articleID: String,
    text: String,
    note: String = "",
    tags: [String] = [],
    color: RSSHighlightColor = .amber,
    sourceOffset: Int? = nil, sourceVersion: String? = nil,
    createdAt: Date = Date(),
    updatedAt: Date = Date()
  ) {
    self.id = id
    self.articleID = articleID
    self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20_000))
    self.note = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20_000))
    self.tags = RSSArticle.normalizedTags(tags)
    self.color = color
    self.sourceOffset = sourceOffset
    self.sourceVersion = sourceVersion
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case articleID
    case text
    case note
    case tags
    case color
    case sourceOffset, sourceVersion
    case createdAt
    case updatedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let rawColor = try container.decodeIfPresent(String.self, forKey: .color)
    self.init(
      id: try container.decode(UUID.self, forKey: .id),
      articleID: try container.decode(String.self, forKey: .articleID),
      text: try container.decode(String.self, forKey: .text),
      note: try container.decodeIfPresent(String.self, forKey: .note) ?? "",
      tags: try container.decodeIfPresent([String].self, forKey: .tags) ?? [],
      color: RSSHighlightColor.normalized(rawValue: rawColor),
      sourceOffset: try container.decodeIfPresent(Int.self, forKey: .sourceOffset),
      sourceVersion: try container.decodeIfPresent(String.self, forKey: .sourceVersion),
      createdAt: try container.decode(Date.self, forKey: .createdAt),
      updatedAt: try container.decode(Date.self, forKey: .updatedAt)
    )
  }
}
