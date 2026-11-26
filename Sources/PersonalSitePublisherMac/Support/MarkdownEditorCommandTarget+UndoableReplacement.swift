import AppKit
import PublishingMarkdownCore

extension MarkdownEditorCommandTarget {
  /// Replaces this editor's Markdown body with `updatedBody` as one native,
  /// undoable transaction (⌘Z restores `expectedBody`).
  ///
  /// Fails closed — returning `false` without touching the text — when the
  /// mounted editor is not showing exactly `expectedBody`, is composing,
  /// read-only, or inside another undo operation. Callers then keep their
  /// existing store-level write path.
  func applyUndoableBodyReplacement(
    documentID: UUID, expectedBody: String, updatedBody: String, actionName: String
  ) -> Bool {
    guard self.documentID == documentID, let coordinator, let view = coordinator.textView,
      coordinator.commandTarget === self, view.isEditable, !view.hasMarkedText(),
      coordinator.hasValidDocumentBodyMapping, !coordinator.isAwaitingDocumentValidation,
      !coordinator.isShowingReadOnlyPresentation,
      let undo = view.undoManager, !undo.isUndoing, !undo.isRedoing, undo.groupingLevel == 0,
      coordinator.bodyMarkdown.utf16.elementsEqual(expectedBody.utf16)
    else { return false }
    let offset = coordinator.bodyUTF16Offset
    let document = view.string as NSString
    guard offset >= 0, offset <= document.length,
      document.substring(from: offset).utf16.elementsEqual(expectedBody.utf16)
    else { return false }
    guard
      let edit = MarkdownTextMutationService.edit(
        from: expectedBody, to: updatedBody,
        selectedRange: NSRange(location: (updatedBody as NSString).length, length: 0))
    else { return expectedBody == updatedBody }

    let range = NSRange(
      location: offset + edit.replacedRange.location, length: edit.replacedRange.length)
    coordinator.isApplyingCollaborativeEdits = true
    defer { coordinator.isApplyingCollaborativeEdits = false }
    view.breakUndoCoalescing()
    undo.beginUndoGrouping()
    // insertText owns AppKit's should-change/undo registration.
    view.insertText(edit.replacement, replacementRange: range)
    if !coordinator.representedText.utf16.elementsEqual(view.string.utf16) {
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }
    undo.setActionName(actionName)
    undo.endUndoGrouping()
    view.breakUndoCoalescing()
    let caret = NSRange(location: range.location + (edit.replacement as NSString).length, length: 0)
    view.setSelectedRange(caret)
    coordinator.updateSelectionBinding(from: caret)
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    scheduleHistoryAvailabilityRefresh()
    return coordinator.bodyMarkdown.utf16.elementsEqual(updatedBody.utf16)
  }
}
