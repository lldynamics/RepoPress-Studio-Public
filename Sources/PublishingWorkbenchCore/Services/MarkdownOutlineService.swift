import Foundation
import PublishingMarkdownCore

public struct MarkdownOutlineItem: Identifiable, Hashable, Sendable {
  public var id: String { "\(headingLocation)-\(headingLength)" }
  public var level: Int
  public var title: String
  public var headingLocation: Int
  public var headingLength: Int
  public var sectionLocation: Int
  public var sectionLength: Int
  public var publicRiskSummary: PublicRiskSummary

  public init(
    level: Int,
    title: String,
    headingLocation: Int,
    headingLength: Int,
    sectionLocation: Int,
    sectionLength: Int,
    publicRiskSummary: PublicRiskSummary
  ) {
    self.level = level
    self.title = title
    self.headingLocation = headingLocation
    self.headingLength = headingLength
    self.sectionLocation = sectionLocation
    self.sectionLength = sectionLength
    self.publicRiskSummary = publicRiskSummary
  }

  public var headingRange: NSRange {
    NSRange(location: headingLocation, length: headingLength)
  }

  public var sectionRange: NSRange {
    NSRange(location: sectionLocation, length: sectionLength)
  }
}

public enum MarkdownOutlineMoveDirection: Equatable, Sendable {
  case up
  case down
}

public struct MarkdownOutlineService {
  private let publicRiskScanner: PublicRiskScanner

