import Foundation

public struct MarkdownInlineAttachmentPlan: Hashable, Sendable {
  public var items: [MarkdownInlineAttachmentItem]
  fileprivate var supportsLineUpdates = false

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.items == rhs.items }

  public func hash(into hasher: inout Hasher) { hasher.combine(items) }

  public init(items: [MarkdownInlineAttachmentItem]) {
    self.items = items
  }

  /// Binary-searches `items` (ordered by `range.location`) for an exact range match.
  public func item(matching range: NSRange) -> MarkdownInlineAttachmentItem? {
    var low = 0
    var high = items.count
    while low < high {
      let mid = low + ((high - low) / 2)
      if items[mid].range.location < range.location {
        low = mid + 1
      } else {
        high = mid
      }
    }
    var index = low
    while index < items.count, items[index].range.location == range.location {
      if items[index].range == range { return items[index] }
      index += 1
    }
    return nil
  }
}

public struct MarkdownInlineAttachmentItem: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case image(reference: String, altText: String)
    case formula(source: String, displayMode: MarkdownFormulaDisplayMode)
    case liveBlock(MarkdownLiveBlock)
  }

  public var range: NSRange
  public var kind: Kind

  public init(range: NSRange, kind: Kind) {
    self.range = range
    self.kind = kind
  }
}

public enum MarkdownFormulaDisplayMode: String, Hashable, Sendable {
  case inline
  case display
}

