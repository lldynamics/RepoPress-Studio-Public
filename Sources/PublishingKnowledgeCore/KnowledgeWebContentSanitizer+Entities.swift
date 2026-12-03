import Foundation
import PublishingCoreSupport

extension KnowledgeWebContentSanitizer {
  private static let namedHTMLEntities: [String: String] = [
    "nbsp": " ", "amp": "&", "lt": "<", "gt": ">",
    "quot": "\"", "apos": "'", "ndash": "–", "mdash": "—",
    "hellip": "…", "middot": "·", "laquo": "“", "raquo": "”",
    "copy": "©", "reg": "®",
  ]

  func decodeHTMLEntities(_ value: String) -> String {
    guard value.contains("&") else { return value }
    var output = ""
    output.reserveCapacity(value.count)
    var cursor = value.startIndex
    while cursor < value.endIndex {
      guard let ampIndex = value[cursor...].firstIndex(of: "&") else {
        output += value[cursor...]
        break
      }
      output += value[cursor..<ampIndex]
      let afterAmp = value.index(after: ampIndex)
      if let semiIndex = findEntityTerminator(in: value, from: afterAmp) {
        let entityBody = value[afterAmp..<semiIndex]
        if let replacement = decodeEntityBody(entityBody) {
          output += replacement
          cursor = value.index(after: semiIndex)
          continue
        }
      }
      output.append("&")
      cursor = afterAmp
    }
    return output
  }

  private func findEntityTerminator(in value: String, from start: String.Index) -> String.Index? {
    var index = start
    var steps = 0
    while index < value.endIndex, steps < 16 {
      let ch = value[index]
      if ch == ";" { return index }
      if ch.isWhitespace || ch == "&" || ch == "<" { return nil }
      index = value.index(after: index)
      steps += 1
    }
    return nil
  }

  private func decodeEntityBody(_ body: Substring) -> String? {
    guard !body.isEmpty else { return nil }
    if body.hasPrefix("#x") || body.hasPrefix("#X") {
      let hex = body.dropFirst(2)
      guard !hex.isEmpty,
        let code = UInt32(hex, radix: 16),
        code != 0,
        let scalar = UnicodeScalar(code)
      else { return nil }
      return String(scalar)
    }
    if body.hasPrefix("#") {
      let decimal = body.dropFirst(1)
      guard !decimal.isEmpty,
        let code = UInt32(decimal, radix: 10),
        code != 0,
        let scalar = UnicodeScalar(code)
      else { return nil }
      return String(scalar)
    }
    return Self.namedHTMLEntities[body.lowercased()]
  }

  func sanitizedLinkDestination(_ rawValue: String) -> String? {
    let decoded = decodeHTMLEntities(rawValue)
    let trimmed = decoded.trimmedForPublishing
    guard !trimmed.isEmpty,
      !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    else { return nil }
    if trimmed.hasPrefix("#") { return trimmed }
    if trimmed.hasPrefix("/") && !trimmed.hasPrefix("//") { return trimmed }
    guard let components = URLComponents(string: trimmed),
      let scheme = components.scheme?.lowercased()
    else { return nil }
    switch scheme {
    case "http", "https":
      guard components.host?.isEmpty == false else { return nil }
      return trimmed
    case "mailto":
      guard !components.path.isEmpty else { return nil }
      return trimmed
    default:
      return nil
    }
  }

  func parsedAttributes(_ tag: String) -> [String: String] {
    var output: [String: String] = [:]
    let gt = tag.firstIndex(of: ">") ?? tag.endIndex
    var cursor = tag.startIndex
    if cursor < gt, tag[cursor] == "<" { cursor = tag.index(after: cursor) }
    while cursor < gt, tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
    while cursor < gt, !tag[cursor].isWhitespace, tag[cursor] != "/", tag[cursor] != ">" {
      cursor = tag.index(after: cursor)
    }

    while cursor < gt {
      while cursor < gt, tag[cursor].isWhitespace || tag[cursor] == "/" {
        cursor = tag.index(after: cursor)
      }
      guard cursor < gt, tag[cursor] != ">" else { break }
      let nameStart = cursor
      while cursor < gt, !tag[cursor].isWhitespace, tag[cursor] != "=",
        tag[cursor] != ">", tag[cursor] != "/"
      {
        cursor = tag.index(after: cursor)
      }
      let name = String(tag[nameStart..<cursor]).lowercased()
      guard !name.isEmpty else {
        cursor = tag.index(after: cursor)
        continue
      }
      while cursor < gt, tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
      guard cursor < gt, tag[cursor] == "=" else {
        output[name] = ""
        continue
      }
      cursor = tag.index(after: cursor)
      while cursor < gt, tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
      guard cursor < gt else { break }

      let value: String
      if tag[cursor] == "\"" || tag[cursor] == "'" {
        let quote = tag[cursor]
        cursor = tag.index(after: cursor)
        let valStart = cursor
        while cursor < gt, tag[cursor] != quote { cursor = tag.index(after: cursor) }
        value = String(tag[valStart..<cursor])
        if cursor < gt { cursor = tag.index(after: cursor) }
      } else {
        let valStart = cursor
        while cursor < gt, !tag[cursor].isWhitespace, tag[cursor] != ">" {
          cursor = tag.index(after: cursor)
        }
        value = String(tag[valStart..<cursor])
      }
      output[name] = value
    }
    return output
  }
}
