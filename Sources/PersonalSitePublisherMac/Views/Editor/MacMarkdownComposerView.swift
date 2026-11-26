import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct MacMarkdownComposerView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Environment(\.colorScheme) var colorScheme
  @Binding var draft: ArticleDraft
  let store: WorkbenchStore
  let bindingFlushClock: any Clock<Duration>
  let richTextCopyPasteboard: NSPasteboard
  let isActiveEditorPane: Bool
  let onActivateEditorPane: (() -> Void)?
  let onPeerScrollPositionChanged: ((MarkdownScrollSyncPosition) -> Void)?
  let onCommandTargetReady: ((MarkdownEditorCommandTarget) -> Void)?
  let aiActions: WorkbenchAIFeatureFacade
  @ObservedObject var inlineAIReviewState: AIInlineStructuredEditReviewState
  @Environment(\.aiChatWorkspaceCommandAction) var aiChatWorkspaceCommandAction
  @Environment(\.accessibilityReduceMotion) var accessibilityReduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var accessibilityVoiceOverEnabled
  @Environment(\.workspaceWindowSession) var workspaceWindowSession
  @Environment(\.workspaceWindowIsKey) var workspaceWindowIsKey
  @Environment(\.workspaceInspectorShowsArticleInfo) private var isInspectorShowingArticleInfo
  @EnvironmentObject var sceneCommandRouter: WorkspaceSceneCommandRouter
  @StateObject var editorState: WorkbenchMarkdownEditorFeatureFacade
  @StateObject var editorSessionState: MarkdownComposerEditorSessionState
  @StateObject var externalBrowserPreviewCoordinator: ExternalBrowserPreviewCoordinator
  /// Stored as reference state rather than an observed object so delayed
  /// whole-document statistics invalidate only the formatting toolbar that
  /// observes this model, not the complete composer hierarchy.
  @State var editorStatisticsState = MarkdownComposerStatisticsState()
  @StateObject var zenModeController = ZenModeController()
  @StateObject var articleInfoAssist = ArticleInfoAssistController()
  @SceneStorage("workspace.focusMode") var isFocusModeActive = false
  @State var attachmentState = MarkdownComposerAttachmentState()
  @State var selectionActionState = MarkdownComposerSelectionActionState()
  @State var selectionBubblePresentationState = MarkdownSelectionBubblePresentationState()
  @State var presentationState = MarkdownComposerPresentationState()
  @State var analysisState = MarkdownComposerAnalysisState()
  @State var editorDocumentBodyOffsetCache: Int
  @State var markdownSSGDerivedData = MarkdownComposerSSGDerivedData.empty
  @State var editorSessionSaveCoordinator: MacMarkdownEditorSessionSaveCoordinator
  @State var pendingInlineStructuredEditApplyRequestID: UUID?
  /// Set when a publish check asks to fix the title; the editor header owns it.
  @State var titleFocusRequestID: UUID?
  @State var editorColumnGeometry: MarkdownEditorColumnGeometry?
  @State var duplicateTitleWarningResolution: MarkdownDuplicateTitleWarningResolution?
  @State var pendingFindReplacement: MarkdownPendingFindReplacement?
  @State var pendingDuplicateTitleRemoval: MarkdownDuplicateTitleRemovalSnapshot?
  @State var pendingAttachmentInsertion: MarkdownPendingAttachmentInsertion?
  @State var pendingOutlineEdit: MarkdownPendingOutlineEdit?
  @StateObject var findMatchRefreshCoordinator = MarkdownFindMatchRefreshCoordinator()
  @State var markdownAnalysisTaskIsAutomatic = false
  @State var sceneCommandOwnerID = UUID()
  @AppStorage(MarkdownEditorComfortPreferences.fontSizeKey)
  var editorFontSize = MarkdownEditorComfortConfiguration.defaultFontSize
  @AppStorage(MarkdownEditorComfortPreferences.liveBlockPreviewsEnabledKey)
  var liveBlockPreviewsEnabled = false
  @AppStorage(MarkdownEditorComfortPreferences.lineSpacingKey)
  var editorLineSpacing = MarkdownEditorComfortConfiguration.defaultLineSpacing
  @AppStorage(MarkdownEditorComfortPreferences.bodyWidthKey)
  var editorBodyWidth = MarkdownEditorComfortConfiguration.defaultBodyWidth
  @AppStorage(MarkdownEditorComfortPreferences.bodyFontStyleKey)
  var editorBodyFontStyleRawValue = MarkdownEditorBodyFontStyle.defaultStyle.rawValue
  @AppStorage(MarkdownEditorComfortPreferences.spellCheckEnabledKey)
  var isEditorSpellCheckEnabled = MarkdownEditorComfortConfiguration.defaultSpellCheckEnabled
  @AppStorage(MarkdownEditorComfortPreferences.paragraphFocusEnabledKey)
  var isParagraphFocusEnabled = MarkdownEditorComfortPreferences.initialParagraphFocusEnabled()
  @AppStorage(MarkdownEditorComfortPreferences.warmPaperBackgroundEnabledKey)
  var isWarmPaperBackgroundEnabled = MarkdownEditorComfortConfiguration
    .defaultWarmPaperBackgroundEnabled
  @AppStorage(MarkdownEditorComfortPreferences.automaticPairingEnabledKey)
  var isAutomaticPairingEnabled = MarkdownEditorComfortConfiguration.defaultAutomaticPairingEnabled
  @AppStorage(MarkdownEditorComfortPreferences.realtimeAnalysisEnabledKey)
  var isRealtimeAnalysisEnabled = MarkdownEditorComfortConfiguration
    .defaultRealtimeAnalysisEnabled
  @AppStorage("workspace.markdownOutlinePinned") var isOutlinePinned = false
  @AppStorage("workspace.markdownCompactHeader") var isCompactEditorHeaderEnabled = false
  @AppStorage("workspace.markdownSplitPreviewScrollSync") var isSplitPreviewScrollSyncEnabled = true
  @State var isSplitPreviewPresented: Bool
  @State var slashCommandQuery: String? = nil
  @State var isSlashMenuPresented: Bool = false
  @State var slashCommandSelectedIndex = 0
  @State var completionPopoverSelectedIndex = 0
  @State var dismissedCompletionTriggerLocation: Int? = nil
  @State var pendingSlashAIRequest: (requestID: UUID, draftID: UUID)?
  @State var contextualPopoverAnchor: MarkdownContextualPopoverAnchor?
  @State private var isDiscardInvalidFrontMatterConfirmationPresented = false
  @State private var isRejectedBodyEditPresented = false
  @State var isArticleInformationExpanded = false
  let findReplaceService = MarkdownFindReplaceService()
  let outlineService = MarkdownOutlineService()
  let markdownAnalysisService = MarkdownEditorAnalysisService()
  let imageMetadataEditingService = ImageMetadataEditingService()
  let frontMatterEditingService = MarkdownFrontMatterEditingService()
  let selectionEditingService = MarkdownComposerSelectionEditingService()
  init(
    draft: Binding<ArticleDraft>,
    store: WorkbenchStore,
    bindingFlushClock: any Clock<Duration> = ContinuousClock(),
    editorSessionState: MarkdownComposerEditorSessionState? = nil,
    richTextCopyPasteboard: NSPasteboard = .general,
    isActiveEditorPane: Bool = true,
    initialSplitPreviewPresented: Bool? = nil,
    onActivateEditorPane: (() -> Void)? = nil,
    onPeerScrollPositionChanged: ((MarkdownScrollSyncPosition) -> Void)? = nil,
    onCommandTargetReady: ((MarkdownEditorCommandTarget) -> Void)? = nil
  ) {
    _draft = draft
    self.isActiveEditorPane = isActiveEditorPane
    self.onActivateEditorPane = onActivateEditorPane
    self.onPeerScrollPositionChanged = onPeerScrollPositionChanged
    self.onCommandTargetReady = onCommandTargetReady
    _isSplitPreviewPresented = State(
      initialValue: initialSplitPreviewPresented
        ?? (isActiveEditorPane
          ? UserDefaults.standard.bool(forKey: Self.splitPreviewDefaultEnabledKey)
          : false)
    )
    let initialDraft = draft.wrappedValue
    let draftID = initialDraft.id
    let initialBuffer = store.draftBodyEditorBuffer(for: draftID)
    let initialDocument = MarkdownFrontMatterEditingService().renderDocument(
      draft: initialDraft,
      profile: store.profile(for: initialDraft),
      bodyMarkdown: initialBuffer.bodyMarkdown
    )
    let initialBodyOffset =
      (initialDocument as NSString).length
      - (initialBuffer.bodyMarkdown as NSString).length
    _editorDocumentBodyOffsetCache = State(initialValue: initialBodyOffset)
    _editorSessionSaveCoordinator = State(
      initialValue: MacMarkdownEditorSessionSaveCoordinator(draftID: draftID)
    )
    _editorSessionState = StateObject(
      wrappedValue: editorSessionState
        ?? Self.makeInitialEditorSessionState(draft: initialDraft, store: store)
    )
    self.store = store
    self.bindingFlushClock = bindingFlushClock
    self.richTextCopyPasteboard = richTextCopyPasteboard
    aiActions = store.ai
    _inlineAIReviewState = ObservedObject(
      wrappedValue: store.ai.inlineStructuredEditReviewState
    )
    _editorState = StateObject(
      wrappedValue: WorkbenchMarkdownEditorFeatureFacade(store: store, draftID: draftID)
    )
    _externalBrowserPreviewCoordinator = StateObject(
      wrappedValue: ExternalBrowserPreviewCoordinator(store: store)
    )
  }

  private var editorWorkspaceLifecycle: some View {
    VStack(spacing: 0) {
      if !isCompactEditorHeaderEnabled || !isArticleInformationFolded || titleFocusRequestID != nil
      {
        editorTitleArea
          .opacity(zenModeController.toolbarOpacity)
          .onHover { zenModeController.updateHovered($0) }
        if isArticleInformationFolded && !isInspectorShowingArticleInfo { metadataPills }
        Divider()
      }
      editorNotices
      if editorSessionState.rejectedBodyEdit != nil {
        HStack {
          Button("查看未采用的修改") {
            isRejectedBodyEditPresented = true
          }
          .accessibilityIdentifier("markdown-rejected-body-view")
          Spacer()
        }
        .font(.workbenchMetadata)
        .padding(.horizontal, WorkbenchSpacing.card)
        .padding(.vertical, WorkbenchSpacing.icon)
      }
      if isFindReplacePresented {
        FindReplaceBar(
          findQuery: $editorSessionState.findQuery,
          replacementText: $editorSessionState.replacementText,
          isFindCaseSensitive: $editorSessionState.isFindCaseSensitive,
          isFindWholeWord: $editorSessionState.isFindWholeWord,
          isFindRegularExpression: $editorSessionState.isFindRegularExpression,
          canUseFindReplace: canUseFindReplace,
          findScope: findScope,
          canUseSelectionScope: hasUsableFindSelectionScope,
          findScopeStatus: findScopeStatus,
          findMatchStatus: findMatchStatus,
          findReplaceMessage: findReplaceFeedbackMessage,
          onSetScope: setFindScope,
          onFindPrevious: findPrevious,
          onFindNext: findNext,
          onReplaceCurrentOrNext: replaceCurrentOrNext,
          onReplaceAll: replaceAll,
          onDismiss: {
            isFindReplacePresented = false
            discardPendingFindReplacePreview()
          }
        )
        Divider()
      }
      MacMarkdownEditorToolbar(
        isFocusModeActive: $isFocusModeActive,
        store: store,
        draftID: draft.id,
        commandTarget: editorSessionState.commandTarget,
        liveEditingController: editorSessionState.liveEditingController,
        columnGeometry: editorColumnGeometry,
        isSelectionAIActionRunning: isSelectionAIActionRunning,
        actions: markdownEditorToolbarActions,
        formattingToolbar: integratedFormattingToolbar
      )
      .opacity(zenModeController.toolbarOpacity)
      .onHover { isHovered in
        zenModeController.updateHovered(isHovered)
      }
      .environmentObject(zenModeController)
      Divider()
      editorOverlaySurface
    }
    .sheet(isPresented: $isRejectedBodyEditPresented) {
      rejectedBodyEditSheet
    }
    .sheet(item: $editorSessionState.pendingFindReplacePreview) { preview in
      MarkdownFindReplacePreviewSheet(
        preview: preview,
        onConfirm: applyPendingFindReplacePreview,
        onCancel: discardPendingFindReplacePreview
      )
    }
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
      cancelInlineGhostText()
    }
    .onChange(of: editorBody) { _, _ in
      aiActions.invalidateInlineStructuredEditReviewIfStale(for: draft, body: editorBody)
      cancelInlineGhostText()
      zenModeController.handleTypingActivity()
      checkSlashCommandTrigger()
      refreshMarkdownCursorContextSnapshot()
      syncCompletionPopoverDismissalState()
      pendingFindReplacePreview = nil
    }
  }

  private var editorWorkspaceDocumentLifecycle: some View {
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
      .onChange(of: findQuery) { _, _ in
        editorSessionState.findReplacePlanningCoordinator.cancel()
        findReplaceMessage = ""
        refreshFindMatchSnapshot()
        saveCurrentEditorSession()
      }
      .onChange(of: findOptions) { _, _ in
        editorSessionState.findReplacePlanningCoordinator.cancel()
        findReplaceMessage = ""
        refreshFindMatchSnapshot()
        saveCurrentEditorSession()
      }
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
        pendingFindReplacePreview = nil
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
  var body: some View {
    editorWorkspaceDocumentLifecycle
      .onAppear {
        configureSplitPreviewCallbacks()
        onCommandTargetReady?(editorSessionState.commandTarget)
        syncFocusToolbarVisibility()
        zenModeController.refreshAccessibilityState(
          voiceOverEnabled: accessibilityVoiceOverEnabled,
          reduceMotionEnabled: accessibilityReduceMotion
        )
      }
      .onChange(of: isFocusModeActive) { _, _ in
        syncFocusToolbarVisibility()
      }
      .onChange(of: accessibilityReduceMotion) { _, shouldReduceMotion in
        zenModeController.refreshAccessibilityState(
          voiceOverEnabled: accessibilityVoiceOverEnabled,
          reduceMotionEnabled: shouldReduceMotion
        )
      }
      .onChange(of: accessibilityVoiceOverEnabled) { _, isVoiceOverEnabled in
        zenModeController.refreshAccessibilityState(
          voiceOverEnabled: isVoiceOverEnabled,
          reduceMotionEnabled: accessibilityReduceMotion
        )
      }
      .task(id: markdownSSGDerivedDataKey) {
        await refreshMarkdownSSGDerivedData(for: markdownSSGDerivedDataKey)
      }
      .sheet(isPresented: $presentationState.isShortcutHelpPresented) {
        MarkdownShortcutHelpPanel()
      }
      .sheet(isPresented: $presentationState.isInternalLinkPickerPresented) {
        MarkdownInternalLinkPicker(
          draft: previewDraft,
          drafts: editorState.drafts,
          profile: editorState.profile(for: previewDraft),
          selectedText: selectedText(in: editorBody),
          onInsert: insertInternalLink,
          onOpenBacklink: { draftID in
            if let session = workspaceWindowSession {
              session.openDraftInTab(draftID, pinned: false) { section, activeID in
                store.selectSection(section)
                _ = store.activateDraftSelectionContext(activeID)
              }
            } else {
              _ = store.focusDraft(draftID, section: .writing)
            }
          },
          onInsertExternalLink: {
            applyMarkdownFormatting(.link)
          }
        )
      }
      .sheet(isPresented: $presentationState.isDiagnosticsPresented) {
        MarkdownDiagnosticsPanel(
          diagnostics: inlineDiagnostics,
          onSelect: selectDiagnostic,
          onQuickFix: applyDiagnosticQuickFix
        )
      }
      .sheet(isPresented: $presentationState.isSnippetLibraryPresented) {
        MarkdownSnippetLibraryPanel(
          draft: previewDraft,
          siteProfile: editorState.profile(for: previewDraft),
          siteName: editorState.profile(for: previewDraft).name,
          storedCustomSnippets: store.customMarkdownSnippets,
          onInsert: insertSnippet,
          onSaveCustomSnippet: store.saveCustomMarkdownSnippet,
          onDeleteCustomSnippet: { snippet in
            store.deleteCustomMarkdownSnippet(
              id: snippet.id,
              siteProfileID: previewDraft.siteProfileID
            )
          }
        )
      }
      .sheet(
        isPresented: $presentationState.isAITemplateLibraryPresented,
        onDismiss: handleAITemplateLibraryDismiss
      ) {
        aiTemplateLibrary
      }
      .background(articleInfoAssistHost)
      .onDisappear(perform: handleComposerDisappear)
  }

  var markdownEditor: some View {
    VStack(spacing: 0) {
      let reviewPresentation = inlineStructuredEditReviewPresentation
      let statisticsDraftID = draft.id
      ZStack {
        MacMarkdownTextView(
          text: Binding(
            get: { editorSessionState.editorDocument },
            set: { value in
              guard editorSessionSaveCoordinator.draftID == statisticsDraftID,
                draft.id == statisticsDraftID
              else { return }
              editorSessionState.editorDocument = value
            }
          ),
          bodyMarkdown: editorBody,
          bodyUTF16Offset: editorDocumentBodyOffset,
          allowsLiveBodyChanges: frontMatterIssue == nil,
          isFrontMatterFolded: isArticleInformationFolded,
          foldedBodyHeadingLocations: foldedBodyHeadingLocations,
          onAutoUnfoldBodyHeadingLocations: { unfolded in
            foldedBodyHeadingLocations.subtract(unfolded)
          },
          selectedRange: Binding(
            get: { editorSessionState.selectedRange },
            set: { value in
              guard editorSessionSaveCoordinator.draftID == statisticsDraftID,
                draft.id == statisticsDraftID
              else { return }
              editorSessionState.selectedRange = value
            }
          ),
          isFrontMatterSelection: Binding(
            get: { editorSessionState.isFrontMatterSelection },
            set: { value in
              guard editorSessionSaveCoordinator.draftID == statisticsDraftID,
                draft.id == statisticsDraftID
              else { return }
              editorSessionState.isFrontMatterSelection = value
            }
          ),
          comfortConfiguration: editorComfortConfiguration,
          diagnostics: inlineDiagnostics,
          attachments: draft.attachments,
          liveBlockPreviewsEnabled: liveBlockPreviewsEnabled,
          editRequest: editorEditRequest,
          focusRequest: markdownTextFocusRequest,
          inlineAIReviewPresentation: reviewPresentation?.textViewPresentation,
          ghostText: inlineGhostText,
          ssgSnippets: markdownSSGSnippets,
          reportsScrollSourceLine: (isSplitPreviewPresented && isSplitPreviewScrollSyncEnabled)
            || onPeerScrollPositionChanged != nil,
          scrollSyncUpdate: nil,
          scrollRestorationUpdate: editorScrollRestorationUpdate,
          bindingFlushClock: bindingFlushClock,
          commandTarget: editorSessionState.commandTarget,
          commandTargetDocumentID: draft.id,
          onColumnGeometryChange: { geometry in
            guard draft.id == statisticsDraftID, editorColumnGeometry != geometry else { return }
            editorColumnGeometry = geometry
          },
          onStatisticsChanged: { statistics in
            receiveEditorStatistics(statistics, for: statisticsDraftID)
          },
          onFileDropTargetChanged: { isImageDropTargeted = $0 },
          onPasteMessage: { message in
            selectionActionMessage = message
            EditorAccessibilityAnnouncementCenter.announce(message)
          },
          onEditRequestHandled: handleEditorEditRequestOutcome,
          onEditRequestWillApply: articleInformationEditAdmission,
          onGhostTextAccepted: { _ in
            acceptInlineGhostText()
          },
          onGhostTextDismissed: {
            dismissInlineGhostText()
          },
          onInlineAICompletionRequested: {
            requestInlineGhostText()
          },
          onSSGSnippetShortcut: { candidate in
            handleAutomaticSSGSnippetShortcut(candidate)
          },
          onSlashCommandKey: { key, applier in
            handleSlashCommandKey(key, applier: applier)
          },
          onLiveBodyChange: { previousBody, updatedBody in
            handleLiveEditorBodyChange(from: previousBody, to: updatedBody)
          },
          onDocumentTextCommitted: { previousDocument, updatedDocument in
            guard editorSessionSaveCoordinator.draftID == statisticsDraftID,
              draft.id == statisticsDraftID
            else { return }
            commitEditorDocumentForTermination(from: previousDocument, to: updatedDocument)
          },
          onTerminationSessionFlush: {
            flushEditorSessionSave(for: statisticsDraftID)
          },
          onContextualAnchorChanged: { anchor in
            contextualPopoverAnchor = anchor
          },
          imageToolsContent: { target in
            AnyView(
              InlineImageToolsView(
                target: target, draftID: statisticsDraftID, store: store,
                commandTarget: editorSessionState.commandTarget))
          },
          onScrollPositionChanged: { position in
            updateEditorScrollPosition(position)
          },
          onDroppedFiles: { urls in
            insertImageReferences(
              urls,
              automaticallyConvertToWebP: true
            )
          },
          onDroppedMarkdown: { markdown, range, citation in
            insertKnowledgeMarkdown(markdown, at: range, citation: citation)
          }
        )
        // The coordinator owns delayed statistics tasks. Recreating it for a
        // different draft binds each callback to the correct draft identity
        // and cancels any pending delivery from the prior document.
        .id(statisticsDraftID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) { emptyBodyPlaceholder }

        if let reviewPresentation {
          EditorAIReviewBar(
            hunk: reviewPresentation.hunk,
            position: reviewPresentation.position,
            decision: reviewPresentation.decision,
            decisionSummary: reviewPresentation.session.decisionSummary,
            onPrevious: { aiActions.moveInlineStructuredEditHunk(by: -1, draftID: draft.id) },
            onNext: { aiActions.moveInlineStructuredEditHunk(by: 1, draftID: draft.id) },
            onAccept: {
              aiActions.setInlineStructuredEditDecision(
                .accepted, for: reviewPresentation.hunk.id, draftID: draft.id)
            },
            onReject: {
              aiActions.setInlineStructuredEditDecision(
                .rejected, for: reviewPresentation.hunk.id, draftID: draft.id)
            },
            onAcceptAll: {
              aiActions.setAllInlineStructuredEditDecisions(.accepted, draftID: draft.id)
            },
            onRejectAll: {
              aiActions.setAllInlineStructuredEditDecisions(.rejected, draftID: draft.id)
            },
            onApply: applyInlineStructuredEditReview,
            onExit: { aiActions.endInlineStructuredEditReview(for: draft.id) }
          )
          .padding(WorkbenchSpacing.card)
          .frame(maxWidth: 460, maxHeight: .infinity, alignment: .topTrailing)
        }

        if let frontMatterIssue {
          VStack(alignment: .leading, spacing: 7) {
            Label("Front Matter 尚未保存", systemImage: "exclamationmark.triangle.fill")
              .font(.workbenchBody.weight(.semibold))
              .foregroundStyle(WorkbenchTheme.warning)
            Text(frontMatterIssue.workbenchMessage)
              .font(.workbenchMetadata)
            Text("无效原文已写入本地恢复副本；修正格式前不会覆盖结构化文章信息。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
            HStack {
              Button("复制恢复原文") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(editorDocument, forType: .string)
                selectionActionMessage = String(localized: "已复制未保存的 Front Matter 文档。")
                EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
              }
              Button("放弃无效修改…", role: .destructive) {
                isDiscardInvalidFrontMatterConfirmationPresented = true
              }
            }
            .controlSize(.small)
          }
          .padding(WorkbenchSpacing.card)
          .frame(maxWidth: 390, alignment: .leading)
          .background(
            .regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          )
          .padding(WorkbenchSpacing.card)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("markdown-front-matter-invalid-banner")
          .confirmationDialog(
            "放弃未保存的 Front Matter 修改？",
            isPresented: $isDiscardInvalidFrontMatterConfirmationPresented,
            titleVisibility: .visible
          ) {
            Button("放弃并还原已保存版本", role: .destructive) {
              resetEditorDocumentFromDraft()
              saveCurrentEditorSession()
              selectionActionMessage = String(
                localized: "已放弃无效 Front Matter 修改并还原已保存版本。"
              )
              EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
            }
            Button("取消", role: .cancel) {}
          } message: {
            Text("此操作会删除本地恢复副本；正文草稿不受影响。")
          }
        }

        if selectionBubblePresentationState.shouldRender(for: editorSessionState.selectedRange) {
          if let placement = contextualPopoverPlacement(
            contentSize: CGSize(width: 376, height: 42),
            preferredEdge: .above
          ) {
            MarkdownFloatingBubbleToolbar(
              isSelectionAIActionRunning: isSelectionAIActionRunning,
              selectionAIActionAvailability: { kind in
                selectionAIActionAvailability(kind)
              },
              onApplyFormatting: applyMarkdownFormatting,
              onApplyAdvancedFormatting: applyAdvancedMarkdownFormatting,
              onPerformSelectionAIAction: performSelectionAIAction,
              onPerformConvergedSelectionAIAction: performConvergedSelectionAIAction,
              onShowSelectionTools: { showWritingContextPanel(.selectionTools) }
            )
            .frame(width: placement.frame.width, height: placement.frame.height)
            .position(x: placement.frame.midX, y: placement.frame.midY)
          }
        }

        if isImageDropTargeted {
          ZStack {
            workbenchAccentColor.opacity(0.10)
            VStack(spacing: 8) {
              Image(systemName: "photo.badge.plus")
                .font(.system(size: WorkbenchIconSize.hero, weight: .semibold))
              Text("拖入图片到当前文章")
                .font(.workbenchHeadline)
            }
            .foregroundStyle(.tint)
          }
          .overlay {
            RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
              .stroke(workbenchAccentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }

        slashAndCompletionPopoverOverlay
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      // Keep TextKit and its selection/slash overlays in one coordinate space.
      // With the native 16 pt inset, the folded body starts 32 pt below the
      // toolbar; this outer gutter remains visible while the document scrolls.
      .padding(.top, isArticleInformationFolded ? 16 : 0)
      .background(WorkbenchSurface.writingPaper(usesWarmPaper: isWarmPaperBackgroundEnabled))

      if !markdownSSGComponentOccurrences.isEmpty {
        Divider()
        MarkdownSSGComponentPreviewStrip(
          occurrences: markdownSSGComponentOccurrences,
          onSelect: focusSSGComponentOccurrence
        )
      }

      Divider()
      MacMarkdownEditorStatusBar(
        draft: $draft,
        store: store,
        statisticsState: editorStatisticsState,
        diagnosticCount: inlineDiagnostics.count,
        onShowDiagnostics: showDiagnostics,
        cursorPosition: markdownCursorPosition,
        fenceMatch: activeMarkdownFenceMatch,
        completion: markdownCursorCompletion,
        onJumpToLine: jumpToMarkdownLine,
        onJumpToCounterpartFence: jumpToCounterpartFence,
        onApplyCompletion: applyMarkdownCompletion,
        onInsertCompletionTrigger: insertMarkdownCompletionTrigger,
        onFormatChineseTypography: formatChineseTypography,
        onCopyForWeChatAndZhihu: copyForWeChatAndZhihu
      )
    }
    .background(WorkbenchSurface.writingPaper(usesWarmPaper: isWarmPaperBackgroundEnabled))
  }
}
