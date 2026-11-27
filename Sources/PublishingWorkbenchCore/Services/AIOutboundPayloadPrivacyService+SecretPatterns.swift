import Foundation

extension AIOutboundPayloadPrivacyService {
  func sanitizedStandaloneCredentials(
    in value: String,
    onMatch: () -> Void
  ) -> String {
    let patterns = [
      #"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}"#,
      #"(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9_]{20,}"#,
      #"(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}"#,
      #"(?<![A-Za-z0-9_-])glpat-[A-Za-z0-9_-]{20,}"#,
      #"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}"#,
      #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
    ]
    var sanitized = value
    for pattern in patterns {
      sanitized = replacingMatches(
        in: sanitized,
        pattern: pattern,
        replacement: "[secret removed]"
      ) { _ in
        onMatch()
      }
    }
    return sanitized
  }

  func replacingMatches(
    in value: String,
    pattern: String,
    replacement: String,
    onMatch: (String) -> Void
  ) -> String {
    let expression: NSRegularExpression
    do {
      expression = try NSRegularExpression(pattern: pattern)
    } catch {
      return value
    }
    let range = NSRange(value.startIndex..<value.endIndex, in: value)
    for match in expression.matches(in: value, range: range).reversed() {
      guard let swiftRange = Range(match.range, in: value) else { continue }
      onMatch(String(value[swiftRange]))
    }
    return expression.stringByReplacingMatches(
      in: value,
      range: range,
      withTemplate: replacement
    )
  }

  func replacingMatches(
    in value: String,
    pattern: String,
    replacementForMatch: (String) -> String,
    onMatch: (String) -> Void
  ) -> String {
    let expression: NSRegularExpression
    do {
      expression = try NSRegularExpression(pattern: pattern)
    } catch {
      return value
    }
    let source = value as NSString
    let mutable = NSMutableString(string: value)
    let range = NSRange(location: 0, length: source.length)
    for match in expression.matches(in: value, range: range).reversed() {
      let matched = source.substring(with: match.range)
      onMatch(matched)
      mutable.replaceCharacters(in: match.range, with: replacementForMatch(matched))
    }
    return mutable as String
  }
}
