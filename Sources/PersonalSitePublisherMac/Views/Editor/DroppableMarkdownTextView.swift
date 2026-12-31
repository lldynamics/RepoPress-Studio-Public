import AppKit
import PublishingCoreSupport
import PublishingKnowledgeCore
import PublishingMarkdownCore
import SwiftUI

final class DroppableMarkdownTextView: NSTextView {
  // The editor owns its frame and centers the column using these insets.
  // AppKit's default origin can lay out every paragraph during attachment.
  var usesEditorColumnOrigin = false
  override var textContainerOrigin: NSPoint {
    guard usesEditorColumnOrigin else { return super.textContainerOrigin }
    return NSPoint(x: textContainerInset.width, y: textContainerInset.height)
  }

  static func makeTextKit2(
    frame: NSRect = .zero,
    containerSize: NSSize
  ) -> DroppableMarkdownTextView {
    let textView = DroppableMarkdownTextView(usingTextLayoutManager: true)
    textView.frame = frame
    textView.textContainer?.containerSize = containerSize
    textView.registerMarkdownDraggedTypes()
    return textView
  }

  var fileDropTargetChangedHandler: ((Bool) -> Void)?
  var inlineImageToolsProvider: ((NSRange) -> AnyView?)?
  var inlineImagePopover: NSPopover?
  var fileDropHandler: (([URL], NSRange) -> Void)?
  var knowledgeMarkdownDropHandler: ((String, NSRange, KnowledgeCitation?) -> Void)?
  var smartPasteHandler: ((NSTextView, any MarkdownPasteboardSource) -> Bool)?
  var pasteboardProvider: () -> any MarkdownPasteboardSource = { NSPasteboard.general }
  var fileDropImageURLsProvider: (NSPasteboard) -> [URL] = {
    MarkdownPasteboardReader.imageFileURLs(from: $0)
  }
  var knowledgeMarkdownProvider: (NSPasteboard) -> String? = { pasteboard in
    guard
      let data = pasteboard.data(
        forType: KnowledgeArticleInsertionService.knowledgeMarkdownPasteboardType
      )
    else {
      return nil
    }
    return String(data: data, encoding: .utf8)?.trimmingCharacters(
      in: .whitespacesAndNewlines
    ).nilIfEmpty
  }
  var knowledgeCitationProvider: (NSPasteboard) -> KnowledgeCitation? = {
    KnowledgeArticleInsertionService.citation(from: $0)
  }
  var markdownFormattingHandler: ((NSTextView, MarkdownFormattingCommand) -> Bool)?
  var markdownLineEditingHandler: ((NSTextView, MarkdownLineEditingCommand) -> Bool)?
  var markdownTableContextProvider: ((NSTextView) -> MarkdownTableEditingContext?)?
  var markdownTableEditingHandler: ((NSTextView, MarkdownTableEditingCommand) -> Bool)?
  var slashCommandKeyHandler: ((MarkdownSlashCommandKey) -> Bool)?
  var partialGhostTextHandler: ((MarkdownGhostAcceptance) -> Bool)?
  var ghostTextAcceptHandler: (() -> Bool)?
  var ghostTextDismissHandler: (() -> Bool)?
  var inlineAIRequestHandler: (() -> Void)?
  /// Visible block markers are painted by the text view itself. Keeping this
  /// as value state avoids one AppKit child view (and one Core Animation
  /// commit) for every list/quote/task marker in the viewport.
  var markdownBlockMarkerDrawings: [MarkdownBlockMarkerDrawing] = [] {
    didSet {
      guard oldValue != markdownBlockMarkerDrawings else { return }
      updateMarkdownTaskCheckboxAccessibilityElements()
      needsDisplay = true
    }
  }
  private(set) var markdownTaskCheckboxAccessibilityElements:
    [MarkdownTaskCheckboxAccessibilityElement] = []
  var markdownBlockMarkerFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
  var markdownBlockMarkerTaskToggleHandler: ((NSRange, Bool) -> Void)?
  var markdownFoldedSectionDrawings: [MarkdownFoldedSectionDrawing] = [] {
    didSet {
      guard oldValue != markdownFoldedSectionDrawings else { return }
      needsDisplay = true
    }
  }
  var markdownFoldedSectionUnfoldHandler: ((Int) -> Void)?
  let inlineImageReveal = MarkdownInlineImageReveal()
  var visibleImageCaptions: [String: String] = [:] {
    didSet {
      guard oldValue != visibleImageCaptions else { return }
      for (key, drawing) in markdownInlineAttachmentDrawings
      where oldValue[key] != visibleImageCaptions[key] {
        setNeedsDisplay(drawing.frame)
      }
    }
  }
  /// Paint-only image and formula cards keyed by their source location.
  /// Updating this value invalidates only changed frames and keeps the
  /// NSTextView hierarchy constant while scrolling or editing.
  var markdownInlineAttachmentDrawings: [String: MarkdownInlineAttachmentDrawing] = [:] {
    didSet {
      guard oldValue != markdownInlineAttachmentDrawings else { return }
      if markdownInlineAttachmentDrawings.isEmpty { inlineImageReveal.stop() }
      updateMarkdownInlineAttachmentAccessibilityElements()
      let changedKeys = Set(oldValue.keys).union(markdownInlineAttachmentDrawings.keys).filter {
        oldValue[$0] != markdownInlineAttachmentDrawings[$0]
      }
      let invalidatedRect = changedKeys.reduce(NSRect.null) { result, key in
        let oldFrame = oldValue[key]?.frame ?? .null
        let newFrame = markdownInlineAttachmentDrawings[key]?.frame ?? .null
        return result.union(oldFrame).union(newFrame)
      }
      if invalidatedRect.isNull || invalidatedRect.isEmpty {
        needsDisplay = true
      } else {
        setNeedsDisplay(invalidatedRect)
      }
    }
  }
  private(set) var markdownInlineAttachmentAccessibilityElements:
    [MarkdownInlineAttachmentAccessibilityElement] = []
  private var markdownInlineAttachmentAccessibilityElementsByKey:
    [String: MarkdownInlineAttachmentAccessibilityElement] = [:]
  /// The current paragraph spotlight is painted in drawBackground(in:) so it
  /// does not enter TextKit's rendering-attribute invalidation path.
  var markdownParagraphHighlightRect: NSRect? {
    didSet {
      guard oldValue != markdownParagraphHighlightRect else { return }
      let invalidatedRect = oldValue?.union(markdownParagraphHighlightRect ?? .null)
      if let invalidatedRect, !invalidatedRect.isNull, !invalidatedRect.isEmpty {
        setNeedsDisplay(invalidatedRect)
      } else {
        needsDisplay = true
      }
    }
  }
  var markdownAccentColor = NSColor.controlAccentColor {
    didSet {
      if !oldValue.isEqual(markdownAccentColor) { needsDisplay = true }
    }
  }
  var markdownParagraphHighlightColor: NSColor {
    markdownAccentColor.withAlphaComponent(0.07)
  }
  /// Paint-only current hunk decoration.  This is intentionally not a text
  /// storage attribute, so review state cannot leak into saved Markdown.
  var markdownInlineAIReviewRange: NSRange? {
    didSet {
      guard oldValue != markdownInlineAIReviewRange else { return }
      needsDisplay = true
    }
  }
  /// Called once when AppKit begins a new first-responder cycle for this view.
  ///
  /// The editor coordinator uses this narrow bridge to restore the editable
  /// Markdown projection before focus returns to the text view.  It is not
  /// called when the text view is already the window's first responder.
  var willBecomeFirstResponderHandler: (() -> Void)?
  /// Called once after this view successfully resigns first responder.
  ///
  /// The editor coordinator uses this to install its read-only presentation
  /// projection only after AppKit has completed the focus transition.
  var didResignFirstResponderHandler: (() -> Void)?
  private var isFileDropTargeted = false
  private var isPreparingFirstResponder = false
  private var isResigningFirstResponder = false
  private var hasPreparedCurrentFocusCycle = false
  private var hasAnnouncedResignationForCurrentFocus = false

