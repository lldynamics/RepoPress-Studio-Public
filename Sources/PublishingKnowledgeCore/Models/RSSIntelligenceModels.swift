import CryptoKit
import Foundation
import PublishingCoreSupport

public enum RSSArticleAISummaryError: LocalizedError, Equatable, Sendable {
  case emptyArticle
  case invalidResponse

  public var errorDescription: String? {
    switch self {
    case .emptyArticle:
      return CoreL10n.text("这篇文章没有可提炼的本地正文。")
    case .invalidResponse:
      return CoreL10n.text("AI 摘要返回格式无效，请稍后重试。")
    }
  }
}

public enum RSSArticleSummaryContentHasher {
  public static func effectiveBodyPlainText(
    for article: RSSArticle,
    bodyTextOverride: String? = nil
  ) -> String {
    if let bodyTextOverride {
      let trimmed = bodyTextOverride.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { return trimmed }
    }
    let content = RSSHTMLTextSanitizer.plainText(from: article.contentHTML)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if !content.isEmpty { return content }
    return RSSHTMLTextSanitizer.plainText(from: article.summaryHTML)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func contentHash(
    article: RSSArticle,
    bodyTextOverride: String? = nil
  ) -> String {
    let title = article.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let body = effectiveBodyPlainText(for: article, bodyTextOverride: bodyTextOverride)
    let tags = RSSArticle.normalizedTags(article.tags).joined(separator: "|")
    let combined = [title, body, tags].joined(separator: "\u{1E}")
    let digest = SHA256.hash(data: Data(combined.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }
}

public enum RSSArticleAISummaryResponseParser {
  private struct Payload: Decodable {
    let bullets: [String]
    let thesis: String
    let suggestedTags: [String]

    private enum CodingKeys: String, CodingKey {
      case bullets
      case summaryBullets = "summary_bullets"
      case keyPoints = "key_points"
      case thesis
      case coreThesis = "core_thesis"
      case takeaway
      case suggestedTags = "suggested_tags"
      case camelSuggestedTags = "suggestedTags"
      case tags
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      bullets =
        try container.decodeIfPresent([String].self, forKey: .bullets)
        ?? container.decodeIfPresent([String].self, forKey: .summaryBullets)
        ?? container.decodeIfPresent([String].self, forKey: .keyPoints)
        ?? []
      thesis =
        try container.decodeIfPresent(String.self, forKey: .thesis)
        ?? container.decodeIfPresent(String.self, forKey: .coreThesis)
        ?? container.decodeIfPresent(String.self, forKey: .takeaway)
        ?? ""
      suggestedTags =
        try container.decodeIfPresent([String].self, forKey: .suggestedTags)
        ?? container.decodeIfPresent([String].self, forKey: .camelSuggestedTags)
        ?? container.decodeIfPresent([String].self, forKey: .tags)
        ?? []
    }
  }

  public static func parse(
    _ content: String,
    articleID: String,
    model: String,
    providerName: String,
    contentHash: String,
    availableSiteTags: [String] = []
  ) -> RSSArticleAISummary? {
    let candidate = jsonCandidate(from: content)
    guard let data = candidate.data(using: .utf8) else { return nil }
    let payload: Payload
    do {
      payload = try JSONDecoder().decode(Payload.self, from: data)
    } catch {
      return nil
    }

    let cleanedBullets = uniqueTrimmed(payload.bullets, limit: 3)
    let cleanedThesis = payload.thesis.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanedBullets.isEmpty || !cleanedThesis.isEmpty else { return nil }

    let alignedTags = alignSuggestedTags(
      payload.suggestedTags,
      availableSiteTags: availableSiteTags,
      limit: 5
    )

    return RSSArticleAISummary(
      articleID: articleID,
      bullets: cleanedBullets,
      thesis: cleanedThesis.isEmpty ? cleanedBullets[0] : cleanedThesis,
      suggestedTags: alignedTags,
      model: model,
      providerName: providerName,
      contentHash: contentHash
    )
  }

  private static func uniqueTrimmed(_ values: [String], limit: Int) -> [String] {
    var seen = Set<String>()
    var output: [String] = []
    for raw in values {
      let trimmed =
        raw
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let key = trimmed.lowercased()
      guard !trimmed.isEmpty, seen.insert(key).inserted else { continue }
      output.append(trimmed)
      if output.count >= limit { break }
    }
    return output
  }

  private static func alignSuggestedTags(
    _ tags: [String],
    availableSiteTags: [String],
    limit: Int
  ) -> [String] {
    let canonicalByLower: [String: String] = Dictionary(
      availableSiteTags.compactMap { tag -> (String, String)? in
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (trimmed.lowercased(), trimmed)
      },
      uniquingKeysWith: { first, _ in first }
    )
    let normalized = RSSArticle.normalizedTags(tags).map { tag in
      canonicalByLower[tag.lowercased()] ?? tag
    }
    return Array(RSSArticle.normalizedTags(normalized).prefix(limit))
  }

  private static func jsonCandidate(from content: String) -> String {
    var trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("```") {
      if let firstNewline = trimmed.firstIndex(of: "\n") {
        trimmed = String(trimmed[trimmed.index(after: firstNewline)...])
      }
      if let closingFence = trimmed.range(of: "```", options: .backwards) {
        trimmed = String(trimmed[..<closingFence.lowerBound])
      }
      trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let firstBrace = trimmed.firstIndex(of: "{"),
      let lastBrace = trimmed.lastIndex(of: "}"),
      firstBrace <= lastBrace
    else {
      return trimmed
    }
    return String(trimmed[firstBrace...lastBrace])
  }
}
