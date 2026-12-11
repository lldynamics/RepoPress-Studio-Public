import AppKit
import PublishingMarkdownCore

@MainActor
enum MarkdownTextViewSemanticAttributeApplier {
  struct FontRun {
    let range: NSRange
    let font: NSFont
  }

  @discardableResult
  static func apply(
    _ snapshot: MarkdownSyntaxHighlightSnapshot,
    to textStorage: NSMutableAttributedString,
    defaultAttributes: [NSAttributedString.Key: Any],
    styleAttributes: [MarkdownSyntaxHighlightStyle: [NSAttributedString.Key: Any]]
  ) -> Int {
    apply(
      snapshot,
      to: textStorage,
      within: snapshot.range,
      defaultAttributes: defaultAttributes,
      styleAttributes: styleAttributes
    )
  }

  @discardableResult
  static func apply(
    _ snapshot: MarkdownSyntaxHighlightSnapshot,
    to textStorage: NSMutableAttributedString,
    within applicationRange: NSRange,
    defaultAttributes: [NSAttributedString.Key: Any],
    styleAttributes: [MarkdownSyntaxHighlightStyle: [NSAttributedString.Key: Any]]
  ) -> Int {
    let appliedRunCount = MarkdownSyntaxHighlightAttributeApplier.apply(
      snapshot,
      to: textStorage,
      within: applicationRange,
      defaultAttributes: defaultAttributes,
      styleAttributes: styleAttributes
    )

    for run in composedFontRuns(
      snapshot,
      within: applicationRange,
      defaultAttributes: defaultAttributes,
      styleAttributes: styleAttributes
    ) where NSMaxRange(run.range) <= textStorage.length {
      textStorage.addAttribute(.font, value: run.font, range: run.range)
    }
    return appliedRunCount
  }

  /// TextKit 2 rendering attributes are paint-only, so fonts and paragraph
  /// metrics must live in the text storage to reach layout. Brings the
  /// storage's layout attributes inside `applicationRange` in line with the
  /// palette, writing only where they differ so an unchanged repaint does not
  /// invalidate layout. Ranges in `excludedRanges` (collapsed syntax markers)
  /// keep their own layout font.
  @discardableResult
  static func synchronizeLayoutAttributes(
    _ snapshot: MarkdownSyntaxHighlightSnapshot,
    in textStorage: NSMutableAttributedString,
    within applicationRange: NSRange,
    excluding excludedRanges: [NSRange],
    defaultAttributes: [NSAttributedString.Key: Any],
    styleAttributes: [MarkdownSyntaxHighlightStyle: [NSAttributedString.Key: Any]]
  ) -> Int {
    let clampedRange = NSIntersectionRange(
      applicationRange,
      NSRange(location: 0, length: textStorage.length)
    )
    guard clampedRange.length > 0 else { return 0 }
    var writeCount = 0
    let sortedExclusions = excludedRanges.sorted { $0.location < $1.location }

    func write(_ key: NSAttributedString.Key, _ value: NSObject, in range: NSRange) {
      for segment in subtracting(sortedExclusions, from: range) {
        textStorage.enumerateAttribute(key, in: segment) { current, runRange, _ in
          guard (current as? NSObject)?.isEqual(value) != true else { return }
          textStorage.addAttribute(key, value: value, range: runRange)
          writeCount += 1
        }
      }
    }

    for run in composedFontRuns(
      snapshot,
      within: clampedRange,
      defaultAttributes: defaultAttributes,
      styleAttributes: styleAttributes
    ) {
      write(.font, run.font, in: run.range)
    }

    if let defaultParagraphStyle = defaultAttributes[.paragraphStyle] as? NSParagraphStyle {
      let source = textStorage.string as NSString
      var headingParagraphs: [(range: NSRange, style: NSParagraphStyle)] = []
      for run in snapshot.runs {
        guard let style = styleAttributes[run.style]?[.paragraphStyle] as? NSParagraphStyle,
          NSIntersectionRange(run.range, clampedRange).length > 0,
          NSMaxRange(run.range) <= source.length
        else { continue }
        headingParagraphs.append((source.paragraphRange(for: run.range), style))
      }
      // Other storage paragraph styles (e.g. inline attachment card height
      // reservations) are owned elsewhere; only undo metrics this palette
      // authored for a line that is no longer a heading.
      let paletteParagraphStyles = styleAttributes.values.compactMap {
        $0[.paragraphStyle] as? NSParagraphStyle
      }
      var cursor = clampedRange.location
      for paragraph in headingParagraphs.sorted(by: { $0.range.location < $1.range.location }) {
        let range = NSIntersectionRange(paragraph.range, clampedRange)
        guard range.length > 0, range.location >= cursor else { continue }
        writeCount += resetStalePaletteParagraphStyles(
          in: textStorage,
          within: NSRange(location: cursor, length: range.location - cursor),
          matching: paletteParagraphStyles,
          defaultStyle: defaultParagraphStyle)
        write(.paragraphStyle, paragraph.style, in: range)
        cursor = NSMaxRange(range)
      }
      writeCount += resetStalePaletteParagraphStyles(
        in: textStorage,
        within: NSRange(location: cursor, length: NSMaxRange(clampedRange) - cursor),
        matching: paletteParagraphStyles,
        defaultStyle: defaultParagraphStyle)
    }
    return writeCount
  }

