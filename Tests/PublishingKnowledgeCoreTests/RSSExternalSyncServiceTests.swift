import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class RSSExternalSyncServiceTests: XCTestCase {
  func testURLValidationRequiresHTTPSUnlessLoopbackOptedIn() {
    XCTAssertNotNil(
      RSSExternalSyncService.validatedBaseURL(
        from: "https://miniflux.example.com/", allowsLoopbackHTTP: false))
    XCTAssertNil(
      RSSExternalSyncService.validatedBaseURL(
        from: "http://miniflux.example.com", allowsLoopbackHTTP: false))
    XCTAssertNil(
      RSSExternalSyncService.validatedBaseURL(
        from: "http://miniflux.example.com", allowsLoopbackHTTP: true))
    XCTAssertNil(
      RSSExternalSyncService.validatedBaseURL(
        from: "http://127.0.0.1:8080", allowsLoopbackHTTP: false))
    XCTAssertNotNil(
      RSSExternalSyncService.validatedBaseURL(
        from: "http://127.0.0.1:8080/", allowsLoopbackHTTP: true))
    XCTAssertNil(
      RSSExternalSyncService.validatedBaseURL(
        from: "https://user:pass@miniflux.example.com", allowsLoopbackHTTP: false))
  }

  func testSyncUsesValidatedAddressesForEachSameOriginRead() async throws {
    let address = try XCTUnwrap(KnowledgeResolvedAddress(presentation: "1.1.1.1"))
    let request = URLRequest(url: try XCTUnwrap(URL(string: "https://reader.example/feeds")))
    let transport = PinnedRSSExternalSyncTransport(
      resolver: { host in
        XCTAssertEqual(host, "reader.example")
        return [address]
      },
      exchange: { actual, addresses, limit in
        XCTAssertEqual(addresses, [address])
        XCTAssertEqual(limit, RSSExternalSyncService.maximumResponseByteCount)
        if actual.url?.path == "/feeds" {
          return KnowledgePinnedHTTPResponse(
            data: Data(), statusCode: 302, headerFields: ["location": "/api/feeds"])
        }
        XCTAssertEqual(actual.url?.path, "/api/feeds")
        return KnowledgePinnedHTTPResponse(
          data: Data("[]".utf8), statusCode: 200, headerFields: [:])
      }
    )

    let (data, response) = try await transport.data(for: request)
    XCTAssertEqual(data, Data("[]".utf8))
    XCTAssertEqual(response.url?.path, "/api/feeds")
  }

  func testMinifluxPullAndPushRequests() async throws {
    let recorder = MockTransport { request in
      let path = request.url?.path ?? ""
      XCTAssertEqual(request.value(forHTTPHeaderField: "X-Auth-Token"), "mf-secret-token")
      if request.httpMethod == "GET" && path == "/v1/feeds" {
        let json = """
          [{"id":42,"title":"Swift Evolution","feed_url":"https://swift.org/atom.xml","site_url":"https://swift.org","category":{"title":"Dev"}}]
          """
        return (Data(json.utf8), try Self.httpResponse(url: request.url, status: 200))
      }
      if request.httpMethod == "GET" && path == "/v1/entries" {
        let json = """
          {"entries":[{"id":1001,"title":"Swift 6","url":"https://swift.org/blog/swift-6/","status":"read","starred":true},{"id":1002,"title":"bad","url":"javascript:void(0)","status":"read","starred":false}]}
          """
        return (Data(json.utf8), try Self.httpResponse(url: request.url, status: 200))
      }
      if request.httpMethod == "PUT" && path == "/v1/entries" {
        return (Data("{}".utf8), try Self.httpResponse(url: request.url, status: 204))
      }
      if request.httpMethod == "GET" && path == "/v1/entries/1001" {
        let state = #"{"id":1001,"starred":true}"#
        return (Data(state.utf8), try Self.httpResponse(url: request.url, status: 200))
      }
      if request.httpMethod == "PUT" && path == "/v1/entries/1001/bookmark" {
        return (Data("{}".utf8), try Self.httpResponse(url: request.url, status: 204))
      }
      return (Data(), try Self.httpResponse(url: request.url, status: 404))
    }

    let service = RSSExternalSyncService(transport: recorder)
    let config = RSSExternalSyncConfiguration(
      isEnabled: true,
      protocolKind: .miniflux,
      serverURLString: "https://miniflux.example.com"
    )
    let pulled = try await service.pull(configuration: config, token: "mf-secret-token")
    XCTAssertEqual(pulled.subscriptions.count, 1)
    XCTAssertEqual(pulled.subscriptions[0].folder, "Dev")
    XCTAssertEqual(pulled.entries.count, 1)
    XCTAssertTrue(pulled.entries[0].isRead)
    XCTAssertTrue(pulled.entries[0].isStarred)

    try await service.pushReadState(
      configuration: config, token: "mf-secret-token", remoteEntryIDs: ["1001"], isRead: true)
    try await service.pushStarredState(
      configuration: config, token: "mf-secret-token", remoteEntryID: "1001", isStarred: true)
    try await service.pushStarredState(
      configuration: config, token: "mf-secret-token", remoteEntryID: "1001", isStarred: false)

    let methods = await recorder.recordedRequests.map {
      "\($0.httpMethod ?? "") \($0.url?.path ?? "")"
    }
    XCTAssertEqual(
      methods,
      [
        "GET /v1/feeds", "GET /v1/entries", "PUT /v1/entries", "GET /v1/entries/1001",
        "GET /v1/entries/1001", "PUT /v1/entries/1001/bookmark",
      ]
    )
  }

  func testGoogleReaderFreshRSSPullAndPushRequests() async throws {
    let recorder = MockTransport { request in
      let path = request.url?.path ?? ""
      XCTAssertEqual(
        request.value(forHTTPHeaderField: "Authorization"), "GoogleLogin auth=freshrss-tok")
      if path.hasSuffix("/reader/api/0/subscription/list") {
        let json = """
          {"subscriptions":[{"id":"feed/1","title":"Tech Blog","url":"https://blog.example.com/rss","htmlUrl":"https://blog.example.com","categories":[{"label":"Tech"}]}]}
          """
        return (Data(json.utf8), try Self.httpResponse(url: request.url, status: 200))
      }
      if path.hasSuffix("/reader/api/0/stream/contents/user/-/state/com.google/reading-list") {
        let json = """
          {"items":[{"id":"tag:google.com,2005:reader/item/abc","title":"Hello","categories":["user/-/state/com.google/read","user/-/state/com.google/starred"],"canonical":[{"href":"https://blog.example.com/hello"}]}]}
          """
        return (Data(json.utf8), try Self.httpResponse(url: request.url, status: 200))
      }
      if request.httpMethod == "POST" && path.hasSuffix("/reader/api/0/edit-tag") {
        return (Data("OK".utf8), try Self.httpResponse(url: request.url, status: 200))
      }
      return (Data(), try Self.httpResponse(url: request.url, status: 404))
    }

    let service = RSSExternalSyncService(transport: recorder)
    let config = RSSExternalSyncConfiguration(
      isEnabled: true,
      protocolKind: .googleReader,
      serverURLString: "https://freshrss.example.com/api/greader.php"
    )
    let pulled = try await service.pull(configuration: config, token: "freshrss-tok")
    XCTAssertEqual(pulled.subscriptions.count, 1)
    XCTAssertEqual(pulled.subscriptions[0].title, "Tech Blog")
    XCTAssertEqual(pulled.entries.count, 1)
    XCTAssertTrue(pulled.entries[0].isRead)
    XCTAssertTrue(pulled.entries[0].isStarred)

    try await service.pushReadState(
      configuration: config,
      token: "freshrss-tok",
      remoteEntryIDs: ["tag:google.com,2005:reader/item/abc"],
      isRead: false
    )
    let lastBody = await recorder.recordedRequests.last?.httpBody.map {
      String(decoding: $0, as: UTF8.self)
    }
    XCTAssertTrue(lastBody?.contains("r=user/-/state/com.google/read") == true)
  }

  @MainActor
  func testApplyPullResultAddsSubscriptionsAndReconcilesState() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSExternalSyncTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: tempDir) } catch {}
    }

    let suiteName = "RSSExternalSyncTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = RSSReaderStore(
      fileURL: tempDir.appendingPathComponent("reader.sqlite"),
      userDefaults: defaults
    )
    let feedURL = try XCTUnwrap(URL(string: "https://example.com/feed.xml"))
    let pull = RSSExternalSyncPullResult(
      subscriptions: [
        RSSExternalSubscription(
          remoteFeedID: "1",
          title: "Example Feed",
          feedURL: feedURL,
          folder: "News"
        )
      ],
      entries: []
    )
    let firstSummary = RSSExternalSyncService.applyPullResult(pull, to: store)
    XCTAssertEqual(firstSummary.addedFeedsCount, 1)
    XCTAssertEqual(store.feeds.count, 1)

    let secondSummary = RSSExternalSyncService.applyPullResult(pull, to: store)
    XCTAssertEqual(secondSummary.addedFeedsCount, 0)
    XCTAssertEqual(secondSummary.matchedFeedsCount, 1)
  }

  private static func httpResponse(url: URL?, status: Int) throws -> HTTPURLResponse {
    try XCTUnwrap(
      HTTPURLResponse(
        url: url ?? URL(fileURLWithPath: "/"),
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: nil
      )
    )
  }

  private actor MockTransport: RSSExternalSyncTransport {
    let handler: @Sendable (URLRequest) throws -> (Data, URLResponse)
    var recordedRequests: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)) {
      self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
      recordedRequests.append(request)
      return try handler(request)
    }
  }
}
