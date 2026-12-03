import Foundation
import PublishingCoreSupport

public enum RSSExternalSyncProtocol: String, CaseIterable, Codable, Identifiable, Sendable {
  case miniflux
  case googleReader

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .miniflux:
      return "Miniflux API v1"
    case .googleReader:
      return "FreshRSS / Google Reader API"
    }
  }

  public var localizedTitle: String { displayName }
}

public struct RSSExternalSyncConfiguration: Codable, Equatable, Sendable {
  public static let defaultsKey = "rss.externalSync.configuration.v1"

  public var isEnabled: Bool
  public var protocolKind: RSSExternalSyncProtocol
  public var serverURLString: String
  public var allowsLoopbackHTTP: Bool

  public init(
    isEnabled: Bool = false,
    protocolKind: RSSExternalSyncProtocol = .miniflux,
    serverURLString: String = "",
    allowsLoopbackHTTP: Bool = false
  ) {
    self.isEnabled = isEnabled
    self.protocolKind = protocolKind
    self.serverURLString = serverURLString
    self.allowsLoopbackHTTP = allowsLoopbackHTTP
  }

  public static func load(defaults: UserDefaults = .standard) -> Self {
    guard let data = defaults.data(forKey: defaultsKey) else { return Self() }
    do {
      return try JSONDecoder().decode(Self.self, from: data)
    } catch {
      return Self()
    }
  }

  public func save(defaults: UserDefaults = .standard) {
    do {
      let data = try JSONEncoder().encode(self)
      defaults.set(data, forKey: Self.defaultsKey)
    } catch {}
  }
}

public struct RSSExternalSubscription: Equatable, Hashable, Sendable {
  public var remoteFeedID: String
  public var title: String
  public var feedURL: URL
  public var siteURL: URL?
  public var folder: String?

  public init(
    remoteFeedID: String, title: String, feedURL: URL, siteURL: URL? = nil, folder: String? = nil
  ) {
    self.remoteFeedID = remoteFeedID
    self.title = title
    self.feedURL = feedURL
    self.siteURL = siteURL
    self.folder = folder
  }
}

public struct RSSExternalEntryState: Equatable, Hashable, Sendable {
  public var remoteEntryID: String
  public var articleURL: URL
  public var title: String
  public var isRead: Bool
  public var isStarred: Bool

  public init(
    remoteEntryID: String, articleURL: URL, title: String, isRead: Bool, isStarred: Bool
  ) {
    self.remoteEntryID = remoteEntryID
    self.articleURL = articleURL
    self.title = title
    self.isRead = isRead
    self.isStarred = isStarred
  }
}

public struct RSSExternalSyncPullResult: Equatable, Sendable {
  public var subscriptions: [RSSExternalSubscription]
  public var entries: [RSSExternalEntryState]

  public init(subscriptions: [RSSExternalSubscription], entries: [RSSExternalEntryState]) {
    self.subscriptions = subscriptions
    self.entries = entries
  }
}

public struct RSSExternalSyncReconciliationSummary: Equatable, Sendable {
  public var addedFeedsCount: Int
  public var matchedFeedsCount: Int
  public var updatedReadCount: Int
  public var updatedStarredCount: Int

  public init(
    addedFeedsCount: Int, matchedFeedsCount: Int, updatedReadCount: Int, updatedStarredCount: Int
  ) {
    self.addedFeedsCount = addedFeedsCount
    self.matchedFeedsCount = matchedFeedsCount
    self.updatedReadCount = updatedReadCount
    self.updatedStarredCount = updatedStarredCount
  }
}

public enum RSSExternalSyncError: Error, LocalizedError, Equatable, Sendable {
  case disabled
  case invalidServerURL
  case missingToken
  case httpFailure(Int)
  case responseTooLarge
  case invalidPayload

