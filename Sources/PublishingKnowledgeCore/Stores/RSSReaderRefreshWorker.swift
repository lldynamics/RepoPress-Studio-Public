import Foundation
import PublishingCoreSupport

struct RSSRefreshWorkerResult: Sendable {
  let request: RSSReaderStore.RefreshRequest
  let updatedFeed: RSSFeed
  let mergeResult: RSSRefreshMergeResult?
  let notificationEvents: [RSSImportantArticleNotificationEvent]
  let succeeded: Bool
  let skipped: Bool
  let issue: RSSFeedIssue?
  let persistenceError: String?
  let persisted: Bool
  let didExecuteOffMainActor: Bool
}

private func rssRefreshIsMainThread() -> Bool {
  Thread.isMainThread
}

/// Performs payload reads, merge planning, rule application, and SQLite writes
/// away from the main actor. The conditional database commit prevents a removed
/// or URL-changed feed from being resurrected by an old network response.
enum RSSRefreshWorker {
  static func run(
    request: RSSReaderStore.RefreshRequest,
    feed: RSSFeed,
    fetchOutcome: RSSReaderStore.RefreshFetchOutcome,
    baseHeaders: [RSSArticleHeader],
    baseHighlights: [RSSArticleHighlight],
    legacyArticles: [RSSArticle],
    automationRules: [RSSAutomationRule],
    feedBodyOfflineCacheEnabled: Bool,
    database: RSSReaderDatabase?,
    beforePersistenceHook: (@Sendable () async -> Void)?
  ) async -> RSSRefreshWorkerResult {
    let didExecuteOffMainActor = !rssRefreshIsMainThread()
    guard !Task.isCancelled else {
      return cancelledResult(
        request: request,
        feed: feed,
        didExecuteOffMainActor: didExecuteOffMainActor
      )
    }
    guard let fetchResult = fetchOutcome.result else {
      let issue =
        fetchOutcome.issue
        ?? RSSFeedIssue(
          stage: .transport,
          category: .unknown,
          retryStrategy: .automatic,
          userMessage: "订阅读取暂时失败，请稍后重试。"
        )
      if issue.category == .cancelled {
        return cancelledResult(
          request: request, feed: feed, didExecuteOffMainActor: didExecuteOffMainActor)
      }
      return failureResult(
        request: request, feed: feed, database: database, issue: issue,
        didExecuteOffMainActor: didExecuteOffMainActor
      )
    }

    let completedAt = Date()
    do {
      let merge: RSSRefreshMergeResult?
      if let parsedFeed = fetchResult.parsedFeed {
        let resolved = RSSRefreshMergeSupport.resolvedArticles(
          parsedFeed.articles, feedID: feed.id, baseHeaders: baseHeaders
        )
        let payloads = try RSSRefreshMergeSupport.existingPayloads(
          ids: Set(resolved.map(\.id)), legacyArticles: legacyArticles, database: database
        )
        merge = RSSRefreshMergeSupport.mergedContent(
          resolved, into: feed, baseHeaders: baseHeaders, existingPayloads: payloads,
          baseHighlights: baseHighlights, feedBodyOfflineCacheEnabled: feedBodyOfflineCacheEnabled,
          now: completedAt
        )
      } else {
        merge = nil
      }

      await beforePersistenceHook?()
      try Task.checkCancellation()
      var notificationEvents: [RSSImportantArticleNotificationEvent] = []
      let prepare: (RSSFeed) throws -> (RSSFeed, RSSRefreshMergeResult?) = { currentFeed in
        try Task.checkCancellation()
        let updatedFeed = successfulFeed(
          currentFeed, result: fetchResult, startedAt: request.startedAt, completedAt: completedAt
        )
        guard let merge else { return (updatedFeed, nil) }
        let applied = try applyAutomationToNewlyInsertedCancellable(
          merge, rules: automationRules, feed: updatedFeed, now: completedAt
        )
        notificationEvents = applied.notificationEvents
        return (updatedFeed, applied.mergeResult)
      }
      let committed: (RSSFeed, RSSRefreshMergeResult?)?
      if let database {
        committed = try database.commitRefresh(
          feedID: feed.id, expectedURL: request.url, prepare: prepare
        )
      } else {
        committed = try prepare(feed)
      }
      return RSSRefreshWorkerResult(
        request: request,
        updatedFeed: committed?.0 ?? feed,
        mergeResult: committed?.1,
        notificationEvents: notificationEvents.filter {
          committed?.1?.newlyInsertedArticleIDs.contains($0.articleID) == true
        },
        succeeded: committed != nil,
        skipped: committed == nil,
        issue: nil,
        persistenceError: nil,
        persisted: committed != nil,
        didExecuteOffMainActor: didExecuteOffMainActor
      )
    } catch is CancellationError {
      return cancelledResult(
        request: request, feed: feed, didExecuteOffMainActor: didExecuteOffMainActor)
    } catch {
      return failureResult(
        request: request, feed: feed, database: database,
        issue: RSSReaderError.persistence(error.localizedDescription).asFeedIssue(),
        didExecuteOffMainActor: didExecuteOffMainActor
      )
    }
  }

