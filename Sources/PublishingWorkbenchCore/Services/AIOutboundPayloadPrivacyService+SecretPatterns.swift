import Foundation
import PublishingAICore
import os

extension AIOutboundPayloadPrivacyService {
  private static let compiledRegexCache = OSAllocatedUnfairLock<[String: NSRegularExpression]>(
    initialState: [:]
  )

  static func compiledRegex(for pattern: String) -> NSRegularExpression? {
    compiledRegexCache.withLock { cache in
      if let existing = cache[pattern] {
        return existing
      }
      let compiled = try? NSRegularExpression(pattern: pattern)
      if let compiled {
        cache[pattern] = compiled
      }
      return compiled
    }
  }

  static let standaloneSecretPatterns: [String] = [
    #"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}"#,
    #"(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9_]{20,}"#,
    #"(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}"#,
    #"(?<![A-Za-z0-9_-])glpat-[A-Za-z0-9_-]{20,}"#,
    #"(?<![A-Za-z0-9_-])xox[baprs]-[A-Za-z0-9-]{10,}"#,
    #"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{35}(?![A-Za-z0-9_-])"#,
    #"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#,
    #"(?<![\w-])(?:sk_live_|hf_|npm_|pypi-|ya29\.)[A-Za-z0-9._-]{16,}"#,
    #"(?<![\w-])eyJ[\w-]{8,}\.[\w-]{8,}\.[\w-]{8,}"#,
    #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----|(?:\r?\n[A-Za-z0-9+/=:-]{16,})+)"#,
  ]

  static let secretAssignmentPattern =
    #"(?i)(?:\"?[A-Z0-9_-]*(?:_API_KEY|_ACCESS_TOKEN|_SECRET[A-Z0-9_-]*)\"?|\"?(?:api[_ -]?key|access[_ -]?token|authorization|client[_ -]?secret|password|token)\"?)\s*[:=]\s*(?:(?:Bearer|Basic|Token)\s+)?(?:\"(?:\\.|[^\"\\\r\n])*(?:\"|\z)|'[^'\r\n]*'|[^\s,;}\]]+)"#

  static let basicAuthURLPattern =
    #"(?i)[a-z][a-z0-9+.-]*://([^/\s@"'<>]+(?::[^/\s"'<>]+)?)@[^\s<>\"']+"#

  func sanitizedStandaloneCredentials(
    in value: String,
    onMatch: () -> Void
  ) -> String {
    var sanitized = value
    for pattern in Self.standaloneSecretPatterns {
      sanitized = replacingMatches(
        in: sanitized,
        pattern: pattern,
        replacement: "[secret removed]"
      ) { _ in
        onMatch()
      }
    }
    sanitized = replacingCaptureGroupMatches(
      in: sanitized,
      pattern: Self.basicAuthURLPattern,
      captureGroup: 1,
      replacement: "[secret removed]"
    ) { _ in
      onMatch()
    }
    return sanitized
  }

  func replacingCaptureGroupMatches(
    in value: String,
    pattern: String,
    captureGroup: Int,
    replacement: String,
    onMatch: (String) -> Void
  ) -> String {
    guard let expression = Self.compiledRegex(for: pattern) else { return value }
    let source = value as NSString
    let mutable = NSMutableString(string: value)
    let range = NSRange(location: 0, length: source.length)
    for match in expression.matches(in: value, range: range).reversed() {
      guard captureGroup < match.numberOfRanges else { continue }
      let targetRange = match.range(at: captureGroup)
      guard targetRange.location != NSNotFound else { continue }
      onMatch(source.substring(with: targetRange))
      mutable.replaceCharacters(in: targetRange, with: replacement)
    }
    return mutable as String
  }

  func replacingMatches(
    in value: String,
    pattern: String,
    replacement: String,
    onMatch: (String) -> Void
  ) -> String {
    guard let expression = Self.compiledRegex(for: pattern) else { return value }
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
    guard let expression = Self.compiledRegex(for: pattern) else { return value }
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

  func sanitizedMessageScan(
    _ messages: [AIChatMessage],
    redactionMap: AIOutboundRedactionMap? = nil
  ) -> (
    messages: [AIChatMessage],
    strippedFields: Set<AIOutboundPayloadStrippedField>,
    sensitiveCategories: Set<AIOutboundPayloadSensitiveCategory>
  ) {
    var stripped = Set<AIOutboundPayloadStrippedField>()
    var sensitive = Set<AIOutboundPayloadSensitiveCategory>()
    func scan(_ text: String) -> String {
      let result = sanitize(text)
      stripped.formUnion(result.strippedFields)
      sensitive.formUnion(result.sensitiveCategories)
      // Check only placeholders kept in the final messages. The originals
      // stay local and contribute categories, never transport text.
      if let redactionMap {
        for original in redactionMap.originalValues(referencedIn: text) {
          let originalResult = sanitize(original)
          stripped.formUnion(originalResult.strippedFields)
          sensitive.formUnion(originalResult.sensitiveCategories)
        }
      }
      return result.text
    }
    let sanitizedMessages = messages.map { message in
      var updated = message
      updated.content = message.content.map { content in
        switch content {
        case .text(let text):
          return .text(scan(text))
        case .parts(let parts):
          return .parts(
            parts.map { part in
              var sanitizedPart = part
              sanitizedPart.text = part.text.map(scan)
              if let url = part.imageURL?.url, !url.lowercased().hasPrefix("data:image/") {
                sanitizedPart.imageURL?.url = scan(url)
              }
              return sanitizedPart
            })
        }
      }
      if let toolCalls = message.toolCalls {
        updated.toolCalls = toolCalls.map { toolCall in
          var updatedToolCall = toolCall
          updatedToolCall.function.name = scan(toolCall.function.name)
          updatedToolCall.function.arguments = scan(toolCall.function.arguments)
          return updatedToolCall
        }
      }
      return updated
    }
    return (sanitizedMessages, stripped, sensitive)
  }

  func isLoopback(_ endpoint: URL) -> Bool {
    guard let host = endpoint.host?.lowercased() else { return false }
    return host == "localhost" || host == "127.0.0.1" || host == "::1"
  }
}
