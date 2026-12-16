import Foundation
import PublishingCoreSupport

public struct RSSWorkspacePaletteSearchResult: Hashable, Sendable, Identifiable {
  public var id: String { article.id }
  public let article: RSSArticleHeader
  public let snippet: String

  public init(article: RSSArticleHeader, snippet: String) {
    self.article = article
    self.snippet = snippet
  }
}

@MainActor
extension RSSReaderStore {
  /// Searches the persisted RSS FTS archive, including valid cached original
  /// page text. It does not read or change the RSS reader's visible-page,
  /// scope, or filter state.
  public func workspacePaletteSearch(
    query: String,
    limit: Int = 12
  ) async throws -> [RSSWorkspacePaletteSearchResult] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedQuery.isEmpty, limit > 0 else { return [] }

    let database = self.database
    let legacyArticles = database == nil ? self.legacyArticles : []
    let resultLimit = min(limit, 24)
    let task = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      if let database {
        let headers = try database.articleHeaders(
          for: .all,
          searchText: normalizedQuery,
          unreadOnly: false,
          limit: resultLimit
        )
        var results: [RSSWorkspacePaletteSearchResult] = []
        results.reserveCapacity(headers.count)
        // Bound the number of large pages held at once. Finish matching and
        // sanitizing outside the SQLite lock, preserving the FTS result order.
        var remaining = headers[...]
        while !remaining.isEmpty {
          try Task.checkCancellation()
          let batch = remaining.prefix(6)
          let cached = try database.paletteCachedTexts(articleIDs: batch.map(\.id))
          func cachedText(for header: RSSArticleHeader) -> String {
            guard let record = cached[Data(header.id.utf8)],
              record.sourceURL?.absoluteString == header.link?.absoluteString
            else { return "" }
            return record.text
          }
          let fallbackIDs = try batch.compactMap { header -> String? in
            try Task.checkCancellation()
            let matched = RSSWorkspacePaletteSearchPresentation.containsMatch(
              query: normalizedQuery,
              sources: [cachedText(for: header), header.readableSummary, header.title]
            )
            return matched ? nil : header.id
          }
          let bodies = try database.paletteFeedBodies(articleIDs: fallbackIDs)
          for header in batch {
            try Task.checkCancellation()
            let feedBodyText =
              bodies[Data(header.id.utf8)].map {
                RSSWorkspacePaletteSearchPresentation.preferredFeedBodyText(
                  query: normalizedQuery, contentHTML: $0.content, snapshotHTML: $0.snapshot)
              } ?? ""
            results.append(
              RSSWorkspacePaletteSearchResult(
                article: header,
                snippet: RSSWorkspacePaletteSearchPresentation.snippet(
                  query: normalizedQuery,
                  title: header.title,
                  summary: header.readableSummary,
                  cachedText: cachedText(for: header),
                  feedBodyText: feedBodyText
                )
              )
            )
          }
          remaining = remaining.dropFirst(batch.count)
        }
        try Task.checkCancellation()
        return results
      }

      return
        legacyArticles
        .filter { article in
          RSSWorkspacePaletteSearchPresentation.matches(article, query: normalizedQuery)
        }
        .sorted(by: RSSWorkspacePaletteSearchPresentation.newestFirst)
        .prefix(resultLimit)
        .map { article in
          RSSWorkspacePaletteSearchResult(
            article: RSSArticleHeader(article: article),
            snippet: RSSWorkspacePaletteSearchPresentation.snippet(
              query: normalizedQuery,
              title: article.title,
              summary: RSSHTMLTextSanitizer.plainText(from: article.summaryHTML),
              cachedText: "",
              feedBodyText: RSSHTMLTextSanitizer.plainText(from: article.contentHTML)
            )
          )
        }
    }

    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

enum RSSWorkspacePaletteSearchPresentation {
  static func matches(_ article: RSSArticle, query: String) -> Bool {
    let text = [
      article.title,
      article.author ?? "",
      article.tags.joined(separator: " "),
      RSSHTMLTextSanitizer.plainText(from: article.summaryHTML),
      RSSHTMLTextSanitizer.plainText(from: article.contentHTML),
    ].joined(separator: "\n")
    return RSSReaderFTSQueryBuilder.matches(searchableText: text, query: query)
  }

  static func newestFirst(_ lhs: RSSArticle, _ rhs: RSSArticle) -> Bool {
    let leftDate = lhs.publishedAt ?? lhs.fetchedAt
    let rightDate = rhs.publishedAt ?? rhs.fetchedAt
    if leftDate != rightDate { return leftDate > rightDate }
    return lhs.id < rhs.id
  }

