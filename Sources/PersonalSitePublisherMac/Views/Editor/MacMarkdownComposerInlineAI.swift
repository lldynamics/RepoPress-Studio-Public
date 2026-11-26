import Foundation
import PublishingMarkdownCore

extension MacMarkdownComposerView {
  func requestInlineGhostText() {
    cancelInlineGhostText()
    guard !isFrontMatterSelection,
      selectedRange.length == 0,
      !isSelectionAIActionRunning,
      isAIEnabledForDraft
    else {
      return
    }

    let requestedBody = editorBody
    let requestedRevision = editorBodyRevision
    let cursor = selectedRange.location
    let requestedDraftID = draft.id
    let requestID = UUID()
    inlineGhostRequestID = requestID
    inlineGhostTask = Task { @MainActor in
      defer {
        if inlineGhostRequestID == requestID {
          inlineGhostTask = nil
          inlineGhostRequestID = nil
        }
      }
      guard !Task.isCancelled,
        inlineGhostRequestID == requestID,
        draft.id == requestedDraftID,
        editorBody == requestedBody,
        editorBodyRevision == requestedRevision,
        selectedRange.length == 0,
        selectedRange.location == cursor
      else {
        return
      }

      let result = await aiActions.inlineContinuation(
        for: requestedDraftID, body: requestedBody, bufferRevision: requestedRevision,
        cursorUTF16Location: cursor
      )
      guard !Task.isCancelled,
        inlineGhostRequestID == requestID,
        draft.id == requestedDraftID,
        editorBody == requestedBody,
        editorBodyRevision == requestedRevision,
        selectedRange.length == 0,
        selectedRange.location == cursor
      else {
        return
      }
      guard let normalized = MarkdownInlineAICompletionPolicy.continuation(from: result) else {
        if let result, result.isTruncated {
          selectionEditPreview = .init(
            draftID: requestedDraftID,
            sourceBodyMarkdown: requestedBody,
            kind: result.kind,
            range: NSRange(location: cursor, length: 0),
            originalText: "",
            replacementText: result.content,
            application: .insertAtRange,
            providerName: result.providerName,
            model: result.model,
            knowledgeCitations: result.knowledgeCitations,
            isTruncated: true
          )
          showWritingContextPanel(.aiReview)
          selectionActionMessage = MarkdownInlineAICompletionPolicy.truncationNotice
          EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
        }
        return
      }
      inlineGhostText = normalized
    }
  }

  func cancelInlineGhostText() {
    guard inlineGhostTask != nil || inlineGhostRequestID != nil || !inlineGhostText.isEmpty else {
      return
    }
    inlineGhostTask?.cancel()
    inlineGhostTask = nil
    inlineGhostRequestID = nil
    inlineGhostText = ""
  }

  func acceptInlineGhostText() {
    let textToInsert = inlineGhostText
    cancelInlineGhostText()
    guard !textToInsert.isEmpty else { return }
    let edit = MarkdownSmartEdit(
      replacedRange: selectedRange,
      replacement: textToInsert,
      selectedRange: NSRange(
        location: selectedRange.location + (textToInsert as NSString).length,
        length: 0
      )
    )
    editorEditRequest = MarkdownTextEditRequest(expectedText: editorBody, edit: edit)
    EditorAccessibilityAnnouncementCenter.announce("已采纳 AI 续写。")
  }

  func dismissInlineGhostText() {
    cancelInlineGhostText()
  }
}
