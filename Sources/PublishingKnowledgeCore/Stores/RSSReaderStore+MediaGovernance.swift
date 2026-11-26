import Foundation

@MainActor
final class RSSMediaTaskState {
  struct ArticleTask {
    let requestID: UUID
    let task: Task<Void, Never>
  }

  var articleTasks: [String: ArticleTask] = [:]
  var faviconTask: Task<Void, Never>?
}

extension RSSReaderStore {
  func invalidateInlineMedia(for articleIDs: some Sequence<String>) {
    for articleID in articleIDs {
      mediaTaskState.articleTasks.removeValue(forKey: articleID)?.task.cancel()
    }
  }

  var faviconRefreshTask: Task<Void, Never>? {
    get { mediaTaskState.faviconTask }
    set { mediaTaskState.faviconTask = newValue }
  }

  public var mediaCacheDirectoryURL: URL {
    Self.mediaCacheDirectoryURL(for: fileURL)
  }

  public func cachedAssets(for articleID: String) -> [RSSMediaAsset] {
    mediaAssets.filter { asset in
      asset.articleID == articleID
        && RSSArticleMediaCacheService.isUsableCachedImage(
          at: asset.localURL(in: mediaCacheDirectoryURL), contentType: asset.contentType,
          fileManager: fileManager
        )
    }
  }

  public func cachedFaviconURL(for feedID: UUID) -> URL? {
    if let cached = governanceState.faviconURLByFeedID[feedID],
      RSSArticleMediaCacheService.isUsableCachedImage(at: cached, fileManager: fileManager)
    {
      return cached
    }
    return RSSArticleMediaCacheService.cachedFaviconURL(
      for: feedID,
      cacheDirectoryURL: mediaCacheDirectoryURL,
      fileManager: fileManager
    )
  }

  func refreshCachedFaviconMap() {
    var next: [UUID: URL] = [:]
    let cacheDir = mediaCacheDirectoryURL
    for feed in feeds {
      if let url = RSSArticleMediaCacheService.cachedFaviconURL(
        for: feed.id,
        cacheDirectoryURL: cacheDir,
        fileManager: fileManager
      ) {
        next[feed.id] = url
      }
    }
    governanceState.faviconURLByFeedID = next
  }

