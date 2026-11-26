import Combine
import Foundation
import PublishingCoreSupport

public struct RSSReaderSnapshot: Codable, Sendable {
  public static let currentSchemaVersion = 5

  public var schemaVersion: Int
  public var feeds: [RSSFeed]
  public var articles: [RSSArticle]
  public var highlights: [RSSArticleHighlight]
  public var mediaAssets: [RSSMediaAsset]
  public var smartViews: [RSSSmartView]
  public var automationRules: [RSSAutomationRule]
  public var aiSummaries: [RSSArticleAISummary]

  public init(
    schemaVersion: Int = RSSReaderSnapshot.currentSchemaVersion,
    feeds: [RSSFeed] = [],
    articles: [RSSArticle] = [],
    highlights: [RSSArticleHighlight] = [],
    mediaAssets: [RSSMediaAsset] = [],
    smartViews: [RSSSmartView] = [],
    automationRules: [RSSAutomationRule] = [],
    aiSummaries: [RSSArticleAISummary] = []
  ) {
    self.schemaVersion = schemaVersion
    self.feeds = feeds
    self.articles = articles
    self.highlights = highlights
    self.mediaAssets = mediaAssets
    self.smartViews = smartViews
    self.automationRules = automationRules
    self.aiSummaries = aiSummaries
  }

  enum CodingKeys: String, CodingKey {
    case schemaVersion
    case feeds
    case articles
    case highlights
    case mediaAssets
    case smartViews
    case automationRules
    case aiSummaries
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      schemaVersion: try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1,
      feeds: try container.decodeIfPresent([RSSFeed].self, forKey: .feeds) ?? [],
      articles: try container.decodeIfPresent([RSSArticle].self, forKey: .articles) ?? [],
      highlights: try container.decodeIfPresent([RSSArticleHighlight].self, forKey: .highlights)
        ?? [],
      mediaAssets: try container.decodeIfPresent([RSSMediaAsset].self, forKey: .mediaAssets)
        ?? [],
      smartViews: try container.decodeIfPresent([RSSSmartView].self, forKey: .smartViews) ?? [],
      automationRules: try container.decodeIfPresent(
        [RSSAutomationRule].self, forKey: .automationRules) ?? [],
      aiSummaries: try container.decodeIfPresent([RSSArticleAISummary].self, forKey: .aiSummaries)
        ?? []
    )
  }
}

extension RSSReaderStore {
  @discardableResult
  func load() -> Bool {
    paginationRequests.removeAll()
    invalidateInlineMedia(for: mediaTaskState.articleTasks.keys)
    if let database {
      do {
        if try database.isEmpty, fileManager.fileExists(atPath: legacyURL.path) {
          let snapshot = try loadLegacySnapshot()
          try database.replaceSnapshot(snapshot)
          feeds = snapshot.feeds
          articleHeaders = snapshot.articles.map(RSSArticleHeader.init(article:))
          articleHeaderCount = articleHeaders.count
          articleHeadersAreComplete = true
          legacyArticles = []
          highlights = snapshot.highlights
          mediaAssets = snapshot.mediaAssets
          applyGovernanceSnapshotData(
            smartViews: snapshot.smartViews,
            automationRules: snapshot.automationRules,
            aiSummaries: snapshot.aiSummaries
          )
          statusMessage = "已将旧版 RSS 缓存迁移到 SQLite，原 JSON 已保留为备份。"
        } else {
          feeds = try database.feeds()
          articleHeaders = try database.articleHeaders()
          articleHeaderCount = articleHeaders.count
          articleHeadersAreComplete = true
          legacyArticles = []
          highlights = try database.highlights()
          mediaAssets = try database.mediaAssets()
          applyGovernanceSnapshotData(
            smartViews: try database.smartViews(),
            automationRules: try database.automationRules(),
            aiSummaries: try database.aiSummaries()
          )
        }
        refreshCachedFaviconMap()
        if lastError == nil { lastError = nil }
        return true
      } catch {
        self.database = nil
        self.payloadLoader = nil
        payloadCache.removeAll()
        for task in articleLoadTasks.values { task.cancel() }
        articleLoadTasks.removeAll()
        lastError = "RSS SQLite 缓存读取失败，将尝试兼容 JSON：\(error.localizedDescription)"
      }
    }
    return loadLegacyFallback()
  }