  public var errorDescription: String? {
    switch self {
    case .disabled:
      return CoreL10n.text("外部 RSS 同步尚未启用。")
    case .invalidServerURL:
      return CoreL10n.text("同步服务地址无效，请使用 HTTPS 地址（本机调试时可显式允许 loopback HTTP）。")
    case .missingToken:
      return CoreL10n.text("请先配置同步服务的 API Token。")
    case .httpFailure(let statusCode):
      return CoreL10n.format("同步服务返回 HTTP %d。", statusCode)
    case .responseTooLarge:
      return CoreL10n.text("同步服务返回体积超过安全上限。")
    case .invalidPayload:
      return CoreL10n.text("同步服务返回了无法解析的 JSON 数据。")
    }
  }
}

public protocol RSSExternalSyncTransport: Sendable {
  func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// Opt-in bidirectional sync adapter for Miniflux API v1 and FreshRSS / Google
/// Reader API endpoints. Enforces strict HTTPS (or opt-in loopback HTTP),
/// bounded payload sizes, and caller-owned Keychain token storage.
public struct RSSExternalSyncService: Sendable {
  public static let maximumResponseByteCount = 8 * 1_024 * 1_024
  private let transport: any RSSExternalSyncTransport

  public init() {
    self.transport = PinnedRSSExternalSyncTransport()
  }

  public init(transport: any RSSExternalSyncTransport) {
    self.transport = transport
  }

  public static func validatedBaseURL(
    from raw: String,
    allowsLoopbackHTTP: Bool
  ) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      trimmed.utf8.count <= 2_048,
      var components = URLComponents(string: trimmed),
      components.query == nil, components.fragment == nil
    else { return nil }

    while components.path.hasSuffix("/") && components.path.count > 1 {
      components.path.removeLast()
    }
    if components.path == "/" {
      components.path = ""
    }
    guard let candidate = components.url else { return nil }
    return validatedSyncURL(candidate, allowsLoopbackHTTP: allowsLoopbackHTTP)
  }

  private func validatedEndpoint(
    configuration: RSSExternalSyncConfiguration,
    token: String
  ) throws -> (baseURL: URL, token: String, allowsLoopback: Bool) {
    guard configuration.isEnabled else { throw RSSExternalSyncError.disabled }
    guard
      let baseURL = Self.validatedBaseURL(
        from: configuration.serverURLString,
        allowsLoopbackHTTP: configuration.allowsLoopbackHTTP
      )
    else { throw RSSExternalSyncError.invalidServerURL }
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedToken.isEmpty else { throw RSSExternalSyncError.missingToken }
    return (baseURL, trimmedToken, configuration.allowsLoopbackHTTP)
  }

  public func pull(
    configuration: RSSExternalSyncConfiguration,
    token: String,
    entryLimit: Int = 200
  ) async throws -> RSSExternalSyncPullResult {
    let (baseURL, trimmedToken, allowsLoopback) = try validatedEndpoint(
      configuration: configuration, token: token)
    let clampedLimit = min(max(entryLimit, 1), 500)
    switch configuration.protocolKind {
    case .miniflux:
      return try await pullMiniflux(
        baseURL: baseURL, token: trimmedToken, limit: clampedLimit, allowsLoopback: allowsLoopback)
    case .googleReader:
      return try await pullGoogleReader(
        baseURL: baseURL, token: trimmedToken, limit: clampedLimit, allowsLoopback: allowsLoopback)
    }
  }

  public func pushReadState(
    configuration: RSSExternalSyncConfiguration,
    token: String,
    remoteEntryIDs: [String],
    isRead: Bool
  ) async throws {
    guard !remoteEntryIDs.isEmpty else { return }
    let (baseURL, trimmedToken, allowsLoopback) = try validatedEndpoint(
      configuration: configuration, token: token)

    switch configuration.protocolKind {
    case .miniflux:
      let ids = remoteEntryIDs.compactMap(Int64.init)
      guard !ids.isEmpty else { return }
      var request = try makeRequest(
        baseURL: baseURL,
        relativePath: "/v1/entries",
        method: "PUT",
        token: trimmedToken,
        protocolKind: .miniflux,
        allowsLoopback: allowsLoopback
      )
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      let body = MinifluxEntriesUpdatePayload(
        entryIDs: ids,
        status: isRead ? "read" : "unread"
      )
      request.httpBody = try JSONEncoder().encode(body)
      _ = try await execute(request, allowsLoopback: allowsLoopback)

    case .googleReader:
      try await postGoogleReaderEditTag(
        baseURL: baseURL,
        token: trimmedToken,
        itemIDs: remoteEntryIDs,
        tag: "user/-/state/com.google/read",
        add: isRead,
        allowsLoopback: allowsLoopback
      )
    }
  }

