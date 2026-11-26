import Foundation
import PublishingCoreSupport

public enum RSSJSONFeedParser {
  private static let maximumDocumentByteCount = 20 * 1_024 * 1_024
  private static let maximumItemCount = 10_000

  public static func looksLikeJSON(_ data: Data) -> Bool {
    for byte in data {
      switch byte {
      case 0x20, 0x09, 0x0A, 0x0D:
        continue
      case UInt8(ascii: "{"), UInt8(ascii: "["):
        return true
      default:
        return false
      }
    }
    return false
  }

  public static func parse(data: Data, feedURL: URL, locale: Locale = .autoupdatingCurrent) throws
    -> RSSParsedFeed
  {
    guard !data.isEmpty else {
      throw RSSReaderError.parseFailed(CoreL10n.text("响应为空"))
    }
    guard data.count <= maximumDocumentByteCount else {
      throw RSSReaderError.parseFailed(CoreL10n.text("JSON Feed 文档超过安全上限"))
    }

    let rawObject: Any
    do {
      rawObject = try JSONSerialization.jsonObject(with: data, options: [])
    } catch {
      throw RSSReaderError.parseFailed(error.localizedDescription)
    }

    guard let root = rawObject as? [String: Any] else {
      throw invalidFeedContentError(detail: "JSON 根节点不是对象")
    }

    let version =
      (root["version"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let hasJSONFeedVersion = version.lowercased().hasPrefix("https://jsonfeed.org/version/")
    let rawItems = root["items"] as? [[String: Any]]
    guard hasJSONFeedVersion || (rawItems != nil && root["title"] is String) else {
      throw invalidFeedContentError(detail: "JSON 缺少 version 或 items 字段")
    }

    let items = rawItems ?? []
    guard items.count <= maximumItemCount else {
      throw RSSReaderError.parseFailed(
        CoreL10n.format("订阅文章记录超过 %d 条", maximumItemCount)
      )
    }

    let title = (root["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let siteURL = RSSFeedXMLEnclosureSupport.resolveHTTPURL(
      root["home_page_url"] as? String,
      relativeTo: feedURL
    )
    let iconURL =
      RSSFeedXMLEnclosureSupport.resolveHTTPURL(root["icon"] as? String, relativeTo: feedURL)
      ?? RSSFeedXMLEnclosureSupport.resolveHTTPURL(root["favicon"] as? String, relativeTo: feedURL)
    let nextPageURL = RSSFeedXMLEnclosureSupport.resolveHTTPURL(
      root["next_url"] as? String,
      relativeTo: feedURL
    )
    let feedAuthor = extractAuthorName(from: root)

    let parsedArticles = items.enumerated().map { index, item in
      parseItem(
        item, index: index + 1, feedURL: feedURL, fallbackAuthor: feedAuthor, locale: locale)
    }

    return RSSParsedFeed(
      title: title,
      siteURL: siteURL,
      iconURL: iconURL,
      articles: parsedArticles,
      nextPageURL: nextPageURL
    )
  }

  private static func parseItem(
    _ item: [String: Any],
    index: Int,
    feedURL: URL,
    fallbackAuthor: String?,
    locale: Locale
  ) -> RSSParsedArticle {
    let link =
      RSSFeedXMLEnclosureSupport.resolveHTTPURL(item["url"] as? String, relativeTo: feedURL)
      ?? RSSFeedXMLEnclosureSupport.resolveHTTPURL(
        item["external_url"] as? String,
        relativeTo: feedURL
      )
    let baseURL = link ?? feedURL
    let rawID = stringIdentifier(item["id"])
    let fallbackID = link?.absoluteString ?? "\(feedURL.absoluteString)#\(index)"
    let rawTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = rawTitle.isEmpty ? CoreL10n.text("无标题文章", locale: locale) : rawTitle

    let summaryHTML =
      (item["summary"] as? String).map(RSSFeedXMLEnclosureSupport.normalizedSummaryHTML) ?? ""
    let rawContentHTML =
      (item["content_html"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let rawContentText =
      (item["content_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let contentHTML =
      !rawContentHTML.isEmpty
      ? rawContentHTML
      : RSSFeedXMLEnclosureSupport.paragraphsHTML(fromPlainText: rawContentText)

    let publishedAt =
      (item["date_published"] as? String).flatMap(RSSDateParser.parse)
      ?? (item["date_modified"] as? String).flatMap(RSSDateParser.parse)
    let author = extractAuthorName(from: item) ?? fallbackAuthor
    let rawTags = (item["tags"] as? [Any])?.compactMap { ($0 as? String) } ?? []

    var enclosures: [RSSArticleEnclosure] = []
    var firstImageAttachmentURL: URL?
    if let attachments = item["attachments"] as? [[String: Any]] {
      for attachment in attachments {
        guard
          let url = RSSFeedXMLEnclosureSupport.resolveHTTPURL(
            attachment["url"] as? String,
            relativeTo: baseURL
          )
        else { continue }
        let mimeType = attachment["mime_type"] as? String
        if firstImageAttachmentURL == nil,
          RSSFeedXMLEnclosureSupport.isImageMediaType(mimeType, url: url)
        {
          firstImageAttachmentURL = url
        }
        let byteLength = integerValue(attachment["size_in_bytes"])
        let durationSeconds = numericValue(attachment["duration_in_seconds"])
        let attachmentTitle = attachment["title"] as? String
        RSSFeedXMLEnclosureSupport.appendEnclosure(
          url: url,
          mimeType: mimeType,
          byteLength: byteLength,
          durationSeconds: durationSeconds,
          title: attachmentTitle,
          to: &enclosures
        )
      }
    }

    let explicitCoverURL =
      RSSFeedXMLEnclosureSupport.resolveHTTPURL(item["image"] as? String, relativeTo: baseURL)
      ?? RSSFeedXMLEnclosureSupport.resolveHTTPURL(
        item["banner_image"] as? String,
        relativeTo: baseURL
      )
      ?? firstImageAttachmentURL
      ?? RSSArticleCoverResolver.coverURL(
        summaryHTML: summaryHTML,
        contentHTML: contentHTML,
        relativeTo: baseURL
      )

    return RSSParsedArticle(
      id: rawID ?? fallbackID,
      title: title,
      link: link,
      coverURL: explicitCoverURL,
      author: author,
      publishedAt: publishedAt,
      summaryHTML: summaryHTML,
      contentHTML: contentHTML,
      tags: rawTags,
      enclosures: enclosures
    )
  }

  private static func extractAuthorName(from dictionary: [String: Any]) -> String? {
    if let authors = dictionary["authors"] as? [[String: Any]] {
      let names = authors.compactMap {
        ($0["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      }
      if !names.isEmpty { return names.joined(separator: ", ") }
    }
    if let author = dictionary["author"] as? [String: Any],
      let name = (author["name"] as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .nilIfEmpty
    {
      return name
    }
    return nil
  }

  private static func stringIdentifier(_ value: Any?) -> String? {
    if let string = value as? String {
      return string.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
    if let number = value as? NSNumber {
      return number.stringValue
    }
    return nil
  }

  private static func integerValue(_ value: Any?) -> Int? {
    if let int = value as? Int { return int }
    if let number = value as? NSNumber { return number.intValue }
    return nil
  }

  private static func numericValue(_ value: Any?) -> TimeInterval? {
    if let double = value as? Double { return double }
    if let number = value as? NSNumber { return number.doubleValue }
    return nil
  }

  private static func invalidFeedContentError(detail: String) -> RSSReaderError {
    .issue(
      RSSFeedIssue(
        stage: .parsing,
        category: .invalidContent,
        retryStrategy: .requiresAction,
        userMessage: CoreL10n.text("订阅内容不是可识别的 RSS、Atom 或 JSON Feed。"),
        technicalDetail: detail
      )
    )
  }
}
