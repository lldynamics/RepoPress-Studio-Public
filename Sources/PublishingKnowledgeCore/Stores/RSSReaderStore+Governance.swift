import Darwin
import Foundation
import PublishingCoreSupport

public enum RSSRelativeReadDirection: Sendable {
  case before
  case after
}

extension RSSReaderStore {
  public var smartViews: [RSSSmartView] {
    governanceState.smartViews
  }

  public var automationRules: [RSSAutomationRule] {
    governanceState.automationRules
  }

  public var aiSummariesByArticleID: [String: RSSArticleAISummary] {
    governanceState.aiSummariesByArticleID
  }

  public var faviconURLByFeedID: [UUID: URL] {
    governanceState.faviconURLByFeedID
  }

  public var crossFeedDeduplicationEnabled: Bool {
    governanceState.crossFeedDeduplicationEnabled
  }

  public var vipNotificationsEnabled: Bool {
    governanceState.vipNotificationsEnabled
  }

  public var menuBarPeekEnabled: Bool {
    governanceState.menuBarPeekEnabled
  }

  public var recentNotificationEvents: [RSSImportantArticleNotificationEvent] {
    governanceState.recentNotificationEvents
  }

  public var availableFolders: [String] {
    Array(Set(feeds.compactMap(\.normalizedFolder)))
      .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  public func updateCrossFeedDeduplicationSettings(enabled: Bool) {
    governanceState.crossFeedDeduplicationEnabled = enabled
    userDefaults.set(enabled, forKey: Self.crossFeedDeduplicationDefaultsKey)
    bumpMutationRevision()
  }

  public func updateVIPNotificationsSettings(enabled: Bool) {
    governanceState.vipNotificationsEnabled = enabled
    userDefaults.set(enabled, forKey: Self.vipNotificationsDefaultsKey)
  }

  public func updateMenuBarPeekSettings(enabled: Bool) {
    governanceState.menuBarPeekEnabled = enabled
    userDefaults.set(enabled, forKey: Self.menuBarPeekDefaultsKey)
  }

  public func configureSharedDigestOutputURL(_ url: URL?) {
    sharedDigestDestinationURL = url
    writeSharedUnreadDigestSnapshot()
  }

  public func updateFeedMetadata(
    feedID: UUID,
    customTitle: String?,
    folder: String?,
    isPinned: Bool,
    isPaused: Bool,
    isMutedFromUnreadCounts: Bool,
    isVIP: Bool,
    autoFullTextOverride: Bool?,
    autoTranslateOverride: Bool?,
    customRefreshIntervalMinutes: Int?
  ) throws {
    guard let index = feeds.firstIndex(where: { $0.id == feedID }) else {
      throw RSSReaderError.persistence(CoreL10n.text("找不到要修改的订阅。"))
    }
    var updatedFeed = feeds[index]
    updatedFeed.customTitle =
      customTitle?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .nilIfEmpty
    updatedFeed.folder = folder?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    updatedFeed.isPinned = isPinned
    updatedFeed.isPaused = isPaused
    updatedFeed.isMutedFromUnreadCounts = isMutedFromUnreadCounts
    updatedFeed.isVIP = isVIP
    updatedFeed.autoFullTextOverride = autoFullTextOverride
    updatedFeed.autoTranslateOverride = autoTranslateOverride
    updatedFeed.customRefreshIntervalMinutes = customRefreshIntervalMinutes.flatMap {
      $0 > 0 ? $0 : nil
    }

    var updatedFeeds = feeds
    updatedFeeds[index] = updatedFeed
    try database?.updateFeedMetadata(updatedFeed)
    try persistLegacySnapshotIfNeeded(
      feeds: updatedFeeds,
      articles: legacyArticles,
      highlights: highlights
    )
    feeds = updatedFeeds
    lastError = nil
    bumpMutationRevision()
    rescheduleRetryTimer()
  }

  public func acceptPermanentRedirect(feedID: UUID) throws {
    guard let feed = feeds.first(where: { $0.id == feedID }),
      let redirectURL = feed.pendingPermanentRedirectURL
    else { return }
    try updateFeedURL(feedID: feedID, newURL: redirectURL)
    statusMessage = CoreL10n.format("已将订阅“%@”切换至永久新地址。", feed.displayTitle)
  }

  public func dismissPermanentRedirect(feedID: UUID) throws {
    guard let index = feeds.firstIndex(where: { $0.id == feedID }),
      feeds[index].pendingPermanentRedirectURL != nil
    else { return }
    var updatedFeed = feeds[index]
    updatedFeed.pendingPermanentRedirectURL = nil
    var updatedFeeds = feeds
    updatedFeeds[index] = updatedFeed
    try database?.dismissPermanentRedirect(feedID: feedID)
    try persistLegacySnapshotIfNeeded(
      feeds: updatedFeeds,
      articles: legacyArticles,
      highlights: highlights
    )
    feeds = updatedFeeds
    bumpMutationRevision()
  }

  @discardableResult
  public func loadNextFeedPage(feedID: UUID) async throws -> Int {
    await loadRemainingArticleHeadersIfNeeded()
    guard requireCompleteArticleIndex() else { return 0 }
    guard !Task.isCancelled, !refreshingFeedIDs.contains(feedID),
      paginationRequests[feedID] == nil,
      let initialFeed = feeds.first(where: { $0.id == feedID }),
      let nextPageURL = initialFeed.nextPageURL
    else { return 0 }

    try validateFeedURL(nextPageURL)
    let requestID = UUID()
    paginationRequests[feedID] = requestID
    defer {
      if paginationRequests[feedID] == requestID {
        paginationRequests.removeValue(forKey: feedID)
      }
    }
    let fetchResult: RSSFeedFetchResult
    do {
      fetchResult = try await fetchOperation(nextPageURL, nil, nil)
    } catch {
      guard !Task.isCancelled, paginationRequests[feedID] == requestID else { return 0 }
      throw error
    }

    guard !Task.isCancelled, paginationRequests[feedID] == requestID,
      let parsedFeed = fetchResult.parsedFeed,
      let currentIndex = feeds.firstIndex(where: { $0.id == feedID }),
      feeds[currentIndex].url == initialFeed.url,
      feeds[currentIndex].nextPageURL == nextPageURL
    else { return 0 }

    var updatedFeed = feeds[currentIndex]
    updatedFeed.nextPageURL = parsedFeed.nextPageURL == nextPageURL ? nil : parsedFeed.nextPageURL
    let now = Date()
    let rawMerge = try prepareRefreshMerge(parsedFeed.articles, into: updatedFeed, now: now)
    let evaluated = RSSRefreshWorker.applyAutomationToNewlyInserted(
      rawMerge,
      rules: automationRules,
      feed: updatedFeed,
      now: now
    )
    let merge: RSSRefreshMergeResult
    if let database {
      guard
        let (persistedFeed, persistedMerge) = try database.commitRefresh(
          feedID: feedID, expectedURL: updatedFeed.url, expectedNextPageURL: nextPageURL,
          prepare: { currentFeed in
            var pagedFeed = currentFeed
            pagedFeed.nextPageURL = updatedFeed.nextPageURL
            return (pagedFeed, evaluated.mergeResult)
          }
        ), let persistedMerge
      else { return 0 }
      updatedFeed = persistedFeed
      merge = persistedMerge
    } else {
      merge = evaluated.mergeResult
    }
    let articlesToUpsert = merge.articlesToUpsert
    var updatedFeeds = feeds
    updatedFeeds[currentIndex] = updatedFeed
    let updatedLegacyArticles = mergingLegacyArticles(
      legacyArticles,
      changedArticles: articlesToUpsert
    )
    try persistLegacySnapshotIfNeeded(
      feeds: updatedFeeds,
      articles: updatedLegacyArticles,
      highlights: highlights
    )

    feeds = updatedFeeds
    articleHeaders = merge.headers
    legacyArticles = updatedLegacyArticles
    invalidatePayloads(for: articlesToUpsert.map(\.id))
    emitImportantNotificationEventsIfNeeded(
      evaluated.notificationEvents.filter { merge.newlyInsertedArticleIDs.contains($0.articleID) }
    )
    lastError = nil
    bumpMutationRevision()
    return merge.newlyInsertedArticleIDs.count
  }

  @discardableResult
  public func markArticlesRead(
    relativeTo anchorArticleID: String,
    direction: RSSRelativeReadDirection,
    in orderedHeaders: [RSSArticleHeader],
    includeAnchor: Bool = false
  ) -> Int {
    guard requireCompleteArticleIndex() else { return 0 }
    guard let anchorIndex = orderedHeaders.firstIndex(where: { $0.id == anchorArticleID }) else {
      return 0
    }
    let anchor = orderedHeaders[anchorIndex]
    let anchorDate = anchor.publishedAt ?? anchor.fetchedAt
    var targetIDs = Set<String>()
    for (index, header) in orderedHeaders.enumerated() {
      if index == anchorIndex {
        if includeAnchor { targetIDs.insert(header.id) }
        continue
      }
      let headerDate = header.publishedAt ?? header.fetchedAt
      switch direction {
      case .before:
        if headerDate < anchorDate || (headerDate == anchorDate && index > anchorIndex) {
          targetIDs.insert(header.id)
        }
      case .after:
        if headerDate > anchorDate || (headerDate == anchorDate && index < anchorIndex) {
          targetIDs.insert(header.id)
        }
      }
    }
    return markAllRead(articleIDs: targetIDs)
  }

  nonisolated public static func canonicalArticleLinkKey(for url: URL) -> String {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
      return url.absoluteString
    }
    components.fragment = nil
    components.scheme = components.scheme?.lowercased()
    components.host = components.host?.lowercased()
    if let queryItems = components.queryItems {
      let ignoredKeys: Set<String> = [
        "fbclid", "gclid", "yclid", "mc_cid", "mc_eid", "ref", "source", "spm", "from", "share",
      ]
      let filtered = queryItems.filter { item in
        let lower = item.name.lowercased()
        return !lower.hasPrefix("utm_") && !ignoredKeys.contains(lower)
      }.sorted { lhs, rhs in
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return (lhs.value ?? "") < (rhs.value ?? "")
      }
      components.queryItems = filtered.isEmpty ? nil : filtered
    }
    if components.path.count > 1, components.path.hasSuffix("/") {
      components.path.removeLast()
    }
    return components.url?.absoluteString ?? url.absoluteString
  }

