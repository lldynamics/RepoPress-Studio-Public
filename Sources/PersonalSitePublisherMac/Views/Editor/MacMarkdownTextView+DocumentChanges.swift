import AppKit
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingMarkdownCore

struct MarkdownDocumentEnvelope {
  private enum BodyOffset {
    case unparsed
    case parsed(Int?)
  }

  private var cachedBodyOffset = BodyOffset.unparsed

  mutating func bodyUTF16Offset(in source: String) -> Int? {
    if case .parsed(let offset) = cachedBodyOffset {
      return offset
    }
    let offset = Self.delimitedBodyUTF16Offset(in: source)
    cachedBodyOffset = .parsed(offset)
    return offset
  }

  mutating func invalidate() {
    cachedBodyOffset = .unparsed
  }

  private static func delimitedBodyUTF16Offset(in source: String) -> Int? {
    let sourceText = source as NSString
    guard sourceText.length > 0 else { return nil }

    var firstLineStart = 0
    var firstLineEnd = 0
    var firstContentsEnd = 0
    sourceText.getLineStart(
      &firstLineStart,
      end: &firstLineEnd,
      contentsEnd: &firstContentsEnd,
      for: NSRange(location: 0, length: 0)
    )
    let delimiter = sourceText.substring(
      with: NSRange(location: firstLineStart, length: firstContentsEnd - firstLineStart)
    ).trimmedForPublishing
    guard delimiter == "---" || delimiter == "+++" else { return nil }

    var location = firstLineEnd
    while location < sourceText.length {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      sourceText.getLineStart(
        &lineStart,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0)
      )
      let line = sourceText.substring(
        with: NSRange(location: lineStart, length: contentsEnd - lineStart)
      )
      guard line.trimmedForPublishing == delimiter else {
        location = max(lineEnd, location + 1)
        continue
      }

      var bodyOffset = lineEnd
      if bodyOffset < sourceText.length {
        var nextLineStart = 0
        var nextLineEnd = 0
        var nextContentsEnd = 0
        sourceText.getLineStart(
          &nextLineStart,
          end: &nextLineEnd,
          contentsEnd: &nextContentsEnd,
          for: NSRange(location: bodyOffset, length: 0)
        )
        if nextContentsEnd == nextLineStart {
          bodyOffset = nextLineEnd
        }
      }
      return bodyOffset
    }
    return nil
  }
}

extension MacMarkdownTextView.Coordinator {
  func updateDocumentContext(
    bodyMarkdown: String,
    bodyUTF16Offset: Int,
    allowsLiveBodyChanges: Bool,
    attachments: [DraftAttachment],
    documentID: UUID? = nil,
    in textView: NSTextView
  ) {
    let draftChanged = currentDocumentID != documentID
    currentDocumentID = documentID
    let shouldPreservePendingBodyContext = pendingTextBindingValue != nil && !draftChanged
    let bodyChanged = !shouldPreservePendingBodyContext && self.bodyMarkdown != bodyMarkdown
    let bodyOffsetChanged =
      !shouldPreservePendingBodyContext && self.bodyUTF16Offset != bodyUTF16Offset
    if !shouldPreservePendingBodyContext {
      if bodyChanged {
        self.bodyMarkdown = bodyMarkdown
      }
      self.bodyUTF16Offset = bodyUTF16Offset
    }
    let attachmentsChanged = self.attachments != attachments
    let hasDelimitedFrontMatter = documentEnvelope.bodyUTF16Offset(in: representedText) != nil
    requiresFrontMatterEnvelope =
      requiresFrontMatterEnvelope || self.bodyUTF16Offset > 0 || hasDelimitedFrontMatter
    hasValidDocumentBodyMapping =
      !requiresFrontMatterEnvelope || hasDelimitedFrontMatter
    updateStatisticsDocumentContext(
      bodyChanged: bodyChanged, bodyOffsetChanged: bodyOffsetChanged
    )
    self.allowsLiveBodyChanges = allowsLiveBodyChanges
    if !allowsLiveBodyChanges {
      isAwaitingDocumentValidation = true
    } else if pendingTextBindingValue == nil {
      isAwaitingDocumentValidation = false
    }
    self.attachments = attachments
    if bodyOffsetChanged {
      cachedDiagnosticOverlayRevision = nil
    }
    if bodyChanged || bodyOffsetChanged {
      updateFoldedBodySections(foldedBodyHeadingLocations, force: true, in: textView)
    }
    if attachmentsChanged {
      invalidateInlineAttachmentCaches()
      repaintVisibleSyntaxViewport(in: textView, reason: .appearance)
    }
  }

