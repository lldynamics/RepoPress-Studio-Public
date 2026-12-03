import Foundation

package enum KnowledgeHTTP1ResponseParser {
  package static func response(
    from wireData: Data,
    maximumBodyByteCount: Int,
    connectionIsComplete: Bool
  ) throws -> KnowledgePinnedHTTPResponse? {
    var parser = KnowledgeHTTP1IncrementalResponseParser(
      maximumBodyByteCount: maximumBodyByteCount
    )
    return try parser.append(wireData, connectionIsComplete: connectionIsComplete)
  }
}

package struct KnowledgeHTTP1IncrementalResponseParser {
  private static let headerDelimiter = Data("\r\n\r\n".utf8)
  private static let lineDelimiter = Data("\r\n".utf8)
  private static let maximumHeaderByteCount = 64 * 1_024
  private static let maximumInterimResponseCount = 4

  private enum Phase {
    case readingHeaders(interimCount: Int)
    case fixedBody(remaining: Int)
    case closeDelimitedBody
    case chunkSize
    case chunkBody(remaining: Int)
    case chunkTerminator
    case trailers
  }

  struct StreamSink: Sendable {
    let head: @Sendable (Int, [String: String]) throws -> Void
    let body: @Sendable (Data) throws -> Void
  }

  private let maximumBodyByteCount: Int
  private let stream: StreamSink?
  private var buffer = Data()
  private var body = Data()
  private var deliveredByteCount = 0
  private var statusCode = 0
  private var headers: [String: String] = [:]
  private var headerScanOffset = 0
  private var phase: Phase = .readingHeaders(interimCount: 0)
  private(set) package var receivedWireByteCount = 0

  package init(maximumBodyByteCount: Int) {
    self.init(maximumBodyByteCount: maximumBodyByteCount, stream: nil)
  }

  init(maximumBodyByteCount: Int, stream: StreamSink?) {
    self.maximumBodyByteCount = maximumBodyByteCount
    self.stream = stream
  }

  package mutating func append(
    _ chunk: Data,
    connectionIsComplete: Bool
  ) throws -> KnowledgePinnedHTTPResponse? {
    if !chunk.isEmpty {
      buffer.append(chunk)
      receivedWireByteCount += chunk.count
    }

    parseLoop: while true {
      switch phase {
      case .readingHeaders(let interimCount):
        let startOffset = max(0, headerScanOffset - 3)
        let searchStart =
          buffer.index(buffer.startIndex, offsetBy: startOffset, limitedBy: buffer.endIndex)
          ?? buffer.endIndex
        let searchRange = searchStart..<buffer.endIndex
        guard let headerRange = buffer.range(of: Self.headerDelimiter, in: searchRange) else {
          if buffer.count > Self.maximumHeaderByteCount || connectionIsComplete {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          headerScanOffset = buffer.count
          break parseLoop
        }
        let headerByteCount = buffer.distance(from: buffer.startIndex, to: headerRange.lowerBound)
        guard headerByteCount <= Self.maximumHeaderByteCount,
          let headerText = String(data: buffer[..<headerRange.lowerBound], encoding: .isoLatin1)
        else {
          throw KnowledgeWebDownloadError.invalidResponse
        }
        buffer.removeFirst(buffer.distance(from: buffer.startIndex, to: headerRange.upperBound))
        headerScanOffset = 0

        let (statusCode, headers) = try parseHeaderBlock(headerText)
        if (100...199).contains(statusCode) {
          guard statusCode != 101, interimCount < Self.maximumInterimResponseCount else {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          phase = .readingHeaders(interimCount: interimCount + 1)
          continue
        }
        self.statusCode = statusCode
        self.headers = headers
        guard (200..<300).contains(statusCode) else { return response() }
        if statusCode == 204 || statusCode == 205 {
          try stream?.head(statusCode, headers)
          return response()
        }
        if let transferEncoding = headers["transfer-encoding"]?.lowercased() {
          let encodings = transferEncoding.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
          }
          guard encodings == ["chunked"], headers["content-length"] == nil else {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          phase = .chunkSize
        } else if let rawLength = headers["content-length"] {
          guard rawLength.allSatisfy(\.isNumber),
            let contentLength = Int(rawLength),
            contentLength >= 0
          else {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          guard contentLength <= maximumBodyByteCount else {
            throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
          }
          phase = .fixedBody(remaining: contentLength)
        } else {
          phase = .closeDelimitedBody
        }
        try stream?.head(statusCode, headers)

      case .fixedBody(let remaining):
        let count = min(remaining, buffer.count)
        try deliver(count)
        if count == remaining { return response() }
        phase = .fixedBody(remaining: remaining - count)
        break parseLoop

      case .closeDelimitedBody:
        try deliver(buffer.count)
        if connectionIsComplete { return response() }
        break parseLoop

      case .chunkSize:
        guard let line = buffer.range(of: Self.lineDelimiter) else {
          guard buffer.count <= Self.maximumHeaderByteCount else {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          break parseLoop
        }
        guard line.lowerBound - buffer.startIndex <= Self.maximumHeaderByteCount,
          let sizeLine = String(data: buffer[..<line.lowerBound], encoding: .ascii),
          let sizeToken = sizeLine.split(separator: ";", maxSplits: 1).first,
          sizeToken.allSatisfy(\.isHexDigit),
          let size = Int(sizeToken, radix: 16), size >= 0
        else { throw KnowledgeWebDownloadError.invalidResponse }
        guard size <= maximumBodyByteCount - deliveredByteCount else {
          throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
        }
        buffer.removeFirst(line.upperBound - buffer.startIndex)
        phase = size == 0 ? .trailers : .chunkBody(remaining: size)

      case .chunkBody(let remaining):
        let count = min(remaining, buffer.count)
        try deliver(count)
        phase = count == remaining ? .chunkTerminator : .chunkBody(remaining: remaining - count)
        if count != remaining { break parseLoop }

      case .chunkTerminator:
        guard buffer.count >= 2 else { break parseLoop }
        guard buffer.starts(with: Self.lineDelimiter) else {
          throw KnowledgeWebDownloadError.invalidResponse
        }
        buffer.removeFirst(2)
        phase = .chunkSize

      case .trailers:
        if buffer.starts(with: Self.lineDelimiter) { return response() }
        if let end = buffer.range(of: Self.headerDelimiter),
          end.upperBound - buffer.startIndex <= Self.maximumHeaderByteCount
        {
          return response()
        }
        guard buffer.count <= Self.maximumHeaderByteCount else {
          throw KnowledgeWebDownloadError.invalidResponse
        }
        break parseLoop
      }
    }
    if connectionIsComplete { throw KnowledgeWebDownloadError.invalidResponse }
    return nil
  }

  private func response() -> KnowledgePinnedHTTPResponse {
    KnowledgePinnedHTTPResponse(data: body, statusCode: statusCode, headerFields: headers)
  }

  private mutating func deliver(_ count: Int) throws {
    guard count > 0 else { return }
    guard count <= maximumBodyByteCount - deliveredByteCount else {
      throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
    }
    if let stream {
      try stream.body(Data(buffer.prefix(count)))
    } else {
      body.append(buffer.prefix(count))
    }
    deliveredByteCount += count
    if count == buffer.count {
      buffer = Data()
    } else {
      buffer.removeFirst(count)
    }
  }

  private func parseHeaderBlock(_ headerText: String) throws -> (Int, [String: String]) {
    let lines = headerText.components(separatedBy: "\r\n")
    let statusParts = lines[0].split(separator: " ", maxSplits: 2)
    guard statusParts.count >= 2,
      statusParts[0].hasPrefix("HTTP/1."),
      let statusCode = Int(statusParts[1]),
      (100...599).contains(statusCode)
    else {
      throw KnowledgeWebDownloadError.invalidResponse
    }

    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard !line.hasPrefix(" "), !line.hasPrefix("\t"),
        let separator = line.firstIndex(of: ":")
      else {
        throw KnowledgeWebDownloadError.invalidResponse
      }
      let name = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = line[line.index(after: separator)...]
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty,
        name.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f && $0.value != 0x3a }),
        !value.contains("\0")
      else {
        throw KnowledgeWebDownloadError.invalidResponse
      }
      headers[name] = headers[name].map { "\($0), \(value)" } ?? value
    }
    return (statusCode, headers)
  }

}
