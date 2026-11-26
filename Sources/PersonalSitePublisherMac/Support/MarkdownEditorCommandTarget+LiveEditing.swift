import AppKit
import PublishingAICore
import PublishingWorkbenchCore

extension MarkdownEditorCommandTarget {
  var isLiveEditingWindowActive: Bool {
    guard let view = coordinator?.textView else { return false }
    return view.window == nil || view.window?.isKeyWindow == true
  }

  func liveEditingSnapshot(
    documentID: UUID, revision: UInt64, allowsFrontMatterSelection: Bool = false
  ) -> AILiveEditingSnapshot? {
    guard self.documentID == documentID, let coordinator, let view = coordinator.textView,
      coordinator.commandTarget === self, view.isEditable,
      coordinator.hasValidDocumentBodyMapping, !coordinator.isAwaitingDocumentValidation,
      !coordinator.isShowingReadOnlyPresentation
    else { return nil }
    let offset = coordinator.bodyUTF16Offset
    let document = view.string as NSString
    let selection = view.selectedRange()
    guard offset >= 0, offset <= document.length,
      allowsFrontMatterSelection || selection.location >= offset,
      selection.location <= document.length,
      selection.length <= document.length - selection.location
    else { return nil }
    let body = document.substring(from: offset)
    guard body.utf16.elementsEqual(coordinator.bodyMarkdown.utf16) else { return nil }
    let bodySelection =
      selection.location < offset
      ? NSRange(location: 0, length: 0)
      : NSRange(location: selection.location - offset, length: selection.length)
    return AILiveEditingSnapshot(
      documentID: documentID, revision: revision, text: body,
      selectedRange: bodySelection, isComposing: view.hasMarkedText())
  }

  /// One synchronous, body-only native transaction. No focus change or whole-document replacement.
  func applyLiveEditing(
    _ application: AILiveEditingApplication, proposals: [AIStructuredEditProposal],
    expected: AILiveEditingSnapshot
  ) -> Bool {
    guard
      let actual = liveEditingSnapshot(
        documentID: expected.documentID, revision: expected.revision),
      actual == expected, !actual.isComposing, isLiveEditingWindowActive,
      let coordinator, let view = coordinator.textView, let undo = view.undoManager,
      !undo.isUndoing, !undo.isRedoing, undo.groupingLevel == 0,
      !proposals.isEmpty, proposals.count <= AILiveEditingService.maximumChanges
    else { return false }
    guard application.operation.documentID == expected.documentID,
      application.operation.sourceRevision == expected.revision,
      Range(application.selectedRange, in: application.text) != nil
    else { return false }
    do {
      let document = AIStructuredEditDocument(changes: proposals)
      try AIStructuredEditValidator.validate(document, against: expected.text)
      let review = AIStructuredEditReviewService.acceptingAll(
        in: AIStructuredEditReviewService.initialReview(for: document))
      let result = try AIStructuredEditReviewService.apply(review, to: expected.text)
      guard result.finalBody.utf16.elementsEqual(application.text.utf16) else { return false }
    } catch { return false }
    let offset = coordinator.bodyUTF16Offset
    let ordered = proposals.sorted { $0.range.location > $1.range.location }
    let ranges = ordered.map {
      NSValue(range: NSRange(location: offset + $0.range.location, length: $0.range.length))
    }
    let visibleOrigin = view.enclosingScrollView?.contentView.bounds.origin
    coordinator.isApplyingCollaborativeEdits = true
    defer { coordinator.isApplyingCollaborativeEdits = false }
    view.breakUndoCoalescing()
    undo.beginUndoGrouping()
    for (proposal, range) in zip(ordered, ranges) {
      // insertText owns AppKit's should-change/undo registration. Calling
      // shouldChangeText separately would register the same inverse twice.
      view.insertText(proposal.replacementText, replacementRange: range.rangeValue)
      if !coordinator.representedText.utf16.elementsEqual(view.string.utf16) {
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
      }
    }
    undo.setActionName(
      application.operation.author == .ai
        ? String(localized: "AI 共同编辑") : String(localized: "撤销编辑记录"))
    undo.endUndoGrouping()
    let selection = NSRange(
      location: offset + application.selectedRange.location,
      length: application.selectedRange.length)
    view.setSelectedRange(selection)
    coordinator.updateSelectionBinding(from: selection)
    if let visibleOrigin, let scroll = view.enclosingScrollView {
      scroll.contentView.scroll(to: visibleOrigin)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    scheduleHistoryAvailabilityRefresh()
    return coordinator.bodyMarkdown.utf16.elementsEqual(application.text.utf16)
  }
}
