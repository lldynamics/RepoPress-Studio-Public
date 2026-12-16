import AppKit
import PublishingCoreSupport
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorAppKitInteractionCoordinatorTests: MarkdownEditorAppKitInteractionTestCase
{
  func testLiteralBodyChangesSurviveBindingFlushAndTheNextEdit() {
    var text = "Café"
    var live = [String]()
    var committed = [String]()
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      bodyMarkdown: text, bodyUTF16Offset: 0,
      selectedRange: .constant(.init(location: 0, length: 0)),
      isFrontMatterSelection: .constant(false),
      comfortConfiguration: MarkdownEditorComfortConfiguration(), diagnostics: [],
      onStatisticsChanged: { _ in }, onPasteMessage: { _ in },
      onLiveBodyChange: { previous, updated in
        XCTAssertEqual(Array(previous.utf8), Array((live.last ?? "Café").utf8))
        live.append(updated)
      },
      onScrollPositionChanged: { _ in }, onDroppedFiles: { _ in }
    )
    coordinator.onDocumentTextCommitted = { _, next in committed.append(next) }
    let view = NSTextView()
    for value in ["Cafe\u{301}", "Cafe\u{301}!", "Café!"] {
      view.string = value
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
      coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
      XCTAssertEqual(Array(text.utf8), Array(value.utf8))
      XCTAssertEqual(live.last.map { Array($0.utf8) }, Array(value.utf8))
      XCTAssertEqual(committed.last.map { Array($0.utf8) }, Array(value.utf8))
    }
    XCTAssertEqual(live.count, 3)
    XCTAssertEqual(committed.count, 3)
    XCTAssertTrue(coordinator.updateRepresentedText("Cafe\u{301}!"))
  }

  func testEquivalentAppKitSelectionDoesNotRepublishSwiftUIBindings() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var selectionWriteCount = 0
    var frontMatterWriteCount = 0
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: { text = $0 }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: {
          selectionWriteCount += 1
          selectedRange = $0
        }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: {
          frontMatterWriteCount += 1
          isFrontMatterSelection = $0
        }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text
    textView.setSelectedRange(selectedRange)

    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )

    XCTAssertEqual(selectionWriteCount, 0)
    XCTAssertEqual(frontMatterWriteCount, 0)
  }

  func testLiveEditsCoalesceBindingsButCallLiveBodyObserverImmediately() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var textWriteCount = 0
    var selectionWriteCount = 0
    var frontMatterWriteCount = 0
    var liveBodyChanges: [(String, String)] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: {
          textWriteCount += 1
          text = $0
        }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: {
          selectionWriteCount += 1
          selectedRange = $0
        }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: {
          frontMatterWriteCount += 1
          isFrontMatterSelection = $0
        }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onLiveBodyChange: { previous, updated in
        liveBodyChanges.append((previous, updated))
      },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text

    for updatedText in ["正文一", "正文二"] {
      textView.string = updatedText
      coordinator.textDidChange(
        Notification(name: NSText.didChangeNotification, object: textView)
      )
    }
    textView.setSelectedRange(NSRange(location: 1, length: 0))
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )
    textView.setSelectedRange(NSRange(location: 2, length: 0))
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )

    XCTAssertEqual(text, "正文")
    XCTAssertEqual(selectedRange, NSRange(location: 0, length: 0))
    XCTAssertEqual(textWriteCount, 0)
    XCTAssertEqual(selectionWriteCount, 0)
    XCTAssertEqual(frontMatterWriteCount, 0)
    XCTAssertEqual(
      liveBodyChanges.map { $0.0 },
      ["正文", "正文一"]
    )
    XCTAssertEqual(
      liveBodyChanges.map { $0.1 },
      ["正文一", "正文二"]
    )

    coordinator.flushPendingBindingWrites()

    XCTAssertEqual(text, "正文二")
    XCTAssertEqual(selectedRange, NSRange(location: 2, length: 0))
    XCTAssertEqual(textWriteCount, 1)
    XCTAssertEqual(selectionWriteCount, 1)
    XCTAssertEqual(frontMatterWriteCount, 0)
  }

  func testMarkedTextCompositionSkipsPairingAndStagesCommittedBodyWithoutStaleBindingEcho() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var textWriteCount = 0
    var liveBodyChanges: [(String, String)] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: {
          textWriteCount += 1
          text = $0
        }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(
        automaticPairingEnabled: true
      ),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onLiveBodyChange: { previous, updated in
        liveBodyChanges.append((previous, updated))
      },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text
    textView.delegate = coordinator
    textView.setSelectedRange(selectedRange)

    // This models an IME preedit. The delegate must not turn a marked "(" into
    // "()" while the input method is still composing.
    textView.setMarkedText(
      "n",
      selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: 0, length: 0)
    )
    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertEqual(textView.markedRange(), NSRange(location: 0, length: 1))
    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: textView.markedRange(),
        replacementString: "("
      )
    )
    XCTAssertEqual(textView.string, "n正文")
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertEqual(coordinator.bodyMarkdown, "n正文")
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    XCTAssertTrue(liveBodyChanges.isEmpty)
    XCTAssertFalse(coordinator.updateRepresentedText("正文"))
    XCTAssertEqual(text, "正文")
    XCTAssertEqual(textWriteCount, 0)

    // Committing the preedit replaces only its marked range and clears the
    // marked state. textDidChange must publish this committed body immediately
    // to the live channel while the SwiftUI binding remains coalesced.
    textView.insertText("你", replacementRange: textView.markedRange())
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "你正文")
    XCTAssertEqual(liveBodyChanges.last?.1, "你正文")
    XCTAssertEqual(text, "正文")
    XCTAssertEqual(textWriteCount, 0)

    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(text, "你正文")
    XCTAssertEqual(textWriteCount, 1)
  }

  func testSimulatedIMEPreeditUpdatesReplacePreviousMarkedTextAndCommitSelection() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var textWriteCount = 0
    var liveBodyChanges: [(String, String)] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: {
          textWriteCount += 1
          text = $0
        }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(
        automaticPairingEnabled: true
      ),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onLiveBodyChange: { previous, updated in
        liveBodyChanges.append((previous, updated))
      },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480)
    )
    textView.string = text
    textView.delegate = coordinator
    textView.setSelectedRange(selectedRange)

    // This is a deterministic NSTextInputClient lifecycle simulation. It
    // exercises NSTextView's public marked-text calls, but does not prove a
    // live keyboard/input-source session in the real editor window.
    // Starting with a punctuation preedit also proves that automatic pairing
    // is disabled before the first marked-text update reaches the coordinator.
    textView.setMarkedText(
      "(",
      selectedRange: NSRange(location: 1, length: 0),
      replacementRange: selectedRange
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "(正文")
    XCTAssertEqual(textView.markedRange(), NSRange(location: 0, length: 1))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 1, length: 0))

    // Updating a preedit replaces the prior marked range rather than inserting
    // a second copy into the document.
    textView.setMarkedText(
      "ni",
      selectedRange: NSRange(location: 2, length: 0),
      replacementRange: textView.markedRange()
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "ni正文")
    XCTAssertEqual(coordinator.bodyMarkdown, "ni正文")
    XCTAssertTrue(liveBodyChanges.isEmpty)
    XCTAssertEqual(textView.markedRange(), NSRange(location: 0, length: 2))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 2, length: 0))

    // Candidate submission is the NSTextInputClient commit path: insertText
    // replaces the marked range, clears composition state, and leaves the
    // caret after the committed candidate. AppKit synchronously delivers the
    // resulting textDidChange notification, so do not dispatch a duplicate.
    textView.insertText("你", replacementRange: textView.markedRange())

    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "你正文")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 1, length: 0))
    XCTAssertEqual(
      liveBodyChanges.map { $0.1 },
      ["你正文"]
    )

    XCTAssertEqual(liveBodyChanges.first?.0, "正文")

    // A SwiftUI update carrying the old body/caret must not overwrite the
    // live committed NSTextView state before the trailing binding flush.
    XCTAssertFalse(coordinator.updateRepresentedText("正文"))
    XCTAssertFalse(
      coordinator.shouldApplyRepresentedSelection(
        selectedRange: NSRange(location: 0, length: 0),
        isFrontMatterSelection: false,
        in: textView
      )
    )
    XCTAssertEqual(textView.string, "你正文")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 1, length: 0))
    XCTAssertEqual(text, "正文")
    XCTAssertEqual(selectedRange, NSRange(location: 0, length: 0))
    XCTAssertEqual(textWriteCount, 0)

    coordinator.flushPendingBindingWrites()

    XCTAssertEqual(text, "你正文")
    XCTAssertEqual(selectedRange, NSRange(location: 1, length: 0))
    XCTAssertFalse(isFrontMatterSelection)
    XCTAssertEqual(textWriteCount, 1)
  }

  func testLongDocumentIMEPreeditKeepsHeightCacheUntilCommit() throws {
    _ = NSApplication.shared
    let source = (0..<120).map { index in
      "段落\(index) " + String(repeating: "中文输入与长文排版。", count: 15)
        + (index.isMultiple(of: 10) ? "\n```swift\nlet n = \(index)\n```\n![图](large.png)" : "")
    }.joined(separator: "\n\n")
    let coordinator = makeCoordinator(
      source: source,
      bodyMarkdown: source,
      bodyUTF16Offset: 0
    )
    let scrollView = MarkdownEditorScrollView(
      frame: NSRect(x: 0, y: 0, width: 680, height: 400)
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude)
    )
    textView.textContainer?.widthTracksTextView = false
    textView.textContainer?.heightTracksTextView = false
    textView.string = source
    scrollView.documentView = textView
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 680, height: 400),
      styleMask: .titled,
      backing: .buffered,
      defer: false
    )
    window.contentView = scrollView
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }
    window.layoutIfNeeded()
    let layoutManager = try XCTUnwrap(textView.textLayoutManager)
    layoutManager.ensureLayout(for: layoutManager.documentRange)
    scrollView.layout()
    scrollView.invalidateDocumentHeight(immediately: true)
    scrollView.layout()
    let initialHeight = try XCTUnwrap(scrollView.cachedDocumentHeightForTesting)
    XCTAssertGreaterThan(initialHeight, scrollView.contentSize.height)

    let insertion = NSMaxRange((source as NSString).range(of: "段落60 "))
    textView.setSelectedRange(NSRange(location: insertion, length: 0))
    textView.delegate = coordinator
    for preedit in ["n", "ni", "nihao"] {
      let replacement =
        textView.hasMarkedText()
        ? textView.markedRange() : textView.selectedRange()
      textView.setMarkedText(
        preedit,
        selectedRange: NSRange(location: (preedit as NSString).length, length: 0),
        replacementRange: replacement
      )
      coordinator.textDidChange(
        Notification(name: NSText.didChangeNotification, object: textView)
      )
      XCTAssertEqual(
        try XCTUnwrap(scrollView.cachedDocumentHeightForTesting), initialHeight, accuracy: 0.01)
      XCTAssertEqual(coordinator.statisticsFullScanCount, 0)
      XCTAssertEqual(coordinator.syntaxHighlightDebouncer.metrics.scheduledRequestCount, 0)
      XCTAssertEqual(coordinator.bodyMarkdown, textView.string)
    }
    XCTAssertNotNil(coordinator.pendingSyntaxParserEdit)
    textView.insertText("你好", replacementRange: textView.markedRange())
    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertTrue(textView.string.contains("段落60 你好"))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: insertion + 2, length: 0))
    XCTAssertNil(scrollView.cachedDocumentHeightForTesting)
    XCTAssertEqual(coordinator.syntaxHighlightDebouncer.metrics.scheduledRequestCount, 1)
    coordinator.flushPendingBindingWrites()
  }

  func testSimulatedIMECancelAndUnmarkPathsClearMarkedStateWithoutBindingEcho() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var textWriteCount = 0
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: {
          textWriteCount += 1
          text = $0
        }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(
        automaticPairingEnabled: true
      ),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480)
    )
    textView.string = text
    textView.delegate = coordinator
    textView.setSelectedRange(selectedRange)

    // Build a preedit, then exercise NSTextInputClient's unmarkText path.
    textView.setMarkedText(
      "ni",
      selectedRange: NSRange(location: 2, length: 0),
      replacementRange: selectedRange
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )
    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "ni正文")

    // AppKit synchronously delivers textDidChange while unmarking, so this
    // call exercises the real notification path without a duplicate dispatch.
    textView.unmarkText()

    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "ni正文")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 2, length: 0))
    XCTAssertEqual(text, "正文")
    XCTAssertEqual(textWriteCount, 0)

    // A cancelled composition is represented by replacing the marked range
    // with an empty string. This is separate from unmarkText: cancellation
    // must restore the original body and caret, with no stale binding echo.
    textView.setSelectedRange(NSRange(location: 2, length: 0))
    textView.setMarkedText(
      "hao",
      selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: 2, length: 0)
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )
    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "nihao正文")

    let cancellationRange = textView.markedRange()
    textView.setMarkedText(
      "",
      // NSTextView interprets selectedRange relative to replacementRange for
      // an empty marked-text cancellation, so zero means the range's start.
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: cancellationRange
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertFalse(textView.hasMarkedText())
    XCTAssertEqual(textView.string, "ni正文")
    XCTAssertEqual(
      textView.selectedRange(),
      NSRange(location: cancellationRange.location, length: 0)
    )
    XCTAssertFalse(coordinator.updateRepresentedText("正文"))
    coordinator.flushPendingBindingWrites()

    XCTAssertEqual(text, "ni正文")
    XCTAssertEqual(selectedRange, NSRange(location: cancellationRange.location, length: 0))
    XCTAssertFalse(isFrontMatterSelection)
    XCTAssertEqual(textWriteCount, 1)
  }

  func testFrontMatterSelectionBindingCoalescesUntilExplicitFlush() {
    var text = "---\n正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var selectionWriteCount = 0
    var frontMatterWriteCount = 0
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      bodyMarkdown: "正文",
      bodyUTF16Offset: 4,
      selectedRange: Binding(
        get: { selectedRange },
        set: {
          selectionWriteCount += 1
          selectedRange = $0
        }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: {
          frontMatterWriteCount += 1
          isFrontMatterSelection = $0
        }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )

    XCTAssertFalse(isFrontMatterSelection)
    XCTAssertEqual(frontMatterWriteCount, 0)
    coordinator.flushPendingBindingWrites()

    XCTAssertTrue(isFrontMatterSelection)
    XCTAssertEqual(selectionWriteCount, 0)
    XCTAssertEqual(frontMatterWriteCount, 1)
  }

  func testEditorBindingAndStatisticsPublishOnSeparateIdleEdges() async throws {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    var deliveredStatistics: [MarkdownEditorStatistics] = []
    let clock = ManualClock()
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      bindingFlushClock: clock,
      statisticsClock: clock,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { deliveredStatistics.append($0) },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = "正文一"
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    await clock.waitForSleepCount(2)
    clock.advance(by: DebounceIntervals.markdownBindingFlush - .milliseconds(1))
    XCTAssertEqual(text, "正文")
    XCTAssertTrue(deliveredStatistics.isEmpty)

    clock.advance(by: .milliseconds(1))
    await coordinator.waitForPendingBindingFlush()
    XCTAssertEqual(text, "正文一")
    XCTAssertTrue(deliveredStatistics.isEmpty)

    clock.advance(by: .milliseconds(260))
    await coordinator.waitForPendingStatisticsDelivery()
    XCTAssertEqual(deliveredStatistics.last?.characterCount, 3)
  }

  func testStaleSwiftUIEchoDoesNotReplaceLiveTextButExternalTextCancelsPendingWrite() {
    var text = "正文"
    var textWriteCount = 0
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: {
          textWriteCount += 1
          text = $0
        }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(get: { NSRange(location: 0, length: 0) }, set: { _ in }),
      isFrontMatterSelection: Binding(get: { false }, set: { _ in }),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = "正文*"
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertFalse(coordinator.updateRepresentedText("正文"))
    XCTAssertFalse(coordinator.updateRepresentedText("正文*"))
    XCTAssertTrue(coordinator.updateRepresentedText("外部正文"))
    coordinator.flushPendingBindingWrites()

    XCTAssertEqual(text, "正文")
    XCTAssertEqual(textWriteCount, 0)
  }

  func testLongDocumentEchoesKeepNativeEditsUntilAnExternalReplacement() {
    let prefix = String(repeating: "正文🚀\r\n", count: 12_000)
    let committed = prefix + "甲"
    let coordinator = makeCoordinator(
      source: committed, bodyMarkdown: committed, bodyUTF16Offset: 0)
    let storage = NSMutableAttributedString(string: committed)
    let tail = NSRange(location: prefix.utf16.count, length: 1)
    for replacement in ["乙", "甲", "丙"] {
      storage.replaceCharacters(in: tail, with: replacement)
      coordinator.enqueueTextBindingWrite(storage.string)
      coordinator.enqueueSelectionBindingWrite(range: tail, isFrontMatterSelection: false)
      XCTAssertFalse(coordinator.updateRepresentedText(committed))
      XCTAssertFalse(coordinator.updateRepresentedText(prefix + replacement))
      XCTAssertEqual(coordinator.pendingTextBindingValue, storage.string)
      XCTAssertEqual(coordinator.pendingSelectedRangeBindingValue, tail)
    }

    let external = prefix + "丁"
    XCTAssertTrue(coordinator.updateRepresentedText(external))
    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(coordinator.representedText, external)
    XCTAssertEqual(coordinator.text, committed)
    XCTAssertEqual(coordinator.selectedRange, NSRange(location: 0, length: 0))
  }

  func testComposerBodyComparisonPreservesUnicodeAndRequiresTheWholeBody() {
    let prefix = "---\ntitle: 🚀\n---\n"
    let offset = prefix.utf16.count
    let body = String(repeating: "中文🚀\r\n", count: 12_000) + "é"
    let document = prefix + body
    func matches(_ value: String, at position: Int) -> Bool {
      MacMarkdownComposerView.documentBodyMatches(value, in: document, atUTF16Offset: position)
    }
    XCTAssertTrue(matches(body, at: offset))
    XCTAssertFalse(matches(body.decomposedStringWithCanonicalMapping, at: offset))
    XCTAssertTrue(matches(body.precomposedStringWithCanonicalMapping, at: offset))
    XCTAssertFalse(matches(String(body.dropLast()) + "è", at: offset))
    XCTAssertFalse(matches("é", at: offset))
    XCTAssertFalse(matches("", at: offset))
    XCTAssertTrue(matches("", at: document.utf16.count))
    XCTAssertFalse(matches(body, at: -1))
    XCTAssertFalse(matches("", at: document.utf16.count + 1))
  }

  func testStaleSwiftUISelectionEchoDoesNotReplaceNewerAppKitCaret() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(get: { selectedRange }, set: { selectedRange = $0 }),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = "正文\n"
    textView.setSelectedRange(NSRange(location: 3, length: 0))
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    textView.string = "正文\n/"
    textView.setSelectedRange(NSRange(location: 4, length: 0))
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    // The delayed document bridge has not committed either local selection,
    // so its companion selection remains the original `{0, 0}`. AppKit is
    // already at the second edit's caret and must retain that live selection.
    XCTAssertFalse(
      coordinator.shouldApplyRepresentedSelection(
        selectedRange: NSRange(location: 0, length: 0),
        isFrontMatterSelection: false,
        in: textView
      )
    )
    XCTAssertEqual(textView.string, "正文\n/")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 4, length: 0))
  }

  func testCommittedSelectionEchoAfterFlushKeepsNewerCaretAndAcceptsExternalSelection() {
    let header = "---\ntitle: Selection ordering\n---\n"
    let body = "正文\n最后一段"
    var text = header + body
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      bodyMarkdown: body,
      bodyUTF16Offset: (header as NSString).length,
      selectedRange: Binding(get: { selectedRange }, set: { selectedRange = $0 }),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text + "\n/"
    let oldBodySelection = NSRange(location: 2, length: 0)
    textView.setSelectedRange(
      NSRange(location: (header as NSString).length + oldBodySelection.location, length: 0)
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )
    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(selectedRange, oldBodySelection)
    XCTAssertNil(coordinator.pendingTextBindingValue)
    XCTAssertNil(coordinator.pendingSelectedRangeBindingValue)

    // TextKit can finish moving the native caret after textDidChange has
    // committed its earlier range, before the selection delegate fires.
    // A SwiftUI redraw in that gap must not restore and reveal the old range.
    let documentEnd = NSRange(location: (textView.string as NSString).length, length: 0)
    textView.setSelectedRange(documentEnd)
    XCTAssertFalse(
      coordinator.shouldApplyRepresentedSelection(
        selectedRange: oldBodySelection,
        isFrontMatterSelection: false,
        in: textView
      )
    )
    XCTAssertEqual(textView.selectedRange(), documentEnd)

    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )
    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(
      selectedRange,
      NSRange(location: ((body + "\n/") as NSString).length, length: 0)
    )
    XCTAssertFalse(isFrontMatterSelection)
    XCTAssertTrue(
      coordinator.shouldApplyRepresentedSelection(
        selectedRange: selectedRange,
        isFrontMatterSelection: false,
        in: textView
      ),
      "A matching body-relative selection must account for the Front Matter offset."
    )
    XCTAssertTrue(
      coordinator.shouldApplyRepresentedSelection(
        selectedRange: NSRange(location: 1, length: 1),
        isFrontMatterSelection: false,
        in: textView
      ),
      "A distinct external selection must still be accepted after a local commit."
    )
  }

  func testDismantleCommitsTextWithoutPublishingTransientSelectionState() {
    let originalText = "---\ntitle: 示例\n---\n正文"
    let bodyOffset = (originalText as NSString).range(of: "正文").location
    var text = originalText
    var selectedRange = NSRange(location: 0, length: 0)
    var textWriteCount = 0
    var selectionWriteCount = 0
    var frontMatterWriteCount = 0
    var documentCommits: [String] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: {
          textWriteCount += 1
          text = $0
        }
      ),
      bodyMarkdown: "正文",
      bodyUTF16Offset: bodyOffset,
      selectedRange: Binding(
        get: { selectedRange },
        set: {
          selectionWriteCount += 1
          selectedRange = $0
        }
      ),
      isFrontMatterSelection: Binding(
        get: { true }, set: { _ in frontMatterWriteCount += 1 }),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    coordinator.onDocumentTextCommitted = { previous, next in
      XCTAssertEqual(previous, originalText)
      documentCommits.append(next)
    }
    let textView = NSTextView()
    textView.string = originalText + "最后一个字"
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )
    let finalSelection = NSRange(location: 3, length: 2)
    textView.setSelectedRange(
      NSRange(location: bodyOffset + finalSelection.location, length: finalSelection.length)
    )
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )
    XCTAssertEqual(coordinator.pendingFrontMatterBindingValue, false)
    let scrollView = NSScrollView()
    scrollView.documentView = textView

    let newerSelection = NSRange(location: 1, length: 0)
    selectedRange = newerSelection
    MacMarkdownTextView.dismantleNSView(scrollView, coordinator: coordinator)

    XCTAssertEqual(text, originalText + "最后一个字")
    XCTAssertEqual(textWriteCount, 1)
    XCTAssertEqual(documentCommits, [text])
    XCTAssertEqual(selectedRange, newerSelection)
    XCTAssertEqual(selectionWriteCount, 0)
    XCTAssertEqual(frontMatterWriteCount, 0)
    XCTAssertNil(coordinator.bindingFlushTask)
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    XCTAssertEqual(textWriteCount, 1)
    XCTAssertEqual(selectionWriteCount, 0)
    XCTAssertEqual(frontMatterWriteCount, 0)
    XCTAssertEqual(documentCommits, [text])
  }

  func testAutomaticPairingUsesLiveTextViewUndoableInsertionPath() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: { text = $0 }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(
        automaticPairingEnabled: true
      ),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text
    textView.delegate = coordinator
    textView.setSelectedRange(selectedRange)

    let shouldApplyDefaultInsertion = coordinator.textView(
      textView,
      shouldChangeTextIn: selectedRange,
      replacementString: "("
    )

    XCTAssertFalse(shouldApplyDefaultInsertion)
    XCTAssertEqual(textView.string, "()正文")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 1, length: 0))
    XCTAssertEqual(
      coordinator.pendingSelectedRangeBindingValue,
      NSRange(location: 1, length: 0)
    )
    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(selectedRange, NSRange(location: 1, length: 0))
    XCTAssertFalse(isFrontMatterSelection)
  }

  func testAutomaticPairingRegistersOneUndoStepAndRestoresOriginalSelection() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(get: { text }, set: { text = $0 }),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(
        automaticPairingEnabled: true
      ),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView(
      frame: NSRect(x: 0, y: 0, width: 640, height: 480)
    )
    textView.allowsUndo = true
    textView.string = text
    textView.delegate = coordinator
    textView.setSelectedRange(selectedRange)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = textView
    window.makeFirstResponder(textView)
    defer { window.orderOut(nil) }

    // Go through NSTextView's real insertion route so the delegate callback,
    // paired insertion, and AppKit undo registration are exercised together.
    textView.insertText("(", replacementRange: selectedRange)
    XCTAssertEqual(textView.string, "()正文")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 1, length: 0))
    XCTAssertTrue(textView.undoManager?.canUndo == true)

    textView.undoManager?.undo()

    XCTAssertEqual(textView.string, "正文")
    XCTAssertEqual(textView.selectedRange(), selectedRange)
    XCTAssertFalse(textView.undoManager?.canUndo == true)
  }

  func testAutomaticPairingCanBeDisabled() {
    var text = "正文"
    var selectedRange = NSRange(location: 0, length: 0)
    var isFrontMatterSelection = false
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { text },
        set: { text = $0 }
      ),
      bodyMarkdown: text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(
        automaticPairingEnabled: false
      ),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = text
    textView.delegate = coordinator

    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: selectedRange,
        replacementString: "("
      )
    )
    XCTAssertEqual(textView.string, "正文")
  }

  func testLiveBodyUsesActualCommittedReplacementAfterUnicodeFrontMatter() throws {
    let header = "---\r\ntitle: 🌲\r\n---\r\n\r\n"
    let body = "👩🏽‍💻\r\ne\u{301}草稿\r\n"
    let previous = header + body
    let range = (previous as NSString).range(of: "草稿")
    let edit = MarkdownTextEdit(previousText: previous, replacedRange: range)
    for replacement in ["", "已完成🌱", "草稿\r\n下一行"] {
      let expected = body.replacingOccurrences(of: "草稿", with: replacement)
      let result = try XCTUnwrap(
        MacMarkdownTextView.Coordinator.bodyMarkdown(
          byApplying: edit, to: body, bodyUTF16Offset: header.utf16.count,
          updatedDocument: header + expected))
      XCTAssertTrue(result.utf8.elementsEqual(expected.utf8))
    }
    XCTAssertNil(
      MacMarkdownTextView.Coordinator.bodyMarkdown(
        byApplying: edit, to: body.replacingOccurrences(of: "草稿", with: "过期"),
        bodyUTF16Offset: header.utf16.count, updatedDocument: previous))
  }

  func testBodyEditKeepsExistingFrontMatterBoundary() {
    let source = "---\r\ntitle: Draft\r\n---\r\n\r\n正文"
    let sourceText = source as NSString
    let bodyRange = sourceText.range(of: "正文")
    let coordinator = makeCoordinator(
      source: source,
      bodyMarkdown: "正文",
      bodyUTF16Offset: bodyRange.location
    )
    let textView = NSTextView()
    textView.string = source
    textView.delegate = coordinator
    let editRange = NSRange(location: bodyRange.location, length: 1)

    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: editRange,
        replacementString: "改"
      )
    )
    let updated = sourceText.replacingCharacters(in: editRange, with: "改")
    textView.string = updated
    textView.setSelectedRange(NSRange(location: editRange.location + 1, length: 0))
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertEqual(coordinator.bodyUTF16Offset, bodyRange.location)
    XCTAssertEqual(coordinator.bodyMarkdown, "改文")
    coordinator.invalidateHighlightedTextCache()
  }

  func testFrontMatterEditRecomputesBoundaryWithoutChangingBody() {
    let source = "---\ntitle: Old\n---\n\n正文"
    let sourceText = source as NSString
    let originalBodyRange = sourceText.range(of: "正文")
    let coordinator = makeCoordinator(
      source: source,
      bodyMarkdown: "正文",
      bodyUTF16Offset: originalBodyRange.location
    )
    let textView = NSTextView()
    textView.string = source
    textView.delegate = coordinator
    let editRange = sourceText.range(of: "Old")
    let replacement = "A much longer title"

    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: editRange,
        replacementString: replacement
      )
    )
    let updated = sourceText.replacingCharacters(in: editRange, with: replacement)
    textView.string = updated
    textView.setSelectedRange(
      NSRange(location: editRange.location + (replacement as NSString).length, length: 0)
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertEqual(
      coordinator.bodyUTF16Offset,
      (updated as NSString).range(of: "正文").location
    )
    XCTAssertEqual(coordinator.bodyMarkdown, "正文")
    coordinator.invalidateHighlightedTextCache()
  }

  func testInvalidFrontMatterSuppressesLiveBodyChangesUntilDocumentIsValidated() {
    let source = "---\ntitle: Old\n---\n\n正文"
    let sourceText = source as NSString
    let originalBodyRange = sourceText.range(of: "正文")
    var boundText = source
    var selectedRange = NSRange(location: originalBodyRange.location, length: 0)
    var isFrontMatterSelection = false
    var liveBodyChanges: [(String, String)] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { boundText },
        set: { boundText = $0 }
      ),
      bodyMarkdown: "正文",
      bodyUTF16Offset: originalBodyRange.location,
      selectedRange: Binding(
        get: { selectedRange },
        set: { selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { isFrontMatterSelection },
        set: { isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onLiveBodyChange: { previous, updated in
        liveBodyChanges.append((previous, updated))
      },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in }
    )
    let textView = NSTextView()
    textView.string = source
    textView.delegate = coordinator

    let closingDelimiterRange = sourceText.range(of: "---", options: .backwards)
    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: closingDelimiterRange,
        replacementString: "--x"
      )
    )
    let invalidDocument = sourceText.replacingCharacters(
      in: closingDelimiterRange,
      with: "--x"
    )
    textView.string = invalidDocument
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertFalse(coordinator.hasValidDocumentBodyMapping)
    XCTAssertTrue(coordinator.isAwaitingDocumentValidation)
    XCTAssertEqual(coordinator.bodyMarkdown, "正文")
    XCTAssertTrue(liveBodyChanges.isEmpty)

    coordinator.flushPendingBindingWrites()
    coordinator.updateDocumentContext(
      bodyMarkdown: "正文",
      bodyUTF16Offset: originalBodyRange.location,
      allowsLiveBodyChanges: false,
      attachments: [],
      in: textView
    )

    let invalidSource = invalidDocument as NSString
    let invalidBodyRange = invalidSource.range(of: "正文")
    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: invalidBodyRange,
        replacementString: "新正文"
      )
    )
    let invalidDocumentWithEditedBody = invalidSource.replacingCharacters(
      in: invalidBodyRange,
      with: "新正文"
    )
    textView.string = invalidDocumentWithEditedBody
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertEqual(coordinator.bodyMarkdown, "正文")
    XCTAssertTrue(liveBodyChanges.isEmpty)

    coordinator.flushPendingBindingWrites()
    coordinator.updateDocumentContext(
      bodyMarkdown: "正文",
      bodyUTF16Offset: originalBodyRange.location,
      allowsLiveBodyChanges: false,
      attachments: [],
      in: textView
    )

    let recoverableSource = invalidDocumentWithEditedBody as NSString
    let brokenDelimiterRange = recoverableSource.range(of: "--x", options: .backwards)
    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: brokenDelimiterRange,
        replacementString: "---"
      )
    )
    let recoveredDocument = recoverableSource.replacingCharacters(
      in: brokenDelimiterRange,
      with: "---"
    )
    textView.string = recoveredDocument
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertTrue(coordinator.hasValidDocumentBodyMapping)
    XCTAssertEqual(coordinator.bodyMarkdown, "新正文")
    XCTAssertTrue(liveBodyChanges.isEmpty)

    coordinator.flushPendingBindingWrites()
    let recoveredBodyRange = (recoveredDocument as NSString).range(of: "新正文")
    coordinator.updateDocumentContext(
      bodyMarkdown: "新正文",
      bodyUTF16Offset: recoveredBodyRange.location,
      allowsLiveBodyChanges: true,
      attachments: [],
      in: textView
    )

    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: recoveredBodyRange,
        replacementString: "已恢复正文"
      )
    )
    textView.string = (recoveredDocument as NSString).replacingCharacters(
      in: recoveredBodyRange,
      with: "已恢复正文"
    )
    coordinator.textDidChange(
      Notification(name: NSText.didChangeNotification, object: textView)
    )

    XCTAssertEqual(liveBodyChanges.count, 1)
    XCTAssertEqual(liveBodyChanges.first?.0, "新正文")
    XCTAssertEqual(liveBodyChanges.first?.1, "已恢复正文")
    coordinator.invalidateHighlightedTextCache()
  }

}
