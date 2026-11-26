import AppKit

extension MarkdownEditorCommandTarget {
  func updateLiveEditingMarkers(
    _ markers: [MarkdownLiveEditingMarker], expectedBody: String, documentID: UUID
  ) {
    guard
      let textView = validatedLiveEditingMarkerView(
        expectedBody: expectedBody, documentID: documentID)
    else {
      clearLiveEditingMarkers()
      return
    }
    let validMarkers = markers.prefix(MarkdownLiveEditingMarkerValidation.maximumMarkers).filter {
      MarkdownLiveEditingMarkerValidation.isValid($0.range, in: expectedBody)
    }
    guard !validMarkers.isEmpty, let coordinator else {
      clearLiveEditingMarkers()
      return
    }
    let overlay: MarkdownLiveEditingOverlayView
    if let existing = textView.subviews.compactMap({ $0 as? MarkdownLiveEditingOverlayView }).first
    {
      overlay = existing
    } else {
      overlay = MarkdownLiveEditingOverlayView(frame: textView.bounds)
      textView.addSubview(overlay, positioned: .above, relativeTo: nil)
    }
    overlay.update(
      markers: Array(validMarkers), expectedBody: expectedBody,
      bodyOffset: coordinator.bodyUTF16Offset, documentID: documentID,
      commandTarget: self, textView: textView)
  }

  /// Call before unbinding, while this target still identifies its native view.
  func clearLiveEditingMarkers() {
    guard let coordinator, coordinator.commandTarget === self,
      let textView = coordinator.textView
    else { return }
    for overlay in textView.subviews.compactMap({ $0 as? MarkdownLiveEditingOverlayView }) {
      overlay.clear()
      overlay.removeFromSuperview()
    }
  }

  /// Explicit scroll-to-edit action; AppKit does not change selection or focus.
  @discardableResult
  func revealLiveEditingMarker(
    range: NSRange, expectedBody: String, documentID: UUID
  ) -> Bool {
    guard
      let textView = validatedLiveEditingMarkerView(
        expectedBody: expectedBody, documentID: documentID), let coordinator,
      let documentRange = MarkdownLiveEditingMarkerValidation.documentRange(
        for: range, body: expectedBody, offset: coordinator.bodyUTF16Offset)
    else { return false }
    textView.scrollRangeToVisible(documentRange)
    return true
  }

  private func validatedLiveEditingMarkerView(
    expectedBody: String, documentID: UUID
  ) -> NSTextView? {
    guard self.documentID == documentID, let coordinator,
      coordinator.commandTarget === self, let textView = coordinator.textView,
      coordinator.hasValidDocumentBodyMapping, !coordinator.isAwaitingDocumentValidation,
      !coordinator.isShowingReadOnlyPresentation, textView.isEditable, !textView.hasMarkedText(),
      coordinator.bodyMarkdown.utf16.elementsEqual(expectedBody.utf16),
      MarkdownLiveEditingMarkerValidation.matches(
        document: textView.string, body: expectedBody, offset: coordinator.bodyUTF16Offset)
    else { return nil }
    return textView
  }
}
