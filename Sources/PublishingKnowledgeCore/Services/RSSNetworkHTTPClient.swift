import Foundation
import PublishingCoreSupport
import zlib

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

package enum RSSNetworkURLPolicy {
  package typealias Resolver = @Sendable (String) throws -> [KnowledgeResolvedAddress]

  struct ValidatedEndpoint: Hashable, Sendable {
    let url: URL
    let addresses: [KnowledgeResolvedAddress]
  }

  package static let defaultResolver: Resolver = { host in
    try KnowledgeWebDownloadPolicy.resolveAddresses(host)
  }

  static func validatedURL(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false,
    resolver: Resolver = defaultResolver
  ) throws -> URL {
    try validatedEndpoint(
      url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      resolver: resolver
    ).url
  }

  /// Validates the URL and returns the exact addresses that may be used for
  /// the request. Callers should use those addresses for the connection so a
  /// DNS answer cannot change between validation and the actual network I/O.
  static func validatedEndpoint(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false,
    resolver: Resolver = defaultResolver
  ) throws -> ValidatedEndpoint {
    let candidate = try syntacticallyValidatedURL(
      url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
    )
    let normalizedHost = try normalizedHost(of: candidate)

    let literalAddress = KnowledgeResolvedAddress(presentation: normalizedHost)
    let addresses: [KnowledgeResolvedAddress]
    if let literalAddress {
      addresses = [literalAddress]
    } else {
      do {
        addresses = try resolver(normalizedHost)
      } catch {
        throw RSSReaderError.network(CoreL10n.text("无法安全解析订阅地址。"))
      }
    }
    guard !addresses.isEmpty else {
      throw RSSReaderError.network(CoreL10n.text("无法安全解析订阅地址。"))
    }
    // A tunnel's presence cannot authenticate a synthetic DNS mapping. Apply
    // the same public-address rule to every answer before selecting any of them.
    guard allowsPrivateNetworkAccess || addresses.allSatisfy(\.isPubliclyRoutable) else {
      throw RSSReaderError.privateNetworkAccessDenied
    }
    return ValidatedEndpoint(
      url: candidate,
      addresses: Array(addresses.sorted { $0.presentation < $1.presentation }.prefix(8))
    )
  }

  /// Validates an address that will only be stored or displayed. Hostnames
  /// are resolved again immediately before every network request; resolving
  /// them here would make adding a subscription depend on current DNS access.
  static func syntacticallyValidatedURL(
    _ url: URL,
    allowsPrivateNetworkAccess: Bool = false
  ) throws -> URL {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else {
      throw RSSReaderError.invalidFeedURL
    }
    guard scheme == "http" || scheme == "https" else {
      throw RSSReaderError.unsupportedFeedURL
    }
    guard let host = components.host?.nilIfEmpty,
      components.user == nil,
      components.password == nil,
      components.port.map({ (1...65_535).contains($0) }) ?? true,
      let candidate = components.url
    else {
      throw RSSReaderError.invalidFeedURL
    }
    if !allowsPrivateNetworkAccess {
      let normalizedHost =
        host
        .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        .lowercased()
      guard !isLocalHostname(normalizedHost),
        KnowledgeResolvedAddress(presentation: normalizedHost)?.isPubliclyRoutable != false
      else {
        throw RSSReaderError.privateNetworkAccessDenied
      }
    }
    return candidate
  }

  static func isSyntacticallyAllowed(_ url: URL) -> Bool {
    (try? syntacticallyValidatedURL(url, allowsPrivateNetworkAccess: true)) != nil
  }

  static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
    let scheme = first.scheme?.lowercased()
    let defaultPort = scheme == "https" ? 443 : 80
    return scheme == second.scheme?.lowercased()
      && first.host?.lowercased() == second.host?.lowercased()
      && (first.port ?? defaultPort) == (second.port ?? defaultPort)
  }

  private static func normalizedHost(of url: URL) throws -> String {
    guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.nilIfEmpty
    else {
      throw RSSReaderError.invalidFeedURL
    }
    return
      host
      .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased()
  }

  private static func isLocalHostname(_ host: String) -> Bool {
    host == "localhost"
      || host.hasSuffix(".localhost")
      || host.hasSuffix(".local")
      || host.hasSuffix(".internal")
      || host == "home.arpa"
      || host.hasSuffix(".home.arpa")
  }
}

