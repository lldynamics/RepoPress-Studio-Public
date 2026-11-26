import Foundation
import PublishingCoreSupport

/// A bounded, read-only view of the RSS cache for consumers that must not
/// bootstrap, migrate, or mutate the reader database.
public struct RSSReaderReadAccess: Sendable {
  public enum ParameterError: Error, Equatable, LocalizedError, Sendable {
    case invalidLimit(Int)
    case invalidOffset(Int)

    public var errorDescription: String? {
      switch self {
      case .invalidLimit(let value):
        return CoreL10n.format("RSS 只读查询的 limit 必须在 1 到 100 之间（收到 %lld）。", Int64(value))
      case .invalidOffset(let value):
        return CoreL10n.format("RSS 只读查询的 offset 不能为负数（收到 %lld）。", Int64(value))
      }
    }
  }

  private let database: RSSReaderDatabase

  /// Opens an existing schema-8 RSS cache without creating or migrating it.
  public init(databaseURL: URL) throws {
    database = try RSSReaderDatabase(readOnlyFileURL: databaseURL)
  }

  public func feeds() throws -> [RSSFeed] {
    try database.feeds()
  }

  /// Returns bounded article headers while preserving the database's stored
  /// read/star state. Search is evaluated by the maintained SQLite FTS index.
  public func articles(
    feedID: UUID? = nil,
    search: String = "",
    unreadOnly: Bool = false,
    limit: Int = 50,
    offset: Int = 0
  ) throws -> [RSSArticleHeader] {
    guard (1...100).contains(limit) else { throw ParameterError.invalidLimit(limit) }
    guard offset >= 0 else { throw ParameterError.invalidOffset(offset) }
    let scope: RSSArticleScope = feedID.map(RSSArticleScope.feed) ?? .all
    return try database.articleHeaders(
      for: scope,
      searchText: search,
      unreadOnly: unreadOnly,
      limit: limit,
      offset: offset
    )
  }

  public func article(id: String) throws -> RSSArticle? {
    try database.article(id: id)
  }

  public func highlights(articleID: String? = nil) throws -> [RSSArticleHighlight] {
    try database.highlights(articleID: articleID)
  }

  public func aiSummary(articleID: String) throws -> RSSArticleAISummary? {
    try database.aiSummary(articleID: articleID)
  }

  /// Returns only a ready cache record whose source is still the article's
  /// current link. This method never performs extraction or network access.
  public func fullText(articleID: String) throws -> RSSArticleFullTextRecord? {
    guard let article = try database.article(id: articleID),
      let link = article.link,
      let record = try database.fullTextRecord(articleID: articleID),
      record.status == .ready,
      record.sourceURL == link
    else { return nil }
    return record
  }
}
