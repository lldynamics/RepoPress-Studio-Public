import AppKit
import PublishingMarkdownCore

struct MarkdownFoldedSectionDrawing: Equatable {
  let headingLocation: Int
  let foldedLineCount: Int
  let pillFrame: NSRect
  let label: String
}

enum MarkdownSyntaxPaintedRangeTransform {
  static func range(
    _ range: NSRange,
    previousLength: Int,
    currentLength: Int,
    replacedRange: NSRange
  ) -> NSRange? {
    guard isValid(range, length: previousLength),
      isValid(replacedRange, length: previousLength)
    else { return nil }
    let insertedLength = currentLength - (previousLength - replacedRange.length)
    guard insertedLength >= 0 else { return nil }
    let delta = insertedLength - replacedRange.length
    let editEnd = NSMaxRange(replacedRange)
    let insertedEnd = replacedRange.location + insertedLength
    let transformedStart: Int
    let transformedEnd: Int

    if NSMaxRange(range) <= replacedRange.location {
      transformedStart = range.location
      transformedEnd = NSMaxRange(range)
    } else if range.location >= editEnd {
      transformedStart = range.location + delta
      transformedEnd = NSMaxRange(range) + delta
    } else {
      transformedStart = min(range.location, replacedRange.location)
      transformedEnd = max(insertedEnd, NSMaxRange(range) + delta)
    }

    let start = min(max(0, transformedStart), currentLength)
    let end = min(max(start, transformedEnd), currentLength)
    guard end > start else { return nil }
    return NSRange(location: start, length: end - start)
  }

  static func retainedMarkerRanges(
    _ ranges: [NSRange],
    previousLength: Int,
    currentLength: Int,
    replacedRange: NSRange
  ) -> [NSRange] {
    ranges.compactMap { range in
      guard !selection(replacedRange, touches: range) else { return nil }
      return self.range(
        range,
        previousLength: previousLength,
        currentLength: currentLength,
        replacedRange: replacedRange
      )
    }
  }

  static func selectionRange(
    _ selection: NSRange,
    previousLength: Int,
    currentLength: Int,
    replacedRange: NSRange
  ) -> NSRange? {
    guard isValid(selection, length: previousLength),
      isValid(replacedRange, length: previousLength)
    else { return nil }
    let insertedLength = currentLength - (previousLength - replacedRange.length)
    guard insertedLength >= 0 else { return nil }
    let delta = insertedLength - replacedRange.length
    let editEnd = NSMaxRange(replacedRange)

    if NSMaxRange(selection) <= replacedRange.location {
      return selection
    }
    if selection.location >= editEnd {
      let shiftedLocation = selection.location + delta
      guard shiftedLocation >= 0,
        shiftedLocation <= currentLength,
        selection.length <= currentLength - shiftedLocation
      else { return nil }
      return NSRange(location: shiftedLocation, length: selection.length)
    }
    return nil
  }

  private static func selection(_ selection: NSRange, touches range: NSRange) -> Bool {
    if selection.length == 0 {
      return selection.location >= range.location && selection.location <= NSMaxRange(range)
    }
    return NSIntersectionRange(selection, range).length > 0
  }

  private static func isValid(_ range: NSRange, length: Int) -> Bool {
    range.location != NSNotFound
      && range.location >= 0
      && range.length >= 0
      && range.location <= length
      && range.length <= length - range.location
  }
}

extension MacMarkdownTextView.Coordinator {
  static let foldedSectionLayoutFont = NSFont.systemFont(ofSize: 0.01)

  static let foldedSectionParagraphStyle: NSParagraphStyle = {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = 0
    style.maximumLineHeight = 0.01
    style.lineSpacing = 0
    style.paragraphSpacing = 0
    style.paragraphSpacingBefore = 0
    return style
  }()

  static let foldedSectionRenderingAttributes: [NSAttributedString.Key: Any] = [
    .foregroundColor: NSColor.clear,
    .backgroundColor: NSColor.clear,
    .underlineColor: NSColor.clear,
    .strikethroughColor: NSColor.clear,
  ]

  func intersectsFoldedSection(_ documentRange: NSRange) -> Bool {
    guard !activeFoldedDocumentRanges.isEmpty, documentRange.length > 0 else { return false }
    return activeFoldedDocumentRanges.contains {
      NSIntersectionRange($0, documentRange).length > 0
    }
  }

