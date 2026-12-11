import Foundation
import PublishingDomainContracts
import zlib

/// An HTTP/1.0 or HTTP/1.1 request head, with fixed-length framing and optional keep-alive.
public struct BrowserWorkbenchRequestHead: Sendable {
  public static let maximumHeaderSize = 16 * 1_024
  public static let separator = Data([13, 10, 13, 10])
  public let method: String
  public let path: String
  public let headers: [String: String]
  public let bodySize: Int
  public let wantsKeepAlive: Bool

  public var ifNoneMatch: String? { headers["if-none-match"] }

  public var acceptsGzip: Bool {
    guard let raw = headers["accept-encoding"] else { return false }
    for part in raw.split(separator: ",") {
      let segments = part.split(separator: ";").map {
        $0.trimmingCharacters(in: .whitespaces).lowercased()
      }
      guard segments.first == "gzip" else { continue }
      let qValue = segments.dropFirst().first(where: { $0.hasPrefix("q=") }).flatMap {
        Double($0.dropFirst(2))
      }
      if (qValue ?? 1.0) > 0 { return true }
    }
    return false
  }

  public static func bodyReadTimeoutSeconds(for bodySize: Int) -> Int {
    min(120, max(15, 10 + bodySize / (128 * 1_024)))
  }

  private static let strictASCIIHeaders: Set<String> = [
    "host", "origin", "authorization", "content-length", "content-type",
    "transfer-encoding", "content-encoding", "expect", "connection", "if-none-match",
    "x-repopress-device", "x-repopress-lan-device", "x-repopress-tab", "x-repopress-site",
  ]
  private static let commaCombinableHeaders: Set<String> = [
    "x-forwarded-for", "via", "cache-control", "accept", "accept-encoding", "accept-language",
    "connection", "if-none-match",
  ]

  public init(_ data: Data) throws {
    let badRequest = BrowserWorkbenchFailure(status: 400, message: "请求格式无效。")
    guard data.count <= Self.maximumHeaderSize,
      let text = String(data: data, encoding: .isoLatin1)
    else { throw badRequest }
    let lines = text.components(separatedBy: "\r\n")
    let first = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: false)
    guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0",
      first[1].hasPrefix("/"),
      first[1].unicodeScalars.allSatisfy({ (33...126).contains($0.value) })
    else { throw badRequest }
    let version = String(first[2])
    method = String(first[0])
    path = String(first[1])
    guard method == "GET" || method == "POST" else {
      throw BrowserWorkbenchFailure(status: 405, message: "请求方式不受支持。")
    }
    var fields: [String: String] = [:]
    let ows = CharacterSet(charactersIn: " \t")
    for line in lines.dropFirst() {
      guard let split = line.firstIndex(of: ":") else { throw badRequest }
      let key = line[..<split].lowercased()
      let rawValue = line[line.index(after: split)...]
      guard !key.isEmpty,
        key.unicodeScalars.allSatisfy({
          (97...122).contains($0.value) || (48...57).contains($0.value) || $0.value == 45
        })
      else { throw badRequest }
      let isStrictASCII = Self.strictASCIIHeaders.contains(key)
      let validValue = rawValue.unicodeScalars.allSatisfy { scalar in
        if isStrictASCII {
          return (32...126).contains(scalar.value) || scalar.value == 9
        }
        return (32...126).contains(scalar.value) || scalar.value == 9
          || (128...255).contains(scalar.value)
      }
      guard validValue else { throw badRequest }
      let value = rawValue.trimmingCharacters(in: ows)
      if let existing = fields[key] {
        if key == "cookie" {
          fields[key] =
            existing.isEmpty ? value : value.isEmpty ? existing : "\(existing); \(value)"
        } else if Self.commaCombinableHeaders.contains(key) {
          fields[key] =
            existing.isEmpty ? value : value.isEmpty ? existing : "\(existing), \(value)"
        } else {
          throw badRequest
        }
      } else {
        fields[key] = value
      }
    }
    guard fields["host"]?.isEmpty == false, fields["transfer-encoding"] == nil,
      fields["content-encoding"] == nil, fields["expect"] == nil
    else { throw badRequest }
    headers = fields
    let connectionTokens = Set(
      (fields["connection"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: ows).lowercased() }
        .filter { !$0.isEmpty }
    )
    if version == "HTTP/1.1" {
      wantsKeepAlive = !connectionTokens.contains("close")
    } else {
      wantsKeepAlive = connectionTokens.contains("keep-alive")
    }
    if let length = fields["content-length"] {
      guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }),
        let count = Int(length)
      else { throw badRequest }
      let fileUpload = [
        "/api/image", "/api/media/import", "/api/library/import-preview",
        "/api/library/source-check", "/api/site/migration-preview",
      ].contains(
        path)
      let limit = (fileUpload ? 10 : 4) * 1_024 * 1_024
      guard count <= limit else {
        throw BrowserWorkbenchFailure(status: 413, message: "请求内容过大。")
      }
      bodySize = count
    } else {
      guard method != "POST" else { throw badRequest }
      bodySize = 0
    }
    guard method != "GET" || bodySize == 0 else { throw badRequest }
  }

  public func matchesETag(_ etag: String) -> Bool {
    guard let header = ifNoneMatch?.trimmingCharacters(in: .whitespaces), !header.isEmpty else {
      return false
    }
    if header == "*" { return true }
    let target = Self.weakTagValue(etag)
    return header.split(separator: ",").contains {
      Self.weakTagValue(String($0)) == target
    }
  }

  private static func weakTagValue(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("W/") || trimmed.hasPrefix("w/") {
      return String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }
    return trimmed
  }
}

