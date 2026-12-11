import Foundation
import PublishingCoreSupport

extension KnowledgeWebContentSanitizer {
  func decodedHTMLSource(from data: Data) -> String {
    let source =
      String(data: data, encoding: .utf8)
      ?? String(data: data, encoding: .isoLatin1)
      ?? ""
    let loweredPrefix = source.prefix(2_048).lowercased()
    guard loweredPrefix.contains("content-type: multipart/related"),
      let payload = htmlPayloadFromMHTML(source)
    else {
      return source
    }
    return payload
  }

  private func htmlPayloadFromMHTML(_ source: String) -> String? {
    let normalized =
      source
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    guard let headerEnd = normalized.range(of: "\n\n") else { return nil }
    let headers = String(normalized[..<headerEnd.lowerBound])
    guard
      let boundary = firstCapture(
        in: headers,
        pattern: "boundary\\s*=\\s*(?:[\\\"']([^\\\"']+)[\\\"']|([^;\\s]+))"
      )?.nilIfEmpty
    else { return nil }

    for part in normalized[headerEnd.upperBound...].components(separatedBy: "--\(boundary)") {
      let trimmedPart = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let partHeaderEnd = trimmedPart.range(of: "\n\n") else { continue }
      let partHeaders = String(trimmedPart[..<partHeaderEnd.lowerBound]).lowercased()
      guard partHeaders.contains("content-type: text/html") else { continue }
      var body = String(trimmedPart[partHeaderEnd.upperBound...])
      if body.hasSuffix("--") { body.removeLast(2) }
      if partHeaders.contains("content-transfer-encoding: base64"),
        let decoded = Data(base64Encoded: body, options: [.ignoreUnknownCharacters])
      {
        return String(data: decoded, encoding: .utf8)
          ?? String(data: decoded, encoding: .isoLatin1)
      }
      if partHeaders.contains("content-transfer-encoding: quoted-printable") {
        let decoded = decodeQuotedPrintable(body)
        return String(data: decoded, encoding: .utf8)
          ?? String(data: decoded, encoding: .isoLatin1)
      }
      return body
    }
    return nil
  }

  private func decodeQuotedPrintable(_ source: String) -> Data {
    let bytes = Array(source.utf8)
    var output: [UInt8] = []
    var index = 0
    while index < bytes.count {
      if bytes[index] == 61 {
        if index + 1 < bytes.count, bytes[index + 1] == 10 {
          index += 2
          continue
        }
        if index + 2 < bytes.count,
          let high = hexadecimalValue(bytes[index + 1]),
          let low = hexadecimalValue(bytes[index + 2])
        {
          output.append(high * 16 + low)
          index += 3
          continue
        }
      }
      output.append(bytes[index])
      index += 1
    }
    return Data(output)
  }

  private func hexadecimalValue(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 48...57: byte - 48
    case 65...70: byte - 55
    case 97...102: byte - 87
    default: nil
    }
  }
}
