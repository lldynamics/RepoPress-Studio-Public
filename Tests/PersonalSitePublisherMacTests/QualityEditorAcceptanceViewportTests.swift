import AppKit
import PublishingMarkdownCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class QualityEditorAcceptanceViewportTests: MarkdownEditorAppKitInteractionTestCase {
  func testSourceLineIndexClampsAndUsesUTF16AfterComposedText() {
    let index = MarkdownSourceLineIndex("😀\né\n")
    XCTAssertEqual(
      [-1, 0, 2, 3, 4, 5, 6].map(index.sourceLine(atUTF16Offset:)),
      [1, 1, 1, 2, 2, 3, 3])
    XCTAssertEqual([-1, 1, 2, 3, 50].map(index.utf16Offset(forSourceLine:)), [0, 0, 3, 5, 5])
  }

  func testSourceLineIndexMatchesFullRebuildAcrossReplacementsAndUndo() throws {
    var body = "标题\n中文 😀\r\ncafe\u{301}\n尾"
    var index = MarkdownSourceLineIndex(body)
    func replace(_ range: NSRange, with replacement: String) throws {
      body = (body as NSString).replacingCharacters(in: range, with: replacement)
      index = try XCTUnwrap(index.applying(range, in: body))
      XCTAssertEqual(index.lastScannedUTF16Count, replacement.utf16.count)
      let expected = MarkdownSourceLineIndex(body)
      for position in -1...(body.utf16.count + 1) {
        XCTAssertEqual(
          index.sourceLine(atUTF16Offset: position), expected.sourceLine(atUTF16Offset: position))
        XCTAssertEqual(
          index.utf16Offset(forSourceLine: position), expected.utf16Offset(forSourceLine: position))
      }
    }

    let original = body
    let target = (body as NSString).range(of: "中文 😀")
    let replacement = "第一行\n👩🏽‍💻\n"
    try replace(target, with: replacement)
    try replace(NSRange(location: target.location, length: replacement.utf16.count), with: "中文 😀")
    XCTAssertEqual(body, original)
    try replace(NSRange(location: body.utf16.count, length: 0), with: "\n")
    try replace(NSRange(location: 0, length: 0), with: "\n\n")
    try replace((body as NSString).range(of: "\r\ncafe\u{301}\n"), with: "\n新段落")
    try replace(NSRange(location: 0, length: body.utf16.count), with: "")
    try replace(NSRange(location: 0, length: 0), with: original)
  }

  func testSourceLineIndexScansOnlyTypedUTF16AndBoundsLocalWorkInLongBody() throws {
    let line = "段落 😀\n"
    var body = String(repeating: line, count: 10_000)
    var index = MarkdownSourceLineIndex(body)
    let middle = line.utf16.count * 5_000
    for typed in ["中", "😀", "\n", "文", "\n"] {
      let range = NSRange(location: middle, length: 0)
      body = (body as NSString).replacingCharacters(in: range, with: typed)
      index = try XCTUnwrap(index.applying(range, in: body))
      XCTAssertEqual(index.lastScannedUTF16Count, typed.utf16.count)
      XCTAssertEqual(index.utf16Offset(forSourceLine: Int.max), body.utf16.count)
    }
    XCTAssertEqual(index.sourceLine(atUTF16Offset: body.utf16.count), 10_003)
    XCTAssertNil(index.applying(NSRange(location: NSNotFound, length: 0), in: body))
    XCTAssertNil(index.applying(NSRange(location: 0, length: 0), in: "a" + body))
    XCTAssertNil(
      index.applying(
        NSRange(location: middle, length: 0), in: String(repeating: "x", count: 5000) + body))
  }

  func testSourceLineIndexIsRebuiltAfterMarkedText() {
    let initial = "第一行\n第二行"
    let coordinator = makeCoordinator(source: initial, bodyMarkdown: initial, bodyUTF16Offset: 0)
    XCTAssertEqual(coordinator.sourceLineIndex.utf16Offset(forSourceLine: 2), 4)
    let updated = "你\n" + initial
    coordinator.acceptBodyEdit(
      updated, replacing: NSRange(location: 0, length: 0), isComposing: true)
    XCTAssertEqual(coordinator.sourceLineIndex.lastScannedUTF16Count, updated.utf16.count)
    XCTAssertEqual(coordinator.sourceLineIndex.utf16Offset(forSourceLine: 3), 6)
  }

  func testChangedComfortAppliesAppKitAppearanceAndParagraphFocus() throws {
    let body = makeLongBody()
    let (scroll, view) = makeScrollDocument(body)
    let coordinator = makeCoordinator(
      source: body, bodyMarkdown: body, bodyUTF16Offset: 0)
    let initialSize = view.font?.pointSize
    let config = MarkdownEditorComfortConfiguration(
      fontSize: 21, bodyWidth: 840, spellCheckEnabled: true,
      paragraphFocusEnabled: true, warmPaperBackgroundEnabled: true
    )
    coordinator.applyComfortConfiguration(config, in: view)
    XCTAssertEqual(coordinator.comfortConfiguration, config)
    XCTAssertNotEqual(view.font?.pointSize, initialSize)
    XCTAssertEqual(view.font?.pointSize, 21)
    XCTAssertTrue(view.isContinuousSpellCheckingEnabled)
    XCTAssertEqual(scroll.preferredBodyWidth, 840)
    XCTAssertEqual(view.backgroundColor, WorkbenchWritingSurface.nsColor(usesWarmPaper: true))
    XCTAssertEqual(scroll.backgroundColor, view.backgroundColor)

    let target = (body as NSString).range(of: "Line 17")
    view.setSelectedRange(target)
    scroll.contentView.scroll(to: .zero)
    let targetRect = try XCTUnwrap(MarkdownTextKit2RangeAdapter.rect(for: target, in: view))
    coordinator.performTypewriterScrollIfNeeded(in: view)

    let visible = scroll.documentVisibleRect
    XCTAssertGreaterThan(visible.minY, 0)
    XCTAssertTrue(visible.intersects(targetRect), "Paragraph focus should reveal the selected line")
    XCTAssertLessThan(abs(targetRect.midY - visible.midY), visible.height * 0.20)
  }

  func testChangedDiagnosticsReplacePaintAndInlineReviewMapsToDocumentWithoutEditingSource()
    throws
  {
    let prefix = "---\ntitle: 😀\n---\n"
    let body = "😀 prose"
    let (scroll, view) = makeScrollDocument(prefix + body)
    let coordinator = makeCoordinator(
      source: view.string, bodyMarkdown: body, bodyUTF16Offset: prefix.utf16.count)
    let documentRange = (view.string as NSString).range(of: "prose")
    let layout = try XCTUnwrap(view.textLayoutManager)
    layout.ensureLayout(for: layout.documentRange)
    layout.textViewportLayoutController.layoutViewport()
    view.layoutSubtreeIfNeeded()
    let first = MarkdownInlineDiagnostic(
      id: "first", severity: .warning, title: "First", message: "Replace it",
      range: NSRange(location: 3, length: 5))
    coordinator.updateDiagnostics([first], in: view, force: true)
    XCTAssertEqual(coordinator.appliedDiagnosticOverlays.map(\.range), [documentRange])
    var replacement = first
    replacement.severity = .error
    coordinator.updateDiagnostics([replacement], in: view, force: true)
    XCTAssertEqual(coordinator.appliedDiagnosticOverlays.map(\.severity), [.error])
    coordinator.updateDiagnostics([], in: view, force: true)
    XCTAssertTrue(coordinator.appliedDiagnosticOverlays.isEmpty)

    let review = MarkdownEditorInlineAIReviewPresentation(
      hunkID: "replace", bodyRange: first.range, replacementText: "reviewed")
    let selection = view.selectedRange()
    coordinator.updateInlineAIReviewPresentation(review, in: view)
    XCTAssertEqual(view.markdownInlineAIReviewRange, documentRange)
    XCTAssertEqual(view.selectedRange(), selection)
    XCTAssertEqual(view.string, prefix + body)
    coordinator.updateInlineAIReviewPresentation(nil, in: view)
    XCTAssertNil(view.markdownInlineAIReviewRange)
    XCTAssertEqual(view.string, prefix + body)
    XCTAssertTrue(scroll.documentView === view)
  }

  func testDetachedTextViewClearsContextualAnchor() async throws {
    let view = DroppableMarkdownTextView.makeTextKit2(
      frame: NSRect(x: 0, y: 0, width: 320, height: 180),
      containerSize: NSSize(width: 320, height: 180))
    view.string = "selected text"
    let range = NSRange(location: 1, length: 4)
    view.setSelectedRange(range)
    let layout = try XCTUnwrap(view.textLayoutManager)
    layout.ensureLayout(for: layout.documentRange)
    layout.textViewportLayoutController.layoutViewport()
    let coordinator = makeCoordinator(
      source: view.string, bodyMarkdown: view.string, bodyUTF16Offset: 0)
    let delivered = expectation(description: "Detached editor clears contextual menu anchor")
    coordinator.onContextualAnchorChanged = {
      XCTAssertNil($0)
      delivered.fulfill()
    }
    let installedCallback = coordinator.onContextualAnchorChanged
    coordinator.onContextualAnchorChanged = installedCallback
    XCTAssertNotNil(MarkdownTextKit2RangeAdapter.visibleGeometryRange(for: range, in: view))
    XCTAssertNil(view.enclosingScrollView)
    coordinator.publishContextualAnchor(in: view)
    await fulfillment(of: [delivered], timeout: 1)
  }

  func testScrollBridgeUsesSourceLineBeforeProgressAndReportsBodyLine() throws {
    let prefix = "---\ntitle: 😀\n---\n"
    let body = makeLongBody()
    let (scroll, view) = makeScrollDocument(prefix + body)
    let coordinator = makeCoordinator(
      source: view.string, bodyMarkdown: body, bodyUTF16Offset: prefix.utf16.count)
    coordinator.observeScrolling(in: scroll)
    defer { coordinator.scrollSyncBridge.invalidate() }
    let initial = coordinator.scrollSyncBridge.reportedPosition(for: scroll, progress: 0)
    XCTAssertEqual(initial.sourceLine, 1)

    let expectedLine = 17
    let lineRange = (view.string as NSString).range(of: "Line \(expectedLine)")
    let lineRect = try XCTUnwrap(MarkdownTextKit2RangeAdapter.rect(for: lineRange, in: view))
    XCTAssertGreaterThan(view.textContainerInset.height, 0)
    let update = MarkdownScrollSyncUpdate(source: .editor, progress: 0, sourceLine: expectedLine)
    let bridge = coordinator.scrollSyncBridge
    bridge.apply(update)
    XCTAssertEqual(scroll.documentVisibleRect.minY, 0)
    bridge.apply(update, includingOwnSource: true)
    XCTAssertEqual(scroll.documentVisibleRect.minY, lineRect.minY, accuracy: 1)
    let line = try XCTUnwrap(bridge.reportedPosition(for: scroll, progress: 0.4).sourceLine)
    XCTAssertEqual(line, expectedLine)
    coordinator.setReportsScrollSourceLine(false)
    XCTAssertNil(bridge.reportedPosition(for: scroll, progress: 0.4).sourceLine)
  }

  func testScrollBridgeFallsBackToProgressWhenSourceGeometryIsUnavailable() {
    let frame = NSRect(x: 0, y: 0, width: 320, height: 650)
    let legacyTextView = makeTextView()
    legacyTextView.string = "Legacy layout"
    legacyTextView.frame = frame
    XCTAssertNil(legacyTextView.textLayoutManager)
    for document in [NSView(frame: frame), legacyTextView] {
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
      scroll.documentView = document
      let coordinator = makeCoordinator(
        source: "Legacy layout", bodyMarkdown: "Legacy layout", bodyUTF16Offset: 0)
      coordinator.observeScrolling(in: scroll)
      defer { coordinator.scrollSyncBridge.invalidate() }
      let bridge = coordinator.scrollSyncBridge
      if !(document is NSTextView) {
        XCTAssertNil(bridge.reportedPosition(for: scroll, progress: 0).sourceLine)
      }
      bridge.apply(
        MarkdownScrollSyncUpdate(source: .editor, progress: 0.6, sourceLine: 3),
        includingOwnSource: true)
      XCTAssertEqual(bridge.normalizedProgress(in: scroll.contentView), 0.6, accuracy: 0.02)
    }
  }

  func testEmptyDocumentLineRestorationReturnsToTop() {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 650))
    scroll.documentView = view
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
    XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
    let coordinator = makeCoordinator(source: "", bodyMarkdown: "", bodyUTF16Offset: 0)
    coordinator.observeScrolling(in: scroll)
    defer { coordinator.scrollSyncBridge.invalidate() }
    coordinator.scrollSyncBridge.apply(
      MarkdownScrollSyncUpdate(source: .editor, progress: 0.8, sourceLine: 20),
      includingOwnSource: true)
    XCTAssertEqual(scroll.documentVisibleRect.minY, 0)
  }

  private func makeLongBody() -> String {
    (1...48).map { "Line \($0): 😀 stable text" }.joined(separator: "\n")
  }

  private func makeScrollDocument(
    _ document: String
  ) -> (MarkdownEditorScrollView, DroppableMarkdownTextView) {
    let scroll = MarkdownEditorScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 160))
    let view = DroppableMarkdownTextView.makeTextKit2(
      frame: NSRect(x: 0, y: 0, width: 320, height: 1_200),
      containerSize: NSSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
    view.textContainerInset = .zero
    view.font = .systemFont(ofSize: 16)
    view.string = document
    scroll.documentView = view
    scroll.layoutSubtreeIfNeeded()
    view.layoutSubtreeIfNeeded()
    return (scroll, view)
  }
}
