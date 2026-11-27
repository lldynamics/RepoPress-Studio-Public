import Darwin
import Foundation
import UniformTypeIdentifiers

extension QuartzLoopbackStaticHTTPServer {
  struct PreparedResponse {
    let head: Data
    let fileDescriptor: Int32?
    let expectedBodyBytes: Int

    init(head: Data, fileDescriptor: Int32? = nil, expectedBodyBytes: Int = 0) {
      self.head = head
      self.fileDescriptor = fileDescriptor
      self.expectedBodyBytes = expectedBodyBytes
    }
  }

  private struct ParsedTarget {
    let decodedPath: String
    let query: String?
  }

  static func buildResponse(
    headerData: Data,
    publicRoot: URL,
    probeToken: String,
    expectedPort: Int? = nil
  ) -> Data {
    let prepared = prepareResponse(
      headerData: headerData,
      publicRoot: publicRoot,
      probeToken: probeToken,
      expectedPort: expectedPort
    )
    guard let descriptor = prepared.fileDescriptor else {
      return prepared.head
    }
    defer { Darwin.close(descriptor) }
    var body = Data()
    body.reserveCapacity(prepared.expectedBodyBytes)
    var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
    while body.count < prepared.expectedBodyBytes {
      let toRead = min(buffer.count, prepared.expectedBodyBytes - body.count)
      let count = Darwin.read(descriptor, &buffer, toRead)
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { break }
      body.append(buffer, count: count)
    }
    var response = prepared.head
    response.append(body)
    return response
  }

  static func prepareResponse(
    headerData: Data,
    publicRoot: URL,
    probeToken: String,
    expectedPort: Int?
  ) -> PreparedResponse {
    let headerText = String(decoding: headerData, as: UTF8.self)
    let lines = headerText.split(separator: "\r\n", omittingEmptySubsequences: false)
    let firstLine = lines.first ?? ""
    let parts = firstLine.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else {
      return PreparedResponse(head: errorResponse(status: 400, reason: "Bad Request"))
    }
    if let hostError = validateHostHeader(lines: lines, expectedPort: expectedPort) {
      return PreparedResponse(head: hostError)
    }
    let method = String(parts[0])
    let rawTarget = String(parts[1])
    guard method == "GET" || method == "HEAD" else {
      return PreparedResponse(
        head: errorResponse(
          status: 405,
          reason: "Method Not Allowed",
          extraHeaders: [("Allow", "GET, HEAD")]
        )
      )
    }
    let isHead = method == "HEAD"
    if rawTarget == "/.__repopress_quartz_probe" {
      return PreparedResponse(
        head: formatResponse(
          status: 200,
          reason: "OK",
          headers: [
            ("X-RepoPress-Quartz-Preview", probeToken),
            ("Content-Length", "0"),
          ],
          body: Data()
        )
      )
    }
    return serveStaticTarget(rawTarget, isHead: isHead, publicRoot: publicRoot)
  }