  func handleDroppedFiles(_ urls: [URL], at documentRange: NSRange) {
    guard documentRange.location >= bodyUTF16Offset else { return }
    enqueueSelectionBindingWrite(
      range: bodyRange(from: documentRange),
      isFrontMatterSelection: false
    )
    onDroppedFiles?(urls)
  }

  func handleDroppedMarkdown(
    _ markdown: String,
    at documentRange: NSRange,
    citation: KnowledgeCitation?
  ) {
    guard documentRange.location >= bodyUTF16Offset else { return }
    let range = bodyRange(from: documentRange)
    enqueueSelectionBindingWrite(range: range, isFrontMatterSelection: false)
    onDroppedMarkdown?(markdown, range, citation)
  }

  func documentRange(from bodyRange: NSRange) -> NSRange {
    NSRange(
      location: bodyUTF16Offset + bodyRange.location,
      length: bodyRange.length
    )
  }

  private func bodyRange(from documentRange: NSRange) -> NSRange {
    let bodyLength = (bodyMarkdown as NSString).length
    let location = min(
      max(documentRange.location - bodyUTF16Offset, 0),
      bodyLength
    )
    let maxLength = max(0, bodyLength - location)
    return NSRange(location: location, length: min(documentRange.length, maxLength))
  }

  func updateSelectionBinding(from documentRange: NSRange) {
    if documentRange.location < bodyUTF16Offset {
      let nextRange = NSRange(location: 0, length: 0)
      enqueueSelectionBindingWrite(
        range: nextRange,
        isFrontMatterSelection: true
      )
    } else {
      let nextRange = bodyRange(from: documentRange)
      enqueueSelectionBindingWrite(
        range: nextRange,
        isFrontMatterSelection: false
      )
    }
  }

  private struct DocumentParts {
    let bodyMarkdown: String
    let bodyUTF16Offset: Int
  }

  private func documentParts(in source: String) -> DocumentParts? {
    let sourceText = source as NSString
    guard let bodyUTF16Offset = documentEnvelope.bodyUTF16Offset(in: source) else { return nil }
    return DocumentParts(
      bodyMarkdown: sourceText.substring(from: bodyUTF16Offset),
      bodyUTF16Offset: bodyUTF16Offset
    )
  }

