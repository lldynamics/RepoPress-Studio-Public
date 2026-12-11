import Foundation

extension MarkdownEmbeddedHTMLService {
  static func filterUnprotected<T>(
    _ items: [T],
    rangeOf: (T) -> NSRange,
    excluding sortedProtected: [NSRange]
  ) -> [T] {
    guard !sortedProtected.isEmpty else { return items }
    var result: [T] = []
    result.reserveCapacity(items.count)
    var protectedIndex = 0
    for item in items {
      let range = rangeOf(item)
      while protectedIndex < sortedProtected.count,
        NSMaxRange(sortedProtected[protectedIndex]) <= range.location
      {
        protectedIndex += 1
      }
      if protectedIndex < sortedProtected.count,
        sortedProtected[protectedIndex].location < NSMaxRange(range)
      {
        continue
      }
      result.append(item)
    }
    return result
  }

  static func applyingNonOverlappingEdits(
    _ edits: [(range: NSRange, replacement: String)],
    to source: NSString
  ) -> String {
    guard !edits.isEmpty else { return source as String }
    let sorted = edits.sorted { $0.range.location < $1.range.location }
    var output = ""
    output.reserveCapacity(source.length)
    var cursor = 0
    for edit in sorted {
      if edit.range.location > cursor {
        output += source.substring(
          with: NSRange(location: cursor, length: edit.range.location - cursor)
        )
      }
      output += edit.replacement
      cursor = NSMaxRange(edit.range)
    }
    if cursor < source.length {
      output += source.substring(from: cursor)
    }
    return output
  }

  static func replacingTokensByPrefix(
    _ prefix: String,
    suffix: String,
    in text: String,
    replacementForToken: (String) -> String?
  ) -> String {
    guard text.contains(prefix) else { return text }
    let source = text as NSString
    let prefixLength = (prefix as NSString).length
    let suffixLength = (suffix as NSString).length
    var output = ""
    output.reserveCapacity(source.length)
    var cursor = 0
    while cursor < source.length {
      let searchRange = NSRange(location: cursor, length: source.length - cursor)
      let hit = source.range(of: prefix, options: .literal, range: searchRange)
      guard hit.location != NSNotFound else {
        output += source.substring(from: cursor)
        break
      }
      if hit.location > cursor {
        output += source.substring(with: NSRange(location: cursor, length: hit.location - cursor))
      }
      if let tokenRange = matchedTokenRange(
        in: source,
        prefixEnd: hit.location + prefixLength,
        tokenStart: hit.location,
        suffix: suffix,
        suffixLength: suffixLength
      ) {
        let token = source.substring(with: tokenRange)
        if let replacement = replacementForToken(token) {
          output += replacement
          cursor = NSMaxRange(tokenRange)
          continue
        }
      }
      output += prefix
      cursor = hit.location + prefixLength
    }
    return output
  }

  static func restoringBlockTokens(
    _ tokens: [String: String],
    prefix: String,
    suffix: String,
    in rendered: String
  ) -> String {
    guard !tokens.isEmpty, rendered.contains(prefix) else { return rendered }
    let source = rendered as NSString
    let prefixLength = (prefix as NSString).length
    let suffixLength = (suffix as NSString).length
    var output = ""
    output.reserveCapacity(source.length)
    var cursor = 0
    while cursor < source.length {
      let searchRange = NSRange(location: cursor, length: source.length - cursor)
      let hit = source.range(of: prefix, options: .literal, range: searchRange)
      guard hit.location != NSNotFound else {
        output += source.substring(from: cursor)
        break
      }
      if let tokenRange = matchedTokenRange(
        in: source,
        prefixEnd: hit.location + prefixLength,
        tokenStart: hit.location,
        suffix: suffix,
        suffixLength: suffixLength
      ),
        let html = tokens[source.substring(with: tokenRange)]
      {
        let hasOpenP =
          tokenRange.location >= 3
          && source.substring(with: NSRange(location: tokenRange.location - 3, length: 3)) == "<p>"
        let hasCloseP =
          NSMaxRange(tokenRange) + 4 <= source.length
          && source.substring(with: NSRange(location: NSMaxRange(tokenRange), length: 4)) == "</p>"
        if hasOpenP && hasCloseP {
          let prefixLen = tokenRange.location - 3 - cursor
          if prefixLen > 0 {
            output += source.substring(with: NSRange(location: cursor, length: prefixLen))
          }
          output += html
          cursor = NSMaxRange(tokenRange) + 4
          continue
        }
        if isStandaloneBlockToken(tokenRange, in: source) {
          if tokenRange.location > cursor {
            output += source.substring(
              with: NSRange(location: cursor, length: tokenRange.location - cursor)
            )
          }
          output += html
          cursor = NSMaxRange(tokenRange)
          continue
        }
      }
      let advanceEnd = hit.location + prefixLength
      output += source.substring(with: NSRange(location: cursor, length: advanceEnd - cursor))
      cursor = advanceEnd
    }
    return output
  }

