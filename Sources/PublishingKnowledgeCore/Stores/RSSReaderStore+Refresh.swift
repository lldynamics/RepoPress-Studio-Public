import Combine
import CryptoKit
import Foundation
import PublishingCoreSupport

extension RSSReaderStore {
  public func refreshAll(force: Bool = true) async {
    guard !feeds.isEmpty else {
      statusMessage = "还没有订阅，请先添加一个 RSS 或 Atom 地址。"
      return
    }
    await refreshFeeds(feeds, force: force, now: Date())
  }

  public func refreshFailedFeeds() async {
    let now = Date()
    let failedFeeds = feeds.filter { feed in
      switch feed.healthStatus(now: now) {
      case .failing, .backingOff:
        true
      case .never, .healthy:
        false
      }
    }
    guard !failedFeeds.isEmpty else {
      statusMessage = "没有需要重试的失败订阅。"
      return
    }
    await refreshFeeds(failedFeeds, force: true, now: Date())
  }

  public func refresh(feedID: UUID, force: Bool = true) async {
    guard let feed = feeds.first(where: { $0.id == feedID }) else { return }
    guard !refreshingFeedIDs.contains(feedID) else {
      lastRefreshSummary = RSSRefreshSummary(skippedCount: 1)
      statusMessage = "该订阅正在刷新。"
      return
    }
    await refreshFeeds([feed], force: force, now: Date())
  }

  public func refreshStaleFeeds(
    maxAge: TimeInterval = 30 * 60,
    now: Date = Date()
  ) async {
    // Let SwiftUI render the cached headers before an automatic refresh starts.
    // Entering RSS must remain useful even when several stale feeds need work.
    await Task.yield()
    guard !Task.isCancelled else { return }
    let threshold = max(0, maxAge)
    let staleFeeds = feeds.filter { feed in
      guard !feed.isPaused else { return false }
      let feedThreshold =
        feed.customRefreshIntervalMinutes.map { TimeInterval(max(1, $0) * 60) } ?? threshold
      guard let lastUpdatedAt = feed.lastUpdatedAt else { return true }
      return now.timeIntervalSince(lastUpdatedAt) >= feedThreshold
    }
    guard !staleFeeds.isEmpty else { return }
    await refreshFeeds(staleFeeds, force: false, now: now)
  }

  public func refreshStaleFeeds(
    staleAfter interval: TimeInterval,
    now: Date = Date()
  ) async {
    await refreshStaleFeeds(maxAge: interval, now: now)
  }