  @discardableResult
  public func cacheInlineMediaIfNeeded(
    for articleID: String,
    force: Bool = false
  ) async -> [RSSMediaAsset] {
    let remoteImagesAllowed =
      force || (userDefaults.object(forKey: Self.remoteImagesDefaultsKey) as? Bool ?? false)
    guard remoteImagesAllowed else { return cachedAssets(for: articleID) }

    if let existingTask = mediaTaskState.articleTasks[articleID] {
      await existingTask.task.value
      return cachedAssets(for: articleID)
    }

    let requestID = UUID()
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.mediaTaskState.articleTasks[articleID]?.requestID == requestID {
          self.mediaTaskState.articleTasks.removeValue(forKey: articleID)
        }
      }
      do {
        guard !Task.isCancelled, let article = try await self.loadArticle(id: articleID),
          !Task.isCancelled
        else { return }
        let existing = self.mediaAssets.filter { $0.articleID == articleID }
        let cacheDir = self.mediaCacheDirectoryURL
        let allowsPrivate = self.privateNetworkAccessEnabled
        let downloadOp = self.mediaDownloadOperation
        let pendingURLs = RSSArticleMediaCacheService.pendingInlineImageURLs(
          for: article,
          existingAssets: existing,
          cacheDirectoryURL: cacheDir,
          allowsPrivateNetworkAccess: allowsPrivate,
          fileManager: self.fileManager
        )
        guard !pendingURLs.isEmpty else { return }

        let downloads = await RSSArticleMediaCacheService.downloadInlineImages(
          urls: pendingURLs,
          articleID: articleID,
          allowsPrivateNetworkAccess: allowsPrivate,
          downloadOperation: downloadOp
        )
        guard !Task.isCancelled, !downloads.isEmpty,
          self.mediaTaskState.articleTasks[articleID]?.requestID == requestID,
          let currentHeader = self.articleHeader(id: articleID),
          currentHeader.feedID == article.feedID, currentHeader.link == article.link
        else { return }
        if self.database == nil {
          guard let current = self.legacyArticles.first(where: { $0.id == articleID }),
            RSSArticleMediaCacheService.hasSameInlineImageSource(current, as: article)
          else { return }
        }
        try self.publishInlineMedia(downloads, for: article, requestID: requestID)
      } catch {
        // Inline media caching is best-effort enrichment.
      }
    }
    mediaTaskState.articleTasks[articleID] = .init(requestID: requestID, task: task)
    await task.value
    return cachedAssets(for: articleID)
  }

  private func publishInlineMedia(
    _ downloads: [RSSArticleMediaCacheService.DownloadedInlineImage],
    for article: RSSArticle,
    requestID: UUID
  ) throws {
    let cacheDir = mediaCacheDirectoryURL
    var newlyDownloaded: [RSSMediaAsset] = []
    func prepareAssets() -> [RSSMediaAsset] {
      newlyDownloaded = RSSArticleMediaCacheService.persistDownloadedImages(
        downloads, cacheDirectoryURL: cacheDir, fileManager: fileManager, writeID: requestID
      )
      return newlyDownloaded
    }
    var published = false
    defer {
      if !published {
        // Only this request can have written these paths. An earlier cache
        // or a replacement task can safely keep using its own files.
        for asset in newlyDownloaded {
          try? fileManager.removeItem(at: asset.localURL(in: cacheDir))
        }
      }
    }
    if let database {
      try database.commitInlineMedia(for: article, prepareAssets: prepareAssets)
    } else {
      _ = prepareAssets()
    }
    guard !newlyDownloaded.isEmpty else { return }
    var byKey = Dictionary(
      mediaAssets.map { ($0.id, $0) },
      uniquingKeysWith: { _, latest in latest }
    )
    for asset in newlyDownloaded { byKey[asset.id] = asset }
    let updatedAssets = byKey.values.sorted { lhs, rhs in
      if lhs.archivedAt != rhs.archivedAt { return lhs.archivedAt > rhs.archivedAt }
      return lhs.id < rhs.id
    }
    try persistLegacySnapshotIfNeeded(
      feeds: feeds, articles: legacyArticles, highlights: highlights, mediaAssets: updatedAssets
    )
    published = true
    mediaAssets = updatedAssets
    bumpMutationRevision()
  }

  public func refreshFavicons(for feedIDs: [UUID]? = nil) async {
    // Serialize batches so concurrent refresh entrypoints share the same global upper bound.
    // Recheck the disk/memory cache after waiting; successful work is not downloaded twice.
    while let existing = faviconRefreshTask {
      await existing.value
      guard !Task.isCancelled else { return }
    }
    guard !Task.isCancelled else { return }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.faviconRefreshTask = nil }
      await self.performFaviconRefresh(for: feedIDs)
    }
    faviconRefreshTask = task
    await task.value
  }

  private func performFaviconRefresh(for feedIDs: [UUID]?) async {
    let targetIDSet = feedIDs.map(Set.init)
    let allowsPrivate = privateNetworkAccessEnabled
    let downloadOp = mediaDownloadOperation
    let cacheDir = mediaCacheDirectoryURL
    var candidateWork: [(feedID: UUID, candidates: [URL])] = []
    for feed in feeds {
      if let targetIDSet, !targetIDSet.contains(feed.id) { continue }
      guard cachedFaviconURL(for: feed.id) == nil else { continue }
      let candidates = RSSArticleMediaCacheService.faviconCandidates(
        for: feed,
        allowsPrivateNetworkAccess: allowsPrivate
      )
      if !candidates.isEmpty {
        candidateWork.append((feedID: feed.id, candidates: candidates))
      }
    }
    guard !candidateWork.isEmpty else { return }

    let downloadedPairs = await withTaskGroup(
      of: (UUID, RSSArticleMediaCacheService.DownloadedFavicon?).self
    ) { group in
      var nextIndex = 0
      func enqueue(_ work: (feedID: UUID, candidates: [URL])) {
        group.addTask {
          let result = await RSSArticleMediaCacheService.downloadFavicon(
            candidates: work.candidates,
            allowsPrivateNetworkAccess: allowsPrivate,
            downloadOperation: downloadOp
          )
          return (work.feedID, result)
        }
      }
      while nextIndex < min(4, candidateWork.count) {
        enqueue(candidateWork[nextIndex])
        nextIndex += 1
      }
      var collected: [(UUID, RSSArticleMediaCacheService.DownloadedFavicon)] = []
      while let (feedID, favicon) = await group.next() {
        if let favicon { collected.append((feedID, favicon)) }
        if nextIndex < candidateWork.count, !Task.isCancelled {
          enqueue(candidateWork[nextIndex])
          nextIndex += 1
        }
      }
      return collected
    }

    var savedAny = false
    for (feedID, downloaded) in downloadedPairs {
      if let fileURL = RSSArticleMediaCacheService.persistFavicon(
        downloaded,
        for: feedID,
        cacheDirectoryURL: cacheDir,
        fileManager: fileManager
      ) {
        governanceState.faviconURLByFeedID[feedID] = fileURL
        savedAny = true
      }
    }
    if savedAny {
      bumpMutationRevision()
    }
  }

  public func registerImportantNotificationHandler(
    _ handler: (@Sendable @MainActor ([RSSImportantArticleNotificationEvent]) -> Void)?
  ) {
    notificationHandler = handler
  }

  public func clearRecentNotificationEvents() {
    governanceState.recentNotificationEvents.removeAll()
  }

  func emitImportantNotificationEventsIfNeeded(
    _ events: [RSSImportantArticleNotificationEvent]
  ) {
    guard vipNotificationsEnabled, !events.isEmpty else { return }
    var merged = governanceState.recentNotificationEvents + events
    if merged.count > 50 {
      merged = Array(merged.suffix(50))
    }
    governanceState.recentNotificationEvents = merged
    notificationHandler?(events)
  }

  func setMediaDownloadOperationForTesting(
    _ operation: RSSArticleMediaCacheService.DownloadOperation?
  ) {
    mediaDownloadOperation = operation
  }
}
