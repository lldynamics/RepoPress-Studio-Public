import AppKit
import PublishingMarkdownCore

struct MarkdownSourceLineIndex {
  // Keep the original array shared across edits. A bounded, local replacement
  // and one displacement for the suffix avoid shifting every subsequent line.
  private let offsets: [Int]
  private var replaced: Range<Int>?
  private var localOffsets: [Int] = []
  private var suffixDelta = 0
  private var length: Int
  private(set) var lastScannedUTF16Count: Int

  private var lineCount: Int {
    offsets.count - (replaced?.count ?? 0) + localOffsets.count
  }

  init(_ text: String) {
    let source = text as NSString
    var offsets = [0]
    var searchLocation = 0
    while searchLocation < source.length {
      let newlineRange = source.range(
        of: "\n",
        range: NSRange(location: searchLocation, length: source.length - searchLocation)
      )
      guard newlineRange.location != NSNotFound else { break }
      searchLocation = NSMaxRange(newlineRange)
      offsets.append(searchLocation)
    }
    self.offsets = offsets
    length = source.length
    lastScannedUTF16Count = source.length
  }

  private func offset(at index: Int) -> Int {
    guard let replaced, index >= replaced.lowerBound else { return offsets[index] }
    let localIndex = index - replaced.lowerBound
    if localIndex < localOffsets.count { return localOffsets[localIndex] }
    return offsets[replaced.upperBound + localIndex - localOffsets.count] + suffixDelta
  }

  /// Called only for an edit already validated against the previous body.
  /// Large pastes or distant edits fall back to a lazy rebuild on the next scroll.
  func applying(_ range: NSRange, in updatedBody: String) -> Self? {
    guard range.location >= 0, range.location <= length,
      range.length >= 0, range.length <= length - range.location
    else { return nil }
    let source = updatedBody as NSString
    let insertedLength = source.length - (length - range.length)
    guard (0...4096).contains(insertedLength) else { return nil }

    // A line starts immediately *after* LF, so a replacement removes line
    // starts in (location, end], preserving the line at the insertion point.
    let first = sourceLine(atUTF16Offset: range.location)
    let end = sourceLine(atUTF16Offset: NSMaxRange(range))
    let previousStart = replaced?.lowerBound ?? first
    let start = min(previousStart, first)
    let stop = max(previousStart + localOffsets.count, end)
    let retainedCount = (first - start) + (stop - end)
    let localLimit = 128
    guard retainedCount <= localLimit else { return nil }

    var updated = (start..<first).map { offset(at: $0) }
    let delta = insertedLength - range.length
    for location in range.location..<(range.location + insertedLength)
    where source.character(at: location) == 0x0A {
      guard updated.count + (stop - end) < localLimit else { return nil }
      updated.append(location + 1)
    }
    for index in end..<stop { updated.append(offset(at: index) + delta) }

    var result = self
    result.replaced = start..<(stop - localOffsets.count + (replaced?.count ?? 0))
    result.localOffsets = updated
    result.suffixDelta += delta
    result.length = source.length
    result.lastScannedUTF16Count = insertedLength
    return result
  }

  func sourceLine(atUTF16Offset bodyLocation: Int) -> Int {
    var lowerBound = 0
    var upperBound = lineCount
    while lowerBound < upperBound {
      let middle = (lowerBound + upperBound) / 2
      if offset(at: middle) <= bodyLocation {
        lowerBound = middle + 1
      } else {
        upperBound = middle
      }
    }
    return max(1, lowerBound)
  }

  func utf16Offset(forSourceLine sourceLine: Int) -> Int {
    let lineIndex = min(max(sourceLine, 1), lineCount) - 1
    return offset(at: lineIndex)
  }
}

@MainActor
final class MarkdownContextualAnchorPublication {
  var onChange: ((MarkdownContextualPopoverAnchor?) -> Void)?
  private var publicationTask: Task<Void, Never>?
  private var pendingAnchor: MarkdownContextualPopoverAnchor?
  private var lastPublishedAnchor: MarkdownContextualPopoverAnchor?
  private var hasPublishedAnchor = false
  private var isInvalidated = false

