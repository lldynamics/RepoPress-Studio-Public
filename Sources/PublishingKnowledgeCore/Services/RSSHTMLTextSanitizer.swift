import Foundation

public enum RSSHTMLTextSanitizer {
  private static let numericEntityExpression = try? NSRegularExpression(
    pattern: "&(?:#x([0-9a-fA-F]+)|#([0-9]+)|([a-zA-Z][a-zA-Z0-9]+));",
    options: .caseInsensitive
  )

  /// Pure text conversion: safe to call from refresh/search workers without AppKit or network I/O.
  public static func plainText(from source: String) -> String {
    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return ""
    }

    let sanitized =
      source
      .replacingOccurrences(
        of: "<script\\b[\\s\\S]*?</script>",
        with: " ",
        options: [.regularExpression, .caseInsensitive]
      )
      .replacingOccurrences(
        of: "<style\\b[\\s\\S]*?</style>",
        with: " ",
        options: [.regularExpression, .caseInsensitive]
      )
      .replacingOccurrences(
        of: "<br\\s*/?>",
        with: "\n",
        options: [.regularExpression, .caseInsensitive]
      )
      .replacingOccurrences(
        of: "</(p|div|li|h[1-6]|blockquote|pre|section|article|tr|td|th)>",
        with: "\n",
        options: [.regularExpression, .caseInsensitive]
      )

    return normalizedText(fastPlainText(from: sanitized))
  }

  /// List previews and full text use the same deterministic, AppKit-free conversion.
  static func previewText(from source: String) -> String {
    plainText(from: source)
  }

  private static func fastPlainText(from source: String) -> String {
    let withoutTags = source.replacingOccurrences(
      of: #"<!--[\s\S]*?-->|<(?:"[^"]*"|'[^']*'|[^'">])*>"#,
      with: "",
      options: .regularExpression
    )
    return decodeHTMLEntities(withoutTags)
      .replacingOccurrences(of: "\u{00A0}", with: " ")
  }

  private static func decodeHTMLEntities(_ source: String) -> String {
    // Match against the original input exactly once. Decoded ampersands never become new matches.
    let namedEntities = [
      "AMP": "&", "LT": "<", "GT": ">", "QUOT": "\"",
      "nbsp": " ", "amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">",
      "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "ndash": "–", "mdash": "—",
      "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·",
      "laquo": "«", "raquo": "»", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢",
      "times": "×", "divide": "÷", "plusmn": "±", "deg": "°", "eacute": "é", "Eacute": "É",
    ]
    let decoded = source
    let range = NSRange(decoded.startIndex..., in: decoded)
    var output = ""
    var cursor = decoded.startIndex
    Self.numericEntityExpression?.enumerateMatches(in: decoded, range: range) { match, _, _ in
      guard let match,
        let matchRange = Range(match.range, in: decoded)
      else { return }
      output += String(decoded[cursor..<matchRange.lowerBound])
      let hexValueRange = Range(match.range(at: 1), in: decoded)
      let valueRange = hexValueRange ?? Range(match.range(at: 2), in: decoded)
      let rawValue = valueRange.map { String(decoded[$0]) } ?? ""
      let radix = hexValueRange == nil ? 10 : 16
      if let nameRange = Range(match.range(at: 3), in: decoded),
        let value = namedEntities[String(decoded[nameRange])]

      {
        output += value
      } else if let value = UInt32(rawValue, radix: radix), let scalar = UnicodeScalar(value),
        value != 0
      {
        output.append(Character(String(scalar)))
      } else {
        output += String(decoded[matchRange])
      }
      cursor = matchRange.upperBound
    }
    if cursor < decoded.endIndex {
      output += String(decoded[cursor...])
    }
    return output
  }

  private static func normalizedText(_ plainText: String) -> String {
    let normalizedLines =
      plainText
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { line in
        line
          .split(whereSeparator: { $0 == " " || $0 == "\t" })
          .joined(separator: " ")
          .trimmingCharacters(in: .whitespacesAndNewlines)
      }

    var result: [String] = []
    var emptyLineCount = 0
    for line in normalizedLines {
      if line.isEmpty {
        emptyLineCount += 1
        if emptyLineCount <= 2, !result.isEmpty {
          result.append("")
        }
      } else {
        emptyLineCount = 0
        result.append(line)
      }
    }
    return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
