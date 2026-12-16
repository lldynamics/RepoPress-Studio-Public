import AppKit
import PublishingMarkdownCore

/// Paint-only state for an editable Markdown inline attachment.
/// The source Markdown remains authoritative. The stable key and image describe
/// the derived card for one visible source range and let viewport reconciliation
/// reuse its presentation without creating an AppKit child view per attachment.
struct MarkdownInlineAttachmentDrawing: Equatable {
  struct RenderingAttributesSnapshot {
    let range: NSRange
    let attributes: [NSAttributedString.Key: Any]
  }

  enum Content: Equatable {
    case image(path: String, accessibilityText: String)
    case formula(
      source: String,
      displayMode: MarkdownFormulaDisplayMode,
      fontSize: CGFloat
    )
    case liveBlock(MarkdownLiveBlock, width: Int, fontSize: Int, dark: Bool)
  }

  let key: String
  let content: Content
  let documentRange: NSRange
  let sourceText: String
  let frame: NSRect
  let renderingAttributesSnapshots: [RenderingAttributesSnapshot]
  let originalParagraphStyle: NSParagraphStyle?
  let minimumLineHeight: CGFloat
  let image: NSImage?
  let isImageLoading: Bool

  // Rendering attributes are dictionaries containing non-Equatable AppKit
  // values. The snapshot is deliberately excluded from identity comparison:
  // it belongs to the source range being painted and should not cause an
  // otherwise reusable drawing to be recreated.
  static func == (
    lhs: MarkdownInlineAttachmentDrawing,
    rhs: MarkdownInlineAttachmentDrawing
  ) -> Bool {
    lhs.key == rhs.key
      && lhs.content == rhs.content
      && lhs.documentRange == rhs.documentRange
      && lhs.sourceText == rhs.sourceText
      && lhs.frame == rhs.frame
      && lhs.minimumLineHeight == rhs.minimumLineHeight
      && lhs.image === rhs.image
      && lhs.isImageLoading == rhs.isImageLoading
  }

  func withFrame(_ frame: NSRect) -> Self {
    Self(
      key: key,
      content: content,
      documentRange: documentRange,
      sourceText: sourceText,
      frame: frame,
      renderingAttributesSnapshots: renderingAttributesSnapshots,
      originalParagraphStyle: originalParagraphStyle,
      minimumLineHeight: minimumLineHeight,
      image: image,
      isImageLoading: isImageLoading
    )
  }
}

/// The layout reservation outlives an on-screen drawing.  Attachment cards are
/// intentionally viewport-scoped, but their Markdown line still occupies space
/// in the document while the card is off screen.  Keeping that small piece of
/// state separate prevents a viewport repaint from changing the scrollable
/// height of unrelated text.
struct MarkdownInlineAttachmentGeometryReservation {
  let content: MarkdownInlineAttachmentDrawing.Content
  let documentRange: NSRange
  let sourceText: String
  let originalParagraphStyle: NSParagraphStyle?
  let minimumLineHeight: CGFloat
}

/// Accessibility-only representation of a paint-only inline attachment.
///
/// Editable images and formulas no longer own an AppKit child view, but they
/// still appear as children of the text view to VoiceOver. The stable key lets
/// image completion update presentation without replacing the accessibility
/// object.
@MainActor
final class MarkdownInlineAttachmentAccessibilityElement: NSAccessibilityElement {
  let drawingKey: String
  private weak var textView: DroppableMarkdownTextView?

  init(
    drawing: MarkdownInlineAttachmentDrawing,
    parent: DroppableMarkdownTextView
  ) {
    drawingKey = drawing.key
    textView = parent
    super.init()
    setAccessibilityElement(true)
    setAccessibilityParent(parent)
    update(with: drawing)
  }

  required init?(coder: NSCoder) {
    nil
  }

  func update(with drawing: MarkdownInlineAttachmentDrawing) {
    setAccessibilityFrameInParentSpace(drawing.frame)
    switch drawing.content {
    case .liveBlock(let block, _, _, _):
      setAccessibilityRole(.button)
      setAccessibilityEnabled(true)
      setAccessibilityLabel(String(localized: "编辑预览块源码"))
      setAccessibilityValue(block.source)
    case .image(_, let accessibilityText):
      let hasTools = textView?.inlineImageToolsProvider != nil
      setAccessibilityRole(hasTools ? .button : .image)
      setAccessibilityEnabled(hasTools)
      setAccessibilityLabel(accessibilityText)
      setAccessibilityHelp(hasTools ? String(localized: "打开图片工具") : nil)
      setAccessibilityValue(nil)
    case .formula(let source, _, _):
      setAccessibilityRole(.staticText)
      setAccessibilityEnabled(false)
      setAccessibilityLabel("数学公式")
      setAccessibilityValue(source)
    }
  }

  @objc(accessibilityPerformPress)
  func performAccessibilityPress() -> Bool {
    guard let textView else { return false }
    return textView.showInlineImageTools(forKey: drawingKey)
      || textView.revealLiveBlockSource(forKey: drawingKey)
  }
}

struct MarkdownInlineAttachmentDrawingCandidate {
  let content: MarkdownInlineAttachmentDrawing.Content
  let sourceURL: URL?
  let documentRange: NSRange
  let layout: MarkdownInlineAttachmentDrawingLayoutMode
  let preferredWidth: CGFloat?
  let preferredHeight: CGFloat
  let minimumLineHeight: CGFloat
  var renderedImage: NSImage? = nil
}