  private static func validateHostHeader(lines: [Substring], expectedPort: Int?) -> Data? {
    var hostValue: String?
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else {
        return errorResponse(status: 400, reason: "Bad Request")
      }
      let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      if name == "host" {
        if hostValue != nil { return errorResponse(status: 400, reason: "Bad Request") }
        hostValue = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      }
    }
    guard let hostValue else {
      return errorResponse(status: 400, reason: "Bad Request")
    }
    guard isAllowedLoopbackHost(hostValue, expectedPort: expectedPort) else {
      return errorResponse(status: 403, reason: "Forbidden")
    }
    return nil
  }

  private static func isAllowedLoopbackHost(_ rawHost: String, expectedPort: Int?) -> Bool {
    let lower = rawHost.lowercased()
    let hostPart: String
    let portText: Substring?
    if lower.hasPrefix("[") {
      guard let close = lower.firstIndex(of: "]") else { return false }
      hostPart = String(lower[...close])
      let rest = lower[lower.index(after: close)...]
      guard rest.isEmpty || rest.hasPrefix(":") else { return false }
      portText = rest.isEmpty ? nil : rest.dropFirst()
    } else if let colon = lower.firstIndex(of: ":") {
      hostPart = String(lower[..<colon])
      portText = lower[lower.index(after: colon)...]
    } else {
      hostPart = lower
      portText = nil
    }
    guard hostPart == "127.0.0.1" || hostPart == "localhost" || hostPart == "[::1]" else {
      return false
    }
    if let portText {
      guard !portText.isEmpty, portText.allSatisfy(\.isNumber),
        let port = Int(portText), (1...65_535).contains(port)
      else { return false }
      if let expectedPort, port != expectedPort { return false }
    }
    return true
  }

  private static func serveStaticTarget(
    _ rawTarget: String,
    isHead: Bool,
    publicRoot: URL
  ) -> PreparedResponse {
    guard let parsed = parseOriginRelativeTarget(rawTarget) else {
      return PreparedResponse(head: errorResponse(status: 400, reason: "Bad Request"))
    }
    let relativePath = String(parsed.decodedPath.dropFirst())
    let rawCandidate =
      relativePath.isEmpty ? publicRoot : publicRoot.appendingPathComponent(relativePath)
    var candidate = rawCandidate.standardizedFileURL.resolvingSymlinksInPath()
    guard isContained(candidate, within: publicRoot) else {
      return PreparedResponse(head: errorResponse(status: 400, reason: "Bad Request"))
    }

    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory)
    if exists && isDirectory.boolValue {
      if !parsed.decodedPath.hasSuffix("/") {
        return PreparedResponse(
          head: redirectResponse(path: parsed.decodedPath + "/", query: parsed.query))
      }
      candidate = candidate.appendingPathComponent("index.html")
        .standardizedFileURL.resolvingSymlinksInPath()
      guard isContained(candidate, within: publicRoot) else {
        return PreparedResponse(head: errorResponse(status: 404, reason: "Not Found"))
      }
      var indexIsDir: ObjCBool = false
      guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &indexIsDir),
        !indexIsDir.boolValue
      else {
        return PreparedResponse(head: errorResponse(status: 403, reason: "Forbidden"))
      }
    } else if !exists {
      // Quartz emits slug.html, but links use a clean slug. A trailing slash
      // must redirect before serving that file so relative resources resolve
      // from the slug's parent directory.
      let htmlCandidate = URL(fileURLWithPath: candidate.path + ".html")
        .standardizedFileURL.resolvingSymlinksInPath()
      var htmlIsDir: ObjCBool = false
      guard isContained(htmlCandidate, within: publicRoot),
        FileManager.default.fileExists(atPath: htmlCandidate.path, isDirectory: &htmlIsDir),
        !htmlIsDir.boolValue
      else {
        return PreparedResponse(head: errorResponse(status: 404, reason: "Not Found"))
      }
      if parsed.decodedPath.hasSuffix("/") {
        let stripped = String(parsed.decodedPath.reversed().drop { $0 == "/" }.reversed())
        return PreparedResponse(
          head: redirectResponse(path: stripped.isEmpty ? "/" : stripped, query: parsed.query))
      }
      candidate = htmlCandidate
    } else if parsed.decodedPath.hasSuffix("/") {
      return PreparedResponse(head: errorResponse(status: 404, reason: "Not Found"))
    }

    return regularFileResponse(at: candidate, isHead: isHead)
  }

  private static func parseOriginRelativeTarget(_ rawTarget: String) -> ParsedTarget? {
    guard rawTarget.hasPrefix("/"), !rawTarget.contains("#") else { return nil }
    let encodedPath: String
    let query: String?
    if let queryIndex = rawTarget.firstIndex(of: "?") {
      encodedPath = String(rawTarget[..<queryIndex])
      let nextIndex = rawTarget.index(after: queryIndex)
      let rawQuery = String(rawTarget[nextIndex...])
      guard rawQuery.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }) else {
        return nil
      }
      query = rawQuery.isEmpty ? nil : rawQuery
    } else {
      encodedPath = rawTarget
      query = nil
    }
    guard let decodedPath = strictlyDecodePercentPath(encodedPath) else { return nil }
    guard decodedPath.hasPrefix("/"),
      !decodedPath.hasPrefix("//"),
      !decodedPath.contains("\\")
    else { return nil }
    for scalar in decodedPath.unicodeScalars {
      if scalar.value < 32 || scalar.value == 127 { return nil }
    }
    let segments = decodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    if segments.contains(where: { $0 == "." || $0 == ".." }) { return nil }
    return ParsedTarget(decodedPath: decodedPath, query: query)
  }

  private static func strictlyDecodePercentPath(_ encoded: String) -> String? {
    let utf8 = Array(encoded.utf8)
    var decoded = [UInt8]()
    decoded.reserveCapacity(utf8.count)
    var index = 0
    while index < utf8.count {
      if utf8[index] == UInt8(ascii: "%") {
        guard index + 2 < utf8.count,
          let high = hexValue(utf8[index + 1]),
          let low = hexValue(utf8[index + 2])
        else { return nil }
        decoded.append((high << 4) | low)
        index += 3
      } else {
        decoded.append(utf8[index])
        index += 1
      }
    }
    return String(bytes: decoded, encoding: .utf8)
  }

  private static func hexValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    default: nil
    }
  }

  private static func redirectResponse(path: String, query: String?) -> Data {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "?#")
    let encodedPath = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    let location = query.map { "\(encodedPath)?\($0)" } ?? encodedPath
    return formatResponse(
      status: 301,
      reason: "Moved Permanently",
      headers: [
        ("Location", location),
        ("Content-Length", "0"),
      ],
      body: Data()
    )
  }

  private static func regularFileResponse(at url: URL, isHead: Bool) -> PreparedResponse {
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      return PreparedResponse(head: errorResponse(status: 404, reason: "Not Found"))
    }
    var info = stat()
    guard Darwin.fstat(descriptor, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFREG
    else {
      Darwin.close(descriptor)
      return PreparedResponse(head: errorResponse(status: 404, reason: "Not Found"))
    }
    let size = max(0, Int(info.st_size))
    let lastModified = httpDate(secondsSince1970: TimeInterval(info.st_mtimespec.tv_sec))
    let head = formatResponse(
      status: 200,
      reason: "OK",
      headers: [
        ("Content-Type", contentType(for: url)),
        ("Content-Length", String(size)),
        ("Last-Modified", lastModified),
      ],
      body: Data()
    )
    if isHead || size == 0 {
      Darwin.close(descriptor)
      return PreparedResponse(head: head)
    }
    return PreparedResponse(head: head, fileDescriptor: descriptor, expectedBodyBytes: size)
  }

  static func errorResponse(
    status: Int,
    reason: String,
    extraHeaders: [(String, String)] = []
  ) -> Data {
    formatResponse(
      status: status,
      reason: reason,
      headers: extraHeaders + [("Content-Length", "0")],
      body: Data()
    )
  }

  private static func formatResponse(
    status: Int,
    reason: String,
    headers: [(String, String)],
    body: Data
  ) -> Data {
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    for (name, value) in headers {
      head += "\(name): \(value)\r\n"
    }
    head += "X-Content-Type-Options: nosniff\r\n"
    head += "Cache-Control: no-store\r\n"
    head += "Connection: close\r\n\r\n"
    var response = Data(head.utf8)
    response.append(body)
    return response
  }

  private static func contentType(for url: URL) -> String {
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "html", "htm": return "text/html; charset=utf-8"
    case "css": return "text/css; charset=utf-8"
    case "js", "mjs": return "text/javascript; charset=utf-8"
    case "json": return "application/json; charset=utf-8"
    case "svg": return "image/svg+xml"
    case "xml": return "application/xml; charset=utf-8"
    case "txt", "md": return "text/plain; charset=utf-8"
    case "woff2": return "font/woff2"
    case "wasm": return "application/wasm"
    default:
      if !ext.isEmpty, let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType
      {
        return mime
      }
      return "application/octet-stream"
    }
  }

  private static func httpDate(secondsSince1970: TimeInterval) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return formatter.string(from: Date(timeIntervalSince1970: secondsSince1970))
  }

  static func isContained(_ candidate: URL, within root: URL) -> Bool {
    let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
    let candidatePath = candidate.standardizedFileURL.resolvingSymlinksInPath().path
    return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
  }
}