  func textDidChange(_ notification: Notification) {
    guard let textView = notification.object as? NSTextView else { return }
    defer { commandTarget?.scheduleHistoryAvailabilityRefresh() }
    guard !isApplyingRepresentedText else { return }
    guard !isShowingReadOnlyPresentation else { return }
    let isComposing = textView.hasMarkedText()
    // Keep the previous TextKit 2 document extent through a burst of IME
    // preedit replacements. The existing delayed invalidation measures the
    // final geometry after the burst; a committed candidate updates it now.
    (textView.enclosingScrollView as? MarkdownEditorScrollView)?.invalidateDocumentHeight(
      immediately: !isComposing, revealingSelection: true)
    let updatedText = textView.string
    documentEnvelope.invalidate()
    let previousBodyMarkdown = bodyMarkdown
    let previousBodyUTF16Offset = bodyUTF16Offset
    let requiresInferredTextEdit = pendingTextEditRequiresInference
    let hasExplicitStatisticsEdit =
      pendingTextEdit != nil && !requiresInferredTextEdit && !textView.hasMarkedText()
    pendingTextEditRequiresInference = false
    let syntaxHighlightEdit =
      (requiresInferredTextEdit ? nil : pendingTextEdit)
      ?? MarkdownTextEdit.inferred(
        previousText: representedText,
        currentText: updatedText
      )
    pendingTextEdit = nil
    let previousSyntaxRevision = syntaxDocumentRevision
    syntaxDocumentRevision &+= 1
    if let syntaxHighlightEdit {
      pendingSyntaxParserEdit =
        pendingSyntaxParserEdit?.accumulating(
          previousText: syntaxHighlightEdit.previousText,
          currentText: updatedText,
          replacedRange: syntaxHighlightEdit.replacedRange,
          previousRevision: previousSyntaxRevision,
          currentRevision: syntaxDocumentRevision
        )
        ?? MarkdownSyntaxHighlightEditAccumulator(
          previousText: syntaxHighlightEdit.previousText,
          currentText: updatedText,
          replacedRange: syntaxHighlightEdit.replacedRange,
          previousRevision: previousSyntaxRevision,
          currentRevision: syntaxDocumentRevision
        )
    } else {
      pendingSyntaxParserEdit = nil
    }
    let syntaxHighlightPlan: MarkdownSyntaxHighlightPlan
    if let syntaxHighlightEdit {
      syntaxHighlightPlan = MarkdownSyntaxHighlightRangeService.plan(
        accumulating: pendingSyntaxHighlightPlan,
        previousText: syntaxHighlightEdit.previousText,
        currentText: updatedText,
        replacedRange: syntaxHighlightEdit.replacedRange,
        knownCodeBlockRanges: syntaxCodeBlockRanges
      )
    } else {
      syntaxHighlightPlan = .fullDocument(for: updatedText)
    }
    reconcilePaintedSyntaxState(
      after: syntaxHighlightEdit,
      plan: syntaxHighlightPlan,
      previousRevision: previousSyntaxRevision,
      currentText: updatedText,
      in: textView
    )
    pendingSyntaxHighlightPlan = syntaxHighlightPlan
    syntaxCodeBlockRanges = syntaxHighlightPlan.codeBlockRanges
    let editIsBodyOnly =
      !requiresFrontMatterEnvelope
      || syntaxHighlightEdit.map {
        $0.replacedRange.location >= previousBodyUTF16Offset
      } == true
    if !editIsBodyOnly {
      isAwaitingDocumentValidation = true
    }
    let canPublishBodyChange: Bool
    if hasValidDocumentBodyMapping,
      let syntaxHighlightEdit,
      let incrementallyUpdatedBody = Self.bodyMarkdown(
        byApplying: syntaxHighlightEdit,
        to: previousBodyMarkdown,
        bodyUTF16Offset: previousBodyUTF16Offset,
        updatedDocument: updatedText
      )
    {
      bodyMarkdown = incrementallyUpdatedBody
      canPublishBodyChange = true
    } else if let parts = documentParts(in: updatedText) {
      bodyMarkdown = parts.bodyMarkdown
      bodyUTF16Offset = parts.bodyUTF16Offset
      requiresFrontMatterEnvelope = true
      hasValidDocumentBodyMapping = true
      canPublishBodyChange = true
    } else if requiresFrontMatterEnvelope {
      // A broken or missing delimiter makes the body boundary ambiguous.
      // Keep the last valid body/offset and publish only the complete
      // document binding so the composer can persist its recovery copy.
      hasValidDocumentBodyMapping = false
      canPublishBodyChange = false
    } else {
      bodyMarkdown = updatedText
      bodyUTF16Offset = 0
      hasValidDocumentBodyMapping = true
      canPublishBodyChange = true
    }
    if canPublishBodyChange, editIsBodyOnly, let syntaxHighlightEdit {
      incrementallyUpdateInlineAttachmentPlan(
        previousBodyMarkdown: previousBodyMarkdown,
        currentBodyMarkdown: bodyMarkdown,
        documentEdit: syntaxHighlightEdit,
        previousBodyUTF16Offset: previousBodyUTF16Offset,
        previousRevision: previousSyntaxRevision
      )
    }
    enqueueTextBindingWrite(updatedText)
    if canPublishBodyChange,
      !foldedBodyHeadingLocations.isEmpty,
      previousBodyMarkdown != bodyMarkdown
    {
      let remapped = MarkdownBodySectionFoldingService.remappedFoldedHeadingLocations(
        previousMarkdown: previousBodyMarkdown,
        updatedMarkdown: bodyMarkdown,
        foldedHeadingLocations: foldedBodyHeadingLocations
      )
      updateFoldedBodySections(remapped, force: true, in: textView)
    }
    let documentSelection = textView.selectedRange()
    autoUnfoldSectionsTouchingSelection(in: textView)
    updateSelectionBinding(from: documentSelection)
    if documentSelection.location >= bodyUTF16Offset,
      documentSelection.length == 0,
      !isComposing,
      !isApplyingCollaborativeEdits,
      let shortcutCandidate = MarkdownCursorCompletionService().automaticShortcutCandidate(
        in: bodyMarkdown,
        selectedRange: bodyRange(from: documentSelection),
        snippets: ssgSnippets
      )
    {
      onSSGSnippetShortcut?(shortcutCandidate)
    }
    updateGhostText(ghostText, in: textView)
    // Statistics use syntaxHighlightEdit captured before pendingTextEdit was
    // consumed, keeping ordinary typing off the full-document scanner.
    if !isComposing {
      updateStatistics(
        afterEditing: bodyMarkdown,
        edit: syntaxHighlightEdit,
        previousDocumentRevision:
          hasExplicitStatisticsEdit && canPublishBodyChange && editIsBodyOnly
          && previousBodyUTF16Offset == bodyUTF16Offset ? previousSyntaxRevision : nil
      )
    }
    if canPublishBodyChange,
      editIsBodyOnly,
      allowsLiveBodyChanges,
      !isAwaitingDocumentValidation,
      previousBodyMarkdown != bodyMarkdown
    {
      onLiveBodyChange?(previousBodyMarkdown, bodyMarkdown)
    }
    if isComposing {
      suspendSyntaxHighlightingForMarkedText(in: textView)
    } else {
      scheduleMarkdownSyntaxHighlighting(
        for: textView,
        text: updatedText,
        plan: syntaxHighlightPlan
      )
      updateCurrentParagraphHighlight(in: textView)
    }
  }

