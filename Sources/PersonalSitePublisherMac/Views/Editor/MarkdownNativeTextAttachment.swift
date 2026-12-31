import AppKit

/// A TextKit 2 attachment whose view is owned by the layout manager. It is
/// never inserted into the text view with ``addSubview`` by the editor.
@MainActor
final class MarkdownNativeTextAttachment: NSTextAttachment {
  static let fileType = "com.lldynamics.repopress.markdown-text-attachment"

  let content: MarkdownInlineAttachmentOverlayView.Content
  // The provider callback is imported as nonisolated. Prepare the AppKit view
  // while this attachment is constructed on the main actor, so loadView only
  // hands an existing reference back to AppKit.
  nonisolated fileprivate let preparedView: MarkdownInlineAttachmentOverlayView

  init(
    content: MarkdownInlineAttachmentOverlayView.Content,
    bounds: NSRect
  ) {
    self.content = content
    let preparedView = MarkdownInlineAttachmentOverlayView(frame: bounds.standardized)
    preparedView.configure(content)
    self.preparedView = preparedView
    super.init(data: nil, ofType: nil)
    fileType = Self.fileType
    NSTextAttachment.registerViewProviderClass(
      MarkdownNativeTextAttachmentViewProvider.self,
      forFileType: Self.fileType
    )
    self.bounds = bounds
    allowsTextAttachmentView = true
  }

  /// Updates the already prepared image view after an asynchronous decode.
  ///
  /// TextKit 2 owns the provider view's placement. Updating that view in
  /// place keeps the attachment identity and presentation document stable,
  /// so an image load never adds a subview to the editor or rebuilds its text
  /// storage. Formula attachments intentionally ignore this method.
  func updateImage(_ image: NSImage?) {
    guard case .image = content else { return }
    preparedView.setImage(image)
  }

  required init?(coder: NSCoder) {
    nil
  }

  override func viewProvider(
    for parentView: NSView?,
    location: any NSTextLocation,
    textContainer: NSTextContainer?
  ) -> NSTextAttachmentViewProvider? {
    MarkdownNativeTextAttachmentViewProvider(
      textAttachment: self,
      parentView: parentView,
      textLayoutManager: textContainer?.textLayoutManager,
      location: location
    )
  }
}

/// Provider used by TextKit 2 for the native attachment path. AppKit owns the
/// provider's view placement. The editor may keep the provider alive for
/// content updates but does not add its view to the text view hierarchy.
@MainActor
final class MarkdownNativeTextAttachmentViewProvider: NSTextAttachmentViewProvider {
  override init(
    textAttachment: NSTextAttachment,
    parentView: NSView?,
    textLayoutManager: NSTextLayoutManager?,
    location: any NSTextLocation
  ) {
    super.init(
      textAttachment: textAttachment,
      parentView: parentView,
      textLayoutManager: textLayoutManager,
      location: location
    )
    tracksTextAttachmentViewBounds = true
  }

  nonisolated override func loadView() {
    guard let attachment = textAttachment as? MarkdownNativeTextAttachment else {
      view = nil
      return
    }
    view = attachment.preparedView
  }

  override func attachmentBounds(
    for attributes: [NSAttributedString.Key: Any],
    location: any NSTextLocation,
    textContainer: NSTextContainer?,
    proposedLineFragment: NSRect,
    position: NSPoint
  ) -> NSRect {
    (textAttachment as? MarkdownNativeTextAttachment)?.bounds ?? .zero
  }
}