  init(onChange: @escaping (MarkdownContextualPopoverAnchor?) -> Void) {
    self.onChange = onChange
  }

  deinit {
    publicationTask?.cancel()
  }

  func enqueue(_ anchor: MarkdownContextualPopoverAnchor?) {
    guard !isInvalidated else { return }
    pendingAnchor = anchor
    guard publicationTask == nil else { return }
    guard !hasPublishedAnchor || lastPublishedAnchor != anchor else {
      return
    }
    // updateNSView also measures the anchor. Writing its callback into
    // SwiftUI State inline can leave the current render with the old value.
    // Deliver once after that update, keeping only the latest geometry,
    // including a nil that clears an anchor which has left the viewport.
    publicationTask = Task { @MainActor [weak self] in
      guard !Task.isCancelled, let self,
        !self.isInvalidated
      else { return }
      self.publicationTask = nil
      let latest = self.pendingAnchor
      self.pendingAnchor = nil
      guard !self.hasPublishedAnchor || self.lastPublishedAnchor != latest
      else {
        return
      }
      self.hasPublishedAnchor = true
      self.lastPublishedAnchor = latest
      self.onChange?(latest)
    }
  }

  func invalidate() {
    isInvalidated = true
    publicationTask?.cancel()
    publicationTask = nil
    pendingAnchor = nil
    onChange = nil
  }
}

extension MacMarkdownTextView.Coordinator {
  func applyComfortConfiguration(
    _ configuration: MarkdownEditorComfortConfiguration,
    in textView: NSTextView
  ) {
    guard configuration != comfortConfiguration else { return }
    let shouldRebuildSyntaxPalette = !syntaxHighlightPalette.matches(configuration)
    comfortConfiguration = configuration
    if shouldRebuildSyntaxPalette {
      syntaxHighlightPalette = MarkdownTextViewSyntaxPalette(configuration: configuration)
      applyCachedSyntaxAppearance(in: textView)
    }
    textView.isContinuousSpellCheckingEnabled = configuration.spellCheckEnabled
    let editorBackgroundColor = WorkbenchWritingSurface.nsColor(
      usesWarmPaper: configuration.warmPaperBackgroundEnabled
    )
    textView.backgroundColor = editorBackgroundColor
    textView.enclosingScrollView?.backgroundColor = editorBackgroundColor
    if let scrollView = textView.enclosingScrollView as? MarkdownEditorScrollView {
      scrollView.preferredBodyWidth = CGFloat(configuration.bodyWidth)
      if shouldRebuildSyntaxPalette { scrollView.invalidateFrontMatterFoldGeometry() }
    }
    if shouldRebuildSyntaxPalette {
      invalidateHighlightedTextCache(in: textView)
      invalidateInlineAttachmentCaches()
      scheduleMarkdownSyntaxHighlighting(for: textView, text: textView.string)
    }
    updateCurrentParagraphHighlight(in: textView)
  }

  func applyCachedSyntaxAppearance(in textView: NSTextView) {
    textView.font = syntaxHighlightPalette.baseFont
    refreshCachedTypingAttributes(in: textView)
  }

  func refreshCachedTypingAttributes(in textView: NSTextView) {
    var desiredAttributes = syntaxHighlightPalette.defaultAttributes
    // Keep typing inside a styled line (e.g. a heading) at that line's
    // layout font, but never inherit a collapsed marker's compact font or
    // carry a heading's metrics across a line break.
    let caret = textView.selectedRange().location
    if let textStorage = textView.textStorage,
      caret > 0, caret <= textStorage.length,
      textStorage.mutableString.character(at: caret - 1) != 0x0A,
      !collapsedSyntaxMarkerRanges.contains(where: { NSLocationInRange(caret - 1, $0) }),
      !activeFoldedDocumentRanges.contains(where: { NSLocationInRange(caret - 1, $0) })
    {
      if let font = textStorage.attribute(.font, at: caret - 1, effectiveRange: nil) as? NSFont {
        desiredAttributes[.font] = font
      }
    }
    guard !(textView.typingAttributes as NSDictionary).isEqual(to: desiredAttributes) else {
      return
    }
    textView.typingAttributes = desiredAttributes
  }

