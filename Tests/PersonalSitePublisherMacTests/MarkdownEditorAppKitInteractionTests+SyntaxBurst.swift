import AppKit
import PublishingMarkdownCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownSyntaxBurstTests: MarkdownEditorAppKitInteractionTestCase {
  func testFenceChangeFinishesPreviewAndRetainsEarlierHeadingEdit() async throws {
    let (coordinator, view) = try await beginPreview()
    let location = (view.string as NSString).range(of: "let x").location
    let range = NSRange(location: location, length: 0)
    let opening = "```swift\n"
    XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: range, replacementString: opening))
    view.replaceCharacters(in: range, with: opening)
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    XCTAssertTrue(
      try XCTUnwrap(coordinator.pendingSyntaxHighlightPlan).requiresCodeBlockResynchronization)
    await coordinator.syntaxHighlightDebouncer.waitUntilIdle()
    XCTAssertEqual(coordinator.syntaxTreeDocumentRevision, 2)
    XCTAssertNil(coordinator.syntaxPreviewBase)
    let metrics = await coordinator.syntaxHighlightParser.metrics()
    XCTAssertEqual(metrics.lightweightSnapshotCount, 1)
    XCTAssertEqual(metrics.incrementalParseCount, 1)
    XCTAssertEqual(metrics.editHintParseCount, 1)
    XCTAssertEqual(metrics.fallbackParseCount, 0)
    let parsed = await MarkdownSyntaxHighlightParser().snapshot(in: view.string)
    var expected = try XCTUnwrap(parsed)
    // Full parses group runs by style. The merged viewport index requires
    // ascending locations. Check its exact order as well as all three spans.
    expected.runs.sort { $0.range.location < $1.range.location }
    XCTAssertEqual(expected.runs.map(\.style), [.heading2, .bold, .codeBlock])
    XCTAssertEqual(expected.runs.first?.range, (view.string as NSString).range(of: "## HeadingX"))
    XCTAssertEqual(coordinator.syntaxParsedSnapshotCache, expected)
  }

  func testRefocusingAfterPreviewResumesCancelledTreeUpdate() async throws {
    let (coordinator, view) = try await beginPreview()
    coordinator.readOnlyNativePresentationEnabled = true
    let original = view.string
    XCTAssertTrue(coordinator.showReadOnlyPresentation(in: view))
    coordinator.restoreEditableMarkdown(in: view)
    await coordinator.syntaxHighlightDebouncer.waitUntilIdle()
    await coordinator.syntaxTreeSynchronizationDebouncer.waitUntilIdle()
    XCTAssertEqual(view.string, original)
    XCTAssertEqual(coordinator.syntaxTreeDocumentRevision, 1)
    XCTAssertNil(coordinator.syntaxPreviewBase)
    XCTAssertNil(coordinator.pendingSyntaxHighlightPlan)
    XCTAssertNil(coordinator.pendingSyntaxParserEdit)
  }

  private func beginPreview() async throws -> (MacMarkdownTextView.Coordinator, NSTextView) {
    let initial =
      "## Heading\n\nA formula $x$ and **bold**.\n\nlet x = 1\n```\n\n"
      + String(repeating: "long document with ordinary paragraphs.\n", count: 2_600)
    let coordinator = makeCoordinator(source: initial, bodyMarkdown: initial, bodyUTF16Offset: 0)
    let view = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480))
    view.string = initial
    coordinator.scheduleMarkdownSyntaxHighlighting(for: view, text: initial)
    await coordinator.syntaxHighlightDebouncer.waitUntilIdle()
    let range = NSRange(location: "## Heading".utf16.count, length: 0)
    XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: range, replacementString: "X"))
    view.replaceCharacters(in: range, with: "X")
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    await coordinator.syntaxHighlightDebouncer.waitUntilIdle()
    XCTAssertNotNil(coordinator.syntaxPreviewBase)
    return (coordinator, view)
  }

  func testLongDocumentTypingPreviewsEachEditAndSynchronizesOnce() async throws {
    let measure = ProcessInfo.processInfo.environment["REPOPRESS_MEASURE_SYNTAX_BURST"] == "1"
    let paragraph = String(repeating: "一段正文，带有 Markdown 和 emoji 🌲。\n", count: 50)
    let initial = (0..<(measure ? 160 : 75)).map { "## Chapter \($0)\n\(paragraph)" }
      .joined(separator: "\n")
    let coordinator = makeCoordinator(source: initial, bodyMarkdown: initial, bodyUTF16Offset: 0)
    let view = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 640, height: 480))
    view.string = initial
    coordinator.scheduleMarkdownSyntaxHighlighting(for: view, text: initial)
    await coordinator.syntaxHighlightDebouncer.waitUntilIdle()

    var location = "## Chapter 0".utf16.count
    let input = measure ? "持续输入测试大纲刷新状态" : "甲🌲乙"
    let started = ContinuousClock.now
    let cpu = clock()
    for (index, character) in input.enumerated() {
      let range = NSRange(location: location, length: 0)
      let replacement = String(character)
      XCTAssertTrue(
        coordinator.textView(view, shouldChangeTextIn: range, replacementString: replacement))
      view.replaceCharacters(in: range, with: replacement)
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
      location += replacement.utf16.count
      await coordinator.syntaxHighlightDebouncer.waitUntilIdle()
      XCTAssertEqual(coordinator.syntaxParsedDocumentRevision, UInt64(index + 1))
      XCTAssertEqual(coordinator.syntaxTreeDocumentRevision, 0)
      XCTAssertEqual(coordinator.pendingSyntaxParserEdit?.baseRevision, 0)
      let preview = try XCTUnwrap(coordinator.syntaxParsedSnapshotCache)
      XCTAssertEqual(preview.range, NSRange(location: 0, length: view.string.utf16.count))
      XCTAssertTrue(
        preview.runs.contains { $0.style == .heading2 && NSLocationInRange(location - 1, $0.range) }
      )
    }
    await coordinator.syntaxTreeSynchronizationDebouncer.waitUntilIdle()
    let elapsed = started.duration(to: .now)
    let cpuSeconds = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
    let metrics = await coordinator.syntaxHighlightParser.metrics()
    if measure {
      print(
        "Syntax burst utf16=\(initial.utf16.count) edits=\(input.count) cpu=\(cpuSeconds) elapsed=\(elapsed) incremental=\(metrics.incrementalParseCount) previews=\(metrics.lightweightSnapshotCount)"
      )
    }
    XCTAssertEqual(metrics.initialParseCount, 1)
    XCTAssertEqual(metrics.incrementalParseCount, 1)
    XCTAssertEqual(metrics.editHintParseCount, 1)
    XCTAssertEqual(metrics.lightweightSnapshotCount, input.count)
    XCTAssertEqual(metrics.fallbackParseCount, 0)
    XCTAssertEqual(coordinator.syntaxTreeDocumentRevision, UInt64(input.count))
    XCTAssertNil(coordinator.pendingSyntaxParserEdit)
    XCTAssertNil(coordinator.pendingSyntaxHighlightPlan)
    let fresh = await MarkdownSyntaxHighlightParser().snapshot(in: view.string)
    XCTAssertEqual(coordinator.syntaxParsedSnapshotCache, fresh)
  }
}