  override func accessibilityChildren() -> [Any]? {
    let existingChildren = super.accessibilityChildren() ?? []
    let markdownChildren: [Any] =
      markdownTaskCheckboxAccessibilityElements.map { $0 as Any }
      + markdownInlineAttachmentAccessibilityElements.map { $0 as Any }
    guard !markdownChildren.isEmpty else {
      return existingChildren.isEmpty ? nil : existingChildren
    }
    return existingChildren + markdownChildren
  }

  private func updateMarkdownTaskCheckboxAccessibilityElements() {
    markdownTaskCheckboxAccessibilityElements = markdownBlockMarkerDrawings.compactMap {
      drawing in
      guard case .taskList(let isChecked) = drawing.marker.presentation else {
        return nil
      }
      return MarkdownTaskCheckboxAccessibilityElement(
        markerRange: drawing.marker.range,
        frame: drawing.frame,
        isChecked: isChecked,
        parent: self,
        onPress: { [weak self] markerRange, checked in
          self?.markdownBlockMarkerTaskToggleHandler?(markerRange, checked)
        }
      )
    }
  }

  private func updateMarkdownInlineAttachmentAccessibilityElements() {
    var nextElementsByKey: [String: MarkdownInlineAttachmentAccessibilityElement] = [:]
    var nextElements: [MarkdownInlineAttachmentAccessibilityElement] = []
    for drawing in markdownInlineAttachmentDrawings.values.sorted(by: {
      $0.documentRange.location < $1.documentRange.location
    }) {
      let element =
        markdownInlineAttachmentAccessibilityElementsByKey[drawing.key]
        ?? MarkdownInlineAttachmentAccessibilityElement(drawing: drawing, parent: self)
      element.update(with: drawing)
      nextElementsByKey[drawing.key] = element
      nextElements.append(element)
    }
    markdownInlineAttachmentAccessibilityElementsByKey = nextElementsByKey
    markdownInlineAttachmentAccessibilityElements = nextElements
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { inlineImageReveal.stop() }
    registerMarkdownDraggedTypes()
  }

