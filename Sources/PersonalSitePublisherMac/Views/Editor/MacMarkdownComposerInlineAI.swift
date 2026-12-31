import Foundation
import PublishingCoreSupport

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
    guard (0...requestedBody.utf16.count).contains(cursor) else { return }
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
      guard MarkdownSourceEquality.matches(editorSessionState.liveBodyMarkdown, requestedBody),
        editorSessionState.liveBodyRevision == requestedRevision
      else { return }
      selectionActionState.inlineGhostSuggestion = MarkdownGhostSuggestion(
        draftID: requestedDraftID, body: requestedBody, cursor: cursor, text: normalized
      )
    }
  }

  func cancelInlineGhostText() {
    guard inlineGhostTask != nil || inlineGhostRequestID != nil || !inlineGhostText.isEmpty else {
      return
    }
    inlineGhostTask?.cancel()
    inlineGhostTask = nil
    inlineGhostRequestID = nil
    selectionActionState.inlineGhostSuggestion = nil
  }

  // AppKit can publish selection before the document binding. Compare the
  // live body until the committed body arrives, so only our own edit survives.
  func reconcileInlineGhostText(with body: String? = nil) {
    guard let suggestion = selectionActionState.inlineGhostSuggestion,
      suggestion.draftID == draft.id, !isFrontMatterSelection, suggestion.matches(selectedRange),
      MarkdownSourceEquality.matches(suggestion.body, body ?? editorSessionState.liveBodyMarkdown)
    else {
      cancelInlineGhostText()
      return
    }
  }

  func acceptInlineGhostText(_ prefix: String) {
    guard let suggestion = selectionActionState.inlineGhostSuggestion,
      draft.id == suggestion.draftID, !isFrontMatterSelection, frontMatterIssue == nil,
      !prefix.isEmpty, suggestion.text.utf8.starts(with: prefix.utf8),
      MarkdownSourceEquality.matches(suggestion.body, editorSessionState.liveBodyMarkdown),
      let updated = editorSessionState.commandTarget.insertGhostPrefix(prefix, of: suggestion),
      MarkdownSourceEquality.matches(updated.body, editorSessionState.liveBodyMarkdown)
    else {
      cancelInlineGhostText()
      return
    }
    // The native edit already staged this body and flushed its document and
    // selection. Keep the next SwiftUI update on the same revision.
    if !MarkdownSourceEquality.matches(editorBody, updated.body) { editorBody = updated.body }
    selectionActionState.inlineGhostSuggestion = updated.text.isEmpty ? nil : updated
    EditorAccessibilityAnnouncementCenter.announce("已采纳 AI 续写。")
  }

  func dismissInlineGhostText() {
    cancelInlineGhostText()
  }
}
