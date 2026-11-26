import CryptoKit
import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore

public enum RSSDigestGroupingMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
  case byFeed
  case byTag
  case flat

  public var id: String { rawValue }
}

public struct RSSDigestSourceItem: Identifiable, Hashable, Sendable {
  public var id: String { article.id }
  public let article: RSSArticle
  public let feedTitle: String
  public let excerpt: String
  public let highlights: [RSSArticleHighlight]
  public let aiSummary: RSSArticleAISummary?

  public init(
    article: RSSArticle,
    feedTitle: String,
    excerpt: String,
    highlights: [RSSArticleHighlight] = [],
    aiSummary: RSSArticleAISummary? = nil
  ) {
    self.article = article
    self.feedTitle = feedTitle
    self.excerpt = excerpt
    self.highlights = highlights
    self.aiSummary = aiSummary
  }
}

public struct RSSDigestGenerationRequest: Hashable, Sendable {
  public let title: String
  public let introduction: String
  public let groupingMode: RSSDigestGroupingMode
  public let items: [RSSDigestSourceItem]
  public let useAISynthesis: Bool
  public let targetProfile: SiteProfile?
  public let saveAsGeneralDraft: Bool

  public init(
    title: String,
    introduction: String = "",
    groupingMode: RSSDigestGroupingMode = .byFeed,
    items: [RSSDigestSourceItem],
    useAISynthesis: Bool = false,
    targetProfile: SiteProfile? = nil,
    saveAsGeneralDraft: Bool = false
  ) {
    self.title = title
    self.introduction = introduction
    self.groupingMode = groupingMode
    self.items = items
    self.useAISynthesis = useAISynthesis
    self.targetProfile = targetProfile
    self.saveAsGeneralDraft = saveAsGeneralDraft
  }
}

public struct RSSDigestGeneratedDraft: Equatable, Sendable {
  public let title: String
  public let summary: String
  public let tags: [String]
  public let categories: [String]
  public let bodyMarkdown: String
  public let usedAISynthesis: Bool
  public let providerName: String?
  public let model: String?

  public init(
    title: String,
    summary: String,
    tags: [String],
    categories: [String],
    bodyMarkdown: String,
    usedAISynthesis: Bool,
    providerName: String? = nil,
    model: String? = nil
  ) {
    self.title = title
    self.summary = summary
    self.tags = tags
    self.categories = categories
    self.bodyMarkdown = bodyMarkdown
    self.usedAISynthesis = usedAISynthesis
    self.providerName = providerName
    self.model = model
  }
}

public enum RSSDigestSynthesisError: LocalizedError, Equatable, Sendable {
  case emptySelection
  case invalidResponse

  public var errorDescription: String? {
    switch self {
    case .emptySelection:
      return CoreL10n.text("请至少选择一篇 RSS 文章再生成摘要草稿。")
    case .invalidResponse:
      return CoreL10n.text("AI 汇总草稿生成失败，请稍后重试或改用本地离线汇总。")
    }
  }
}

public enum RSSDigestSynthesisService {
  public static func buildOfflineDraft(
    request: RSSDigestGenerationRequest,
    locale: Locale = .autoupdatingCurrent
  ) throws -> RSSDigestGeneratedDraft {
    guard !request.items.isEmpty else {
      throw RSSDigestSynthesisError.emptySelection
    }
    let resolvedTitle = resolvedDigestTitle(
      request.title, itemCount: request.items.count, locale: locale)
    let resolvedSummary = resolvedDigestSummary(
      introduction: request.introduction,
      items: request.items,
      locale: locale
    )
    var sections: [String] = []
    if let intro = request.introduction.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
      sections.append(intro)
    }

    switch request.groupingMode {
    case .byFeed:
      let groups = groupedItems(request.items) { item in
        item.feedTitle.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
          ?? CoreL10n.text("未命名订阅", locale: locale)
      }
      for group in groups {
        let renderedGroup = group.items.map { renderItem($0, locale: locale) }.joined(
          separator: "\n\n")
        sections.append("## \(escapeMarkdown(group.title))\n\n\(renderedGroup)")
      }
    case .byTag:
      let uncategorized = CoreL10n.text("综合精选", locale: locale)
      let groups = groupedItems(request.items) { item in
        item.article.tags.first?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
          ?? uncategorized
      }
      for group in groups {
        let renderedGroup = group.items.map { renderItem($0, locale: locale) }.joined(
          separator: "\n\n")
        sections.append("## \(escapeMarkdown(group.title))\n\n\(renderedGroup)")
      }
    case .flat:
      sections.append(
        request.items.map { renderItem($0, locale: locale) }.joined(separator: "\n\n"))
    }

    let footnotes = deterministicFootnotesMarkdown(for: request.items)
    if !footnotes.isEmpty {
      sections.append("## " + CoreL10n.text("RSS 来源", locale: locale) + "\n\n" + footnotes)
    }

