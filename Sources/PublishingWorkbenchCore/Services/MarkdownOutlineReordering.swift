import Foundation
import PublishingMarkdownCore

public enum MarkdownOutlineDropPlacement: Sendable {
  case before
  case after
}

public enum MarkdownOutlineHeadingLevelDirection: Equatable, Sendable {
  case promote
  case demote
}

extension MarkdownOutlineService {
  private struct SubtreeHeadingLine {
    let lineStart: Int
    let level: Int
  }

  public func canAdjustSubtreeLevel(
    _ item: MarkdownOutlineItem,
    direction: MarkdownOutlineHeadingLevelDirection,
    in markdown: String
  ) -> Bool {
    guard let headings = subtreeHeadingLines(for: item, in: markdown) else { return false }
    switch direction {
    case .promote:
      return headings.allSatisfy { $0.level >= 2 }
    case .demote:
      return headings.allSatisfy { $0.level <= 5 }
    }
  }

  /// Promotes or demotes an entire section and all nested ATX subheadings as
  /// one atomic edit while preserving `#` comments inside fenced code blocks.
  public func adjustSubtreeLevelEdit(
    in markdown: String,
    item: MarkdownOutlineItem,
    direction: MarkdownOutlineHeadingLevelDirection
  ) -> MarkdownSmartEdit? {
    guard let headings = subtreeHeadingLines(for: item, in: markdown) else { return nil }
    let canAdjust: Bool
    switch direction {
    case .promote:
      canAdjust = headings.allSatisfy { $0.level >= 2 }
    case .demote:
      canAdjust = headings.allSatisfy { $0.level <= 5 }
    }
    guard canAdjust else { return nil }

    let source = markdown as NSString
    let sectionOffset = item.sectionRange.location
    let mutableSection = NSMutableString(string: source.substring(with: item.sectionRange))
    for heading in headings.reversed() {
      let localOffset = heading.lineStart - sectionOffset
      switch direction {
      case .promote:
        mutableSection.deleteCharacters(in: NSRange(location: localOffset, length: 1))
      case .demote:
        mutableSection.insert("#", at: localOffset)
      }
    }
    return MarkdownSmartEdit(
      replacedRange: item.sectionRange,
      replacement: mutableSection as String,
      selectedRange: NSRange(location: item.sectionRange.location, length: 0)
    )
  }

  private func subtreeHeadingLines(
    for item: MarkdownOutlineItem,
    in markdown: String
  ) -> [SubtreeHeadingLine]? {
    let items = outline(in: markdown, scansPublicRisk: false)
    guard
      items.contains(where: {
        $0.headingRange == item.headingRange && $0.sectionRange == item.sectionRange
          && $0.level == item.level && $0.title == item.title
      })
    else { return nil }

    let source = markdown as NSString
    guard item.sectionRange.location >= 0,
      NSMaxRange(item.sectionRange) <= source.length,
      NSMaxRange(item.headingRange) <= source.length,
      source.substring(with: item.headingRange).hasPrefix("#")
    else { return nil }

    let codeBlockRanges = MarkdownCodeRangeScanner.scan(markdown).blockRanges
    let sectionEnd = NSMaxRange(item.sectionRange)
    var cursor = item.sectionRange.location
    var headings: [SubtreeHeadingLine] = []

    while cursor < sectionEnd {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      source.getLineStart(
        &lineStart,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: cursor, length: 0)
      )
      let lineRange = NSRange(location: lineStart, length: contentsEnd - lineStart)
      let insideFence = codeBlockRanges.contains {
        NSIntersectionRange(lineRange, $0).length > 0
      }
      if !insideFence, lineStart >= item.sectionRange.location {
        var hashCount = 0
        while lineStart + hashCount < contentsEnd,
          hashCount <= 6,
          source.character(at: lineStart + hashCount) == 0x23
        {
          hashCount += 1
        }
        if (1...6).contains(hashCount), lineStart + hashCount < contentsEnd {
          let separator = source.character(at: lineStart + hashCount)
          if separator == 0x20 || separator == 0x09 {
            headings.append(SubtreeHeadingLine(lineStart: lineStart, level: hashCount))
          }
        }
      }
      cursor = max(lineEnd, cursor + 1)
    }

    return headings.isEmpty ? nil : headings
  }
  /// Moves a complete section between siblings. A drop never reparents a
  /// heading, changes its level, or separates its descendant sections.
  public func reorderSectionEdit(
    in markdown: String,
    item: MarkdownOutlineItem,
    target: MarkdownOutlineItem,
    placement: MarkdownOutlineDropPlacement
  ) -> MarkdownSmartEdit? {
    let items = outline(in: markdown, scansPublicRisk: false)
    func index(of candidate: MarkdownOutlineItem) -> Int? {
      items.firstIndex {
        $0.headingRange == candidate.headingRange && $0.sectionRange == candidate.sectionRange
          && $0.level == candidate.level && $0.title == candidate.title
      }
    }
    guard let from = index(of: item), let to = index(of: target), from != to,
      item.level == target.level
    else { return nil }
    func parentIndex(_ index: Int) -> Int? {
      items[..<index].lastIndex(where: { $0.level < items[index].level })
    }
    guard parentIndex(from) == parentIndex(to) else { return nil }
    let source = markdown as NSString
    // HTML fallback headings describe only the heading tag, not a section.
    guard source.substring(with: item.headingRange).hasPrefix("#"),
      source.substring(with: target.headingRange).hasPrefix("#")
    else { return nil }
    let insertion = placement == .before ? target.sectionLocation : NSMaxRange(target.sectionRange)
    let moving = item.sectionRange
    guard insertion < moving.location || insertion > NSMaxRange(moving) else { return nil }
    let newline = markdown.contains("\r\n") ? "\r\n" : "\n"
    let section = source.substring(with: moving)
    let span: NSRange
    let replacement: String
    let selectedLocation: Int
    if insertion < moving.location {
      span = NSRange(location: insertion, length: NSMaxRange(moving) - insertion)
      let between = source.substring(
        with: NSRange(location: insertion, length: moving.location - insertion))
      let separator = section.hasSuffix("\n") || section.hasSuffix("\r") ? "" : newline + newline
      replacement = section + separator + between
      selectedLocation = insertion
    } else {
      span = NSRange(location: moving.location, length: insertion - moving.location)
      let between = source.substring(
        with: NSRange(location: NSMaxRange(moving), length: insertion - NSMaxRange(moving)))
      let separator = between.hasSuffix("\n") || between.hasSuffix("\r") ? "" : newline + newline
      replacement = between + separator + section
      selectedLocation =
        moving.location + (between as NSString).length + (separator as NSString).length
    }
    return MarkdownSmartEdit(
      replacedRange: span, replacement: replacement,
      selectedRange: NSRange(location: selectedLocation, length: 0)
    )
  }
}