  private static let markdownHeading = try? NSRegularExpression(
    pattern: #"(?m)^(#{1,3})[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*$"#)
  private static let htmlHeading = try? NSRegularExpression(
    pattern: #"(?i)<(h[1-3])\b[^>]*>(.*?)</\1>"#)

  public init(publicRiskScanner: PublicRiskScanner = PublicRiskScanner()) {
    self.publicRiskScanner = publicRiskScanner
  }

  public func outline(in markdown: String, scansPublicRisk: Bool = true) -> [MarkdownOutlineItem] {
    var items = outline(
      in: markdown,
      codeBlockRanges: MarkdownCodeRangeScanner.blockRanges(in: markdown as NSString))
    if scansPublicRisk {
      _ = scanSectionRisks(in: markdown, items: &items)
    }
    return items
  }

  /// Section drafts only contain a title and the full section text. Reuse
  /// clear results only when both inputs match literally, including nested
  /// sections. Previously flagged sections always get fresh localized issues.
  func scanSectionRisks(
    in markdown: String,
    items: inout [MarkdownOutlineItem],
    previous: (markdown: String, items: [MarkdownOutlineItem])? = nil,
    isCancelled: () -> Bool = { false }
  ) -> Int {
    let source = markdown as NSString
    // The HTML fallback has never requested section-level risk scans.
    guard let first = items.first, source.character(at: first.headingLocation) == 0x23 else {
      return 0
    }
    let previousSource = previous.map { $0.markdown as NSString }
    var scans = 0
    for index in items.indices {
      if isCancelled() { break }
      let item = items[index]
      let body = source.substring(with: item.sectionRange)
      if let previous, let previousSource, previous.items.indices.contains(index) {
        let old = previous.items[index]
        if old.publicRiskSummary.isClear, old.sectionLength == item.sectionLength,
          DraftMarkdownSnapshot.sameSource(old.title, item.title),
          previousSource.compare(body, options: .literal, range: old.sectionRange) == .orderedSame
        {
          continue
        }
      }
      let draft = ArticleDraft(siteProfileID: UUID(), title: item.title, bodyMarkdown: body)
      items[index].publicRiskSummary = PublicRiskSummary(
        issues: publicRiskScanner.scan(draft: draft))
      scans += 1
    }
    return scans
  }

  func outline(in markdown: String, codeBlockRanges: [NSRange]) -> [MarkdownOutlineItem] {
    let source = markdown as NSString
    guard source.length > 0 else { return [] }

    func headings(matching expression: NSRegularExpression?) -> [NSTextCheckingResult] {
      let range = NSRange(location: 0, length: source.length)
      var blocks = codeBlockRanges[...]
      return expression?.matches(in: markdown, range: range).filter { match in
        while let first = blocks.first, NSMaxRange(first) <= match.range.location {
          blocks.removeFirst()
        }
        return blocks.first.map { $0.location >= NSMaxRange(match.range) } ?? true
      } ?? []
    }
    let mdMatches = headings(matching: Self.markdownHeading)

    if !mdMatches.isEmpty {
      let headingLevels = mdMatches.map { match in
        source.substring(with: match.range(at: 1)).count
      }

      return mdMatches.enumerated().map { index, match in
        let headingRange = match.range
        let level = headingLevels[index]
        let rawTitle = source.substring(with: match.range(at: 2)).trimmedForPublishing
        let nextLocation =
          ((index + 1)..<mdMatches.count)
          .first(where: { headingLevels[$0] <= level })
          .map { mdMatches[$0].range.location }
          ?? source.length
        let sectionRange = NSRange(
          location: headingRange.location,
          length: max(0, nextLocation - headingRange.location)
        )
        return MarkdownOutlineItem(
          level: level,
          title: rawTitle.isEmpty ? CoreL10n.text("untitled") : rawTitle,
          headingLocation: headingRange.location,
          headingLength: headingRange.length,
          sectionLocation: sectionRange.location,
          sectionLength: sectionRange.length,
          publicRiskSummary: PublicRiskSummary(issues: [])
        )
      }
    }

    // Fallback: Parse HTML <h1-h3> tags for RSS / HTML articles
    let htmlMatches = headings(matching: Self.htmlHeading)
    guard !htmlMatches.isEmpty else { return [] }

    return htmlMatches.map { match in
      let tagStr = source.substring(with: match.range(at: 1)).lowercased()
      let level = Int(tagStr.dropFirst()) ?? 2
      let rawTitleWithTags = source.substring(with: match.range(at: 2))
      let cleanTitle = rawTitleWithTags.replacingOccurrences(
        of: "<[^>]+>", with: "", options: .regularExpression
      ).trimmedForPublishing

      return MarkdownOutlineItem(
        level: level,
        title: cleanTitle.isEmpty ? "章节" : cleanTitle,
        headingLocation: match.range.location,
        headingLength: match.range.length,
        sectionLocation: match.range.location,
        sectionLength: match.range.length,
        publicRiskSummary: PublicRiskSummary(issues: [])
      )
    }
  }

  public func canMoveSection(
    _ item: MarkdownOutlineItem,
    direction: MarkdownOutlineMoveDirection,
    in markdown: String
  ) -> Bool {
    let items = outline(in: markdown, scansPublicRisk: false)
    guard let itemIndex = resolvedItemIndex(for: item, in: items) else { return false }
    return Self.moveTargetIndex(for: itemIndex, direction: direction, in: items) != nil
  }

  public func moveSectionEdit(
    in markdown: String,
    item: MarkdownOutlineItem,
    direction: MarkdownOutlineMoveDirection
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    let items = outline(in: markdown, scansPublicRisk: false)
    guard let itemIndex = resolvedItemIndex(for: item, in: items),
      let targetIndex = Self.moveTargetIndex(for: itemIndex, direction: direction, in: items)
    else {
      return nil
    }

    let current = items[itemIndex]
    let target = items[targetIndex]
    guard valid(current.sectionRange, in: source),
      valid(target.sectionRange, in: source)
    else {
      return nil
    }

    let earlier = direction == .up ? target : current
    let later = direction == .up ? current : target

    let earlierMarkdown = source.substring(with: earlier.sectionRange)
    let laterMarkdown = source.substring(with: later.sectionRange)
    let separator = sectionSeparator(after: laterMarkdown, in: markdown)
    let replacement = laterMarkdown + separator + earlierMarkdown
    let replacedRange = NSRange(
      location: earlier.sectionRange.location,
      length: NSMaxRange(later.sectionRange) - earlier.sectionRange.location
    )
    let movedHeadingLocation =
      direction == .up
      ? replacedRange.location
      : replacedRange.location
        + (laterMarkdown as NSString).length
        + (separator as NSString).length

    return MarkdownSmartEdit(
      replacedRange: replacedRange,
      replacement: replacement,
      selectedRange: NSRange(location: movedHeadingLocation, length: 0)
    )
  }

  public func duplicateSectionEdit(
    in markdown: String,
    item: MarkdownOutlineItem
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    let items = outline(in: markdown, scansPublicRisk: false)
    guard let itemIndex = resolvedItemIndex(for: item, in: items) else { return nil }
    let current = items[itemIndex]
    guard valid(current.sectionRange, in: source) else { return nil }

    let sectionMarkdown = source.substring(with: current.sectionRange)
    guard !sectionMarkdown.isEmpty else { return nil }
    let insertionLocation = NSMaxRange(current.sectionRange)
    let separator =
      insertionLocation == source.length
      ? sectionSeparator(after: sectionMarkdown, in: markdown)
      : ""

    return MarkdownSmartEdit(
      replacedRange: NSRange(location: insertionLocation, length: 0),
      replacement: separator + sectionMarkdown,
      selectedRange: NSRange(
        location: insertionLocation + (separator as NSString).length,
        length: 0
      )
    )
  }

  public func deleteSectionEdit(
    in markdown: String,
    item: MarkdownOutlineItem
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    let items = outline(in: markdown, scansPublicRisk: false)
    guard let itemIndex = resolvedItemIndex(for: item, in: items) else { return nil }
    let current = items[itemIndex]
    guard valid(current.sectionRange, in: source) else { return nil }

    return MarkdownSmartEdit(
      replacedRange: current.sectionRange,
      replacement: "",
      selectedRange: NSRange(
        location: min(current.sectionRange.location, source.length - current.sectionRange.length),
        length: 0
      )
    )
  }

  public func anchorLink(
    for item: MarkdownOutlineItem,
    in markdown: String
  ) -> String? {
    let items = outline(in: markdown, scansPublicRisk: false)
    guard let itemIndex = resolvedItemIndex(for: item, in: items) else { return nil }
    var nextSuffix: [String: Int] = [:]
    for index in 0...itemIndex {
      let baseAnchor = anchorSlug(for: items[index].title)
      var resolvedAnchor = baseAnchor
      var suffix = nextSuffix[baseAnchor] ?? 0
      while nextSuffix[resolvedAnchor] != nil {
        suffix += 1
        resolvedAnchor = "\(baseAnchor)-\(suffix)"
      }
      nextSuffix[baseAnchor] = suffix
      nextSuffix[resolvedAnchor] = 0
      if index == itemIndex {
        return "#\(resolvedAnchor)"
      }
    }
    return nil
  }

  private func resolvedItemIndex(
    for item: MarkdownOutlineItem,
    in items: [MarkdownOutlineItem]
  ) -> Int? {
    items.firstIndex {
      $0.headingLocation == item.headingLocation
        && $0.headingLength == item.headingLength
        && $0.level == item.level
        && $0.title == item.title
    }
  }

  /// The nearest heading at this level must be in the same parent and its section adjacent.
  public static func moveTargetIndex(
    for itemIndex: Int,
    direction: MarkdownOutlineMoveDirection,
    in items: [MarkdownOutlineItem]
  ) -> Int? {
    guard items.indices.contains(itemIndex) else { return nil }
    let step = direction == .up ? -1 : 1
    let current = items[itemIndex]
    var index = itemIndex + step
    while items.indices.contains(index) {
      let candidate = items[index]
      if candidate.level <= current.level {
        guard candidate.level == current.level else { return nil }
        let earlier = direction == .up ? candidate : current
        let later = direction == .up ? current : candidate
        return NSMaxRange(earlier.sectionRange) == later.sectionLocation ? index : nil
      }
      index += step
    }
    return nil
  }

  func sectionSeparator(after section: String, in markdown: String) -> String {
    if let last = section.utf8.last, last == 10 || last == 13 { return "" }
    if markdown.contains("\r\n") { return "\r\n\r\n" }
    return markdown.contains("\r") && !markdown.contains("\n") ? "\r\r" : "\n\n"
  }

  private func valid(_ range: NSRange, in source: NSString) -> Bool {
    range.location >= 0
      && range.length >= 0
      && NSMaxRange(range) <= source.length
  }

  private func anchorSlug(for title: String) -> String {
    let plainTitle =
      title
      .replacingOccurrences(
        of: #"!?\[([^\]]+)\]\([^)]+\)"#,
        with: "$1",
        options: .regularExpression
      )
      .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: "`", with: "")
    let anchor =
      plainTitle
      .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .current)
      .lowercased()
      .replacingOccurrences(
        of: #"[^\p{L}\p{N}\p{M}\s_-]"#,
        with: "",
        options: .regularExpression
      )
      .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
      .replacingOccurrences(of: #"-{2,}"#, with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return anchor.isEmpty ? "section" : anchor
  }
}
