import Foundation

public struct MarkdownFoldableSection: Equatable, Sendable {
  public let headingLocation: Int
  public let headingRange: NSRange
  public let headingLineFullRange: NSRange
  public let collapsibleBodyRange: NSRange
  public let level: Int
  public let title: String
  public let foldedLineCount: Int

  public init(
    headingLocation: Int,
    headingRange: NSRange,
    headingLineFullRange: NSRange,
    collapsibleBodyRange: NSRange,
    level: Int,
    title: String,
    foldedLineCount: Int
  ) {
    self.headingLocation = headingLocation
    self.headingRange = headingRange
    self.headingLineFullRange = headingLineFullRange
    self.collapsibleBodyRange = collapsibleBodyRange
    self.level = level
    self.title = title
    self.foldedLineCount = foldedLineCount
  }
}

public enum MarkdownBodySectionFoldingService {
  private struct RawHeading {
    let lineStart: Int
    let contentsEnd: Int
    let lineEnd: Int
    let level: Int
    let title: String
    let lineNumber: Int
  }

  /// Identifies ATX heading sections (`H1...H6`) outside fenced code blocks
  /// whose body span (`NSMaxRange(headingLineFullRange)..<sectionEnd`) aligns
  /// cleanly on paragraph boundaries and contains at least one body character.
  public static func foldableSections(in markdown: String) -> [MarkdownFoldableSection] {
    let source = markdown as NSString
    let totalLength = source.length
    guard totalLength > 0 else { return [] }

    let codeBlockRanges = MarkdownCodeRangeScanner.scan(markdown).blockRanges
    var rawHeadings: [RawHeading] = []
    var lineStarts: [Int] = []
    var cursor = 0
    var lineIndex = 0
    var codeIndex = 0

    while cursor < totalLength {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      source.getLineStart(
        &lineStart,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: cursor, length: 0)
      )
      lineStarts.append(lineStart)
      lineIndex += 1

      while codeIndex < codeBlockRanges.count,
        NSMaxRange(codeBlockRanges[codeIndex]) <= lineStart
      {
        codeIndex += 1
      }
      let lineRange = NSRange(location: lineStart, length: contentsEnd - lineStart)
      let isInsideFence =
        codeIndex < codeBlockRanges.count
        && NSIntersectionRange(lineRange, codeBlockRanges[codeIndex]).length > 0

      if !isInsideFence,
        let parsed = parseATXHeading(in: source, lineStart: lineStart, contentsEnd: contentsEnd)
      {
        rawHeadings.append(
          RawHeading(
            lineStart: lineStart,
            contentsEnd: contentsEnd,
            lineEnd: lineEnd,
            level: parsed.level,
            title: parsed.title,
            lineNumber: lineIndex
          )
        )
      }
      cursor = max(lineEnd, cursor + 1)
    }

    guard !rawHeadings.isEmpty else { return [] }
    var sections: [MarkdownFoldableSection] = []
    sections.reserveCapacity(rawHeadings.count)

