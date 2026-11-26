import AppKit

/// Preserves the text at the top of the viewport when the editor reflows.
/// Reflow resolves the prefix through the visible text to keep coordinates
/// stable. Ordinary scrolling does not invoke this work.
@MainActor
struct MarkdownEditorViewportAnchor {
  let range: NSRange
  let visibleRange: NSRange
  let offset: CGFloat

  static func capture(in scrollView: NSScrollView) -> Self? {
    guard let textView = scrollView.documentView as? NSTextView,
      let manager = textView.textLayoutManager,
      !textView.string.isEmpty
    else { return nil }
    let bounds = scrollView.contentView.bounds
    let textOriginY = textView.textContainerOrigin.y
    let top = max(1, bounds.minY - textOriginY + 1)
    let bottom = max(top, bounds.maxY - textOriginY)
    // Looking up an insertion point through NSTextView hit-tests the window,
    // which can reenter SwiftUI while the scroll view is laying out.
    manager.ensureLayout(for: NSRect(x: 0, y: top, width: 1, height: bottom - top + 1))
    guard let firstLine = lineRange(at: top, in: textView, manager: manager) else { return nil }
    let source = textView.string as NSString
    let range = source.rangeOfComposedCharacterSequence(
      at: min(firstLine.location, source.length - 1))
    let lastLine = lineRange(at: bottom, in: textView, manager: manager)
    let end = min(lastLine.map(NSMaxRange) ?? source.length, source.length)
    guard let rect = MarkdownTextKit2RangeAdapter.rect(for: range, in: textView) else { return nil }
    return Self(
      range: range,
      visibleRange: NSRange(
        location: range.location, length: max(end - range.location, range.length)),
      offset: bounds.minY - rect.minY
    )
  }

  private static func lineRange(
    at y: CGFloat, in textView: NSTextView, manager: NSTextLayoutManager
  ) -> NSRange? {
    guard let fragment = manager.textLayoutFragment(for: NSPoint(x: 1, y: y)),
      let fragmentRange = MarkdownTextKit2RangeAdapter.range(
        for: fragment.rangeInElement, in: textView),
      let line = fragment.textLineFragment(
        forVerticalOffset: y - fragment.layoutFragmentFrame.minY, requiresExactMatch: false)
        ?? fragment.textLineFragments.last
    else { return nil }
    let lineRange = line.characterRange
    guard lineRange.location <= fragmentRange.length,
      lineRange.length <= fragmentRange.length - lineRange.location
    else { return nil }
    return NSRange(location: fragmentRange.location + lineRange.location, length: lineRange.length)
  }

  /// Live resize can outlast an edit. Never ask TextKit to resolve an anchor
  /// from a previous document length, because a stale UTF-16 range can point
  /// beyond the newly edited buffer.
  func isValid(in textView: NSTextView) -> Bool {
    let length = (textView.string as NSString).length
    return length > 0
      && range.location >= 0
      && NSMaxRange(range) <= length
      && visibleRange.location >= 0
      && NSMaxRange(visibleRange) <= length
  }

  func origin(afterReflowIn textView: NSTextView) -> CGFloat? {
    guard isValid(in: textView) else { return nil }
    if let range = MarkdownTextKit2RangeAdapter.textRange(
      for: NSRange(location: 0, length: NSMaxRange(visibleRange)), in: textView
    ) {
      textView.textLayoutManager?.ensureLayout(for: range)
    }
    // Keep the document extent available as well as the visible prefix. A
    // partially laid-out usage bound must not become a shorter scroll range.
    let source = textView.string as NSString
    let lastCharacter = source.rangeOfComposedCharacterSequence(at: source.length - 1)
    _ = MarkdownTextKit2RangeAdapter.rect(for: lastCharacter, in: textView)
    return MarkdownTextKit2RangeAdapter.rect(for: range, in: textView).map { $0.minY + offset }
  }
}
