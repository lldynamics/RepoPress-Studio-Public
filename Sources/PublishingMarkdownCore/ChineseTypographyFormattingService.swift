import Foundation

/// Provides automated Chinese-Western mixed typography formatting ("Pangu Spacing"),
/// punctuation normalization, and whitespace cleanup while strictly preserving
/// Markdown syntax, Front Matter, code blocks, math, URLs, and inline markup.
public struct ChineseTypographyFormattingService: Sendable {
  public init() {}

  /// Formats the given Markdown document or snippet.
  public static func format(markdown: String) -> String {
    ChineseTypographyFormattingService().formattedText(for: markdown)
  }

  /// Plans a formatted text edit for the selected range or entire document as a single undoable transaction.
  ///
  /// When `selectedRange` is empty (`length == 0`), the full document is formatted while computing the
  /// minimal changed UTF-16 range and preserving the caller's caret position instead of jumping to `0`.
  public func formattingEdit(
    in markdown: String,
    selectedRange: NSRange? = nil
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    guard source.length > 0 else { return nil }

    if let selectedRange, selectedRange.length > 0 {
      let clampedStart = min(max(0, selectedRange.location), source.length)
      let clampedLength = min(selectedRange.length, source.length - clampedStart)
      guard clampedLength > 0 else { return nil }
      let targetRange = NSRange(location: clampedStart, length: clampedLength)
      let originalSubtext = source.substring(with: targetRange)
      let formattedSubtext = formattedText(for: originalSubtext)
      guard formattedSubtext != originalSubtext else { return nil }
      return MarkdownSmartEdit(
        replacedRange: targetRange,
        replacement: formattedSubtext,
        selectedRange: NSRange(
          location: targetRange.location,
          length: (formattedSubtext as NSString).length
        )
      )
    }

    let formatted = formattedText(for: markdown)
    guard formatted != markdown else { return nil }

    let mappedCaretLocation: Int
    if let selectedRange {
      let clampedCaret = min(max(0, selectedRange.location), source.length)
      mappedCaretLocation = Self.mapCaretUTF16Location(
        clampedCaret,
        from: source,
        to: formatted as NSString
      )
    } else {
      mappedCaretLocation = 0
    }

    let diff = Self.minimalReplacement(from: source, to: formatted as NSString)
    return MarkdownSmartEdit(
      replacedRange: diff.replacedRange,
      replacement: diff.replacement,
      selectedRange: NSRange(location: mappedCaretLocation, length: 0)
    )
  }

  /// Transforms text by adding spacing between CJK and Latin/digits, normalizing punctuation, and cleaning whitespace.
  public func formattedText(for markdown: String) -> String {
    guard !markdown.isEmpty else { return "" }

    var protectedEntries: [(token: String, original: String)] = []
    func makePlaceholder(for original: String) -> String {
      let token = "___CHINESE_TYPOGRAPHY_PROTECTED_\(protectedEntries.count)___"
      protectedEntries.append((token: token, original: original))
      return token
    }

    var processed = markdown

    // 1. Protect YAML (---) or TOML (+++) Front Matter at start of document.
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"^(?:---\r?\n[\s\S]*?\r?\n---|[+]{3}\r?\n[\s\S]*?\r?\n[+]{3})(?:\r?\n|$)"#,
      firstMatchOnly: true,
      transform: makePlaceholder
    )

    // 2. Protect fenced code blocks (``` or ~~~, including unclosed trailing fences).
    processed = replaceRegexMatches(
      in: processed,
      pattern:
        #"(?m)^([ \t]{0,3})(?:(`{3,})[^`\r\n]*|(~{3,})[^\r\n]*)(?:\r?\n[\s\S]*?(?:\r?\n[ \t]{0,3}(?:\2|\3)+[ \t]*\r?$|\z)|(?=\r?$))"#,
      transform: makePlaceholder
    )

