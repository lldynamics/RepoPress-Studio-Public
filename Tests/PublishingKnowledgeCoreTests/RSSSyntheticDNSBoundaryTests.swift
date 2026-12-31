import Foundation
import XCTest
import os

@testable import PublishingKnowledgeCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

final class RSSSyntheticDNSBoundaryTests: XCTestCase {
  private actor TransportProbe {
    private var requests: [URLRequest] = []
    private var addressBatches: [[KnowledgeResolvedAddress]] = []
    private var responses: [KnowledgePinnedHTTPResponse]

    init(responses: [KnowledgePinnedHTTPResponse]) {
      self.responses = responses
    }

    func send(
      request: URLRequest,
      addresses: [KnowledgeResolvedAddress]
    ) throws -> KnowledgePinnedHTTPResponse {
      requests.append(request)
      addressBatches.append(addresses)
      guard !responses.isEmpty else {
        throw ProbeError.exhausted
      }
      return responses.removeFirst()
    }

    func snapshot() -> (requests: [URLRequest], addresses: [[KnowledgeResolvedAddress]]) {
      (requests, addressBatches)
    }
  }

  private enum ProbeError: Error {
    case exhausted
  }

  private func address(_ text: String) throws -> KnowledgeResolvedAddress {
    try XCTUnwrap(KnowledgeResolvedAddress(presentation: text))
  }

  private func url(_ text: String) throws -> URL {
    try XCTUnwrap(URL(string: text))
  }

  private func response(
    status: Int = 200,
    headers: [String: String] = [:],
    body: String = "ok"
  ) -> KnowledgePinnedHTTPResponse {
    KnowledgePinnedHTTPResponse(
      data: Data(body.utf8),
      statusCode: status,
      headerFields: headers
    )
  }

  private func request(_ url: URL) -> URLRequest {
    URLRequest(url: url)
  }

  func testBenchmarkAddressInEachIPv4HalfIsRejectedBeforeTransport() async throws {
    for literal in ["198.18.0.1", "198.19.255.254", "::ffff:198.18.0.1", "::ffff:198.19.255.254"] {
      let synthetic = try address(literal)
      let probe = TransportProbe(responses: [response()])
      do {
        _ = try await RSSNetworkHTTPClient.data(
          for: request(try url("https://feed.example/feed")),
          maximumByteCount: 1_024,
          allowsPrivateNetworkAccess: false,
          resolver: { _ in [synthetic] },
          transport: { request, addresses, _ in
            try await probe.send(request: request, addresses: addresses)
          }
        )
        XCTFail("Expected benchmark address rejection for \(literal)")
      } catch {
        XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
      }
      let recorded = await probe.snapshot()
      XCTAssertTrue(recorded.requests.isEmpty, "Transport ran for \(literal)")
    }
  }

  func testMixedPublicAndBenchmarkAnswersAreRejectedBeforeAddressTruncation() async throws {
    let publicAddress = try address("1.1.1.1")
    let privateNinth = try address("198.18.0.9")
    let firstSeven = try (0..<7).map { try address("8.8.4.\($0 + 1)") }
    let answers = [publicAddress] + firstSeven + [privateNinth]
    let probe = TransportProbe(responses: [response()])

    do {
      _ = try await RSSNetworkHTTPClient.data(
        for: request(try url("https://mixed.example/feed")),
        maximumByteCount: 1_024,
        allowsPrivateNetworkAccess: false,
        resolver: { _ in answers },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        }
      )
      XCTFail("A non-public answer after the transport address cap must reject the host")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }

    let recorded = await probe.snapshot()
    XCTAssertTrue(recorded.requests.isEmpty)
  }

  func testAllRedirectStatusCodesRejectSyntheticDestinationBeforeSecondTransport() async throws {
    let publicAddress = try address("1.1.1.1")
    let syntheticAddress = try address("198.18.1.4")
    for status in [301, 302, 303, 307, 308] {
      let probe = TransportProbe(responses: [
        response(status: status, headers: ["location": "https://synthetic.example/next"])
      ])
      do {
        _ = try await RSSNetworkHTTPClient.data(
          for: request(try url("https://public.example/feed")),
          maximumByteCount: 1_024,
          allowsPrivateNetworkAccess: false,
          resolver: { host in host == "public.example" ? [publicAddress] : [syntheticAddress] },
          transport: { request, addresses, _ in
            try await probe.send(request: request, addresses: addresses)
          }
        )
        XCTFail("Expected synthetic redirect rejection for HTTP \(status)")
      } catch {
        XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
      }
      let recorded = await probe.snapshot()
      XCTAssertEqual(recorded.requests.count, 1, "Unexpected transport count for HTTP \(status)")
    }
  }

  func testPermanentDowngradeIsRejectedBeforeResolvingOrPersistingDestination() async throws {
    let publicAddress = try address("1.1.1.1")
    let probe = TransportProbe(responses: [
      response(status: 301, headers: ["location": "http://downgrade.example/feed"])
    ])
    do {
      _ = try await RSSNetworkHTTPClient.dataWithMetadata(
        for: request(try url("https://public.example/feed")),
        maximumByteCount: 1_024, allowsPrivateNetworkAccess: false,
        resolver: { host in
          XCTAssertEqual(host, "public.example")
          return [publicAddress]
        },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        })
      XCTFail("A downgrade must not become a permanent feed URL")
    } catch RSSReaderError.network {}
    let recorded = await probe.snapshot()
    XCTAssertEqual(recorded.requests.count, 1)
  }

  func testPublicRedirectUsesValidatedAddressesAndDropsConditionalHeaders() async throws {
    let first = try address("1.1.1.1")
    let second = try address("8.8.8.8")
    let probe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://cdn.example/final"]),
      response(headers: ["content-type": "application/rss+xml"], body: "<rss/>"),
    ])
    var original = request(try url("https://feed.example/start"))
    original.setValue("tag", forHTTPHeaderField: "If-None-Match")
    original.setValue("yesterday", forHTTPHeaderField: "If-Modified-Since")

    _ = try await RSSNetworkHTTPClient.data(
      for: original,
      maximumByteCount: 1_024,
      allowsPrivateNetworkAccess: false,
      resolver: { host in host == "feed.example" ? [first] : [second] },
      transport: { request, addresses, _ in
        try await probe.send(request: request, addresses: addresses)
      }
    )

    let recorded = await probe.snapshot()
    XCTAssertEqual(recorded.requests.count, 2)
    XCTAssertEqual(recorded.addresses, [[first], [second]])
    XCTAssertNil(recorded.requests[1].value(forHTTPHeaderField: "If-None-Match"))
    XCTAssertNil(recorded.requests[1].value(forHTTPHeaderField: "If-Modified-Since"))
  }

  func testPrivateOptInAllowsSameOriginSyntheticRedirectAndRejectsCrossOriginPrivateRedirect()
    async throws
  {
    let first = try address("198.18.0.3")
    let second = try address("198.19.255.2")
    let resolveCount = OSAllocatedUnfairLock(initialState: 0)
    let sameOriginProbe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://synthetic.example:443/next"]),
      response(body: "allowed"),
    ])

    let (data, _) = try await RSSNetworkHTTPClient.data(
      for: request(try url("https://synthetic.example/feed")),
      maximumByteCount: 1_024,
      allowsPrivateNetworkAccess: true,
      resolver: { _ in
        let attempt = resolveCount.withLock { count -> Int in
          count += 1
          return count
        }
        return attempt == 1 ? [first] : [second]
      },
      transport: { request, addresses, _ in
        try await sameOriginProbe.send(request: request, addresses: addresses)
      }
    )

    let sameOriginRecorded = await sameOriginProbe.snapshot()
    XCTAssertEqual(String(decoding: data, as: UTF8.self), "allowed")
    XCTAssertEqual(sameOriginRecorded.requests.count, 2)
    XCTAssertEqual(sameOriginRecorded.addresses, [[first], [second]])

    let crossOriginProbe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://other-synthetic.example/next"]),
      response(body: "blocked"),
    ])
    do {
      _ = try await RSSNetworkHTTPClient.data(
        for: request(try url("https://198.18.0.3/feed")),
        maximumByteCount: 1_024,
        allowsPrivateNetworkAccess: true,
        resolver: { _ in [second] },
        transport: { request, addresses, _ in
          try await crossOriginProbe.send(request: request, addresses: addresses)
        }
      )
      XCTFail("Expected cross-origin private redirect rejection")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let crossOriginRecorded = await crossOriginProbe.snapshot()
    XCTAssertEqual(crossOriginRecorded.requests.count, 1)
  }

  func testPrivateOptInAllowsSameOriginSyntheticRedirect() async throws {
    let first = try address("198.18.0.3")
    let probe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://198.18.0.3/next"]),
      response(body: "allowed"),
    ])

    let (data, _) = try await RSSNetworkHTTPClient.data(
      for: request(try url("https://198.18.0.3/feed")),
      maximumByteCount: 1_024,
      allowsPrivateNetworkAccess: true,
      resolver: { _ in
        XCTFail("A literal address needs no DNS lookup")
        return []
      },
      transport: { request, addresses, _ in
        try await probe.send(request: request, addresses: addresses)
      }
    )

    let recorded = await probe.snapshot()
    XCTAssertEqual(String(decoding: data, as: UTF8.self), "allowed")
    XCTAssertEqual(recorded.requests.count, 2)
    XCTAssertEqual(recorded.addresses, [[first], [first]])
  }

  func testPrivateOptInRejectsCrossOriginSyntheticRedirect() async throws {
    let destination = try address("198.19.255.2")
    let probe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://synthetic.example/next"])
    ])
    do {
      _ = try await RSSNetworkHTTPClient.data(
        for: request(try url("https://198.18.0.3/feed")),
        maximumByteCount: 1_024,
        allowsPrivateNetworkAccess: true,
        resolver: { _ in [destination] },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        }
      )
      XCTFail("Expected the private cross-origin redirect to be rejected")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let recorded = await probe.snapshot()
    XCTAssertEqual(recorded.requests.count, 1)
  }

  func testResolverFailureAndEmptyAnswersNeverCallTransport() async throws {
    let probe = TransportProbe(responses: [response()])
    let resolvers: [RSSNetworkURLPolicy.Resolver] = [
      { _ in throw ProbeError.exhausted },
      { _ in [] },
    ]
    for resolver in resolvers {
      do {
        _ = try await RSSNetworkHTTPClient.data(
          for: request(try url("https://unresolved.example/feed")),
          maximumByteCount: 1_024,
          allowsPrivateNetworkAccess: false,
          resolver: resolver,
          transport: { request, addresses, _ in
            try await probe.send(request: request, addresses: addresses)
          }
        )
        XCTFail("Resolver failure or empty answers should fail closed")
      } catch let error as RSSReaderError {
        guard case .network = error else {
          XCTFail("Expected resolver failure to be reported as a network error, got \(error)")
          continue
        }
      } catch {
        XCTFail("Expected RSSReaderError.network, got \(error)")
      }
    }
    let recorded = await probe.snapshot()
    XCTAssertTrue(recorded.requests.isEmpty)
  }

  func testArticlePageAndCoverUseSharedBoundaryForSyntheticInitialAndRedirectURLs() async throws {
    let synthetic = try address("198.18.0.8")
    let publicAddress = try address("8.8.8.8")

    func sharedDownload(probe: TransportProbe) -> RSSArticlePageClient.DownloadOperation {
      { request, limit, allowsPrivate in
        try await RSSNetworkHTTPClient.data(
          for: request,
          maximumByteCount: limit,
          allowsPrivateNetworkAccess: allowsPrivate,
          resolver: { host in host == "reader.example" ? [publicAddress] : [synthetic] },
          transport: { request, addresses, _ in
            try await probe.send(request: request, addresses: addresses)
          }
        )
      }
    }

    let initialProbe = TransportProbe(responses: [response()])
    let initialPage = RSSArticlePageClient(downloadOperation: sharedDownload(probe: initialProbe))
    do {
      _ = try await initialPage.download(url: try url("https://synthetic.example/article"))
      XCTFail("Synthetic article destination should be rejected")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let initialRequests = await initialProbe.snapshot().requests
    XCTAssertTrue(initialRequests.isEmpty)

    let pageRedirectProbe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://synthetic.example/article"])
    ])
    do {
      _ = try await RSSArticlePageClient(
        downloadOperation: sharedDownload(probe: pageRedirectProbe)
      )
      .download(url: try url("https://reader.example/article"))
      XCTFail("Synthetic article redirect destination should be rejected")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let pageRedirectRequests = await pageRedirectProbe.snapshot().requests
    XCTAssertEqual(pageRedirectRequests.count, 1)

    let coverProbe = TransportProbe(responses: [response()])
    let coverDownload: RSSArticleCoverImageLoader.DownloadOperation = {
      request, limit, allowsPrivate in
      try await RSSNetworkHTTPClient.data(
        for: request,
        maximumByteCount: limit,
        allowsPrivateNetworkAccess: allowsPrivate,
        resolver: { _ in [synthetic] },
        transport: { request, addresses, _ in
          try await coverProbe.send(request: request, addresses: addresses)
        }
      )
    }
    do {
      _ = try await RSSArticleCoverImageLoader(downloadOperation: coverDownload)
        .load(from: try url("https://reader.example/image"))
      XCTFail("Synthetic cover initial destination should be rejected")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let coverRequests = await coverProbe.snapshot().requests
    XCTAssertTrue(coverRequests.isEmpty)

    let coverRedirectProbe = TransportProbe(responses: [
      response(status: 302, headers: ["location": "https://synthetic.example/image"])
    ])
    let publicCoverDownload: RSSArticleCoverImageLoader.DownloadOperation = {
      request, limit, allowsPrivate in
      try await RSSNetworkHTTPClient.data(
        for: request,
        maximumByteCount: limit,
        allowsPrivateNetworkAccess: allowsPrivate,
        resolver: { host in host == "public.example" ? [publicAddress] : [synthetic] },
        transport: { request, addresses, _ in
          try await coverRedirectProbe.send(request: request, addresses: addresses)
        }
      )
    }
    do {
      _ = try await RSSArticleCoverImageLoader(downloadOperation: publicCoverDownload)
        .load(from: try url("https://public.example/image"))
      XCTFail("Synthetic cover redirect destination should be rejected")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let coverRedirectRequests = await coverRedirectProbe.snapshot().requests
    XCTAssertEqual(coverRedirectRequests.count, 1)
  }

  func testCancelledTaskStopsBeforeResolverAndTransport() async throws {
    let probe = TransportProbe(responses: [response()])
    let cancelledRequest = request(try url("https://feed.example/feed"))
    let operation = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await RSSNetworkHTTPClient.data(
        for: cancelledRequest,
        maximumByteCount: 1_024,
        allowsPrivateNetworkAccess: false,
        resolver: { _ in
          XCTFail("Resolver must not run after cancellation")
          return []
        },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        }
      )
    }
    do {
      _ = try await operation.value
      XCTFail("Expected cancellation")
    } catch is CancellationError {
      // Expected.
    } catch {
      XCTFail("Expected CancellationError, got \(error)")
    }
    let recorded = await probe.snapshot()
    XCTAssertTrue(recorded.requests.isEmpty)
  }

  func testAlternateNumericHostCannotBypassSyntheticAddressPolicy() async throws {
    let synthetic = try address("198.18.0.1")
    let probe = TransportProbe(responses: [response()])
    do {
      _ = try await RSSNetworkHTTPClient.data(
        for: request(try url("https://3323068417/feed")),
        maximumByteCount: 1_024,
        allowsPrivateNetworkAccess: false,
        resolver: { _ in [synthetic] },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        }
      )
      XCTFail("Alternate numeric spelling resolving to a benchmark address must be denied")
    } catch {
      XCTAssertEqual(error as? RSSReaderError, .privateNetworkAccessDenied)
    }
    let recorded = await probe.snapshot()
    XCTAssertTrue(recorded.requests.isEmpty)
  }

  func testArticleAndCoverPreserveSuccessfulPublicFlows() async throws {
    let publicAddress = try address("1.1.1.1")
    let probe = TransportProbe(responses: [
      response(headers: ["content-type": "text/html"], body: "<html>article</html>"),
      response(headers: ["content-type": "image/png"], body: "image-bytes"),
    ])
    let pageDownload: RSSArticlePageClient.DownloadOperation = { request, limit, allowsPrivate in
      try await RSSNetworkHTTPClient.data(
        for: request,
        maximumByteCount: limit,
        allowsPrivateNetworkAccess: allowsPrivate,
        resolver: { _ in [publicAddress] },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        }
      )
    }
    let page = RSSArticlePageClient(downloadOperation: pageDownload)
    let pageResult = try await page.download(url: try url("https://reader.example/article"))
    XCTAssertEqual(String(decoding: pageResult.data, as: UTF8.self), "<html>article</html>")

    let coverDownload: RSSArticleCoverImageLoader.DownloadOperation = {
      request, limit, allowsPrivate in
      try await RSSNetworkHTTPClient.data(
        for: request,
        maximumByteCount: limit,
        allowsPrivateNetworkAccess: allowsPrivate,
        resolver: { _ in [publicAddress] },
        transport: { request, addresses, _ in
          try await probe.send(request: request, addresses: addresses)
        }
      )
    }
    let cover = RSSArticleCoverImageLoader(downloadOperation: coverDownload)
    let imageData = try await cover.load(from: try url("https://reader.example/image"))
    XCTAssertEqual(String(decoding: imageData, as: UTF8.self), "image-bytes")
    let recorded = await probe.snapshot()
    XCTAssertEqual(recorded.requests.count, 2)
  }
}