  nonisolated public static func deduplicatedHeaders(
    _ headers: [RSSArticleHeader]
  ) -> [RSSArticleHeader] {
    guard headers.count > 1 else { return headers }
    var bestIndexByKey: [String: Int] = [:]
    var keepFlags = Array(repeating: true, count: headers.count)
    for (index, header) in headers.enumerated() {
      guard let link = header.link else { continue }
      let key = canonicalArticleLinkKey(for: link)
      if let previousIndex = bestIndexByKey[key] {
        if !headers[previousIndex].isStarred && header.isStarred {
          keepFlags[previousIndex] = false
          bestIndexByKey[key] = index
        } else {
          keepFlags[index] = false
        }
      } else {
        bestIndexByKey[key] = index
      }
    }
    return zip(headers, keepFlags).compactMap { $0.1 ? $0.0 : nil }
  }

  public func deduplicatedHeaders(from headers: [RSSArticleHeader]) -> [RSSArticleHeader] {
    guard crossFeedDeduplicationEnabled else { return headers }
    return Self.deduplicatedHeaders(headers)
  }

  public func upsertSmartView(_ view: RSSSmartView) throws {
    try database?.upsertSmartView(view)
    var updated = governanceState.smartViews
    if let index = updated.firstIndex(where: { $0.id == view.id }) {
      updated[index] = view
    } else {
      updated.append(view)
    }
    governanceState.smartViews = RSSReaderBootstrap.mergedSmartViews(stored: updated)
    try persistLegacyIfNeeded()
    bumpMutationRevision()
  }

