import Foundation

actor RSSReaderNetworkAccessState {
  var value: Bool

  init(_ value: Bool) {
    self.value = value
  }

  func get() -> Bool {
    value
  }

  func set(_ value: Bool) {
    self.value = value
  }
}

struct RSSArticlePayloadLRU {
  let capacity: Int
  var articlesByID: [String: RSSArticle] = [:]
  var idsByRecency: [String] = []

  init(capacity: Int) {
    self.capacity = max(1, capacity)
  }

  var count: Int { articlesByID.count }
  var cachedIDs: Set<String> { Set(articlesByID.keys) }

  mutating func article(id: String) -> RSSArticle? {
    guard let article = articlesByID[id] else { return nil }
    markRecentlyUsed(id)
    return article
  }

  mutating func insert(_ article: RSSArticle) {
    articlesByID[article.id] = article
    markRecentlyUsed(article.id)
    while articlesByID.count > capacity, let leastRecentID = idsByRecency.first {
      idsByRecency.removeFirst()
      articlesByID.removeValue(forKey: leastRecentID)
    }
  }

  mutating func remove(id: String) {
    articlesByID.removeValue(forKey: id)
    idsByRecency.removeAll { $0 == id }
  }

  mutating func remove(ids: Set<String>) {
    guard !ids.isEmpty else { return }
    for id in ids { articlesByID.removeValue(forKey: id) }
    idsByRecency.removeAll { ids.contains($0) }
  }

  mutating func removeAll() {
    articlesByID.removeAll(keepingCapacity: true)
    idsByRecency.removeAll(keepingCapacity: true)
  }

  private mutating func markRecentlyUsed(_ id: String) {
    idsByRecency.removeAll { $0 == id }
    idsByRecency.append(id)
  }
}

actor RSSArticlePayloadLoader {
  let databaseURL: URL
  var database: RSSReaderDatabase?

  init(databaseURL: URL) {
    self.databaseURL = databaseURL
  }

  func article(id: String) throws -> RSSArticle? {
    if database == nil {
      database = try RSSReaderDatabase(readOnlyFileURL: databaseURL)
    }
    return try database?.article(id: id)
  }
}

public struct RSSImportantArticleNotificationEvent: Equatable, Identifiable, Sendable {
  public let id: String
  public let feedID: UUID
  public let feedTitle: String
  public let articleID: String
  public let articleTitle: String
  public let reason: Reason

  public enum Reason: Equatable, Sendable {
    case vipFeed
    case automationRule
  }

  public init(
    feedID: UUID,
    feedTitle: String,
    articleID: String,
    articleTitle: String,
    reason: Reason
  ) {
    self.id = "\(articleID)|\(reason)"
    self.feedID = feedID
    self.feedTitle = feedTitle
    self.articleID = articleID
    self.articleTitle = articleTitle
    self.reason = reason
  }
}

public struct RSSReaderGovernanceState: Equatable, Sendable {
  public var smartViews: [RSSSmartView]
  public var automationRules: [RSSAutomationRule]
  public var aiSummariesByArticleID: [String: RSSArticleAISummary]
  public var faviconURLByFeedID: [UUID: URL]
  public var crossFeedDeduplicationEnabled: Bool
  public var vipNotificationsEnabled: Bool
  public var menuBarPeekEnabled: Bool
  public var recentNotificationEvents: [RSSImportantArticleNotificationEvent]

  public init(
    smartViews: [RSSSmartView] = RSSSmartView.builtInViews,
    automationRules: [RSSAutomationRule] = [],
    aiSummariesByArticleID: [String: RSSArticleAISummary] = [:],
    faviconURLByFeedID: [UUID: URL] = [:],
    crossFeedDeduplicationEnabled: Bool = false,
    vipNotificationsEnabled: Bool = true,
    menuBarPeekEnabled: Bool = false,
    recentNotificationEvents: [RSSImportantArticleNotificationEvent] = []
  ) {
    self.smartViews = smartViews
    self.automationRules = automationRules
    self.aiSummariesByArticleID = aiSummariesByArticleID
    self.faviconURLByFeedID = faviconURLByFeedID
    self.crossFeedDeduplicationEnabled = crossFeedDeduplicationEnabled
    self.vipNotificationsEnabled = vipNotificationsEnabled
    self.menuBarPeekEnabled = menuBarPeekEnabled
    self.recentNotificationEvents = recentNotificationEvents
  }
}

public struct RSSSharedUnreadDigestSnapshot: Codable, Equatable, Sendable {
  public struct Item: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var feedTitle: String
    public var publishedAt: Date?

    public init(id: String, title: String, feedTitle: String, publishedAt: Date?) {
      self.id = id
      self.title = title
      self.feedTitle = feedTitle
      self.publishedAt = publishedAt
    }
  }

  public var updatedAt: Date
  public var totalUnreadCount: Int
  public var topUnreadItems: [Item]

  public init(updatedAt: Date = Date(), totalUnreadCount: Int, topUnreadItems: [Item]) {
    self.updatedAt = updatedAt
    self.totalUnreadCount = max(0, totalUnreadCount)
    self.topUnreadItems = topUnreadItems
  }
}
