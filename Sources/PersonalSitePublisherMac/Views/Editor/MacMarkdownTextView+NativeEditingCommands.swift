import AppKit
import PublishingMarkdownCore

extension MacMarkdownTextView.Coordinator {
  func textView(
    _ textView: NSTextView,
    shouldChangeTextIn affectedCharRange: NSRange,
    replacementString: String?
  ) -> Bool {
    guard !isShowingReadOnlyPresentation else { return false }
    // Backspace at the first visible character must never erase a hidden
    // delimiter. Undo remains free to restore its original document range.
    if isFrontMatterFolded, affectedCharRange.location < bodyUTF16Offset,
      textView.undoManager?.isUndoing != true, textView.undoManager?.isRedoing != true
    {
      return false
    }
    if !isApplyingAutomaticPairing, !isApplyingCollaborativeEdits,
      !isWritingToolsActive(in: textView),
      comfortConfiguration.automaticPairingEnabled,
      !textView.hasMarkedText(),
      let replacementString,
      !replacementString.isEmpty,
      MarkdownAdvancedEditingService.isAutomaticPairingCandidate(replacementString),
      affectedCharRange.location >= bodyUTF16Offset,
      let pairingEdit = automaticPairingEdit(
        in: textView,
        affectedDocumentRange: affectedCharRange,
        typedText: replacementString
      )
    {
      isApplyingAutomaticPairing = true
      defer { isApplyingAutomaticPairing = false }
      apply(pairingEdit, in: textView)
      return false
    }
    if pendingTextEdit != nil || pendingTextEditRequiresInference {
      // Some input methods issue several should-change callbacks before one
      // did-change notification. Those ranges belong to different document
      // revisions, so retain neither partial painted state nor the newest
      // hint; infer one cumulative UTF-16 edit from representedText instead.
      pendingTextEditRequiresInference = true
      removePaintedSyntaxAttributes(in: textView)
    } else {
      preparePaintedSyntaxForEdit(
        in: textView,
        affectedRange: affectedCharRange
      )
      pendingTextEdit = MarkdownTextEdit(
        previousText: textView.string,
        replacedRange: affectedCharRange
      )
    }
    return true
  }

  @available(macOS 15.0, *)
  func textViewWritingToolsWillBegin(_ textView: NSTextView) {
    isWritingToolsSessionActive = true
    if !ghostText.isEmpty {
      updateGhostText("", in: textView)
      onGhostTextDismissed?()
    }
  }

  @available(macOS 15.0, *)
  func textViewWritingToolsDidEnd(_ textView: NSTextView) {
    isWritingToolsSessionActive = false
  }

  @available(macOS 15.0, *)
  func textView(
    _ textView: NSTextView,
    writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange
  ) -> [NSValue] {
    guard hasValidDocumentBodyMapping || !requiresFrontMatterEnvelope else {
      return [NSValue(range: enclosingRange)]
    }
    return MarkdownWritingToolsRangePolicy.ignoredRanges(
      in: textView.string,
      bodyUTF16Offset: bodyUTF16Offset,
      enclosingRange: enclosingRange
    ).map(NSValue.init(range:))
  }