  public func deleteSmartView(id: UUID) throws {
    guard let existing = governanceState.smartViews.first(where: { $0.id == id }),
      !existing.isBuiltIn
    else { return }
    try database?.deleteSmartView(id: id)
    governanceState.smartViews.removeAll { $0.id == id }
    try persistLegacyIfNeeded()
    bumpMutationRevision()
  }

  public func upsertAutomationRule(_ rule: RSSAutomationRule) throws {
    try RSSAutomationRuleEngine.validateForSaving(rule)
    var normalized = rule
    normalized.updatedAt = Date()
    try database?.upsertAutomationRule(normalized)
    if let index = governanceState.automationRules.firstIndex(where: { $0.id == normalized.id }) {
      governanceState.automationRules[index] = normalized
    } else {
      governanceState.automationRules.append(normalized)
    }
    try persistLegacyIfNeeded()
    bumpMutationRevision()
  }

  public func deleteAutomationRule(id: UUID) throws {
    try database?.deleteAutomationRule(id: id)
    governanceState.automationRules.removeAll { $0.id == id }
    try persistLegacyIfNeeded()
    bumpMutationRevision()
  }

  @discardableResult
  public func applyAutomationRulesToExistingArticles() async throws -> Int {
    try await applyManualAutomationRules(hooks: .none)
  }