  private static func resetStalePaletteParagraphStyles(
    in textStorage: NSMutableAttributedString,
    within range: NSRange,
    matching paletteStyles: [NSParagraphStyle],
    defaultStyle: NSParagraphStyle
  ) -> Int {
    var cursor = range.location
    var writeCount = 0
    // Keep AppKit objects on MainActor instead of capturing them in an
    // Objective-C enumeration block inside a local function.
    while cursor < NSMaxRange(range) {
      var effectiveRange = NSRange()
      let current = textStorage.attribute(
        .paragraphStyle, at: cursor, longestEffectiveRange: &effectiveRange, in: range)
      let runRange = NSIntersectionRange(
        effectiveRange, NSRange(location: cursor, length: NSMaxRange(range) - cursor))
      cursor = NSMaxRange(runRange)
      guard let current = current as? NSParagraphStyle,
        paletteStyles.contains(where: { $0.isEqual(current) })
      else { continue }
      textStorage.addAttribute(.paragraphStyle, value: defaultStyle, range: runRange)
      writeCount += 1
    }
    return writeCount
  }

  private static func subtracting(_ sortedExclusions: [NSRange], from range: NSRange) -> [NSRange] {
    guard !sortedExclusions.isEmpty else { return [range] }
    var low = 0
    var high = sortedExclusions.count
    while low < high {
      let mid = (low + high) / 2
      if NSMaxRange(sortedExclusions[mid]) <= range.location {
        low = mid + 1
      } else {
        high = mid
      }
    }
    var segments: [NSRange] = []
    var cursor = range.location
    let limit = NSMaxRange(range)
    for exclusion in sortedExclusions[low...] {
      guard exclusion.location < limit else { break }
      if exclusion.location > cursor {
        segments.append(NSRange(location: cursor, length: exclusion.location - cursor))
      }
      cursor = max(cursor, NSMaxRange(exclusion))
    }
    if cursor < limit {
      segments.append(NSRange(location: cursor, length: limit - cursor))
    }
    return segments
  }

  private struct FontSweepEvent {
    let offset: Int
    let isStart: Bool
    let ordinal: Int
    let isBold: Bool
    let isItalic: Bool
    let styledFont: NSFont?
  }

  private struct FontVariantKey: Hashable {
    let baseID: ObjectIdentifier
    let bold: Bool
    let italic: Bool
  }

