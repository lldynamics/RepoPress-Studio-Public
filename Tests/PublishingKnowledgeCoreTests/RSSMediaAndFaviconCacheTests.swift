import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class RSSMediaAndFaviconCacheTests: XCTestCase {
  func testStaticSVGPolicyAcceptsShapesAndLocalPaintServers() {
    let samples = [
      "<svg xmlns='http://www.w3.org/2000/svg'><path fill='#123456' d='M0 0L1 1'/></svg>",
      "<svg><defs><linearGradient id='g'><stop offset='0' stop-color='red'/></linearGradient></defs><rect width='10' height='10' fill='url(#g)'/></svg>",
      "<svg xmlns:xlink='http://www.w3.org/1999/xlink'><defs><path id='p' d='M0 0'/></defs><use xlink:href='#p'/><text x='1' y='2'>A &amp; B</text></svg>",
    ]
    for sample in samples { XCTAssertTrue(RSSStaticSVGPolicy.accepts(Data(sample.utf8)), sample) }
  }

  func testStaticSVGPolicyRejectsActiveExternalMalformedAndOversizedContent() {
    let samples = [
      "<svg><script>alert(1)</script></svg>",
      "<svg>" + String(repeating: " ", count: 70_000) + "<script/></svg>",
      "<svg onload='alert(1)'/>",
      "<svg><foreignObject><div/></foreignObject></svg>",
      "<svg><animate attributeName='href' to='https://example.invalid/a'/></svg>",
      "<svg><use href='https://example.invalid/a#b'/></svg>",
      "<svg><use href='&#104;ttps://example.invalid/a'/></svg>",
      "<svg><path fill='url(https://example.invalid/a)'/></svg>",
      "<svg><style>@import 'https://example.invalid/style';</style></svg>",
      "<svg><path style='fill:red'/></svg>",
      "<svg xml:base='https://example.invalid/'><use href='#p'/></svg>",
      "<!DOCTYPE svg [<!ENTITY x SYSTEM 'file:///synthetic-only'>]><svg>&x;</svg>",
      "<?xml-stylesheet href='https://example.invalid/style'?><svg/>",
      "<svg><path></svg>", "<html/>",
      String(repeating: " ", count: RSSArticleMediaCacheService.maximumImageByteCount + 1),
    ]
    for sample in samples { XCTAssertFalse(RSSStaticSVGPolicy.accepts(Data(sample.utf8))) }
    XCTAssertFalse(RSSStaticSVGPolicy.accepts(Data([0xFF, 0xFE, 0x00, 0x3C])))
    XCTAssertFalse(
      RSSStaticSVGPolicy.accepts(
        Data("<svg/>".utf16.map { UInt8(truncatingIfNeeded: $0) }.flatMap { [$0, 0] })))
  }

  @MainActor
  func testLegacySVGCacheIsRevalidatedWithoutDeletingFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let feedID = UUID()
    let remote = try XCTUnwrap(URL(string: "https://example.invalid/old.svg"))
    let relative = "favicons/\(feedID.uuidString).svg"
    let local = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(
      at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
    let unsafe = Data(("<svg>" + String(repeating: " ", count: 70_000) + "<script/></svg>").utf8)
    try unsafe.write(to: local)
    let asset = RSSMediaAsset(
      articleID: "old", remoteURL: remote, relativePath: relative, contentType: "image/svg+xml",
      byteCount: unsafe.count)
    let article = RSSArticle(
      id: "old", feedID: feedID, title: "Synthetic",
      contentHTML: "<img src='\(remote.absoluteString)'/>")
    XCTAssertNil(RSSArticleMediaCacheService.cachedFaviconURL(for: feedID, cacheDirectoryURL: root))
    XCTAssertEqual(
      RSSArticleMediaCacheService.pendingInlineImageURLs(
        for: article, existingAssets: [asset], cacheDirectoryURL: root,
        allowsPrivateNetworkAccess: false), [remote])
    XCTAssertEqual(try Data(contentsOf: local), unsafe)
    try Data("<svg><circle r='2'/></svg>".utf8).write(to: local)
    XCTAssertEqual(
      RSSArticleMediaCacheService.cachedFaviconURL(for: feedID, cacheDirectoryURL: root), local)
    XCTAssertTrue(
      RSSArticleMediaCacheService.pendingInlineImageURLs(
        for: article, existingAssets: [asset], cacheDirectoryURL: root,
        allowsPrivateNetworkAccess: false
      ).isEmpty)
  }

  @MainActor
  func testStoreDoesNotReuseUnsafeSVGAssetOrMemoizedFavicon() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let suite = "SVGStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fileURL = root.appendingPathComponent("reader.sqlite")
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true)
      }, userDefaults: defaults, bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL))
    let feedID = UUID()
    let local = store.mediaCacheDirectoryURL.appendingPathComponent("legacy.svg")
    try FileManager.default.createDirectory(
      at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = Data("<svg onload='bad()'/>".utf8)
    try data.write(to: local)
    let remote = try XCTUnwrap(URL(string: "https://example.invalid/vector.svg"))
    store.mediaAssets = [
      RSSMediaAsset(
        articleID: "synthetic", remoteURL: remote, relativePath: "legacy.svg",
        contentType: "image/svg+xml", byteCount: data.count)
    ]
    store.governanceState.faviconURLByFeedID[feedID] = local
    XCTAssertTrue(store.cachedAssets(for: "synthetic").isEmpty)
    XCTAssertNil(store.cachedFaviconURL(for: feedID))
    XCTAssertEqual(try Data(contentsOf: local), data)
    try Data("<svg><rect width='1' height='1'/></svg>".utf8).write(to: local)
    XCTAssertEqual(store.cachedAssets(for: "synthetic").count, 1)
    XCTAssertEqual(store.cachedFaviconURL(for: feedID), local)
  }

  @MainActor
  func testConcurrentFaviconRefreshesAreBoundedAndReuseSuccessfulDownloads() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let suite = "FaviconBoundTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let fileURL = root.appendingPathComponent("reader.sqlite")
    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true)
      }, userDefaults: defaults, bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL))
    store.feeds = try (0..<12).map { index in
      RSSFeed(
        title: "Synthetic",
        url: try XCTUnwrap(URL(string: "https://feed\(index).example.invalid/rss")))
    }
    let meter = FaviconConcurrencyMeter()
    store.setMediaDownloadOperationForTesting { request, _, _ in
      await meter.start()
      try await Task.sleep(for: .milliseconds(15))
      await meter.finish()
      let url = try XCTUnwrap(request.url)
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url, statusCode: 200, httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "image/png"]))
      return (Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), response)
    }
    async let first: Void = store.refreshFavicons()
    async let second: Void = store.refreshFavicons()
    _ = await (first, second)
    let snapshot = await meter.snapshot()
    XCTAssertEqual(snapshot.calls, 12)
    XCTAssertLessThanOrEqual(snapshot.peak, 4)
    XCTAssertEqual(snapshot.active, 0)
    XCTAssertNil(store.faviconRefreshTask)
    XCTAssertTrue(store.feeds.allSatisfy { store.cachedFaviconURL(for: $0.id) != nil })
  }

  func testMediaCacheServiceExtractsImagesDetectsFormatsAndManagesDiskFiles() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSMediaCacheTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let baseURL = try XCTUnwrap(URL(string: "https://example.com/posts/1"))
    let html = """
      <img src="data:image/png;base64,AAA" />
      <img data-src="/img/lazy.png?a=1&amp;b=2" />
      <img src="https://cdn.example.com/photo.jpg" data-src="/ignored.jpg" />
      <img src="http://127.0.0.1/private.png" />
      <img src="https://cdn.example.com/photo.jpg" />
      """
    let extracted = RSSArticleMediaCacheService.extractImageURLs(
      fromHTML: html,
      baseURL: baseURL,
      allowsPrivateNetworkAccess: false,
      maximumCount: 5
    )
    XCTAssertEqual(
      extracted.map(\.absoluteString),
      [
        "https://example.com/img/lazy.png?a=1&b=2",
        "https://cdn.example.com/photo.jpg",
      ]
    )

    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let icoBytes = Data([0x00, 0x00, 0x01, 0x00, 0x01, 0x00])
    let cleanSVG = Data("<svg xmlns='http://www.w3.org/2000/svg'></svg>".utf8)
    let scriptSVG = Data("<svg><script>alert(1)</script></svg>".utf8)

    let pngURL = try XCTUnwrap(URL(string: "https://cdn.example.com/photo"))
    let svgURL = try XCTUnwrap(URL(string: "https://cdn.example.com/vector.svg"))
    let badSVGURL = try XCTUnwrap(URL(string: "https://cdn.example.com/evil.svg"))
    let article = RSSArticle(
      id: "art-img",
      feedID: UUID(),
      title: "Images",
      link: baseURL,
      contentHTML: """
        <img src="\(pngURL.absoluteString)" />
        <img src="\(svgURL.absoluteString)" />
        <img src="\(badSVGURL.absoluteString)" />
        """
    )

    let assets = await RSSArticleMediaCacheService.cacheInlineImages(
      for: article,
      existingAssets: [],
      cacheDirectoryURL: root,
      allowsPrivateNetworkAccess: false,
      downloadOperation: { request, _, _ in
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(
          HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: [
              "Content-Type": url.pathExtension == "svg"
                ? "image/svg+xml" : "application/octet-stream"
            ]
          )
        )
        if url == badSVGURL {
          return (scriptSVG, response)
        }
        if url == svgURL {
          return (cleanSVG, response)
        }
        return (pngBytes, response)
      }
    )
    XCTAssertEqual(assets.count, 2)
    XCTAssertTrue(
      assets.allSatisfy { FileManager.default.fileExists(atPath: $0.localURL(in: root).path) }
    )

    let remaining = RSSArticleMediaCacheService.pendingInlineImageURLs(
      for: article,
      existingAssets: assets,
      cacheDirectoryURL: root,
      allowsPrivateNetworkAccess: false
    )
    XCTAssertEqual(remaining, [badSVGURL])

    RSSArticleMediaCacheService.removeCachedMedia(
      forArticleIDs: ["art-img"],
      cacheDirectoryURL: root
    )
    XCTAssertTrue(
      assets.allSatisfy { !FileManager.default.fileExists(atPath: $0.localURL(in: root).path) }
    )

    let feed = RSSFeed(
      title: "Example",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      siteURL: try XCTUnwrap(URL(string: "https://example.com"))
    )
    let candidates = RSSArticleMediaCacheService.faviconCandidates(
      for: feed,
      allowsPrivateNetworkAccess: false
    )
    XCTAssertEqual(candidates.first?.absoluteString, "https://example.com/favicon.ico")

    let savedFavicon = await RSSArticleMediaCacheService.cacheFaviconIfNeeded(
      for: feed,
      cacheDirectoryURL: root,
      allowsPrivateNetworkAccess: false,
      downloadOperation: { request, _, _ in
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(
          HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/x-icon"]
          )
        )
        return (icoBytes, response)
      }
    )
    XCTAssertNotNil(savedFavicon)
    XCTAssertEqual(
      RSSArticleMediaCacheService.cachedFaviconURL(for: feed.id, cacheDirectoryURL: root),
      savedFavicon
    )
  }

  @MainActor
  func testStoreMediaGovernanceCachesInlineMediaFaviconsAndCapsNotifications() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSStoreMedia-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let suiteName = "RSSStoreMediaTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fileURL = root.appendingPathComponent("reader.sqlite")
    let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
    let gifBytes = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
    let feed = RSSFeed(
      title: "Media Feed",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      siteURL: try XCTUnwrap(URL(string: "https://example.com")),
      iconURL: try XCTUnwrap(URL(string: "https://example.com/icon.gif"))
    )
    let article = RSSArticle(
      id: "media-art-1",
      feedID: feed.id,
      title: "With Images",
      link: try XCTUnwrap(URL(string: "https://example.com/post")),
      contentHTML: "<p><img src=\"https://cdn.example.com/hero.jpg\" alt=\"Hero\" /></p>"
    )
    let db = try RSSReaderDatabase(fileURL: fileURL)
    try db.upsertFeed(feed)
    try db.upsertArticles([article])

    let store = RSSReaderStore(
      fileURL: fileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true
        )
      },
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: fileURL)
    )

    let requestCounter = MediaRequestCounter()
    store.setMediaDownloadOperationForTesting { request, _, _ in
      await requestCounter.increment()
      let url = try XCTUnwrap(request.url)
      let isIcon = url.lastPathComponent == "icon.gif"
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": isIcon ? "image/gif" : "image/jpeg"]
        )
      )
      return (isIcon ? gifBytes : jpgBytes, response)
    }

    let skipped = await store.cacheInlineMediaIfNeeded(for: "media-art-1", force: false)
    XCTAssertTrue(skipped.isEmpty)

    async let firstCall = store.cacheInlineMediaIfNeeded(for: "media-art-1", force: true)
    async let secondCall = store.cacheInlineMediaIfNeeded(for: "media-art-1", force: true)
    let (assets1, assets2) = await (firstCall, secondCall)
    XCTAssertEqual(assets1.count, 1)
    XCTAssertEqual(assets2.count, 1)
    XCTAssertEqual(store.cachedAssets(for: "media-art-1").count, 1)

    await store.refreshFavicons(for: [feed.id])
    store.refreshCachedFaviconMap()
    XCTAssertNotNil(store.cachedFaviconURL(for: feed.id))
    let callsAfterRefresh = await requestCounter.count
    XCTAssertGreaterThanOrEqual(callsAfterRefresh, 2)

    let collector = NotificationBatchCollector()
    store.registerImportantNotificationHandler { events in
      Task { @MainActor in
        collector.append(events)
      }
    }
    let burst = (1...55).map { index in
      RSSImportantArticleNotificationEvent(
        feedID: feed.id,
        feedTitle: feed.displayTitle,
        articleID: "id-\(index)",
        articleTitle: "Article \(index)",
        reason: .vipFeed
      )
    }
    store.emitImportantNotificationEventsIfNeeded(burst)
    await Task.yield()
    XCTAssertEqual(store.recentNotificationEvents.count, 50)
    XCTAssertEqual(collector.totalReceived, 55)

    store.clearRecentNotificationEvents()
    XCTAssertTrue(store.recentNotificationEvents.isEmpty)
  }

  @MainActor
  func testInFlightInlineMediaCannotRepublishAfterPruneOrFeedUndo() async throws {
    for shouldPrune in [true, false] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { removeItemIfExists(root) }
      let fileURL = root.appendingPathComponent("reader.sqlite")
      let host = "media-cleanup.example"
      let feed = RSSFeed(
        title: "Media feed", url: try XCTUnwrap(URL(string: "https://\(host)/feed.xml")))
      let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
      let article = RSSArticle(
        id: "old-media", feedID: feed.id, title: "Old",
        link: URL(string: "https://\(host)/article"),
        publishedAt: oldDate, contentHTML: "<p><img src='/image.png'></p>", fetchedAt: oldDate,
        readAt: oldDate
      )
      let database = try RSSReaderDatabase(fileURL: fileURL)
      try database.upsertFeed(feed)
      try database.upsertArticles([article])
      let store = RSSReaderStore(fileURL: fileURL)
      let gate = MediaDownloadGate()
      store.setMediaDownloadOperationForTesting { request, _, _ in
        let first = await gate.waitOnFirstDownload()
        let response = try XCTUnwrap(
          HTTPURLResponse(
            url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "image/png"]
          )
        )
        return (Data([0x89, 0x50, 0x4E, 0x47, first ? 0x00 : 0x01]), response)
      }

      let stale = Task { await store.cacheInlineMediaIfNeeded(for: article.id, force: true) }
      await gate.waitForFirstDownload()
      let replacement: RSSMediaAsset?
      if shouldPrune {
        let cutoffNow = oldDate.addingTimeInterval(90 * 86_400)
        XCTAssertEqual(
          store.pruneReadArticles(olderThanDays: 60, now: cutoffNow).removedArticleCount, 1)
        XCTAssertEqual(
          store.pruneReadArticles(olderThanDays: 60, now: cutoffNow).removedArticleCount, 0)
        replacement = nil
      } else {
        store.removeFeed(id: feed.id)
        store.undoLastDeletion()
        // The obsolete task has already lost ownership, so a replacement can
        // finish independently even while the old transport ignores cancellation.
        XCTAssertNil(store.mediaTaskState.articleTasks[article.id])
        let assets: [RSSMediaAsset]
        if store.mediaTaskState.articleTasks[article.id] == nil {
          assets = await store.cacheInlineMediaIfNeeded(for: article.id, force: true)
        } else {
          assets = []
        }
        replacement = assets.first
        XCTAssertNotNil(replacement)
      }
      await gate.releaseFirstDownload()
      _ = await stale.value
      let persisted = try database.mediaAssets(articleID: article.id)
      if let replacement {
        XCTAssertEqual(persisted.first?.relativePath, replacement.relativePath)
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(
          try Data(contentsOf: replacement.localURL(in: store.mediaCacheDirectoryURL)),
          Data([0x89, 0x50, 0x4E, 0x47, 0x01]))
        let files = try FileManager.default.contentsOfDirectory(
          atPath: replacement.localURL(in: store.mediaCacheDirectoryURL)
            .deletingLastPathComponent().path
        )
        XCTAssertEqual(files.count, 1)
      } else {
        XCTAssertTrue(persisted.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.mediaCacheDirectoryURL.path))
      }
    }
  }

  @MainActor
  func testMediaCacheEdgeFormatsFailureFallbacksAndPostRefreshPrefetch() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSMediaEdgeTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    // Regular file as cacheDirectoryURL triggers persistDownloadedImages / persistFavicon catch blocks.
    let blockingFileURL = root.appendingPathComponent("not-a-directory")
    try Data("x".utf8).write(to: blockingFileURL)
    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let icoBytes = Data([0x00, 0x00, 0x01, 0x00, 0x01, 0x00])
    let jpgBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
    let gifBytes = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])

    let downloadedItem = RSSArticleMediaCacheService.DownloadedInlineImage(
      articleID: "a-fail",
      remoteURL: try XCTUnwrap(URL(string: "https://cdn.example.com/1.png")),
      relativePath: "articles/a-fail/1.png",
      contentType: "image/png",
      data: pngBytes
    )
    XCTAssertTrue(
      RSSArticleMediaCacheService.persistDownloadedImages(
        [downloadedItem],
        cacheDirectoryURL: blockingFileURL
      ).isEmpty
    )

    let downloadedFavicon = RSSArticleMediaCacheService.DownloadedFavicon(
      data: icoBytes,
      fileExtension: "ico"
    )
    XCTAssertNil(
      RSSArticleMediaCacheService.persistFavicon(
        downloadedFavicon,
        for: UUID(),
        cacheDirectoryURL: blockingFileURL
      )
    )

    // Private IP iconURL filtered out when private network access is disabled.
    let privateIconFeed = RSSFeed(
      title: "Private",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      iconURL: try XCTUnwrap(URL(string: "http://127.0.0.1/favicon.ico"))
    )
    let candidates = RSSArticleMediaCacheService.faviconCandidates(
      for: privateIconFeed,
      allowsPrivateNetworkAccess: false
    )
    XCTAssertEqual(candidates.map(\.absoluteString), ["https://example.com/favicon.ico"])

    // Second cacheFaviconIfNeeded call hits cachedFaviconURL early return.
    let publicIconFeed = RSSFeed(
      title: "Cached Favicon Feed",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      iconURL: try XCTUnwrap(URL(string: "https://example.com/icon.png"))
    )
    let firstFaviconURL = await RSSArticleMediaCacheService.cacheFaviconIfNeeded(
      for: publicIconFeed,
      cacheDirectoryURL: root,
      allowsPrivateNetworkAccess: false,
      downloadOperation: { request, _, _ in
        let response = try XCTUnwrap(
          HTTPURLResponse(
            url: try XCTUnwrap(request.url),
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png"]
          )
        )
        return (pngBytes, response)
      }
    )
    let secondFaviconURL = await RSSArticleMediaCacheService.cacheFaviconIfNeeded(
      for: publicIconFeed,
      cacheDirectoryURL: root,
      allowsPrivateNetworkAccess: false,
      downloadOperation: { _, _, _ in
        XCTFail("Expected cached favicon to avoid re-downloading")
        throw URLError(.cannotConnectToHost)
      }
    )
    XCTAssertEqual(secondFaviconURL, firstFaviconURL)

    // Non-existent article directory removal branch.
    RSSArticleMediaCacheService.removeCachedMedia(
      forArticleIDs: ["does-not-exist"],
      cacheDirectoryURL: root
    )

    // Exercise magic-byte & path-extension fallbacks in validatedImageExtension.
    let octetCases: [(String, String?, Data, String?)] = [
      ("https://example.com/1", "application/octet-stream", icoBytes, "ico"),
      ("https://example.com/2", "application/octet-stream", jpgBytes, "jpg"),
      ("https://example.com/3", "application/octet-stream", gifBytes, "gif"),
      ("https://example.com/4.png", "text/plain", Data([0x01, 0x02]), nil),
      ("https://example.com/5.jpeg", "image/x-custom", Data([0x01, 0x02]), "jpg"),
      ("https://example.com/6", "image/x-custom", Data([0x01, 0x02]), "img"),
    ]
    for (urlString, mime, payload, expectedExt) in octetCases {
      let url = try XCTUnwrap(URL(string: urlString))
      let result = await RSSArticleMediaCacheService.downloadFavicon(
        candidates: [url],
        allowsPrivateNetworkAccess: false,
        downloadOperation: { _, _, _ in
          let response = try XCTUnwrap(
            HTTPURLResponse(
              url: url,
              statusCode: 200,
              httpVersion: "HTTP/1.1",
              headerFields: mime.map { ["Content-Type": $0] } ?? [:]
            )
          )
          return (payload, response)
        }
      )
      XCTAssertEqual(result?.fileExtension, expectedExt)
    }

    // Default downloadOperation enters RSSNetworkHTTPClient and fails DNS on RFC 2606 .invalid host quickly.
    let loopbackArticle = RSSArticle(
      id: "loopback-img",
      feedID: UUID(),
      title: "Unresolvable Image",
      link: URL(string: "https://rss-test.invalid/post"),
      contentHTML: "<img src=\"https://rss-test.invalid/pic.png\" />"
    )
    let defaultOpAssets = await RSSArticleMediaCacheService.cacheInlineImages(
      for: loopbackArticle,
      existingAssets: [],
      cacheDirectoryURL: root,
      allowsPrivateNetworkAccess: false,
      downloadOperation: nil
    )
    XCTAssertTrue(defaultOpAssets.isEmpty)

    // Store with 2 inline images + post-refresh enrichment + DB media upsert error catch.
    let suiteName = "RSSMediaEdgeStore-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(true, forKey: RSSReaderStore.remoteImagesDefaultsKey)

    let dbURL = root.appendingPathComponent("reader.sqlite")
    let feedURL = try XCTUnwrap(URL(string: "https://media.example.com/feed.xml"))
    let store = RSSReaderStore(
      fileURL: dbURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: RSSParsedFeed(
            title: "Media Feed",
            articles: [
              RSSParsedArticle(
                id: "multi-img-1",
                title: "Multi Image Post",
                link: URL(string: "https://media.example.com/post-1"),
                contentHTML: """
                  <p><img src="https://cdn.example.com/a.png" /></p>
                  <p><img src="https://cdn.example.com/b.jpg" /></p>
                  """
              )
            ]
          ),
          responseURL: feedURL,
          etag: nil,
          lastModified: nil,
          notModified: false
        )
      },
      userDefaults: defaults
    )
    store.setMediaDownloadOperationForTesting { request, _, _ in
      let url = try XCTUnwrap(request.url)
      let isA = url.lastPathComponent == "a.png"
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": isA ? "image/png" : "image/jpeg"]
        )
      )
      return (isA ? pngBytes : jpgBytes, response)
    }

    let feedID = try store.addFeed(url: feedURL, title: "Media Feed")
    await store.refresh(feedID: feedID)
    let refreshedID = try XCTUnwrap(store.articleHeaders.first?.id)
    for _ in 0..<25 where store.cachedAssets(for: refreshedID).count < 2 {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(store.cachedAssets(for: refreshedID).count, 2)
    XCTAssertTrue(store.aiSummariesByArticleID.isEmpty)
    _ = store.faviconURLByFeedID

    // Best-effort catch when rss_media_assets table is unavailable.
    let db = try RSSReaderDatabase(fileURL: dbURL)
    try db.execute("DROP TABLE rss_media_assets;")
    let artFail = RSSArticle(
      id: "fail-persist",
      feedID: feedID,
      title: "Fail Persist",
      link: URL(string: "https://media.example.com/fail"),
      contentHTML: "<img src=\"https://cdn.example.com/fail.png\" />"
    )
    try db.upsertArticles([artFail])
    await store.loadRemainingArticleHeadersIfNeeded()
    let refreshedFailStore = RSSReaderStore(
      fileURL: dbURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true
        )
      },
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: dbURL)
    )
    refreshedFailStore.setMediaDownloadOperationForTesting { request, _, _ in
      let url = try XCTUnwrap(request.url)
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "image/png"]
        )
      )
      return (pngBytes, response)
    }
    // Load existing article via forced cacheInlineMediaIfNeeded -> catch path executes safely.
    let db2URL = root.appendingPathComponent("catch.sqlite")
    let db2 = try RSSReaderDatabase(fileURL: db2URL)
    let catchFeedID = UUID()
    try db2.upsertFeed(RSSFeed(id: catchFeedID, title: "Catch", url: feedURL))
    try db2.upsertArticles([
      RSSArticle(
        id: "catch-art",
        feedID: catchFeedID,
        title: "Catch Art",
        link: URL(string: "https://media.example.com/c"),
        contentHTML: "<img src=\"https://cdn.example.com/c.png\" />"
      )
    ])
    let catchStore = RSSReaderStore(
      fileURL: db2URL,
      userDefaults: defaults,
      bootstrap: await RSSReaderBootstrap.prepare(fileURL: db2URL)
    )
    catchStore.setMediaDownloadOperationForTesting { request, _, _ in
      let url = try XCTUnwrap(request.url)
      let response = try XCTUnwrap(
        HTTPURLResponse(
          url: url,
          statusCode: 200,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "image/png"]
        )
      )
      return (pngBytes, response)
    }
    try db2.execute("DROP TABLE rss_media_assets;")
    let catchResult = await catchStore.cacheInlineMediaIfNeeded(for: "catch-art", force: true)
    XCTAssertTrue(catchResult.isEmpty)
    let imagePaths = try FileManager.default.subpathsOfDirectory(
      atPath: catchStore.mediaCacheDirectoryURL.path
    )
    .filter { $0.hasSuffix(".png") && $0.hasPrefix("articles/") }
    XCTAssertEqual(imagePaths.count, 1)
  }

  private func removeItemIfExists(_ url: URL) {
    do {
      try FileManager.default.removeItem(at: url)
    } catch {}
  }
}

private actor MediaDownloadGate {
  private var started = false
  private var observer: CheckedContinuation<Void, Never>?
  private var first: CheckedContinuation<Void, Never>?

  func waitOnFirstDownload() async -> Bool {
    guard !started else { return false }
    started = true
    observer?.resume()
    observer = nil
    await withCheckedContinuation { first = $0 }
    return true
  }

  func waitForFirstDownload() async {
    guard !started else { return }
    await withCheckedContinuation { observer = $0 }
  }

  func releaseFirstDownload() {
    first?.resume()
    first = nil
  }
}

private actor MediaRequestCounter {
  private(set) var count = 0

  func increment() {
    count += 1
  }
}

@MainActor
private final class NotificationBatchCollector {
  private(set) var totalReceived = 0

  func append(_ events: [RSSImportantArticleNotificationEvent]) {
    totalReceived += events.count
  }
}

private actor FaviconConcurrencyMeter {
  private var active = 0
  private var peak = 0
  private var calls = 0
  func start() {
    active += 1
    calls += 1
    peak = max(peak, active)
  }
  func finish() { active -= 1 }
  func snapshot() -> (active: Int, peak: Int, calls: Int) { (active, peak, calls) }
}
