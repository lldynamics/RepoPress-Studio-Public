import Foundation
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  func refineSelectionEditPreview(
    _ preview: AIPublishingSelectionEditPreview,
    using refinement: AIPublishingSelectionQuickRefinement
  ) {
    guard preview.canRefineSelection, !isSelectionAIActionRunning else { return }
    guard draft.id == preview.draftID else {
      selectionActionMessage =
        AIPublishingSelectionEditPreviewApplyError.draftChanged.localizedDescription
      return
    }
    guard preview.sourceBodyMarkdown.utf16.elementsEqual(editorBody.utf16) else {
      selectionActionMessage =
        AIPublishingSelectionEditPreviewApplyError.sourceBodyChanged.localizedDescription
      return
    }
    let source = editorBody as NSString
    guard preview.range.location >= 0,
      preview.range.length > 0,
      preview.range.location <= source.length,
      preview.range.length <= source.length - preview.range.location,
      source.substring(with: preview.range).utf16.elementsEqual(preview.originalText.utf16)
    else {
      selectionActionMessage =
        AIPublishingSelectionEditPreviewApplyError.originalTextChanged.localizedDescription
      return
    }

    let targetConvergence = preview.refinementConvergence(for: refinement)
    if case .custom = refinement, targetConvergence == nil {
      return
    }
    let targetKind = targetConvergence?.canonicalActionKind ?? preview.kind
    let availability = AIPublishingActionAvailabilityService.presentation(
      for: targetKind,
      selectedText: preview.originalText,
      draft: previewDraft,
      isAIEnabled: isAIEnabledForDraft,
      activeAction: nil
    )
    guard availability.isEnabled else {
      selectionActionMessage =
        "\(targetKind.localizedDisplayName)：\(availability.unavailableReason ?? "需要更多上下文")"
      return
    }

    cancelInlineGhostText()
    articleInfoAssist.cancel()
    let requestedDraft = previewDraft
    let requestedProfileID = editorState.profile(for: requestedDraft).id
    let requestID = UUID()
    let actionName = localizedRefinementName(refinement)
    activeSelectionAIAction = targetKind
    selectionAIActionRequestID = requestID
    isInlineSelectionAIAction = false
    selectionActionMessage = String(localized: "\(actionName)处理中…")
    showWritingContextPanel(.aiReview)

    let promptSelectedText = preview.originalText.trimmedForPublishing
    selectionAIActionTask = Task { @MainActor in
      defer {
        if selectionAIActionRequestID == requestID {
          if selectionActionMessage == String(localized: "\(actionName)处理中…") {
            selectionActionMessage = ""
          }
          finishSelectionAIAction(requestID: requestID)
        }
      }
      guard !Task.isCancelled,
        selectionAIActionRequestID == requestID,
        draft.id == requestedDraft.id,
        editorState.profile(for: draft).id == requestedProfileID
      else { return }

      let result: AIPublishingActionResult?
      if let targetConvergence {
        result = await aiActions.performAction(
          targetConvergence,
          draft: requestedDraft,
          selectedText: promptSelectedText
        )
      } else {
        result = await aiActions.performAction(
          targetKind,
          draft: requestedDraft,
          selectedText: promptSelectedText
        )
      }
      guard selectionAIActionRequestID == requestID else { return }
      guard !Task.isCancelled, draft.id == requestedDraft.id else { return }

      if let result {
        presentAIActionResult(
          result,
          for: requestedDraft,
          convergence: targetConvergence,
          range: preview.range,
          originalText: preview.originalText,
          application: preview.application,
          actionName: actionName,
          opensReview: true
        )
      }
    }
  }

  private func localizedRefinementName(
    _ refinement: AIPublishingSelectionQuickRefinement
  ) -> String {
    switch refinement {
    case .regenerate:
      return String(localized: "重新生成")
    case .shorter:
      return String(localized: "缩短一点")
    case .moreConversational:
      return String(localized: "更口语化")
    case .custom:
      return String(localized: "微调改写")
    }
  }
}