    for index in rawHeadings.indices {
      let current = rawHeadings[index]
      let nextPeerIndex = ((index + 1)..<rawHeadings.count).first {
        rawHeadings[$0].level <= current.level
      }
      let sectionEnd = nextPeerIndex.map { rawHeadings[$0].lineStart } ?? totalLength
      guard sectionEnd > current.lineEnd else { continue }

      let endLineNumber = nextPeerIndex.map { rawHeadings[$0].lineNumber - 1 } ?? lineStarts.count
      let foldedLineCount = max(1, endLineNumber - current.lineNumber)

      sections.append(
        MarkdownFoldableSection(
          headingLocation: current.lineStart,
          headingRange: NSRange(
            location: current.lineStart,
            length: current.contentsEnd - current.lineStart
          ),
          headingLineFullRange: NSRange(
            location: current.lineStart,
            length: current.lineEnd - current.lineStart
          ),
          collapsibleBodyRange: NSRange(
            location: current.lineEnd,
            length: sectionEnd - current.lineEnd
          ),
          level: current.level,
          title: current.title,
          foldedLineCount: foldedLineCount
        )
      )
    }
    return sections
  }

  /// Resolves active, non-overlapping folded sections sorted by UTF-16 offset.
  /// Nested folded headings inside an already-folded parent section are omitted
  /// so layout attribute writes stay strictly disjoint.
  public static func resolvedFoldedSections(
    in markdown: String,
    foldedHeadingLocations: Set<Int>
  ) -> [MarkdownFoldableSection] {
    guard !foldedHeadingLocations.isEmpty else { return [] }
    let candidates = foldableSections(in: markdown).filter {
      foldedHeadingLocations.contains($0.headingLocation)
    }
    var resolved: [MarkdownFoldableSection] = []
    resolved.reserveCapacity(candidates.count)
    for section in candidates {
      if let outer = resolved.last,
        section.headingLocation >= outer.collapsibleBodyRange.location,
        NSMaxRange(section.collapsibleBodyRange) <= NSMaxRange(outer.collapsibleBodyRange)
      {
        continue
      }
      resolved.append(section)
    }
    return resolved
  }

  /// Finds the innermost foldable section containing `utf16Location`.
  public static func activeSection(
    in markdown: String,
    at utf16Location: Int
  ) -> MarkdownFoldableSection? {
    let totalLength = (markdown as NSString).length
    let clamped = min(max(0, utf16Location), totalLength)
    let sections = foldableSections(in: markdown)
    return sections.last { section in
      let sectionEnd = NSMaxRange(section.collapsibleBodyRange)
      if sectionEnd == totalLength {
        return clamped >= section.headingLocation && clamped <= sectionEnd
      }
      return clamped >= section.headingLocation && clamped < sectionEnd
    }
  }

  /// Preserves folded sections across edits when a heading's `(level, title, ancestorPath)`
  /// uniquely identifies it in both the old and new Markdown bodies.
  public static func remappedFoldedHeadingLocations(
    previousMarkdown: String,
    updatedMarkdown: String,
    foldedHeadingLocations: Set<Int>
  ) -> Set<Int> {
    guard !foldedHeadingLocations.isEmpty else { return [] }
    if previousMarkdown == updatedMarkdown { return foldedHeadingLocations }
    let oldSections = foldableSections(in: previousMarkdown)
    let newSections = foldableSections(in: updatedMarkdown)
    guard !oldSections.isEmpty, !newSections.isEmpty else { return [] }

    let oldKeys = matchKeys(for: oldSections)
    let newKeys = matchKeys(for: newSections)
    var oldKeyCounts: [SectionMatchKey: Int] = [:]
    for key in oldKeys { oldKeyCounts[key, default: 0] += 1 }
    var newKeyMatches: [SectionMatchKey: [Int]] = [:]
    for (index, key) in newKeys.enumerated() {
      newKeyMatches[key, default: []].append(newSections[index].headingLocation)
    }

    var remapped = Set<Int>()
    for (index, oldSection) in oldSections.enumerated()
    where foldedHeadingLocations.contains(oldSection.headingLocation) {
      let key = oldKeys[index]
      if oldKeyCounts[key] == 1, let locations = newKeyMatches[key], locations.count == 1 {
        remapped.insert(locations[0])
      }
    }
    return remapped
  }

  private struct SectionMatchKey: Hashable {
    let level: Int
    let title: String
    let ancestorTitles: [String]
  }

  private static func matchKeys(for sections: [MarkdownFoldableSection]) -> [SectionMatchKey] {
    var stack: [(level: Int, title: String)] = []
    var keys: [SectionMatchKey] = []
    keys.reserveCapacity(sections.count)
    for section in sections {
      while let last = stack.last, last.level >= section.level {
        stack.removeLast()
      }
      keys.append(
        SectionMatchKey(
          level: section.level,
          title: section.title,
          ancestorTitles: stack.map(\.title)
        )
      )
      stack.append((section.level, section.title))
    }
    return keys
  }

  private static func parseATXHeading(
    in source: NSString,
    lineStart: Int,
    contentsEnd: Int
  ) -> (level: Int, title: String)? {
    var hashCount = 0
    while lineStart + hashCount < contentsEnd,
      hashCount <= 6,
      source.character(at: lineStart + hashCount) == 0x23
    {
      hashCount += 1
    }
    guard (1...6).contains(hashCount), lineStart + hashCount < contentsEnd else { return nil }
    let separator = source.character(at: lineStart + hashCount)
    guard separator == 0x20 || separator == 0x09 else { return nil }
    let rawTitle = source.substring(
      with: NSRange(
        location: lineStart + hashCount,
        length: contentsEnd - (lineStart + hashCount)
      )
    )
    let trimmed = rawTitle.trimmingCharacters(in: .whitespaces)
      .replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespaces)
    return (hashCount, trimmed)
  }
}