public struct BrowserWorkbenchHTTPResponse: Sendable {
  public static let contentSecurityPolicy =
    "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; frame-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data: blob:; media-src https:; connect-src 'self'; manifest-src 'self'"

  public let status: Int
  public let type: String
  public let body: Data
  public var diagramDocument = false
  public static let diagramPolicy =
    "sandbox allow-scripts; default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; img-src data:; frame-ancestors 'self'; base-uri 'none'; form-action 'none'"
  public var cookie: String?
  public var etag: String?
  public var gzipETag: String?
  public var gzippedBody: Data?
  public var contentEncoding: String?
  public var varyAcceptEncoding = false
  public var cacheControl: String = "no-store"
  public var keepAlive: Bool = false

  public init(status: Int = 200, type: String, body: Data) {
    self.status = status
    self.type = type
    self.body = body
  }

  public static func notModified(
    etag: String? = nil, cacheControl: String = "no-cache", keepAlive: Bool = false,
    varyAcceptEncoding: Bool = false
  ) -> Self {
    var response = Self(status: 304, type: "", body: Data())
    response.etag = etag
    response.cacheControl = cacheControl
    response.keepAlive = keepAlive
    response.varyAcceptEncoding = varyAcceptEncoding
    return response
  }

  public func negotiated(for head: BrowserWorkbenchRequestHead) -> Self {
    let usesGzip = head.acceptsGzip && gzippedBody != nil
    let selectedETag = usesGzip ? gzipETag : etag
    let vary = gzippedBody != nil
    if let selectedETag, head.matchesETag(selectedETag) {
      return .notModified(
        etag: selectedETag, cacheControl: cacheControl, varyAcceptEncoding: vary)
    }
    guard usesGzip, let compressed = gzippedBody else {
      var identity = self
      identity.varyAcceptEncoding = vary
      return identity
    }
    var encoded = Self(status: status, type: type, body: compressed)
    encoded.diagramDocument = diagramDocument
    encoded.etag = selectedETag
    encoded.cacheControl = cacheControl
    encoded.contentEncoding = "gzip"
    encoded.varyAcceptEncoding = true
    return encoded
  }

  public static func gzipCompress(_ input: Data) -> Data? {
    guard input.count >= 1024 else { return nil }
    var stream = z_stream()
    let initStatus = deflateInit2_(
      &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY,
      ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard initStatus == Z_OK else { return nil }
    defer { deflateEnd(&stream) }
    var output = Data()
    let chunkSize = 32_768
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    let status: Int32 = input.withUnsafeBytes { rawInput in
      stream.next_in = UnsafeMutablePointer(
        mutating: rawInput.bindMemory(to: Bytef.self).baseAddress)
      stream.avail_in = uInt(input.count)
      var result = Z_OK
      while result == Z_OK {
        result = buffer.withUnsafeMutableBytes { rawOutput in
          stream.next_out = rawOutput.bindMemory(to: Bytef.self).baseAddress
          stream.avail_out = uInt(chunkSize)
          return deflate(&stream, Z_FINISH)
        }
        let produced = chunkSize - Int(stream.avail_out)
        if produced > 0 { output.append(contentsOf: buffer[..<produced]) }
      }
      return result
    }
    guard status == Z_STREAM_END, output.count < input.count else { return nil }
    return output
  }

  public static func sseHeaders() -> Data {
    let headers = [
      "HTTP/1.1 200 OK",
      "Connection: close",
      "Content-Type: text/event-stream; charset=utf-8",
      "Cache-Control: no-store",
      "X-Accel-Buffering: no",
      "Referrer-Policy: no-referrer",
      "X-Content-Type-Options: nosniff",
      "X-Frame-Options: DENY",
      "Content-Security-Policy: \(contentSecurityPolicy)",
    ]
    return Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
  }

  public static func json(_ object: [String: Any], status: Int = 200) throws -> Self {
    guard JSONSerialization.isValidJSONObject(object) else {
      throw BrowserWorkbenchFailure(status: 500, message: "无法读取工作台响应。")
    }
    return try Self(
      status: status, type: "application/json; charset=utf-8",
      body: JSONSerialization.data(withJSONObject: object))
  }

  public static func failure(_ error: Error) -> Self {
    let failure = error as? BrowserWorkbenchFailure
    let code = failure?.status ?? 500
    let message = failure?.message ?? "工作台暂时无法完成请求。"
    let body: Data
    do {
      body = try JSONSerialization.data(withJSONObject: ["error": message])
    } catch {
      body = Data()
    }
    return Self(status: code, type: "application/json; charset=utf-8", body: body)
  }

  public var bytes: Data {
    let reason: String =
      switch status {
      case 200: "OK"
      case 304: "Not Modified"
      default: "Response"
      }
    var headers = [
      "HTTP/1.1 \(status) \(reason)",
      "Connection: \(keepAlive ? "keep-alive" : "close")",
    ]
    if status != 304 {
      headers.append("Content-Type: \(type)")
      if let contentEncoding { headers.append("Content-Encoding: \(contentEncoding)") }
      headers.append("Content-Length: \(body.count)")
    }
    if varyAcceptEncoding { headers.append("Vary: Accept-Encoding") }
    headers.append("Cache-Control: \(cacheControl)")
    if let etag { headers.append("ETag: \(etag)") }
    headers.append(contentsOf: [
      "Referrer-Policy: no-referrer",
      "X-Content-Type-Options: nosniff",
      "X-Frame-Options: \(diagramDocument ? "SAMEORIGIN" : "DENY")",
      "Content-Security-Policy: \(diagramDocument ? Self.diagramPolicy : Self.contentSecurityPolicy)",
    ])
    if let cookie { headers.append("Set-Cookie: " + cookie) }
    var packet = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    if status != 304 { packet.append(body) }
    return packet
  }
}
