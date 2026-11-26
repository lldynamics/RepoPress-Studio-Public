import Darwin
import Foundation
import PublishingCoreSupport
import Network
import Security
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

package enum KnowledgeWebDownloadError: LocalizedError, Hashable, Sendable {
  case invalidURL
  case blockedAddress(String)
  case addressResolutionFailed(String)
  case redirectBlocked(String)
  case invalidResponse
  case httpStatus(Int)
  case unsupportedContentType(String)
  case unsupportedContentEncoding(String)
  case byteLimitExceeded(Int)

  package var errorDescription: String? {
    switch self {
    case .invalidURL: CoreL10n.text("请输入不含账号信息的有效 HTTPS 网页地址。")
    case .blockedAddress(let host): CoreL10n.format("已阻止访问本机、私网或不可公开路由的地址：%@。", host)
    case .addressResolutionFailed(let host): CoreL10n.format("无法安全解析网页地址：%@。", host)
    case .redirectBlocked(let value): CoreL10n.format("网页重定向到不安全地址，已停止下载：%@。", value)
    case .invalidResponse: CoreL10n.text("服务器响应无效。")
    case .httpStatus(let status): "HTTP \(status)"
    case .unsupportedContentType(let value): CoreL10n.format("服务器返回了不支持的内容类型：%@。", value)
    case .unsupportedContentEncoding(let value): CoreL10n.format("服务器返回了不支持的压缩格式：%@。", value)
    case .byteLimitExceeded(let maximumByteCount):
      CoreL10n.format(
        "网页内容超过 %@，已停止下载。",
        ByteCountFormatter.string(fromByteCount: Int64(maximumByteCount), countStyle: .file)
      )
    }
  }
}

package enum KnowledgeResolvedAddress: Hashable, Sendable {
  case ipv4([UInt8])
  case ipv6([UInt8])

  package init?(presentation: String) {
    var ipv4 = in_addr()
    if presentation.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 {
      self = .ipv4(withUnsafeBytes(of: &ipv4) { Array($0) })
      return
    }

    var ipv6 = in6_addr()
    if presentation.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 {
      self = .ipv6(withUnsafeBytes(of: &ipv6) { Array($0) })
      return
    }
    return nil
  }

  package var isPubliclyRoutable: Bool {
    switch self {
    case .ipv4(let bytes):
      guard bytes.count == 4 else { return false }
      let first = bytes[0]
      let second = bytes[1]
      let third = bytes[2]

      if first == 0 || first == 10 || first == 127 || first >= 224 { return false }
      if first == 100 && (64...127).contains(second) { return false }
      if first == 169 && second == 254 { return false }
      if first == 172 && (16...31).contains(second) { return false }
      if first == 192 && second == 0 && third == 0 { return false }
      if first == 192 && second == 0 && third == 2 { return false }
      if first == 192 && second == 168 { return false }
      if first == 198 && (18...19).contains(second) { return false }
      if first == 198 && second == 51 && third == 100 { return false }
      if first == 203 && second == 0 && third == 113 { return false }
      return true

    case .ipv6(let bytes):
      guard bytes.count == 16 else { return false }
      // Public IPv6 global-unicast addresses currently live in 2000::/3.
      // Exclude loopback, link-local, unique-local, multicast, documentation,
      // IPv4-mapped, and transition/special-purpose ranges (6to4, Teredo, ORCHID,
      // benchmarking).
      guard bytes[0] & 0xe0 == 0x20 else { return false }
      if bytes[0] == 0x20, bytes[1] == 0x02 { return false }
      if bytes[0] == 0x20, bytes[1] == 0x01 {
        if bytes[2] == 0x00,
          bytes[3] == 0x00 || (bytes[3] & 0xf0) == 0x10 || (bytes[3] & 0xf0) == 0x20
        {
          return false
        }
        if bytes[2] == 0x00, bytes[3] == 0x02, bytes[4] == 0x00, bytes[5] == 0x00 { return false }
        if bytes[2] == 0x0d, bytes[3] == 0xb8 { return false }
      }
      return true
    }
  }

  package var presentation: String {
    switch self {
    case .ipv4(let bytes):
      return bytes.map(String.init).joined(separator: ".")
    case .ipv6(let bytes):
      return stride(from: 0, to: bytes.count, by: 2).map { index in
        let high = UInt16(bytes[index]) << 8
        let low = UInt16(bytes[index + 1])
        return String(high | low, radix: 16)
      }.joined(separator: ":")
    }
  }
}