enum RSSHTTPContentDecoder {
  private enum InflateError: Error {
    case initializationFailed
    case malformedOrIncomplete
  }

  static func decodedData(
    _ data: Data,
    contentEncoding: String?,
    maximumByteCount: Int
  ) throws -> Data {
    guard maximumByteCount > 0 else {
      throw HTTPResponseLimitError.invalidLimit
    }
    guard data.count <= maximumByteCount else {
      throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
    }
    guard !data.isEmpty else { return data }

    let encoding = contentEncoding?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    switch encoding {
    case nil, "", "identity":
      return data
    case "gzip", "x-gzip":
      do {
        return try inflate(
          data,
          windowBits: MAX_WBITS + 16,
          maximumByteCount: maximumByteCount
        )
      } catch is InflateError {
        throw RSSReaderError.network(CoreL10n.text("订阅响应的 gzip 压缩内容已损坏或不完整。"))
      }
    case "deflate":
      do {
        return try inflate(
          data,
          windowBits: MAX_WBITS,
          maximumByteCount: maximumByteCount
        )
      } catch is InflateError {
        // A number of HTTP servers historically sent raw DEFLATE despite the
        // specification requiring a zlib wrapper. Retry from the beginning
        // with raw framing while retaining the same decoded-size limit.
        do {
          return try inflate(
            data,
            windowBits: -MAX_WBITS,
            maximumByteCount: maximumByteCount
          )
        } catch is InflateError {
          throw RSSReaderError.network(CoreL10n.text("订阅响应的 deflate 压缩内容已损坏或不完整。"))
        }
      }
    default:
      throw RSSReaderError.network(CoreL10n.text("订阅响应使用了不支持的压缩格式。"))
    }
  }

  private static func inflate(
    _ compressed: Data,
    windowBits: Int32,
    maximumByteCount: Int
  ) throws -> Data {
    guard compressed.count <= Int(uInt.max) else {
      throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
    }

    var stream = z_stream()
    let initializationStatus = inflateInit2_(
      &stream,
      windowBits,
      ZLIB_VERSION,
      Int32(MemoryLayout<z_stream>.size)
    )
    guard initializationStatus == Z_OK else {
      throw InflateError.initializationFailed
    }
    defer { inflateEnd(&stream) }

    return try compressed.withUnsafeBytes { inputBytes in
      let input = inputBytes.bindMemory(to: Bytef.self)
      guard let inputBaseAddress = input.baseAddress else { return Data() }
      stream.next_in = UnsafeMutablePointer(mutating: inputBaseAddress)
      stream.avail_in = uInt(input.count)

      var output = Data()
      var status = Z_OK
      repeat {
        var chunk = [UInt8](repeating: 0, count: 64 * 1_024)
        status = chunk.withUnsafeMutableBytes { outputBytes in
          let destination = outputBytes.bindMemory(to: Bytef.self)
          stream.next_out = destination.baseAddress
          stream.avail_out = uInt(destination.count)
          return zlib.inflate(&stream, Z_NO_FLUSH)
        }

        let produced = chunk.count - Int(stream.avail_out)
        let nextSize = output.count.addingReportingOverflow(produced)
        guard !nextSize.overflow, nextSize.partialValue <= maximumByteCount else {
          throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
        }
        if produced > 0 {
          output.append(contentsOf: chunk.prefix(produced))
        }

        guard status == Z_OK || status == Z_STREAM_END else {
          throw InflateError.malformedOrIncomplete
        }
        if status == Z_OK, produced == 0, stream.avail_in == 0 {
          throw InflateError.malformedOrIncomplete
        }
      } while status != Z_STREAM_END
      return output
    }
  }
}

