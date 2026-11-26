import AppKit
import PublishingMarkdownCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownLiveBlockInteractionTests: MarkdownEditorAppKitInteractionTestCase {
  func testRealTableCardLifecyclePreservesTextSelectionAndUndo() async throws {
    let source = "Intro\n\n| 项目 | 数量 |\n| --- | --- |\n| 苹果 🍎 | 3 |\n\nTail"
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let textView = DroppableMarkdownTextView.makeTextKit2(
      frame: NSRect(x: 0, y: 0, width: 640, height: 480),
      containerSize: NSSize(width: 640, height: 480))
    textView.string = source
    textView.delegate = coordinator
    textView.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
    let fullRange = NSRange(location: 0, length: source.utf16.count)
    let canUndoBefore = textView.undoManager?.canUndo ?? false
    coordinator.applyInlineAttachmentDrawings(in: textView, applicationRange: fullRange)
    XCTAssertTrue(textView.markdownInlineAttachmentDrawings.isEmpty)
    coordinator.updateLiveBlockPreviewPolicy(true, in: textView)
    defer {
      coordinator.updateLiveBlockPreviewPolicy(false, in: textView)
      coordinator.inlineAttachmentDrawingApplicationTask?.cancel()
      textView.delegate = nil
    }
    let deadline = ContinuousClock.now + .seconds(8)
    while textView.markdownInlineAttachmentDrawings.isEmpty && ContinuousClock.now < deadline {
      coordinator.applyInlineAttachmentDrawings(in: textView, applicationRange: fullRange)
      try await Task.sleep(for: .milliseconds(40))
    }
    let drawing = try XCTUnwrap(textView.markdownInlineAttachmentDrawings.values.first)
    XCTAssertNotNil(drawing.image)
    XCTAssertGreaterThan(drawing.frame.height, 24)
    XCTAssertEqual(textView.string, source)
    XCTAssertTrue(textView.revealLiveBlockSource(forKey: drawing.key))
    coordinator.applyInlineAttachmentDrawings(in: textView, applicationRange: fullRange)
    XCTAssertEqual(textView.selectedRange().location, drawing.documentRange.location)
    XCTAssertTrue(textView.markdownInlineAttachmentDrawings.isEmpty)
    textView.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
    coordinator.applyInlineAttachmentDrawings(in: textView, applicationRange: fullRange)
    XCTAssertFalse(textView.markdownInlineAttachmentDrawings.isEmpty)
    coordinator.updateLiveBlockPreviewPolicy(false, in: textView)
    XCTAssertTrue(textView.markdownInlineAttachmentDrawings.isEmpty)
    XCTAssertEqual(textView.string, source)
    XCTAssertEqual(textView.undoManager?.canUndo ?? false, canUndoBefore)
  }

  func testLiveBlockClickRevealsExactSourceStartWithoutMutatingTextOrUndoState() throws {
    let source = "Intro\n\n| A | B |\n| - | - |\n| 😀 | x |\n\nTail"
    let blockRange = (source as NSString).range(of: "| A | B |\n| - | - |\n| 😀 | x |")
    let textView = makeTextView()
    textView.string = source
    textView.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
    textView.undoManager?.removeAllActions()
    let canUndoBefore = textView.undoManager?.canUndo ?? false
    textView.markdownInlineAttachmentDrawings = [
      "table": drawing(
        key: "table",
        content: .liveBlock(
          MarkdownLiveBlock(
            range: blockRange, kind: .table,
            source: (source as NSString).substring(with: blockRange)),
          width: 480,
          fontSize: 13,
          dark: false
        ),
        range: blockRange,
        sourceText: (source as NSString).substring(with: blockRange),
        frame: NSRect(x: 0, y: 0, width: 320, height: 120)
      )
    ]

    XCTAssertTrue(textView.revealLiveBlockSource(at: NSPoint(x: 100, y: 50)))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: blockRange.location, length: 0))
    XCTAssertEqual(textView.string, source)
    XCTAssertEqual(textView.undoManager?.canUndo ?? false, canUndoBefore)
  }

  func testStaleLiveBlockSourceIsRejectedWithoutChangingSelection() throws {
    let source = "Before\n\n```mermaid\ngraph TD\n```\n\nAfter"
    let blockRange = (source as NSString).range(of: "```mermaid\ngraph TD\n```")
    let textView = makeTextView()
    textView.string = source.replacingOccurrences(of: "graph TD", with: "graph LR")
    textView.setSelectedRange(NSRange(location: 2, length: 0))
    textView.markdownInlineAttachmentDrawings = [
      "stale": drawing(
        key: "stale",
        content: .liveBlock(
          MarkdownLiveBlock(
            range: blockRange,
            kind: .mermaid,
            source: (source as NSString).substring(with: blockRange)
          ),
          width: 480,
          fontSize: 13,
          dark: false
        ),
        range: blockRange,
        sourceText: (source as NSString).substring(with: blockRange),
        frame: NSRect(x: 0, y: 0, width: 320, height: 120)
      )
    ]

    XCTAssertFalse(textView.revealLiveBlockSource(at: NSPoint(x: 100, y: 50)))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 2, length: 0))
    XCTAssertEqual(textView.string, source.replacingOccurrences(of: "graph TD", with: "graph LR"))
  }

  func testImageAndFormulaFramesDoNotInterceptLiveBlockReveal() {
    let source = "Text with image and formula"
    let textView = makeTextView()
    textView.string = source
    textView.setSelectedRange(NSRange(location: 3, length: 0))
    textView.markdownInlineAttachmentDrawings = [
      "image": drawing(
        key: "image",
        content: .image(path: "cover.png", accessibilityText: "封面"),
        range: NSRange(location: 0, length: 4),
        sourceText: "Text",
        frame: NSRect(x: 0, y: 0, width: 320, height: 120)
      ),
      "formula": drawing(
        key: "formula",
        content: .formula(source: "x^2", displayMode: .display, fontSize: 13),
        range: NSRange(location: 5, length: 2),
        sourceText: "wi",
        frame: NSRect(x: 0, y: 0, width: 320, height: 120)
      ),
    ]

    XCTAssertFalse(textView.revealLiveBlockSource(at: NSPoint(x: 100, y: 50)))
    XCTAssertEqual(textView.selectedRange(), NSRange(location: 3, length: 0))
    XCTAssertEqual(textView.string, source)
  }

  func testLiveBlockAccessibilityPressRevealsSourceWithoutUndoMutation() throws {
    let source = "Intro\n\n```mermaid\ngraph TD\n```"
    let blockRange = (source as NSString).range(of: "```mermaid\ngraph TD\n```")
    let textView = makeTextView()
    textView.string = source
    textView.setSelectedRange(NSRange(location: 0, length: 0))
    textView.undoManager?.removeAllActions()
    let canUndoBefore = textView.undoManager?.canUndo ?? false
    textView.markdownInlineAttachmentDrawings = [
      "mermaid": drawing(
        key: "mermaid",
        content: .liveBlock(
          MarkdownLiveBlock(
            range: blockRange,
            kind: .mermaid,
            source: (source as NSString).substring(with: blockRange)
          ),
          width: 480,
          fontSize: 13,
          dark: false
        ),
        range: blockRange,
        sourceText: (source as NSString).substring(with: blockRange),
        frame: NSRect(x: 0, y: 0, width: 320, height: 120)
      )
    ]

    let element = try XCTUnwrap(textView.markdownInlineAttachmentAccessibilityElements.first)
    XCTAssertTrue(element.performAccessibilityPress())
    XCTAssertEqual(textView.selectedRange(), NSRange(location: blockRange.location, length: 0))
    XCTAssertEqual(textView.string, source)
    XCTAssertEqual(textView.undoManager?.canUndo ?? false, canUndoBefore)
  }

  private func drawing(
    key: String,
    content: MarkdownInlineAttachmentDrawing.Content,
    range: NSRange,
    sourceText: String,
    frame: NSRect
  ) -> MarkdownInlineAttachmentDrawing {
    MarkdownInlineAttachmentDrawing(
      key: key,
      content: content,
      documentRange: range,
      sourceText: sourceText,
      frame: frame,
      renderingAttributesSnapshots: [],
      originalParagraphStyle: nil,
      minimumLineHeight: 20,
      image: NSImage(size: NSSize(width: 8, height: 8)),
      isImageLoading: false
    )
  }
}

