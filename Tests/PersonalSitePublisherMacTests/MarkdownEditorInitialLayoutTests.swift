import AppKit
import PublishingMarkdownCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorInitialLayoutTests: MarkdownEditorAppKitInteractionTestCase {
  func testDocumentRangesRejectInvalidDiagnosticsBeforeAddingFrontMatterOffset() {
    func shifted(_ start: Int, _ count: Int, by offset: Int = 6) -> NSRange? {
      MarkdownTextKit2RangeAdapter.documentRange(
        NSRange(location: start, length: count), offset: offset, length: 12)
    }
    XCTAssertEqual(shifted(4, 2), NSRange(location: 10, length: 2))
    XCTAssertEqual(shifted(6, 0), NSRange(location: 12, length: 0))
    XCTAssertNil(shifted(NSNotFound, 1))
    XCTAssertNil(shifted(Int.max - 1, 1))
    XCTAssertNil(shifted(0, Int.max))
    XCTAssertNil(shifted(2, 2, by: Int.max))
    XCTAssertNil(shifted(-1, 2))
    XCTAssertNil(shifted(0, -1))
    XCTAssertNil(shifted(4, 3))
  }

  func testInsertionAfterDeletionInvalidatesOnlyTheVisibleLineBeforeSyntaxRefresh() throws {
    let prefix = "第一段\n带有 🌲 的正文"
    let body = prefix + "\n" + String(repeating: "下一段\n", count: 8_000)
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 240))
    let view = InsertionDisplayTextView(usingTextLayoutManager: true)
    view.frame = NSRect(x: 0, y: 0, width: 420, height: 160_000)
    view.textContainerInset = NSSize(width: 12, height: 16)
    view.font = .systemFont(ofSize: 16)
    view.string = body
    scroll.documentView = view
    scroll.layoutSubtreeIfNeeded()
    let manager = try XCTUnwrap(view.textLayoutManager)
    let coordinator = makeCoordinator(source: body, bodyMarkdown: body, bodyUTF16Offset: 0)
    let caret = NSRange(location: prefix.utf16.count, length: 0)
    let inserted = NSRange(location: caret.location, length: 2)
    func edit(_ range: NSRange, _ text: String) {
      manager.textViewportLayoutController.layoutViewport()
      XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: range, replacementString: text))
      view.replaceCharacters(in: range, with: text)
      view.invalidationRects.removeAll()
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }
    edit(caret, "增量")
    edit(inserted, "")
    XCTAssertEqual(view.string, body)
    edit(caret, "增量")
    let dirty = view.invalidationRects
    let glyphs = try XCTUnwrap(MarkdownTextKit2RangeAdapter.rect(for: inserted, in: view))
    XCTAssertTrue(
      dirty.contains {
        $0.contains(glyphs) && view.visibleRect.contains($0) && $0.height <= glyphs.height + 2
      }, "Expected an immediate line repaint for \(glyphs), got \(dirty)")
    XCTAssertEqual(dirty.count, 1)

    let tail = NSRange(location: try XCTUnwrap(view.textStorage).length - 1, length: 0)
    edit(tail, "尾")
    XCTAssertTrue(view.invalidationRects.isEmpty)
    view.isComposing = true
    edit(caret, "z")
    XCTAssertTrue(view.invalidationRects.isEmpty)
  }

  func testAttachingPopulatedEditorKeepsParagraphWorkLocalForTyping() throws {
    let paragraphCount = 8_000
    let body = String(repeating: "一段正文，带有 Markdown 和 emoji 🌲。\n", count: paragraphCount)
    let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    let scroll = MarkdownEditorScrollView(frame: frame)
    scroll.contentView = MarkdownFrontMatterClipView(frame: frame)
    let editor = DroppableMarkdownTextView.makeTextKit2(
      frame: frame, containerSize: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
    MacMarkdownTextView.configureEditorColumn(in: editor)
    let manager = try XCTUnwrap(
      editor.textLayoutManager?.textContentManager as? NSTextContentStorage)
    let counter = ParagraphRequestCounter()
    manager.delegate = counter
    defer { manager.delegate = nil }

    // Match makeNSView ordering. Attaching an empty view first hides the
    // full-document layout triggered when AppKit asks for the column origin.
    MacMarkdownTextView.installSourceText(
      body, selectedRange: NSRange(location: 0, length: 0), in: editor)
    editor.textContainerInset = NSSize(width: 80, height: 16)
    scroll.documentView = editor
    XCTAssertEqual(editor.textContainerOrigin, NSPoint(x: 80, y: 16))
    editor.textContainerInset = NSSize(width: 32, height: 20)
    XCTAssertEqual(editor.textContainerOrigin, NSPoint(x: 32, y: 20))
    let insertion = "增量🚀e\u{301}"
    editor.insertText(insertion, replacementRange: NSRange(location: 0, length: 0))
    XCTAssertTrue(editor.string.utf16.elementsEqual((insertion + body).utf16))
    editor.insertText("", replacementRange: NSRange(location: 0, length: insertion.utf16.count))
    XCTAssertTrue(editor.string.utf16.elementsEqual(body.utf16))
    XCTAssertNotNil(editor.textLayoutManager)
    XCTAssertGreaterThan(counter.requests, 0)
    XCTAssertLessThan(counter.requests, paragraphCount / 4)
  }

  func testHeightReusesOnlyMatchingSourceAndCalibration() {
    let cache = MarkdownEditorDocumentGeometry.EstimateCache()
    let original = String(repeating: "a", count: 70_000)
    let source = NSMutableString(string: original)
    func measure(width: CGFloat = 640, font: CGFloat = 16, sample: CGFloat? = nil) -> CGFloat {
      cache.estimate(
        in: source,
        input: .init(
          containerWidth: width, fontSize: font, lineSpacing: 6, verticalInset: 12,
          calibratedSampleRange: NSRange(location: 0, length: 4_096),
          calibratedSampleHeight: sample))
    }
    let first = measure()
    for _ in 0..<8 { XCTAssertEqual(measure(), first) }
    XCTAssertEqual(cache.scanCount, 1)
    source.replaceCharacters(
      in: NSRange(location: 60_000, length: 1_000), with: String(repeating: "\n", count: 1_000))
    XCTAssertGreaterThan(measure(), first)
    source.setString(original)
    XCTAssertEqual(measure(), first)
    XCTAssertEqual(cache.scanCount, 3)
    _ = measure(width: 480)
    _ = measure(width: 480, font: 18)
    _ = measure(width: 480, font: 18, sample: 900)
    XCTAssertEqual(cache.scanCount, 6)
  }

  func testFoldGeometryReadsOnlyTheCurrentUTF16Prefix() throws {
    let prefix = "---\ntitle: 🌲\n---\n\n"
    let view = SourceReadCountingTextView(usingTextLayoutManager: true)
    view.string = prefix + String(repeating: "正文\n", count: 24_000)
    let storage = try XCTUnwrap(view.textStorage)
    let offset = prefix.utf16.count
    view.reads = 0
    XCTAssertNil(MarkdownFrontMatterFoldGeometry.prefix(at: 0, in: view))
    XCTAssertNil(MarkdownFrontMatterFoldGeometry.prefix(at: storage.length + 1, in: view))
    let previous = MarkdownFrontMatterFoldGeometry.prefix(at: offset, in: view)
    XCTAssertEqual(previous, prefix)
    XCTAssertEqual(view.reads, 0)
    storage.replaceCharacters(in: (prefix as NSString).range(of: "🌲"), with: "🌳")
    view.reads = 0
    XCTAssertEqual(
      MarkdownFrontMatterFoldGeometry.prefix(at: offset, in: view),
      prefix.replacingOccurrences(of: "🌲", with: "🌳"))
    XCTAssertEqual(view.reads, 0)
    XCTAssertEqual(previous, prefix)
  }

  func testInactiveOverlaysAndRangeChecksAvoidReadingFullText() throws {
    let source = String(repeating: "大纲 🌲\n", count: 12_000)
    let view = SourceReadCountingTextView(usingTextLayoutManager: true)
    MacMarkdownTextView.installSourceText(
      source, selectedRange: NSRange(location: 0, length: 0), in: view)
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    XCTAssertFalse(coordinator.comfortConfiguration.currentParagraphHighlightEnabled)
    view.reads = 0
    coordinator.updateCurrentParagraphHighlight(in: view, force: true)
    coordinator.updateDiagnostics([], in: view, force: true)
    XCTAssertEqual(view.reads, 0)
    let end = NSRange(location: source.utf16.count, length: 0)
    XCTAssertNotNil(MarkdownTextKit2RangeAdapter.textRange(for: end, in: view))
    XCTAssertNil(
      MarkdownTextKit2RangeAdapter.textRange(
        for: NSRange(location: end.location, length: 1), in: view))
    XCTAssertEqual(view.reads, 0)
    let storage = try XCTUnwrap(view.textStorage)
    storage.replaceCharacters(in: NSRange(location: 0, length: 2), with: "X")
    XCTAssertNil(MarkdownTextKit2RangeAdapter.textRange(for: end, in: view))
  }

  func testClearingDiagnosticsRemovesAppliedOverlaysBeforeGoingIdle() {
    let source = "hello 🌲"
    let view = SourceReadCountingTextView(usingTextLayoutManager: true)
    view.string = source
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let range = (source as NSString).range(of: "🌲")
    coordinator.diagnostics = [
      MarkdownInlineDiagnostic(
        id: "tree", severity: .warning, title: "Tree", message: "Tree", range: range)
    ]
    let metrics = coordinator.updateDiagnosticOverlays(in: view, applicationRange: range)
    XCTAssertEqual(metrics.appliedCount, 1)
    coordinator.updateDiagnostics([], in: view)
    XCTAssertTrue(coordinator.appliedDiagnosticOverlays.isEmpty)
    view.reads = 0
    XCTAssertEqual(coordinator.updateDiagnosticOverlays(in: view), .unchanged)
    XCTAssertEqual(view.reads, 0)
  }
}

@MainActor
private final class InsertionDisplayTextView: NSTextView {
  var invalidationRects: [NSRect] = []
  var isComposing = false

  override func hasMarkedText() -> Bool { isComposing || super.hasMarkedText() }

  override func setNeedsDisplay(_ invalidRect: NSRect) {
    invalidationRects.append(invalidRect)
    super.setNeedsDisplay(invalidRect)
  }
}

@MainActor
private final class ParagraphRequestCounter: NSObject, @MainActor NSTextContentStorageDelegate {
  private(set) var requests = 0

  func textContentStorage(
    _ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange
  ) -> NSTextParagraph? {
    requests += 1
    return nil
  }
}

@MainActor
private final class SourceReadCountingTextView: NSTextView {
  var reads = 0

  override var string: String {
    get {
      reads += 1
      return super.string
    }
    set { super.string = newValue }
  }
}
