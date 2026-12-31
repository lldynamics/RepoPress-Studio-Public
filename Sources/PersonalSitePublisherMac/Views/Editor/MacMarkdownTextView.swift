import AppKit
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingMarkdownCore
import SwiftUI

struct MacMarkdownTextView: NSViewRepresentable {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Binding var text: String
  var bodyMarkdown: String
  var bodyUTF16Offset: Int
  var allowsLiveBodyChanges: Bool = true
  var isFrontMatterFolded: Bool = false
  var foldedBodyHeadingLocations: Set<Int> = []
  var onAutoUnfoldBodyHeadingLocations: (Set<Int>) -> Void = { _ in }
  @Binding var selectedRange: NSRange
  @Binding var isFrontMatterSelection: Bool
  var comfortConfiguration: MarkdownEditorComfortConfiguration
  var diagnostics: [MarkdownInlineDiagnostic]
  var attachments: [DraftAttachment]
  var liveBlockPreviewsEnabled = false
  var readOnlyNativePresentationEnabled =
    MarkdownTextKit2ReadOnlyPresentationPolicy.isEnabled
  var editRequest: MarkdownTextEditRequest?
  var focusRequest: MarkdownTextFocusRequest?
  var inlineAIReviewPresentation: MarkdownEditorInlineAIReviewPresentation? = nil
  var ghostText: String
  var ssgSnippets: [MarkdownSnippet]
  /// Normalized-progress consumers can disable exact source-line reporting.
  var reportsScrollSourceLine = true
  var scrollSyncUpdate: MarkdownScrollSyncUpdate?
  var scrollRestorationUpdate: MarkdownScrollSyncUpdate?
  var bindingFlushClock: any Clock<Duration> = ContinuousClock()
  var statisticsClock: any Clock<Duration> = ContinuousClock()
  var commandTarget: MarkdownEditorCommandTarget? = nil
  var commandTargetDocumentID: UUID? = nil
  var onColumnGeometryChange: (MarkdownEditorColumnGeometry) -> Void = { _ in }
  var onStatisticsChanged: (MarkdownEditorStatistics) -> Void
  var onFileDropTargetChanged: (Bool) -> Void
  var onPasteMessage: (String) -> Void
  var onEditRequestHandled: (MarkdownTextEditRequestOutcome) -> Void
  var onEditRequestWillApply: ((MarkdownTextEditRequest) -> Bool)? = nil
  var onGhostTextAccepted: (String) -> Void
  var onGhostTextDismissed: () -> Void
  var onInlineAICompletionRequested: () -> Void
  var onSSGSnippetShortcut: (MarkdownCompletionCandidate) -> Void
  var onSlashCommandKey: (MarkdownSlashCommandKey, MarkdownPopoverEditApplier) -> Bool = {
    _, _ in false
  }
  var onLiveBodyChange: (String, String) -> Void = { _, _ in }
  var onDocumentTextCommitted: (String, String) -> Void = { _, _ in }
  var onTerminationSessionFlush: () -> Void = {}
  var onContextualAnchorChanged: (MarkdownContextualPopoverAnchor?) -> Void = { _ in }
  var imageToolsContent: ((MarkdownInlineImageTarget) -> AnyView)? = nil
  var onScrollPositionChanged: (MarkdownScrollSyncPosition) -> Void
  var onDroppedFiles: ([URL]) -> Void
  var onDroppedMarkdown: (String, NSRange, KnowledgeCitation?) -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = MarkdownEditorScrollView()
    scrollView.contentView = MarkdownFrontMatterClipView()
    scrollView.foldedFrontMatterBodyOffset = isFrontMatterFolded ? bodyUTF16Offset : 0
    context.coordinator.isFrontMatterFolded = isFrontMatterFolded
    let editorBackgroundColor = WorkbenchWritingSurface.nsColor(
      usesWarmPaper: comfortConfiguration.warmPaperBackgroundEnabled
    )
    scrollView.preferredBodyWidth = CGFloat(comfortConfiguration.bodyWidth)
    scrollView.onColumnGeometryChange = onColumnGeometryChange
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = true
    scrollView.backgroundColor = editorBackgroundColor

    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(
        width: max(scrollView.contentSize.width, 1),
        height: CGFloat.greatestFiniteMagnitude
      )
    )
    precondition(
      textView.textLayoutManager != nil,
      "Markdown editor requires a TextKit 2 layout manager"
    )
    Self.configureEditorColumn(in: textView)
    Self.configureAccessibility(for: textView)
    textView.fileDropTargetChangedHandler = onFileDropTargetChanged
    configureInlineImageTools(on: textView, coordinator: context.coordinator)
    textView.fileDropHandler = { urls, dropRange in
      context.coordinator.handleDroppedFiles(urls, at: dropRange)
    }
    textView.knowledgeMarkdownDropHandler = { markdown, dropRange, citation in
      context.coordinator.handleDroppedMarkdown(markdown, at: dropRange, citation: citation)
    }
    textView.smartPasteHandler = { textView, pasteboard in
      context.coordinator.handlePaste(in: textView, pasteboard: pasteboard)
    }
    textView.markdownFormattingHandler = { textView, command in
      context.coordinator.handleFormatting(command, in: textView)
    }
    textView.markdownLineEditingHandler = { textView, command in
      context.coordinator.handleLineEditing(command, in: textView)
    }
    textView.markdownTableContextProvider = { textView in
      context.coordinator.tableContext(in: textView)
    }
    textView.markdownTableEditingHandler = { textView, command in
      context.coordinator.handleTableEditing(command, in: textView)
    }
    configureSlashCommandHandler(on: textView, coordinator: context.coordinator)
    textView.inlineAIRequestHandler = onInlineAICompletionRequested
    textView.partialGhostTextHandler = {
      [weak textView, weak coordinator = context.coordinator] unit in
      guard let textView, let coordinator else { return false }
      return coordinator.acceptGhostText(unit, in: textView)
    }
    let initialSelection =
      isFrontMatterSelection
      ? Self.clamped(selectedRange, length: (text as NSString).length)
      : documentRange(
        forBodyRange: selectedRange,
        bodyUTF16Offset: bodyUTF16Offset,
        documentLength: (text as NSString).length
      )
    Self.installSourceText(text, selectedRange: initialSelection, in: textView)
    // Install the delegate only after the represented text and selection are
    // synchronized. AppKit emits selection callbacks while assigning the
    // initial string; writing those values back into @Published bindings from
    // makeNSView would publish during SwiftUI's current update transaction.
    textView.delegate = context.coordinator
    textView.isEditable = true
    textView.isSelectable = true
    textView.isRichText = true
    if #available(macOS 15.0, *) {
      textView.writingToolsBehavior = .complete
      // Markdown is persisted as source text; rich text suggestions would
      // otherwise leave formatting attributes that the document cannot save.
      textView.allowedWritingToolsResultOptions = .plainText
    }
    textView.importsGraphics = false
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isContinuousSpellCheckingEnabled = comfortConfiguration.spellCheckEnabled
    textView.allowsUndo = true
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.textColor = NSColor.labelColor
    let accentColor = NSColor(workbenchAccentColor)
    textView.insertionPointColor = accentColor
    textView.markdownAccentColor = accentColor
    textView.backgroundColor = editorBackgroundColor
    textView.drawsBackground = true
    context.coordinator.applyCachedSyntaxAppearance(in: textView)
    textView.textContainerInset = NSSize(width: 16, height: 16)
    textView.frame = NSRect(
      origin: .zero,
      size: NSSize(
        width: max(scrollView.contentSize.width, 1), height: max(scrollView.contentSize.height, 1))
    )
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    // MarkdownEditorScrollView owns the document frame. AppKit's automatic
    // fitting can briefly shrink it during TextKit 2 attribute updates and
    // clamp the user's viewport before the next measured layout restores it.
    textView.isVerticallyResizable = false
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [NSView.AutoresizingMask.width]
    textView.textContainer?.containerSize = NSSize(
      width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
    textView.textContainer?.widthTracksTextView = false

    context.coordinator.installGhostTextOverlay(on: textView)
    context.coordinator.configureReadOnlyPresentationFocusBridge(on: textView)
    scrollView.documentView = textView
    context.coordinator.observeScrolling(
      in: scrollView,
      reportsSourceLine: reportsScrollSourceLine
    )
    context.coordinator.onAutoUnfoldBodyHeadingLocations = onAutoUnfoldBodyHeadingLocations
    context.coordinator.scheduleFullStatistics(for: bodyMarkdown, isInitialLoad: true)
    context.coordinator.updateFoldedBodySections(foldedBodyHeadingLocations, in: textView)
    context.coordinator.scheduleMarkdownSyntaxHighlighting(for: textView, text: text)
    context.coordinator.updateDiagnostics(diagnostics, in: textView, force: true)
    context.coordinator.updateCurrentParagraphHighlight(in: textView, force: true)
    context.coordinator.updateGhostText(ghostText, in: textView)
    context.coordinator.scheduleReadOnlyPresentationIfNeeded(in: textView)
    context.coordinator.textView = textView
    commandTarget?.bind(to: context.coordinator, documentID: commandTargetDocumentID)
    return scrollView
  }

  func updateNSView(_ nsView: NSScrollView, context: Context) {
    guard let textView = nsView.documentView as? NSTextView else { return }
    (nsView as? MarkdownEditorScrollView)?.onColumnGeometryChange = onColumnGeometryChange
    defer {
      context.coordinator.textView = textView
      if let commandTarget {
        commandTarget.bind(to: context.coordinator, documentID: commandTargetDocumentID)
      } else {
        context.coordinator.commandTarget?.unbind(from: context.coordinator)
      }
    }
    let accentColor = NSColor(workbenchAccentColor)
    textView.insertionPointColor = accentColor
    (textView as? DroppableMarkdownTextView)?.markdownAccentColor = accentColor
    context.coordinator.setReportsScrollSourceLine(reportsScrollSourceLine)
    context.coordinator.isFrontMatterFolded = isFrontMatterFolded
    (nsView as? MarkdownEditorScrollView)?.foldedFrontMatterBodyOffset =
      isFrontMatterFolded ? bodyUTF16Offset : 0
    if isFrontMatterFolded, textView.selectedRange().location < bodyUTF16Offset {
      textView.setSelectedRange(
        MarkdownFrontMatterFoldSelection.visibleRange(
          textView.selectedRange(), bodyOffset: bodyUTF16Offset,
          documentLength: MarkdownTextKit2RangeAdapter.documentLength(in: textView)
        ))
    }
    let previousBodyMarkdown = context.coordinator.bodyMarkdown
    let presentationContextChanged =
      !MarkdownSourceEquality.matches(previousBodyMarkdown, bodyMarkdown)
      || context.coordinator.bodyUTF16Offset != bodyUTF16Offset
      || context.coordinator.attachments != attachments
      || context.coordinator.comfortConfiguration != comfortConfiguration
      || context.coordinator.inlineAIReviewPresentation != inlineAIReviewPresentation
    if context.coordinator.currentDocumentID != commandTargetDocumentID {
      context.coordinator.compositionBaseBody = nil
    }
    let didReceiveChangedText = context.coordinator.updateRepresentedText(text)
    let hasPendingEditRequest =
      editRequest.map {
        $0.id != context.coordinator.lastAppliedEditRequestID
      } ?? false
    let hasPendingFocusRequest =
      focusRequest.map {
        $0.id != context.coordinator.lastAppliedFocusRequestID
      } ?? false
    let restoresChangedReadOnlySource = context.coordinator.updateReadOnlyPresentation(
      isEnabled: readOnlyNativePresentationEnabled,
      hasChangedSource: didReceiveChangedText,
      shouldRestoreEditableSource: presentationContextChanged || hasPendingEditRequest
        || hasPendingFocusRequest,
      in: textView
    )
    context.coordinator.updateDocumentContext(
      bodyMarkdown: bodyMarkdown,
      bodyUTF16Offset: bodyUTF16Offset,
      allowsLiveBodyChanges: allowsLiveBodyChanges,
      attachments: attachments,
      documentID: commandTargetDocumentID,
      in: textView
    )
    context.coordinator.ssgSnippets = ssgSnippets
    context.coordinator.onAutoUnfoldBodyHeadingLocations = onAutoUnfoldBodyHeadingLocations
    context.coordinator.updateLiveBlockPreviewPolicy(liveBlockPreviewsEnabled, in: textView)
    context.coordinator.onDocumentTextCommitted = onDocumentTextCommitted
    context.coordinator.onTerminationSessionFlush = onTerminationSessionFlush
    context.coordinator.onContextualAnchorChanged = onContextualAnchorChanged
    context.coordinator.onGhostTextAccepted = onGhostTextAccepted
    context.coordinator.onGhostTextDismissed = onGhostTextDismissed
    context.coordinator.updateInlineAIReviewPresentation(
      inlineAIReviewPresentation,
      in: textView
    )
    context.coordinator.onSSGSnippetShortcut = onSSGSnippetShortcut
    context.coordinator.applyComfortConfiguration(
      comfortConfiguration,
      in: textView
    )
    if let droppableTextView = textView as? DroppableMarkdownTextView {
      context.coordinator.configureReadOnlyPresentationFocusBridge(on: droppableTextView)
      droppableTextView.fileDropTargetChangedHandler = onFileDropTargetChanged
      configureInlineImageTools(on: droppableTextView, coordinator: context.coordinator)
      droppableTextView.knowledgeMarkdownDropHandler = { markdown, dropRange, citation in
        context.coordinator.handleDroppedMarkdown(markdown, at: dropRange, citation: citation)
      }
      droppableTextView.smartPasteHandler = { textView, pasteboard in
        context.coordinator.handlePaste(in: textView, pasteboard: pasteboard)
      }
      droppableTextView.markdownFormattingHandler = { textView, command in
        context.coordinator.handleFormatting(command, in: textView)
      }
      droppableTextView.markdownLineEditingHandler = { textView, command in
        context.coordinator.handleLineEditing(command, in: textView)
      }
      droppableTextView.markdownTableContextProvider = { textView in
        context.coordinator.tableContext(in: textView)
      }
      droppableTextView.markdownTableEditingHandler = { textView, command in
        context.coordinator.handleTableEditing(command, in: textView)
      }
      configureSlashCommandHandler(on: droppableTextView, coordinator: context.coordinator)
      droppableTextView.inlineAIRequestHandler = onInlineAICompletionRequested
      // Tab and Escape already use NSTextViewDelegate.doCommandBy.
      // Only the two partial-accept shortcuts are intercepted in keyDown.
      droppableTextView.ghostTextAcceptHandler = nil
      droppableTextView.ghostTextDismissHandler = nil
    }

    if context.coordinator.isShowingReadOnlyPresentation {
      textView.isEditable = false
      textView.isSelectable = true
      textView.usesFindBar = false
      textView.isIncrementalSearchingEnabled = false
      context.coordinator.applyReadOnlyPresentationSelection(
        selectedRange: selectedRange,
        isFrontMatterSelection: isFrontMatterSelection,
        in: textView
      )
      context.coordinator.suspendGhostTextOverlay(ghostText, in: textView)
      return
    }

    textView.isEditable = true
    textView.isSelectable = true
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    let didReplaceText =
      didReceiveChangedText && !MarkdownSourceEquality.matches(textView.string, text)
    if didReplaceText {
      let currentDocumentRange = textView.selectedRange()
      context.coordinator.syntaxDocumentRevision &+= 1
      context.coordinator.pendingSyntaxParserEdit = nil
      context.coordinator.replaceDocumentTextFromExternalUpdate(text, in: textView)
      (nsView as? MarkdownEditorScrollView)?.invalidateDocumentHeight(immediately: true)
      let replacementRange =
        isFrontMatterSelection
        ? clamped(currentDocumentRange, length: (text as NSString).length)
        : documentRange(
          forBodyRange: selectedRange,
          bodyUTF16Offset: bodyUTF16Offset,
          documentLength: (text as NSString).length
        )
      textView.setSelectedRange(replacementRange)
      context.coordinator.invalidateHighlightedTextCache(in: textView)
      context.coordinator.scheduleFullStatistics(for: bodyMarkdown)
      context.coordinator.scheduleMarkdownSyntaxHighlighting(for: textView, text: text)
    }
    if didReplaceText || restoresChangedReadOnlySource,
      !previousBodyMarkdown.utf16.elementsEqual(bodyMarkdown.utf16)
    {
      context.coordinator.commandTarget?.liveEditingExternalDocumentDidChange?()
    }

    let shouldApplyRepresentedSelection = context.coordinator.shouldApplyRepresentedSelection(
      selectedRange: selectedRange,
      isFrontMatterSelection: isFrontMatterSelection,
      in: textView
    )
    if shouldApplyRepresentedSelection, !isFrontMatterSelection {
      let range = documentRange(
        forBodyRange: selectedRange,
        bodyUTF16Offset: bodyUTF16Offset,
        documentLength: MarkdownTextKit2RangeAdapter.documentLength(in: textView)
      )
      if textView.selectedRange() != range {
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
      }
    }
    context.coordinator.updateFoldedBodySections(
      foldedBodyHeadingLocations,
      force: didReplaceText,
      in: textView
    )
    context.coordinator.updateDiagnostics(
      diagnostics,
      in: textView,
      force: didReplaceText
    )
    context.coordinator.updateCurrentParagraphHighlight(
      in: textView,
      force: didReplaceText
    )

    context.coordinator.refreshCachedTypingAttributes(in: textView)
    context.coordinator.updateGhostText(ghostText, in: textView)
    if let editRequest, let onEditRequestWillApply {
      // Attachment admission commits metadata only after live TextKit checks.
      // Run outside representable updates so that commit may publish state.
      DispatchQueue.main.async {
        if let outcome = context.coordinator.handle(
          editRequest, in: textView, beforeApply: onEditRequestWillApply
        ) {
          onEditRequestHandled(outcome)
        }
      }
    } else if let outcome = context.coordinator.handle(editRequest, in: textView) {
      DispatchQueue.main.async {
        onEditRequestHandled(outcome)
      }
    }
    context.coordinator.requestKeyboardFocus(focusRequest, in: textView)
    context.coordinator.publishContextualAnchor(in: textView)
    context.coordinator.applySynchronizedScroll(scrollSyncUpdate, in: nsView)
    context.coordinator.applyRestoredScroll(scrollRestorationUpdate, in: nsView)
    context.coordinator.scheduleReadOnlyPresentationIfNeeded(in: textView)
  }
}