@MainActor
extension MarkdownLiveBlockInteractionTests {
  func testPreviewSessionEvictsLeastRecentlyUsedImageAfterEightEntries() async throws {
    let session = MarkdownLiveBlockPreviewSession()
    session.isEnabled = true
    defer { session.reset() }
    var readyCount = 0
    func block(_ index: Int) -> MarkdownLiveBlock {
      let source = "{{< figure src=\"isolated-\(index).png\" >}}"
      return MarkdownLiveBlock(
        range: NSRange(location: 0, length: source.utf16.count), kind: .shortcode, source: source)
    }
    func cached(_ index: Int) -> NSImage? {
      session.image(for: block(index), width: 480, fontSize: 16, dark: false) { readyCount += 1 }
    }
    for index in 0..<8 {
      XCTAssertNil(cached(index))
      let deadline = ContinuousClock.now + .seconds(8)
      while readyCount < index + 1, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertEqual(readyCount, index + 1)
      XCTAssertNotNil(cached(index))
    }
    let newest = try XCTUnwrap(cached(7))
    // Refresh the first entry. The second entry must now be the eviction victim.
    let first = try XCTUnwrap(cached(0))
    XCTAssertNil(cached(8))
    let deadline = ContinuousClock.now + .seconds(8)
    while readyCount < 9, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(readyCount, 9)
    XCTAssertTrue(cached(0) === first)
    XCTAssertTrue(cached(7) === newest)
    XCTAssertNotNil(cached(8))
    XCTAssertNil(cached(1), "The least recently used preview must be rendered again")
    session.cancelPending()
    session.isEnabled = false
    XCTAssertNil(cached(7), "Disabling previews must release every cached image")
  }

  func testPreviewFailureCacheSuppressesRetriesAndBoundsItsHistory() async throws {
    let session = MarkdownLiveBlockPreviewSession()
    session.isEnabled = true
    defer { session.reset() }
    var readyCount = 0
    func request(_ index: Int) -> NSImage? {
      let source = String(repeating: "x", count: 16_001) + String(index)
      let block = MarkdownLiveBlock(
        range: NSRange(location: 0, length: source.utf16.count), kind: .shortcode, source: source)
      return session.image(for: block, width: 480, fontSize: 16, dark: false) { readyCount += 1 }
    }
    // Oversized input is rejected without WebKit; every distinct failure is
    // remembered and a repeated frame must not start the same render again.
    for index in 0...80 {
      XCTAssertNil(request(index))
      for _ in 0..<100 where readyCount != index + 1 { await Task.yield() }
      XCTAssertEqual(readyCount, index + 1)
    }
    XCTAssertNil(request(80))
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(readyCount, 81)
    XCTAssertNil(request(0), "Old failure history is cleared when the bounded cache fills")
    for _ in 0..<100 where readyCount != 82 { await Task.yield() }
    XCTAssertEqual(readyCount, 82)
  }
}