  private static func failureResult(
    request: RSSReaderStore.RefreshRequest,
    feed: RSSFeed,
    database: RSSReaderDatabase?,
    issue: RSSFeedIssue,
    didExecuteOffMainActor: Bool
  ) -> RSSRefreshWorkerResult {
    let completedAt = Date()
    let failedFeed = failedFeed(
      feed, startedAt: request.startedAt, issue: issue, completedAt: completedAt)
    var persistedFeed = failedFeed
    var persisted = true
    var persistenceError: String?
    if let database {
      do {
        let committed = try database.commitRefresh(feedID: feed.id, expectedURL: request.url) {
          (
            self.failedFeed(
              $0, startedAt: request.startedAt, issue: issue, completedAt: completedAt), nil
          )
        }
        persisted = committed != nil
        persistedFeed = committed?.0 ?? failedFeed
      } catch {
        persisted = false
        persistenceError = error.localizedDescription
      }
    }
    return RSSRefreshWorkerResult(
      request: request,
      updatedFeed: persistedFeed,
      mergeResult: nil,
      notificationEvents: [],
      succeeded: false,
      skipped: !persisted && persistenceError == nil,
      issue: issue,
      persistenceError: persistenceError,
      persisted: persisted,
      didExecuteOffMainActor: didExecuteOffMainActor
    )
  }

  static func successfulFeed(
    _ feed: RSSFeed,
    result: RSSFeedFetchResult,
    startedAt: Date,
    completedAt: Date
  ) -> RSSFeed {
    var updatedFeed = feed
    updatedFeed.lastUpdatedAt = completedAt
    updatedFeed.lastRefreshAttemptAt = startedAt
    updatedFeed.lastRefreshDuration = max(0, completedAt.timeIntervalSince(startedAt))
    updatedFeed.refreshFailureCount = 0
    updatedFeed.nextRetryAt = nil
    updatedFeed.etag = result.etag
    updatedFeed.lastModified = result.lastModified
    updatedFeed.lastError = nil
    updatedFeed.lastIssue = nil
    updatedFeed.pendingPermanentRedirectURL =
      result.permanentRedirectURL ?? (result.notModified ? feed.pendingPermanentRedirectURL : nil)
    updatedFeed.siteURL = updatedFeed.siteURL ?? result.responseURL
    if let parsedFeed = result.parsedFeed {
      updatedFeed.title = parsedFeed.title.nilIfEmpty ?? updatedFeed.title
      updatedFeed.siteURL = parsedFeed.siteURL ?? updatedFeed.siteURL
      updatedFeed.iconURL = parsedFeed.iconURL ?? updatedFeed.iconURL
      updatedFeed.nextPageURL = parsedFeed.nextPageURL
    }
    return updatedFeed
  }

  static func applyAutomationToNewlyInserted(
    _ mergeResult: RSSRefreshMergeResult,
    rules: [RSSAutomationRule],
    feed: RSSFeed,
    now: Date
  ) -> (
    mergeResult: RSSRefreshMergeResult,
    notificationEvents: [RSSImportantArticleNotificationEvent]
  ) {
    let newlyInserted = mergeResult.articlesToUpsert.filter {
      mergeResult.newlyInsertedArticleIDs.contains($0.id)
    }
    guard !newlyInserted.isEmpty else {
      return (mergeResult, [])
    }
    let evaluation = RSSAutomationRuleEngine.applyRules(
      rules,
      to: newlyInserted,
      feed: feed,
      now: now
    )
    return finalizeAutomationMerge(mergeResult, evaluation: evaluation, feed: feed)
  }