  public func pushStarredState(
    configuration: RSSExternalSyncConfiguration,
    token: String,
    remoteEntryID: String,
    isStarred: Bool
  ) async throws {
    let (baseURL, trimmedToken, allowsLoopback) = try validatedEndpoint(
      configuration: configuration, token: token)

    switch configuration.protocolKind {
    case .miniflux:
      guard let numericID = Int64(remoteEntryID) else {
        throw RSSExternalSyncError.invalidPayload
      }
      let request = try makeRequest(
        baseURL: baseURL,
        relativePath: "/v1/entries/\(numericID)/bookmark",
        method: "PUT",
        token: trimmedToken,
        protocolKind: .miniflux,
        allowsLoopback: allowsLoopback
      )
      _ = try await execute(request, allowsLoopback: allowsLoopback)

    case .googleReader:
      try await postGoogleReaderEditTag(
        baseURL: baseURL,
        token: trimmedToken,
        itemIDs: [remoteEntryID],
        tag: "user/-/state/com.google/starred",
        add: isStarred,
        allowsLoopback: allowsLoopback
      )
    }
  }

  @MainActor
  public static func applyPullResult(
    _ result: RSSExternalSyncPullResult,
    to store: RSSReaderStore
  ) -> RSSExternalSyncReconciliationSummary {
    var addedFeeds = 0
    var matchedFeeds = 0
    let existingFeedURLs = Set(store.feeds.map { canonicalURLKey($0.url) })
    var seenKeys = existingFeedURLs

    for sub in result.subscriptions {
      let key = canonicalURLKey(sub.feedURL)
      if seenKeys.contains(key) {
        matchedFeeds += 1
        continue
      }
      do {
        _ = try store.addFeed(
          url: sub.feedURL,
          title: sub.title,
          siteURL: sub.siteURL,
          folder: sub.folder
        )
        seenKeys.insert(key)
        addedFeeds += 1
      } catch {
        continue
      }
    }

    var updatedRead = 0
    var updatedStarred = 0
    let remoteByURL = Dictionary(
      result.entries.map { (canonicalURLKey($0.articleURL), $0) },
      uniquingKeysWith: { first, _ in first }
    )

    for header in store.articleHeaders {
      guard let link = header.link, let remote = remoteByURL[canonicalURLKey(link)] else {
        continue
      }
      let localIsRead = header.readAt != nil
      if localIsRead != remote.isRead {
        store.markRead(header.id, isRead: remote.isRead)
        updatedRead += 1
      }
      if header.isStarred != remote.isStarred {
        store.toggleStarred(header.id)
        updatedStarred += 1
      }
    }

    return RSSExternalSyncReconciliationSummary(
      addedFeedsCount: addedFeeds,
      matchedFeedsCount: matchedFeeds,
      updatedReadCount: updatedRead,
      updatedStarredCount: updatedStarred
    )
  }

