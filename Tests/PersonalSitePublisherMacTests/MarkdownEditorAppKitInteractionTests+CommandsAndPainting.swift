import AppKit
import PublishingMarkdownCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorAppKitInteractionCommandAndPaintingTests:
  MarkdownEditorAppKitInteractionTestCase
{
  func testSlashCommandTextUsesUTF16OffsetsForEmojiAndComposedCharacters() {
    let emojiBody = "😀\n/ti"
    let emojiCaret = (emojiBody as NSString).length
    XCTAssertEqual(
      MarkdownSlashCommandText.query(in: emojiBody, caretUTF16Location: emojiCaret),
      "ti"
    )
    XCTAssertEqual(
      MarkdownSlashCommandText.replacementRange(
        in: emojiBody,
        caretUTF16Location: emojiCaret
      ),
      NSRange(location: 3, length: 3)
    )

    let composedBody = "e\u{301}\n/h"
    let composedCaret = (composedBody as NSString).length
    XCTAssertEqual(
      MarkdownSlashCommandText.query(in: composedBody, caretUTF16Location: composedCaret),
      "h"
    )
    XCTAssertEqual(
      MarkdownSlashCommandText.replacementRange(
        in: composedBody,
        caretUTF16Location: composedCaret
      ),
      NSRange(location: 3, length: 2)
    )
  }

  func testSlashCommandTextRejectsOutOfBoundsCaret() {
    let body = "正文/"
    let length = (body as NSString).length
    XCTAssertNil(MarkdownSlashCommandText.query(in: body, caretUTF16Location: length + 1))
    XCTAssertNil(MarkdownSlashCommandText.replacementRange(in: body, caretUTF16Location: 0))
  }

  func testSlashCommandTextIgnoresFencedCodeBlocksUntilClosed() {
    let unclosedBacktick = "```bash\n/usr/bin/env"
    let unclosedCaret = (unclosedBacktick as NSString).length
    XCTAssertNil(
      MarkdownSlashCommandText.query(in: unclosedBacktick, caretUTF16Location: unclosedCaret)
    )
    XCTAssertNil(
      MarkdownSlashCommandText.replacementRange(
        in: unclosedBacktick,
        caretUTF16Location: unclosedCaret
      )
    )

    let unclosedTilde = "~~~sh\n/bin/zsh"
    XCTAssertNil(
      MarkdownSlashCommandText.query(
        in: unclosedTilde,
        caretUTF16Location: (unclosedTilde as NSString).length
      )
    )

    let closedFence = "```bash\n/usr/bin/env\n```\n/table"
    let closedCaret = (closedFence as NSString).length
    XCTAssertEqual(
      MarkdownSlashCommandText.query(in: closedFence, caretUTF16Location: closedCaret),
      "table"
    )

    let inlineCode = "```inline```\n/h1"
    XCTAssertEqual(
      MarkdownSlashCommandText.query(
        in: inlineCode,
        caretUTF16Location: (inlineCode as NSString).length
      ),
      "h1"
    )
  }

  func testSlashCommandKeyResolutionPassesThroughAndDismissesWhenFilteredListIsEmpty() {
    XCTAssertEqual(
      MarkdownSlashCommandSelection.resolveKey(
        .select,
        isPresented: true,
        currentIndex: 0,
        filteredItemCount: 0
      ),
      .passThroughAndDismiss
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.resolveKey(
        .moveDown,
        isPresented: true,
        currentIndex: 0,
        filteredItemCount: 0
      ),
      .passThroughAndDismiss
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.resolveKey(
        .dismiss,
        isPresented: true,
        currentIndex: 0,
        filteredItemCount: 0
      ),
      .dismiss
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.resolveKey(
        .select,
        isPresented: true,
        currentIndex: 1,
        filteredItemCount: 3
      ),
      .selectItem(1)
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.resolveKey(
        .select,
        isPresented: false,
        currentIndex: 0,
        filteredItemCount: 3
      ),
      .notPresented
    )
  }

  func testSlashCommandKeyRoutingDoesNotInterceptActiveIMEMarkedText() throws {
    let textView = makeTextView()
    textView.string = "/"
    textView.setMarkedText(
      "biaoge",
      selectedRange: NSRange(location: 6, length: 0),
      replacementRange: NSRange(location: 1, length: 0)
    )
    XCTAssertTrue(textView.hasMarkedText())

    var receivedKeys: [MarkdownSlashCommandKey] = []
    textView.slashCommandKeyHandler = { key in
      receivedKeys.append(key)
      return true
    }

    for keyCode: UInt16 in [126, 125, 36, 53] {
      let event = try XCTUnwrap(makeKeyEvent(keyCode: keyCode))
      textView.keyDown(with: event)
    }
    XCTAssertTrue(receivedKeys.isEmpty)
  }

  func testSlashCommandKeyRoutingDoesNotFallThroughToTextEditing() throws {
    let textView = makeTextView()
    textView.string = "原文"
    var receivedKeys: [MarkdownSlashCommandKey] = []
    textView.slashCommandKeyHandler = { key in
      receivedKeys.append(key)
      return true
    }

    let downEvent = try XCTUnwrap(makeKeyEvent(keyCode: 125))
    let returnEvent = try XCTUnwrap(makeKeyEvent(keyCode: 36))
    textView.keyDown(with: downEvent)
    textView.keyDown(with: returnEvent)

    XCTAssertEqual(receivedKeys, [.moveDown, .select])
    XCTAssertEqual(textView.string, "原文")
  }

  func testSlashCommandKeyRoutingConsumesUpAndEscapeWithoutEditing() throws {
    let textView = makeTextView()
    textView.string = "原文"
    var receivedKeys: [MarkdownSlashCommandKey] = []
    textView.slashCommandKeyHandler = { key in
      receivedKeys.append(key)
      return true
    }

    let upEvent = try XCTUnwrap(makeKeyEvent(keyCode: 126))
    let escapeEvent = try XCTUnwrap(makeKeyEvent(keyCode: 53))
    textView.keyDown(with: upEvent)
    textView.keyDown(with: escapeEvent)

    XCTAssertEqual(receivedKeys, [.moveUp, .dismiss])
    XCTAssertEqual(textView.string, "原文")
  }

  func testSlashCommandSelectionWrapsAtBoundariesAndHandlesEmptyLists() {
    XCTAssertEqual(
      MarkdownSlashCommandSelection.move(
        currentIndex: 0,
        itemCount: 3,
        direction: .moveUp
      ),
      2
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.move(
        currentIndex: 2,
        itemCount: 3,
        direction: .moveDown
      ),
      0
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.move(
        currentIndex: 99,
        itemCount: 3,
        direction: .moveDown
      ),
      0
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.move(
        currentIndex: -1,
        itemCount: 3,
        direction: .moveUp
      ),
      2
    )
    XCTAssertEqual(
      MarkdownSlashCommandSelection.move(
        currentIndex: 0,
        itemCount: 0,
        direction: .moveDown
      ),
      0
    )
  }

  func testSlashCommandFilteringKeepsSelectedIndexWithinBounds() {
    let items = [
      SlashCommandItem(id: "h1", title: "一级标题", subtitle: "#", systemImage: "textformat") {},
      SlashCommandItem(id: "quote", title: "引用块", subtitle: ">", systemImage: "text.quote") {},
    ]
    XCTAssertEqual(
      MarkdownSlashCommandMenu.filteredItems(from: items, matching: "quote").map(\.id),
      ["quote"]
    )
    XCTAssertTrue(
      MarkdownSlashCommandMenu.filteredItems(from: items, matching: "missing").isEmpty
    )
  }

  func testSlashCommandKeyRoutingLeavesModifiedKeysToTextView() throws {
    let textView = DroppableMarkdownTextView(
      frame: NSRect(x: 0, y: 0, width: 320, height: 180),
      textContainer: nil
    )
    var receivedKeys: [MarkdownSlashCommandKey] = []
    textView.slashCommandKeyHandler = { key in
      receivedKeys.append(key)
      return true
    }

    let commandDown = try XCTUnwrap(
      makeKeyEvent(keyCode: 125, modifiers: [.command])
    )
    textView.keyDown(with: commandDown)

    XCTAssertTrue(receivedKeys.isEmpty)
    XCTAssertEqual(
      MarkdownSlashCommandKey.from(keyCode: 125, modifiers: [.function]),
      .moveDown
    )
    XCTAssertEqual(
      MarkdownSlashCommandKey.from(keyCode: 76, modifiers: [.numericPad]),
      .select
    )
  }

  func testNativeModifiedNavigationAndCommandPaletteShortcutsBypassLineEditing() throws {
    let textView = makeTextView()
    textView.string = "第一段\n第二段"
    var receivedCommands: [MarkdownLineEditingCommand] = []
    textView.markdownLineEditingHandler = { _, command in
      receivedCommands.append(command)
      return true
    }

    let events = [
      try XCTUnwrap(makeKeyEvent(keyCode: 126, modifiers: [.option])),
      try XCTUnwrap(makeKeyEvent(keyCode: 125, modifiers: [.option])),
      try XCTUnwrap(makeKeyEvent(keyCode: 126, modifiers: [.shift, .option])),
      try XCTUnwrap(makeKeyEvent(keyCode: 125, modifiers: [.shift, .option])),
      try XCTUnwrap(
        makeKeyEvent(
          keyCode: 40,
          modifiers: [.command, .shift],
          characters: "K",
          charactersIgnoringModifiers: "k"
        )
      ),
    ]

    for event in events {
      textView.keyDown(with: event)
    }

    XCTAssertTrue(receivedCommands.isEmpty)
    XCTAssertEqual(textView.string, "第一段\n第二段")
  }

  func testInlineAIRequestShortcutInvokesHandlerAndConsumesOptionBackslash() throws {
    let textView = makeTextView()
    textView.string = "原文"
    var requestCount = 0
    textView.inlineAIRequestHandler = {
      requestCount += 1
    }

    let event = try XCTUnwrap(
      makeKeyEvent(
        keyCode: 0x2A,
        modifiers: [.option],
        characters: "«",
        charactersIgnoringModifiers: "\\"
      )
    )
    textView.keyDown(with: event)

    XCTAssertEqual(requestCount, 1)
    XCTAssertEqual(textView.string, "原文")
  }

  func testRepeatedInlineAIRequestShortcutIsConsumedWithoutRequestingAgain() throws {
    let textView = makeTextView()
    textView.string = "原文"
    var requestCount = 0
    textView.inlineAIRequestHandler = {
      requestCount += 1
    }

    let event = try XCTUnwrap(
      makeKeyEvent(
        keyCode: 0x2A,
        modifiers: [.option],
        characters: "«",
        charactersIgnoringModifiers: "\\",
        isARepeat: true
      )
    )
    textView.keyDown(with: event)

    XCTAssertEqual(requestCount, 0)
    XCTAssertEqual(textView.string, "原文")
  }

  func testPlainAndExtraModifiedBackslashDoNotRequestInlineAI() throws {
    let textView = makeTextView()
    var requestCount = 0
    textView.inlineAIRequestHandler = {
      requestCount += 1
    }

    let plainEvent = try XCTUnwrap(
      makeKeyEvent(
        keyCode: 0x2A,
        characters: "\\",
        charactersIgnoringModifiers: "\\"
      )
    )
    let shiftedOptionEvent = try XCTUnwrap(
      makeKeyEvent(
        keyCode: 0x2A,
        modifiers: [.shift, .option],
        characters: "»",
        charactersIgnoringModifiers: "\\"
      )
    )
    textView.keyDown(with: plainEvent)
    textView.keyDown(with: shiftedOptionEvent)

    XCTAssertEqual(requestCount, 0)
  }

  func testTabWithGhostTextKeepsAcceptanceRouteSeparateFromInlineAIRequest() throws {
    let textView = makeTextView()
    var acceptedCount = 0
    var requestCount = 0
    textView.ghostTextAcceptHandler = {
      acceptedCount += 1
      return true
    }
    textView.inlineAIRequestHandler = {
      requestCount += 1
    }

    let tabEvent = try XCTUnwrap(
      makeKeyEvent(
        keyCode: 48,
        characters: "\t",
        charactersIgnoringModifiers: "\t"
      )
    )
    textView.keyDown(with: tabEvent)

    XCTAssertEqual(acceptedCount, 1)
    XCTAssertEqual(requestCount, 0)
  }

  func testComfortDefaultsLeaveParagraphFocusOff() {
    XCTAssertFalse(MarkdownEditorComfortConfiguration.defaultParagraphFocusEnabled)
  }

  func testSelectionInvalidationOnlyIncludesMarkersWhoseActiveRunChanged() {
    let source = "**first** plain **second**"
    let sourceValue = source as NSString
    let firstRun = sourceValue.range(of: "**first**")
    let secondRun = sourceValue.range(of: "**second**")
    let index = MarkdownSyntaxHighlightRunIndex(runs: [
      MarkdownSyntaxHighlightRun(style: .bold, range: firstRun),
      MarkdownSyntaxHighlightRun(style: .bold, range: secondRun),
    ])

    let ranges = MarkdownSyntaxSelectionInvalidationPlan.ranges(
      in: source,
      runIndex: index,
      previousSelection: NSRange(location: firstRun.location + 3, length: 0),
      currentSelection: NSRange(location: secondRun.location + 3, length: 0),
      paintedRange: NSRange(location: 0, length: sourceValue.length)
    )

    XCTAssertEqual(
      ranges,
      [
        NSRange(location: firstRun.location, length: 2),
        NSRange(location: NSMaxRange(firstRun) - 2, length: 2),
        NSRange(location: secondRun.location, length: 2),
        NSRange(location: NSMaxRange(secondRun) - 2, length: 2),
      ]
    )
    XCTAssertLessThan(
      ranges.reduce(0) { $0 + $1.length },
      sourceValue.length
    )
  }

  func testSelectionMovingInsideSameRunDoesNotInvalidateMarkerAttributes() {
    let source = "prefix **first** suffix"
    let run = (source as NSString).range(of: "**first**")
    let index = MarkdownSyntaxHighlightRunIndex(runs: [
      MarkdownSyntaxHighlightRun(style: .bold, range: run)
    ])

    XCTAssertTrue(
      MarkdownSyntaxSelectionInvalidationPlan.ranges(
        in: source,
        runIndex: index,
        previousSelection: NSRange(location: run.location + 2, length: 0),
        currentSelection: NSRange(location: run.location + 5, length: 0),
        paintedRange: NSRange(location: 0, length: (source as NSString).length)
      ).isEmpty
    )
  }

  func testSelectionInvalidationClipsLongSelectionToPaintedViewport() {
    let source = "**first** " + String(repeating: "x", count: 10_000) + " **last**"
    let sourceValue = source as NSString
    let firstRun = sourceValue.range(of: "**first**")
    let lastRun = sourceValue.range(of: "**last**")
    let index = MarkdownSyntaxHighlightRunIndex(runs: [
      MarkdownSyntaxHighlightRun(style: .bold, range: firstRun),
      MarkdownSyntaxHighlightRun(style: .bold, range: lastRun),
    ])

    let ranges = MarkdownSyntaxSelectionInvalidationPlan.ranges(
      in: source,
      runIndex: index,
      previousSelection: NSRange(location: 0, length: sourceValue.length),
      currentSelection: NSRange(location: firstRun.location + 3, length: 0),
      paintedRange: NSRange(location: 0, length: 128)
    )

    XCTAssertTrue(ranges.allSatisfy { NSMaxRange($0) <= 128 })
    XCTAssertFalse(ranges.contains { NSIntersectionRange($0, lastRun).length > 0 })
  }

  func testPaintedRangesShiftAcrossLocalUTF16EditAndDropTouchedMarkers() {
    let previous = "a🙂 **bold** tail"
    let previousValue = previous as NSString
    let replacementRange = previousValue.range(of: "a")
    let current = previousValue.replacingCharacters(in: replacementRange, with: "added")
    let markerRange = previousValue.range(of: "**")
    let trailingRange = previousValue.range(of: "tail")
    let markerDeletedLength = previousValue.length - markerRange.length

    XCTAssertEqual(
      MarkdownSyntaxPaintedRangeTransform.range(
        trailingRange,
        previousLength: previousValue.length,
        currentLength: (current as NSString).length,
        replacedRange: replacementRange
      ),
      NSRange(location: trailingRange.location + 4, length: trailingRange.length)
    )
    XCTAssertEqual(
      MarkdownSyntaxPaintedRangeTransform.retainedMarkerRanges(
        [markerRange, trailingRange],
        previousLength: previousValue.length,
        currentLength: markerDeletedLength,
        replacedRange: markerRange
      ),
      [
        NSRange(
          location: trailingRange.location - markerRange.length,
          length: trailingRange.length
        )
      ]
    )
    XCTAssertEqual(
      MarkdownSyntaxPaintedRangeTransform.selectionRange(
        NSRange(location: trailingRange.location, length: 0),
        previousLength: previousValue.length,
        currentLength: (current as NSString).length,
        replacedRange: replacementRange
      ),
      NSRange(location: trailingRange.location + 4, length: 0)
    )
  }

  func testStableLocalEditPreservesPaintedViewportForDirtyRangeRepaint() throws {
    let previous = "**bold**\nplain text\nlast line\n"
    let editRange = (previous as NSString).range(of: "plain")
    let current = (previous as NSString).replacingCharacters(in: editRange, with: "updated")
    let edit = MarkdownTextEdit(previousText: previous, replacedRange: editRange)
    let plan = MarkdownSyntaxHighlightRangeService.plan(
      accumulating: nil,
      previousText: previous,
      currentText: current,
      replacedRange: editRange,
      knownCodeBlockRanges: []
    )
    let coordinator = makeCoordinator(
      source: previous,
      bodyMarkdown: previous,
      bodyUTF16Offset: 0
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480)
    )
    textView.string = current
    coordinator.syntaxParsedSnapshotCache = MarkdownSyntaxHighlightSnapshot(
      range: NSRange(location: 0, length: (previous as NSString).length),
      runs: []
    )
    coordinator.syntaxParsedDocumentRevision = 0
    coordinator.syntaxPaintedDocumentRevision = 0
    coordinator.paintedSyntaxViewportRange = NSRange(
      location: 0,
      length: (previous as NSString).length
    )
    coordinator.paintedSyntaxSelectionRange = NSRange(
      location: (previous as NSString).range(of: "last").location,
      length: 0
    )
    coordinator.syntaxDocumentRevision = 1
    coordinator.pendingSyntaxParserEdit = try XCTUnwrap(
      MarkdownSyntaxHighlightEditAccumulator(
        previousText: previous,
        currentText: current,
        replacedRange: editRange,
        previousRevision: 0,
        currentRevision: 1
      )
    )

    XCTAssertTrue(
      coordinator.reconcilePaintedSyntaxState(
        after: edit,
        plan: plan,
        previousRevision: 0,
        currentText: current,
        in: textView
      )
    )
    XCTAssertEqual(coordinator.syntaxPaintedDocumentRevision, 1)
    XCTAssertEqual(
      coordinator.paintedSyntaxViewportRange,
      NSRange(location: 0, length: (current as NSString).length)
    )
    XCTAssertEqual(
      coordinator.paintedSyntaxSelectionRange,
      NSRange(
        location: (current as NSString).range(of: "last").location,
        length: 0
      )
    )
  }

  func testFullDocumentPlanDiscardsPaintedStateForStructuralFallback() {
    let previous = "```swift\ncode\n```\nparagraph\n"
    let markerRange = (previous as NSString).range(of: "```")
    let current = (previous as NSString).replacingCharacters(in: markerRange, with: "``")
    let coordinator = makeCoordinator(
      source: previous,
      bodyMarkdown: previous,
      bodyUTF16Offset: 0
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480)
    )
    textView.string = current
    coordinator.syntaxParsedSnapshotCache = MarkdownSyntaxHighlightSnapshot(
      range: NSRange(location: 0, length: (previous as NSString).length),
      runs: []
    )
    coordinator.syntaxParsedDocumentRevision = 0
    coordinator.syntaxPaintedDocumentRevision = 0
    coordinator.paintedSyntaxViewportRange = NSRange(
      location: 0,
      length: (previous as NSString).length
    )
    coordinator.syntaxDocumentRevision = 1

    XCTAssertFalse(
      coordinator.reconcilePaintedSyntaxState(
        after: MarkdownTextEdit(previousText: previous, replacedRange: markerRange),
        plan: .fullDocument(for: current),
        previousRevision: 0,
        currentText: current,
        in: textView
      )
    )
    XCTAssertNil(coordinator.syntaxPaintedDocumentRevision)
    XCTAssertNil(coordinator.paintedSyntaxViewportRange)
  }

  func testStartingEditRestoresCollapsedMarkerLayoutFont() throws {
    let source = "**bold**"
    let coordinator = makeCoordinator(
      source: source,
      bodyMarkdown: source,
      bodyUTF16Offset: 0
    )
    let textView = NSTextView()
    textView.string = source
    let markerRange = NSRange(location: 0, length: 2)
    textView.textStorage?.addAttribute(
      .font,
      value: coordinator.syntaxHighlightPalette.inactiveMarkerLayoutFont,
      range: markerRange
    )
    coordinator.collapsedSyntaxMarkerRanges = [markerRange]
    coordinator.syntaxPaintedDocumentRevision = coordinator.syntaxDocumentRevision
    coordinator.paintedSyntaxViewportRange = NSRange(location: 0, length: source.utf16.count)

    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: NSRange(location: 2, length: 0),
        replacementString: "x"
      )
    )

    let restoredFont = try XCTUnwrap(
      textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    )
    XCTAssertEqual(
      restoredFont.pointSize,
      coordinator.syntaxHighlightPalette.baseFont.pointSize,
      accuracy: 0.01
    )
    XCTAssertTrue(coordinator.collapsedSyntaxMarkerRanges.isEmpty)
    XCTAssertEqual(textView.string, source)
  }

  func testStartingEditPreservesPaintOnlyBlockMarkerUntilViewportDiff() throws {
    let source = "- [ ] first\nparagraph\n"
    let coordinator = makeCoordinator(
      source: source,
      bodyMarkdown: source,
      bodyUTF16Offset: 0
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480)
    )
    textView.string = source
    let initialSubviewCount = textView.subviews.count
    let markerRange = (source as NSString).range(of: "- [ ] ")
    let marker = MarkdownSyntaxMarker(
      range: markerRange,
      presentation: .taskList(isChecked: false)
    )
    coordinator.applyBlockMarkerDrawings([marker], in: textView)
    let originalDrawing = try XCTUnwrap(textView.markdownBlockMarkerDrawings.first)
    coordinator.syntaxPaintedDocumentRevision = coordinator.syntaxDocumentRevision
    coordinator.paintedSyntaxViewportRange = NSRange(
      location: 0,
      length: (source as NSString).length
    )

    XCTAssertTrue(
      coordinator.textView(
        textView,
        shouldChangeTextIn: NSRange(location: (source as NSString).length, length: 0),
        replacementString: "x"
      )
    )

    XCTAssertEqual(textView.markdownBlockMarkerDrawings, [originalDrawing])
    XCTAssertEqual(textView.subviews.count, initialSubviewCount)
  }

  func testFullRepaintCleanupRestoresHiddenMarkerAttributes() throws {
    let source = "**bold**"
    let coordinator = makeCoordinator(
      source: source,
      bodyMarkdown: source,
      bodyUTF16Offset: 0
    )
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480)
    )
    textView.string = source
    let markerRange = NSRange(location: 0, length: 2)
    textView.textStorage?.addAttribute(
      .font,
      value: coordinator.syntaxHighlightPalette.inactiveMarkerLayoutFont,
      range: markerRange
    )
    coordinator.collapsedSyntaxMarkerRanges = [markerRange]
    coordinator.syntaxPaintedDocumentRevision = coordinator.syntaxDocumentRevision
    coordinator.paintedSyntaxViewportRange = NSRange(
      location: 0,
      length: source.utf16.count
    )

    coordinator.removePaintedSyntaxAttributes(in: textView)

    let restoredFont = try XCTUnwrap(
      textView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    )
    XCTAssertEqual(
      restoredFont.pointSize,
      coordinator.syntaxHighlightPalette.baseFont.pointSize,
      accuracy: 0.01
    )
    XCTAssertTrue(coordinator.collapsedSyntaxMarkerRanges.isEmpty)
    XCTAssertNil(coordinator.paintedSyntaxViewportRange)
  }

  func testContextualAnchorPublicationDeliversOnlyTheLatestQueuedValue() async {
    let coordinator = makeCoordinator(
      source: "正文",
      bodyMarkdown: "正文",
      bodyUTF16Offset: 0
    )
    var delivered: [MarkdownContextualPopoverAnchor?] = []
    coordinator.onContextualAnchorChanged = { delivered.append($0) }
    let first = MarkdownContextualPopoverAnchor(
      selection: NSRange(location: 5, length: 0),
      rect: CGRect(x: 12, y: 20, width: 1, height: 18),
      viewport: CGRect(x: 0, y: 0, width: 320, height: 180)
    )
    let latest = MarkdownContextualPopoverAnchor(
      selection: NSRange(location: 7, length: 1),
      rect: CGRect(x: 28, y: 42, width: 12, height: 18),
      viewport: CGRect(x: 0, y: 0, width: 320, height: 180)
    )

    coordinator.enqueueContextualAnchorPublication(first)
    coordinator.enqueueContextualAnchorPublication(latest)
    coordinator.enqueueContextualAnchorPublication(nil)

    XCTAssertTrue(delivered.isEmpty)
    await drainMainActorQueue()

    XCTAssertEqual(delivered.count, 1)
    XCTAssertNil(delivered[0])
  }

  func testContextualAnchorPublicationDeduplicatesConsecutiveDeliveredValues() async {
    let coordinator = makeCoordinator(
      source: "正文",
      bodyMarkdown: "正文",
      bodyUTF16Offset: 0
    )
    var delivered: [MarkdownContextualPopoverAnchor?] = []
    coordinator.onContextualAnchorChanged = { delivered.append($0) }
    let first = MarkdownContextualPopoverAnchor(
      selection: NSRange(location: 5, length: 0),
      rect: CGRect(x: 12, y: 20, width: 1, height: 18),
      viewport: CGRect(x: 0, y: 0, width: 320, height: 180)
    )
    let second = MarkdownContextualPopoverAnchor(
      selection: NSRange(location: 7, length: 1),
      rect: CGRect(x: 28, y: 42, width: 12, height: 18),
      viewport: CGRect(x: 0, y: 0, width: 320, height: 180)
    )

    coordinator.enqueueContextualAnchorPublication(first)
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(first)
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(second)
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(second)
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(nil)
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(nil)
    await drainMainActorQueue()

    XCTAssertEqual(delivered, [first, second, nil])
  }

  func testContextualAnchorPublicationInvalidationDropsPendingAndFutureValues() async {
    let coordinator = makeCoordinator(
      source: "正文",
      bodyMarkdown: "正文",
      bodyUTF16Offset: 0
    )
    var delivered: [MarkdownContextualPopoverAnchor?] = []
    coordinator.onContextualAnchorChanged = { delivered.append($0) }
    let anchor = MarkdownContextualPopoverAnchor(
      selection: NSRange(location: 5, length: 0),
      rect: CGRect(x: 12, y: 20, width: 1, height: 18),
      viewport: CGRect(x: 0, y: 0, width: 320, height: 180)
    )

    coordinator.enqueueContextualAnchorPublication(anchor)
    coordinator.invalidateContextualAnchorPublication()
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(anchor)
    await drainMainActorQueue()

    XCTAssertTrue(delivered.isEmpty)
  }

  func testDismantleInvalidatesContextualAnchorPublication() async {
    let coordinator = makeCoordinator(
      source: "正文",
      bodyMarkdown: "正文",
      bodyUTF16Offset: 0
    )
    var delivered: [MarkdownContextualPopoverAnchor?] = []
    coordinator.onContextualAnchorChanged = { delivered.append($0) }
    let anchor = MarkdownContextualPopoverAnchor(
      selection: NSRange(location: 5, length: 0),
      rect: CGRect(x: 12, y: 20, width: 1, height: 18),
      viewport: CGRect(x: 0, y: 0, width: 320, height: 180)
    )
    let scrollView = NSScrollView()
    scrollView.documentView = makeTextView()

    coordinator.enqueueContextualAnchorPublication(anchor)
    MacMarkdownTextView.dismantleNSView(scrollView, coordinator: coordinator)
    await drainMainActorQueue()
    coordinator.enqueueContextualAnchorPublication(anchor)
    await drainMainActorQueue()

    XCTAssertTrue(delivered.isEmpty)
  }

  func testBackspaceDeletesEmptyDelimiterPairAndSupportsSingleStepUndo() {
    let initial = "---\ntitle: Demo\n---\n函数()"
    let bodyOffset = ("---\ntitle: Demo\n---\n" as NSString).length
    let body = "函数()"
    let coordinator = makeCoordinator(
      source: initial,
      bodyMarkdown: body,
      bodyUTF16Offset: bodyOffset
    )
    let textView = makeTextView()
    textView.allowsUndo = true
    textView.string = initial
    textView.delegate = coordinator
    // Place caret between '(' and ')'.
    let pairInside = (initial as NSString).range(of: "()").location + 1
    textView.setSelectedRange(NSRange(location: pairInside, length: 0))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = textView
    window.makeFirstResponder(textView)
    defer { window.orderOut(nil) }

    textView.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    XCTAssertEqual(textView.string, "---\ntitle: Demo\n---\n函数")
    XCTAssertEqual(textView.selectedRange(), NSRange(location: pairInside - 1, length: 0))
    XCTAssertTrue(textView.undoManager?.canUndo == true)

    textView.undoManager?.undo()
    XCTAssertEqual(textView.string, initial)
  }

  func testLanguageAwareCommentAndLineMoveWorkInsideFencedCodeBlockInNativeEditor() {
    let initial = "```python\nx = 1\ny = 2\n```"
    let coordinator = makeCoordinator(
      source: initial,
      bodyMarkdown: initial,
      bodyUTF16Offset: 0
    )
    let textView = makeTextView()
    textView.string = initial
    textView.delegate = coordinator
    let yLocation = (initial as NSString).range(of: "y = 2").location
    textView.setSelectedRange(NSRange(location: yLocation, length: 0))

    XCTAssertTrue(coordinator.handleLineEditing(.moveUp, in: textView))
    XCTAssertEqual(textView.string, "```python\ny = 2\nx = 1\n```")

    XCTAssertTrue(coordinator.handleLineEditing(.toggleComment, in: textView))
    XCTAssertEqual(textView.string, "```python\n# y = 2\nx = 1\n```")
  }

  func testSlashTriggerInListsQuotesAndTabKeySelectionMapping() {
    let listLine = "  - [ ] /note"
    let listCaret = (listLine as NSString).length
    XCTAssertEqual(
      MarkdownSlashCommandText.query(in: listLine, caretUTF16Location: listCaret),
      "note"
    )
    XCTAssertEqual(
      MarkdownSlashCommandText.replacementRange(in: listLine, caretUTF16Location: listCaret),
      NSRange(location: 8, length: 5)
    )

    let quoteLine = "> /math"
    let quoteCaret = (quoteLine as NSString).length
    XCTAssertEqual(
      MarkdownSlashCommandText.query(in: quoteLine, caretUTF16Location: quoteCaret),
      "math"
    )
    XCTAssertEqual(
      MarkdownSlashCommandKey.from(keyCode: 48, modifiers: []),
      .select
    )
  }

  func testNativePasteConvertsTSVToAlignedGFMTableAndCompletionCandidateAppliesUndoably() throws {
    let initial = "数据概览：\n\n"
    var pasteMessages: [String] = []
    let coordinator = makeCoordinator(
      source: initial,
      bodyMarkdown: initial,
      bodyUTF16Offset: 0,
      onPasteMessage: { pasteMessages.append($0) }
    )
    let textView = makeTextView()
    textView.allowsUndo = true
    textView.string = initial
    textView.delegate = coordinator
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.contentView = textView
    window.makeFirstResponder(textView)
    defer { window.orderOut(nil) }

    textView.setSelectedRange(NSRange(location: (initial as NSString).length, length: 0))
    let pasteboard = TestMarkdownPasteboardSource(
      strings: [.string: "指标\t数值\n延迟\t12\n吞吐\t980"]
    )

    XCTAssertTrue(coordinator.handlePaste(in: textView, pasteboard: pasteboard))
    XCTAssertTrue(textView.string.contains("| 指标 | 数值 |"))
    XCTAssertTrue(textView.string.contains("| 延迟 | 12   |"))
    XCTAssertEqual(pasteMessages.last, "已将表格数据转换为 Markdown 表格。")

    textView.undoManager?.undo()
    XCTAssertEqual(textView.string, initial)

    // Verify synchronous completion candidate application via Coordinator.
    let linkDoc = "参见 [[发]]"
    let linkCoordinator = makeCoordinator(
      source: linkDoc,
      bodyMarkdown: linkDoc,
      bodyUTF16Offset: 0
    )
    textView.string = linkDoc
    textView.delegate = linkCoordinator
    let closeLoc = (linkDoc as NSString).range(of: "]]").location
    textView.setSelectedRange(NSRange(location: closeLoc, length: 0))
    let candidate = MarkdownCompletionCandidate(
      id: "article-demo",
      kind: .internalLink,
      title: "发布指南",
      detail: "/posts/publish/",
      replacementRange: NSRange(location: 3, length: 5),
      expectedText: "[[发]]",
      replacement: "[发布指南](/posts/publish/)",
      selectedRangeAfterApplying: NSRange(location: 26, length: 0)
    )
    XCTAssertTrue(linkCoordinator.applyCompletionCandidate(candidate, in: textView))
    XCTAssertEqual(textView.string, "参见 [发布指南](/posts/publish/)")
  }

  func testViewportCodeSyntaxHighlightingPaintsTokenRenderingAttributes() {
    let code = "```swift\nlet total = 42\n```"
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
    )
    textView.string = code
    let palette = MarkdownTextViewSyntaxPalette(configuration: .init())
    let fullRange = NSRange(location: 0, length: (code as NSString).length)
    let snapshot = MarkdownSyntaxHighlightSnapshot(
      range: fullRange,
      runs: [MarkdownSyntaxHighlightRun(style: .codeBlock, range: fullRange)]
    )
    let applied = MarkdownTextKit2RangeAdapter.applySyntaxHighlighting(
      snapshot,
      defaultAttributes: palette.defaultAttributes,
      styleAttributes: palette.styleAttributes,
      codeTokenAttributes: palette.codeTokenAttributes,
      unclippedCodeBlockRanges: [fullRange],
      in: textView
    )
    // 1 base `.codeBlock` run + 3 token runs (`swift`, `let`, `42`).
    XCTAssertGreaterThanOrEqual(applied, 4)
  }

  func testDualEditorScrollRelayMapsHeadingAnchorsAcrossUnequalDrafts() {
    let relay = DualEditorScrollRelay()
    let primary =
      (["# Intro"] + Array(repeating: "Long paragraph.", count: 35) + ["## Deep Dive", "End"])
      .joined(separator: "\n")
    let secondary = ["# Intro", "Short.", "## Deep Dive", "Line A", "Line B", "Line C", "Line D"]
      .joined(separator: "\n")

    let update = relay.mappedUpdate(
      from: MarkdownScrollSyncPosition(sourceLine: 37, progress: 0.92),
      sourceBody: primary,
      targetBody: secondary,
      isPrimaryToSecondary: true
    )
    XCTAssertEqual(update.source, MarkdownScrollSyncSource.peerEditor)
    XCTAssertEqual(update.sourceLine, 3)
  }

  func testNativeSectionFoldingCollapsesGeometryPreservesTextAndAutoUnfoldsOnSelection() throws {
    let bodyLines = Array(repeating: "这是一行用于验证原生正文折叠与高度收缩的测试段落内容。", count: 16)
      .joined(separator: "\n")
    let markdown = "## 第一章\n\(bodyLines)\n\n## 第二章\n结尾段落。"
    let scrollView = MarkdownEditorScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 360))
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 448, height: CGFloat.greatestFiniteMagnitude)
    )
    textView.frame = NSRect(x: 0, y: 0, width: 480, height: 360)
    textView.textContainerInset = NSSize(width: 16, height: 16)
    textView.string = markdown
    scrollView.documentView = textView

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    window.contentView = scrollView
    defer { window.orderOut(nil) }

    let coordinator = makeCoordinator(
      source: markdown,
      bodyMarkdown: markdown,
      bodyUTF16Offset: 0
    )
    var autoUnfolded: Set<Int> = []
    coordinator.onAutoUnfoldBodyHeadingLocations = { autoUnfolded.formUnion($0) }
    textView.delegate = coordinator
    coordinator.textView = textView

    let secondHeadingRange = (markdown as NSString).range(of: "## 第二章")
    let unfoldedSecondRect = try XCTUnwrap(
      MarkdownTextKit2RangeAdapter.rect(for: secondHeadingRange, in: textView)
    )

    coordinator.updateFoldedBodySections([0], in: textView)
    XCTAssertEqual(textView.string, markdown)
    XCTAssertEqual(textView.markdownFoldedSectionDrawings.count, 1)

    let foldedSecondRect = try XCTUnwrap(
      MarkdownTextKit2RangeAdapter.rect(for: secondHeadingRange, in: textView)
    )
    XCTAssertLessThan(foldedSecondRect.minY, unfoldedSecondRect.minY * 0.35)

    // Moving caret into the folded body auto-unfolds immediately so hidden text is never edited blindly.
    let hiddenBodyLocation = (markdown as NSString).range(of: "这是一行").location + 2
    textView.setSelectedRange(NSRange(location: hiddenBodyLocation, length: 0))
    coordinator.textViewDidChangeSelection(
      Notification(name: NSTextView.didChangeSelectionNotification, object: textView)
    )

    XCTAssertEqual(autoUnfolded, [0])
    XCTAssertTrue(textView.markdownFoldedSectionDrawings.isEmpty)
    let restoredSecondRect = try XCTUnwrap(
      MarkdownTextKit2RangeAdapter.rect(for: secondHeadingRange, in: textView)
    )
    XCTAssertGreaterThan(restoredSecondRect.minY, foldedSecondRect.minY * 2.5)
  }

  func testColdStart500kUTF16DocumentEstimatesHeightWithoutFullTailLayout() throws {
    let chunk = "## 超长章节标题\n这是一段用于验证五十万 UTF-16 字符冷启动懒加载高度估算的正文内容，避免挂载时同步排版整篇尾段。\n\n"
    let repeatCount = (510_000 / (chunk as NSString).length) + 1
    let manuscript = String(repeating: chunk, count: repeatCount)
    XCTAssertGreaterThanOrEqual((manuscript as NSString).length, 500_000)

    let scrollView = MarkdownEditorScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 608, height: CGFloat.greatestFiniteMagnitude)
    )
    textView.textContainer?.widthTracksTextView = false
    textView.textContainer?.heightTracksTextView = false
    textView.isVerticallyResizable = false
    textView.isHorizontallyResizable = false
    textView.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    textView.textContainerInset = NSSize(width: 16, height: 16)
    scrollView.documentView = textView
    MacMarkdownTextView.installSourceText(
      manuscript,
      selectedRange: NSRange(location: 0, length: 0),
      in: textView
    )

    let estimatedHeight = try XCTUnwrap(MarkdownEditorDocumentGeometry.height(in: textView))
    let laidOutMaxY = try XCTUnwrap(textView.textLayoutManager?.usageBoundsForTextContainer.maxY)
    XCTAssertGreaterThan(estimatedHeight, 80_000)
    XCTAssertLessThan(laidOutMaxY, estimatedHeight * 0.05)
  }

  private func drainMainActorQueue() async {
    for _ in 0..<4 {
      await Task.yield()
    }
  }

}
