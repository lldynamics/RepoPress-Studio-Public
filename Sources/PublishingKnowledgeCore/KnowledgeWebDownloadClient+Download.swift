import Foundation
import PublishingCoreSupport

package struct KnowledgeWebDownloadClient: Sendable {
  package typealias Transport =
    @Sendable (
      URLRequest,
      [KnowledgeResolvedAddress],
      Int
    ) async throws -> KnowledgePinnedHTTPResponse

  static let allowedMIMETypes: Set<String> = [
    "text/html",
    "application/xhtml+xml",
    "text/plain",
  ]

  private let resolver: KnowledgeWebDownloadPolicy.Resolver
  private let transport: Transport

  private static let defaultTransport: Transport = { request, addresses, limit in
    try await KnowledgePinnedHTTPSClient.fetch(
      request: request,
      addresses: addresses,
      maximumByteCount: limit
    )
  }

  package init(
    resolver: @escaping KnowledgeWebDownloadPolicy.Resolver = KnowledgeWebDownloadPolicy
      .defaultResolver,
    transport: @escaping Transport = KnowledgeWebDownloadClient.defaultTransport
  ) {
    self.resolver = resolver
    self.transport = transport
  }

  package func download(
    request originalRequest: URLRequest,
    maximumByteCount: Int
  ) async throws -> KnowledgeWebDownloadResponse {
    guard let originalURL = originalRequest.url else {
      throw KnowledgeWebDownloadError.invalidURL
    }
    var request = originalRequest
    var currentURL = originalURL
    let maximumRedirectCount = 5
    for redirectCount in 0...maximumRedirectCount {
      try Task.checkCancellation()
      let endpoint = try KnowledgeWebDownloadPolicy.validatedEndpoint(
        currentURL,
        resolver: resolver
      )
      request.url = endpoint.url
      let received = try await transport(
        request,
        endpoint.addresses,
        maximumByteCount
      )

      if [301, 302, 303, 307, 308].contains(received.statusCode) {
        guard redirectCount < maximumRedirectCount,
          let location = received.header("location"),
          let destination = URL(string: location, relativeTo: endpoint.url)?.absoluteURL
        else {
          throw KnowledgeWebDownloadError.redirectBlocked(
            received.header("location") ?? "未知地址"
          )
        }
        currentURL = destination
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        continue
      }
      guard (200..<300).contains(received.statusCode) else {
        throw KnowledgeWebDownloadError.httpStatus(received.statusCode)
      }
      if let encoding = received.header("content-encoding")?.lowercased(),
        !encoding.isEmpty,
        encoding != "identity"
      {
        throw KnowledgeWebDownloadError.unsupportedContentEncoding(encoding)
      }
      guard
        let httpResponse = HTTPURLResponse(
          url: endpoint.url,
          statusCode: received.statusCode,
          httpVersion: "HTTP/1.1",
          headerFields: received.headerFields
        )
      else {
        throw KnowledgeWebDownloadError.invalidResponse
      }
      let mimeType = httpResponse.mimeType?.lowercased() ?? ""
      guard Self.allowedMIMETypes.contains(mimeType) else {
        throw KnowledgeWebDownloadError.unsupportedContentType(
          mimeType.nilIfEmpty ?? "未知"
        )
      }
      return KnowledgeWebDownloadResponse(
        data: received.data,
        response: httpResponse
      )
    }
    throw KnowledgeWebDownloadError.redirectBlocked(currentURL.absoluteString)
  }
}
