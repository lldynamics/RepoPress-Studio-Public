import Foundation

public struct MarkdownLiveBlock: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable {
    case table
    case mermaid
    case math
    case shortcode
  }

  public let range: NSRange
  public let kind: Kind
  public let source: String

  public init(range: NSRange, kind: Kind, source: String) {
    self.range = range
    self.kind = kind
    self.source = source
  }
}

public enum MarkdownLiveBlockPlanService {
  private static let maximumDocumentLength = 2_000_000
  private static let maximumBlockLength = 16_000
  private static let maximumBlockCount = 80

  public static func blocks(in markdown: String) -> [MarkdownLiveBlock] {
    let source = markdown as NSString
    guard source.length > 0, source.length <= maximumDocumentLength else { return [] }
    let lines = makeLines(source)
    let protected = MarkdownCodeRangeScanner.scan(markdown).blockRanges
    let comments = commentRanges(source, lines: lines)
    let html = htmlRanges(source, lines: lines)
    let protectedRanges = normalizeRanges(protected + comments + html)
    let nonCodeExclusions = normalizeRanges(comments + html)

    let mermaid = mermaidBlocks(
      source, lines: lines, codeRanges: protectedRanges, exclusions: nonCodeExclusions)
    let shortcodes = shortcodeBlocks(in: markdown, source: source, protected: protectedRanges)
    let tables = tableBlocks(source, lines: lines, protected: protectedRanges)
    let math = mathBlocks(in: markdown, source: source, protected: protectedRanges)

    var accepted: [MarkdownLiveBlock] = []
    for candidates in [mermaid, shortcodes, tables, math] {
      for candidate in candidates.sorted(by: { $0.range.location < $1.range.location }) {
        guard candidate.range.length <= maximumBlockLength,
          !accepted.contains(where: { NSIntersectionRange($0.range, candidate.range).length > 0 })
        else { continue }
        accepted.append(candidate)
        if accepted.count == maximumBlockCount {
          return accepted.sorted { $0.range.location < $1.range.location }
        }
      }
    }
    return accepted.sorted { $0.range.location < $1.range.location }
  }

  private struct Line {
    let full: NSRange
    let content: NSRange
  }