    let collectedTags = collectedDigestTags(from: request)
    let categories = RSSArticle.normalizedTags(request.targetProfile?.defaultCategories ?? [])
    return RSSDigestGeneratedDraft(
      title: resolvedTitle,
      summary: resolvedSummary,
      tags: collectedTags,
      categories: categories,
      bodyMarkdown: sections.joined(separator: "\n\n"),
      usedAISynthesis: false
    )
  }

  public static func footnoteKey(for articleID: String) -> String {
    let token = articleID.map { character in
      character.isLetter || character.isNumber || character == "-" ? character : "-"
    }
    let trimmed = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let safeToken = String(trimmed.prefix(48)).nilIfEmpty ?? "article"
    // Preserve existing short lossless keys, but distinguish IDs whose normalization or
    // truncation loses information. Full SHA-256 avoids a second short-prefix collision.
    guard safeToken != articleID else { return "rss-\(safeToken)" }
    let digest = SHA256.hash(data: Data(articleID.utf8)).map { String(format: "%02x", $0) }.joined()
    return "rss-\(safeToken)-\(digest)"
  }

  public static func deterministicFootnotesMarkdown(
    for items: [RSSDigestSourceItem]
  ) -> String {
    var seenKeys = Set<String>()
    var lines: [String] = []
    for item in items {
      let key = footnoteKey(for: item.article.id)
      guard seenKeys.insert(key).inserted else { continue }
      let title = escapeMarkdown(item.article.title)
      let sourceText: String
      if let link = item.article.link {
        sourceText = "[\(title)](\(link.absoluteString))"
      } else {
        sourceText = title
      }
      let feedLabel = item.feedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
      let suffix = feedLabel.isEmpty ? "" : "（\(escapeMarkdown(feedLabel))）"
      lines.append("[^\(key)]: \(sourceText)\(suffix)")
    }
    return lines.joined(separator: "\n\n")
  }

  static func collectedDigestTags(from request: RSSDigestGenerationRequest) -> [String] {
    var raw: [String] = []
    for item in request.items {
      raw.append(contentsOf: item.aiSummary?.suggestedTags ?? [])
      raw.append(contentsOf: item.article.tags)
    }
    if let defaultTags = request.targetProfile?.defaultTags {
      raw.append(contentsOf: defaultTags)
    }
    raw.append("RSS 摘要")
    return Array(RSSArticle.normalizedTags(raw).prefix(8))
  }

  static func resolvedDigestTitle(
    _ rawTitle: String, itemCount: Int, locale: Locale = .autoupdatingCurrent
  ) -> String {
    let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    return CoreL10n.format("本周阅读摘要（%lld 篇）", locale: locale, arguments: [Int64(itemCount)])
  }

  static func resolvedDigestSummary(
    introduction: String,
    items: [RSSDigestSourceItem],
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    if let intro = introduction.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
      return String(intro.prefix(180))
    }
    let sampleTitles = items.prefix(3).map { $0.article.title }.joined(separator: "、")
    return CoreL10n.format(
      "汇总精选 %lld 篇阅读：%@", locale: locale, arguments: [Int64(items.count), sampleTitles])
  }

  private struct ItemGroup {
    let title: String
    let items: [RSSDigestSourceItem]
  }

  private static func groupedItems(
    _ items: [RSSDigestSourceItem],
    key: (RSSDigestSourceItem) -> String
  ) -> [ItemGroup] {
    var order: [String] = []
    var map: [String: [RSSDigestSourceItem]] = [:]
    for item in items {
      let groupKey = key(item)
      if map[groupKey] == nil { order.append(groupKey) }
      map[groupKey, default: []].append(item)
    }
    return order.map { ItemGroup(title: $0, items: map[$0] ?? []) }
  }

  private static func renderItem(_ item: RSSDigestSourceItem, locale: Locale) -> String {
    let key = footnoteKey(for: item.article.id)
    let title = escapeMarkdown(item.article.title)
    let headingLink: String
    if let link = item.article.link {
      headingLink = "[\(title)](\(link.absoluteString))[^\(key)]"
    } else {
      headingLink = "\(title)[^\(key)]"
    }

    var blocks: [String] = ["### \(headingLink)"]
    if let aiSummary = item.aiSummary,
      !aiSummary.thesis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      blocks.append(CoreL10n.format("**核心观点**：%@", locale: locale, arguments: [aiSummary.thesis]))
      if !aiSummary.bullets.isEmpty {
        blocks.append(aiSummary.bullets.map { "- \($0)" }.joined(separator: "\n"))
      }
    } else {
      let summaryText = bestExcerpt(for: item)
      if !summaryText.isEmpty {
        blocks.append(summaryText)
      }
    }

    if !item.highlights.isEmpty {
      for highlight in item.highlights.prefix(4) {
        let quote = highlight.text
          .split(separator: "\n", omittingEmptySubsequences: false)
          .map { "> \(escapeMarkdown(String($0)))" }
          .joined(separator: "\n")
        let note = highlight.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if note.isEmpty {
          blocks.append(quote)
        } else {
          blocks.append(
            "\(quote)\n>\n> "
              + CoreL10n.format("批注：%@", locale: locale, arguments: [escapeMarkdown(note)]))
        }
      }
    }
    return blocks.joined(separator: "\n\n")
  }

  private static func bestExcerpt(for item: RSSDigestSourceItem) -> String {
    let trimmed = item.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return String(trimmed.prefix(420)) }
    let plainSummary = RSSHTMLTextSanitizer.plainText(from: item.article.summaryHTML)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if !plainSummary.isEmpty { return String(plainSummary.prefix(420)) }
    return String(item.article.readableText.prefix(420))
  }

  private static func escapeMarkdown(_ value: String) -> String {
    value
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