  private func pullMiniflux(
    baseURL: URL,
    token: String,
    limit: Int,
    allowsLoopback: Bool
  ) async throws -> RSSExternalSyncPullResult {
    let feedsReq = try makeRequest(
      baseURL: baseURL, relativePath: "/v1/feeds", method: "GET",
      token: token, protocolKind: .miniflux, allowsLoopback: allowsLoopback)
    let feedsData = try await execute(feedsReq, allowsLoopback: allowsLoopback)
    let feedsResponse: [MinifluxFeedDTO]
    do {
      feedsResponse = try JSONDecoder().decode([MinifluxFeedDTO].self, from: feedsData)
    } catch {
      throw RSSExternalSyncError.invalidPayload
    }

    let entriesReq = try makeRequest(
      baseURL: baseURL,
      relativePath: "/v1/entries?limit=\(limit)&order=published_at&direction=desc",
      method: "GET",
      token: token,
      protocolKind: .miniflux,
      allowsLoopback: allowsLoopback
    )
    let entriesData = try await execute(entriesReq, allowsLoopback: allowsLoopback)
    let entriesResponse: MinifluxEntriesDTO
    do {
      entriesResponse = try JSONDecoder().decode(MinifluxEntriesDTO.self, from: entriesData)
    } catch {
      throw RSSExternalSyncError.invalidPayload
    }

    let subscriptions = feedsResponse.compactMap { feed -> RSSExternalSubscription? in
      guard let feedURL = URL(string: feed.feedURL) else { return nil }
      let siteURL = feed.siteURL.flatMap(URL.init(string:))
      return RSSExternalSubscription(
        remoteFeedID: String(feed.id),
        title: feed.title,
        feedURL: feedURL,
        siteURL: siteURL,
        folder: feed.category?.title
      )
    }
    let entries = entriesResponse.entries.compactMap { entry -> RSSExternalEntryState? in
      guard let url = URL(string: entry.url) else { return nil }
      return RSSExternalEntryState(
        remoteEntryID: String(entry.id),
        articleURL: url,
        title: entry.title,
        isRead: entry.status.lowercased() == "read",
        isStarred: entry.starred
      )
    }
    return RSSExternalSyncPullResult(subscriptions: subscriptions, entries: entries)
  }

  private func pullGoogleReader(
    baseURL: URL,
    token: String,
    limit: Int,
    allowsLoopback: Bool
  ) async throws -> RSSExternalSyncPullResult {
    let subsReq = try makeRequest(
      baseURL: baseURL,
      relativePath: "/reader/api/0/subscription/list?output=json",
      method: "GET",
      token: token,
      protocolKind: .googleReader,
      allowsLoopback: allowsLoopback
    )
    let subsData = try await execute(subsReq, allowsLoopback: allowsLoopback)
    let subsDTO: GReaderSubscriptionsDTO
    do {
      subsDTO = try JSONDecoder().decode(GReaderSubscriptionsDTO.self, from: subsData)
    } catch {
      throw RSSExternalSyncError.invalidPayload
    }

    let streamReq = try makeRequest(
      baseURL: baseURL,
      relativePath:
        "/reader/api/0/stream/contents/user/-/state/com.google/reading-list?output=json&n=\(limit)",
      method: "GET",
      token: token,
      protocolKind: .googleReader,
      allowsLoopback: allowsLoopback
    )
    let streamData = try await execute(streamReq, allowsLoopback: allowsLoopback)
    let streamDTO: GReaderStreamDTO
    do {
      streamDTO = try JSONDecoder().decode(GReaderStreamDTO.self, from: streamData)
    } catch {
      throw RSSExternalSyncError.invalidPayload
    }

    let subscriptions = subsDTO.subscriptions.compactMap { sub -> RSSExternalSubscription? in
      let rawURL = sub.url ?? sub.id.replacingOccurrences(of: "feed/", with: "")
      guard let feedURL = URL(string: rawURL) else { return nil }
      let siteURL = sub.htmlUrl.flatMap(URL.init(string:))
      return RSSExternalSubscription(
        remoteFeedID: sub.id,
        title: sub.title,
        feedURL: feedURL,
        siteURL: siteURL,
        folder: sub.categories?.first?.label
      )
    }
    let entries = streamDTO.items.compactMap { item -> RSSExternalEntryState? in
      let linkText = item.canonical?.first?.href ?? item.alternate?.first?.href
      guard let linkText, let articleURL = URL(string: linkText) else { return nil }
      let categories = item.categories ?? []
      let isRead = categories.contains { $0.hasSuffix("/state/com.google/read") }
      let isStarred = categories.contains { $0.hasSuffix("/state/com.google/starred") }
      return RSSExternalEntryState(
        remoteEntryID: item.id,
        articleURL: articleURL,
        title: item.title ?? "",
        isRead: isRead,
        isStarred: isStarred
      )
    }
    return RSSExternalSyncPullResult(subscriptions: subscriptions, entries: entries)
  }