  func loadLegacyFallback() -> Bool {
    guard fileManager.fileExists(atPath: legacyURL.path) else { return false }
    do {
      let snapshot = try loadLegacySnapshot()
      feeds = snapshot.feeds
      legacyArticles = snapshot.articles
      articleHeaders = snapshot.articles.map(RSSArticleHeader.init(article:))
      articleHeaderCount = articleHeaders.count
      articleHeadersAreComplete = true
      highlights = snapshot.highlights
      mediaAssets = snapshot.mediaAssets
      applyGovernanceSnapshotData(
        smartViews: snapshot.smartViews,
        automationRules: snapshot.automationRules,
        aiSummaries: snapshot.aiSummaries
      )
      refreshCachedFaviconMap()
      return true
    } catch {
      lastError = "RSS 本地缓存读取失败：\(error.localizedDescription)"
      return false
    }
  }

  func applyGovernanceSnapshotData(
    smartViews: [RSSSmartView],
    automationRules: [RSSAutomationRule],
    aiSummaries: [RSSArticleAISummary]
  ) {
    governanceState.smartViews = RSSReaderBootstrap.mergedSmartViews(stored: smartViews)
    governanceState.automationRules = automationRules
    governanceState.aiSummariesByArticleID = Dictionary(
      aiSummaries.map { ($0.articleID, $0) },
      uniquingKeysWith: { _, latest in latest }
    )
  }

  func loadLegacySnapshot() throws -> RSSReaderSnapshot {
    let data = try Data(contentsOf: legacyURL)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let snapshot = try decoder.decode(RSSReaderSnapshot.self, from: data)
    guard snapshot.schemaVersion <= RSSReaderSnapshot.currentSchemaVersion else {
      throw RSSReaderError.persistence(CoreL10n.format("缓存版本 %d 高于当前支持版本", snapshot.schemaVersion))
    }
    return snapshot
  }

  func mergingLegacyArticles(
    _ baseArticles: [RSSArticle],
    changedArticles: [RSSArticle]
  ) -> [RSSArticle] {
    guard database == nil else { return [] }
    var articlesByID = Dictionary(
      baseArticles.map { ($0.id, $0) },
      uniquingKeysWith: { newer, _ in newer }
    )
    for article in changedArticles { articlesByID[article.id] = article }
    return articlesByID.values.sorted { lhs, rhs in
      let leftDate = lhs.publishedAt ?? lhs.fetchedAt
      let rightDate = rhs.publishedAt ?? rhs.fetchedAt
      if leftDate != rightDate { return leftDate > rightDate }
      return lhs.id < rhs.id
    }
  }

  func invalidatePayloads<S: Sequence>(for articleIDs: S) where S.Element == String {
    let ids = Set(articleIDs)
    guard !ids.isEmpty else { return }
    payloadCache.remove(ids: ids)
    for articleID in ids {
      articleLoadTasks.removeValue(forKey: articleID)?.cancel()
    }
  }

  func mutateLegacyAndCachedArticle(
    id: String,
    _ mutation: (inout RSSArticle) -> Void
  ) {
    if let index = legacyArticles.firstIndex(where: { $0.id == id }) {
      mutation(&legacyArticles[index])
    }
    mutateCachedArticle(id: id, mutation)
  }

  func mutateCachedArticle(
    id: String,
    _ mutation: (inout RSSArticle) -> Void
  ) {
    guard var article = payloadCache.article(id: id) else { return }
    mutation(&article)
    payloadCache.insert(article)
  }

  func loadFreshArticleAfterRevisionChange(id: String) async throws -> RSSArticle? {
    guard database != nil || payloadLoader != nil else { return nil }
    for _ in 0..<2 {
      guard let expectedHeader = articleHeader(id: id) else { return nil }
      let article = try await authoritativeArticle(id: id)
      guard var article else {
        return nil
      }
      guard let currentHeader = articleHeader(id: id) else { return nil }
      guard Self.persistedDatesMatch(currentHeader.fetchedAt, expectedHeader.fetchedAt) else {
        continue
      }
      guard Self.persistedDatesMatch(article.fetchedAt, currentHeader.fetchedAt) else {
        continue
      }
      article.apply(header: currentHeader)
      payloadCache.insert(article)
      return article
    }
    return nil
  }

  func authoritativeArticle(id: String) async throws -> RSSArticle? {
    if let database {
      return try database.article(id: id)
    }
    return try await payloadLoader?.article(id: id)
  }

  func runAutomaticMaintenanceIfNeeded(now: Date = Date()) {
    guard automaticPruningEnabled else { return }
    if let lastRun = userDefaults.object(forKey: Self.lastPruneDateDefaultsKey) as? Date,
      now.timeIntervalSince(lastRun) < 24 * 60 * 60
    {
      return
    }
    _ = pruneReadArticles(olderThanDays: retentionDays, now: now)
  }

