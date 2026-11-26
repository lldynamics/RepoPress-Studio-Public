import Foundation
import PublishingCoreSupport
import SQLite3

extension RSSReaderDatabase {
  func updateFeedMetadata(_ feed: RSSFeed) throws {
    try withLock {
      let statement = try prepareUnlocked(
        """
        UPDATE rss_feeds SET folder = ?, custom_title = ?, is_pinned = ?, is_paused = ?,
          is_muted_from_unread_counts = ?, is_vip = ?, auto_full_text_override = ?,
          auto_translate_override = ?, custom_refresh_interval_minutes = ?
        WHERE id = ?;
        """)
      defer { sqlite3_finalize(statement) }
      bindOptional(feed.normalizedFolder, at: 1, to: statement)
      bindOptional(feed.customTitle, at: 2, to: statement)
      sqlite3_bind_int(statement, 3, feed.isPinned ? 1 : 0)
      sqlite3_bind_int(statement, 4, feed.isPaused ? 1 : 0)
      sqlite3_bind_int(statement, 5, feed.isMutedFromUnreadCounts ? 1 : 0)
      sqlite3_bind_int(statement, 6, feed.isVIP ? 1 : 0)
      bindOptionalBool(feed.autoFullTextOverride, at: 7, to: statement)
      bindOptionalBool(feed.autoTranslateOverride, at: 8, to: statement)
      bindOptionalInt(feed.customRefreshIntervalMinutes, at: 9, to: statement)
      bind(feed.id.uuidString, at: 10, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  func dismissPermanentRedirect(feedID: UUID) throws {
    try withLock {
      let statement = try prepareUnlocked(
        "UPDATE rss_feeds SET pending_permanent_redirect_url = NULL WHERE id = ?;")
      defer { sqlite3_finalize(statement) }
      bind(feedID.uuidString, at: 1, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  func aiSummaries() throws -> [RSSArticleAISummary] {
    try withLock {
      let statement = try prepareUnlocked(
        """
        SELECT article_id, bullets_json, thesis, suggested_tags_json,
               model, provider_name, updated_at, content_hash
        FROM rss_article_ai_summaries
        ORDER BY updated_at DESC;
        """
      )
      defer { sqlite3_finalize(statement) }
      var output: [RSSArticleAISummary] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(decodeAISummary(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func aiSummary(articleID: String) throws -> RSSArticleAISummary? {
    try withLock {
      let statement = try prepareUnlocked(
        """
        SELECT article_id, bullets_json, thesis, suggested_tags_json,
               model, provider_name, updated_at, content_hash
        FROM rss_article_ai_summaries
        WHERE article_id = ?
        LIMIT 1;
        """
      )
      defer { sqlite3_finalize(statement) }
      bind(articleID, at: 1, to: statement)
      switch sqlite3_step(statement) {
      case SQLITE_ROW:
        return decodeAISummary(statement)
      case SQLITE_DONE:
        return nil
      default:
        throw databaseErrorUnlocked()
      }
    }
  }

  func upsertAISummary(_ summary: RSSArticleAISummary) throws {
    try withLock {
      let statement = try prepareUnlocked(
        """
        INSERT INTO rss_article_ai_summaries (
          article_id, bullets_json, thesis, suggested_tags_json,
          model, provider_name, updated_at, content_hash
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(article_id) DO UPDATE SET
          bullets_json = excluded.bullets_json,
          thesis = excluded.thesis,
          suggested_tags_json = excluded.suggested_tags_json,
          model = excluded.model,
          provider_name = excluded.provider_name,
          updated_at = excluded.updated_at,
          content_hash = excluded.content_hash;
        """
      )
      defer { sqlite3_finalize(statement) }
      bind(summary.articleID, at: 1, to: statement)
      bind(jsonStrings(summary.bullets), at: 2, to: statement)
      bind(summary.thesis, at: 3, to: statement)
      bind(jsonStrings(summary.suggestedTags), at: 4, to: statement)
      bind(summary.model, at: 5, to: statement)
      bind(summary.providerName, at: 6, to: statement)
      sqlite3_bind_double(statement, 7, summary.updatedAt.timeIntervalSince1970)
      bind(summary.contentHash, at: 8, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  func smartViews() throws -> [RSSSmartView] {
    try withLock {
      try smartViewsUnlocked()
    }
  }

  func smartViewsUnlocked() throws -> [RSSSmartView] {
    let statement = try prepareUnlocked(
      """
      SELECT id, name, icon_name, kind, unread_only, starred_only,
             has_highlights, has_audio_enclosure, published_within_days,
             folder, tags_json, query, is_built_in, sort_order
      FROM rss_smart_views
      ORDER BY sort_order ASC, name COLLATE NOCASE ASC;
      """
    )
    defer { sqlite3_finalize(statement) }
    var output: [RSSSmartView] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      output.append(try decodeSmartView(statement))
    }
    try checkStatementCompletion(statement)
    return output
  }

  func upsertSmartView(_ view: RSSSmartView) throws {
    try withLock {
      let statement = try prepareUnlocked(
        """
        INSERT INTO rss_smart_views (
          id, name, icon_name, kind, unread_only, starred_only,
          has_highlights, has_audio_enclosure, published_within_days,
          folder, tags_json, query, is_built_in, sort_order
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          name = excluded.name,
          icon_name = excluded.icon_name,
          kind = excluded.kind,
          unread_only = excluded.unread_only,
          starred_only = excluded.starred_only,
          has_highlights = excluded.has_highlights,
          has_audio_enclosure = excluded.has_audio_enclosure,
          published_within_days = excluded.published_within_days,
          folder = excluded.folder,
          tags_json = excluded.tags_json,
          query = excluded.query,
          is_built_in = excluded.is_built_in,
          sort_order = excluded.sort_order;
        """
      )
      defer { sqlite3_finalize(statement) }
      bind(view.id.uuidString, at: 1, to: statement)
      bind(view.name, at: 2, to: statement)
      bind(view.iconName, at: 3, to: statement)
      bind(view.kind.rawValue, at: 4, to: statement)
      sqlite3_bind_int(statement, 5, view.unreadOnly ? 1 : 0)
      sqlite3_bind_int(statement, 6, view.starredOnly ? 1 : 0)
      sqlite3_bind_int(statement, 7, view.hasHighlights ? 1 : 0)
      sqlite3_bind_int(statement, 8, view.hasAudioEnclosure ? 1 : 0)
      bindOptionalInt(view.publishedWithinDays, at: 9, to: statement)
      bindOptional(view.folder, at: 10, to: statement)
      bind(jsonStrings(view.tags), at: 11, to: statement)
      bind(view.query, at: 12, to: statement)
      sqlite3_bind_int(statement, 13, view.isBuiltIn ? 1 : 0)
      sqlite3_bind_int(statement, 14, Int32(view.sortOrder))
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  func deleteSmartView(id: UUID) throws {
    try withLock {
      let statement = try prepareUnlocked("DELETE FROM rss_smart_views WHERE id = ?;")
      defer { sqlite3_finalize(statement) }
      bind(id.uuidString, at: 1, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  func automationRules() throws -> [RSSAutomationRule] {
    try withLock {
      let statement = try prepareUnlocked(
        """
        SELECT id, name, is_enabled, target_feed_ids_json, match_field,
               match_mode, pattern, action_kind, action_tag, created_at, updated_at
        FROM rss_automation_rules
        ORDER BY created_at ASC, name COLLATE NOCASE ASC;
        """
      )
      defer { sqlite3_finalize(statement) }
      var output: [RSSAutomationRule] = []
      while sqlite3_step(statement) == SQLITE_ROW {
        output.append(try decodeAutomationRule(statement))
      }
      try checkStatementCompletion(statement)
      return output
    }
  }

  func upsertAutomationRule(_ rule: RSSAutomationRule) throws {
    try withLock {
      let statement = try prepareUnlocked(
        """
        INSERT INTO rss_automation_rules (
          id, name, is_enabled, target_feed_ids_json, match_field,
          match_mode, pattern, action_kind, action_tag, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          name = excluded.name,
          is_enabled = excluded.is_enabled,
          target_feed_ids_json = excluded.target_feed_ids_json,
          match_field = excluded.match_field,
          match_mode = excluded.match_mode,
          pattern = excluded.pattern,
          action_kind = excluded.action_kind,
          action_tag = excluded.action_tag,
          created_at = excluded.created_at,
          updated_at = excluded.updated_at;
        """
      )
      defer { sqlite3_finalize(statement) }
      bind(rule.id.uuidString, at: 1, to: statement)
      bind(rule.name, at: 2, to: statement)
      sqlite3_bind_int(statement, 3, rule.isEnabled ? 1 : 0)
      bind(jsonStrings(rule.targetFeedIDs.map(\.uuidString)), at: 4, to: statement)
      bind(rule.matchField.rawValue, at: 5, to: statement)
      bind(rule.matchMode.rawValue, at: 6, to: statement)
      bind(rule.pattern, at: 7, to: statement)
      bind(rule.actionKind.rawValue, at: 8, to: statement)
      bindOptional(rule.actionTag, at: 9, to: statement)
      sqlite3_bind_double(statement, 10, rule.createdAt.timeIntervalSince1970)
      sqlite3_bind_double(statement, 11, rule.updatedAt.timeIntervalSince1970)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  func deleteAutomationRule(id: UUID) throws {
    try withLock {
      let statement = try prepareUnlocked("DELETE FROM rss_automation_rules WHERE id = ?;")
      defer { sqlite3_finalize(statement) }
      bind(id.uuidString, at: 1, to: statement)
      guard sqlite3_step(statement) == SQLITE_DONE else { throw databaseErrorUnlocked() }
    }
  }

  private func decodeAISummary(_ statement: OpaquePointer?) -> RSSArticleAISummary {
    RSSArticleAISummary(
      articleID: text(statement, 0) ?? "",
      bullets: decodeRawStringArray(text(statement, 1)),
      thesis: text(statement, 2) ?? "",
      suggestedTags: decodeStringArray(text(statement, 3)),
      model: text(statement, 4) ?? "",
      providerName: text(statement, 5) ?? "",
      updatedAt: date(statement, 6),
      contentHash: text(statement, 7) ?? ""
    )
  }

  private func decodeSmartView(_ statement: OpaquePointer?) throws -> RSSSmartView {
    let rawKind = text(statement, 3) ?? RSSSmartViewKind.custom.rawValue
    return RSSSmartView(
      id: try requiredUUID(statement, 0, field: "rss_smart_views.id"),
      name: text(statement, 1) ?? CoreL10n.text("智能视图"),
      iconName: text(statement, 2) ?? "tray.full",
      kind: RSSSmartViewKind(rawValue: rawKind) ?? .custom,
      unreadOnly: sqlite3_column_int(statement, 4) != 0,
      starredOnly: sqlite3_column_int(statement, 5) != 0,
      hasHighlights: sqlite3_column_int(statement, 6) != 0,
      hasAudioEnclosure: sqlite3_column_int(statement, 7) != 0,
      publishedWithinDays: optionalInt(statement, 8),
      folder: text(statement, 9),
      tags: decodeStringArray(text(statement, 10)),
      query: text(statement, 11) ?? "",
      isBuiltIn: sqlite3_column_int(statement, 12) != 0,
      sortOrder: Int(sqlite3_column_int(statement, 13))
    )
  }

  private func decodeAutomationRule(_ statement: OpaquePointer?) throws -> RSSAutomationRule {
    let rawField = text(statement, 4) ?? RSSAutomationRule.MatchField.title.rawValue
    let rawMode = text(statement, 5) ?? RSSAutomationRule.MatchMode.contains.rawValue
    let rawAction = text(statement, 7) ?? RSSAutomationRule.ActionKind.star.rawValue
    let targetIDs = decodeRawStringArray(text(statement, 3)).compactMap(UUID.init(uuidString:))
    return RSSAutomationRule(
      id: try requiredUUID(statement, 0, field: "rss_automation_rules.id"),
      name: text(statement, 1) ?? CoreL10n.text("自动化规则"),
      isEnabled: sqlite3_column_int(statement, 2) != 0,
      targetFeedIDs: targetIDs,
      matchField: RSSAutomationRule.MatchField(rawValue: rawField) ?? .title,
      matchMode: RSSAutomationRule.MatchMode(rawValue: rawMode) ?? .contains,
      pattern: text(statement, 6) ?? "",
      actionKind: RSSAutomationRule.ActionKind(rawValue: rawAction) ?? .star,
      actionTag: text(statement, 8),
      createdAt: date(statement, 9),
      updatedAt: date(statement, 10)
    )
  }

  private func decodeRawStringArray(_ value: String?) -> [String] {
    guard let value, let data = value.data(using: .utf8),
      let decoded = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return decoded
  }

  private func jsonStrings(_ values: [String]) -> String {
    json(values)
  }

  func bindOptionalInt(_ value: Int?, at index: Int32, to statement: OpaquePointer?) {
    guard let value else {
      sqlite3_bind_null(statement, index)
      return
    }
    sqlite3_bind_int(statement, index, Int32(value))
  }

  func bindOptionalBool(_ value: Bool?, at index: Int32, to statement: OpaquePointer?) {
    guard let value else {
      sqlite3_bind_null(statement, index)
      return
    }
    sqlite3_bind_int(statement, index, value ? 1 : 0)
  }

  func optionalInt(_ statement: OpaquePointer?, _ index: Int32) -> Int? {
    sqlite3_column_type(statement, index) == SQLITE_NULL
      ? nil : Int(sqlite3_column_int(statement, index))
  }

  func optionalBool(_ statement: OpaquePointer?, _ index: Int32) -> Bool? {
    sqlite3_column_type(statement, index) == SQLITE_NULL
      ? nil : (sqlite3_column_int(statement, index) != 0)
  }
}