public enum MarkdownInlineAttachmentPlanService {
  private static let incrementalMaximumEditLength = 4_096
  private static let attachmentSyntaxCharacters = CharacterSet(
    charactersIn: "\r\n$\\`~![]()<>|:{}%"
  )
  private static let imageExpression = try? NSRegularExpression(
    pattern:
      #"^[ \t]*!\[((?:\\[^\r\n]|[^\]\\\r\n])*)\]\((?:<([^>]+)>|(.+?))(?:\s+(?:\"[^\"]*\"|'[^']*'|\([^)]*\)))?\)[ \t]*$"#,
    options: [.anchorsMatchLines]
  )
  private static let formulaExpressions: [NSRegularExpression] = [
    try? NSRegularExpression(pattern: #"(?s)(?<!\\)\$\$(.+?)(?<!\\)\$\$"#),
    try? NSRegularExpression(pattern: #"(?s)(?<!\\)\\\[(.+?)(?<!\\)\\\]"#),
  ].compactMap { $0 }
  private static let inlineFormulaExpression = try? NSRegularExpression(
    pattern: #"(?<!\\)(?<!\$)\$(?![\s$])((?:\\[^\r\n]|[^$\\\r\n])+?)(?<![\s\\])\$(?!\$)"#
  )

  public static func plan(in markdown: String) -> MarkdownInlineAttachmentPlan {
    let source = markdown as NSString
    guard source.length > 0 else {
      var result = MarkdownInlineAttachmentPlan(items: [])
      result.supportsLineUpdates = true
      return result
    }
    let fullRange = NSRange(location: 0, length: source.length)
    let protectedRanges = MarkdownCodeRangeScanner.scan(markdown).allRanges
    var items: [MarkdownInlineAttachmentItem] = []

    if let imageExpression {
      for match in imageExpression.matches(in: markdown, range: fullRange) {
        guard match.numberOfRanges >= 4,
          !intersects(match.range, protectedRanges),
          let referenceRange = [match.range(at: 2), match.range(at: 3)]
            .first(where: { $0.location != NSNotFound })
        else { continue }
        let altText =
          match.range(at: 1).location == NSNotFound
          ? ""
          : source.substring(with: match.range(at: 1))
        items.append(
          MarkdownInlineAttachmentItem(
            range: match.range,
            kind: .image(
              reference: source.substring(with: referenceRange),
              altText: altText
            )
          )
        )
      }
    }

    for occurrence in MarkdownImageSource.occurrences(in: markdown)
    where occurrence.image.widthPercent != nil {
      items.append(
        MarkdownInlineAttachmentItem(
          range: occurrence.range,
          kind: .image(reference: occurrence.image.reference, altText: occurrence.image.altText)))
    }

    for expression in formulaExpressions {
      for match in expression.matches(in: markdown, range: fullRange) {
        guard match.numberOfRanges > 1,
          !intersects(match.range, protectedRanges),
          occupiesWholeLines(match.range, in: source)
        else { continue }
        let formula = source.substring(with: match.range(at: 1))
          .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !formula.isEmpty else { continue }
        items.append(
          MarkdownInlineAttachmentItem(
            range: match.range,
            kind: .formula(source: formula, displayMode: .display)
          )
        )
      }
    }

    if let inlineFormulaExpression {
      for match in inlineFormulaExpression.matches(in: markdown, range: fullRange) {
        guard match.numberOfRanges > 1,
          !intersects(match.range, protectedRanges)
        else { continue }
        let formula = source.substring(with: match.range(at: 1))
        guard !formula.isEmpty else { continue }
        items.append(
          MarkdownInlineAttachmentItem(
            range: match.range,
            kind: .formula(source: formula, displayMode: .inline)
          )
        )
      }
    }

    let orderedItems = items.sorted { lhs, rhs in
      lhs.range.location == rhs.range.location
        ? lhs.range.length > rhs.range.length
        : lhs.range.location < rhs.range.location
    }
    var selected: [MarkdownInlineAttachmentItem] = []
    selected.reserveCapacity(orderedItems.count)
    for item in orderedItems {
      if let last = selected.last,
        NSIntersectionRange(last.range, item.range).length > 0
      {
        continue
      }
      selected.append(item)
    }
    var result = MarkdownInlineAttachmentPlan(items: selected)
    result.supportsLineUpdates = isLineLocal(markdown)
    return result
  }

  /// Reuses ordinary text edits, or replans one bounded line when the cached
  /// document has no syntax that can connect that line to another paragraph.
  /// Cross-line syntax keeps the conservative full-plan fallback.
  public static func incrementallyUpdatedPlan(
    _ previousPlan: MarkdownInlineAttachmentPlan,
    previousMarkdown: String,
    currentMarkdown: String,
    replacedRange: NSRange,
    allowStructuralLineUpdates: Bool = true
  ) -> MarkdownInlineAttachmentPlan? {
    let previousSource = previousMarkdown as NSString
    let currentSource = currentMarkdown as NSString
    guard replacedRange.location != NSNotFound,
      replacedRange.location >= 0,
      replacedRange.length >= 0,
      replacedRange.location <= previousSource.length,
      replacedRange.length <= previousSource.length - replacedRange.location
    else { return nil }

    let insertedLength = currentSource.length - previousSource.length + replacedRange.length
    guard insertedLength >= 0,
      insertedLength <= incrementalMaximumEditLength,
      replacedRange.length <= incrementalMaximumEditLength
    else { return nil }

    let insertedRange = NSRange(location: replacedRange.location, length: insertedLength)
    let removedText = previousSource.substring(with: replacedRange)
    let insertedText = currentSource.substring(with: insertedRange)
    guard !containsAttachmentSyntax(removedText),
      !containsAttachmentSyntax(insertedText),
      !editedLineContainsAttachmentSyntax(replacedRange, source: previousSource),
      !editTouchesAttachmentLine(replacedRange, items: previousPlan.items, source: previousSource)
    else {
      guard allowStructuralLineUpdates else { return nil }
      return replanningEditedLine(
        previousPlan, previous: previousSource, current: currentSource,
        replacedRange: replacedRange, insertedRange: insertedRange,
        removedText: removedText, insertedText: insertedText)
    }

    let delta = insertedLength - replacedRange.length
    let replacedEnd = NSMaxRange(replacedRange)
    let updatedItems = previousPlan.items.map { item -> MarkdownInlineAttachmentItem in
      guard item.range.location >= replacedEnd else { return item }
      let range = NSRange(location: item.range.location + delta, length: item.range.length)
      let kind: MarkdownInlineAttachmentItem.Kind
      if case .liveBlock(let block) = item.kind {
        kind = .liveBlock(.init(range: range, kind: block.kind, source: block.source))
      } else {
        kind = item.kind
      }
      return MarkdownInlineAttachmentItem(range: range, kind: kind)
    }
    var result = previousPlan
    result.items = updatedItems
    return result
  }

  private static func isLineLocal(_ markdown: String) -> Bool {
    // Backtick spans can cross paragraphs; fences and display math can change
    // the interpretation of any later line. Reference definitions are kept on
    // the full path even though the currently supported image dialect is inline.
    guard !markdown.contains("`"), !markdown.contains("~"), !markdown.contains("\\"),
      !markdown.contains("$$"), !markdown.contains("]:")
    else { return false }
    // The legacy standalone-image expression permits line breaks inside alt,
    // angle destinations, and titles. An incomplete image on *any* line could
    // therefore be completed by editing a different line. Only complete,
    // self-contained image lines are eligible; malformed HTML is conservative too.
    for line in markdown.split(whereSeparator: { $0.isNewline })
    where line.contains("![") || line.contains("<") || line.contains(">") {
      guard MarkdownImageSource.parse(String(line)) != nil else { return false }
    }
    return true
  }

  private static func replanningEditedLine(
    _ previousPlan: MarkdownInlineAttachmentPlan,
    previous: NSString, current: NSString,
    replacedRange: NSRange, insertedRange: NSRange,
    removedText: String, insertedText: String
  ) -> MarkdownInlineAttachmentPlan? {
    guard previousPlan.supportsLineUpdates,
      !removedText.contains(where: { $0.isNewline }),
      !insertedText.contains(where: { $0.isNewline }),
      !previousPlan.items.contains(where: {
        if case .liveBlock = $0.kind { return true }
        return false
      })
    else { return nil }
    let oldLine = previous.lineRange(for: replacedRange)
    let newLine = current.lineRange(for: insertedRange)
    guard oldLine.location == newLine.location,
      oldLine.length <= incrementalMaximumEditLength,
      newLine.length <= incrementalMaximumEditLength
    else { return nil }
    let text = current.substring(with: newLine)
    guard isLineLocal(text) else { return nil }
    let delta = insertedRange.length - replacedRange.length
    var items = previousPlan.items.compactMap { item -> MarkdownInlineAttachmentItem? in
      if NSIntersectionRange(item.range, oldLine).length > 0 { return nil }
      guard item.range.location >= NSMaxRange(oldLine) else { return item }
      return MarkdownInlineAttachmentItem(
        range: NSRange(location: item.range.location + delta, length: item.range.length),
        kind: item.kind)
    }
    items.append(
      contentsOf: plan(in: text).items.map {
        MarkdownInlineAttachmentItem(
          range: NSRange(location: newLine.location + $0.range.location, length: $0.range.length),
          kind: $0.kind)
      })
    items.sort { $0.range.location < $1.range.location }
    var result = previousPlan
    result.items = items
    return result
  }

  private static func occupiesWholeLines(_ range: NSRange, in source: NSString) -> Bool {
    let lineRange = source.lineRange(for: range)
    let prefixRange = NSRange(
      location: lineRange.location,
      length: max(0, range.location - lineRange.location)
    )
    let suffixStart = NSMaxRange(range)
    let suffixRange = NSRange(
      location: suffixStart,
      length: max(0, NSMaxRange(lineRange) - suffixStart)
    )
    let whitespace = CharacterSet.whitespacesAndNewlines
    return source.substring(with: prefixRange).trimmingCharacters(in: whitespace).isEmpty
      && source.substring(with: suffixRange).trimmingCharacters(in: whitespace).isEmpty
  }

  private static func intersects(_ range: NSRange, _ ranges: [NSRange]) -> Bool {
    ranges.contains { NSIntersectionRange(range, $0).length > 0 }
  }

  private static func containsAttachmentSyntax(_ text: String) -> Bool {
    text.rangeOfCharacter(from: attachmentSyntaxCharacters) != nil
  }

  private static func editedLineContainsAttachmentSyntax(_ range: NSRange, source: NSString) -> Bool
  {
    let line = source.lineRange(for: range)
    guard line.length <= incrementalMaximumEditLength else { return true }
    return containsAttachmentSyntax(source.substring(with: line).trimmingCharacters(in: .newlines))
  }

  private static func editTouchesAttachmentLine(
    _ editRange: NSRange,
    items: [MarkdownInlineAttachmentItem],
    source: NSString
  ) -> Bool {
    items.contains { item in
      let lineRange = source.lineRange(for: item.range)
      if editRange.length == 0 {
        return editRange.location >= lineRange.location
          && editRange.location <= NSMaxRange(lineRange)
      }
      return NSIntersectionRange(editRange, lineRange).length > 0
    }
  }
}