  private func isWritingToolsActive(in textView: NSTextView) -> Bool {
    if #available(macOS 15.0, *) {
      return isWritingToolsSessionActive || textView.isWritingToolsActive
    }
    return false
  }

  func textView(
    _ textView: NSTextView,
    willChangeSelectionFromCharacterRange oldSelectedCharRange: NSRange,
    toCharacterRange newSelectedCharRange: NSRange
  ) -> NSRange {
    guard isFrontMatterFolded else { return newSelectedCharRange }
    return MarkdownFrontMatterFoldSelection.visibleRange(
      newSelectedCharRange, bodyOffset: bodyUTF16Offset,
      documentLength: (textView.string as NSString).length
    )
  }

  func textView(
    _ textView: NSTextView,
    willChangeSelectionFromCharacterRanges oldSelectedCharRanges: [NSValue],
    toCharacterRanges newSelectedCharRanges: [NSValue]
  ) -> [NSValue] {
    guard isFrontMatterFolded else { return newSelectedCharRanges }
    return newSelectedCharRanges.map {
      NSValue(
        range: MarkdownFrontMatterFoldSelection.visibleRange(
          $0.rangeValue, bodyOffset: bodyUTF16Offset,
          documentLength: (textView.string as NSString).length
        ))
    }
  }

  private func automaticPairingEdit(
    in textView: NSTextView,
    affectedDocumentRange: NSRange,
    typedText: String
  ) -> MarkdownSmartEdit? {
    let document = textView.string as NSString
    guard
      bodyUTF16Offset <= document.length,
      NSMaxRange(affectedDocumentRange) <= document.length
    else {
      return nil
    }
    let body = document.substring(from: bodyUTF16Offset)
    let bodyRange = NSRange(
      location: affectedDocumentRange.location - bodyUTF16Offset,
      length: affectedDocumentRange.length
    )

    if typedText == "\"" || typedText == "'",
      bodyRange.length == 0,
      bodyRange.location > 0
    {
      let bodySource = body as NSString
      let previous = bodySource.substring(
        with: NSRange(location: bodyRange.location - 1, length: 1)
      )
      if previous.unicodeScalars.allSatisfy(
        CharacterSet.alphanumerics.contains
      ) {
        return nil
      }
    }

    guard
      let bodyEdit = advancedEditingService.pairingEdit(
        in: body,
        selectedRange: bodyRange,
        typedText: typedText
      )
    else {
      return nil
    }
    return MarkdownSmartEdit(
      replacedRange: NSRange(
        location: bodyUTF16Offset + bodyEdit.replacedRange.location,
        length: bodyEdit.replacedRange.length
      ),
      replacement: bodyEdit.replacement,
      selectedRange: NSRange(
        location: bodyUTF16Offset + bodyEdit.selectedRange.location,
        length: bodyEdit.selectedRange.length
      )
    )
  }

  func handlePaste(
    in textView: NSTextView,
    pasteboard: any MarkdownPasteboardSource
  ) -> Bool {
    guard !textView.hasMarkedText(), textView.selectedRange().location >= bodyUTF16Offset else {
      return false
    }
    let imageURLs = MarkdownPasteboardReader.imageFileURLs(from: pasteboard)
    if !imageURLs.isEmpty {
      updateSelectionBinding(from: textView.selectedRange())
      onDroppedFiles?(imageURLs)
      return true
    }

    if let pngData = MarkdownPasteboardReader.pngData(from: pasteboard) {
      do {
        let imageURL = try pastedImageFileStore.storePNG(pngData)
        updateSelectionBinding(from: textView.selectedRange())
        onDroppedFiles?([imageURL])
      } catch {
        onPasteMessage?("粘贴图片失败：\(error.localizedDescription)")
        NSSound.beep()
      }
      return true
    }

    if let pastedText = pasteboard.string(forType: .string),
      let edit = smartPasteService.linkEdit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        pastedText: pastedText
      )
    {
      apply(edit, in: textView)
      return true
    }

    if let richContent = MarkdownPasteboardReader.richTextContent(from: pasteboard),
      let conversion = richTextPasteService.conversion(
        fromHTML: richContent.html,
        baseURL: richContent.baseURL
      ),
      MarkdownPasteboardReader.shouldPreferRichConversion(
        conversion.markdown,
        over: pasteboard.string(forType: .string)
      ),
      let edit = richTextPasteService.edit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        conversion: conversion
      )
    {
      apply(edit, in: textView)
      if conversion.removedTrackingParameterCount > 0 {
        onPasteMessage?(
          "已将富文本转换为 Markdown，并移除 \(conversion.removedTrackingParameterCount) 个跟踪参数。"
        )
      } else {
        onPasteMessage?("已将富文本转换为 Markdown。")
      }
      return true
    }

    if let pastedText = pasteboard.string(forType: .string),
      let tableEdit = delimitedTablePasteService.tableEdit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        pastedText: pastedText,
        bodyUTF16Offset: bodyUTF16Offset
      )
    {
      apply(tableEdit, in: textView)
      onPasteMessage?("已将表格数据转换为 Markdown 表格。")
      return true
    }

    return false
  }

  func handleFormatting(
    _ command: MarkdownFormattingCommand,
    in textView: NSTextView
  ) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    guard textView.selectedRange().location >= bodyUTF16Offset else {
      NSSound.beep()
      return true
    }
    guard
      let edit = formattingService.edit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        command: command
      )
    else {
      return false
    }
    apply(edit, in: textView)
    return true
  }

  func handleLineEditing(
    _ command: MarkdownLineEditingCommand,
    in textView: NSTextView
  ) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    guard textView.selectedRange().location >= bodyUTF16Offset else {
      NSSound.beep()
      return true
    }
    let document = textView.string as NSString
    let selection = textView.selectedRange()
    guard bodyUTF16Offset <= document.length,
      let edit = advancedEditingService.lineEdit(
        in: document.substring(from: bodyUTF16Offset),
        selectedRange: NSRange(
          location: selection.location - bodyUTF16Offset, length: selection.length),
        command: command
      )
    else {
      return false
    }
    apply(
      MarkdownSmartEdit(
        replacedRange: documentRange(from: edit.replacedRange),
        replacement: edit.replacement,
        selectedRange: documentRange(from: edit.selectedRange)
      ),
      in: textView
    )
    return true
  }

  func tableContext(in textView: NSTextView) -> MarkdownTableEditingContext? {
    guard !textView.hasMarkedText(), textView.selectedRange().location >= bodyUTF16Offset else {
      return nil
    }
    return tableEditingService.context(
      in: textView.string,
      selectedRange: textView.selectedRange()
    )
  }

  func handleTableEditing(
    _ command: MarkdownTableEditingCommand,
    in textView: NSTextView
  ) -> Bool {
    guard !textView.hasMarkedText(), textView.selectedRange().location >= bodyUTF16Offset else {
      return false
    }
    guard
      let edit = tableEditingService.edit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        command: command
      )
    else {
      return false
    }
    apply(edit, in: textView)
    return true
  }

  private func apply(_ edit: MarkdownSmartEdit, in textView: NSTextView) {
    guard !textView.hasMarkedText() else { return }
    if edit.changesText {
      textView.insertText(edit.replacement, replacementRange: edit.replacedRange)
    }
    textView.setSelectedRange(edit.selectedRange)
    updateSelectionBinding(from: edit.selectedRange)
  }

  /// Keyboard acceptance must finish its native edit before the next input
  /// event. SwiftUI supplies the chosen snippet; the coordinator resolves
  /// the replacement against the live text and owns its undo/selection.
  func applySlashCommand(_ snippet: String, in textView: NSTextView) -> Bool {
    let selection = textView.selectedRange()
    guard !textView.hasMarkedText(), allowsLiveBodyChanges, !isShowingReadOnlyPresentation,
      selection.length == 0, selection.location >= bodyUTF16Offset,
      let range = MarkdownSlashCommandText.replacementRange(
        in: bodyMarkdown,
        caretUTF16Location: selection.location - bodyUTF16Offset
      )
    else { return false }
    let edit = MarkdownSmartEdit(
      replacedRange: range,
      replacement: snippet,
      selectedRange: NSRange(
        location: range.location + (snippet as NSString).length, length: 0
      )
    )
    return handle(MarkdownTextEditRequest(expectedText: bodyMarkdown, edit: edit), in: textView)?
      .wasApplied == true
  }

  func applyCompletionCandidate(
    _ candidate: MarkdownCompletionCandidate,
    in textView: NSTextView
  ) -> Bool {
    guard !textView.hasMarkedText(), allowsLiveBodyChanges, !isShowingReadOnlyPresentation,
      textView.selectedRange().location >= bodyUTF16Offset,
      let edit = MarkdownCursorCompletionService().edit(applying: candidate, in: bodyMarkdown)
    else { return false }
    return handle(MarkdownTextEditRequest(expectedText: bodyMarkdown, edit: edit), in: textView)?
      .wasApplied == true
  }

  @discardableResult
  func handle(
    _ request: MarkdownTextEditRequest?,
    in textView: NSTextView,
    beforeApply: (MarkdownTextEditRequest) -> Bool = { _ in true }
  ) -> MarkdownTextEditRequestOutcome? {
    guard let request,
      request.id != lastAppliedEditRequestID
    else {
      return nil
    }

    lastAppliedEditRequestID = request.id
    // Explicit edits must match the actual text storage as well as the
    // represented cache. Live keystrokes can precede a coalesced Binding
    // update; an old preview must never overwrite those keystrokes.
    let document = textView.string as NSString
    let expectedLength = (request.expectedText as NSString).length
    guard !textView.hasMarkedText(),
      bodyUTF16Offset >= 0, bodyUTF16Offset <= document.length,
      document.length - bodyUTF16Offset == expectedLength,
      document.compare(
        request.expectedText, options: .literal,
        range: NSRange(location: bodyUTF16Offset, length: expectedLength)
      ) == .orderedSame,
      bodyMarkdown == request.expectedText
    else {
      return MarkdownTextEditRequestOutcome(id: request.id, wasApplied: false)
    }

    let textLength = (bodyMarkdown as NSString).length
    guard request.edit.replacedRange.location >= 0,
      NSMaxRange(request.edit.replacedRange) <= textLength
    else {
      return MarkdownTextEditRequestOutcome(id: request.id, wasApplied: false)
    }

    let documentEdit = MarkdownSmartEdit(
      replacedRange: documentRange(from: request.edit.replacedRange),
      replacement: request.edit.replacement,
      selectedRange: documentRange(from: request.edit.selectedRange)
    )
    guard beforeApply(request) else {
      return MarkdownTextEditRequestOutcome(id: request.id, wasApplied: false)
    }
    apply(documentEdit, in: textView)
    return MarkdownTextEditRequestOutcome(id: request.id, wasApplied: true)
  }

  func acceptGhostText(_ unit: MarkdownGhostAcceptance, in textView: NSTextView) -> Bool {
    guard let onGhostTextAccepted, allowsLiveBodyChanges, hasValidDocumentBodyMapping,
      !isShowingReadOnlyPresentation, !isWritingToolsActive(in: textView),
      !isApplyingCollaborativeEdits, textView.isEditable,
      MarkdownGhostTextCommandPolicy.shouldAccept(
        ghostText: ghostText, selectedRange: textView.selectedRange(),
        bodyUTF16Offset: bodyUTF16Offset, hasMarkedText: textView.hasMarkedText()
      )
    else { return false }
    let prefix = unit.prefix(in: ghostText)
    // The composer validates the live draft and performs one native edit.
    // Clear the old overlay before it installs the remaining suggestion.
    updateGhostText("", in: textView)
    onGhostTextAccepted(prefix)
    return true
  }

  func textView(
    _ textView: NSTextView,
    doCommandBy commandSelector: Selector
  ) -> Bool {
    // An active input-method composition owns command routing.  In
    // particular, Tab/Escape must reach the IME instead of accepting a
    // completion, dismissing it, or falling through to smart indentation.
    guard !textView.hasMarkedText() else { return false }
    if commandSelector == #selector(NSResponder.insertTab(_:)),
      acceptGhostText(.all, in: textView)
    {
      return true
    }
    if commandSelector == #selector(NSResponder.cancelOperation(_:)),
      MarkdownGhostTextCommandPolicy.shouldDismiss(
        ghostText: ghostText,
        hasMarkedText: textView.hasMarkedText()
      )
    {
      updateGhostText("", in: textView)
      onGhostTextDismissed?()
      return true
    }
    guard textView.selectedRange().location >= bodyUTF16Offset else {
      return false
    }
    let edit: MarkdownSmartEdit?
    switch commandSelector {
    case #selector(NSResponder.deleteBackward(_:)):
      guard !isShowingReadOnlyPresentation,
        !isApplyingAutomaticPairing,
        !isApplyingCollaborativeEdits,
        !isWritingToolsActive(in: textView),
        comfortConfiguration.automaticPairingEnabled
      else {
        return false
      }
      let document = textView.string as NSString
      let selection = textView.selectedRange()
      guard selection.length == 0,
        selection.location > bodyUTF16Offset,
        selection.location < document.length,
        bodyUTF16Offset <= document.length,
        let bodyEdit = advancedEditingService.backspacePairEdit(
          in: document.substring(from: bodyUTF16Offset),
          selectedRange: NSRange(location: selection.location - bodyUTF16Offset, length: 0)
        )
      else {
        return false
      }
      let pairDeleteEdit = MarkdownSmartEdit(
        replacedRange: documentRange(from: bodyEdit.replacedRange),
        replacement: bodyEdit.replacement,
        selectedRange: documentRange(from: bodyEdit.selectedRange)
      )
      isApplyingAutomaticPairing = true
      defer { isApplyingAutomaticPairing = false }
      apply(pairDeleteEdit, in: textView)
      return true
    case #selector(NSResponder.insertNewline(_:)):
      edit = smartEditingService.newlineEdit(
        in: textView.string,
        selectedRange: textView.selectedRange()
      )
    case #selector(NSResponder.insertTab(_:)):
      if handleTableEditing(.navigateForward, in: textView) {
        return true
      }
      edit = smartEditingService.indentationEdit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        direction: .indent
      )
    case #selector(NSResponder.insertBacktab(_:)):
      if handleTableEditing(.navigateBackward, in: textView) {
        return true
      }
      edit = smartEditingService.indentationEdit(
        in: textView.string,
        selectedRange: textView.selectedRange(),
        direction: .outdent
      )
    default:
      return false
    }

    guard let edit else { return false }
    apply(edit, in: textView)
    return true
  }
}