  static func applyAutomationToNewlyInsertedCancellable(
    _ mergeResult: RSSRefreshMergeResult,
    rules: [RSSAutomationRule],
    feed: RSSFeed,
    now: Date
  ) throws -> (
    mergeResult: RSSRefreshMergeResult,
    notificationEvents: [RSSImportantArticleNotificationEvent]
  ) {
    let newlyInserted = mergeResult.articlesToUpsert.filter {
      mergeResult.newlyInsertedArticleIDs.contains($0.id)
    }
    guard !newlyInserted.isEmpty else {
      return (mergeResult, [])
    }
    let evaluation = try RSSAutomationRuleEngine.applyRulesCancellable(
      rules,
      to: newlyInserted,
      feed: feed,
      now: now
    )
    return finalizeAutomationMerge(mergeResult, evaluation: evaluation, feed: feed)
  }

  private static func finalizeAutomationMerge(
    _ mergeResult: RSSRefreshMergeResult,
    evaluation: RSSAutomationRuleEngine.EvaluationResult,
    feed: RSSFeed
  ) -> (
    mergeResult: RSSRefreshMergeResult,
    notificationEvents: [RSSImportantArticleNotificationEvent]
  ) {
    let updatedByID = Dictionary(
      evaluation.updatedArticles.map { ($0.id, $0) },
      uniquingKeysWith: { _, latest in latest }
    )
    let articlesToUpsert = mergeResult.articlesToUpsert.map { updatedByID[$0.id] ?? $0 }
    var eventsByArticleID: [String: RSSImportantArticleNotificationEvent] = [:]
    for article in evaluation.notifyArticles {
      eventsByArticleID[article.id] = RSSImportantArticleNotificationEvent(
        feedID: feed.id,
        feedTitle: feed.displayTitle,
        articleID: article.id,
        articleTitle: article.title,
        reason: .automationRule
      )
    }
    if feed.isVIP {
      for article in evaluation.updatedArticles where article.readAt == nil {
        if eventsByArticleID[article.id] == nil {
          eventsByArticleID[article.id] = RSSImportantArticleNotificationEvent(
            feedID: feed.id,
            feedTitle: feed.displayTitle,
            articleID: article.id,
            articleTitle: article.title,
            reason: .vipFeed
          )
        }
      }
    }

    let nextMerge = mergeResult.withChanges(
      articlesToUpsert, insertedIDs: mergeResult.newlyInsertedArticleIDs
    )
    return (nextMerge, Array(eventsByArticleID.values))
  }

  private static func cancelledResult(
    request: RSSReaderStore.RefreshRequest,
    feed: RSSFeed,
    didExecuteOffMainActor: Bool
  ) -> RSSRefreshWorkerResult {
    RSSRefreshWorkerResult(
      request: request,
      updatedFeed: feed,
      mergeResult: nil,
      notificationEvents: [],
      succeeded: false,
      skipped: true,
      issue: RSSFeedIssue.cancelled(),
      persistenceError: nil,
      persisted: true,
      didExecuteOffMainActor: didExecuteOffMainActor
    )
  }

  static func failedFeed(
    _ feed: RSSFeed,
    startedAt: Date,
    issue: RSSFeedIssue,
    completedAt: Date = Date()
  ) -> RSSFeed {
    var failedFeed = feed
    failedFeed.lastError = issue.userMessage
    failedFeed.lastIssue = issue
    failedFeed.lastRefreshAttemptAt = startedAt
    failedFeed.lastRefreshDuration = max(0, completedAt.timeIntervalSince(startedAt))
    failedFeed.refreshFailureCount += 1
    switch issue.retryStrategy {
    case .afterDate:
      failedFeed.nextRetryAt = issue.retryAt.map { max($0, completedAt) }
    case .automatic:
      let delay = min(
        6 * 60 * 60,
        60 * pow(2, Double(max(0, failedFeed.refreshFailureCount - 1)))
      )
      failedFeed.nextRetryAt = completedAt.addingTimeInterval(delay)
    case .manual, .requiresAction, .none:
      failedFeed.nextRetryAt = nil
    }
    return failedFeed
  }
}