package enum KnowledgeWebDownloadPolicy {
  package typealias Resolver = @Sendable (String) throws -> [KnowledgeResolvedAddress]

  package static let defaultResolver: Resolver = { host in
    try resolveAddresses(host)
  }

  package struct ValidatedEndpoint: Hashable, Sendable {
    package var url: URL
    package var addresses: [KnowledgeResolvedAddress]
  }

  package static func validatedURL(
    _ url: URL,
    resolver: Resolver = defaultResolver
  ) throws -> URL {
    try validatedEndpoint(url, resolver: resolver).url
  }

  package static func validatedEndpoint(
    _ url: URL,
    resolver: Resolver = defaultResolver
  ) throws -> ValidatedEndpoint {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host?.nilIfEmpty,
          components.user == nil,
          components.password == nil,
          let candidate = components.url else {
      throw KnowledgeWebDownloadError.invalidURL
    }

    let normalizedHost = host
      .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased()
    guard !isLocalHostname(normalizedHost) else {
      throw KnowledgeWebDownloadError.blockedAddress(host)
    }

    let addresses: [KnowledgeResolvedAddress]
    if let literal = KnowledgeResolvedAddress(presentation: normalizedHost) {
      addresses = [literal]
    } else {
      do {
        addresses = try resolver(normalizedHost)
      } catch {
        throw KnowledgeWebDownloadError.addressResolutionFailed(host)
      }
    }
    guard !addresses.isEmpty else {
      throw KnowledgeWebDownloadError.addressResolutionFailed(host)
    }
    guard addresses.allSatisfy(\.isPubliclyRoutable) else {
      throw KnowledgeWebDownloadError.blockedAddress(host)
    }
    return ValidatedEndpoint(
      url: candidate,
      addresses: Array(
        addresses.sorted { $0.presentation < $1.presentation }.prefix(8)
      )
    )
  }

  package static func resolveAddresses(_ host: String) throws -> [KnowledgeResolvedAddress] {
    if let literal = KnowledgeResolvedAddress(presentation: host) {
      return [literal]
    }

    var hints = addrinfo()
    hints.ai_flags = AI_ADDRCONFIG
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    hints.ai_protocol = IPPROTO_TCP

    var result: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, nil, &hints, &result)
    guard status == 0, let first = result else {
      throw KnowledgeWebDownloadError.addressResolutionFailed(host)
    }
    defer { freeaddrinfo(first) }

    var addresses = Set<KnowledgeResolvedAddress>()
    var cursor: UnsafeMutablePointer<addrinfo>? = first
    while let info = cursor?.pointee {
      if info.ai_family == AF_INET || info.ai_family == AF_INET6,
         let socketAddress = info.ai_addr {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(
          socketAddress,
          info.ai_addrlen,
          &buffer,
          socklen_t(buffer.count),
          nil,
          0,
          NI_NUMERICHOST
        ) == 0,
           let address = KnowledgeResolvedAddress(
             presentation: String(
               decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
               as: UTF8.self
             )
           ) {
          addresses.insert(address)
        }
      }
      cursor = info.ai_next
    }
    return Array(addresses)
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

package struct KnowledgeWebDownloadResponse: Sendable {
  package var data: Data
  package var response: HTTPURLResponse

  package init(data: Data, response: HTTPURLResponse) {
    self.data = data
    self.response = response
  }
}

package struct KnowledgePinnedHTTPResponse: Sendable {
  package var data: Data
  package var statusCode: Int
  package var headerFields: [String: String]

  package init(data: Data, statusCode: Int, headerFields: [String: String]) {
    self.data = data
    self.statusCode = statusCode
    self.headerFields = headerFields
  }

  package func header(_ name: String) -> String? {
    headerFields[name.lowercased()]
  }
}

private final class KnowledgePinnedHTTPSOperation: @unchecked Sendable {
  private let connection: NWConnection
  private let queue = DispatchQueue(label: "com.jinfang.knowledge-web-download.pinned")
  private let requestData: Data
  private let maximumBodyByteCount: Int
  private let maximumWireByteCount: Int
  private let timeout: TimeInterval
  private let testingBeforeStart: (@Sendable () -> Void)?
  private var responseParser: KnowledgeHTTP1IncrementalResponseParser
  private var continuation: CheckedContinuation<KnowledgePinnedHTTPResponse, Error>?
  private var didSendRequest = false
  private var didFinish = false
  private var cancellationRequested = false

  init(
    url: URL,
    address: KnowledgeResolvedAddress,
    requestData: Data,
    maximumBodyByteCount: Int,
    timeout: TimeInterval,
    usesTLS: Bool,
    testingBeforeStart: (@Sendable () -> Void)? = nil
  ) throws {
    let resolvedPort = url.port ?? (usesTLS ? 443 : 80)
    guard let host = url.host,
          let portValue = UInt16(exactly: resolvedPort),
          portValue > 0,
          let port = NWEndpoint.Port(rawValue: portValue) else {
      throw KnowledgeWebDownloadError.invalidURL
    }
    let tcpOptions = NWProtocolTCP.Options()
    tcpOptions.noDelay = true
    let parameters: NWParameters
    if usesTLS {
      let tlsOptions = NWProtocolTLS.Options()
      host.withCString {
        sec_protocol_options_set_tls_server_name(
          tlsOptions.securityProtocolOptions,
          $0
        )
      }
      "http/1.1".withCString {
        sec_protocol_options_add_tls_application_protocol(
          tlsOptions.securityProtocolOptions,
          $0
        )
      }
      parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
    } else {
      parameters = NWParameters(tls: nil, tcp: tcpOptions)
    }
    parameters.allowLocalEndpointReuse = false
    connection = NWConnection(
      host: NWEndpoint.Host(address.presentation),
      port: port,
      using: parameters
    )
    self.requestData = requestData
    self.maximumBodyByteCount = maximumBodyByteCount
    self.responseParser = KnowledgeHTTP1IncrementalResponseParser(
      maximumBodyByteCount: maximumBodyByteCount
    )
    let wireLimit = maximumBodyByteCount.addingReportingOverflow(512 * 1_024)
    guard !wireLimit.overflow else {
      throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
    }
    self.maximumWireByteCount = wireLimit.partialValue
    self.timeout = min(30, max(1, timeout))
    self.testingBeforeStart = testingBeforeStart
  }

  func execute() async throws -> KnowledgePinnedHTTPResponse {
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      testingBeforeStart?()
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        queue.async { [self] in
          start(continuation)
        }
      }
    } onCancel: {
      queue.async { [self] in
        guard !didFinish else { return }
        cancellationRequested = true
        guard continuation != nil else { return }
        finish(.failure(CancellationError()))
      }
    }
  }

  private func start(
    _ continuation: CheckedContinuation<KnowledgePinnedHTTPResponse, Error>
  ) {
    guard !didFinish else {
      continuation.resume(throwing: CancellationError())
      return
    }
    guard !cancellationRequested else {
      didFinish = true
      continuation.resume(throwing: CancellationError())
      return
    }

    self.continuation = continuation
    connection.stateUpdateHandler = { [weak self] state in
      self?.queue.async { [weak self] in
        self?.handle(state)
      }
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
      self?.finish(.failure(URLError(.timedOut)))
    }
  }

  private func handle(_ state: NWConnection.State) {
    switch state {
    case .ready where !didSendRequest:
      didSendRequest = true
      connection.send(content: requestData, completion: .contentProcessed { [weak self] error in
        self?.queue.async { [weak self] in
          guard let self else { return }
          if let error {
            finish(.failure(error))
          } else {
            receive()
          }
        }
      })
    case .failed(let error):
      finish(.failure(error))
    case .cancelled where !didFinish:
      finish(.failure(URLError(.cancelled)))
    default:
      break
    }
  }

  private func receive() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) {
      [weak self] data, _, isComplete, error in
      self?.queue.async { [weak self] in
        guard let self else { return }
        if let error {
          finish(.failure(error))
          return
        }
        let chunk = data ?? Data()
        let nextWireCount = responseParser.receivedWireByteCount.addingReportingOverflow(
          chunk.count)
        guard !nextWireCount.overflow, nextWireCount.partialValue <= maximumWireByteCount else {
          finish(.failure(KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)))
          return
        }
        do {
          if let response = try responseParser.append(chunk, connectionIsComplete: isComplete) {
            finish(.success(response))
          } else {
            if isComplete { return finish(.failure(KnowledgeWebDownloadError.invalidResponse)) }
            receive()
          }
        } catch {
          finish(.failure(error))
        }
      }
    }
  }

  private func finish(_ result: Result<KnowledgePinnedHTTPResponse, Error>) {
    guard !didFinish else { return }
    didFinish = true
    let continuation = self.continuation
    self.continuation = nil
    connection.stateUpdateHandler = nil
    connection.cancel()
    continuation?.resume(with: result)
  }
}