  func updateDiagnostics(
    _ diagnostics: [MarkdownInlineDiagnostic],
    in textView: NSTextView,
    force: Bool = false
  ) {
    if self.diagnostics != diagnostics {
      cachedDiagnosticOverlayRevision = nil
    }
    self.diagnostics = diagnostics
    updateDiagnosticOverlays(in: textView, force: force)
  }

  func installGhostTextOverlay(on textView: NSTextView) {
    let overlay = MarkdownGhostTextOverlayView(frame: textView.bounds)
    overlay.autoresizingMask = [.width, .height]
    overlay.textView = textView
    overlay.ghostText = ghostText
    overlay.isHidden = ghostText.isEmpty
    overlay.setAccessibilityLabel(String(localized: "续写建议"))
    overlay.setAccessibilityHelp(
      String(localized: "按 ⌥→ 采纳一个词，按 ⌥↓ 采纳一句，按 Tab 采纳全部，按 Esc 忽略余下建议。")
    )
    overlay.setAccessibilityValue(ghostText)
    textView.addSubview(overlay)
    ghostTextOverlayView = overlay
  }

  func updateGhostText(_ text: String, in textView: NSTextView) {
    let didChange = ghostText != text
    ghostText = text
    if ghostTextOverlayView == nil {
      installGhostTextOverlay(on: textView)
    }
    guard let overlay = ghostTextOverlayView else { return }
    overlay.textView = textView
    if didChange { overlay.ghostText = text }
    // Restoring from a read-only presentation may supply the same value;
    // visibility is state in its own right and must be resumed explicitly.
    overlay.isHidden = text.isEmpty || textView.hasMarkedText()
      || textView.selectedRange().location < bodyUTF16Offset || textView.selectedRange().length != 0
    overlay.setAccessibilityValue(text)
  }

  func updateInlineAIReviewPresentation(
    _ presentation: MarkdownEditorInlineAIReviewPresentation?,
    in textView: NSTextView
  ) {
    guard let editor = textView as? DroppableMarkdownTextView else { return }
    let documentRange = presentation.map {
      NSRange(location: bodyUTF16Offset + $0.bodyRange.location, length: $0.bodyRange.length)
    }
    guard
      inlineAIReviewPresentation != presentation
        || editor.markdownInlineAIReviewRange != documentRange
    else { return }
    inlineAIReviewPresentation = presentation
    editor.markdownInlineAIReviewRange = documentRange
    if let documentRange {
      (editor.enclosingScrollView as? MarkdownEditorScrollView)?.cancelPendingSelectionReveal()
      editor.scrollRangeToVisible(documentRange)
    }
  }

  func observeScrolling(
    in scrollView: NSScrollView,
    reportsSourceLine: Bool = true
  ) {
    scrollSyncBridge.observe(
      scrollView,
      sourceLineProvider: { [weak self] scrollView in
        self?.topVisibleSourceLine(in: scrollView)
      },
      sourceLineApplier: { [weak self] sourceLine, scrollView in
        self?.scroll(toSourceLine: sourceLine, in: scrollView) == true
      },
      reportsSourceLine: reportsSourceLine,
      onViewportChanged: { [weak self] in
        guard let self, let textView = self.textView else { return }
        self.repaintVisibleSyntaxViewport(in: textView, reason: .viewport)
        self.updateFoldedSectionPillDrawings(in: textView)
        _ = self.updateCurrentParagraphHighlight(in: textView)
        self.publishContextualAnchor(in: textView)
      }
    )
    // A sidebar can change line width without changing the inset or visible source range.
    // Recompute cached card and marker frames after the new column has settled.
    (scrollView as? MarkdownEditorScrollView)?.onTextColumnReflow = {
      [weak self] in
      guard let self, let textView = self.textView else { return }
      self.repaintVisibleSyntaxViewport(in: textView, reason: .appearance)
      self.updateFoldedSectionPillDrawings(in: textView)
      _ = self.updateCurrentParagraphHighlight(in: textView, force: true)
    }
  }

