import Foundation

package enum HTTPErrorResponseSanitizer {
  package static let maximumCharacterCount = 2_000

  package static func sanitize(
    data: Data,
    sensitiveValues: [String] = []
  ) -> String {
    // Decode only a bounded prefix. URLSession has already materialized the
    // response Data, but diagnostics should not create another unbounded String.
    let prefix = data.prefix(maximumCharacterCount * 4)
    return sanitize(
      text: String(decoding: prefix, as: UTF8.self),
      sensitiveValues: sensitiveValues,
      sourceWasTruncated: prefix.count < data.count
    )
  }

  package static func sanitize(
    text: String,
    sensitiveValues: [String] = []
  ) -> String {
    sanitize(text: text, sensitiveValues: sensitiveValues, sourceWasTruncated: false)
  }

  private static func sanitize(
    text: String,
    sensitiveValues: [String],
    sourceWasTruncated: Bool
  ) -> String {
    let prefix = text.utf8.prefix(maximumCharacterCount * 4)
    let truncatedInput = prefix.endIndex != text.utf8.endIndex
    var sanitized = String(decoding: prefix, as: UTF8.self)
    for value
      in sensitiveValues
      .map(\.trimmedForPublishing)
      .filter({ $0.count >= 4 })
      .sorted(by: { $0.count > $1.count })
    {
      sanitized = sanitized.replacingOccurrences(of: value, with: "[REDACTED]")
    }

    sanitized = redactingCredentials(in: sanitized)

    let wasTruncated =
      sourceWasTruncated || truncatedInput || sanitized.count > maximumCharacterCount
    if sanitized.count > maximumCharacterCount {
      sanitized = String(sanitized.prefix(maximumCharacterCount))
    }
    if wasTruncated {
      sanitized += "\n[远端响应已截断]"
    }
    return sanitized.trimmedForPublishing
  }

  // Match a block through EOF as well, since a diagnostic excerpt may end inside a key.
  private static let rules: [(NSRegularExpression?, String)] = [
    (
      #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----[\s\S]*?(?:-----END (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----|\z)"#,
      "[REDACTED]"
    ),
    (
      #"(?i)\b(?:proxy-)?authorization["']?\s*[:=]\s*["']?(?:bearer|basic|token)\s+[^\s"',;}\]]+"#,
      "[REDACTED]"
    ),
    (#"(?i)\b(bearer|basic)\s+[A-Za-z0-9._~+/=-]{4,}"#, "$1 [REDACTED]"),
    (
      #"(?i)(["']?(?:(?:proxy-)?authorization|api[_-]?key|access[_-]?token|private[_-]?token|client[_-]?secret|token|secret|password)["']?\s*[:=]\s*)(?:"(?:\\.|[^"\\])*(?:"|\z)|'(?:\\.|[^'\\])*(?:'|\z)|[^\s,;}\]]+)"#,
      "$1[REDACTED]"
    ),
    (
      #"(?<![\w-])(?:(?:sk|rk|pk|glpat)-[a-zA-Z0-9_-]{8,}|gh[pousr]_[a-zA-Z0-9_]{8,}|(?:github_pat_|vercel_|npm_|hf_|pypi-)[A-Za-z0-9_-]{8,}|(?:AKIA|ASIA)[0-9A-Z]{16}|AIza[\w-]{30,}|xox[baprs]-[a-zA-Z0-9-]{10,}|AGE-SECRET-KEY-[A-Z0-9]{20,}|SG\.[\w-]{16,}\.[\w-]{20,}|eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,})"#,
      "[REDACTED]"
    ),
  ].map { pattern, replacement in
    do {
      return (try NSRegularExpression(pattern: pattern), replacement)
    } catch {
      return (nil, replacement)
    }
  }

  package static func redactingCredentials(in text: String) -> String {
    var result = text
    for (expression, replacement) in rules {
      guard let expression else { return "[REDACTED]" }
      result = expression.stringByReplacingMatches(
        in: result, range: NSRange(result.startIndex..., in: result), withTemplate: replacement
      )
    }
    return result
  }
}
