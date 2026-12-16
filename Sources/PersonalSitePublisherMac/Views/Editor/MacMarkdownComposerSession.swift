import AppKit
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  @MainActor
  static func makeInitialEditorSessionState(
    draft: ArticleDraft,
    store: WorkbenchStore
  ) -> MarkdownComposerEditorSessionState {
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    let bodyUTF16Count = (buffer.bodyMarkdown as NSString).length
    let editorSession = store.markdownEditorSessionState(for: draft.id)
      .normalized(bodyUTF16Count: bodyUTF16Count)
    let editorDocument = MarkdownFrontMatterEditingService().renderDocument(
      draft: draft,
      profile: store.profile(for: draft),
      bodyMarkdown: buffer.bodyMarkdown
    )
    let state = MarkdownComposerEditorSessionState(
      editorBody: buffer.bodyMarkdown,
      editorDocument: editorDocument,
      selectedRange: editorSession.selectedRange(bodyUTF16Count: bodyUTF16Count),
      isFindReplacePresented: editorSession.isFindReplacePresented,
      findQuery: editorSession.findQuery,
      replacementText: editorSession.replacementText,
      isFindCaseSensitive: editorSession.isFindCaseSensitive,
      isFindWholeWord: editorSession.isFindWholeWord,
      isFindRegularExpression: editorSession.isFindRegularExpression,
      findMatchSnapshot: .empty,
      editorScrollRestorationUpdate: MarkdownScrollSyncUpdate(
        source: .editor,
        progress: editorSession.editorScrollProgress
      ),
      editorScrollProgress: editorSession.editorScrollProgress,
      editorBodyRevision: buffer.revision,
      invalidFrontMatterBaseBodyMarkdown: editorSession.invalidFrontMatterBaseBodyMarkdown,
      invalidFrontMatterBaseBodyRevision: editorSession.invalidFrontMatterBaseBodyRevision,
      invalidFrontMatterBaseMetadataRevision:
        editorSession.invalidFrontMatterBaseMetadataRevision
    )
    state.findReplaceMessage =
      editorSession.findQuery.isEmpty && editorSession.isFindReplacePresented
      ? String(localized: "输入查找内容。")
      : ""
    return state
  }

  var markdownSelectionBubbleTaskID: MarkdownSelectionBubbleTaskID {
    MarkdownSelectionBubbleTaskID(
      draftID: draft.id,
      selectedRange: editorSessionState.selectedRange
    )
  }

  var editorComfortConfiguration: MarkdownEditorComfortConfiguration {
    MarkdownEditorComfortConfiguration(
      fontSize: editorFontSize,
      lineSpacing: editorLineSpacing,
      bodyWidth: editorBodyWidth,
      bodyFontStyle: MarkdownEditorBodyFontStyle.resolved(rawValue: editorBodyFontStyleRawValue),
      spellCheckEnabled: isEditorSpellCheckEnabled,
      paragraphFocusEnabled: isParagraphFocusEnabled,
      warmPaperBackgroundEnabled: isWarmPaperBackgroundEnabled,
      automaticPairingEnabled: isAutomaticPairingEnabled,
      accessibilityReduceMotionEnabled: accessibilityReduceMotion
    )
  }

  var activeProfile: SiteProfile {
    editorState.profile(for: draft)
  }

  var canonicalFrontMatter: String {
    frontMatterEditingService.render(draft: draft, profile: activeProfile)
  }

  var editorDocumentParts: MarkdownFrontMatterDocumentParts? {
    frontMatterEditingService.splitDocument(editorDocument, profile: activeProfile)
  }

  var editorDocumentBodyOffset: Int {
    editorDocumentBodyOffsetCache
  }

  func receiveEditorStatistics(
    _ statistics: MarkdownEditorStatistics,
    for draftID: UUID
  ) {
    // The AppKit coordinator can finish a delayed statistics delivery while a
    // different draft is being installed. The representable is draft-keyed,
    // and this second check keeps that delivery out of the status bar state
    // if it no longer belongs to the visible draft.
    guard draft.id == draftID else { return }
    editorStatisticsState.update(statistics)
  }

  var commandActions: MarkdownEditorCommandActions {
    MarkdownEditorCommandActions(
      draftID: draft.id,
      canRewriteSelection: !selectedText(in: editorBody).trimmedForPublishing.isEmpty,
      canUseFindReplace: canUseFindReplace,
      showFindReplace: showFindReplace,
      showKeyboardShortcuts: {
        isShortcutHelpPresented = true
      },
      showSnippets: {
        isSnippetLibraryPresented = true
      },
      findPrevious: findPrevious,
      findNext: findNext,
      replaceCurrentOrNext: replaceCurrentOrNext,
      replaceAll: replaceAll,
      applyFormatting: applyMarkdownFormatting,
      applyAdvancedFormatting: applyMenuAdvancedMarkdownFormatting,
      applyLineEditing: applyMarkdownLineEditing,
      applyTableEditing: applyMarkdownTableEditing,
      insertTable: insertTable,
      formatChineseTypography: applyMenuChineseTypography,
      toggleSectionFold: toggleCurrentSectionFold,
      insertImages: {
        let requestedDraftID = draft.id
        Task {
          let urls = await ImageSelectionPanel.chooseImages()
          guard draft.id == requestedDraftID, !urls.isEmpty else { return }
          insertImageReferences(urls)
        }
      },
      runPreflight: runPreflightForCurrentDraft,
      rewriteSelection: rewriteSelectedText,
      openAIAssistant: showAIContextInspector,
      copyAIPrompt: pasteAIPromptToClipboard,
      openExternalBrowserPreview: {
        externalBrowserPreviewCoordinator.openCurrentArticle(for: draft.id)
      },
      printDocument: {
        performMarkdownDocumentExport(.print)
      },
      saveDocument: saveCurrentEditorDocument,
      exportDocument: performMarkdownDocumentExport,
      copyForWeChatAndZhihu: copyForWeChatAndZhihu,
      isSplitPreviewPresented: isSplitPreviewPresented,
      toggleSplitPreview: toggleSplitPreview
    )
  }

  var canUseFindReplace: Bool {
    guard !findQuery.isEmpty else { return false }
    guard !findMatchRefreshCoordinator.isPending else { return false }
    guard !editorSessionState.findReplacePlanningCoordinator.isPending else { return false }
    guard currentFindScopeRange != nil else { return false }
    return findMatchSnapshot.errorMessage == nil
  }

  var hasUsableFindSelectionScope: Bool {
    findScopeSnapshot?.hasMatchingRevision(
      for: draft.id,
      bodyRevision: editorBodyRevision,
      body: editorBody
    ) == true
  }

  var currentFindScopeRange: NSRange? {
    MarkdownFindReplaceScopePlanner.scopeRange(
      scope: findScope,
      snapshot: findScopeSnapshot,
      draftID: draft.id,
      bodyRevision: editorBodyRevision,
      body: editorBody
    )
  }

  var findScopeStatus: String? {
    guard findScope == .selection, !hasUsableFindSelectionScope else { return nil }
    return String(localized: "选区已变化，请重新打开查找")
  }

  func freezeFindSelectionScope() {
    let source = editorBody as NSString
    let range = selectedRange
    guard
      range.location >= 0,
      range.length > 0,
      NSMaxRange(range) <= source.length
    else {
      findScopeSnapshot = nil
      if findScope == .selection { findScope = .body }
      return
    }
    findScopeSnapshot = MarkdownFindScopeSnapshot(
      draftID: draft.id,
      bodyRevision: editorBodyRevision,
      range: range,
      selectedText: source.substring(with: range)
    )
  }

  func updateEditorScrollPosition(_ position: MarkdownScrollSyncPosition) {
    if isSplitPreviewPresented, isSplitPreviewScrollSyncEnabled {
      editorSessionState.splitPreviewController.applyEditorScroll(
        MarkdownScrollSyncUpdate(
          source: .editor,
          progress: position.progress,
          sourceLine: position.sourceLine
        )
      )
    }
    onPeerScrollPositionChanged?(position)
    let normalizedProgress = position.progress
    let equalityTolerance = 0.001
    guard abs(editorScrollProgress - normalizedProgress) >= equalityTolerance else { return }
    editorScrollProgress = normalizedProgress
    saveCurrentEditorSession()
  }

  func restoreEditorSession(for draftID: UUID) {
    editorSessionSaveCoordinator.activate(for: draftID)
    let recoveryOwnerID = frontMatterRecoveryOwnerID
    let bodyUTF16Count = (editorBody as NSString).length
    MarkdownFrontMatterRecoveryWindowRegistry.shared.register(
      recoveryOwnerID, composerID: sceneCommandOwnerID)
    let editorSession = store.claimInvalidFrontMatterRecovery(
      for: draftID,
      windowID: recoveryOwnerID,
      activeWindowIDs: MarkdownFrontMatterRecoveryWindowRegistry.shared.activeOwners
    )
    .normalized(bodyUTF16Count: bodyUTF16Count)

    selectedRange = editorSession.selectedRange(bodyUTF16Count: bodyUTF16Count)
    isFindReplacePresented = editorSession.isFindReplacePresented
    findQuery = editorSession.findQuery
    replacementText = editorSession.replacementText
    isFindCaseSensitive = editorSession.isFindCaseSensitive
    isFindWholeWord = editorSession.isFindWholeWord
    isFindRegularExpression = editorSession.isFindRegularExpression
    findScope = .body
    findScopeSnapshot = nil
    pendingFindReplacePreview = nil
    collapsedOutlineItemIDs = []
    foldedBodyHeadingLocations = []
    editorScrollProgress = editorSession.editorScrollProgress
    editorScrollRestorationUpdate = MarkdownScrollSyncUpdate(
      source: .editor,
      progress: editorSession.editorScrollProgress
    )
    restoreInvalidFrontMatterDocument(
      editorSession.invalidFrontMatterDocument,
      baseBodyMarkdown: editorSession.invalidFrontMatterBaseBodyMarkdown,
      baseBodyRevision: editorSession.invalidFrontMatterBaseBodyRevision,
      baseMetadataRevision: editorSession.invalidFrontMatterBaseMetadataRevision
    )
    findReplaceMessage =
      findQuery.isEmpty && isFindReplacePresented
      ? "输入查找内容。"
      : ""
    refreshFindMatchSnapshot()
    refreshMarkdownCursorContextSnapshot()
  }

  func currentEditorSessionState() -> MarkdownEditorSessionState {
    MarkdownEditorSessionState(
      selectedRange: selectedRange,
      editorScrollProgress: editorScrollProgress,
      isFindReplacePresented: isFindReplacePresented,
      findQuery: findQuery,
      replacementText: replacementText,
      isFindCaseSensitive: isFindCaseSensitive,
      isFindWholeWord: isFindWholeWord,
      isFindRegularExpression: isFindRegularExpression,
      invalidFrontMatterDocument: frontMatterIssue == nil ? nil : editorDocument,
      invalidFrontMatterBaseBodyMarkdown: frontMatterIssue == nil
        ? nil
        : (editorSessionState.invalidFrontMatterBaseBodyMarkdown ?? editorBody),
      invalidFrontMatterBaseBodyRevision: frontMatterIssue == nil
        ? nil
        : (editorSessionState.invalidFrontMatterBaseBodyRevision ?? editorBodyRevision),
      invalidFrontMatterBaseMetadataRevision: frontMatterIssue == nil
        ? nil
        : editorSessionState.invalidFrontMatterBaseMetadataRevision,
      invalidFrontMatterRecoveryOwnerWindowID: frontMatterIssue == nil
        ? nil : frontMatterRecoveryOwnerID
    )
  }

  /// Keep a quick-inspection copy before installing the accepted buffer. The
  /// independent workbench draft is created by the editor's staging request.
  func preserveRejectedEditorBody(
    _ body: String,
    baseRevision: UInt64,
    currentRevision: UInt64,
    recovery: DraftBodyConflictRecovery?
  ) {
    editorSessionState.retainRejectedBodyEdit(
      body, draftID: draft.id,
      windowID: workspaceWindowSession?.windowID ?? frontMatterRecoveryOwnerID,
      baseRevision: baseRevision, currentRevision: currentRevision,
      recoveryDraftID: recovery?.draftID, isPersisted: recovery?.isPersisted == true
    )
    selectionActionMessage =
      recovery?.isPersisted == true
      ? String(localized: "另一窗口已更新正文。你的修改已存入“仅本地草稿”。")
      : String(localized: "另一窗口已更新正文。请重试保存恢复副本或复制正文。")
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
  }

  func restoreInvalidFrontMatterDocument(
    _ recoveredDocument: String?,
    baseBodyMarkdown: String? = nil,
    baseBodyRevision: UInt64? = nil,
    baseMetadataRevision: UInt64? = nil
  ) {
    guard let recoveredDocument, !recoveredDocument.isEmpty else { return }
    editorSessionState.invalidFrontMatterBaseBodyMarkdown = baseBodyMarkdown ?? editorBody
    editorSessionState.invalidFrontMatterBaseBodyRevision = baseBodyRevision ?? editorBodyRevision
    editorSessionState.invalidFrontMatterBaseMetadataRevision = baseMetadataRevision
    guard recoveredDocument != editorDocument else { return }
    let previousDocument = editorDocument
    editorDocument = recoveredDocument
    applyEditorDocument(from: previousDocument, to: recoveredDocument)
    selectionActionMessage = String(
      localized: "已恢复上次未保存的 Front Matter 原文，请修正后再切换文章。"
    )
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
  }

  func commitEditorDocumentForTermination(from previousDocument: String, to document: String) {
    applyEditorDocument(from: previousDocument, to: document)
    flushEditorSessionSave(for: draft.id)
  }

  func saveCurrentEditorSession() {
    let draftID = draft.id
    guard editorSessionSaveCoordinator.draftID == draftID else { return }
    editorSessionSaveCoordinator.schedule(
      for: draftID,
      commit: editorSessionPersistenceAction(for: draftID)
    )
  }

  func flushEditorSessionSave(for draftID: UUID) {
    editorSessionSaveCoordinator.flush(for: draftID, visibleDraftID: draft.id) {
      editorSessionPersistenceAction(for: draftID)
    }
  }

  func persistEditorSession(for draftID: UUID) {
    guard editorSessionSaveCoordinator.draftID == draftID, draft.id == draftID else { return }
    editorSessionPersistenceAction(for: draftID)()
  }

  private func editorSessionPersistenceAction(for draftID: UUID) -> () -> Void {
    let recoveryOwnerID = frontMatterRecoveryOwnerID
    MarkdownFrontMatterRecoveryWindowRegistry.shared.register(
      recoveryOwnerID, composerID: sceneCommandOwnerID)
    let state = currentEditorSessionState()
    let bodyUTF16Count = (editorBody as NSString).length
    let store = store
    editorSessionState.invalidFrontMatterBaseBodyMarkdown =
      state.invalidFrontMatterBaseBodyMarkdown
    editorSessionState.invalidFrontMatterBaseBodyRevision =
      state.invalidFrontMatterBaseBodyRevision
    editorSessionState.invalidFrontMatterBaseMetadataRevision =
      state.invalidFrontMatterBaseMetadataRevision
    return {
      store.updateMarkdownEditorSessionState(
        state,
        for: draftID,
        bodyUTF16Count: bodyUTF16Count,
        windowID: recoveryOwnerID
      )
    }
  }

  var findOptions: MarkdownFindOptions {
    MarkdownFindOptions(
      caseSensitive: isFindCaseSensitive,
      wholeWord: isFindWholeWord,
      usesRegularExpression: isFindRegularExpression
    )
  }

  var findMatchStatus: String {
    guard !findQuery.isEmpty else { return "0/0" }
    guard !findMatchRefreshCoordinator.isPending else { return "…/…" }
    guard findMatchSnapshot.errorMessage == nil else {
      return "—/—"
    }
    let position = findMatchSnapshot.position(selectedRange: selectedRange)
    return "\(position.currentNumber ?? 0)/\(position.total)"
  }

  var findReplaceFeedbackMessage: String {
    if let findScopeStatus { return findScopeStatus }
    guard !findQuery.isEmpty else { return findReplaceMessage }
    if findMatchRefreshCoordinator.isPending {
      return String(localized: "正在搜索…")
    }
    return findMatchSnapshot.errorMessage ?? findReplaceMessage
  }

  func refreshFindMatchSnapshot() {
    let text = editorBody
    let query = findQuery
    guard !query.isEmpty else {
      if findMatchRefreshCoordinator.isPending { cancelFindMatchRefresh() }
      if findMatchSnapshot != .empty { findMatchSnapshot = .empty }
      return
    }
    let options = findOptions
    let bodyRevision = editorBodyRevision
    let session = editorSessionState
    guard let scopeRange = currentFindScopeRange else {
      findMatchSnapshot = .empty
      return
    }

    // A new request invalidates the previous snapshot immediately. This keeps
    // find-next/replace from acting on a result for an older body or query
    // while the replacement scan is running in the background.
    findMatchSnapshot = .empty
    findMatchRefreshCoordinator.schedule(
      text: findScope == .body ? text : (text as NSString).substring(with: scopeRange),
      query: query,
      options: options
    ) { [weak session] result in
      guard let session else { return }
      guard session.editorBody == text,
        session.editorBodyRevision == bodyRevision,
        session.findQuery == query,
        MarkdownFindOptions(
          caseSensitive: session.isFindCaseSensitive,
          wholeWord: session.isFindWholeWord,
          usesRegularExpression: session.isFindRegularExpression
        ) == options
      else {
        return
      }
      guard
        MarkdownFindReplaceScopePlanner.scopeRange(
          scope: session.findScope,
          snapshot: session.findScopeSnapshot,
          draftID: draft.id,
          bodyRevision: bodyRevision,
          body: text
        ) == scopeRange
      else {
        return
      }
      session.findMatchSnapshot = MarkdownFindMatchSnapshot(
        ranges: result.ranges.map {
          NSRange(location: scopeRange.location + $0.location, length: $0.length)
        },
        errorMessage: result.errorMessage
      )
    }
  }

  func cancelFindMatchRefresh() {
    findMatchRefreshCoordinator.cancel()
  }
}

