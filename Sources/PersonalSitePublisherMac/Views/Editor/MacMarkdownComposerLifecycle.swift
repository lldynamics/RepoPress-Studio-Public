import Foundation
import PublishingWorkbenchCore

extension MacMarkdownComposerView {
  /// AppKit-hosted test and preview composers do not receive a workspace
  /// window session. They still need a stable owner for Front Matter recovery,
  /// without granting that fallback identity any selection authority.
  var frontMatterRecoveryOwnerID: UUID {
    workspaceWindowSession?.windowID ?? sceneCommandOwnerID
  }

  func handleComposerDraftChange(from oldDraftID: UUID) {
    editorSessionState.liveEditingController.detach()
    editorColumnGeometry = nil
    pendingInlineStructuredEditApplyRequestID = nil
    editorSessionState.completionInsertionState.pending = nil
    pendingFindReplacement = nil
    pendingDuplicateTitleRemoval = nil
    // Review state is application-scoped and draft-keyed. Switching one
    // window must not destroy a review still visible in another window; the
    // destination composer simply hides sessions for other draft IDs.
    selectionBubblePresentationState.reset()
    cancelFindMatchRefresh()
    editorStatisticsState.reset()
    editorState.trackDraft(draft.id)
    flushEditorSessionSave(for: oldDraftID)
    cancelAttachmentImport()
    dismissInsertedImageMetadata()
    cancelSelectionAIAction()
    articleInfoAssist.cancel()
    presentationState.pendingArticleInfoTemplate = nil
    cancelInlineGhostText()
    activeWritingContextPanel = nil
    // Do not let the previous article's outline flash while the new analysis
    // is pending. Same-article edits intentionally retain the prior snapshot.
    markdownAnalysisDraftID = nil
    markdownAnalysis = .empty
    appliedMarkdownAnalysisGeneration = markdownAnalysisGeneration
    collapsedOutlineItemIDs = []
    cancelAIPromptClipboardTask()
    editorEditRequest = nil
    markdownTextFocusRequest = nil
    store.flushDraftBodyEditorBuffer(for: oldDraftID)
    syncEditorBodyFromStore(force: true)
    resetEditorDocumentFromDraft()
    restoreEditorSession(for: draft.id)
    applyEditorFocusRequest()
    syncActiveEditorSelection()
    scheduleMarkdownAnalysis(isAutomatic: true)
  }

  func handleComposerDisappear() {
    editorSessionState.liveEditingController.detach()
    editorSessionState.splitPreviewController.onPreviewScroll = nil
    editorSessionState.splitPreviewController.onJumpToSourceLine = nil
    editorSessionState.jumpToMarkdownLineHandler = nil
    if let splitWebView = editorSessionState.splitPreviewController.webView {
      editorSessionState.splitPreviewController.detach(splitWebView)
    }
    let recoveryOwnerID = frontMatterRecoveryOwnerID
    let windowID = workspaceWindowSession?.windowID
    sceneCommandRouter.unregisterMarkdownEditor(owner: sceneCommandOwnerID)
    cancelFindMatchRefresh()
    editorSessionState.findReplacePlanningCoordinator.cancel()
    markdownAnalysisTask?.cancel()
    markdownAnalysisTask = nil
    cancelAttachmentImport()
    flushEditorSessionSave(for: editorSessionSaveCoordinator.draftID)
    editorSessionSaveCoordinator.deactivate()
    MarkdownFrontMatterRecoveryWindowRegistry.shared.unregister(
      recoveryOwnerID, composerID: sceneCommandOwnerID)
    cancelSelectionAIAction()
    articleInfoAssist.cancel()
    presentationState.pendingArticleInfoTemplate = nil
    cancelInlineGhostText()
    cancelAIPromptClipboardTask()
    externalBrowserPreviewCoordinator.cancelPendingOpen()
    guard workspaceWindowIsKey, let windowID else { return }
    store.clearActiveEditorSelection(
      for: draft.id, windowID: windowID
    )
  }
}

extension MarkdownFrontMatterEditingIssue {
  var workbenchMessage: String {
    switch self {
    case .invalidDelimiter:
      return String(localized: "起止分隔符缺失或与当前站点的 Front Matter 格式不匹配。")
    case .concurrentBodyChange:
      return String(localized: "另一窗口已修改正文；恢复原文仍保留，未覆盖另一窗口的内容。")
    case .malformedLine(let line):
      return String(localized: "第 \(line) 行不是有效的键值格式。")
    case .missingDate:
      return String(localized: "缺少必需的 date 字段。")
    case .invalidDate:
      return String(localized: "date 字段不是有效日期。")
    case .invalidDraftFlag:
      return String(localized: "draft 字段必须使用有效的布尔值。")
    case .invalidVisibility:
      return String(localized: "visibility 字段不是受支持的可见性值。")
    }
  }
}