  func setReportsScrollSourceLine(_ reportsSourceLine: Bool) {
    scrollSyncBridge.setReportsSourceLine(reportsSourceLine)
  }

  func publishContextualAnchor(in textView: NSTextView) {
    let documentSelection = textView.selectedRange()
    let documentLength = MarkdownTextKit2RangeAdapter.documentLength(in: textView)
    let bodyLength = (bodyMarkdown as NSString).length
    guard
      let geometryRange = MarkdownTextKit2RangeAdapter.visibleGeometryRange(
        for: documentSelection,
        in: textView
      )
    else {
      enqueueContextualAnchorPublication(nil)
      return
    }
    guard
      let selection = MarkdownContextualPopoverAnchorResolver.selection(
        forDocumentRange: documentSelection,
        documentUTF16Length: documentLength,
        bodyUTF16Offset: bodyUTF16Offset,
        bodyUTF16Length: bodyLength
      ),
      let textRect = contextualTextRect(
        for: geometryRange,
        documentLength: documentLength,
        in: textView
      ),
      let scrollView = textView.enclosingScrollView
    else {
      enqueueContextualAnchorPublication(nil)
      return
    }
    let visibleRect = scrollView.documentVisibleRect
    let viewport = CGRect(origin: .zero, size: scrollView.contentView.bounds.size)
    enqueueContextualAnchorPublication(
      MarkdownContextualPopoverAnchorResolver.anchor(
        selection: selection,
        textRect: textRect,
        visibleTextRect: visibleRect,
        viewport: viewport
      )
    )
  }

  var onContextualAnchorChanged: (MarkdownContextualPopoverAnchor?) -> Void {
    get { contextualAnchorPublication.onChange ?? { _ in } }
    set { contextualAnchorPublication.onChange = newValue }
  }

  func enqueueContextualAnchorPublication(_ anchor: MarkdownContextualPopoverAnchor?) {
    contextualAnchorPublication.enqueue(anchor)
  }

  func invalidateContextualAnchorPublication() {
    contextualAnchorPublication.invalidate()
  }

  private func contextualTextRect(
    for documentRange: NSRange,
    documentLength: Int,
    in textView: NSTextView
  ) -> NSRect? {
    if let rect = MarkdownTextKit2RangeAdapter.rect(for: documentRange, in: textView),
      !rect.isNull,
      !rect.isInfinite,
      rect.height > 0
    {
      return normalizedContextualRect(rect, for: documentRange)
    }
    guard documentRange.length == 0 else { return nil }

    if documentRange.location < documentLength,
      let followingRect = MarkdownTextKit2RangeAdapter.rect(
        for: NSRange(location: documentRange.location, length: 1),
        in: textView
      )
    {
      return NSRect(
        x: followingRect.minX,
        y: followingRect.minY,
        width: 1,
        height: max(1, followingRect.height)
      )
    }
    if documentRange.location > 0,
      let precedingRect = MarkdownTextKit2RangeAdapter.rect(
        for: NSRange(location: documentRange.location - 1, length: 1),
        in: textView
      )
    {
      return NSRect(
        x: max(precedingRect.minX, precedingRect.maxX - 1),
        y: precedingRect.minY,
        width: 1,
        height: max(1, precedingRect.height)
      )
    }
    let origin = textView.textContainerOrigin
    return NSRect(
      x: origin.x,
      y: origin.y,
      width: 1,
      height: max(1, textView.font?.pointSize ?? NSFont.systemFontSize)
    )
  }

  private func normalizedContextualRect(_ rect: NSRect, for range: NSRange) -> NSRect {
    MarkdownContextualPopoverAnchorResolver.normalizedTextRect(rect, for: range)
  }

  private func topVisibleSourceLine(in scrollView: NSScrollView) -> Int? {
    guard let textView = scrollView.documentView as? NSTextView else { return nil }
    let textOrigin = textView.textContainerOrigin
    // Hit-test inside the text when the top of the viewport is in the inset.
    let point = NSPoint(
      x: textOrigin.x + 1,
      y: max(scrollView.documentVisibleRect.minY, textOrigin.y) + 1
    )
    let documentLocation = textView.characterIndexForInsertion(at: point)
    let bodyLocation = max(0, documentLocation - bodyUTF16Offset)

    return sourceLineIndex.sourceLine(atUTF16Offset: bodyLocation)
  }

