import CryptoKit
import Foundation

/// The value-only result produced by a refresh merge. Keeping this outside
/// `RSSReaderStore` makes it safe to build on a detached task before the
/// main-actor observable state is touched.
struct RSSRefreshMergeResult: Sendable {
  let feedID: UUID
  let baseHeaders: [RSSArticleHeader]
  let articlesToUpsert: [RSSArticle]
  let newlyInsertedArticleIDs: Set<String>
  let highlights: [RSSArticleHighlight]

  var headers: [RSSArticleHeader] {
    mergingHeaders(into: baseHeaders, articles: articlesToUpsert)
  }

  func mergingHeaders(
    into currentHeaders: [RSSArticleHeader],
    articles: [RSSArticle]
  ) -> [RSSArticleHeader] {
    guard !articles.isEmpty else { return currentHeaders }
    var feedHeaders = Dictionary(
      currentHeaders.lazy.filter { $0.feedID == feedID }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    for article in articles {
      feedHeaders[article.id] = RSSArticleHeader(article: article)
    }
    let sorted = feedHeaders.values.sorted {
      RSSRefreshMergeSupport.precedes(
        lhs: ($0.publishedAt ?? $0.fetchedAt, $0.id),
        rhs: ($1.publishedAt ?? $1.fetchedAt, $1.id)
      )
    }
    return currentHeaders.filter { $0.feedID != feedID } + sorted
  }

  func withChanges(_ articles: [RSSArticle], insertedIDs: Set<String>) -> Self {
    Self(
      feedID: feedID,
      baseHeaders: baseHeaders,
      articlesToUpsert: articles,
      newlyInsertedArticleIDs: insertedIDs,
      highlights: highlights
    )
  }
}

/// Resolves article identity once for both loading the existing payloads and planning the merge.
enum RSSRefreshMergeSupport {
  static func resolvedArticles(
    _ parsedArticles: [RSSParsedArticle],
    feedID: UUID,
    baseHeaders: [RSSArticleHeader]
  ) -> [(id: String, parsed: RSSParsedArticle)] {
    guard !parsedArticles.isEmpty else { return [] }
    let feedPrefix = "\(feedID.uuidString):"
    let incomingBaseIDs = Set(parsedArticles.map { feedPrefix + $0.id })
    var existingCollisionIDsByLink: [String: String] = [:]
    var existingBaseLinkByBaseID: [String: String] = [:]
    for header in baseHeaders where header.feedID == feedID {
      guard header.id.hasPrefix(feedPrefix), let link = header.link else { continue }
      if let marker = header.id.range(of: ":link-", options: .backwards) {
        let baseID = String(header.id[..<marker.lowerBound])
        if incomingBaseIDs.contains(baseID) {
          existingCollisionIDsByLink["\(baseID)|\(normalizedArticleLink(link))"] = header.id
        }
      } else if incomingBaseIDs.contains(header.id) {
        existingBaseLinkByBaseID[header.id] = normalizedArticleLink(link)
      }
    }
    let incomingLinks = parsedArticles.compactMap { parsed -> (String, String)? in
      guard let link = parsed.link else { return nil }
      return (parsed.id, normalizedArticleLink(link))
    }
    let incomingLinksByParsedID = Dictionary(grouping: incomingLinks, by: \.0)
      .mapValues { Set($0.map(\.1)) }
    let firstIncomingLinkByParsedID = Dictionary(
      incomingLinks,
      uniquingKeysWith: { first, _ in first }
    )
    return parsedArticles.map { parsed in
      (
        articleStorageID(
          feedID: feedID,
          parsedID: parsed.id,
          link: parsed.link,
          incomingLinksByParsedID: incomingLinksByParsedID,
          firstIncomingLinkByParsedID: firstIncomingLinkByParsedID,
          existingCollisionIDsByLink: existingCollisionIDsByLink,
          existingBaseLinkByBaseID: existingBaseLinkByBaseID
        ),
        parsed
      )
    }
  }

  static func mergedContent(
    _ parsedArticles: [RSSParsedArticle],
    into feed: RSSFeed,
    baseHeaders: [RSSArticleHeader],
    existingPayloads: [String: RSSArticle],
    baseHighlights: [RSSArticleHighlight],
    feedBodyOfflineCacheEnabled: Bool,
    now: Date
  ) -> RSSRefreshMergeResult {
    mergedContent(
      resolvedArticles(parsedArticles, feedID: feed.id, baseHeaders: baseHeaders),
      into: feed,
      baseHeaders: baseHeaders,
      existingPayloads: existingPayloads,
      baseHighlights: baseHighlights,
      feedBodyOfflineCacheEnabled: feedBodyOfflineCacheEnabled,
      now: now
    )
  }

