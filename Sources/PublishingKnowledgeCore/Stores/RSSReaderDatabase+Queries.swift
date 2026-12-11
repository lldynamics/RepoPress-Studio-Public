import Foundation
import SQLite3

private let rssFeedSelectSQL = """
  SELECT id, title, url, site_url, icon_url, added_at, last_updated_at,
         etag, last_modified, last_error, last_refresh_attempt_at,
         refresh_failure_count, next_retry_at, last_refresh_duration,
         last_issue_json, folder, custom_title, is_pinned, is_paused,
         is_muted_from_unread_counts, is_vip, auto_full_text_override,
         auto_translate_override, custom_refresh_interval_minutes,
         pending_permanent_redirect_url, next_page_url
  FROM rss_feeds
  """

let rssArticleSelectSQL = """
  SELECT id, feed_id, title, link, cover_url, author, published_at, summary_html,
         content_html, web_page_snapshot_html, fetched_at, read_at,
         is_starred, tags_json, enclosures_json
  FROM rss_articles
  """

private let rssArticleHeaderSelectSQL = """
  SELECT id, feed_id, title, link, cover_url, author, published_at,
         CASE
           WHEN TRIM(summary_html) != '' THEN SUBSTR(summary_html, 1, 8192)
           WHEN TRIM(content_html) != '' THEN SUBSTR(content_html, 1, 8192)
           ELSE SUBSTR(web_page_snapshot_html, 1, 8192)
         END AS preview_html,
         fetched_at, read_at, is_starred, tags_json, enclosures_json
  FROM rss_articles
  """

extension RSSReaderDatabase {
  func statistics() throws -> RSSReaderDatabaseStatistics {
    try withLock {
      RSSReaderDatabaseStatistics(
        feedCount: try scalarIntUnlocked("SELECT COUNT(*) FROM rss_feeds;"),
        articleCount: try scalarIntUnlocked("SELECT COUNT(*) FROM rss_articles;"),
        highlightCount: try scalarIntUnlocked("SELECT COUNT(*) FROM rss_article_highlights;")
      )
    }
  }