  private static func makeLines(_ source: NSString) -> [Line] {
    guard source.length > 0 else { return [] }
    var result: [Line] = []
    var location = 0
    while location < source.length {
      let full = source.lineRange(for: NSRange(location: location, length: 0))
      var end = NSMaxRange(full)
      while end > full.location, [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
      result.append(
        Line(full: full, content: NSRange(location: full.location, length: end - full.location)))
      location = NSMaxRange(full)
    }
    return result
  }

  private static func mermaidBlocks(
    _ source: NSString, lines: [Line], codeRanges: [NSRange], exclusions: [NSRange]
  )
    -> [MarkdownLiveBlock]
  {
    var result: [MarkdownLiveBlock] = []
    var index = 0
    while index < lines.count {
      let text = source.substring(with: lines[index].content)
      guard let opening = fence(in: text), opening.info.lowercased() == "mermaid" else {
        index += 1
        continue
      }
      if let containingCode = containingRange(lines[index].full, in: codeRanges),
        containingCode.location != lines[index].full.location
      {
        index += 1
        continue
      }
      var closeIndex: Int?
      var cursor = index + 1
      while cursor < lines.count {
        let candidate = source.substring(with: lines[cursor].content)
        if let closing = fence(in: candidate), closing.marker == opening.marker,
          closing.length >= opening.length, closing.info.isEmpty
        {
          closeIndex = cursor
          break
        }
        cursor += 1
      }
      if let closeIndex {
        let range = NSRange(
          location: lines[index].full.location,
          length: NSMaxRange(lines[closeIndex].full) - lines[index].full.location
        )
        let innerStart = NSMaxRange(lines[index].full)
        let innerEnd = lines[closeIndex].full.location
        let inner = source.substring(
          with: NSRange(location: innerStart, length: max(0, innerEnd - innerStart)))
        if range.length <= maximumBlockLength, !intersects(range, exclusions) {
          result.append(MarkdownLiveBlock(range: range, kind: .mermaid, source: inner))
        }
        if result.count == maximumBlockCount { return result }
        index = closeIndex + 1
      } else {
        index += 1
      }
    }
    return result
  }

  private struct Fence {
    let marker: unichar
    let length: Int
    let info: String
  }

  private static func fence(in line: String) -> Fence? {
    let spaces = line.prefix { $0 == " " }.count
    guard spaces <= 3, !line.dropFirst(spaces).hasPrefix("\t") else { return nil }
    let trimmed = line.dropFirst(spaces).trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 3, let marker = trimmed.first else { return nil }
    guard marker == "`" || marker == "~" else { return nil }
    let run = trimmed.prefix { $0 == marker }
    guard run.count >= 3 else { return nil }
    let remainder = trimmed.dropFirst(run.count).trimmingCharacters(in: .whitespaces)
    guard marker != "`" || !remainder.contains("`") else { return nil }
    return Fence(marker: marker == "`" ? 96 : 126, length: run.count, info: String(remainder))
  }

  private static func shortcodeBlocks(in markdown: String, source: NSString, protected: [NSRange])
    -> [MarkdownLiveBlock]
  {
    MarkdownSSGComponentLibraryService.occurrences(in: markdown).compactMap { occurrence in
      guard occurrence.sourceRange.length <= maximumBlockLength,
        occupiesWholeLines(occurrence.sourceRange, source: source),
        !intersects(occurrence.sourceRange, protected),
        isSupportedShortcode(
          occurrence.kind, value: occurrence.source, range: occurrence.sourceRange, source: source)
      else { return nil }
      return MarkdownLiveBlock(
        range: occurrence.sourceRange, kind: .shortcode, source: occurrence.source)
    }
  }

  private static func tableBlocks(_ source: NSString, lines: [Line], protected: [NSRange])
    -> [MarkdownLiveBlock]
  {
    var result: [MarkdownLiveBlock] = []
    var index = 0
    while index + 1 < lines.count {
      guard let header = row(source, line: lines[index]),
        let separator = row(source, line: lines[index + 1]),
        header.count == separator.count, !header.isEmpty, separator.allSatisfy(isSeparatorCell),
        !intersects(lines[index].full, protected),
        !intersects(lines[index + 1].full, protected)
      else {
        index += 1
        continue
      }
      var end = index + 1
      while end + 1 < lines.count {
        let next = end + 1
        guard
          !source.substring(with: lines[next].content).trimmingCharacters(in: .whitespaces).isEmpty,
          row(source, line: lines[next]) != nil,
          !intersects(lines[next].full, protected)
        else { break }
        end = next
      }
      let range = NSRange(
        location: lines[index].full.location,
        length: NSMaxRange(lines[end].full) - lines[index].full.location
      )
      if range.length <= maximumBlockLength {
        result.append(
          MarkdownLiveBlock(range: range, kind: .table, source: source.substring(with: range)))
        if result.count == maximumBlockCount { return result }
      }
      index = end + 1
    }
    return result
  }

  private static func row(_ source: NSString, line: Line) -> [String]? {
    let text = source.substring(with: line.content)
    let leading = text.prefix { $0 == " " || $0 == "\t" }
    guard leading.count <= 3, text.contains("|") else { return nil }
    var cells: [String] = []
    var current = ""
    var activeTickRun = 0
    let characters = Array(text)
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if character == "\\" {
        current.append(character)
        if index + 1 < characters.count {
          index += 1
          current.append(characters[index])
        }
        index += 1
        continue
      }
      if character == "`" {
        var run = 1
        while index + run < characters.count, characters[index + run] == "`" { run += 1 }
        if activeTickRun == 0 || activeTickRun == run {
          activeTickRun = activeTickRun == 0 ? run : 0
        }
        current.append(String(repeating: "`", count: run))
        index += run
        continue
      }
      if character == "|", activeTickRun == 0 {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      } else {
        current.append(character)
      }
      index += 1
    }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    if cells.first?.isEmpty == true { cells.removeFirst() }
    if cells.last?.isEmpty == true { cells.removeLast() }
    return cells.isEmpty ? nil : cells
  }

  private static func isSeparatorCell(_ cell: String) -> Bool {
    var value = cell.trimmingCharacters(in: .whitespaces)
    if value.first == ":" { value.removeFirst() }
    if value.last == ":" { value.removeLast() }
    return value.count >= 3 && value.allSatisfy { $0 == "-" }
  }

  private static func mathBlocks(in markdown: String, source: NSString, protected: [NSRange])
    -> [MarkdownLiveBlock]
  {
    MarkdownInlineAttachmentPlanService.plan(in: markdown).items.compactMap { item in
      guard case .formula(let formula, let mode) = item.kind, mode == .display,
        item.range.length <= maximumBlockLength, !intersects(item.range, protected)
      else { return nil }
      return MarkdownLiveBlock(range: item.range, kind: .math, source: formula)
    }
  }