    // 3. Protect display math blocks ($$...$$).
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"\$\$[\s\S]*?\$\$"#,
      transform: makePlaceholder
    )

    // 4. Protect inline code (`...`, ``...``) and inline math ($...$).
    processed = protectInlineCodeAndMath(in: processed, makePlaceholder: makePlaceholder)

    // 5. Protect SSG shortcodes / component tags ({{< ... >}}, {{% ... %}}, {{ ... }}, {% ... %}).
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"(\{\{<[\s\S]*?>\}\}|\{\{%[\s\S]*?%\}\}|\{\{[\s\S]*?\}\}|\{%[\s\S]*?%\})"#,
      transform: makePlaceholder
    )

    // 6. Protect HTML comments and inline/block HTML tags.
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"(<!--[\s\S]*?-->|<[^>\n]+>)"#,
      transform: makePlaceholder
    )

    // 7. Protect Wiki internal links ([[...]]) and footnote markers/headers ([^...]).
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"(\[\[[^\]\n]+\]\]|\[\^[^\]\n]+\]:?)"#,
      transform: makePlaceholder
    )

    // 8. Protect reference-style link definition lines ([id]: https://...).
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"(?m)^[ \t]{0,3}\[[^\]\n]+\]:[ \t]*\S+[^\n]*$"#,
      transform: makePlaceholder
    )

    // 9. Protect Markdown inline link/image destinations ](url) and reference labels ][id].
    processed = replaceRegexMatches(
      in: processed,
      pattern: #"(?<=\])(\([^)\n]+\)|\[[^\]\n]*\])"#,
      transform: makePlaceholder
    )

    // Perform typography formatting on unprotected prose.
    processed = formatTypography(processed)

    // Restore protected blocks in reverse order so nested placeholders resolve deterministically.
    for entry in protectedEntries.reversed() {
      processed = processed.replacingOccurrences(of: entry.token, with: entry.original)
    }

    return processed
  }

  // MARK: - Inline Code & Math Scanner

  private func protectInlineCodeAndMath(
    in text: String,
    makePlaceholder: (String) -> String
  ) -> String {
    let ns = text as NSString
    let length = ns.length
    guard length > 1 else { return text }

    var output = ""
    var cursor = 0
    var chunkStart = 0

    while cursor < length {
      let unit = ns.character(at: cursor)

      // Backslash escape: skip escaped character.
      if unit == 0x5C {  // '\'
        cursor += min(2, length - cursor)
        continue
      }

      // Multi-backtick or single-backtick inline code span.
      if unit == 0x60 {  // '`'
        var runLength = 1
        while cursor + runLength < length, ns.character(at: cursor + runLength) == 0x60 {
          runLength += 1
        }
        if let closingEnd = findClosingBackticks(
          in: ns,
          from: cursor + runLength,
          runLength: runLength
        ) {
          if cursor > chunkStart {
            output += ns.substring(with: NSRange(location: chunkStart, length: cursor - chunkStart))
          }
          let span = ns.substring(with: NSRange(location: cursor, length: closingEnd - cursor))
          output += makePlaceholder(span)
          cursor = closingEnd
          chunkStart = closingEnd
          continue
        }
        cursor += runLength
        continue
      }

      // Inline math ($...$) on a single line, avoiding currency like "$100 to $200".
      if unit == 0x24 {  // '$'
        if let mathEnd = findClosingInlineMath(in: ns, openingAt: cursor) {
          if cursor > chunkStart {
            output += ns.substring(with: NSRange(location: chunkStart, length: cursor - chunkStart))
          }
          let span = ns.substring(with: NSRange(location: cursor, length: mathEnd - cursor))
          output += makePlaceholder(span)
          cursor = mathEnd
          chunkStart = mathEnd
          continue
        }
      }

      cursor += 1
    }

    if chunkStart == 0 {
      return text
    }
    if chunkStart < length {
      output += ns.substring(from: chunkStart)
    }
    return output
  }

  private func findClosingBackticks(
    in source: NSString,
    from start: Int,
    runLength: Int
  ) -> Int? {
    var index = start
    let length = source.length
    while index < length {
      let ch = source.character(at: index)
      if ch == 0x0A || ch == 0x0D {
        return nil
      }
      if ch == 0x60 {
        var count = 1
        while index + count < length, source.character(at: index + count) == 0x60 {
          count += 1
        }
        if count == runLength {
          return index + count
        }
        index += count
        continue
      }
      index += 1
    }
    return nil
  }

  private func findClosingInlineMath(
    in source: NSString,
    openingAt start: Int
  ) -> Int? {
    let length = source.length
    guard start + 2 <= length else { return nil }
    // Opening '$' must not be part of '$$' and must not be followed by space/tab/newline.
    let firstInner = source.character(at: start + 1)
    if firstInner == 0x24 || Self.isWhitespaceOrNewline(firstInner) {
      return nil
    }

    var index = start + 1
    while index < length {
      let ch = source.character(at: index)
      if ch == 0x0A || ch == 0x0D {
        return nil
      }
      if ch == 0x5C {  // '\'
        index += min(2, length - index)
        continue
      }
      if ch == 0x24 {
        let prev = source.character(at: index - 1)
        guard !Self.isWhitespaceOrNewline(prev) else {
          return nil
        }
        // Closing '$' followed immediately by an ASCII digit indicates currency ("$10 and $20").
        if index + 1 < length {
          let next = source.character(at: index + 1)
          if next == 0x24 || (next >= 0x30 && next <= 0x39) {
            return nil
          }
        }
        let inner = source.substring(with: NSRange(location: start + 1, length: index - start - 1))
        // Pure digits/commas/periods such as "$100$" are rare, whereas "$100" never reaches here;
        // accept any non-empty inline math expression.
        return inner.isEmpty ? nil : index + 1
      }
      index += 1
    }
    return nil
  }

  // MARK: - Typography Rules

  private func formatTypography(_ text: String) -> String {
    var result = text
    let han = #"\p{Script=Han}"#

    result = result.replacingOccurrences(
      of: "(\(han))([a-zA-Z])",
      with: "$1 $2",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "([a-zA-Z])(\(han))",
      with: "$1 $2",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "(\(han))([0-9])",
      with: "$1 $2",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "([0-9])(\(han))",
      with: "$1 $2",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "[ \t]+([，。！？；：、）》】」』”’（《【「『“‘])",
      with: "$1",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "([（《【「『“‘])[ \t]+",
      with: "$1",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "([，。！？；：、）》】」』”’])[ \t]+",
      with: "$1",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "(?m)[ \t]+$",
      with: "",
      options: .regularExpression
    )
    result = result.replacingOccurrences(
      of: "\n{3,}",
      with: "\n\n",
      options: .regularExpression
    )

    return result
  }

  // MARK: - Regex & Diff Helpers

  private func replaceRegexMatches(
    in text: String,
    pattern: String,
    firstMatchOnly: Bool = false,
    transform: (String) -> String
  ) -> String {
    let ns = text as NSString
    guard ns.length > 0 else { return text }
    var searchRange = NSRange(location: 0, length: ns.length)
    var result = ""
    var lastLocation = 0
    var matchedAny = false

    while searchRange.length > 0 {
      let found = ns.range(of: pattern, options: .regularExpression, range: searchRange)
      guard found.location != NSNotFound, found.length > 0 else { break }
      matchedAny = true
      if found.location > lastLocation {
        result += ns.substring(
          with: NSRange(location: lastLocation, length: found.location - lastLocation)
        )
      }
      result += transform(ns.substring(with: found))
      lastLocation = NSMaxRange(found)
      if firstMatchOnly { break }
      searchRange = NSRange(location: lastLocation, length: ns.length - lastLocation)
    }

    guard matchedAny else { return text }
    if lastLocation < ns.length {
      result += ns.substring(from: lastLocation)
    }
    return result
  }

  static func minimalReplacement(
    from original: NSString,
    to updated: NSString
  ) -> (replacedRange: NSRange, replacement: String) {
    let commonLimit = min(original.length, updated.length)
    var prefix = 0
    while prefix < commonLimit, original.character(at: prefix) == updated.character(at: prefix) {
      prefix += 1
    }
    if prefix > 0,
      prefix < original.length || prefix < updated.length,
      UTF16.isLeadSurrogate(original.character(at: prefix - 1))
    {
      prefix -= 1
    }

    var suffix = 0
    let maxOriginalSuffix = original.length - prefix
    let maxUpdatedSuffix = updated.length - prefix
    while suffix < maxOriginalSuffix,
      suffix < maxUpdatedSuffix,
      original.character(at: original.length - 1 - suffix)
        == updated.character(at: updated.length - 1 - suffix)
    {
      suffix += 1
    }
    if suffix > 0,
      UTF16.isTrailSurrogate(original.character(at: original.length - suffix))
    {
      suffix -= 1
    }

    let replacedRange = NSRange(
      location: prefix,
      length: original.length - prefix - suffix
    )
    let replacementRange = NSRange(
      location: prefix,
      length: updated.length - prefix - suffix
    )
    return (replacedRange, updated.substring(with: replacementRange))
  }

  /// Maps a UTF-16 caret offset across typography formatting, which only inserts or removes
  /// horizontal whitespace and redundant blank lines while keeping non-whitespace code units 1-to-1.
  private static func mapCaretUTF16Location(
    _ caret: Int,
    from original: NSString,
    to formatted: NSString
  ) -> Int {
    if caret <= 0 { return 0 }
    if caret >= original.length { return formatted.length }

    var nonWhitespaceBeforeCaret = 0
    var trailingWhitespaceAfterAnchor = 0
    for index in 0..<caret {
      if isWhitespaceOrNewline(original.character(at: index)) {
        trailingWhitespaceAfterAnchor += 1
      } else {
        nonWhitespaceBeforeCaret += 1
        trailingWhitespaceAfterAnchor = 0
      }
    }

    var seenNonWhitespace = 0
    var anchorIndexInFormatted = 0
    if nonWhitespaceBeforeCaret > 0 {
      var idx = 0
      while idx < formatted.length, seenNonWhitespace < nonWhitespaceBeforeCaret {
        if !isWhitespaceOrNewline(formatted.character(at: idx)) {
          seenNonWhitespace += 1
        }
        idx += 1
      }
      anchorIndexInFormatted = idx
    }

    var preservedWhitespace = 0
    while anchorIndexInFormatted + preservedWhitespace < formatted.length,
      preservedWhitespace < trailingWhitespaceAfterAnchor,
      isWhitespaceOrNewline(formatted.character(at: anchorIndexInFormatted + preservedWhitespace))
    {
      preservedWhitespace += 1
    }

    var mapped = min(anchorIndexInFormatted + preservedWhitespace, formatted.length)
    if mapped > 0, mapped < formatted.length,
      UTF16.isTrailSurrogate(formatted.character(at: mapped))
    {
      mapped -= 1
    }
    return mapped
  }

  private static func isWhitespaceOrNewline(_ unit: unichar) -> Bool {
    unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
  }
}