extension MacMarkdownComposerView {
  func saveCurrentEditorDocument() {
    editorSessionSaveCoordinator.cancelExplicitSave()
    guard editorSessionState.commandTarget.flushPendingWrites(for: draft.id) else {
      reportExplicitSave(String(localized: "请先完成当前输入，再保存文章。"))
      return
    }
    flushEditorSessionSave(for: draft.id)
    guard frontMatterIssue == nil else {
      // Keep the invalid source in the existing recovery state. Never report
      // a successful article save for the last valid parsed document.
      reportExplicitSave(String(localized: "文章信息格式有误，请修正后再保存。当前原文仍保留在编辑器中。"))
      return
    }

    let draftID = draft.id
    guard let checkpoint = editorSessionState.commandTarget.saveCheckpoint(for: draftID) else {
      return
    }
    let savedBody = editorBody
    let savedCaret = selectedRange.location
    let savedSite = store.activeProfileID
    editorSessionSaveCoordinator.saveExplicitly(for: draftID) {
      await store.saveDraft(draftID: draftID)
    } completion: { succeeded in
      guard editorSessionState.commandTarget.saveCheckpoint(for: draftID) == checkpoint else {
        return
      }
      if succeeded, store.activeProfileID == savedSite {
        store.makeBrowserWorkbenchSession().recordNativeHandoff(
          draftID: draftID, body: savedBody, caret: savedCaret)
      }
      let status = WorkbenchMarkdownEditorSaveStatusFeatureFacade(store: store, draftID: draftID)
      let message =
        succeeded
        ? String(localized: "当前文章已保存。")
        : status.saveFailure?.message
          ?? String(localized: "当前文章尚未保存完成，请检查保存状态后重试。")
      reportExplicitSave(message)
    }
  }

  private func reportExplicitSave(_ message: String) {
    selectionActionMessage = message
    EditorAccessibilityAnnouncementCenter.announce(message, priority: .high)
  }
}

extension MacMarkdownComposerView {
  func restoreEditorAfterMount() async {
    // Editor restoration updates shared selection and presentation state.
    // Do it after the mounting transaction so ObservableObject publishers
    // never fire while SwiftUI is still installing focused values.
    await MainRunLoopUpdateDeferral.waitForNextDefaultModeCycle()
    guard !Task.isCancelled else { return }
    syncEditorBodyFromStore()
    restoreEditorSession(for: draft.id)
    syncActiveEditorSelection()
    refreshMarkdownCursorContextSnapshot()
    applyEditorFocusRequest()
    scheduleMarkdownAnalysis(isAutomatic: true)
  }
}