  static func snippet(
    query: String,
    title: String,
    summary: String,
    cachedText: String,
    feedBodyText: String,
    maximumCharacters: Int = 180
  ) -> String {
    let sources = [cachedText, feedBodyText, summary, title]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let parsed = RSSReaderFTSQueryBuilder.parse(query)
    let searchNeedle = parsed.positiveGroups.first?.first?.value ?? query
    let source =
      sources.first(where: {
        RSSReaderFTSQueryBuilder.matches(searchableText: $0, query: searchNeedle)
      })
      ?? sources.first
      ?? ""
    guard source.count > maximumCharacters else { return source }

    let range = source.range(
      of: searchNeedle,
      options: [.caseInsensitive, .diacriticInsensitive]
    )
    let start: String.Index
    if let range {
      start =
        source.index(
          range.lowerBound,
          offsetBy: -(maximumCharacters / 3),
          limitedBy: source.startIndex
        ) ?? source.startIndex
    } else {
      start = source.startIndex
    }
    let end =
      source.index(start, offsetBy: maximumCharacters, limitedBy: source.endIndex)
      ?? source.endIndex
    let prefix = start == source.startIndex ? "" : "…"
    let suffix = end == source.endIndex ? "" : "…"
    return prefix + String(source[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
      + suffix
  }

  static func containsMatch(query: String, sources: [String]) -> Bool {
    sources.contains { RSSReaderFTSQueryBuilder.matches(searchableText: $0, query: query) }
  }

  static func preferredFeedBodyText(
    query: String,
    contentHTML: String,
    snapshotHTML: String?
  ) -> String {
    let sources = [
      RSSHTMLTextSanitizer.plainText(from: contentHTML),
      RSSHTMLTextSanitizer.plainText(from: snapshotHTML ?? ""),
    ]
    return sources.first(where: {
      RSSReaderFTSQueryBuilder.matches(searchableText: $0, query: query)
    })
      ?? sources.first(where: { !$0.isEmpty })
      ?? ""
  }
}

enum RSSArticleSearchSupport {
  static func articleHeaders(
    _ headers: [RSSArticleHeader],
    scope: RSSArticleScope,
    searchText: String,
    unreadOnly: Bool,
    database: RSSReaderDatabase?,
    legacyArticles: [RSSArticle],
    feeds: [RSSFeed] = [],
    smartViews: [RSSSmartView] = RSSSmartView.builtInViews,
    highlightedArticleIDs: Set<String> = []
  ) -> [RSSArticleHeader] {
    let normalizedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    let searchIDs: Set<String>?
    do {
      searchIDs = try matchingArticleIDs(
        query: normalizedSearch,
        database: database,
        legacyArticles: legacyArticles
      )
    } catch is CancellationError {
      return []
    } catch {
      // Preserve the previous graceful fallback when an FTS query fails.
      searchIDs = nil
    }

    let feedByID = Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, $0) })
    let smartViewsByID = Dictionary(
      RSSReaderBootstrap.mergedSmartViews(stored: smartViews).map { ($0.id, $0) },
      uniquingKeysWith: { _, latest in latest }
    )
    let trimmedScopeFolder: String? =
      if case .folder(let folder) = scope {
        folder.trimmingCharacters(in: .whitespacesAndNewlines)
      } else {
        nil
      }

    return
      headers
      .filter { header in
        switch scope {
        case .all:
          true
        case .unread:
          !header.isRead
        case .starred:
          header.isStarred
        case .feed(let feedID):
          header.feedID == feedID
        case .folder:
          feedByID[header.feedID]?.normalizedFolder == trimmedScopeFolder
        case .smartView(let smartViewID):
          smartViewsByID[smartViewID].map { view in
            RSSSmartViewEvaluator.matches(
              view,
              header: header,
              feedByID: feedByID,
              highlightedArticleIDs: highlightedArticleIDs
            )
          } ?? false
        }
      }
      .filter { header in
        guard unreadOnly else { return true }
        return !header.isRead
      }
      .filter { header in
        guard !normalizedSearch.isEmpty else { return true }
        if let searchIDs { return searchIDs.contains(header.id) }
        let searchableText = [
          header.title,
          header.author ?? "",
          header.readableSummary,
          header.tags.joined(separator: " "),
        ].joined(separator: "\n")
        return RSSReaderFTSQueryBuilder.matches(
          searchableText: searchableText,
          query: normalizedSearch
        )
      }
      .sorted { lhs, rhs in
        let leftDate = lhs.publishedAt ?? lhs.fetchedAt
        let rightDate = rhs.publishedAt ?? rhs.fetchedAt
        if leftDate != rightDate { return leftDate > rightDate }
        return lhs.id < rhs.id
      }
  }

  static func matchingArticleIDs(
    query: String,
    database: RSSReaderDatabase?,
    legacyArticles: [RSSArticle]
  ) throws -> Set<String>? {
    guard !query.isEmpty else { return nil }
    if let database {
      return try database.matchingArticleIDs(query: query)
    }
    return Set(
      legacyArticles.lazy.filter { article in
        let searchableText = [
          article.title,
          article.author ?? "",
          article.tags.joined(separator: " "),
          article.readableText,
        ].joined(separator: "\n")
        return RSSReaderFTSQueryBuilder.matches(searchableText: searchableText, query: query)
      }.map(\.id))
  }
}