  private func registerMarkdownDraggedTypes() {
    registerForDraggedTypes([
      .fileURL,
      KnowledgeArticleInsertionService.knowledgeMarkdownPasteboardType,
      KnowledgeArticleInsertionService.knowledgeCitationPasteboardType,
    ])
  }

  override var acceptsFirstResponder: Bool { true }

  override var canBecomeKeyView: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    true
  }

  override func drawBackground(in dirtyRect: NSRect) {
    super.drawBackground(in: dirtyRect)
    if let highlightRect = markdownParagraphHighlightRect {
      let clippedRect = highlightRect.intersection(dirtyRect)
      if !clippedRect.isNull, !clippedRect.isEmpty {
        markdownParagraphHighlightColor.setFill()
        clippedRect.fill()
      }
    }
    if let range = markdownInlineAIReviewRange,
      let rect = MarkdownTextKit2RangeAdapter.rect(for: range, in: self),
      rect.intersects(dirtyRect)
    {
      markdownAccentColor.withAlphaComponent(0.16).setFill()
      var decorationRect = rect.insetBy(dx: -2, dy: -1)
      if decorationRect.width < 4 { decorationRect.size.width = 4 }
      NSBezierPath(roundedRect: decorationRect, xRadius: 4, yRadius: 4).fill()
    }
    drawMarkdownBlockMarkers(in: dirtyRect)
    drawMarkdownFoldedSectionPills(in: dirtyRect)
  }

  #if SCREENSHOT_CAPTURE_BUILD
    private var pendingTypingDraw: (() -> Void)?

    func onNextTypingDraw(_ completion: @escaping () -> Void) {
      pendingTypingDraw = completion
    }
  #endif

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    drawMarkdownInlineAttachments(in: dirtyRect)
    #if SCREENSHOT_CAPTURE_BUILD
      if let finish = pendingTypingDraw, dirtyRect.intersects(visibleRect) {
        pendingTypingDraw = nil
        finish()
      }
    #endif
  }

  override func becomeFirstResponder() -> Bool {
    guard !isPreparingFirstResponder else {
      return true
    }

    isPreparingFirstResponder = true
    defer { isPreparingFirstResponder = false }
    if !hasPreparedCurrentFocusCycle {
      // NSWindow may already expose this view as `firstResponder` by the time
      // AppKit enters this override. Track the focus cycle locally instead of
      // consulting window state, otherwise the source-restoration hook is
      // skipped on every ordinary `makeFirstResponder` transition.
      hasPreparedCurrentFocusCycle = true
      willBecomeFirstResponderHandler?()
    }

    let didBecomeFirstResponder = super.becomeFirstResponder()
    if didBecomeFirstResponder {
      hasAnnouncedResignationForCurrentFocus = false
    } else {
      hasPreparedCurrentFocusCycle = false
    }
    return didBecomeFirstResponder
  }

  override func resignFirstResponder() -> Bool {
    guard !isResigningFirstResponder else {
      return true
    }

    let wasFirstResponder = window?.firstResponder === self
    // AppKit's NSTextView implementation expects `super` to be called only
    // from the active responder transition. Treat duplicate/manual resigns
    // after that transition as an idempotent no-op.
    guard wasFirstResponder else { return true }
    isResigningFirstResponder = true
    defer { isResigningFirstResponder = false }
    let didResignFirstResponder = super.resignFirstResponder()
    guard
      didResignFirstResponder,
      wasFirstResponder,
      !hasAnnouncedResignationForCurrentFocus
    else {
      return didResignFirstResponder
    }

    // Mark before invoking user code so a handler that synchronously asks
    // AppKit to resign again cannot produce a duplicate notification.
    hasPreparedCurrentFocusCycle = false
    hasAnnouncedResignationForCurrentFocus = true
    didResignFirstResponderHandler?()
    return didResignFirstResponder
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if showInlineImageTools(at: point) { return }
    if handleMarkdownFoldedSectionClick(at: point) { return }
    if revealLiveBlockSource(at: point) || handleMarkdownBlockMarkerClick(at: point) { return }
    super.mouseDown(with: event)
    if window?.firstResponder !== self {
      window?.makeFirstResponder(self)
    }
  }

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let shortcutModifiers = event.modifierFlags.intersection([
      .command, .control, .option, .shift,
    ])
    if !hasMarkedText(),
      let slashCommandKey = MarkdownSlashCommandKey.from(
        keyCode: event.keyCode,
        modifiers: event.modifierFlags
      ), slashCommandKeyHandler?(slashCommandKey) == true
    {
      return
    }

    // Preserve normal AppKit navigation unless an active inline suggestion
    // handles an exact Option-arrow shortcut below.
    if event.keyCode == 44 || event.characters == "/" {  // '/' key
      if modifiers == .command {
        if markdownLineEditingHandler?(self, .toggleComment) == true { return }
      }
    }

    if !hasMarkedText(), shortcutModifiers == .option {
      if event.keyCode == 0x2A, let inlineAIRequestHandler {  // Option + backslash
        if !event.isARepeat { inlineAIRequestHandler() }
        return
      }
      if event.keyCode == 124, partialGhostTextHandler?(.word) == true { return }
      if event.keyCode == 125, partialGhostTextHandler?(.sentence) == true { return }
    }

    if !hasMarkedText(), event.keyCode == 48 {  // Tab key
      if modifiers.isEmpty, ghostTextAcceptHandler?() == true {
        return
      }
      if modifiers.contains(.control) {
        if modifiers.contains(.shift) {
          window?.selectPreviousKeyView(self)
        } else {
          window?.selectNextKeyView(self)
        }
        return
      }
    } else if !hasMarkedText(), event.keyCode == 53 {  // Esc key
      if modifiers.isEmpty, ghostTextDismissHandler?() == true {
        return
      }
    }

    super.keyDown(with: event)
  }

  override func paste(_ sender: Any?) {
    guard smartPasteHandler?(self, pasteboardProvider()) == true else {
      super.paste(sender)
      return
    }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    if let imageMenu = inlineImageContextMenu(for: event) { return imageMenu }
    guard let context = markdownTableContextProvider?(self) else {
      return super.menu(for: event)
    }

    let menu = super.menu(for: event) ?? NSMenu()
    if !menu.items.isEmpty, menu.items.last?.isSeparatorItem != true {
      menu.addItem(.separator())
    }

    let tableMenuItem = NSMenuItem(
      title: String(localized: "Markdown 表格"),
      action: nil,
      keyEquivalent: ""
    )
    tableMenuItem.submenu = buildMarkdownTableSubmenu(context: context)
    menu.addItem(tableMenuItem)
    return menu
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    updateFileDropTarget(using: sender)
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    updateFileDropTarget(using: sender)
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    setFileDropTargeted(false)
  }

  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    !fileDropImageURLsProvider(sender.draggingPasteboard).isEmpty
      || knowledgeMarkdownProvider(sender.draggingPasteboard) != nil
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { setFileDropTargeted(false) }
    let urls = fileDropImageURLsProvider(sender.draggingPasteboard)
    if !urls.isEmpty {
      let dropRange = insertionRange(for: sender)
      setSelectedRange(dropRange)
      fileDropHandler?(urls, dropRange)
      return true
    }

    guard let markdown = knowledgeMarkdownProvider(sender.draggingPasteboard) else {
      return false
    }
    let dropRange = insertionRange(for: sender)
    setSelectedRange(dropRange)
    knowledgeMarkdownDropHandler?(
      markdown,
      dropRange,
      knowledgeCitationProvider(sender.draggingPasteboard)
    )
    return true
  }

  override func concludeDragOperation(_ sender: NSDraggingInfo?) {
    setFileDropTargeted(false)
  }

  private func insertionRange(for sender: NSDraggingInfo) -> NSRange {
    let location = convert(sender.draggingLocation, from: nil)
    let insertionIndex = characterIndexForInsertion(at: location)
    let maxLength = (string as NSString).length
    return NSRange(location: min(max(insertionIndex, 0), maxLength), length: 0)
  }

  private func updateFileDropTarget(using sender: NSDraggingInfo) -> NSDragOperation {
    let acceptsImages = !fileDropImageURLsProvider(sender.draggingPasteboard).isEmpty
    let acceptsKnowledgeMarkdown = knowledgeMarkdownProvider(sender.draggingPasteboard) != nil
    let acceptsDrop = acceptsImages || acceptsKnowledgeMarkdown
    setFileDropTargeted(acceptsDrop)
    return acceptsDrop ? .copy : []
  }

  private func setFileDropTargeted(_ isTargeted: Bool) {
    guard isFileDropTargeted != isTargeted else { return }
    isFileDropTargeted = isTargeted
    fileDropTargetChangedHandler?(isTargeted)
  }

}
