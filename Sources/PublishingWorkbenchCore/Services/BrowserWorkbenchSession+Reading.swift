import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingKnowledgeCore

extension BrowserWorkbenchSession {
  func handleReading(path: String, payload: [String: Any], store: WorkbenchStore) async throws
    -> [String: Any]
  {
    do {
      return try await performReading(path: path, payload: payload, store: store)
    } catch let failure as BrowserWorkbenchFailure {
      throw failure
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as RSSReaderError {
      throw Self.mapRSSReaderError(error)
    } catch let error as KnowledgeWebDownloadError {
      throw Self.mapWebDownloadError(error)
    } catch let error as RSSArticleTranslationError {
      throw Self.mapTranslationError(error)
    } catch is AIPublishingAssistantError, is AIChatCompletionClientError,
      is PrivateRemoteAIError, is AppleFoundationModelError, is AIPublishingTruncatedResultError
    {
      throw BrowserWorkbenchFailure(status: 409, message: "Mac 当前无法完成 AI 翻译，请检查 AI 设置或稍后重试。")
    }
  }

  private func performReading(path: String, payload: [String: Any], store: WorkbenchStore)
    async throws -> [String: Any]
  {
    guard let rssStore else {
      throw BrowserWorkbenchFailure(status: 503, message: "Mac 的阅读工作区尚未就绪。")
    }
    if path == "/api/reading/opml-export" {
      let subscriptions = rssStore.feeds.compactMap { feed -> RSSOPMLSubscription? in
        do {
          _ = try Self.validatedRemoteFeedURL(feed.url.absoluteString)
        } catch {
          return nil
        }
        return RSSOPMLSubscription(
          title: feed.displayTitle, url: feed.url, folder: feed.normalizedFolder)
      }
      let document = try RSSOPMLWriter.prepareDocument(
        subscriptions: subscriptions, privacyAction: .redactCredentialQueryValues)
      return ["xml": String(decoding: document.data, as: UTF8.self)]
    }
    if path == "/api/reading/opml-import" {
      try requireWritable(store)
      guard let xml = payload["xml"] as? String, xml.utf8.count <= 256 * 1024,
        optionalBoolean(payload["confirmed"]) == true
      else { throw Self.invalid }
      let feeds = try RSSOPMLParser.parse(data: Data(xml.utf8))
      guard feeds.count <= 500 else { throw Self.invalid }
      for feed in feeds {
        _ = try Self.validatedRemoteFeedURL(feed.url.absoluteString)
        if let url = feed.siteURL { _ = try Self.validatedRemoteFeedURL(url.absoluteString) }
      }
      for feed in feeds {
        _ = try rssStore.addFeed(
          url: feed.url, title: feed.title, siteURL: feed.siteURL, folder: feed.folder)
      }
      return ["count": feeds.count]
    }
    if path == "/api/reading/list" {
      let (query, offset) = try Self.areaListArguments(payload)
      let scope = try Self.parseReadingScope(payload["scope"] as? String ?? "all", in: rssStore)
      let articles = await rssStore.articleHeadersAsync(
        for: scope, searchText: query, requiresArchiveQuery: true)
      guard let dateRange = RSSArticleDateRange(rawValue: payload["dateRange"] as? String ?? "all")
      else { throw Self.invalid }
      let page = try await Self.filteredReadingPage(
        articles, author: (payload["author"] as? String)?.nilIfEmpty,
        tag: (payload["tag"] as? String)?.nilIfEmpty, dateRange: dateRange, offset: offset)
      let feedTitles = Dictionary(
        uniqueKeysWithValues: rssStore.feeds.map { ($0.id, $0.displayTitle) })
      let starredCount = rssStore.articleHeaders.reduce(into: 0) { count, header in
        if header.isStarred { count += 1 }
      }
      return [
        "feeds": rssStore.feeds.map { feed -> [String: Any] in
          var entry: [String: Any] = [
            "id": feed.id.uuidString,
            "title": feed.displayTitle,
            "folder": feed.normalizedFolder ?? "",
            "unreadCount": rssStore.unreadCount(for: feed.id),
          ]
          if let scheme = feed.url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            feed.url.user == nil, feed.url.password == nil
          {
            entry["url"] = feed.url.absoluteString
          }
          return entry
        },
        "folders": rssStore.availableFolders,
        "smartViews": rssStore.smartViews.map { ["id": $0.id.uuidString, "name": $0.name] },
        "counts": [
          "all": rssStore.articleHeaderCount,
          "unread": rssStore.unreadCount,
          "starred": starredCount,
        ],
        "authors": page.authors, "tags": page.tags,
        "items": page.items.map { Self.readingRow($0, feedTitles: feedTitles) },
        "pageSize": Self.areaPageSize, "more": page.more,
      ]
    }
    if path == "/api/reading/mark-all-read" {
      try requireWritable(store)
      let scope = try Self.parseReadingScope(payload["scope"] as? String ?? "all", in: rssStore)
      let (query, _) = try Self.areaListArguments(payload)
      guard let dateRange = RSSArticleDateRange(rawValue: payload["dateRange"] as? String ?? "all")
      else { throw Self.invalid }
      await rssStore.loadRemainingArticleHeadersIfNeeded()
      let articles = await rssStore.articleHeadersAsync(
        for: scope, searchText: query, requiresArchiveQuery: true)
      let page = try await Self.filteredReadingPage(
        articles, author: (payload["author"] as? String)?.nilIfEmpty,
        tag: (payload["tag"] as? String)?.nilIfEmpty, dateRange: dateRange, offset: 0,
        limit: articles.count)
      try requireActiveSite(store)
      try requireEnabled("reading")
      try requireWritable(store)
      let ids = Set(page.items.map(\.id))
      let marked = rssStore.markAllRead(articleIDs: ids)
      return ["marked": marked]
    }
    if path.hasPrefix("/api/reading/feed-") {
      try requireWritable(store)
      let feedID = (payload["feedID"] as? String).flatMap(UUID.init(uuidString:))
      if path == "/api/reading/feed-refresh", payload["feedID"] == nil {
        await rssStore.refreshAll()
        return ["message": rssStore.lastRefreshSummary?.statusText ?? "当前没有可刷新的订阅。"]
      }
      if path == "/api/reading/feed-add" {
        guard let address = payload["url"] as? String else { throw Self.invalid }
        let url = try Self.validatedRemoteFeedURL(address)
        let title = (payload["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
          .nilIfEmpty
        let folder = (payload["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
          .nilIfEmpty
        let added = try rssStore.addFeed(url: url, title: title, folder: folder)
        return ["id": added.uuidString]
      }
      if path == "/api/reading/feed-update" {
        guard let feedID, let existing = rssStore.feeds.first(where: { $0.id == feedID }) else {
          throw Self.invalid
        }
        let hasURL = payload["url"] != nil
        let hasTitle = payload["title"] != nil
        let hasFolder = payload["folder"] != nil
        guard hasURL || hasTitle || hasFolder else { throw Self.invalid }
        if hasURL {
          guard let address = payload["url"] as? String else { throw Self.invalid }
          let url = try Self.validatedRemoteFeedURL(address)
          if url != existing.url {
            try rssStore.updateFeedURL(feedID: feedID, newURL: url)
          }
        }
        if hasTitle || hasFolder {
          let nextTitle =
            hasTitle
            ? (payload["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
              .nilIfEmpty
            : existing.customTitle
          let nextFolder =
            hasFolder
            ? (payload["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
              .nilIfEmpty
            : existing.folder
          try rssStore.updateFeedMetadata(
            feedID: feedID,
            customTitle: nextTitle,
            folder: nextFolder,
            isPinned: existing.isPinned,
            isPaused: existing.isPaused,
            isMutedFromUnreadCounts: existing.isMutedFromUnreadCounts,
            isVIP: existing.isVIP,
            autoFullTextOverride: existing.autoFullTextOverride,
            autoTranslateOverride: existing.autoTranslateOverride,
            customRefreshIntervalMinutes: existing.customRefreshIntervalMinutes
          )
        }
        return ["id": feedID.uuidString]
      }
      guard let feedID, rssStore.feeds.contains(where: { $0.id == feedID }) else {
        throw Self.invalid
      }
      switch path {
      case "/api/reading/feed-refresh":
        await rssStore.refresh(feedID: feedID)
        return ["message": rssStore.lastRefreshSummary?.statusText ?? "请检查订阅状态。"]
      case "/api/reading/feed-remove":
        guard optionalBoolean(payload["confirmed"]) == true else { throw Self.invalid }
        await rssStore.loadRemainingArticleHeadersIfNeeded()
        try requireActiveSite(store)
        try requireWritable(store)
        try requireEnabled("reading")
        rssStore.removeFeed(id: feedID)
        guard !rssStore.feeds.contains(where: { $0.id == feedID }) else {
          throw BrowserWorkbenchFailure(status: 409, message: "未能移除订阅，请刷新后重试。")
        }
        return ["removed": true]
      default: throw Self.invalid
      }
    }
    guard let articleID = payload["id"] as? String, !articleID.isEmpty, articleID.utf8.count <= 4096
    else { throw Self.invalid }
    switch path {
    case "/api/reading/transcript":
      guard optionalBoolean(payload["confirmed"]) == true, let transcribePodcast else {
        throw Self.invalid
      }
      let (article, _) = try await readingSource(articleID, in: rssStore)
      try requireActiveSite(store)
      try requireEnabled("reading")
      guard article.enclosures.contains(where: { $0.kind == .audio }) else { throw Self.invalid }
      let markdown = try await transcribePodcast(article.title)
      try requireActiveSite(store)
      try requireEnabled("reading")
      return ["markdown": markdown]
    case "/api/reading/open":
      let (article, source) = try await readingSource(articleID, in: rssStore)
      let text = Self.readingText(source, offset: try Self.readingOffset(payload))
      var result = Self.readingRow(RSSArticleHeader(article: article))
      result["feedTitle"] =
        rssStore.feeds.first(where: { $0.id == article.feedID })?.displayTitle ?? ""
      result["version"] = ArticleDraft.repositoryDocumentDigest(source)
      if let url = article.link, ["http", "https"].contains(url.scheme?.lowercased()),
        url.host != nil, url.user == nil, url.password == nil
      {
        result["original"] = url.absoluteString
      }
      let cached = try rssStore.fullTextRecord(articleID: articleID)
      result["sourceKind"] =
        cached?.status == .ready && cached?.sourceURL == article.link
        ? "cached" : (article.contentHTML.isEmpty ? "summary" : "feed")
      if payload["offset"] == nil {
        let markup = article.contentHTML.isEmpty ? article.summaryHTML : article.contentHTML
        if markup.utf8.count <= Self.bodyLimit { result["markup"] = markup }
        result["audio"] = article.enclosures.filter {
          $0.kind == .audio && $0.url.scheme?.lowercased() == "https" && $0.url.host != nil
            && $0.url.user == nil && $0.url.password == nil
        }.map { $0.url.absoluteString }
      }
      result["annotations"] = rssStore.highlights(for: articleID).map {
        [
          "id": $0.id.uuidString, "quote": $0.text, "note": $0.note, "color": $0.color.rawValue,
          "locator": $0.sourceOffset.map { "UTF-16 " + String($0) + "+" } ?? "",
          "version": $0.sourceVersion ?? "",
        ]
      }
      result["body"] = text.text
      result["next"] = text.next
      return result
    case "/api/reading/extract", "/api/reading/cite", "/api/reading/annotation-edit",
      "/api/reading/annotation-remove", "/api/reading/annotation", "/api/reading/translate":
      await rssStore.loadRemainingArticleHeadersIfNeeded()
      let (article, source) = try await readingSource(articleID, in: rssStore)
      try requireActiveSite(store)
      try requireEnabled("reading")
      guard ArticleDraft.repositoryDocumentDigest(source) == payload["version"] as? String else {
        throw Self.conflict
      }
      if path.hasSuffix("/extract") {
        try requireWritable(store)
        try await rssStore.extractForReading(article) {
          try self.requireActiveSite(store)
          try self.requireEnabled("reading")
          try self.requireWritable(store)
        }
        return ["saved": true]
      }
      if path.hasSuffix("/cite") {
        let selection = try Self.annotationSelection(payload, text: source)
        _ = try await appendQuotation(
          payload, text: selection.quote, title: article.title, store: store)
        return ["saved": true]
      }
      if path.contains("/annotation-") {
        try requireWritable(store)
        guard
          let mark = rssStore.highlights(for: articleID).first(where: {
            $0.id.uuidString == payload["mark"] as? String
          }),
          mark.note == payload["previous"] as? String
        else { throw Self.conflict }
        if path.hasSuffix("-remove") {
          rssStore.deleteHighlight(mark.id)
          guard !rssStore.highlights(for: articleID).contains(where: { $0.id == mark.id }) else {
            throw Self.conflict
          }
        } else {
          guard let note = payload["note"] as? String, note.utf8.count <= 16384 else {
            throw Self.invalid
          }
          _ = try rssStore.saveHighlight(
            articleID: articleID, text: mark.text, note: note, tags: mark.tags,
            color: mark.color, sourceOffset: mark.sourceOffset, sourceVersion: mark.sourceVersion,
            existingID: mark.id)
        }
        return ["saved": true]
      }
      if path.hasSuffix("/translate") {
        guard let code = payload["target"] as? String,
          let target = RSSArticleTranslationTarget.preset(for: code)
        else { throw Self.invalid }
        if payload["engine"] as? String == "ai" {
          guard optionalBoolean(payload["confirmed"]) == true else { throw Self.invalid }
          let translated = try await store.ai.translateRSSArticle(article, target: target)
          return [
            "text": translated.applying(to: article).readableText, "next": NSNull(),
            "truncated": translated.wasInputTruncated,
          ]
        }
        guard payload["engine"] == nil || payload["engine"] as? String == "apple" else {
          throw Self.invalid
        }
        guard let translateReading else {
          throw BrowserWorkbenchFailure(status: 503, message: "Mac 当前无法提供本机翻译。")
        }
        let chunk = Self.readingText(source, offset: try Self.readingOffset(payload))
        guard !chunk.text.isEmpty else { throw Self.invalid }
        let translatedText: String
        do {
          translatedText = try await translateReading(chunk.text, target.languageCode)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          throw BrowserWorkbenchFailure(status: 409, message: "本机翻译暂时不可用，请稍后重试。")
        }
        return [
          "text": translatedText,
          "next": chunk.next as Any,
        ]
      }
      try requireWritable(store)
      let selection = try Self.annotationSelection(payload, text: source)
      guard let color = RSSHighlightColor(rawValue: payload["color"] as? String ?? "amber") else {
        throw Self.invalid
      }
      _ = try rssStore.saveHighlight(
        articleID: articleID, text: selection.quote, note: selection.note, color: color,
        sourceOffset: selection.offset, sourceVersion: ArticleDraft.repositoryDocumentDigest(source)
      )
      return ["saved": true]
    case "/api/reading/state":
      let read = optionalBoolean(payload["read"])
      let starred = optionalBoolean(payload["starred"])
      guard (read != nil && payload["starred"] == nil) || (starred != nil && payload["read"] == nil)
      else { throw Self.invalid }
      await rssStore.loadRemainingArticleHeadersIfNeeded()
      try requireActiveSite(store)
      try requireEnabled("reading")
      try requireWritable(store)
      guard let previous = rssStore.articleHeader(id: articleID) else {
        throw Self.missingReadingArticle
      }
      if let read { rssStore.markRead(articleID, isRead: read) }
      if let starred, previous.isStarred != starred { rssStore.toggleStarred(articleID) }
      guard let updated = rssStore.articleHeader(id: articleID),
        updated.isRead == (read ?? previous.isRead),
        updated.isStarred == (starred ?? previous.isStarred)
      else { throw BrowserWorkbenchFailure(status: 503, message: "Mac 未能保存阅读状态。") }
      return Self.readingRow(updated)
    default: throw BrowserWorkbenchFailure(status: 404, message: "没有这项阅读操作。")
    }
  }

  private static var missingReadingArticle: BrowserWorkbenchFailure {
    BrowserWorkbenchFailure(status: 404, message: "Mac 上找不到这篇订阅文章。")
  }

  func readingSource(_ id: String, in reader: RSSReaderStore) async throws -> (RSSArticle, String) {
    guard let article = try await reader.loadArticle(id: id) else {
      throw Self.missingReadingArticle
    }
    if let cached = try reader.fullTextRecord(articleID: id), cached.status == .ready,
      let url = article.link, cached.sourceURL == url
    {
      return (RSSArticleFullTextService().articleByApplying(cached, to: article), cached.plainText)
    }
    return (article, article.readableText)
  }

  private nonisolated static func filteredReadingPage(
    _ articles: [RSSArticleHeader], author: String?, tag: String?, dateRange: RSSArticleDateRange,
    offset: Int, limit: Int = areaPageSize
  ) async throws -> (items: [RSSArticleHeader], authors: [String], tags: [String], more: Bool) {
    let now = Date()
    let calendar = Calendar.current
    var authors = Set<String>()
    var tags = Set<String>()
    var items: [RSSArticleHeader] = []
    var count = 0
    for (index, article) in articles.enumerated() {
      if index.isMultiple(of: 128) { try Task.checkCancellation() }
      if let name = article.author?.trimmedForPublishing.nilIfEmpty { authors.insert(name) }
      tags.formUnion(article.tags)
      if article.matches(
        author: author, tag: tag, dateRange: dateRange, now: now, calendar: calendar)
      {
        if count >= offset && items.count < limit { items.append(article) }
        count += 1
      }
    }
    func ordered(_ values: Set<String>) -> [String] {
      values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    return (items, ordered(authors), ordered(tags), count > offset + items.count)
  }

  private static func parseReadingScope(_ raw: String, in rssStore: RSSReaderStore) throws
    -> RSSArticleScope
  {
    switch raw {
    case "all": return .all
    case "unread": return .unread
    case "starred": return .starred
    case let value where value.hasPrefix("folder:"):
      let name = String(value.dropFirst("folder:".count))
      guard rssStore.availableFolders.contains(name) else { throw Self.invalid }
      return .folder(name)
    case let value where value.hasPrefix("smart:"):
      guard let id = UUID(uuidString: String(value.dropFirst("smart:".count))),
        rssStore.smartViews.contains(where: { $0.id == id })
      else { throw Self.invalid }
      return .smartView(id)
    case let value:
      guard let feedID = UUID(uuidString: value),
        rssStore.feeds.contains(where: { $0.id == feedID })
      else { throw Self.invalid }
      return .feed(feedID)
    }
  }

  private static func readingRow(
    _ article: RSSArticleHeader, feedTitles: [UUID: String] = [:]
  ) -> [String: Any] {
    [
      "id": article.id, "feedID": article.feedID.uuidString, "title": article.title,
      "author": article.author ?? "",
      "feedTitle": feedTitles[article.feedID] ?? "",
      "summary": String(article.readableSummary.prefix(160)),
      "read": article.isRead, "starred": article.isStarred,
      "date": (article.publishedAt ?? article.fetchedAt).ISO8601Format(),
    ]
  }

  private static func validatedRemoteFeedURL(_ address: String) throws -> URL {
    guard address.utf8.count <= 4096,
      let rawURL = URL(string: address),
      let components = URLComponents(url: rawURL, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      let host = components.host?.nilIfEmpty,
      components.user == nil,
      components.password == nil,
      components.port.map({ (1...65_535).contains($0) }) ?? true,
      let url = components.url
    else {
      throw BrowserWorkbenchFailure(status: 400, message: "订阅地址无效，请使用公开的 HTTPS 地址。")
    }
    let normalizedHost =
      host
      .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased()
    guard !isLocalFeedHostname(normalizedHost),
      KnowledgeResolvedAddress(presentation: normalizedHost)?.isPubliclyRoutable != false
    else {
      throw BrowserWorkbenchFailure(status: 400, message: "已阻止访问本机或局域网地址。")
    }
    return url
  }

  private static func isLocalFeedHostname(_ host: String) -> Bool {
    host == "localhost"
      || host.hasSuffix(".localhost")
      || host.hasSuffix(".local")
      || host.hasSuffix(".internal")
      || host == "home.arpa"
      || host.hasSuffix(".home.arpa")
  }

  static func mapRSSReaderError(_ error: RSSReaderError) -> BrowserWorkbenchFailure {
    switch error {
    case .invalidFeedURL:
      return BrowserWorkbenchFailure(status: 400, message: "订阅地址无效，请使用公开的 HTTPS 地址。")
    case .unsupportedFeedURL:
      return BrowserWorkbenchFailure(status: 400, message: "订阅地址必须使用 HTTPS。")
    case .privateNetworkAccessDenied:
      return BrowserWorkbenchFailure(status: 400, message: "已阻止访问本机或局域网地址。")
    case .invalidOPML, .noOPMLFeeds, .emptyFeed:
      return BrowserWorkbenchFailure(status: 400, message: "订阅内容无法识别或为空。")
    case .network, .invalidHTTPResponse, .httpStatus, .parseFailed:
      return BrowserWorkbenchFailure(status: 409, message: "无法读取订阅内容，请稍后重试。")
    case .persistence:
      return BrowserWorkbenchFailure(status: 409, message: "阅读数据保存失败，请在 Mac 上检查订阅状态。")
    case .issue(let issue):
      if issue.category == .invalidAddress && issue.userMessage == "该地址已经在订阅列表中。" {
        return BrowserWorkbenchFailure(status: 409, message: "该地址已经在订阅列表中。")
      }
      return BrowserWorkbenchFailure(status: 409, message: "订阅操作未能完成，请检查订阅地址或状态。")
    }
  }

  static func mapWebDownloadError(_ error: KnowledgeWebDownloadError) -> BrowserWorkbenchFailure {
    switch error {
    case .invalidURL:
      return BrowserWorkbenchFailure(status: 400, message: "请输入不含账号信息的有效 HTTPS 网页地址。")
    case .blockedAddress:
      return BrowserWorkbenchFailure(status: 400, message: "已阻止访问本机或局域网地址。")
    case .addressResolutionFailed, .redirectBlocked, .invalidResponse, .httpStatus,
      .unsupportedContentType, .unsupportedContentEncoding, .byteLimitExceeded:
      return BrowserWorkbenchFailure(status: 409, message: "网页读取失败，请检查地址后重试。")
    }
  }

  private static func mapTranslationError(_ error: RSSArticleTranslationError)
    -> BrowserWorkbenchFailure
  {
    switch error {
    case .emptyArticle:
      return BrowserWorkbenchFailure(status: 400, message: "这篇文章没有可翻译的本地正文。")
    case .invalidResponse:
      return BrowserWorkbenchFailure(status: 409, message: "翻译服务返回的内容无法安全解析，请稍后重试。")
    }
  }
}