  public func startBackgroundRefresh(interval: TimeInterval = 30 * 60) {
    let normalizedInterval = max(60, interval)

    // Re-starting with a different interval is an explicit reconfiguration,
    // not a no-op. This is used by the app-wide RSS settings and also keeps
    // retry scheduling aligned with the currently selected cadence.
    if backgroundRefreshTimer != nil {
      guard backgroundRefreshInterval != normalizedInterval else { return }
      stopBackgroundRefresh()
    }

    backgroundRefreshInterval = normalizedInterval
    runAutomaticMaintenanceIfNeeded()
    let timer = Timer(timeInterval: normalizedInterval, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.refreshStaleFeeds(maxAge: normalizedInterval)
        self.runAutomaticMaintenanceIfNeeded()
      }
    }
    backgroundRefreshTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    rescheduleRetryTimer()
  }

  /// Applies the persisted app-wide RSS automation policy to this store.
  /// Manual refresh APIs do not call this method and remain available while
  /// automatic refresh is disabled.
  public func configureBackgroundRefresh(enabled: Bool, interval: TimeInterval) {
    if enabled {
      startBackgroundRefresh(interval: interval)
    } else {
      stopBackgroundRefresh()
    }
  }

  /// Read-only diagnostics for settings/tests without exposing the timer
  /// implementation itself.
  public var configuredBackgroundRefreshInterval: TimeInterval? {
    backgroundRefreshInterval
  }

  public var isBackgroundRefreshRunning: Bool {
    backgroundRefreshTimer != nil
  }

  public func stopBackgroundRefresh() {
    backgroundRefreshTimer?.invalidate()
    backgroundRefreshTimer = nil
    retryTimer?.invalidate()
    retryTimer = nil
    backgroundRefreshInterval = nil
  }

  func merge(_ parsedArticles: [RSSParsedArticle], into feed: RSSFeed) {
    guard requireCompleteArticleIndex() else { return }
    do {
      let result = try prepareRefreshMerge(parsedArticles, into: feed, now: Date())
      try database?.upsertFeedAndArticles(feed, articles: result.articlesToUpsert)
      let updatedLegacyArticles = mergingLegacyArticles(
        legacyArticles,
        changedArticles: result.articlesToUpsert
      )
      try persistLegacySnapshotIfNeeded(
        feeds: feeds,
        articles: updatedLegacyArticles,
        highlights: result.highlights
      )
      articleHeaders = result.headers
      self.legacyArticles = updatedLegacyArticles
      highlights = result.highlights
      invalidatePayloads(for: result.articlesToUpsert.map(\.id))
      lastError = nil
      bumpMutationRevision()
    } catch {
      lastError = error.localizedDescription
    }
  }

  func refreshFeeds(_ targetFeeds: [RSSFeed], force: Bool, now: Date) async {
    // Merge and collision resolution need the complete current ID/link index.
    // Finish a bounded bootstrap before touching the article hot path; the
    // initial window remains available to the UI while this utility read runs.
    await loadRemainingArticleHeadersIfNeeded()
    guard requireCompleteArticleIndex() else {
      lastRefreshSummary = RSSRefreshSummary(failureCount: targetFeeds.count)
      return
    }
    lastRefreshSummary = nil
    statusMessage = nil
    lastError = nil
    let requests = targetFeeds.compactMap { feed -> RefreshRequest? in
      guard !refreshingFeedIDs.contains(feed.id),
        isEligibleForRefresh(feed, force: force, now: now)
      else { return nil }
      return RefreshRequest(
        feedID: feed.id,
        url: feed.url,
        etag: feed.etag,
        lastModified: feed.lastModified,
        startedAt: now
      )
    }
    let initiallySkippedCount = targetFeeds.count - requests.count
    let outcomes = await refreshRequests(requests)
    let successCount = outcomes.filter(\.succeeded).count
    let outcomeSkippedCount = outcomes.filter(\.skipped).count
    let failureCount = outcomes.filter { !$0.succeeded && !$0.skipped }.count
    let skippedCount = initiallySkippedCount + outcomeSkippedCount
    lastRefreshSummary = RSSRefreshSummary(
      successCount: successCount,
      failureCount: failureCount,
      skippedCount: skippedCount
    )
    statusMessage = lastRefreshSummary?.statusText
    if skippedCount > 0, !force {
      statusMessage = "\(statusMessage ?? "")；\(skippedCount) 个订阅尚未到刷新时间或需要处理。"
    }
    let errors = outcomes.compactMap(\.message).filter { !$0.isEmpty }
    lastError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    rescheduleRetryTimer()
  }

  func isEligibleForRefresh(_ feed: RSSFeed, force: Bool, now: Date) -> Bool {
    guard !force else { return true }
    guard !feed.isPaused else { return false }
    if let issue = feed.lastIssue {
      switch issue.retryStrategy {
      case .automatic:
        return feed.nextRetryAt == nil || feed.nextRetryAt! <= now
      case .afterDate:
        return (feed.nextRetryAt ?? issue.retryAt).map { $0 <= now } ?? true
      case .manual, .requiresAction, .none:
        return false
      }
    }
    return feed.nextRetryAt == nil || feed.nextRetryAt! <= now
  }

  func refreshRequests(_ requests: [RefreshRequest]) async -> [RefreshOutcome] {
    guard !requests.isEmpty else { return [] }
    for request in requests {
      paginationRequests.removeValue(forKey: request.feedID)
    }
    refreshingFeedIDs.formUnion(requests.map(\.feedID))
    isRefreshing = !refreshingFeedIDs.isEmpty
    defer {
      refreshingFeedIDs.subtract(requests.map(\.feedID))
      isRefreshing = !refreshingFeedIDs.isEmpty
    }

    let concurrencyLimit = min(Self.maximumRefreshConcurrency, requests.count)
    var outcomesByFeedID: [UUID: RefreshOutcome] = [:]
    await withTaskGroup(of: RefreshFetchOutcome.self) { group in
      var nextIndex = 0
      func addNextRequest() {
        guard nextIndex < requests.count else { return }
        let request = requests[nextIndex]
        nextIndex += 1
        let fetchOperation = self.fetchOperation
        group.addTask {
          do {
            let result = try await fetchOperation(request.url, request.etag, request.lastModified)
            return RefreshFetchOutcome(request: request, result: result, issue: nil)
          } catch {
            return RefreshFetchOutcome(
              request: request,
              result: nil,
              issue: RSSFeedIssue.from(error: error)
            )
          }
        }
      }

      for _ in 0..<concurrencyLimit { addNextRequest() }
      while let fetchOutcome = await group.next() {
        // Fetch completion order is intentionally decoupled from merge order.
        // `apply` snapshots current actor state, then performs payload reads,
        // merge planning and SQLite persistence on a detached utility task.
        outcomesByFeedID[fetchOutcome.request.feedID] = await apply(fetchOutcome)
        addNextRequest()
      }
    }
    // Keep status/error aggregation deterministic even when network responses
    // complete in a different order from the request list.
    return requests.compactMap { outcomesByFeedID[$0.feedID] }
  }

  func apply(_ fetchOutcome: RefreshFetchOutcome) async -> RefreshOutcome {
    guard !Task.isCancelled else {
      return RefreshOutcome(succeeded: false, skipped: true, message: nil, issue: nil)
    }
    guard let feedIndex = feeds.firstIndex(where: { $0.id == fetchOutcome.request.feedID }) else {
      return RefreshOutcome(succeeded: false, skipped: true, message: nil, issue: nil)
    }
    guard feeds[feedIndex].url == fetchOutcome.request.url else {
      return RefreshOutcome(succeeded: false, skipped: true, message: nil, issue: nil)
    }
    let feed = feeds[feedIndex]
    let baseHeaders = articleHeaders
    let baseRevision = mutationRevision
    let baseHighlights = highlights
    let legacyArticles = database == nil ? self.legacyArticles : []
    let automationRulesSnapshot = governanceState.automationRules
    let database = self.database
    let feedBodyOfflineCacheEnabled = self.feedBodyOfflineCacheEnabled
    let beforePersistenceHook = self.refreshWorkerBeforePersistenceHook
    let workerTask = Task.detached(priority: .utility) {
      await RSSRefreshWorker.run(
        request: fetchOutcome.request,
        feed: feed,
        fetchOutcome: fetchOutcome,
        baseHeaders: baseHeaders,
        baseHighlights: baseHighlights,
        legacyArticles: legacyArticles,
        automationRules: automationRulesSnapshot,
        feedBodyOfflineCacheEnabled: feedBodyOfflineCacheEnabled,
        database: database,
        beforePersistenceHook: beforePersistenceHook
      )
    }
    let workerResult = await withTaskCancellationHandler {
      await workerTask.value
    } onCancel: {
      workerTask.cancel()
    }
    if workerResult.succeeded, database != nil {
      await refreshWorkerAfterPersistenceHook?()
    }
    lastRefreshWorkRanOffMainActor = workerResult.didExecuteOffMainActor

    // The conditional SQLite write already rejected a deleted or URL-changed
    // feed. Re-check the observable source of truth before publishing the
    // detached plan, so an old response cannot resurrect UI state either.
    guard let currentFeedIndex = feeds.firstIndex(where: { $0.id == feed.id }),
      feeds[currentFeedIndex].url == fetchOutcome.request.url
    else {
      return RefreshOutcome(succeeded: false, skipped: true, message: nil, issue: nil)
    }
    if !workerResult.persisted, workerResult.persistenceError == nil {
      return RefreshOutcome(
        succeeded: false,
        skipped: true,
        message: nil,
        issue: workerResult.issue
      )
    }

    // A committed SQLite result still needs to be published if cancellation arrives afterward.
    guard !Task.isCancelled || (database != nil && workerResult.succeeded) else {
      return RefreshOutcome(
        succeeded: false, skipped: true, message: nil, issue: workerResult.issue)
    }

    let currentFeed = feeds[currentFeedIndex]
    if workerResult.succeeded, let fetchResult = fetchOutcome.result {
      let refreshedFeed: RSSFeed
      let merge = workerResult.mergeResult
      let articlesToUpsert: [RSSArticle]
      do {
        if let database {
          if mutationRevision != baseRevision {
            guard let persistedFeed = try database.feed(id: feed.id),
              persistedFeed.url == fetchOutcome.request.url
            else {
              return RefreshOutcome(succeeded: false, skipped: true, message: nil, issue: nil)
            }
            refreshedFeed = persistedFeed
          } else {
            refreshedFeed = workerResult.updatedFeed
          }
        } else {
          refreshedFeed = RSSRefreshWorker.successfulFeed(
            currentFeed,
            result: fetchResult,
            startedAt: fetchOutcome.request.startedAt,
            completedAt: workerResult.updatedFeed.lastUpdatedAt ?? Date()
          )
        }
        articlesToUpsert = try currentRefreshArticles(merge, baseRevision: baseRevision)
      } catch {
        return RefreshOutcome(
          succeeded: false, skipped: false, message: error.localizedDescription,
          issue: RSSReaderError.persistence(error.localizedDescription).asFeedIssue()
        )
      }
      var updatedFeeds = feeds
      updatedFeeds[currentFeedIndex] = refreshedFeed
      let updatedHeaders =
        merge?.mergingHeaders(into: articleHeaders, articles: articlesToUpsert)
        ?? articleHeaders
      let updatedLegacyArticles = mergingLegacyArticles(
        self.legacyArticles, changedArticles: articlesToUpsert)
      let insertedIDs = (merge?.newlyInsertedArticleIDs ?? []).intersection(
        articlesToUpsert.map(\.id))
      do {
        try persistLegacySnapshotIfNeeded(
          feeds: updatedFeeds,
          articles: updatedLegacyArticles,
          highlights: highlights
        )
      } catch {
        return RefreshOutcome(
          succeeded: false,
          skipped: false,
          message:
            "\(refreshedFeed.displayTitle)：无法保存刷新结果：\(error.localizedDescription)",
          issue: RSSReaderError.persistence(error.localizedDescription).asFeedIssue()
        )
      }
      feeds = updatedFeeds
      articleHeaders = updatedHeaders
      self.legacyArticles = updatedLegacyArticles
      invalidatePayloads(for: articlesToUpsert.map(\.id))
      emitImportantNotificationEventsIfNeeded(
        workerResult.notificationEvents.filter { insertedIDs.contains($0.articleID) }
      )
      lastError = nil
      bumpMutationRevision()
      schedulePostRefreshEnrichment(
        for: refreshedFeed,
        articlesToUpsert: articlesToUpsert,
        newlyInsertedIDs: insertedIDs
      )
      return RefreshOutcome(succeeded: true, skipped: false, message: nil, issue: nil)
    }

    if workerResult.skipped || workerResult.issue?.category == .cancelled {
      return RefreshOutcome(
        succeeded: false,
        skipped: true,
        message: nil,
        issue: workerResult.issue
      )
    }
    let issue =
      workerResult.issue
      ?? RSSFeedIssue(
        stage: .transport,
        category: .unknown,
        retryStrategy: .automatic,
        userMessage: "订阅读取暂时失败，请稍后重试。"
      )
    var updatedFeeds = feeds
    var failedFeed = currentFeed
    failedFeed.lastError = workerResult.updatedFeed.lastError
    failedFeed.lastIssue = workerResult.updatedFeed.lastIssue
    failedFeed.lastRefreshAttemptAt = workerResult.updatedFeed.lastRefreshAttemptAt
    failedFeed.lastRefreshDuration = workerResult.updatedFeed.lastRefreshDuration
    failedFeed.refreshFailureCount = workerResult.updatedFeed.refreshFailureCount
    failedFeed.nextRetryAt = workerResult.updatedFeed.nextRetryAt
    updatedFeeds[currentFeedIndex] = failedFeed
    do {
      try persistLegacySnapshotIfNeeded(
        feeds: updatedFeeds,
        articles: legacyArticles,
        highlights: highlights
      )
    } catch {
      return RefreshOutcome(
        succeeded: false,
        skipped: false,
        message: "\(issue.userMessage)；同时无法保存错误状态：\(error.localizedDescription)",
        issue: RSSReaderError.persistence(error.localizedDescription).asFeedIssue()
      )
    }
    feeds = updatedFeeds
    bumpMutationRevision()
    let message: String
    if let persistenceError = workerResult.persistenceError {
      message =
        "\(failedFeed.displayTitle)：\(issue.userMessage)；同时无法保存错误状态：\(persistenceError)"
    } else {
      message = "\(failedFeed.displayTitle)：\(issue.userMessage)"
    }
    return RefreshOutcome(
      succeeded: false,
      skipped: false,
      message: message,
      issue: issue
    )
  }

  private func currentRefreshArticles(
    _ merge: RSSRefreshMergeResult?,
    baseRevision: UInt64
  ) throws -> [RSSArticle] {
    guard let merge, !merge.articlesToUpsert.isEmpty else { return [] }
    guard mutationRevision != baseRevision else { return merge.articlesToUpsert }
    let ids = Set(merge.articlesToUpsert.map(\.id))
    let currentHeaders = Dictionary(
      articleHeaders.lazy.filter { ids.contains($0.id) }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    // New articles have no visible header before publication. A prune may have already
    // deleted some of those rows after SQLite committed, so verify the remaining IDs.
    let missingNewIDs = merge.newlyInsertedArticleIDs.subtracting(currentHeaders.keys)
    let survivingNewIDs = try database?.existingArticleIDs(missingNewIDs) ?? missingNewIDs
    return merge.articlesToUpsert.compactMap { incoming in
      guard let header = currentHeaders[incoming.id] else {
        return survivingNewIDs.contains(incoming.id) ? incoming : nil
      }
      var article = incoming
      article.readAt = header.readAt
      article.isStarred = header.isStarred
      article.tags = header.tags
      return article
    }
  }

  private func schedulePostRefreshEnrichment(
    for feed: RSSFeed,
    articlesToUpsert: [RSSArticle],
    newlyInsertedIDs: Set<String>
  ) {
    let shouldPrefetchFullText = feed.autoFullTextOverride ?? isOfflineCacheFullTextEnabled
    if shouldPrefetchFullText && !articlesToUpsert.isEmpty {
      let candidateIDs = articlesToUpsert.map(\.id)
      Task(priority: .utility) { [weak self] in
        await self?.prefetchFullTextForOfflineCache(articleIDs: candidateIDs)
      }
    }
    let remoteImagesEnabled =
      userDefaults.object(forKey: Self.remoteImagesDefaultsKey) as? Bool ?? false
    if remoteImagesEnabled && !newlyInsertedIDs.isEmpty {
      let mediaArticleIDs = Array(newlyInsertedIDs.prefix(10))
      Task(priority: .utility) { [weak self] in
        for articleID in mediaArticleIDs {
          await self?.cacheInlineMediaIfNeeded(for: articleID)
        }
      }
    }
    if cachedFaviconURL(for: feed.id) == nil {
      Task(priority: .utility) { [weak self] in
        await self?.refreshFavicons(for: [feed.id])
      }
    }
  }

  func prepareRefreshMerge(
    _ parsedArticles: [RSSParsedArticle],
    into feed: RSSFeed,
    now: Date
  ) throws -> RSSRefreshMergeResult {
    let resolved = RSSRefreshMergeSupport.resolvedArticles(
      parsedArticles, feedID: feed.id, baseHeaders: articleHeaders
    )
    let payloads = try RSSRefreshMergeSupport.existingPayloads(
      ids: Set(resolved.map(\.id)), legacyArticles: legacyArticles, database: database
    )
    return RSSRefreshMergeSupport.mergedContent(
      resolved, into: feed, baseHeaders: articleHeaders, existingPayloads: payloads,
      baseHighlights: highlights, feedBodyOfflineCacheEnabled: feedBodyOfflineCacheEnabled,
      now: now
    )
  }
}