package enum KnowledgePinnedHTTPSClient {
  package static func fetch(
    request: URLRequest,
    addresses: [KnowledgeResolvedAddress],
    maximumByteCount: Int,
    testingBeforeOperationStart: (@Sendable () -> Void)? = nil
  ) async throws -> KnowledgePinnedHTTPResponse {
    guard let url = request.url,
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          (request.httpMethod?.uppercased() ?? "GET") == "GET",
          request.httpBody == nil,
          request.httpBodyStream == nil else {
      throw KnowledgeWebDownloadError.invalidURL
    }
    let requestData = try encodedRequest(request, url: url)
    var lastError: Error = KnowledgeWebDownloadError.addressResolutionFailed(
      url.host ?? url.absoluteString
    )
    for address in addresses {
      try Task.checkCancellation()
      do {
        return try await KnowledgePinnedHTTPSOperation(
          url: url,
          address: address,
          requestData: requestData,
          maximumBodyByteCount: maximumByteCount,
          timeout: request.timeoutInterval,
          usesTLS: scheme == "https",
          testingBeforeStart: testingBeforeOperationStart
        ).execute()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        lastError = error
      }
    }
    throw lastError
  }

  package static func encodedRequest(_ request: URLRequest, url: URL) throws -> Data {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let rawHost = components.host,
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https" else {
      throw KnowledgeWebDownloadError.invalidURL
    }
    let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    guard !host.isEmpty else { throw KnowledgeWebDownloadError.invalidURL }
    var target = components.percentEncodedPath
    if target.isEmpty { target = "/" }
    if let query = components.percentEncodedQuery { target += "?\(query)" }
    guard !target.contains("\r"), !target.contains("\n") else {
      throw KnowledgeWebDownloadError.invalidURL
    }

    let renderedHost = host.contains(":") ? "[\(host)]" : host
    let hostHeader: String
    let defaultPort = scheme == "https" ? 443 : 80
    if let port = components.port, port != defaultPort {
      hostHeader = "\(renderedHost):\(port)"
    } else {
      hostHeader = renderedHost
    }
    var lines = [
      "GET \(target) HTTP/1.1",
      "Host: \(hostHeader)",
      "Connection: close",
      "Accept-Encoding: identity",
    ]
    for name in [
      "Accept", "Accept-Language", "User-Agent", "If-None-Match", "If-Modified-Since"
    ] {
      guard let value = request.value(forHTTPHeaderField: name) else { continue }
      guard !value.contains("\r"), !value.contains("\n") else {
        throw KnowledgeWebDownloadError.invalidURL
      }
      lines.append("\(name): \(value)")
    }
    lines.append("")
    lines.append("")
    return Data(lines.joined(separator: "\r\n").utf8)
  }
}

package struct KnowledgeWebDownloadClient: Sendable {
  package typealias Transport = @Sendable (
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
    resolver: @escaping KnowledgeWebDownloadPolicy.Resolver = KnowledgeWebDownloadPolicy.defaultResolver,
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
              let destination = URL(string: location, relativeTo: endpoint.url)?.absoluteURL else {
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
         encoding != "identity" {
        throw KnowledgeWebDownloadError.unsupportedContentEncoding(encoding)
      }
      guard let httpResponse = HTTPURLResponse(
        url: endpoint.url,
        statusCode: received.statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: received.headerFields
      ) else {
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