  func validateFeedURL(_ url: URL) throws {
    do {
      _ = try RSSNetworkURLPolicy.syntacticallyValidatedURL(
        url,
        allowsPrivateNetworkAccess: privateNetworkAccessEnabled
      )
    } catch let error as RSSReaderError {
      throw error
    } catch {
      throw RSSReaderError.invalidFeedURL
    }
  }

  static func normalizedRetentionDays(_ value: Int) -> Int {
    min(3_650, max(1, value))
  }

  func rescheduleRetryTimer() {
    retryTimer?.invalidate()
    retryTimer = nil
    guard backgroundRefreshInterval != nil,
      let scheduledAt = feeds.compactMap({ feed -> Date? in
        guard !feed.isPaused,
          !refreshingFeedIDs.contains(feed.id),
          feed.lastIssue?.shouldRetryAutomatically == true
        else { return nil }
        return feed.nextRetryAt ?? feed.lastIssue?.retryAt
      }).min()
    else { return }

    let timer = Timer(
      timeInterval: max(0.1, scheduledAt.timeIntervalSinceNow),
      repeats: false
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.retryTimer = nil
        let now = Date()
        let dueFeeds = self.feeds.filter { feed in
          guard !feed.isPaused,
            !self.refreshingFeedIDs.contains(feed.id),
            feed.lastIssue?.shouldRetryAutomatically == true,
            let retryAt = feed.nextRetryAt ?? feed.lastIssue?.retryAt
          else { return false }
          return retryAt <= now
        }
        guard !dueFeeds.isEmpty else {
          self.rescheduleRetryTimer()
          return
        }
        await self.refreshFeeds(dueFeeds, force: false, now: now)
      }
    }
    retryTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func persistLegacyIfNeeded() throws {
    try persistLegacySnapshotIfNeeded(
      feeds: feeds,
      articles: legacyArticles,
      highlights: highlights,
      mediaAssets: mediaAssets
    )
  }

  func persistLegacySnapshotIfNeeded(
    feeds: [RSSFeed],
    articles: [RSSArticle],
    highlights: [RSSArticleHighlight],
    mediaAssets: [RSSMediaAsset]? = nil
  ) throws {
    guard database == nil else { return }
    try saveLegacy(
      RSSReaderSnapshot(
        feeds: feeds,
        articles: articles,
        highlights: highlights,
        mediaAssets: mediaAssets ?? self.mediaAssets,
        smartViews: governanceState.smartViews,
        automationRules: governanceState.automationRules,
        aiSummaries: Array(governanceState.aiSummariesByArticleID.values)
      )
    )
  }

  func saveLegacy(_ snapshot: RSSReaderSnapshot) throws {
    do {
      try fileManager.createDirectory(
        at: legacyURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      let data = try encoder.encode(snapshot)
      try data.write(to: legacyURL, options: .atomic)
    } catch {
      throw RSSReaderError.persistence(error.localizedDescription)
    }
  }

  func clearBatchReadUndo() {
    lastBatchReadSnapshot = nil
    canUndoLastBatchRead = false
  }

  /// Mutations that derive their target set from the in-memory headers must
  /// not run against a bounded bootstrap page. The launch coordinator waits
  /// for completion before exposing the UI; this guard also keeps direct
  /// callers fail-closed during the short bootstrap window.
  @discardableResult
  func requireCompleteArticleIndex() -> Bool {
    guard articleHeadersAreComplete else {
      statusMessage = "RSS 文章索引仍在加载，请稍后重试。"
      return false
    }
    return true
  }

  func bumpMutationRevision() {
    if articleHeadersAreComplete {
      articleHeaderCount = articleHeaders.count
    }
    mutationRevision &+= 1
    writeSharedUnreadDigestSnapshot()
  }

  public func maintainDatabase() async {
    guard let database else { return }
    await Task.detached(priority: .utility) {
      do {
        try database.checkpointWAL(mode: .passive)
        try database.optimizeDatabase()
      } catch {
        // Passive database maintenance is best-effort.
      }
    }.value
  }
}

extension RSSArticle {
  func hasSameRemoteContent(as other: RSSArticle) -> Bool {
    id == other.id
      && feedID == other.feedID
      && title == other.title
      && link == other.link
      && coverURL == other.coverURL
      && author == other.author
      && publishedAt == other.publishedAt
      && summaryHTML == other.summaryHTML
      && contentHTML == other.contentHTML
      && enclosures == other.enclosures
  }
}
