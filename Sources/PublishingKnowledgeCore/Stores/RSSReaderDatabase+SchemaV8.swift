import Foundation
import PublishingCoreSupport
import SQLite3

extension RSSReaderDatabase {
  func applySchemaV8Unlocked(from version: Int) throws {
    let feedColumns: [(name: String, definition: String)] = [
      ("folder", "TEXT"),
      ("custom_title", "TEXT"),
      ("is_pinned", "INTEGER NOT NULL DEFAULT 0"),
      ("is_paused", "INTEGER NOT NULL DEFAULT 0"),
      ("is_muted_from_unread_counts", "INTEGER NOT NULL DEFAULT 0"),
      ("is_vip", "INTEGER NOT NULL DEFAULT 0"),
      ("auto_full_text_override", "INTEGER"),
      ("auto_translate_override", "INTEGER"),
      ("custom_refresh_interval_minutes", "INTEGER"),
      ("pending_permanent_redirect_url", "TEXT"),
      ("next_page_url", "TEXT"),
    ]
    for column in feedColumns
    where !(try columnExistsUnlocked(table: "rss_feeds", column: column.name)) {
      try executeUnlocked("ALTER TABLE rss_feeds ADD COLUMN \(column.name) \(column.definition);")
    }

    if !(try columnExistsUnlocked(table: "rss_articles", column: "enclosures_json")) {
      try executeUnlocked(
        "ALTER TABLE rss_articles ADD COLUMN enclosures_json TEXT NOT NULL DEFAULT '[]';"
      )
    }

    if !(try columnExistsUnlocked(table: "rss_article_highlights", column: "color")) {
      try executeUnlocked(
        "ALTER TABLE rss_article_highlights ADD COLUMN color TEXT NOT NULL DEFAULT 'amber';"
      )
    }

    try executeUnlocked(
      """
      CREATE TABLE IF NOT EXISTS rss_article_ai_summaries (
        article_id TEXT PRIMARY KEY NOT NULL REFERENCES rss_articles(id) ON DELETE CASCADE,
        bullets_json TEXT NOT NULL DEFAULT '[]',
        thesis TEXT NOT NULL DEFAULT '',
        suggested_tags_json TEXT NOT NULL DEFAULT '[]',
        model TEXT NOT NULL DEFAULT '',
        provider_name TEXT NOT NULL DEFAULT '',
        updated_at REAL NOT NULL,
        content_hash TEXT NOT NULL DEFAULT ''
      );
      CREATE TABLE IF NOT EXISTS rss_smart_views (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        icon_name TEXT NOT NULL DEFAULT 'tray.full',
        kind TEXT NOT NULL DEFAULT 'custom',
        unread_only INTEGER NOT NULL DEFAULT 0,
        starred_only INTEGER NOT NULL DEFAULT 0,
        has_highlights INTEGER NOT NULL DEFAULT 0,
        has_audio_enclosure INTEGER NOT NULL DEFAULT 0,
        published_within_days INTEGER,
        folder TEXT,
        tags_json TEXT NOT NULL DEFAULT '[]',
        query TEXT NOT NULL DEFAULT '',
        is_built_in INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 100
      );
      CREATE TABLE IF NOT EXISTS rss_automation_rules (
        id TEXT PRIMARY KEY NOT NULL,
        name TEXT NOT NULL,
        is_enabled INTEGER NOT NULL DEFAULT 1,
        target_feed_ids_json TEXT NOT NULL DEFAULT '[]',
        match_field TEXT NOT NULL,
        match_mode TEXT NOT NULL,
        pattern TEXT NOT NULL,
        action_kind TEXT NOT NULL,
        action_tag TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
      );
      """
    )

    let hasHighlightsColumn = try columnExistsUnlocked(
      table: "rss_articles_fts",
      column: "highlights"
    )
    if version < 8 || !hasHighlightsColumn {
      try executeUnlocked(
        """
        DROP TABLE IF EXISTS rss_articles_fts;
        CREATE VIRTUAL TABLE rss_articles_fts USING fts5(
          article_id UNINDEXED,
          title,
          summary,
          content,
          author,
          tags,
          highlights,
          tokenize = 'unicode61 remove_diacritics 2'
        );
        """
      )
      try rebuildAllArticleFullTextUnlocked()
    }
  }

  func validateSchemaV8ContractUnlocked() throws {
    let requiredColumns: [(String, String)] = [
      ("rss_feeds", "folder"),
      ("rss_feeds", "custom_title"),
      ("rss_feeds", "is_pinned"),
      ("rss_feeds", "is_paused"),
      ("rss_feeds", "is_muted_from_unread_counts"),
      ("rss_feeds", "is_vip"),
      ("rss_feeds", "auto_full_text_override"),
      ("rss_feeds", "auto_translate_override"),
      ("rss_feeds", "custom_refresh_interval_minutes"),
      ("rss_feeds", "pending_permanent_redirect_url"),
      ("rss_feeds", "next_page_url"),
      ("rss_articles", "enclosures_json"),
      ("rss_article_highlights", "color"),
      ("rss_article_highlights", "source_offset"), ("rss_article_highlights", "source_version"),
      ("rss_article_ai_summaries", "bullets_json"),
      ("rss_smart_views", "query"),
      ("rss_automation_rules", "action_kind"),
    ]
    for (table, column) in requiredColumns
    where !(try columnExistsUnlocked(table: table, column: column)) {
      throw RSSReaderError.persistence(CoreL10n.format("RSS 数据库结构不完整：%@ 缺少 %@ 列", table, column))
    }
  }

  func rebuildAllArticleFullTextUnlocked() throws {
    try executeUnlocked("DELETE FROM rss_articles_fts;")

    let selectStatement = try prepareUnlocked(
      """
      SELECT article.id, article.title, article.summary_html, article.content_html,
             COALESCE(article.author, ''), article.tags_json,
             CASE
               WHEN full_text.status = 'ready'
                    AND full_text.plain_text != ''
                    AND full_text.source_url = article.link
                 THEN full_text.plain_text
               ELSE ''
             END
      FROM rss_articles AS article
      LEFT JOIN rss_article_full_text AS full_text
        ON full_text.article_id = article.id;
      """
    )
    defer { sqlite3_finalize(selectStatement) }

    let highlightsStatement = try prepareUnlocked(
      "SELECT text, note, tags_json FROM rss_article_highlights WHERE article_id = ?;"
    )
    defer { sqlite3_finalize(highlightsStatement) }

    let insertStatement = try prepareUnlocked(
      """
      INSERT INTO rss_articles_fts(
        article_id, title, summary, content, author, tags, highlights
      ) VALUES (?, ?, ?, ?, ?, ?, ?);
      """
    )
    defer { sqlite3_finalize(insertStatement) }

    while sqlite3_step(selectStatement) == SQLITE_ROW {
      guard let articleID = text(selectStatement, 0), !articleID.isEmpty else { continue }
      let row = makeFTSIndexedArticleRow(
        title: text(selectStatement, 1) ?? "",
        summaryHTML: text(selectStatement, 2) ?? "",
        contentHTML: text(selectStatement, 3) ?? "",
        author: text(selectStatement, 4) ?? "",
        tagsJSON: text(selectStatement, 5),
        readyPlainText: text(selectStatement, 6) ?? ""
      )
      let highlightsText = try collectFTSHighlightsTextUnlocked(
        articleID: articleID,
        statement: highlightsStatement
      )
      try executeFTSInsertUnlocked(
        articleID: articleID,
        row: row,
        highlightsText: highlightsText,
        statement: insertStatement
      )
    }
    try checkStatementCompletion(selectStatement)
  }
}