  private func scroll(toSourceLine sourceLine: Int, in scrollView: NSScrollView) -> Bool {
    guard let textView = scrollView.documentView as? NSTextView else { return false }
    let bodyLocation = sourceLineIndex.utf16Offset(forSourceLine: sourceLine)
    let documentLength = MarkdownTextKit2RangeAdapter.documentLength(in: textView)
    let characterLocation = min(
      max(0, bodyUTF16Offset + bodyLocation),
      documentLength
    )
    guard documentLength > 0 else {
      scrollView.contentView.scroll(to: .zero)
      scrollView.reflectScrolledClipView(scrollView.contentView)
      return true
    }
    let characterRange = NSRange(
      location: min(characterLocation, documentLength - 1),
      length: 1
    )
    guard
      let lineRect = MarkdownTextKit2RangeAdapter.rect(
        for: characterRange,
        in: textView
      )
    else {
      return false
    }
    // Range geometry is already in text-view coordinates, including the inset.
    let maximumY = max(0, textView.frame.height - scrollView.contentView.bounds.height)
    let targetY = min(max(0, lineRect.minY), maximumY)
    scrollView.contentView.scroll(
      to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: targetY)
    )
    scrollView.reflectScrolledClipView(scrollView.contentView)
    return true
  }

  func applySynchronizedScroll(
    _ update: MarkdownScrollSyncUpdate?,
    in scrollView: NSScrollView,
    allowDeferredRetry: Bool = true
  ) {
    scrollSyncBridge.apply(update, allowDeferredRetry: allowDeferredRetry)
  }

  func applyRestoredScroll(
    _ update: MarkdownScrollSyncUpdate?,
    in scrollView: NSScrollView
  ) {
    scrollSyncBridge.restore(update)
  }

  func textViewDidChangeSelection(_ notification: Notification) {
    guard let textView = notification.object as? NSTextView else { return }
    defer { commandTarget?.scheduleHistoryAvailabilityRefresh() }
    guard !isApplyingRepresentedText else { return }
    if let readOnlyPresentationDocument,
      let sourceRange = readOnlyPresentationDocument.sourceRange(
        forPresentationRange: textView.selectedRange()
      )
    {
      readOnlyPresentationSourceSelection = sourceRange
      updateSelectionBinding(from: sourceRange)
      enqueueContextualAnchorPublication(nil)
      return
    }
    if textView.hasMarkedText() {
      // NSTextInputClient owns composition geometry; avoid layout and repaint during marked text.
      updateSelectionBinding(from: textView.selectedRange())
      enqueueContextualAnchorPublication(nil)
      ghostTextOverlayView?.isHidden = true
      return
    }
    autoUnfoldSectionsTouchingSelection(in: textView)
    (textView.enclosingScrollView as? MarkdownEditorScrollView)?.requestSelectionReveal()
    updateSelectionBinding(from: textView.selectedRange())
    publishContextualAnchor(in: textView)
    updateGhostText(ghostText, in: textView)
    repaintVisibleSyntaxViewport(in: textView, reason: .selection)
    performTypewriterScrollIfNeeded(in: textView)
    updateCurrentParagraphHighlight(in: textView)
  }

  func performTypewriterScrollIfNeeded(in textView: NSTextView) {
    guard comfortConfiguration.typewriterModeEnabled,
      let lineRect = MarkdownTextKit2RangeAdapter.rect(
        for: textView.selectedRange(),
        in: textView
      ),
      let clipView = textView.enclosingScrollView?.contentView
    else { return }

    let targetY = lineRect.midY - (clipView.bounds.height / 2.2)
    let clampedY = max(0, min(targetY, textView.bounds.height - clipView.bounds.height))

    clipView.setBoundsOrigin(NSPoint(x: 0, y: clampedY))
    textView.enclosingScrollView?.reflectScrolledClipView(clipView)
  }
}
