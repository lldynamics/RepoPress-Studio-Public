import Foundation

struct PinnedRSSExternalSyncTransport: RSSExternalSyncPolicyAwareTransport {
  typealias Exchange =
    @Sendable (URLRequest, [KnowledgeResolvedAddress], Int)
    async throws -> KnowledgePinnedHTTPResponse

  var resolver: RSSNetworkURLPolicy.Resolver = RSSNetworkURLPolicy.defaultResolver
  var exchange: Exchange = { request, addresses, limit in
    try await KnowledgePinnedHTTPSClient.fetchRSSSync(
      request, addresses: addresses, maximumByteCount: limit)
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    try await data(for: request, allowsLoopback: false)
  }

  func data(for request: URLRequest, allowsLoopback: Bool) async throws -> (Data, URLResponse) {
    guard let originalURL = request.url else { throw RSSExternalSyncError.invalidServerURL }
    var current = request
    current.timeoutInterval = 20
    let limit = RSSExternalSyncService.maximumResponseByteCount
    for hop in 0...RSSNetworkHTTPClient.maximumRedirectCount {
      try Task.checkCancellation()
      guard let url = current.url,
        RSSExternalSyncService.validatedSyncURL(url, allowsLoopbackHTTP: allowsLoopback) != nil,
        RSSNetworkURLPolicy.sameOrigin(originalURL, url)
      else { throw RSSExternalSyncError.invalidServerURL }

      let loopback = allowsLoopback && RSSExternalSyncService.isLoopbackURL(url)
      let endpoint = try RSSNetworkURLPolicy.validatedEndpoint(
        url, allowsPrivateNetworkAccess: loopback, resolver: resolver)
      if loopback {
        guard endpoint.addresses.allSatisfy(\.isLoopback) else {
          throw RSSExternalSyncError.invalidServerURL
        }
      }
      current.url = endpoint.url
      let wireResponse: KnowledgePinnedHTTPResponse
      do {
        wireResponse = try await exchange(current, endpoint.addresses, limit)
      } catch KnowledgeWebDownloadError.byteLimitExceeded {
        throw RSSExternalSyncError.responseTooLarge
      }

      if [301, 302, 303, 307, 308].contains(wireResponse.statusCode) {
        // A refresh may use a canonical URL on this same origin. Never replay
        // a mutation or forward a credential to a different origin.
        guard (current.httpMethod?.uppercased() ?? "GET") == "GET",
          hop < RSSNetworkHTTPClient.maximumRedirectCount,
          let location = wireResponse.header("location"),
          let next = URL(string: location, relativeTo: endpoint.url)?.absoluteURL,
          RSSNetworkURLPolicy.sameOrigin(originalURL, next)
        else { throw RSSExternalSyncError.httpFailure(wireResponse.statusCode) }
        current.url = next
        continue
      }

      guard
        let response = HTTPURLResponse(
          url: endpoint.url, statusCode: wireResponse.statusCode, httpVersion: "HTTP/1.1",
          headerFields: wireResponse.headerFields
        )
      else { throw RSSExternalSyncError.invalidPayload }
      let data = try RSSHTTPContentDecoder.decodedData(
        wireResponse.data, contentEncoding: wireResponse.header("content-encoding"),
        maximumByteCount: limit)
      return (data, response)
    }
    throw RSSExternalSyncError.invalidServerURL
  }
}

extension KnowledgeResolvedAddress {
  fileprivate var isLoopback: Bool {
    switch self {
    case .ipv4(let bytes):
      bytes.count == 4 && bytes.first == 127
    case .ipv6(let bytes):
      bytes.count == 16 && bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
    }
  }
}