  static func bodyMarkdown(
    byApplying edit: MarkdownTextEdit,
    to previousBodyMarkdown: String,
    bodyUTF16Offset: Int,
    updatedDocument: String
  ) -> String? {
    guard edit.replacedRange.location >= bodyUTF16Offset else { return nil }
    let previousDocument = edit.previousText as NSString
    let updatedSource = updatedDocument as NSString
    let previousDocumentLength = previousDocument.length
    let replacementLength =
      updatedSource.length - previousDocumentLength + edit.replacedRange.length
    guard replacementLength >= 0 else { return nil }

    let bodyRange = NSRange(
      location: edit.replacedRange.location - bodyUTF16Offset,
      length: edit.replacedRange.length
    )
    let currentReplacementRange = NSRange(
      location: edit.replacedRange.location,
      length: replacementLength
    )
    let previousBody = previousBodyMarkdown as NSString
    guard
      bodyUTF16Offset <= previousDocumentLength,
      previousBody.length == previousDocumentLength - bodyUTF16Offset,
      NSMaxRange(bodyRange) <= previousBody.length,
      NSMaxRange(edit.replacedRange) <= previousDocumentLength,
      NSMaxRange(currentReplacementRange) <= updatedSource.length,
      previousBody.substring(with: bodyRange)
        == previousDocument.substring(with: edit.replacedRange)
    else {
      // IME composition can deliver more than one should-change callback before
      // the matching did-change notification. In that case the newest pending
      // range may no longer describe `bodyMarkdown`; fall back to parsing the
      // current document instead of applying a stale delta.
      return nil
    }

    // Without Front Matter, the live NSTextView string is exactly the body.
    // Reuse it instead of copying the entire previous body for each preedit.
    if bodyUTF16Offset == 0 { return updatedDocument }
    let updatedBody = NSMutableString(string: previousBodyMarkdown)
    updatedBody.replaceCharacters(
      in: bodyRange,
      with: updatedSource.substring(with: currentReplacementRange)
    )
    return updatedBody as String
  }
}
