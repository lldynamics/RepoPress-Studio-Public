import Foundation

public enum MarkdownCalloutKind: String, CaseIterable, Equatable, Sendable, Identifiable {
  case note
  case tip
  case important
  case warning
  case caution
  case letter

  public var id: String { rawValue }

  public var directiveMarker: String {
    switch self {
    case .note: "NOTE"
    case .tip: "TIP"
    case .important: "IMPORTANT"
    case .warning: "WARNING"
    case .caution: "CAUTION"
    case .letter: "LETTER"
    }
  }
}

enum MarkdownCalloutAndPairingSupport {
  private static let emptyPairs: [unichar: unichar] = [
    0x0028: 0x0029,  // ( )
    0x005B: 0x005D,  // [ ]
    0x007B: 0x007D,  // { }
    0xFF08: 0xFF09,  // （ ）
    0x3010: 0x3011,  // 【 】
    0x300A: 0x300B,  // 《 》
    0x0022: 0x0022,  // " "
    0x0027: 0x0027,  // ' '
    0x201C: 0x201D,  // “ ”
    0x2018: 0x2019,  // ‘ ’
    0x0060: 0x0060,  // ` `
    0x0024: 0x0024,  // $ $
  ]

  static func calloutEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange,
    kind: MarkdownCalloutKind,
    newline: String
  ) -> MarkdownSmartEdit? {
    // Expand to enclosing contiguous blockquote when the selection already sits inside a callout.
    let targetRange = enclosingCalloutBlockRange(in: source, around: affectedRange) ?? affectedRange
    let block = source.substring(with: targetRange) as NSString
    let segments = splitSegments(in: block)

    if let first = segments.first,
      let existingKind = parsedCalloutHeaderKind(in: first.content)
    {
      let indent = leadingHorizontalWhitespace(in: first.content)
      if existingKind == kind {
        let bodySegments = Array(segments.dropFirst())
        if bodySegments.isEmpty {
          let trailingEnding = first.ending
          return MarkdownSmartEdit(
            replacedRange: targetRange,
            replacement: trailingEnding,
            selectedRange: NSRange(location: targetRange.location, length: 0)
          )
        }
        let unwrapped = bodySegments.map { segment in
          stripSingleBlockquotePrefix(from: segment.content) + segment.ending
        }.joined()
        let contentLengthWithoutFinalEnding = max(
          0,
          unwrapped.utf16.count - (bodySegments.last?.ending.utf16.count ?? 0)
        )
        return MarkdownSmartEdit(
          replacedRange: targetRange,
          replacement: unwrapped,
          selectedRange: NSRange(
            location: targetRange.location,
            length: contentLengthWithoutFinalEnding
          )
        )
      } else {
        let newHeader = "\(indent)> [!\(kind.directiveMarker)]" + first.ending
        let headerRange = NSRange(location: targetRange.location, length: first.fullLength)
        let delta = newHeader.utf16.count - first.fullLength
        let updatedSelection: NSRange
        if selection.location >= NSMaxRange(headerRange) {
          updatedSelection = NSRange(
            location: max(targetRange.location, selection.location + delta),
            length: selection.length
          )
        } else {
          updatedSelection = NSRange(
            location: targetRange.location + newHeader.utf16.count,
            length: 0
          )
        }
        return MarkdownSmartEdit(
          replacedRange: headerRange,
          replacement: newHeader,
          selectedRange: updatedSelection
        )
      }
    }

    // Empty single line: insert header + quoted body line and place caret inside body line.
    if selection.length == 0,
      segments.count == 1,
      segments[0].content.trimmingCharacters(in: .whitespaces).isEmpty
    {
      let indent = segments[0].content
      let header = "\(indent)> [!\(kind.directiveMarker)]\(newline)\(indent)> "
      let replacement = header + segments[0].ending
      return MarkdownSmartEdit(
        replacedRange: targetRange,
        replacement: replacement,
        selectedRange: NSRange(
          location: targetRange.location + header.utf16.count,
          length: 0
        )
      )
    }

    let firstIndent = segments.first.map { leadingHorizontalWhitespace(in: $0.content) } ?? ""
    let headerLine = "\(firstIndent)> [!\(kind.directiveMarker)]\(newline)"
    let bodyText = segments.map { segment -> String in
      let stripped = stripSingleBlockquotePrefix(from: segment.content)
      if stripped.trimmingCharacters(in: .whitespaces).isEmpty {
        return "\(firstIndent)>" + segment.ending
      }
      return "\(firstIndent)> " + stripped + segment.ending
    }.joined()
    let replacement = headerLine + bodyText
    let trailingEndingLength = segments.last?.ending.utf16.count ?? 0
    let bodySelectionLength = max(0, bodyText.utf16.count - trailingEndingLength)
    let updatedSelection: NSRange
    if selection.length == 0 {
      updatedSelection = NSRange(
        location: targetRange.location + headerLine.utf16.count + bodySelectionLength,
        length: 0
      )
    } else {
      updatedSelection = NSRange(
        location: targetRange.location + headerLine.utf16.count,
        length: bodySelectionLength
      )
    }
    return MarkdownSmartEdit(
      replacedRange: targetRange,
      replacement: replacement,
      selectedRange: updatedSelection
    )
  }

  static func fencePairingEdit(
    in source: NSString,
    selection: NSRange,
    fence: String,
    newline: String
  ) -> MarkdownSmartEdit {
    let selectedText = source.substring(with: selection)
    if selection.length == 0 {
      let replacement = fence + newline + newline + fence
      return MarkdownSmartEdit(
        replacedRange: selection,
        replacement: replacement,
        selectedRange: NSRange(
          location: selection.location + fence.utf16.count + newline.utf16.count,
          length: 0
        )
      )
    }

    let suffix = selectedText.last?.isNewline == true ? fence : newline + fence
    let prefix = fence + newline
    return MarkdownSmartEdit(
      replacedRange: selection,
      replacement: prefix + selectedText + suffix,
      selectedRange: NSRange(
        location: selection.location + prefix.utf16.count,
        length: selection.length
      )
    )
  }

  static func dollarPairingEdit(
    in markdown: String,
    source: NSString,
    selection: NSRange
  ) -> MarkdownSmartEdit? {
    // Never auto-pair '$' inside fenced or inline code, or after an odd backslash escape.
    let codeRanges = MarkdownCodeRangeScanner.scan(markdown).allRanges
    if codeRanges.contains(where: { range in
      selection.length == 0
        ? (selection.location >= range.location && selection.location < NSMaxRange(range))
        : NSIntersectionRange(selection, range).length > 0
    }) {
      return nil
    }
    if isEscapedByBackslash(in: source, at: selection.location) {
      return nil
    }

    if selection.length > 0 {
      let selectedText = source.substring(with: selection)
      return MarkdownSmartEdit(
        replacedRange: selection,
        replacement: "$\(selectedText)$",
        selectedRange: NSRange(location: selection.location + 1, length: selection.length)
      )
    }

    let cursor = selection.location
    let prevUnit: unichar? = cursor > 0 ? source.character(at: cursor - 1) : nil
    let nextUnit: unichar? = cursor < source.length ? source.character(at: cursor) : nil

    // Typing a second '$' right inside an empty '$|$' upgrades to '$$|$$'.
    if prevUnit == 0x24, nextUnit == 0x24 {
      let prevPrevIsDollar = cursor >= 2 && source.character(at: cursor - 2) == 0x24
      let nextNextIsDollar = cursor + 1 < source.length && source.character(at: cursor + 1) == 0x24
      if !prevPrevIsDollar && !nextNextIsDollar {
        return MarkdownSmartEdit(
          replacedRange: NSRange(location: cursor - 1, length: 2),
          replacement: "$$$$",
          selectedRange: NSRange(location: cursor + 1, length: 0)
        )
      }
    }

    // Skip over an existing closing '$'.
    if nextUnit == 0x24 {
      return MarkdownSmartEdit(
        replacedRange: selection,
        replacement: "",
        selectedRange: NSRange(location: cursor + 1, length: 0)
      )
    }

    // Avoid pairing currency or variable tokens when immediately adjacent to ASCII letters/digits
    // or another '$'.
    if let prevUnit, prevUnit == 0x24 || isASCIIAlphanumeric(prevUnit) {
      return nil
    }
    if let nextUnit, isASCIIAlphanumeric(nextUnit) {
      return nil
    }

    return MarkdownSmartEdit(
      replacedRange: selection,
      replacement: "$$",
      selectedRange: NSRange(location: cursor + 1, length: 0)
    )
  }

  static func backspacePairEdit(
    in markdown: String,
    selectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    guard selectedRange.length == 0,
      selectedRange.location > 0,
      selectedRange.location < source.length
    else {
      return nil
    }
    let cursor = selectedRange.location
    guard !isEscapedByBackslash(in: source, at: cursor - 1) else {
      return nil
    }
    let opening = source.character(at: cursor - 1)
    let closing = source.character(at: cursor)
    guard emptyPairs[opening] == closing else {
      return nil
    }
    if opening == 0x0024,
      MarkdownCodeBlockEditingService.enclosingInterior(in: source, for: selectedRange) != nil
    {
      return nil
    }
    return MarkdownSmartEdit(
      replacedRange: NSRange(location: cursor - 1, length: 2),
      replacement: "",
      selectedRange: NSRange(location: cursor - 1, length: 0)
    )
  }

  static func proseToggleCommentEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange,
    parsedIndentationAndContent: (String) -> (indentation: String, content: String)
  ) -> MarkdownSmartEdit? {
    let block = source.substring(with: affectedRange) as NSString
    let segments = splitSegments(in: block)
    guard !segments.isEmpty else { return nil }

    let commentPrefix = "<!-- "
    let commentSuffix = " -->"
    let compactPrefix = "<!--"
    let compactSuffix = "-->"

    let nonWhitespaceSegments = segments.filter {
      !$0.content.trimmingCharacters(in: .whitespaces).isEmpty
    }
    let allCommented =
      !nonWhitespaceSegments.isEmpty
      && nonWhitespaceSegments.allSatisfy { segment in
        let trimmed = segment.content.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix(compactPrefix) && trimmed.hasSuffix(compactSuffix)
      }

    let replacement = segments.map { segment -> String in
      let content = segment.content
      let trimmed = content.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty else { return content + segment.ending }

      let parsed = parsedIndentationAndContent(content)
      if allCommented {
        var unwrapped = trimmed
        if unwrapped.hasPrefix(commentPrefix) {
          unwrapped = String(unwrapped.dropFirst(commentPrefix.count))
        } else if unwrapped.hasPrefix(compactPrefix) {
          unwrapped = String(unwrapped.dropFirst(compactPrefix.count))
        }
        if unwrapped.hasSuffix(commentSuffix) {
          unwrapped = String(unwrapped.dropLast(commentSuffix.count))
        } else if unwrapped.hasSuffix(compactSuffix) {
          unwrapped = String(unwrapped.dropLast(compactSuffix.count))
        }
        return parsed.indentation + unwrapped + segment.ending
      } else {
        return parsed.indentation + commentPrefix + parsed.content + commentSuffix + segment.ending
      }
    }.joined()

    return MarkdownSmartEdit(
      replacedRange: affectedRange,
      replacement: replacement,
      selectedRange: selection.length == 0
        ? NSRange(
          location: min(selection.location, affectedRange.location + replacement.utf16.count),
          length: 0
        )
        : NSRange(location: affectedRange.location, length: replacement.utf16.count)
    )
  }

  // MARK: - Helpers

  private struct LinePart {
    let content: String
    let ending: String
    var fullLength: Int { content.utf16.count + ending.utf16.count }
  }

  private static func splitSegments(in block: NSString) -> [LinePart] {
    if block.length == 0 {
      return [LinePart(content: "", ending: "")]
    }
    var parts: [LinePart] = []
    var location = 0
    while location < block.length {
      var lineEnd = 0
      var contentsEnd = 0
      block.getLineStart(
        nil,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0)
      )
      parts.append(
        LinePart(
          content: block.substring(
            with: NSRange(location: location, length: contentsEnd - location)),
          ending: block.substring(
            with: NSRange(location: contentsEnd, length: lineEnd - contentsEnd))
        )
      )
      location = lineEnd
    }
    return parts
  }

  private static func enclosingCalloutBlockRange(
    in source: NSString,
    around affectedRange: NSRange
  ) -> NSRange? {
    var start = affectedRange.location
    var end = NSMaxRange(affectedRange)

    // Walk upward while lines are blockquote lines.
    while start > 0 {
      let prevLine = source.lineRange(for: NSRange(location: start - 1, length: 0))
      let prevContent = lineContent(in: source, lineRange: prevLine)
      guard isBlockquoteLine(prevContent) else { break }
      start = prevLine.location
    }

    let firstLine = source.lineRange(for: NSRange(location: start, length: 0))
    guard parsedCalloutHeaderKind(in: lineContent(in: source, lineRange: firstLine)) != nil else {
      return nil
    }

    // Walk downward to cover the full contiguous blockquote of this callout.
    while end < source.length {
      let nextLine = source.lineRange(for: NSRange(location: end, length: 0))
      guard nextLine.length > 0 else { break }
      let nextContent = lineContent(in: source, lineRange: nextLine)
      guard isBlockquoteLine(nextContent) else { break }
      end = NSMaxRange(nextLine)
    }
    return NSRange(location: start, length: max(0, end - start))
  }

  private static func lineContent(in source: NSString, lineRange: NSRange) -> String {
    var contentsEnd = 0
    source.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: lineRange)
    return source.substring(
      with: NSRange(location: lineRange.location, length: max(0, contentsEnd - lineRange.location))
    )
  }

  private static func isBlockquoteLine(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
  }

  private static func parsedCalloutHeaderKind(in line: String) -> MarkdownCalloutKind? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix(">") else { return nil }
    let afterBracket = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
    guard afterBracket.hasPrefix("[!"), afterBracket.hasSuffix("]") else { return nil }
    let marker = afterBracket.dropFirst(2).dropLast().uppercased()
    return MarkdownCalloutKind.allCases.first { $0.directiveMarker == marker }
  }

  private static func leadingHorizontalWhitespace(in line: String) -> String {
    String(line.prefix { $0 == " " || $0 == "\t" })
  }

  private static func stripSingleBlockquotePrefix(from line: String) -> String {
    let indent = leadingHorizontalWhitespace(in: line)
    let rest = line.dropFirst(indent.count)
    guard rest.first == ">" else { return line }
    var body = rest.dropFirst()
    if body.first == " " || body.first == "\t" {
      body = body.dropFirst()
    }
    return indent + String(body)
  }

  private static func isEscapedByBackslash(in source: NSString, at location: Int) -> Bool {
    var cursor = location
    var count = 0
    while cursor > 0, source.character(at: cursor - 1) == 0x5C {
      count += 1
      cursor -= 1
    }
    return !count.isMultiple(of: 2)
  }

  private static func isASCIIAlphanumeric(_ unit: unichar) -> Bool {
    (unit >= 0x30 && unit <= 0x39)
      || (unit >= 0x41 && unit <= 0x5A)
      || (unit >= 0x61 && unit <= 0x7A)
  }
}