  private static func matchedTokenRange(
    in source: NSString,
    prefixEnd: Int,
    tokenStart: Int,
    suffix: String,
    suffixLength: Int
  ) -> NSRange? {
    let limit = min(source.length, prefixEnd + 64)
    guard limit - prefixEnd >= suffixLength else { return nil }
    let suffixHit = source.range(
      of: suffix,
      options: .literal,
      range: NSRange(location: prefixEnd, length: limit - prefixEnd)
    )
    guard suffixHit.location != NSNotFound else { return nil }
    for index in prefixEnd..<suffixHit.location {
      let unit = source.character(at: index)
      let isASCIIAlnum =
        (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
      guard isASCIIAlnum else { return nil }
    }
    return NSRange(location: tokenStart, length: NSMaxRange(suffixHit) - tokenStart)
  }

  static func containsASCII(_ byte: UInt8, in text: String) -> Bool {
    text.utf8.withContiguousStorageIfAvailable { bytes in
      guard let start = bytes.baseAddress else { return false }
      return memchr(start, Int32(byte), bytes.count) != nil
    } ?? text.utf8.contains(byte)
  }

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

  /// Maps original text and tag spans separately so restored markup is never parsed as another input tag.
  static func mapRenderedHTMLSegments(
    in html: String, transform: (String, _ insideTag: Bool) -> String
  ) -> String {
    let source = html as NSString
    var result = ""
    result.reserveCapacity(html.utf8.count)
    var cursor = 0
    while cursor < source.length {
      let remaining = NSRange(location: cursor, length: source.length - cursor)
      let opener = source.range(of: "<", options: .literal, range: remaining)
      guard opener.location != NSNotFound else {
        result += transform(source.substring(from: cursor), false)
        break
      }
      if opener.location > cursor {
        let gap = NSRange(location: cursor, length: opener.location - cursor)
        result += transform(source.substring(with: gap), false)
      }
      guard let tagEnd = renderedTagEnd(from: opener.location + 1, source: source) else {
        result += transform(source.substring(from: opener.location), false)
        break
      }
      let tagRange = NSRange(location: opener.location, length: tagEnd + 1 - opener.location)
      result += transform(source.substring(with: tagRange), true)
      cursor = NSMaxRange(tagRange)
    }
    return result
  }

  private static func renderedTagEnd(from start: Int, source: NSString) -> Int? {
    var quote: unichar?
    var cursor = start
    while cursor < source.length {
      let character = source.character(at: cursor)
      if let activeQuote = quote {
        if character == activeQuote { quote = nil }
      } else if character == 34 || character == 39 {
        quote = character
      } else if character == 62 {
        return cursor
      }
      cursor += 1
    }
    return nil
  }

  static let commentOpener: [UInt16] = Array("<!--".utf16)
  static let commentCloser: [UInt16] = Array("-->".utf16)

  static func rootTagName(in html: String) -> String? {
    let source = html as NSString
    guard source.length > 2, source.character(at: 0) == 60 else { return nil }
    var cursor = 1
    let start = cursor
    while cursor < source.length, isNameCharacter(source.character(at: cursor)) {
      cursor += 1
    }
    guard cursor > start else { return nil }
    return source.substring(with: NSRange(location: start, length: cursor - start)).lowercased()
  }

  static func updateAncestors(
    from rawTag: String,
    ancestors: inout [String]
  ) {
    let source = rawTag as NSString
    guard source.length >= 3,
      source.character(at: 0) == 60
    else { return }
    var cursor = 1
    if source.character(at: cursor) == 33 || source.character(at: cursor) == 63 {
      return
    }
    var isClosing = false
    if source.character(at: cursor) == 47 {
      isClosing = true
      cursor += 1
    }
    while cursor < source.length,
      source.character(at: cursor) == 32 || source.character(at: cursor) == 9
    {
      cursor += 1
    }
    let nameStart = cursor
    while cursor < source.length, isNameCharacter(source.character(at: cursor)) {
      cursor += 1
    }
    guard cursor > nameStart else { return }
    let name = source.substring(
      with: NSRange(
        location: nameStart,
        length: cursor - nameStart
      )
    ).lowercased()
    if isClosing {
      if let matchingIndex = ancestors.lastIndex(of: name) {
        ancestors.removeSubrange(matchingIndex...)
      }
      return
    }
    let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.hasSuffix("/>"), !voidTags.contains(name) else { return }
    ancestors.append(name)
  }

  static func skipWhitespace(_ source: NSString, cursor: inout Int) {
    while cursor < source.length {
      guard let scalar = UnicodeScalar(source.character(at: cursor)),
        CharacterSet.whitespacesAndNewlines.contains(scalar)
      else { break }
      cursor += 1
    }
  }

  static func isNameCharacter(_ value: unichar) -> Bool {
    guard let scalar = UnicodeScalar(value) else { return false }
    return CharacterSet.alphanumerics.contains(scalar) || value == 45 || value == 58
  }

  static func isAttributeNameCharacter(_ value: unichar) -> Bool {
    guard let scalar = UnicodeScalar(value) else { return false }
    return CharacterSet.alphanumerics.contains(scalar)
      || value == 45 || value == 95 || value == 58
  }

  static func matches(_ needle: [UInt16], at index: Int, in haystack: [UInt16]) -> Bool {
    guard index + needle.count <= haystack.count else { return false }
    for offset in 0..<needle.count where haystack[index + offset] != needle[offset] {
      return false
    }
    return true
  }

  static func find(
    _ needle: [UInt16],
    from start: Int,
    in haystack: [UInt16],
    scanBudget: inout Int
  ) -> Int? {
    guard !needle.isEmpty, start < haystack.count else { return nil }
    var index = start
    while index + needle.count <= haystack.count, scanBudget > 0 {
      scanBudget -= 1
      if matches(needle, at: index, in: haystack) { return index }
      index += 1
    }
    return nil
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
    guard !trimmed.isEmpty,
      !normalized.hasPrefix("//"),
      !normalized.hasPrefix("/\\"),
      !normalized.hasPrefix("\\")
    else { return false }
    if trimmed.hasPrefix("#") || trimmed.hasPrefix("./") || trimmed.hasPrefix("../") {
      return true
    }
    if trimmed.hasPrefix("/") {
      let pathOnly = normalized.prefix(while: { $0 != "?" && $0 != "#" })
      return !pathOnly.contains("\\")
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