  func feeds() throws -> [RSSFeed] {
    try withLock {
      let statement = try prepareUnlocked(
        rssFeedSelectSQL + " ORDER BY is_pinned DESC, added_at ASC, title COLLATE NOCASE ASC;")
      defer { sqlite3_finalize(statement) }
      var output: [RSSFeed] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeFeed(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func feed(id: UUID) throws -> RSSFeed? {
    try withLock { try feedUnlocked(id: id) }
  }

  func feedUnlocked(id: UUID) throws -> RSSFeed? {
    let statement = try prepareUnlocked(rssFeedSelectSQL + " WHERE id = ? LIMIT 1;")
    defer { sqlite3_finalize(statement) }
    bind(id.uuidString, at: 1, to: statement)
    switch sqlite3_step(statement) {
    case SQLITE_ROW: return try decodeFeed(statement)
    case SQLITE_DONE: return nil
    default: throw databaseErrorUnlocked()
    }
  }

  func articles() throws -> [RSSArticle] {
    try withLock {
      let statement = try prepareUnlocked(
        rssArticleSelectSQL + " ORDER BY COALESCE(published_at, fetched_at) DESC, id ASC;")
      defer { sqlite3_finalize(statement) }
      var output: [RSSArticle] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeArticle(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func articleHeaders() throws -> [RSSArticleHeader] {
    try articleHeaders(limit: nil, offset: 0)
  }

  /// Reads only the lightweight article projection required by list surfaces.
  /// Keeping the limit/offset at the SQL boundary avoids materialising every
  /// row while the first RSS window is being shown.
  func articleHeaders(limit: Int?, offset: Int = 0) throws -> [RSSArticleHeader] {
    try withCancellableLock {
      try withCancellationProgressHandler {
        let normalizedOffset = max(0, offset)
        let pagination =
          if let limit {
            " LIMIT \(max(0, limit)) OFFSET \(normalizedOffset);"
          } else {
            " LIMIT -1 OFFSET \(normalizedOffset);"
          }
        let statement = try prepareUnlocked(
          rssArticleHeaderSelectSQL
            + " ORDER BY COALESCE(published_at, fetched_at) DESC, id ASC"
            + pagination
        )
        defer { sqlite3_finalize(statement) }
        var output: [RSSArticleHeader] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          try Task.checkCancellation()
          output.append(try decodeArticleHeader(statement))
        }
        try checkStatementCompletion(statement)
        return output
      }
    }
  }

  /// Queries the lightweight list projection at SQLite instead of requiring a
  /// bootstrap caller to materialise the entire header archive first. The FTS
  /// predicate is intentionally kept inside SQL so a search stays bounded by
  /// the maintained index rather than becoming an in-memory scan.
  func articleHeaders(
    for scope: RSSArticleScope,
    searchText: String,
    unreadOnly: Bool,
    limit: Int? = nil,
    offset: Int = 0
  ) throws -> [RSSArticleHeader] {
    let normalizedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return try withCancellableLock {
      try withCancellationProgressHandler {
        var predicates: [String] = []
        var bindings: [SQLiteBindValue] = []
        switch scope {
        case .all:
          break
        case .unread:
          predicates.append("read_at IS NULL")
        case .starred:
          predicates.append("is_starred = 1")
        case .feed(let feedID):
          predicates.append("feed_id = ?")
          bindings.append(.text(feedID.uuidString))
        case .folder(let folder):
          let trimmedFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
          predicates.append(
            "feed_id IN (SELECT id FROM rss_feeds WHERE TRIM(COALESCE(folder, '')) = ?)"
          )
          bindings.append(.text(trimmedFolder))
        case .smartView(let smartViewID):
          guard let smartView = try resolvedSmartViewUnlocked(id: smartViewID) else {
            return []
          }
          appendSmartViewPredicates(smartView, predicates: &predicates, bindings: &bindings)
        }
        if unreadOnly, scope != .unread {
          predicates.append("read_at IS NULL")
        }
        if !normalizedSearch.isEmpty {
          appendFTSPredicates(for: normalizedSearch, predicates: &predicates, bindings: &bindings)
        }
        let whereClause =
          predicates.isEmpty ? "" : " WHERE " + predicates.joined(separator: " AND ")
        let pagination: String
        if let limit {
          pagination = " LIMIT \(max(0, limit)) OFFSET \(max(0, offset));"
        } else {
          pagination = " LIMIT -1 OFFSET \(max(0, offset));"
        }
        let statement = try prepareUnlocked(
          rssArticleHeaderSelectSQL
            + whereClause
            + " ORDER BY COALESCE(published_at, fetched_at) DESC, id ASC"
            + pagination
        )
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
          bindValue(value, at: Int32(index + 1), to: statement)
        }
        var output: [RSSArticleHeader] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          try Task.checkCancellation()
          output.append(try decodeArticleHeader(statement))
        }
        try checkStatementCompletion(statement)
        return output
      }
    }
  }

  private enum SQLiteBindValue {
    case text(String)
    case double(Double)
  }

  private func bindValue(_ value: SQLiteBindValue, at index: Int32, to statement: OpaquePointer?) {
    switch value {
    case .text(let stringValue):
      bind(stringValue, at: index, to: statement)
    case .double(let doubleValue):
      sqlite3_bind_double(statement, index, doubleValue)
    }
  }

  private func resolvedSmartViewUnlocked(id: UUID) throws -> RSSSmartView? {
    var byID = Dictionary(
      uniqueKeysWithValues: RSSSmartView.builtInViews.map { ($0.id, $0) }
    )
    for storedView in try smartViewsUnlocked() {
      byID[storedView.id] = storedView
    }
    return byID[id]
  }

  private func appendSmartViewPredicates(
    _ view: RSSSmartView,
    predicates: inout [String],
    bindings: inout [SQLiteBindValue]
  ) {
    if view.unreadOnly {
      predicates.append("read_at IS NULL")
    }
    if view.starredOnly {
      predicates.append("is_starred = 1")
    }
    if view.hasHighlights {
      predicates.append(
        "EXISTS (SELECT 1 FROM rss_article_highlights h WHERE h.article_id = rss_articles.id)"
      )
    }
    if view.hasAudioEnclosure {
      predicates.append(
        "EXISTS (SELECT 1 FROM json_each(rss_articles.enclosures_json) WHERE json_extract(value, '$.kind') = 'audio')"
      )
    }
    if let days = view.publishedWithinDays {
      let cutoff = Date().addingTimeInterval(-TimeInterval(days) * 86_400).timeIntervalSince1970
      predicates.append("COALESCE(published_at, fetched_at) >= ?")
      bindings.append(.double(cutoff))
    }
    if let folder = view.folder {
      predicates.append(
        "feed_id IN (SELECT id FROM rss_feeds WHERE TRIM(COALESCE(folder, '')) = ?)"
      )
      bindings.append(.text(folder))
    }
    for tag in view.tags {
      predicates.append(
        "EXISTS (SELECT 1 FROM json_each(rss_articles.tags_json) WHERE LOWER(CAST(value AS TEXT)) = LOWER(?))"
      )
      bindings.append(.text(tag))
    }
    if !view.query.isEmpty {
      appendFTSPredicates(for: view.query, predicates: &predicates, bindings: &bindings)
    }
  }

  private func appendFTSPredicates(
    for rawQuery: String,
    predicates: inout [String],
    bindings: inout [SQLiteBindValue]
  ) {
    let fts = ftsSearchPredicates(for: rawQuery)
    predicates.append(contentsOf: fts.predicates)
    bindings.append(contentsOf: fts.bindings.map(SQLiteBindValue.text))
  }

  func ftsSearchPredicates(for rawQuery: String) -> (predicates: [String], bindings: [String]) {
    let parsed = RSSReaderFTSQueryBuilder.parse(rawQuery)
    var predicates: [String] = []
    var bindings: [String] = []
    guard parsed.requiresSubstringScan else {
      if let positive = parsed.positiveFTSQuery {
        predicates.append(
          "id IN (SELECT article_id FROM rss_articles_fts WHERE rss_articles_fts MATCH ?)"
        )
        bindings.append(positive)
      }
      if let excluded = parsed.excludedFTSQuery {
        predicates.append(
          "id NOT IN (SELECT article_id FROM rss_articles_fts WHERE rss_articles_fts MATCH ?)"
        )
        bindings.append(excluded)
      }
      return (predicates, bindings)
    }

    let haystackSQL =
      "LOWER(title || ' ' || summary || ' ' || content || ' ' || author || ' ' || tags || ' ' || highlights)"
    if !parsed.positiveGroups.isEmpty {
      var groupSQL: [String] = []
      for group in parsed.positiveGroups {
        var groupClauses: [String] = []
        let ftsClauses = group.filter { !$0.requiresSubstringScan }.map(\.ftsExpression)
        if !ftsClauses.isEmpty {
          groupClauses.append("rss_articles_fts MATCH ?")
          bindings.append(ftsClauses.joined(separator: " AND "))
        }
        for substringClause in group where substringClause.requiresSubstringScan {
          groupClauses.append("INSTR(\(haystackSQL), LOWER(?)) > 0")
          bindings.append(substringClause.value)
        }
        if !groupClauses.isEmpty {
          let joined = groupClauses.joined(separator: " AND ")
          groupSQL.append(groupClauses.count > 1 ? "(\(joined))" : joined)
        }
      }
      if groupSQL.count == 1 {
        predicates.append(
          "id IN (SELECT article_id FROM rss_articles_fts WHERE \(groupSQL[0]))"
        )
      } else if groupSQL.count > 1 {
        let unionBranches = groupSQL.map {
          "SELECT article_id FROM rss_articles_fts WHERE \($0)"
        }
        predicates.append("id IN (\(unionBranches.joined(separator: " UNION ")))")
      }
    }

    let ftsExcluded = parsed.excludedTerms.filter { !$0.requiresSubstringScan }
    if !ftsExcluded.isEmpty {
      let excludedExpression = ftsExcluded.map { term in
        let escaped = term.value.replacingOccurrences(of: "\"", with: "")
        return term.isExactPhrase ? "\"\(escaped)\"" : "\"\(escaped)\"*"
      }.joined(separator: " OR ")
      predicates.append(
        "id NOT IN (SELECT article_id FROM rss_articles_fts WHERE rss_articles_fts MATCH ?)"
      )
      bindings.append(excludedExpression)
    }
    for cjkExcluded in parsed.excludedTerms where cjkExcluded.requiresSubstringScan {
      predicates.append(
        "id NOT IN (SELECT article_id FROM rss_articles_fts WHERE INSTR(\(haystackSQL), LOWER(?)) > 0)"
      )
      bindings.append(cjkExcluded.value)
    }
    return (predicates, bindings)
  }

  func articleHeader(id: String) throws -> RSSArticleHeader? {
    try withLock {
      let statement = try prepareUnlocked(rssArticleHeaderSelectSQL + " WHERE id = ? LIMIT 1;")
      defer { sqlite3_finalize(statement) }
      bind(id, at: 1, to: statement)
      switch sqlite3_step(statement) {
      case SQLITE_ROW:
        return try decodeArticleHeader(statement)
      case SQLITE_DONE:
        return nil
      default:
        throw databaseErrorUnlocked()
      }
    }
  }

  func articleHeaderCount() throws -> Int {
    try withLock {
      try scalarIntUnlocked("SELECT COUNT(*) FROM rss_articles;")
    }
  }

  func unreadArticleCount(feedID: UUID? = nil) throws -> Int {
    try withLock {
      if let feedID {
        let statement = try prepareUnlocked(
          "SELECT COUNT(*) FROM rss_articles WHERE feed_id = ? AND read_at IS NULL;"
        )
        defer { sqlite3_finalize(statement) }
        bind(feedID.uuidString, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else {
          throw databaseErrorUnlocked()
        }
        return Int(sqlite3_column_int64(statement, 0))
      }
      return try scalarIntUnlocked(
        """
        SELECT COUNT(*) FROM rss_articles
        WHERE read_at IS NULL
          AND feed_id NOT IN (SELECT id FROM rss_feeds WHERE is_muted_from_unread_counts = 1);
        """
      )
    }
  }

  func topUnmutedUnreadHeaders(limit: Int) throws -> [RSSArticleHeader] {
    let boundedLimit = max(0, limit)
    guard boundedLimit > 0 else { return [] }
    return try withLock {
      let statement = try prepareUnlocked(
        rssArticleHeaderSelectSQL
          + """
           WHERE read_at IS NULL
             AND feed_id NOT IN (SELECT id FROM rss_feeds WHERE is_muted_from_unread_counts = 1)
           ORDER BY COALESCE(published_at, fetched_at) DESC, id ASC
           LIMIT \(boundedLimit);
          """
      )
      defer { sqlite3_finalize(statement) }
      var output: [RSSArticleHeader] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeArticleHeader(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func article(id: String) throws -> RSSArticle? {
    try withLock { try articleUnlocked(id: id) }
  }

  func articleUnlocked(id: String) throws -> RSSArticle? {
    let statement = try prepareUnlocked(rssArticleSelectSQL + " WHERE id = ? LIMIT 1;")
    defer { sqlite3_finalize(statement) }
    bind(id, at: 1, to: statement)
    switch sqlite3_step(statement) {
    case SQLITE_ROW:
      return try decodeArticle(statement)
    case SQLITE_DONE:
      return nil
    default:
      throw databaseErrorUnlocked()
    }
  }

  static func ftsQuery(for normalizedSearch: String) -> String {
    RSSReaderFTSQueryBuilder.ftsQuery(for: normalizedSearch)
  }

  func articles(ids: Set<String>) throws -> [RSSArticle] {
    guard !ids.isEmpty else { return [] }
    return try withLock {
      let statement = try prepareUnlocked(rssArticleSelectSQL + " WHERE id = ? LIMIT 1;")
      defer { sqlite3_finalize(statement) }
      var output: [RSSArticle] = []
      output.reserveCapacity(ids.count)
      for id in ids {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        bind(id, at: 1, to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
          output.append(try decodeArticle(statement))
        case SQLITE_DONE:
          continue
        default:
          throw databaseErrorUnlocked()
        }
      }
      return output
    }
  }

  func articles(feedID: UUID) throws -> [RSSArticle] {
    try withLock {
      let statement = try prepareUnlocked(
        rssArticleSelectSQL
          + " WHERE feed_id = ? ORDER BY COALESCE(published_at, fetched_at) DESC, id ASC;"
      )
      defer { sqlite3_finalize(statement) }
      bind(feedID.uuidString, at: 1, to: statement)
      var output: [RSSArticle] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeArticle(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func containsArticle(id: String) throws -> Bool {
    try existingArticleIDs([id]).contains(id)
  }

  func existingArticleIDs(_ ids: Set<String>) throws -> Set<String> {
    guard !ids.isEmpty else { return [] }
    return try withLock {
      let statement = try prepareUnlocked("SELECT 1 FROM rss_articles WHERE id = ? LIMIT 1;")
      defer { sqlite3_finalize(statement) }
      var found = Set<String>()
      for id in ids {
        sqlite3_reset(statement)
        bind(id, at: 1, to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: found.insert(id)
        case SQLITE_DONE: break
        default: throw databaseErrorUnlocked()
        }
      }
      return found
    }
  }

  func highlights(articleID: String? = nil) throws -> [RSSArticleHighlight] {
    try withLock {
      let sql: String
      if articleID == nil {
        sql = """
          SELECT id, article_id, text, note, tags_json, created_at, updated_at, color, source_offset, source_version
          FROM rss_article_highlights
          ORDER BY updated_at DESC, created_at DESC;
          """
      } else {
        sql = """
          SELECT id, article_id, text, note, tags_json, created_at, updated_at, color, source_offset, source_version
          FROM rss_article_highlights
          WHERE article_id = ?
          ORDER BY updated_at DESC, created_at DESC;
          """
      }
      let statement = try prepareUnlocked(sql)
      defer { sqlite3_finalize(statement) }
      if let articleID { bind(articleID, at: 1, to: statement) }
      var output: [RSSArticleHighlight] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeHighlight(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func mediaAssets(articleID: String? = nil) throws -> [RSSMediaAsset] {
    try withLock {
      let sql: String
      if articleID == nil {
        sql = """
          SELECT article_id, remote_url, relative_path, content_type, byte_count, archived_at
          FROM rss_media_assets
          ORDER BY archived_at DESC, article_id ASC, remote_url ASC;
          """
      } else {
        sql = """
          SELECT article_id, remote_url, relative_path, content_type, byte_count, archived_at
          FROM rss_media_assets
          WHERE article_id = ?
          ORDER BY remote_url ASC;
          """
      }
      let statement = try prepareUnlocked(sql)
      defer { sqlite3_finalize(statement) }
      if let articleID { bind(articleID, at: 1, to: statement) }
      var output: [RSSMediaAsset] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeMediaAsset(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

}