  static func composedFontRuns(
    _ snapshot: MarkdownSyntaxHighlightSnapshot,
    within applicationRange: NSRange,
    defaultAttributes: [NSAttributedString.Key: Any],
    styleAttributes: [MarkdownSyntaxHighlightStyle: [NSAttributedString.Key: Any]]
  ) -> [FontRun] {
    guard applicationRange.length > 0,
      let defaultFont = defaultAttributes[.font] as? NSFont
    else { return [] }

    var events: [FontSweepEvent] = []
    var ordinal = 0
    for run in snapshot.runs {
      let styledFont = styleAttributes[run.style]?[.font] as? NSFont
      let isBold = run.style == .bold
      let isItalic = run.style == .italic
      guard styledFont != nil || isBold || isItalic else { continue }
      let intersection = NSIntersectionRange(run.range, applicationRange)
      guard intersection.length > 0 else { continue }
      events.append(
        FontSweepEvent(
          offset: intersection.location, isStart: true, ordinal: ordinal,
          isBold: isBold, isItalic: isItalic, styledFont: styledFont
        )
      )
      events.append(
        FontSweepEvent(
          offset: NSMaxRange(intersection), isStart: false, ordinal: ordinal,
          isBold: isBold, isItalic: isItalic, styledFont: styledFont
        )
      )
      ordinal += 1
    }
    guard !events.isEmpty else {
      return [FontRun(range: applicationRange, font: defaultFont)]
    }
    events.sort { $0.offset < $1.offset }

    var boldCount = 0
    var italicCount = 0
    var activeStyled: [(ordinal: Int, font: NSFont)] = []
    var fontCache: [FontVariantKey: NSFont] = [:]
    func resolvedFont(base: NSFont, bold: Bool, italic: Bool) -> NSFont {
      guard bold || italic else { return base }
      let key = FontVariantKey(baseID: ObjectIdentifier(base), bold: bold, italic: italic)
      if let cached = fontCache[key] { return cached }
      var result = base
      if bold {
        result = NSFontManager.shared.convert(result, toHaveTrait: .boldFontMask)
      }
      if italic {
        result = NSFontManager.shared.convert(result, toHaveTrait: .italicFontMask)
      }
      fontCache[key] = result
      return result
    }

    var fontRuns: [FontRun] = []
    var eventIndex = 0
    var cursor = applicationRange.location
    let endOffset = NSMaxRange(applicationRange)

    func appendSegment(location: Int, length: Int, font: NSFont) {
      guard length > 0 else { return }
      let segment = NSRange(location: location, length: length)
      if let last = fontRuns.last, NSMaxRange(last.range) == location, last.font == font {
        fontRuns[fontRuns.count - 1] = FontRun(range: NSUnionRange(last.range, segment), font: font)
      } else {
        fontRuns.append(FontRun(range: segment, font: font))
      }
    }

    while eventIndex < events.count {
      let nextOffset = events[eventIndex].offset
      if nextOffset > cursor {
        let baseFont = activeStyled.max(by: { $0.ordinal < $1.ordinal })?.font ?? defaultFont
        let currentFont = resolvedFont(
          base: baseFont, bold: boldCount > 0, italic: italicCount > 0)
        appendSegment(location: cursor, length: nextOffset - cursor, font: currentFont)
        cursor = nextOffset
      }
      while eventIndex < events.count, events[eventIndex].offset == cursor {
        let event = events[eventIndex]
        if event.isStart {
          if event.isBold { boldCount += 1 }
          if event.isItalic { italicCount += 1 }
          if let styledFont = event.styledFont {
            activeStyled.append((event.ordinal, styledFont))
          }
        } else {
          if event.isBold { boldCount -= 1 }
          if event.isItalic { italicCount -= 1 }
          if event.styledFont != nil {
            activeStyled.removeAll { $0.ordinal == event.ordinal }
          }
        }
        eventIndex += 1
      }
    }
    if cursor < endOffset {
      appendSegment(location: cursor, length: endOffset - cursor, font: defaultFont)
    }
    return fontRuns
  }
}
