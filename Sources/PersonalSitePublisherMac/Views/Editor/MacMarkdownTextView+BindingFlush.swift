import AppKit
import OSLog
import PublishingCoreSupport

extension MacMarkdownTextView.Coordinator {
  func updateRepresentedText(_ text: String) -> Bool {
    if let pendingTextBindingValue {
      if text == pendingTextBindingValue || text == lastCommittedText {
        return false
      }
      cancelPendingBindingWrites()
    }
    guard representedText != text else { return false }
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
    let nextText = pendingTextBindingValue
    let previousText = lastCommittedText
    let nextSelectedRange = pendingSelectedRangeBindingValue
    let nextFrontMatterSelection = pendingFrontMatterBindingValue
    pendingTextBindingValue = nil
    pendingSelectedRangeBindingValue = nil
    pendingFrontMatterBindingValue = nil
    bindingFlushTask?.cancel()
    bindingFlushTask = nil

    if let nextText {
      representedText = nextText
      lastCommittedText = nextText
      if text != nextText {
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
    if notifyingDocumentCommit, let nextText, previousText != nextText {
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
