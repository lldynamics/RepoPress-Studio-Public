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
    case readingContentLengthBody(statusCode: Int, headers: [String: String], contentLength: Int)
    case readingChunkedBody(statusCode: Int, headers: [String: String], decoded: Data)
    case readingConnectionCloseBody(statusCode: Int, headers: [String: String])
  }

  private let maximumBodyByteCount: Int
  private var buffer = Data()
  private var headerScanOffset = 0
  private var phase: Phase = .readingHeaders(interimCount: 0)
  private(set) package var receivedWireByteCount = 0

  package init(maximumBodyByteCount: Int) {
    self.maximumBodyByteCount = maximumBodyByteCount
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
        if [301, 302, 303, 307, 308].contains(statusCode) || !(200..<300).contains(statusCode) {
          return KnowledgePinnedHTTPResponse(
            data: Data(),
            statusCode: statusCode,
            headerFields: headers
          )
        }
        if let transferEncoding = headers["transfer-encoding"]?.lowercased() {
          let encodings = transferEncoding.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
          }
          guard encodings == ["chunked"] else {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          phase = .readingChunkedBody(statusCode: statusCode, headers: headers, decoded: Data())
          continue
        }
        if let rawLength = headers["content-length"] {
          guard rawLength.allSatisfy(\.isNumber),
            let contentLength = Int(rawLength),
            contentLength >= 0
          else {
            throw KnowledgeWebDownloadError.invalidResponse
          }
          guard contentLength <= maximumBodyByteCount else {
            throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
          }
          phase = .readingContentLengthBody(
            statusCode: statusCode, headers: headers, contentLength: contentLength)
          continue
        }
        phase = .readingConnectionCloseBody(statusCode: statusCode, headers: headers)

      case .readingContentLengthBody(let statusCode, let headers, let contentLength):
        guard buffer.count >= contentLength else {
          if connectionIsComplete { throw KnowledgeWebDownloadError.invalidResponse }
          break parseLoop
        }
        return KnowledgePinnedHTTPResponse(
          data: Data(buffer.prefix(contentLength)),
          statusCode: statusCode,
          headerFields: headers
        )

      case .readingChunkedBody(let statusCode, let headers, var decoded):
        let decodedBody = try decodeAvailableChunks(
          into: &decoded,
          connectionIsComplete: connectionIsComplete
        )
        guard let body = decodedBody else {
          phase = .readingChunkedBody(statusCode: statusCode, headers: headers, decoded: decoded)
          break parseLoop
        }
        return KnowledgePinnedHTTPResponse(
          data: body,
          statusCode: statusCode,
          headerFields: headers
        )

      case .readingConnectionCloseBody(let statusCode, let headers):
        guard buffer.count <= maximumBodyByteCount else {
          throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
        }
        guard connectionIsComplete else { break parseLoop }
        return KnowledgePinnedHTTPResponse(
          data: buffer,
          statusCode: statusCode,
          headerFields: headers
        )
      }
    }
    return nil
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

  private mutating func decodeAvailableChunks(
    into decoded: inout Data,
    connectionIsComplete: Bool
  ) throws -> Data? {
    var cursor = buffer.startIndex
    var committedCount = 0
    while true {
      let remaining = cursor..<buffer.endIndex
      guard let lineRange = buffer.range(of: Self.lineDelimiter, in: remaining) else {
        if connectionIsComplete
          || buffer.distance(from: cursor, to: buffer.endIndex) > Self.maximumHeaderByteCount
        {
          throw KnowledgeWebDownloadError.invalidResponse
        }
        break
      }
      guard let sizeLine = String(data: buffer[cursor..<lineRange.lowerBound], encoding: .ascii),
        let sizeToken = sizeLine.split(separator: ";", maxSplits: 1).first,
        !sizeToken.isEmpty,
        sizeToken.allSatisfy(\.isHexDigit),
        let chunkSize = Int(sizeToken, radix: 16),
        chunkSize >= 0
      else {
        throw KnowledgeWebDownloadError.invalidResponse
      }
      cursor = lineRange.upperBound

      if chunkSize == 0 {
        if buffer.distance(from: cursor, to: buffer.endIndex) >= 2,
          buffer[cursor] == 0x0d,
          buffer[buffer.index(after: cursor)] == 0x0a
        {
          return decoded
        }
        if buffer.range(of: Self.headerDelimiter, in: cursor..<buffer.endIndex) != nil {
          return decoded
        }
        if connectionIsComplete
          || buffer.distance(from: cursor, to: buffer.endIndex) > Self.maximumHeaderByteCount
        {
          throw KnowledgeWebDownloadError.invalidResponse
        }
        break
      }

      let addition = decoded.count.addingReportingOverflow(chunkSize)
      guard !addition.overflow, addition.partialValue <= maximumBodyByteCount else {
        throw KnowledgeWebDownloadError.byteLimitExceeded(maximumBodyByteCount)
      }
      guard buffer.distance(from: cursor, to: buffer.endIndex) >= chunkSize + 2 else {
        if connectionIsComplete { throw KnowledgeWebDownloadError.invalidResponse }
        break
      }
      let chunkEnd = buffer.index(cursor, offsetBy: chunkSize)
      let suffixEnd = buffer.index(chunkEnd, offsetBy: 2)
      guard buffer[chunkEnd] == 0x0d, buffer[buffer.index(after: chunkEnd)] == 0x0a else {
        throw KnowledgeWebDownloadError.invalidResponse
      }
      decoded.append(buffer[cursor..<chunkEnd])
      cursor = suffixEnd
      committedCount = buffer.distance(from: buffer.startIndex, to: cursor)
    }
    if committedCount > 0 { buffer.removeFirst(committedCount) }
    return nil
  }
}