  private func postGoogleReaderEditTag(
    baseURL: URL,
    token: String,
    itemIDs: [String],
    tag: String,
    add: Bool,
    allowsLoopback: Bool
  ) async throws {
    var request = try makeRequest(
      baseURL: baseURL,
      relativePath: "/reader/api/0/edit-tag",
      method: "POST",
      token: token,
      protocolKind: .googleReader,
      allowsLoopback: allowsLoopback
    )
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var queryItems = itemIDs.map { URLQueryItem(name: "i", value: $0) }
    queryItems.append(URLQueryItem(name: add ? "a" : "r", value: tag))
    var form = URLComponents()
    form.queryItems = queryItems
    request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
    _ = try await execute(request, allowsLoopback: allowsLoopback)
  }

  private func makeRequest(
    baseURL: URL,
    relativePath: String,
    method: String,
    token: String,
    protocolKind: RSSExternalSyncProtocol,
    allowsLoopback: Bool
  ) throws -> URLRequest {
    guard let rawURL = URL(string: baseURL.absoluteString + relativePath),
      let url = Self.validatedSyncURL(rawURL, allowsLoopbackHTTP: allowsLoopback)
    else {
      throw RSSExternalSyncError.invalidServerURL
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    switch protocolKind {
    case .miniflux:
      request.setValue(token, forHTTPHeaderField: "X-Auth-Token")
    case .googleReader:
      request.setValue("GoogleLogin auth=\(token)", forHTTPHeaderField: "Authorization")
    }
    return request
  }

  private func execute(_ request: URLRequest, allowsLoopback: Bool) async throws -> Data {
    let (data, response): (Data, URLResponse)
    if let policyTransport = transport as? any RSSExternalSyncPolicyAwareTransport {
      (data, response) = try await policyTransport.data(
        for: request, allowsLoopback: allowsLoopback)
    } else {
      (data, response) = try await transport.data(for: request)
    }
    guard data.count <= Self.maximumResponseByteCount else {
      throw RSSExternalSyncError.responseTooLarge
    }
    guard let http = response as? HTTPURLResponse else { throw RSSExternalSyncError.invalidPayload }
    guard (200...299).contains(http.statusCode) else {
      throw RSSExternalSyncError.httpFailure(http.statusCode)
    }
    return data
  }

  private static func canonicalURLKey(_ url: URL) -> String {
    var raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while raw.hasSuffix("/") && raw.count > 8 { raw.removeLast() }
    return raw
  }
}

private struct MinifluxCategoryDTO: Decodable { let title: String }
private struct MinifluxFeedDTO: Decodable {
  let id: Int64
  let title, feedURL: String
  let siteURL: String?
  let category: MinifluxCategoryDTO?
  enum CodingKeys: String, CodingKey {
    case id, title, category
    case feedURL = "feed_url"
    case siteURL = "site_url"
  }
}
private struct MinifluxEntryDTO: Decodable {
  let id: Int64
  let title, url, status: String
  let starred: Bool
}
private struct MinifluxEntriesDTO: Decodable { let entries: [MinifluxEntryDTO] }
private struct MinifluxEntriesUpdatePayload: Encodable {
  let entryIDs: [Int64]
  let status: String
  enum CodingKeys: String, CodingKey {
    case status
    case entryIDs = "entry_ids"
  }
}
private struct GReaderCategoryDTO: Decodable { let label: String? }
private struct GReaderSubscriptionDTO: Decodable {
  let id, title: String
  let url, htmlUrl: String?
  let categories: [GReaderCategoryDTO]?
}
private struct GReaderSubscriptionsDTO: Decodable { let subscriptions: [GReaderSubscriptionDTO] }
private struct GReaderLinkDTO: Decodable { let href: String }
private struct GReaderItemDTO: Decodable {
  let id: String
  let title: String?
  let categories: [String]?
  let canonical, alternate: [GReaderLinkDTO]?
}
private struct GReaderStreamDTO: Decodable { let items: [GReaderItemDTO] }