/// A redirect-aware, DNS-pinned GET client for RSS and article resources.
/// It deliberately forwards only the safe request-header allowlist owned by
/// `KnowledgePinnedHTTPSClient`; cookies, credentials and Referer never cross
/// the RSS network boundary.
package struct RSSNetworkHTTPResponseMetadata: Sendable {
  package let data: Data
  package let response: HTTPURLResponse
  package let permanentRedirectURL: URL?
}

package enum RSSNetworkHTTPClient {
  package typealias Transport =
    @Sendable (URLRequest, [KnowledgeResolvedAddress], Int) async throws ->
    KnowledgePinnedHTTPResponse

  package static let defaultTransport: Transport = { request, addresses, maximumByteCount in
    try await KnowledgePinnedHTTPSClient.fetch(
      request: request, addresses: addresses, maximumByteCount: maximumByteCount)
  }

  static let maximumRedirectCount = 5

  package static func streamAudio(
    _ original: URLRequest,
    allowsPrivateNetworkAccess: Bool,
    resolver: RSSNetworkURLPolicy.Resolver? = nil,
    onResponse: @escaping @Sendable (HTTPURLResponse) throws -> Void,
    onData: @escaping @Sendable (Data) throws -> Void
  ) async throws {
    guard let origin = original.url else { throw RSSReaderError.invalidFeedURL }
    var current = original
    var initialDestinationWasPrivate = false
    for hop in 0...maximumRedirectCount {
      try Task.checkCancellation()
      guard let url = current.url else { throw RSSReaderError.invalidFeedURL }
      guard origin.scheme?.lowercased() != "https" || url.scheme?.lowercased() == "https"
      else { throw RSSReaderError.unsupportedFeedURL }
      let permitsPrivate =
        allowsPrivateNetworkAccess
        && (hop == 0
          || (initialDestinationWasPrivate && RSSNetworkURLPolicy.sameOrigin(origin, url)))
      let endpoint = try RSSNetworkURLPolicy.validatedEndpoint(
        url, allowsPrivateNetworkAccess: permitsPrivate,
        resolver: resolver ?? RSSNetworkURLPolicy.defaultResolver)
      if hop == 0 {
        initialDestinationWasPrivate = endpoint.addresses.allSatisfy { !$0.isPubliclyRoutable }
      }
      current.url = endpoint.url
      let result = try await KnowledgePinnedHTTPSClient.streamAudio(
        current, addresses: endpoint.addresses,
        sink: .init(
          head: { status, headers in
            let encoding = headers["content-encoding"]?.lowercased()
            guard encoding == nil || encoding == "identity",
              let response = HTTPURLResponse(
                url: endpoint.url, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: headers)
            else { throw RSSReaderError.invalidHTTPResponse }
            try onResponse(response)
          },
          body: onData))
      if (200...299).contains(result.statusCode) { return }
      guard [301, 302, 303, 307, 308].contains(result.statusCode),
        hop < maximumRedirectCount,
        let location = result.header("location"),
        let next = URL(string: location, relativeTo: endpoint.url)?.absoluteURL
      else { throw RSSReaderError.invalidHTTPResponse }
      // Audio redirects can go to a CDN. Carry the byte range only.
      current = URLRequest(url: next, timeoutInterval: original.timeoutInterval)
      current.setValue(original.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
    }
  }

  package static func data(
    for originalRequest: URLRequest,
    maximumByteCount: Int,
    allowsPrivateNetworkAccess: Bool,
    resolver: @escaping RSSNetworkURLPolicy.Resolver = RSSNetworkURLPolicy.defaultResolver,
    transport: Transport = defaultTransport,
    additionalURLValidation: (@Sendable (URL) throws -> Void)? = nil
  ) async throws -> (Data, HTTPURLResponse) {
    let result = try await dataWithMetadata(
      for: originalRequest,
      maximumByteCount: maximumByteCount,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      resolver: resolver,
      transport: transport,
      additionalURLValidation: additionalURLValidation
    )
    return (result.data, result.response)
  }

  package static func dataWithMetadata(
    for originalRequest: URLRequest,
    maximumByteCount: Int,
    allowsPrivateNetworkAccess: Bool,
    resolver: @escaping RSSNetworkURLPolicy.Resolver = RSSNetworkURLPolicy.defaultResolver,
    transport: Transport = defaultTransport,
    additionalURLValidation: (@Sendable (URL) throws -> Void)? = nil
  ) async throws -> RSSNetworkHTTPResponseMetadata {
    guard maximumByteCount > 0,
      let originalURL = originalRequest.url,
      (originalRequest.httpMethod?.uppercased() ?? "GET") == "GET",
      originalRequest.httpBody == nil,
      originalRequest.httpBodyStream == nil
    else {
      throw RSSReaderError.invalidFeedURL
    }

    var request = originalRequest
    var currentURL = originalURL
    var trackingPermanentRedirectChain = true
    var permanentRedirectURL: URL?
    var initialDestinationWasPrivate = false
    for redirectCount in 0...Self.maximumRedirectCount {
      try Task.checkCancellation()
      // Optional caller scope applies BEFORE connecting, including redirects.
      // History backfill uses it for same-origin and robots restrictions.
      try additionalURLValidation?(currentURL)
      let sameOrigin = currentURL.scheme?.lowercased() == originalURL.scheme?.lowercased()
        && currentURL.host?.lowercased() == originalURL.host?.lowercased()
        && currentURL.port == originalURL.port
      let permitsPrivateDestination = allowsPrivateNetworkAccess
        && (redirectCount == 0 || (initialDestinationWasPrivate && sameOrigin))
      let endpoint = try RSSNetworkURLPolicy.validatedEndpoint(
        currentURL,
        allowsPrivateNetworkAccess: permitsPrivateDestination,
        resolver: resolver
      )
      if redirectCount == 0 {
        initialDestinationWasPrivate = endpoint.addresses.allSatisfy { !$0.isPubliclyRoutable }
      }
      request.url = endpoint.url
      let received: KnowledgePinnedHTTPResponse
      do {
        received = try await transport(request, endpoint.addresses, maximumByteCount)
      } catch KnowledgeWebDownloadError.byteLimitExceeded {
        throw HTTPResponseLimitError.responseTooLarge(maximumByteCount: maximumByteCount)
      }
      guard [301, 302, 303, 307, 308].contains(received.statusCode) else {
        let decodedData = try RSSHTTPContentDecoder.decodedData(
          received.data,
          contentEncoding: received.header("content-encoding"),
          maximumByteCount: maximumByteCount
        )
        var responseHeaders = received.headerFields
        if received.header("content-encoding")?.lowercased() != nil {
          responseHeaders.removeValue(forKey: "content-encoding")
          responseHeaders["content-length"] = String(decodedData.count)
        }
        guard
          let response = HTTPURLResponse(
            url: endpoint.url,
            statusCode: received.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: responseHeaders
          )
        else {
          throw RSSReaderError.invalidHTTPResponse
        }
        return RSSNetworkHTTPResponseMetadata(
          data: decodedData,
          response: response,
          permanentRedirectURL: permanentRedirectURL
        )
      }
      guard redirectCount < Self.maximumRedirectCount,
        let location = received.header("location"),
        let destination = URL(string: location, relativeTo: endpoint.url)?.absoluteURL
      else {
        throw RSSReaderError.network(CoreL10n.text("网页重定向地址无法安全验证。"))
      }

      if trackingPermanentRedirectChain
        && (received.statusCode == 301 || received.statusCode == 308)
      {
        permanentRedirectURL = destination
      } else {
        trackingPermanentRedirectChain = false
        permanentRedirectURL = nil
      }
      currentURL = destination
      request = originalRequest
      request.url = destination
      // Conditional validators belong to the original origin. Do not carry
      // them across a redirect, and never carry stateful headers at all.
      request.setValue(nil, forHTTPHeaderField: "If-None-Match")
      request.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
      request.setValue(nil, forHTTPHeaderField: "Referer")
      request.setValue(nil, forHTTPHeaderField: "Cookie")
      request.setValue(nil, forHTTPHeaderField: "Authorization")
    }
    throw RSSReaderError.network(CoreL10n.text("网页重定向次数过多。"))
  }
}
