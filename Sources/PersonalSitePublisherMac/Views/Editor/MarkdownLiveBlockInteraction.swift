import AppKit
import PublishingMarkdownCore

extension MacMarkdownTextView.Coordinator {
  func updateLiveBlockPreviewPolicy(_ enabled: Bool, in textView: NSTextView) {
    guard liveBlockPreviews.isEnabled != enabled else { return }
    liveBlockPreviews.reset()
    liveBlockPreviews.isEnabled = enabled
    clearInlineAttachmentDrawings(in: textView)
    inlineAttachmentPlan = nil
    inlineAttachmentPlanDocumentRevision = nil
    repaintVisibleSyntaxViewport(in: textView, reason: .appearance)
  }
}

extension DroppableMarkdownTextView {
  @discardableResult
  func revealLiveBlockSource(forKey key: String) -> Bool {
    guard !hasMarkedText(), let drawing = markdownInlineAttachmentDrawings[key],
      case .liveBlock = drawing.content,
      drawing.documentRange.location >= 0,
      NSMaxRange(drawing.documentRange) <= (string as NSString).length,
      (string as NSString).substring(with: drawing.documentRange) == drawing.sourceText
    else { return false }
    window?.makeFirstResponder(self)
    setSelectedRange(NSRange(location: drawing.documentRange.location, length: 0))
    // The existing selection callback restores source attributes and geometry.
    delegate?.textViewDidChangeSelection?(
      Notification(name: NSTextView.didChangeSelectionNotification, object: self))
    scrollRangeToVisible(selectedRange())
    return true
  }

  func revealLiveBlockSource(at point: NSPoint) -> Bool {
    guard
      let drawing = markdownInlineAttachmentDrawings.values.first(where: {
        if case .liveBlock = $0.content { return $0.frame.contains(point) }
        return false
      })
    else { return false }
    return revealLiveBlockSource(forKey: drawing.key)
  }
}
