import Foundation
import SwiftUI

extension MacMarkdownComposerView {
  private var editorWorkspaceLifecycle: some View {
    editorWorkspaceContent
      .onChange(of: commandActions.sceneCommandPresentation, initial: true) { _, _ in
        guard isActiveEditorPane else { return }
        sceneCommandRouter.registerMarkdownEditor(
          commandActions,
          owner: sceneCommandOwnerID
        )
      }
      .onChange(of: isActiveEditorPane) { _, isActive in
        if isActive { activateEditorPane() }
      }
      .task {
        await restoreEditorAfterMount()
      }
      .task(id: duplicateTitleWarningResolutionKey) { await resolveDuplicateTitleWarning() }
      .task(id: markdownSelectionBubbleTaskID) {
        let selection = selectedRange
        guard selection.length > 0, !Task.isCancelled else { return }

        guard
          let selectionGeneration = selectionBubblePresentationState.selectionDidChange(
            to: selection
          )
        else {
          return
        }
        do {
          try await Task.sleep(for: MarkdownSelectionBubblePresentationState.presentationDelay)
        } catch {
          return
        }
        guard !Task.isCancelled else { return }
        selectionBubblePresentationState.revealIfCurrentSelection(
          selection,
          generation: selectionGeneration
        )
      }
      .onChange(of: editorState.editorFocusRequest?.id) { _, _ in
        applyEditorFocusRequest()
      }
      .onReceive(
        NotificationCenter.default.publisher(for: .markdownLocalPreviewDiagnosticJumpRequested)
      ) {
        notification in
        guard let request = notification.object as? MarkdownLocalPreviewDiagnosticJumpRequest,
          request.draftID == draft.id,
          workspaceWindowIsKey
        else {
          return
        }
        jumpToMarkdownLine(request.line)
      }
      .onChange(of: workspaceWindowIsKey) { _, isKeyWindow in
        // A legacy Store request can arrive while this editor is behind a
        // sheet. It remains unconsumed until this window becomes key; owned
        // requests still reject every non-owner and every replay.
        if !isKeyWindow { editorSessionState.liveEditingController.pause() }
        guard isKeyWindow else { return }
        syncActiveEditorSelection()
        applyEditorFocusRequest()
      }
      .onChange(of: selectedRange) { oldRange, newRange in
        // AppKit coalesces text and selection bindings separately. Re-evaluate
        // when the caret arrives after the text so a valid slash trigger is not
        // lost merely because the body observer ran with the previous range.
        checkSlashCommandTrigger()
        selectionBubblePresentationState.selectionDidChange(to: newRange)
        if !NSEqualRanges(oldRange, newRange) {
          if let selectionEditPreview,
            !NSEqualRanges(selectionEditPreview.range, newRange)
          {
            self.selectionEditPreview = nil
            isInlineSelectionAIAction = false
          }
        }
        syncActiveEditorSelection()
        refreshMarkdownCursorContextSnapshot()
        syncCompletionPopoverDismissalState()
        saveCurrentEditorSession()
        reconcileInlineGhostText()
      }
      .onChange(of: editorBody) { _, _ in
        aiActions.invalidateInlineStructuredEditReviewIfStale(for: draft, body: editorBody)
        reconcileInlineGhostText(with: editorBody)
        zenModeController.handleTypingActivity()
        checkSlashCommandTrigger()
        refreshMarkdownCursorContextSnapshot()
        syncCompletionPopoverDismissalState()
        pendingFindReplacePreview = nil
      }
  }

  private func findCriteriaDidChange() {
    editorSessionState.findReplacePlanningCoordinator.cancel()
    findReplaceMessage = ""
    refreshFindMatchSnapshot()
    saveCurrentEditorSession()
  }

  var editorWorkspaceDocumentLifecycle: some View {
    editorWorkspaceLifecycle
      .onChange(of: isRealtimeAnalysisEnabled) { _, isEnabled in
        if isEnabled {
          scheduleMarkdownAnalysis(isAutomatic: true)
        } else {
          invalidateMarkdownAnalysis()
        }
      }
      .onChange(of: isFrontMatterSelection) { _, isSelected in
        if isSelected {
          cancelInlineGhostText()
          guard workspaceWindowIsKey, let windowID = workspaceWindowSession?.windowID else {
            return
          }
          store.clearActiveEditorSelection(
            for: draft.id,
            windowID: windowID
          )
        } else {
          syncActiveEditorSelection()
        }
      }
      .onChange(of: findQuery) { _, _ in findCriteriaDidChange() }
      .onChange(of: findOptions) { _, _ in findCriteriaDidChange() }
      .onChange(of: replacementText) { _, _ in
        editorSessionState.findReplacePlanningCoordinator.cancel()
        saveCurrentEditorSession()
      }
      .onChange(of: isFindReplacePresented) { _, _ in
        if !isFindReplacePresented {
          findScopeSnapshot = nil
          if findScope == .selection { findScope = .body }
          discardPendingFindReplacePreview()
        }
        saveCurrentEditorSession()
      }
      .onChange(of: editorBodyRevision) { _, _ in
        editorSessionState.findReplacePlanningCoordinator.cancel()
        if pendingFindReplacePreview != nil { pendingFindReplacePreview = nil }
        refreshFindMatchSnapshot()
      }
      .modifier(
        MarkdownDocumentSynchronizationModifier(
          editorDocument: editorDocument,
          editorBody: editorBody,
          canonicalFrontMatter: canonicalFrontMatter,
          onEditorDocumentChange: applyEditorDocument,
          onEditorBodyChange: handleEditorBodyChange,
          onCanonicalFrontMatterChange: handleCanonicalFrontMatterChange
        )
      )
      .onChange(of: draft.bodyMarkdown) { _, _ in
        aiActions.invalidateInlineStructuredEditReviewIfStale(for: draft, body: editorBody)
        syncEditorBodyFromStore()
      }
      .onChange(of: draft.editorObservationProjection) { _, _ in
        aiActions.invalidateInlineStructuredEditReviewIfStale(for: draft, body: editorBody)
      }
      .onChange(of: editorEditRequest?.id) { _, requestID in
        if pendingDuplicateTitleRemoval?.requestID != requestID {
          pendingDuplicateTitleRemoval = nil
        }
        if let pending = pendingAttachmentInsertion, pending.requestID != requestID {
          cancelAttachmentImport()
        }
      }
      .onChange(of: editorBufferRevision) { _, _ in
        syncEditorBodyFromStore()
      }
      .onChange(of: draft.id) { oldDraftID, _ in
        handleComposerDraftChange(from: oldDraftID)
        configureSplitPreviewCallbacks()
      }
  }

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
