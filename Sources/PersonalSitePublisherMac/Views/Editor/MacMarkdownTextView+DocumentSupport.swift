import AppKit
import Foundation
import PublishingMarkdownCore

extension MacMarkdownTextView {
  /// Set the column geometry before installing source text or attaching the clip view.
  @MainActor
  static func configureEditorColumn(in textView: DroppableMarkdownTextView) {
    textView.textContainer?.widthTracksTextView = false
    textView.textContainer?.heightTracksTextView = false
    textView.isVerticallyResizable = false
    textView.isHorizontallyResizable = false
    textView.usesEditorColumnOrigin = true
  }

  /// Installs full document text without transiently placing `NSTextView`'s
  /// selection at `text.length` on ultra-long manuscripts (`>= 64,000` UTF-16),
  /// which would otherwise force TextKit 2 to lay out all paragraphs to EOF.
  @MainActor
  static func installSourceText(
    _ text: String,
    selectedRange: NSRange,
    in textView: NSTextView
  ) {
    let clampedSelection = clamped(selectedRange, length: (text as NSString).length)
    if (text as NSString).length >= MarkdownColdStartHeightEstimator.thresholdUTF16Length,
      let textStorage = textView.textStorage
    {
      if textView.selectedRange().location > 0 || textView.selectedRange().length > 0 {
        textView.setSelectedRange(NSRange(location: 0, length: 0))
      }
      var attributes = textView.typingAttributes
      if attributes[.font] == nil {
        attributes[.font] = textView.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
      }
      textStorage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
      textView.setSelectedRange(clampedSelection)
      return
    }
    textView.string = text
    textView.setSelectedRange(clampedSelection)
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(
      text: $text,
      documentID: commandTargetDocumentID,
      bodyMarkdown: bodyMarkdown,
      bodyUTF16Offset: bodyUTF16Offset,
      bindingFlushClock: bindingFlushClock,
      statisticsClock: statisticsClock,
      allowsLiveBodyChanges: allowsLiveBodyChanges,
      selectedRange: $selectedRange,
      isFrontMatterSelection: $isFrontMatterSelection,
      comfortConfiguration: comfortConfiguration,
      diagnostics: diagnostics,
      attachments: attachments,
      readOnlyNativePresentationEnabled: readOnlyNativePresentationEnabled,
      ghostText: ghostText,
      inlineAIReviewPresentation: inlineAIReviewPresentation,
      ssgSnippets: ssgSnippets,
      onStatisticsChanged: onStatisticsChanged,
      onPasteMessage: onPasteMessage,
      onGhostTextAccepted: onGhostTextAccepted,
      onGhostTextDismissed: onGhostTextDismissed,
      onSSGSnippetShortcut: onSSGSnippetShortcut,
      onLiveBodyChange: onLiveBodyChange,
      onDocumentTextCommitted: onDocumentTextCommitted,
      onTerminationSessionFlush: onTerminationSessionFlush,
      onContextualAnchorChanged: onContextualAnchorChanged,
      onScrollPositionChanged: onScrollPositionChanged,
      onDroppedFiles: onDroppedFiles,
      onDroppedMarkdown: onDroppedMarkdown
    )
  }

  func clamped(_ range: NSRange, length: Int) -> NSRange {
    Self.clamped(range, length: length)
  }

  func documentRange(
    forBodyRange range: NSRange,
    bodyUTF16Offset: Int,
    documentLength: Int
  ) -> NSRange {
    let bodyLength = max(0, documentLength - bodyUTF16Offset)
    let clampedBodyRange = Self.clamped(range, length: bodyLength)
    return NSRange(
      location: bodyUTF16Offset + clampedBodyRange.location,
      length: clampedBodyRange.length
    )
  }

  static func clamped(_ range: NSRange, length: Int) -> NSRange {
    let location = min(max(range.location, 0), length)
    let maxLength = max(0, length - location)
    return NSRange(location: location, length: min(range.length, maxLength))
  }

  static func configureAccessibility(for textView: NSTextView) {
    textView.setAccessibilityLabel(String(localized: "Markdown 文档编辑器"))
    textView.setAccessibilityHelp(
      String(localized: "编辑当前文章的 Front Matter 与 Markdown 正文；Control-Tab 移到下一个控件")
    )
    textView.setAccessibilityIdentifier("markdown-document-editor")
  }
}

extension MacMarkdownTextView.Coordinator {
  /// An external replacement clears only this editor's stale, range-based
  /// native Undo stack before installing the new source.
  func replaceDocumentTextFromExternalUpdate(
    _ text: String,
    selectedRange: NSRange? = nil,
    in textView: NSTextView
  ) {
    (textView.enclosingScrollView as? MarkdownEditorScrollView)?.cancelPendingSelectionReveal()
    textView.undoManager?.removeAllActions()
    isApplyingRepresentedText = true
    MacMarkdownTextView.installSourceText(
      text,
      selectedRange: selectedRange ?? NSRange(location: 0, length: 0),
      in: textView
    )
    isApplyingRepresentedText = false
    commandTarget?.scheduleHistoryAvailabilityRefresh()
  }

  /// Commit pending document text while SwiftUI dismantles the editor, but
  /// discard transient selection bindings. Publishing those into the dying
  /// graph can violate Swift exclusivity; normal mounted flushes retain them.
  func flushPendingBindingWritesForDismantle() {
    pendingSelectedRangeBindingValue = nil
    pendingFrontMatterBindingValue = nil
    flushPendingBindingWrites(notifyingDocumentCommit: true)
  }
}

extension MacMarkdownTextView {
  static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
    if let editorScrollView = nsView as? MarkdownEditorScrollView {
      editorScrollView.onColumnGeometryChange = nil
      editorScrollView.onTextColumnReflow = nil
    }
    coordinator.commandTarget?.unbind(from: coordinator)
    coordinator.liveBlockPreviews.reset()
    coordinator.flushPendingBindingWritesForDismantle()
    coordinator.clearCallbacksForDismantle()
    coordinator.invalidateContextualAnchorPublication()
    coordinator.statisticsSession.invalidate()
    MacMarkdownEditorTerminationFlushRegistry.unregister(coordinator)
    coordinator.inlineAttachmentDrawingApplicationTask?.cancel()
    coordinator.cancelReadOnlyPresentationTasks()
    if let textView = nsView.documentView as? DroppableMarkdownTextView {
      textView.inlineImagePopover?.close()
      textView.fileDropTargetChangedHandler = nil
      textView.inlineImageToolsProvider = nil
      textView.fileDropHandler = nil
      textView.knowledgeMarkdownDropHandler = nil
      textView.smartPasteHandler = nil
      textView.markdownFormattingHandler = nil
      textView.markdownLineEditingHandler = nil
      textView.markdownTableContextProvider = nil
      textView.markdownTableEditingHandler = nil
      textView.slashCommandKeyHandler = nil
      textView.partialGhostTextHandler = nil
      textView.ghostTextAcceptHandler = nil
      textView.ghostTextDismissHandler = nil
      textView.inlineAIRequestHandler = nil
      textView.markdownBlockMarkerTaskToggleHandler = nil
      textView.markdownFoldedSectionUnfoldHandler = nil
      textView.willBecomeFirstResponderHandler = nil
      textView.didResignFirstResponderHandler = nil
      textView.delegate = nil
    } else {
      (nsView.documentView as? NSTextView)?.delegate = nil
    }
    coordinator.scrollSyncBridge.invalidate()
  }
}
