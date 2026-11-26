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