  func updateFoldedBodySections(
    _ headingLocations: Set<Int>,
    parsedSections: [MarkdownFoldableSection]? = nil,
    force: Bool = false,
    in textView: NSTextView
  ) {
    guard !textView.hasMarkedText() else { return }
    if !force,
      headingLocations == foldedBodyHeadingLocations,
      activeFoldedSections.isEmpty,
      headingLocations.isEmpty
    {
      return
    }
    let documentLength = (textView.string as NSString).length
    let nextSections = MarkdownBodySectionFoldingService.resolvedFoldedSections(
      from: parsedSections ?? MarkdownBodySectionFoldingService.foldableSections(in: bodyMarkdown),
      foldedHeadingLocations: headingLocations
    )
    let nextDocumentRanges = nextSections.compactMap { section -> NSRange? in
      let docRange = documentRange(from: section.collapsibleBodyRange)
      guard docRange.location >= 0,
        docRange.length > 0,
        NSMaxRange(docRange) <= documentLength
      else { return nil }
      return docRange
    }
    if !force,
      headingLocations == foldedBodyHeadingLocations,
      nextSections == activeFoldedSections,
      nextDocumentRanges == activeFoldedDocumentRanges
    {
      updateFoldedSectionPillDrawings(in: textView)
      return
    }

    let previousDocumentRanges = activeFoldedDocumentRanges
    foldedBodyHeadingLocations = headingLocations
    activeFoldedSections = nextSections
    activeFoldedDocumentRanges = nextDocumentRanges

    if !nextDocumentRanges.isEmpty, previousDocumentRanges != nextDocumentRanges {
      clearInlineAttachmentDrawings(in: textView, preservingGeometry: false)
    }

    if let textStorage = textView.textStorage {
      let defaultParagraphStyle =
        (syntaxHighlightPalette.defaultAttributes[.paragraphStyle] as? NSParagraphStyle)
        ?? NSParagraphStyle.default
      textStorage.beginEditing()
      for previousRange in previousDocumentRanges
      where NSMaxRange(previousRange) <= textStorage.length {
        textStorage.addAttribute(
          .font, value: syntaxHighlightPalette.baseFont, range: previousRange)
        textStorage.addAttribute(
          .paragraphStyle, value: defaultParagraphStyle, range: previousRange)
      }
      for foldedRange in nextDocumentRanges where NSMaxRange(foldedRange) <= textStorage.length {
        textStorage.addAttribute(.font, value: Self.foldedSectionLayoutFont, range: foldedRange)
        textStorage.addAttribute(
          .paragraphStyle, value: Self.foldedSectionParagraphStyle, range: foldedRange)
      }
      textStorage.endEditing()
    }

    for previousRange in previousDocumentRanges where NSMaxRange(previousRange) <= documentLength {
      MarkdownTextKit2RangeAdapter.removeRenderingAttributes(
        Array(Self.foldedSectionRenderingAttributes.keys),
        for: previousRange,
        in: textView
      )
      MarkdownTextKit2RangeAdapter.addRenderingAttributes(
        syntaxHighlightPalette.defaultAttributes,
        for: previousRange,
        in: textView
      )
    }
    for foldedRange in nextDocumentRanges where NSMaxRange(foldedRange) <= documentLength {
      MarkdownTextKit2RangeAdapter.addRenderingAttributes(
        Self.foldedSectionRenderingAttributes,
        for: foldedRange,
        in: textView
      )
    }

    (textView.enclosingScrollView as? MarkdownEditorScrollView)?.invalidateDocumentHeight(
      immediately: true
    )
    textView.enclosingScrollView?.layoutSubtreeIfNeeded()
    updateFoldedSectionPillDrawings(in: textView)
    refreshCachedTypingAttributes(in: textView)
    if previousDocumentRanges.count > nextDocumentRanges.count {
      repaintVisibleSyntaxViewport(in: textView, reason: .appearance)
    }
  }

  func reapplyFoldedSectionRendering(
    in textView: NSTextView,
    within applicationRange: NSRange,
    rangeResolver: MarkdownTextKit2RangeAdapter.RangeResolver?
  ) {
    guard !textView.hasMarkedText() else { return }
    guard !activeFoldedDocumentRanges.isEmpty else {
      updateFoldedSectionPillDrawings(in: textView)
      return
    }
    for foldedRange in activeFoldedDocumentRanges {
      let intersection = NSIntersectionRange(foldedRange, applicationRange)
      guard intersection.length > 0 else { continue }
      if let rangeResolver {
        MarkdownTextKit2RangeAdapter.addRenderingAttributes(
          Self.foldedSectionRenderingAttributes,
          for: intersection,
          using: rangeResolver
        )
      } else {
        MarkdownTextKit2RangeAdapter.addRenderingAttributes(
          Self.foldedSectionRenderingAttributes,
          for: intersection,
          in: textView
        )
      }
    }
    updateFoldedSectionPillDrawings(in: textView)
  }

