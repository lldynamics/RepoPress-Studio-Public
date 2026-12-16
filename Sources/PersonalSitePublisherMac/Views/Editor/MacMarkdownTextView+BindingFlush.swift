import AppKit
import OSLog
import PublishingCoreSupport

extension MacMarkdownTextView.Coordinator {
  func updateRepresentedText(_ text: String) -> Bool {
    if compositionBaseBody != nil {
      if MarkdownSourceEquality.matches(text, lastCommittedText)
        || pendingTextBindingValue.map({ MarkdownSourceEquality.matches(text, $0) }) == true
      {
        return false
      }
      compositionBaseBody = nil
    }
    if let pendingTextBindingValue {
      // During a typing burst SwiftUI usually echoes the committed binding.
      // Check that shared value before comparing the entire AppKit snapshot.
      if MarkdownSourceEquality.matches(text, lastCommittedText)
        || MarkdownSourceEquality.matches(text, pendingTextBindingValue)
      {
        return false
      }
      cancelPendingBindingWrites()
    }
    guard !MarkdownSourceEquality.matches(representedText, text) else { return false }
    representedText = text
    documentEnvelope.invalidate()
    lastCommittedText = text
    return true
  }

  func shouldApplyRepresentedSelection(
    selectedRange incomingRange: NSRange,
    isFrontMatterSelection incomingFrontMatterSelection: Bool,
    in textView: NSTextView
  ) -> Bool {
    let isCommittedEcho =
      NSEqualRanges(lastCommittedSelectedRange, incomingRange)
      && lastCommittedIsFrontMatterSelection == incomingFrontMatterSelection
    if isCommittedEcho {
      // A binding flush clears pending values before SwiftUI redraws. The
      // native caret can already be ahead of the committed selection even
      // in that gap, before its final selection notification arrives.
      let representedDocumentRange =
        incomingFrontMatterSelection ? incomingRange : documentRange(from: incomingRange)
      return textView.selectedRange() == representedDocumentRange
    }

    guard
      pendingTextBindingValue != nil
        || pendingSelectedRangeBindingValue != nil
        || pendingFrontMatterBindingValue != nil
    else {
      return true
    }

    let isPendingEcho =
      pendingSelectedRangeBindingValue.map { NSEqualRanges($0, incomingRange) } == true
      && pendingFrontMatterBindingValue == incomingFrontMatterSelection
    if isPendingEcho {
      return false
    }

    pendingSelectedRangeBindingValue = nil
    pendingFrontMatterBindingValue = nil
    lastCommittedSelectedRange = incomingRange
    lastCommittedIsFrontMatterSelection = incomingFrontMatterSelection
    rescheduleBindingFlushIfNeeded()
    return true
  }

  private func rescheduleBindingFlushIfNeeded() {
    if pendingTextBindingValue != nil
      || pendingSelectedRangeBindingValue != nil
      || pendingFrontMatterBindingValue != nil
    {
      scheduleBindingFlush()
    } else {
      bindingFlushTask?.cancel()
      bindingFlushTask = nil
    }
  }

  private func cancelPendingBindingWrites() {
    pendingTextBindingValue = nil
    pendingSelectedRangeBindingValue = nil
    pendingFrontMatterBindingValue = nil
    bindingFlushTask?.cancel()
    bindingFlushTask = nil
  }

  func enqueueTextBindingWrite(_ value: String) {
    representedText = value
    pendingTextBindingValue = value
    scheduleBindingFlush()
  }

  func enqueueSelectionBindingWrite(
    range: NSRange,
    isFrontMatterSelection: Bool
  ) {
    let rangeChanged = !NSEqualRanges(selectedRange, range)
    let frontMatterChanged = self.isFrontMatterSelection != isFrontMatterSelection
    guard
      rangeChanged || frontMatterChanged
        || pendingSelectedRangeBindingValue != nil
        || pendingFrontMatterBindingValue != nil
    else {
      return
    }
    pendingSelectedRangeBindingValue = range
    pendingFrontMatterBindingValue = isFrontMatterSelection
    scheduleBindingFlush()
  }

  func flushPendingBindingWrites(notifyingDocumentCommit: Bool = false) {
    let signpostState = syntaxHighlightSignposter.beginInterval("FlushEditorBindings")
    defer {
      syntaxHighlightSignposter.endInterval(
        "FlushEditorBindings",
        signpostState
      )
    }
    // Only convert the surviving document of a burst. SwiftUI and the
    // committed snapshot can then compare the same native UTF-8 storage.
    let nextText = pendingTextBindingValue.map { Self.nativeEditorSnapshot($0) }
    let previousText = lastCommittedText
    let nextSelectedRange = pendingSelectedRangeBindingValue
    let nextFrontMatterSelection = pendingFrontMatterBindingValue
    pendingTextBindingValue = nil
    pendingSelectedRangeBindingValue = nil
    pendingFrontMatterBindingValue = nil
    bindingFlushTask?.cancel()
    bindingFlushTask = nil

    if let nextText {
      if compositionBaseBody == nil { representedText = nextText }
      lastCommittedText = nextText
      if !MarkdownSourceEquality.matches(text, nextText) {
        text = nextText
      }
    }
    if let nextSelectedRange {
      lastCommittedSelectedRange = nextSelectedRange
      if !NSEqualRanges(selectedRange, nextSelectedRange) {
        selectedRange = nextSelectedRange
      }
    }
    if let nextFrontMatterSelection {
      lastCommittedIsFrontMatterSelection = nextFrontMatterSelection
      if isFrontMatterSelection != nextFrontMatterSelection {
        isFrontMatterSelection = nextFrontMatterSelection
      }
    }
    // SwiftUI onChange uses canonical equivalence and will not deliver a
    // normalization-only change. Forward that specific edit synchronously.
    if let nextText, !MarkdownSourceEquality.matches(previousText, nextText),
      notifyingDocumentCommit || previousText == nextText
    {
      onDocumentTextCommitted?(previousText, nextText)
    }
  }

  func scheduleBindingFlush() {
    bindingFlushTask?.cancel()
    let clock = bindingFlushClock
    bindingFlushTask = Task { @MainActor [weak self] in
      do {
        try await clock.sleep(for: DebounceIntervals.markdownBindingFlush)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.flushPendingBindingWrites()
    }
  }

  func waitForPendingBindingFlush() async {
    await bindingFlushTask?.value
  }
}