  private static func commentRanges(_ source: NSString, lines: [Line]) -> [NSRange] {
    var result: [NSRange] = []
    var start: Int?
    for line in lines {
      let text = source.substring(with: line.content)
      if start == nil {
        let location = (text as NSString).range(of: "<!--").location
        if location != NSNotFound { start = line.full.location + location }
      }
      if let commentStart = start, text.contains("-->") {
        result.append(NSRange(location: commentStart, length: NSMaxRange(line.full) - commentStart))
        start = nil
      }
    }
    if let commentStart = start {
      result.append(NSRange(location: commentStart, length: source.length - commentStart))
    }
    return result
  }

  private static func htmlRanges(_ source: NSString, lines: [Line]) -> [NSRange] {
    let blockTags = [
      "address", "article", "blockquote", "div", "details", "fieldset", "figure", "footer", "form",
      "header", "main", "nav", "ol", "pre", "section", "table", "tbody", "td", "tfoot", "th",
      "thead", "tr", "ul",
    ]
    var result: [NSRange] = []
    var open: (tag: String, start: Int)?
    for line in lines {
      let text = source.substring(with: line.content).trimmingCharacters(in: .whitespaces)
      let lower = text.lowercased()
      if let active = open {
        if lower.contains("</\(active.tag)>") {
          result.append(
            NSRange(location: active.start, length: NSMaxRange(line.full) - active.start))
          open = nil
        }
        continue
      }
      guard text.hasPrefix("<"),
        let tag = blockTags.first(where: { hasOpeningTagPrefix(lower, tag: $0) })
      else { continue }
      if lower.contains("</\(tag)>") || lower.hasSuffix("/>") {
        result.append(line.full)
      } else {
        open = (tag, line.full.location)
      }
    }
    if let active = open {
      result.append(NSRange(location: active.start, length: source.length - active.start))
    }
    return result
  }

  private static func hasOpeningTagPrefix(_ lowerLine: String, tag: String) -> Bool {
    let prefix = "<\(tag)"
    guard lowerLine.hasPrefix(prefix) else { return false }
    let afterIndex = lowerLine.index(lowerLine.startIndex, offsetBy: prefix.count)
    guard afterIndex < lowerLine.endIndex else { return true }
    let next = lowerLine[afterIndex]
    return next == ">" || next == "/" || next == " " || next == "\t"
  }

  private static func isSupportedShortcode(
    _ kind: MarkdownSSGComponentKind, value: String, range: NSRange, source: NSString
  ) -> Bool {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    switch kind {
    case .youtube, .bilibili, .githubCard, .figure:
      return true
    case .callout, .lead:
      // The SSG occurrence parser only emits these paired kinds after a
      // matching close token has been found.
      return true
    case .custom:
      break
    }
    if trimmed.contains("</") || trimmed.contains("/>") || trimmed.contains("{{< /")
      || trimmed.contains("{{% /") || trimmed.contains("{% </")
    {
      return true
    }
    let line = source.lineRange(for: range)
    let remainder = source.substring(from: NSMaxRange(line)).trimmingCharacters(
      in: .whitespacesAndNewlines)
    return remainder.isEmpty
  }

  private static func occupiesWholeLines(_ range: NSRange, source: NSString) -> Bool {
    let line = source.lineRange(for: range)
    let prefix = source.substring(
      with: NSRange(location: line.location, length: range.location - line.location))
    let suffix = source.substring(
      with: NSRange(location: NSMaxRange(range), length: NSMaxRange(line) - NSMaxRange(range)))
    return prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private static func intersects(_ range: NSRange, _ ranges: [NSRange]) -> Bool {
    containingRange(range, in: ranges) != nil
  }

  private static func containingRange(_ range: NSRange, in ranges: [NSRange]) -> NSRange? {
    guard !ranges.isEmpty else { return nil }
    var lower = 0
    var upper = ranges.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if NSMaxRange(ranges[middle]) <= range.location {
        lower = middle + 1
      } else {
        upper = middle
      }
    }
    guard lower < ranges.count,
      NSIntersectionRange(range, ranges[lower]).length > 0
    else { return nil }
    return ranges[lower]
  }

  private static func normalizeRanges(_ ranges: [NSRange]) -> [NSRange] {
    let ordered = ranges.filter { $0.location != NSNotFound && $0.length > 0 }.sorted {
      $0.location < $1.location
    }
    var merged: [NSRange] = []
    for range in ordered {
      guard let last = merged.last else {
        merged.append(range)
        continue
      }
      if range.location <= NSMaxRange(last) {
        merged[merged.count - 1] = NSRange(
          location: last.location,
          length: max(NSMaxRange(last), NSMaxRange(range)) - last.location
        )
      } else {
        merged.append(range)
      }
    }
    return merged
  }
}