  func autoUnfoldSectionsTouchingSelection(
    in textView: NSTextView, parsedSections: [MarkdownFoldableSection]? = nil
  ) {
    guard !textView.hasMarkedText(), !activeFoldedSections.isEmpty else { return }
    let selection = textView.selectedRange()
    guard selection.location != NSNotFound else { return }
    var unfoldedHeadingLocations = Set<Int>()
    for section in activeFoldedSections {
      let docBodyRange = documentRange(from: section.collapsibleBodyRange)
      let touches: Bool
      if selection.length == 0 {
        touches = NSLocationInRange(selection.location, docBodyRange)
      } else {
        touches = NSIntersectionRange(selection, docBodyRange).length > 0
      }
      if touches {
        unfoldedHeadingLocations.insert(section.headingLocation)
      }
    }
    guard !unfoldedHeadingLocations.isEmpty else { return }
    var remaining = foldedBodyHeadingLocations
    remaining.subtract(unfoldedHeadingLocations)
    updateFoldedBodySections(remaining, parsedSections: parsedSections, in: textView)
    onAutoUnfoldBodyHeadingLocations?(unfoldedHeadingLocations)
  }

  func updateFoldedSectionPillDrawings(in textView: NSTextView) {
    guard let droppableTextView = textView as? DroppableMarkdownTextView else { return }
    guard !activeFoldedSections.isEmpty else {
      droppableTextView.markdownFoldedSectionUnfoldHandler = nil
      droppableTextView.markdownFoldedSectionDrawings = []
      return
    }
    let documentLength = (textView.string as NSString).length
    let maxRightX = max(120, textView.bounds.width - textView.textContainerInset.width)
    let pillFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    var drawings: [MarkdownFoldedSectionDrawing] = []
    drawings.reserveCapacity(activeFoldedSections.count)

    for section in activeFoldedSections {
      let docHeadingRange = documentRange(from: section.headingRange)
      guard docHeadingRange.location >= 0,
        docHeadingRange.length > 0,
        NSMaxRange(docHeadingRange) <= documentLength,
        let headingRect = MarkdownTextKit2RangeAdapter.rect(for: docHeadingRange, in: textView),
        headingRect.height > 0
      else { continue }
      let label = String(
        format: String(localized: "⋯ %lld 行"),
        Int64(section.foldedLineCount)
      )
      let textSize = (label as NSString).size(withAttributes: [.font: pillFont])
      let pillWidth = ceil(textSize.width) + 14
      let pillHeight: CGFloat = 18
      let pillX = min(headingRect.maxX + 8, max(headingRect.minX + 24, maxRightX - pillWidth))
      let pillFrame = NSRect(
        x: pillX,
        y: headingRect.midY - pillHeight / 2,
        width: pillWidth,
        height: pillHeight
      )
      drawings.append(
        MarkdownFoldedSectionDrawing(
          headingLocation: section.headingLocation,
          foldedLineCount: section.foldedLineCount,
          pillFrame: pillFrame,
          label: label
        )
      )
    }

    droppableTextView.markdownFoldedSectionUnfoldHandler = {
      [weak self, weak droppableTextView] headingLocation in
      guard let self, let droppableTextView else { return }
      var remaining = self.foldedBodyHeadingLocations
      remaining.remove(headingLocation)
      self.updateFoldedBodySections(remaining, in: droppableTextView)
      self.onAutoUnfoldBodyHeadingLocations?([headingLocation])
    }
    droppableTextView.markdownFoldedSectionDrawings = drawings
  }
}

extension DroppableMarkdownTextView {
  @discardableResult
  func handleMarkdownFoldedSectionClick(at point: NSPoint) -> Bool {
    guard !hasMarkedText(),
      let drawing = markdownFoldedSectionDrawings.first(where: {
        $0.pillFrame.insetBy(dx: -3, dy: -3).contains(point)
      }),
      let markdownFoldedSectionUnfoldHandler
    else { return false }
    markdownFoldedSectionUnfoldHandler(drawing.headingLocation)
    return true
  }

  func drawMarkdownFoldedSectionPills(in dirtyRect: NSRect) {
    guard !markdownFoldedSectionDrawings.isEmpty else { return }
    let pillFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    for drawing in markdownFoldedSectionDrawings where drawing.pillFrame.intersects(dirtyRect) {
      let path = NSBezierPath(
        roundedRect: drawing.pillFrame,
        xRadius: drawing.pillFrame.height / 2,
        yRadius: drawing.pillFrame.height / 2
      )
      markdownAccentColor.withAlphaComponent(0.14).setFill()
      path.fill()
      markdownAccentColor.withAlphaComponent(0.35).setStroke()
      path.lineWidth = 1
      path.stroke()

      let attributes: [NSAttributedString.Key: Any] = [
        .font: pillFont,
        .foregroundColor: NSColor.secondaryLabelColor,
      ]
      let textSize = (drawing.label as NSString).size(withAttributes: attributes)
      let textRect = NSRect(
        x: drawing.pillFrame.midX - textSize.width / 2,
        y: drawing.pillFrame.midY - textSize.height / 2,
        width: textSize.width,
        height: textSize.height
      )
      (drawing.label as NSString).draw(in: textRect, withAttributes: attributes)
    }
  }
}
