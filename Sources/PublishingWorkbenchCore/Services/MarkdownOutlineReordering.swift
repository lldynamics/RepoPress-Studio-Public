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
  private typealias SubtreeHeadingLine = MarkdownBodySectionFoldingService.HeadingLine

  /// Items come from the same source, in document order. Every raw heading
  /// belongs to at most three visible sections (H1...H3), including ancestors.
  func actions(
    for items: [MarkdownOutlineItem], in markdown: String, codeBlockRanges: [NSRange]
  ) -> [Int: MarkdownOutlineActions] {
    guard !items.isEmpty else { return [:] }
    let source = markdown as NSString
    let lines = MarkdownBodySectionFoldingService.headingLines(
      in: source, range: NSRange(location: 0, length: source.length),
      codeBlockRanges: codeBlockRanges)
    var remaining = lines[...]
    var actions: [Int: MarkdownOutlineActions] = [:]
    actions.reserveCapacity(items.count)
    for item in items {
      while let first = remaining.first, first.lineStart < item.sectionLocation {
        remaining.removeFirst()
      }
      let end = NSMaxRange(item.sectionRange)
      let subtree = remaining.prefix { $0.lineStart < end }
      let editable = source.character(at: item.headingLocation) == 0x23 && !subtree.isEmpty
      actions[item.headingLocation] = MarkdownOutlineActions(
        canPromoteSubtree: editable && canAdjust(subtree, direction: .promote),
        canDemoteSubtree: editable && canAdjust(subtree, direction: .demote),
        canFoldBody: subtree.first?.lineStart == item.headingLocation
          && subtree.first?.canFoldBody == true
      )
    }
    return actions
  }

  public func canAdjustSubtreeLevel(
    _ item: MarkdownOutlineItem,
    direction: MarkdownOutlineHeadingLevelDirection,
    in markdown: String
  ) -> Bool {
    guard let headings = subtreeHeadingLines(for: item, in: markdown) else { return false }
    return canAdjust(headings, direction: direction)
  }

  private func canAdjust(
    _ headings: some Collection<SubtreeHeadingLine>,
    direction: MarkdownOutlineHeadingLevelDirection
  ) -> Bool {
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
    guard canAdjust(headings, direction: direction) else { return nil }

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

    let headings = MarkdownBodySectionFoldingService.headingLines(
      in: source, range: item.sectionRange)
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
    let section = source.substring(with: moving)
    let span: NSRange
    let replacement: String
    let selectedLocation: Int
    if insertion < moving.location {
      span = NSRange(location: insertion, length: NSMaxRange(moving) - insertion)
      let between = source.substring(
        with: NSRange(location: insertion, length: moving.location - insertion))
      let separator = sectionSeparator(after: section, in: markdown)
      replacement = section + separator + between
      selectedLocation = insertion
    } else {
      span = NSRange(location: moving.location, length: insertion - moving.location)
      let between = source.substring(
        with: NSRange(location: NSMaxRange(moving), length: insertion - NSMaxRange(moving)))
      let separator = sectionSeparator(after: between, in: markdown)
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