extension MacMarkdownTextView.Coordinator {
  func requestKeyboardFocus(
    _ request: MarkdownTextFocusRequest?,
    in textView: NSTextView
  ) {
    guard let request else {
      pendingFocusRequest = nil
      focusRequestTask?.cancel()
      focusRequestTask = nil
      return
    }
    guard request.id != lastAppliedFocusRequestID else { return }
    guard pendingFocusRequest != request || focusRequestTask == nil else { return }

    pendingFocusRequest = request
    focusRequestTask?.cancel()
    focusRequestTask = Task { @MainActor [weak self, weak textView] in
      let retryDelays = [0, 60, 160, 320]
      for delay in retryDelays {
        if delay > 0 {
          try? await Task.sleep(for: .milliseconds(delay))
        }
        guard !Task.isCancelled,
          let self,
          let textView,
          self.pendingFocusRequest?.id == request.id
        else {
          return
        }
        guard let window = textView.window,
          window.attachedSheet == nil
        else {
          continue
        }

        self.restoreEditableMarkdown(in: textView)

        let bodyRange = MacMarkdownTextView.clamped(
          request.selectedRange,
          length: (self.bodyMarkdown as NSString).length
        )
        let range = self.documentRange(from: bodyRange)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        let didFocus =
          window.firstResponder === textView
          || window.makeFirstResponder(textView)
        guard didFocus else { continue }

        self.enqueueSelectionBindingWrite(
          range: bodyRange,
          isFrontMatterSelection: false
        )
        self.lastAppliedFocusRequestID = request.id
        self.pendingFocusRequest = nil
        self.focusRequestTask = nil
        NSAccessibility.post(
          element: textView,
          notification: .focusedUIElementChanged
        )
        return
      }

      guard self?.pendingFocusRequest?.id == request.id else { return }
      self?.focusRequestTask = nil
    }
  }
}
