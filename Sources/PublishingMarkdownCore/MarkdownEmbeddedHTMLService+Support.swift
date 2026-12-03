import Foundation

extension MarkdownEmbeddedHTMLService {
  static func isReservedPreviewToken(_ raw: String) -> Bool {
    let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return lowered.hasPrefix("repopress-") || lowered.hasPrefix("preview-")
  }

  static func sanitizedClassListValue(_ raw: String) -> (value: String?, hadReservedToken: Bool) {
    let tokens = raw.split(whereSeparator: \.isWhitespace).map(String.init)
    let safeTokens = tokens.filter { !isReservedPreviewToken($0) }
    let hadReservedToken = safeTokens.count != tokens.count
    guard !safeTokens.isEmpty else {
      return (nil, hadReservedToken)
    }
    return (safeTokens.joined(separator: " "), hadReservedToken)
  }

  static func replacingStandaloneBlockToken(
    _ token: String,
    with replacementHTML: String,
    in html: String
  ) -> String {
    guard html.contains(token) else { return html }
    let source = html as NSString
    var result = ""
    var cursor = 0
    while cursor < source.length {
      let searchRange = NSRange(location: cursor, length: source.length - cursor)
      let match = source.range(of: token, options: [], range: searchRange)
      guard match.location != NSNotFound else {
        result += source.substring(from: cursor)
        break
      }
      if isStandaloneBlockToken(match, in: source) {
        result += source.substring(
          with: NSRange(location: cursor, length: match.location - cursor)
        )
        result += replacementHTML
      } else {
        result += source.substring(
          with: NSRange(location: cursor, length: NSMaxRange(match) - cursor)
        )
      }
      cursor = NSMaxRange(match)
    }
    return result
  }

  private static func isStandaloneBlockToken(_ match: NSRange, in source: NSString) -> Bool {
    var left = match.location
    while left > 0 {
      let unit = source.character(at: left - 1)
      if unit == 32 || unit == 9 {
        left -= 1
      } else {
        break
      }
    }
    let validLeft =
      left == 0
      || source.character(at: left - 1) == 10
      || source.character(at: left - 1) == 13
      || source.character(at: left - 1) == 62
    guard validLeft else { return false }

    var right = NSMaxRange(match)
    while right < source.length {
      let unit = source.character(at: right)
      if unit == 32 || unit == 9 {
        right += 1
      } else {
        break
      }
    }
    return right == source.length
      || source.character(at: right) == 10
      || source.character(at: right) == 13
      || source.character(at: right) == 60
  }

  static func isSafeURL(_ value: String, attribute: String) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalized = trimmed.unicodeScalars.filter {
      !CharacterSet.controlCharacters.contains($0)
        && !CharacterSet.whitespacesAndNewlines.contains($0)
    }.map(String.init).joined().lowercased()
    guard !trimmed.isEmpty, !normalized.hasPrefix("//") else { return false }
    if trimmed.hasPrefix("#") || trimmed.hasPrefix("/")
      || trimmed.hasPrefix("./") || trimmed.hasPrefix("../")
    {
      return true
    }
    guard let components = URLComponents(string: normalized),
      let scheme = components.scheme?.lowercased()
    else {
      return !trimmed.contains(":")
    }
    if attribute == "href" {
      return ["http", "https", "mailto"].contains(scheme)
    }
    if scheme == "publisher-asset" { return true }
    if scheme == "data", attribute == "src" {
      let allowedMIMETypes = [
        "image/png", "image/jpeg", "image/gif", "image/webp", "image/avif",
      ]
      return allowedMIMETypes.contains { mimeType in
        normalized.hasPrefix("data:\(mimeType);")
          || normalized.hasPrefix("data:\(mimeType),")
      }
    }
    return false
  }
}
