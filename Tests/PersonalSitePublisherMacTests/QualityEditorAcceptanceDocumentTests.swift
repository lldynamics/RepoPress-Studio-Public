import AppKit
import PublishingCoreSupport
import PublishingKnowledgeCore
import PublishingMarkdownCore
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class QualityEditorAcceptanceDocumentTests: MarkdownEditorAppKitInteractionTestCase {
  func testExternalSelectionDiscardsPendingCaretButDoesNotDiscardPendingText() async {
    for queuesText in [false, true] {
      let clock = ManualClock()
      var boundText = "body"
      var boundSelection = NSRange(location: 0, length: 0)
      var selectionWrites: [NSRange] = []
      let view = makeTextView()
      view.string = boundText
      let coordinator = MacMarkdownTextView.Coordinator(
        text: Binding(get: { boundText }, set: { boundText = $0 }),
        bodyMarkdown: boundText,
        bodyUTF16Offset: 0,
        bindingFlushClock: clock,
        selectedRange: Binding(
          get: { boundSelection },
          set: {
            boundSelection = $0
            selectionWrites.append($0)
          }
        ),
        isFrontMatterSelection: .constant(false),
        comfortConfiguration: MarkdownEditorComfortConfiguration(),
        diagnostics: [],
        onStatisticsChanged: { _ in },
        onPasteMessage: { _ in },
        onScrollPositionChanged: { _ in },
        onDroppedFiles: { _ in }
      )
      let nativeSelection = NSRange(location: 2, length: 0)
      view.setSelectedRange(nativeSelection)
      coordinator.updateSelectionBinding(from: nativeSelection)
      if queuesText {
        view.string = "body!"
        coordinator.enqueueTextBindingWrite(view.string)
      }
      await clock.waitForSleepCount(1)
      let externalSelection = NSRange(location: 3, length: 0)
      boundSelection = externalSelection
      XCTAssertTrue(
        coordinator.shouldApplyRepresentedSelection(
          selectedRange: externalSelection, isFrontMatterSelection: false, in: view))
      view.setSelectedRange(externalSelection)
      if queuesText {
        await clock.waitForSleepCount(2)
      }
      clock.advance(by: DebounceIntervals.markdownBindingFlush)
      await coordinator.waitForPendingBindingFlush()
      XCTAssertEqual(boundText, queuesText ? "body!" : "body")
      XCTAssertEqual(view.selectedRange(), externalSelection)
      XCTAssertEqual(boundSelection, externalSelection)
      XCTAssertTrue(selectionWrites.isEmpty)
      XCTAssertNil(coordinator.bindingFlushTask)
    }
  }

  func testNativeDropPublishesBodySelectionAndPreservesTheKnowledgeCitation() {
    let prefix = "---\ntitle: 😀\n---\n"
    let initialBody = "😀 references"
    let view = makeTextView()
    view.string = prefix + initialBody
    let offset = prefix.utf16.count
    var selectedRange = NSRange(location: 0, length: 0)
    var fileDrops: [[URL]] = []
    var markdownDrops: [(String, NSRange, KnowledgeCitation?)] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: .constant(view.string),
      bodyMarkdown: initialBody,
      bodyUTF16Offset: offset,
      selectedRange: Binding(get: { selectedRange }, set: { selectedRange = $0 }),
      isFrontMatterSelection: .constant(false),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      ghostText: "",
      ssgSnippets: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onGhostTextAccepted: { _ in },
      onGhostTextDismissed: {},
      onSSGSnippetShortcut: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { fileDrops.append($0) },
      onDroppedMarkdown: { markdownDrops.append(($0, $1, $2)) }
    )
    let frontMatter = NSRange(location: 4, length: 0)
    let file = URL(fileURLWithPath: "/fixture/cover.png")
    let citation = KnowledgeCitation(
      id: "cap1", documentID: UUID(), chunkID: UUID(), title: "Reference", excerpt: "Evidence")
    coordinator.handleDroppedFiles([file], at: frontMatter)
    coordinator.handleDroppedMarkdown("ignored", at: frontMatter, citation: citation)
    XCTAssertTrue(fileDrops.isEmpty)
    XCTAssertTrue(markdownDrops.isEmpty)

    coordinator.handleDroppedFiles([file], at: NSRange(location: offset + 2, length: 0))
    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(fileDrops, [[file]])
    XCTAssertEqual(selectedRange, NSRange(location: 2, length: 0))

    coordinator.handleDroppedMarkdown(
      "quoted text", at: NSRange(location: offset + 3, length: 4), citation: citation)
    coordinator.flushPendingBindingWrites()
    XCTAssertEqual(markdownDrops.count, 1)
    XCTAssertEqual(markdownDrops.first?.0, "quoted text")
    XCTAssertEqual(markdownDrops.first?.1, NSRange(location: 3, length: 4))
    XCTAssertEqual(markdownDrops.first?.2, citation)
    XCTAssertEqual(selectedRange, NSRange(location: 3, length: 4))
    XCTAssertEqual(view.string, prefix + initialBody)
  }

  func testAutomaticSnippetShortcutNotifiesOwnerWithBodyRelativeReplacement() {
    let prefix = "---\ntitle: 😀\n---\n"
    let body = "😀\n/"
    let view = makeTextView()
    view.string = prefix + body
    let coordinator = makeCoordinator(
      source: view.string, bodyMarkdown: body, bodyUTF16Offset: prefix.utf16.count)
    coordinator.ssgSnippets = [
      MarkdownSnippet(
        id: "notice", title: "Notice", detail: "Read this", systemImage: "note",
        kind: .snippet, markdown: "> Read this", shortcut: "notice")
    ]
    var candidates: [MarkdownCompletionCandidate] = []
    coordinator.onSSGSnippetShortcut = { candidates.append($0) }

    for partial in ["/notic", "/notice"] {
      view.string = prefix + "😀\n" + partial
      view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }

    XCTAssertEqual(candidates.map(\.id), ["snippet-notice"])
    XCTAssertEqual(candidates.first?.expectedText, "/notice")
    XCTAssertEqual(candidates.first?.replacementRange, NSRange(location: 3, length: 7))
    XCTAssertEqual(view.string, prefix + "😀\n/notice")
  }

  func testFocusRequestExhaustsDetachedRetriesAndCanApplyOnceWindowAttaches() async throws {
    let view = makeTextView()
    view.string = "body"
    let coordinator = makeCoordinator(
      source: view.string, bodyMarkdown: view.string, bodyUTF16Offset: 0)
    let range = NSRange(location: 2, length: 0)
    let request = MarkdownTextFocusRequest(id: UUID(), selectedRange: range)

    coordinator.requestKeyboardFocus(request, in: view)
    let detachedTask = try XCTUnwrap(coordinator.focusRequestTask)
    await detachedTask.value
    XCTAssertNil(coordinator.lastAppliedFocusRequestID)
    XCTAssertNil(coordinator.focusRequestTask)
    XCTAssertEqual(coordinator.pendingFocusRequest, request)
    XCTAssertNotEqual(view.selectedRange(), range)

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
      styleMask: .borderless, backing: .buffered, defer: false
    )
    window.contentView = view
    defer { window.orderOut(nil) }
    coordinator.requestKeyboardFocus(request, in: view)
    await coordinator.focusRequestTask?.value
    XCTAssertTrue(window.firstResponder === view)
    XCTAssertEqual(view.selectedRange(), range)
    XCTAssertEqual(coordinator.lastAppliedFocusRequestID, request.id)
    XCTAssertNil(coordinator.pendingFocusRequest)
  }

  func testNativeCommitWithoutDocumentObserverStillPublishesAndDrainsTheBinding() {
    let initial = "fixture"
    var boundText = initial
    var writes: [String] = []
    let coordinator = MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { boundText },
        set: {
          boundText = $0
          writes.append($0)
        }
      ),
      bodyMarkdown: initial,
      bodyUTF16Offset: 0,
      selectedRange: .constant(NSRange(location: 0, length: 0)),
      isFrontMatterSelection: .constant(false),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      ghostText: "",
      ssgSnippets: [],
      onStatisticsChanged: { _ in },
      onPasteMessage: { _ in },
      onGhostTextAccepted: { _ in },
      onGhostTextDismissed: {},
      onSSGSnippetShortcut: { _ in },
      onScrollPositionChanged: { _ in },
      onDroppedFiles: { _ in },
      onDroppedMarkdown: { _, _, _ in }
    )
    let view = makeTextView()
    view.string = "fixture update"
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    XCTAssertEqual(boundText, initial)
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    XCTAssertEqual(boundText, "fixture update")
    XCTAssertEqual(writes, ["fixture update"])
    XCTAssertNil(coordinator.pendingTextBindingValue)
  }

  func testCoordinatorDeinitializationCancelsEditableAndReadOnlyImageTasks() async {
    let source = "![sample](image.png)"
    var coordinator: MacMarkdownTextView.Coordinator? = makeCoordinator(
      source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    weak let weakCoordinator = coordinator
    let clock = ManualClock()
    let editableProbe = MarkdownInlineAttachmentTaskCancellationProbe()
    let readOnlyProbe = MarkdownInlineAttachmentTaskCancellationProbe()
    func loadImage(_ probe: MarkdownInlineAttachmentTaskCancellationProbe) -> Task<Void, Never> {
      Task { @MainActor in
        do {
          try await clock.sleep(for: .seconds(30))
        } catch is CancellationError {
          probe.cancelled = true
        } catch {
          XCTFail("Unexpected fixture error: \(error)")
        }
      }
    }
    let editableTask = loadImage(editableProbe)
    let readOnlyTask = loadImage(readOnlyProbe)
    coordinator?.inlineAttachmentImageTasks["fixture"] = editableTask
    coordinator?.readOnlyPresentationImageTasks = [readOnlyTask]
    await clock.waitForSleepCount(2)
    XCTAssertEqual(clock.pendingSleepCount, 2)

    coordinator = nil
    XCTAssertNil(weakCoordinator)
    XCTAssertTrue(editableTask.isCancelled)
    XCTAssertTrue(readOnlyTask.isCancelled)
    clock.advance(by: .seconds(30))
    await editableTask.value
    await readOnlyTask.value
    XCTAssertTrue(editableProbe.cancelled)
    XCTAssertTrue(readOnlyProbe.cancelled)
  }
}