  public func saveAISummary(_ summary: RSSArticleAISummary) throws {
    try database?.upsertAISummary(summary)
    governanceState.aiSummariesByArticleID[summary.articleID] = summary
    try persistLegacyIfNeeded()
    bumpMutationRevision()
  }

  public func aiSummary(for articleID: String) -> RSSArticleAISummary? {
    governanceState.aiSummariesByArticleID[articleID]
  }

  public func topUnmutedUnreadHeaders(limit: Int) -> [RSSArticleHeader] {
    let boundedLimit = max(0, limit)
    guard boundedLimit > 0 else { return [] }
    if !articleHeadersAreComplete, let database {
      do {
        return try database.topUnmutedUnreadHeaders(limit: boundedLimit)
      } catch {
        // Fall through to in-memory headers when the archive read fails.
      }
    }
    let mutedFeedIDs = Set(feeds.filter(\.isMutedFromUnreadCounts).map(\.id))
    let unreadItems =
      articleHeaders
      .filter { !$0.isRead && !mutedFeedIDs.contains($0.feedID) }
      .sorted { lhs, rhs in
        let leftDate = lhs.publishedAt ?? lhs.fetchedAt
        let rightDate = rhs.publishedAt ?? rhs.fetchedAt
        if leftDate != rightDate { return leftDate > rightDate }
        return lhs.id < rhs.id
      }
    return Array(unreadItems.prefix(boundedLimit))
  }

  func writeSharedUnreadDigestSnapshot() {
    guard let destinationURL = sharedDigestDestinationURL else { return }
    let directoryURL = destinationURL.deletingLastPathComponent()
    let containerURL = directoryURL.deletingLastPathComponent()
    var containerInfo = stat()
    guard containerURL.path.withCString({ Darwin.lstat($0, &containerInfo) }) == 0,
      (containerInfo.st_mode & S_IFMT) == S_IFDIR,
      containerInfo.st_uid == Darwin.getuid()
    else { return }
    var directoryInfo = stat()
    if directoryURL.path.withCString({ Darwin.lstat($0, &directoryInfo) }) == 0 {
      guard (directoryInfo.st_mode & S_IFMT) == S_IFDIR, directoryInfo.st_uid == Darwin.getuid()
      else { return }
    }
    var fileInfo = stat()
    if destinationURL.path.withCString({ Darwin.lstat($0, &fileInfo) }) == 0 {
      guard (fileInfo.st_mode & S_IFMT) == S_IFREG, fileInfo.st_uid == Darwin.getuid() else {
        return
      }
    }
    let feedsByID = Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, $0) })
    let topUnread = topUnmutedUnreadHeaders(limit: 10)
    let snapshot = RSSSharedUnreadDigestSnapshot(
      totalUnreadCount: max(unreadCount, topUnread.count),
      topUnreadItems: topUnread.map { header in
        RSSSharedUnreadDigestSnapshot.Item(
          id: header.id,
          title: header.title,
          feedTitle: feedsByID[header.feedID]?.displayTitle ?? CoreL10n.text("未命名订阅"),
          publishedAt: header.publishedAt ?? header.fetchedAt
        )
      }
    )
    do {
      try fileManager.createDirectory(
        at: destinationURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = [.sortedKeys]
      let data = try encoder.encode(snapshot)
      try data.write(to: destinationURL, options: .atomic)
    } catch {
      // Shared unread snapshot for Shortcuts is advisory metadata.
    }
  }
}
