import AppKit

/// An attributed edit position in this session, never a remote presence cursor.
struct MarkdownLiveEditingMarker: Equatable {
  let id: UUID
  let range: NSRange
  let authorName: String
  let isAssistant: Bool
  var authorColor: NSColor? = nil
}

enum MarkdownLiveEditingMarkerValidation {
  static let maximumMarkers = 50

  /// NSString offsets may split an emoji's surrogate pair. Reject those
  /// offsets while allowing scalar boundaries inside a composed character.
  static func isScalarBoundary(_ offset: Int, in text: NSString) -> Bool {
    guard offset >= 0, offset <= text.length else { return false }
    guard offset > 0, offset < text.length else { return true }
    let previous = text.character(at: offset - 1)
    let next = text.character(at: offset)
    return !(0xD800...0xDBFF).contains(previous) || !(0xDC00...0xDFFF).contains(next)
  }

  static func isValid(_ range: NSRange, in body: String) -> Bool {
    let source = body as NSString
    guard range.location != NSNotFound, range.location >= 0, range.length >= 0,
      range.location <= source.length, range.length <= source.length - range.location
    else { return false }
    return isScalarBoundary(range.location, in: source)
      && isScalarBoundary(range.location + range.length, in: source)
  }

  static func matches(document: String, body: String, offset: Int) -> Bool {
    let source = document as NSString
    guard isScalarBoundary(offset, in: source),
      source.length - offset == body.utf16.count
    else { return false }
    return source.substring(from: offset).utf16.elementsEqual(body.utf16)
  }

  static func documentRange(for range: NSRange, body: String, offset: Int) -> NSRange? {
    guard offset >= 0, isValid(range, in: body) else { return nil }
    let (location, overflow) = offset.addingReportingOverflow(range.location)
    guard !overflow, range.length <= Int.max - location else { return nil }
    return NSRange(location: location, length: range.length)
  }
}

/// A per-editor visual child. It owns no editor state and intercepts no input.
final class MarkdownLiveEditingOverlayView: NSView {
  weak var textView: NSTextView?
  private weak var commandTarget: MarkdownEditorCommandTarget?
  private var documentID: UUID?
  private var expectedBody = ""
  private var bodyOffset = 0
  private var markers: [MarkdownLiveEditingMarker] = []

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    autoresizingMask = [.width, .height]
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(String(localized: "本次会话的编辑位置"))
  }

  required init?(coder: NSCoder) { nil }

  func update(
    markers: [MarkdownLiveEditingMarker], expectedBody: String, bodyOffset: Int,
    documentID: UUID, commandTarget: MarkdownEditorCommandTarget, textView: NSTextView
  ) {
    if self.textView !== textView {
      NotificationCenter.default.removeObserver(self)
      self.textView = textView
      let center = NotificationCenter.default
      for name in [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification] {
        center.addObserver(self, selector: #selector(invalidate(_:)), name: name, object: textView)
      }
      if let clipView = textView.enclosingScrollView?.contentView {
        center.addObserver(
          self, selector: #selector(invalidate(_:)), name: NSView.boundsDidChangeNotification,
          object: clipView)
      }
    }
    self.commandTarget = commandTarget
    self.documentID = documentID
    self.expectedBody = expectedBody
    self.bodyOffset = bodyOffset
    self.markers = Array(markers.prefix(MarkdownLiveEditingMarkerValidation.maximumMarkers))
    frame = textView.bounds
    isHidden = markers.isEmpty
    needsDisplay = true
  }

  func clear() {
    markers = []
    expectedBody = ""
    commandTarget = nil
    documentID = nil
    setAccessibilityValue(nil)
    isHidden = true
    needsDisplay = true
  }

  override func accessibilityValue() -> Any? {
    guard hasCurrentMapping else { return nil }
    // Author names only; never duplicate document text into accessibility.
    return markers.map { marker in
      let symbol = marker.isAssistant ? "✦" : "●"
      return "\(symbol) \(String(marker.authorName.prefix(80)))"
    }.joined(separator: "; ")
  }

  private var hasCurrentMapping: Bool {
    guard let textView, let commandTarget, let documentID,
      commandTarget.documentID == documentID, let coordinator = commandTarget.coordinator,
      coordinator.commandTarget === commandTarget, coordinator.textView === textView,
      coordinator.hasValidDocumentBodyMapping, !coordinator.isAwaitingDocumentValidation,
      !coordinator.isShowingReadOnlyPresentation, textView.isEditable, !textView.hasMarkedText(),
      coordinator.bodyUTF16Offset == bodyOffset,
      coordinator.bodyMarkdown.utf16.elementsEqual(expectedBody.utf16)
    else { return false }
    return MarkdownLiveEditingMarkerValidation.matches(
      document: textView.string, body: expectedBody, offset: bodyOffset)
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard hasCurrentMapping, let textView else { return }
    let viewport = convert(textView.visibleRect, from: textView)
    let drawingRect = viewport.intersection(dirtyRect)
    guard !drawingRect.isEmpty else { return }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    drawingRect.clip()
    for marker in markers {
      guard
        let documentRange = MarkdownLiveEditingMarkerValidation.documentRange(
          for: marker.range, body: expectedBody, offset: bodyOffset),
        let visibleRange = MarkdownTextKit2RangeAdapter.visibleGeometryRange(
          for: documentRange, in: textView),
        let resolver = MarkdownTextKit2RangeAdapter.rangeResolver(
          for: visibleRange, in: textView),
        let nativeRect = MarkdownTextKit2RangeAdapter.rect(
          for: NSRange(location: visibleRange.location, length: 0),
          using: resolver, in: textView, ensuringLayout: false)
      else { continue }
      let rect = convert(nativeRect, from: textView)
      let x = max(viewport.minX + 3, rect.minX - 7)
      let height = max(8, min(rect.height, 24))
      let mark = NSRect(x: x, y: rect.minY, width: 2, height: height)
      guard mark.intersects(viewport) else { continue }
      (marker.authorColor
        ?? (marker.isAssistant ? NSColor.controlAccentColor : NSColor.secondaryLabelColor))
        .setFill()
      NSBezierPath(roundedRect: mark, xRadius: 1, yRadius: 1).fill()
      let dot = NSRect(x: x - 2, y: rect.minY - 2, width: 6, height: 6)
      if marker.isAssistant {
        let diamond = NSBezierPath()
        diamond.move(to: NSPoint(x: dot.midX, y: dot.minY))
        diamond.line(to: NSPoint(x: dot.maxX, y: dot.midY))
        diamond.line(to: NSPoint(x: dot.midX, y: dot.maxY))
        diamond.line(to: NSPoint(x: dot.minX, y: dot.midY))
        diamond.close()
        diamond.fill()
      } else {
        NSBezierPath(ovalIn: dot).fill()
      }
    }
  }

  @objc private func invalidate(_ notification: Notification) { needsDisplay = true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  deinit { NotificationCenter.default.removeObserver(self) }
}