  static func mergedContent(
    _ resolved: [(id: String, parsed: RSSParsedArticle)],
    into feed: RSSFeed,
    baseHeaders: [RSSArticleHeader],
    existingPayloads: [String: RSSArticle],
    baseHighlights: [RSSArticleHighlight],
    feedBodyOfflineCacheEnabled: Bool,
    now: Date
  ) -> RSSRefreshMergeResult {
    let ids = Set(resolved.map(\.id))
    var headersByID = Dictionary(
      baseHeaders.lazy.filter { ids.contains($0.id) && $0.feedID == feed.id }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    var articlesToUpsertByID: [String: RSSArticle] = [:]
    var newlyInsertedArticleIDs = Set<String>()
    for (articleID, parsed) in resolved {
      let existingHeader = headersByID[articleID]
      let existingPayload = existingPayloads[articleID]
      let isNewArticle = existingHeader == nil && existingPayload == nil
      let summaryHTML =
        feedBodyOfflineCacheEnabled
        ? parsed.summaryHTML
        : existingPayload?.summaryHTML ?? offlineSummaryHTML(for: parsed)
      let contentHTML =
        feedBodyOfflineCacheEnabled
        ? parsed.contentHTML
        : existingPayload?.contentHTML ?? ""
      let incoming = RSSArticle(
        id: articleID,
        feedID: feed.id,
        title: parsed.title,
        link: parsed.link,
        coverURL: parsed.coverURL ?? existingPayload?.coverURL,
        author: parsed.author,
        publishedAt: parsed.publishedAt,
        summaryHTML: summaryHTML,
        contentHTML: contentHTML,
        webPageSnapshotHTML: existingPayload?.webPageSnapshotHTML,
        fetchedAt: now,
        readAt: existingHeader?.readAt,
        isStarred: existingHeader?.isStarred ?? false,
        tags: isNewArticle ? parsed.tags : (existingHeader?.tags ?? []),
        enclosures: parsed.enclosures
      )
      guard existingPayload?.hasSameRemoteContent(as: incoming) != true else { continue }
      if isNewArticle {
        newlyInsertedArticleIDs.insert(articleID)
      }
      headersByID[articleID] = RSSArticleHeader(article: incoming)
      articlesToUpsertByID[articleID] = incoming
    }
    let articlesToUpsert = articlesToUpsertByID.values.sorted {
      precedes(
        lhs: ($0.publishedAt ?? $0.fetchedAt, $0.id),
        rhs: ($1.publishedAt ?? $1.fetchedAt, $1.id)
      )
    }
    return RSSRefreshMergeResult(
      feedID: feed.id,
      baseHeaders: baseHeaders,
      articlesToUpsert: articlesToUpsert,
      newlyInsertedArticleIDs: newlyInsertedArticleIDs,
      highlights: baseHighlights
    )
  }

  fileprivate static func precedes(
    lhs: (date: Date, id: String), rhs: (date: Date, id: String)
  ) -> Bool {
    lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
  }

  static func existingPayloads(
    ids: Set<String>,
    legacyArticles: [RSSArticle],
    database: RSSReaderDatabase?
  ) throws -> [String: RSSArticle] {
    let articles = try database?.articles(ids: ids) ?? legacyArticles.filter { ids.contains($0.id) }
    return Dictionary(articles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  static func articleStorageID(
    feedID: UUID,
    parsedID: String,
    link: URL?,
    incomingLinksByParsedID: [String: Set<String>],
    firstIncomingLinkByParsedID: [String: String],
    existingCollisionIDsByLink: [String: String],
    existingBaseLinkByBaseID: [String: String]
  ) -> String {
    let baseID = "\(feedID.uuidString):\(parsedID)"
    guard let link else { return baseID }
    let normalizedLink = normalizedArticleLink(link)
    if let existingCollision = existingCollisionIDsByLink["\(baseID)|\(normalizedLink)"] {
      return existingCollision
    }

    let incomingLinks = incomingLinksByParsedID[parsedID] ?? []
    guard incomingLinks.count > 1 else {
      return baseID
    }

    let existingBaseLink = existingBaseLinkByBaseID[baseID]
    if existingBaseLink == normalizedLink
      || (existingBaseLink == nil && firstIncomingLinkByParsedID[parsedID] == normalizedLink)
    {
      return baseID
    }
    return collisionArticleID(baseID: baseID, normalizedLink: normalizedLink)
  }

  static func normalizedArticleLink(_ url: URL) -> String {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.fragment = nil
    return components?.url?.absoluteString ?? url.absoluteString
  }

  static func collisionArticleID(baseID: String, normalizedLink: String) -> String {
    let digest = SHA256.hash(data: Data(normalizedLink.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
    return "\(baseID):link-\(String(digest.prefix(24)))"
  }

  static func offlineSummaryHTML(for parsed: RSSParsedArticle) -> String {
    let summary = parsed.summaryHTML.trimmingCharacters(in: .whitespacesAndNewlines)
    guard summary.isEmpty else { return parsed.summaryHTML }
    let readableText = RSSHTMLTextSanitizer.plainText(from: parsed.contentHTML)
    return String(readableText.prefix(1_000))
  }
}
