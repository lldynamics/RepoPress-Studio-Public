import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownTextViewFocusLifecycleTests: XCTestCase {
  func testWindowFocusLifecycleOrdersPreparationAndSuccessfulResignation() {
    let textView = makeTextView()
    let sibling = makeSiblingResponder()
    let window = makeWindow(textView: textView, sibling: sibling)
    defer {
      _ = window.makeFirstResponder(nil)
      window.orderOut(nil)
    }

    var events: [String] = []
    textView.willBecomeFirstResponderHandler = {
      events.append("prepare")
    }
    textView.didResignFirstResponderHandler = {
      events.append("resign")
    }

    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.firstResponder === textView)
    XCTAssertEqual(events, ["prepare"])

    XCTAssertTrue(window.makeFirstResponder(sibling))
    XCTAssertTrue(window.firstResponder === sibling)
    XCTAssertEqual(events, ["prepare", "resign"])

    // A second resign request after the successful transition is a no-op and
    // must not emit another lifecycle notification.
    _ = textView.resignFirstResponder()
    XCTAssertEqual(events, ["prepare", "resign"])

    // A later focus cycle gets one fresh pair of notifications.
    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.makeFirstResponder(sibling))
    XCTAssertEqual(events, ["prepare", "resign", "prepare", "resign"])
  }

  func testReentrantLifecycleHandlersDoNotDuplicateNotifications() {
    let textView = makeTextView()
    let sibling = makeSiblingResponder()
    let window = makeWindow(textView: textView, sibling: sibling)
    defer {
      _ = window.makeFirstResponder(nil)
      window.orderOut(nil)
    }

    var prepareCount = 0
    var resignCount = 0
    textView.willBecomeFirstResponderHandler = {
      prepareCount += 1
      _ = window.makeFirstResponder(textView)
    }
    textView.didResignFirstResponderHandler = {
      resignCount += 1
      _ = textView.resignFirstResponder()
    }

    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.makeFirstResponder(sibling))
    XCTAssertEqual(prepareCount, 1)
    XCTAssertEqual(resignCount, 1)
  }

  func testFocusLifecycleWithoutHandlersPreservesResponderBehavior() {
    let textView = makeTextView()
    let sibling = makeSiblingResponder()
    let window = makeWindow(textView: textView, sibling: sibling)
    defer {
      _ = window.makeFirstResponder(nil)
      window.orderOut(nil)
    }

    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.firstResponder === textView)
    XCTAssertTrue(window.makeFirstResponder(sibling))
    XCTAssertTrue(window.firstResponder === sibling)
  }

  func testReadOnlyPresentationFocusCycleRestoresSelectionSnapshotAndEditing() async throws {
    let source = "before $x$ after"
    let sourceSelection = (source as NSString).range(of: "$x$")
    let preservedAttribute = NSAttributedString.Key("repopress.focus-cycle-highlight")
    let state = FocusLifecyclePresentationBindingState(source: source)
    let coordinator = makeReadOnlyPresentationCoordinator(state: state)
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 320, height: 180)
    )
    textView.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
    textView.string = source
    textView.isEditable = true
    textView.isSelectable = true
    textView.usesFindBar = true
    textView.delegate = coordinator
    textView.setSelectedRange(sourceSelection)
    textView.textStorage?.addAttribute(
      preservedAttribute,
      value: "source-highlight",
      range: sourceSelection
    )

    let sibling = makeSiblingResponder()
    let window = makeWindow(textView: textView, sibling: sibling)
    coordinator.configureReadOnlyPresentationFocusBridge(on: textView)
    defer {
      coordinator.cancelReadOnlyPresentationTasks()
      textView.willBecomeFirstResponderHandler = nil
      textView.didResignFirstResponderHandler = nil
      textView.delegate = nil
      _ = window.makeFirstResponder(nil)
      window.orderOut(nil)
    }

    // This is a programmatic AppKit responder transition. It proves the
    // source starts editable before the projection is installed, without any
    // screen click or synthetic mouse event.
    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.firstResponder === textView)
    XCTAssertTrue(textView.isEditable)
    XCTAssertTrue(textView.isSelectable)
    XCTAssertEqual(textView.selectedRange(), sourceSelection)
    XCTAssertEqual(
      textView.textStorage?.attribute(
        preservedAttribute,
        at: sourceSelection.location,
        effectiveRange: nil
      ) as? String,
      "source-highlight"
    )

    // Resigning schedules the derived presentation after AppKit completes the
    // focus transition. Yielding here is intentional: it tests that lifecycle
    // boundary rather than invoking the coordinator directly.
    XCTAssertTrue(window.makeFirstResponder(sibling))
    for _ in 0..<50 where coordinator.readOnlyPresentationDocument == nil {
      await Task.yield()
      try await Task.sleep(for: .milliseconds(2))
    }

    let presentationDocument = try XCTUnwrap(
      coordinator.readOnlyPresentationDocument
    )
    XCTAssertEqual(textView.string, "before \u{FFFC} after")
    XCTAssertFalse(textView.isEditable)
    XCTAssertTrue(textView.isSelectable)
    let expectedPresentationSelection = try XCTUnwrap(
      presentationDocument.presentationRange(forSourceRange: sourceSelection)
    )
    XCTAssertEqual(textView.selectedRange(), expectedPresentationSelection)
    XCTAssertEqual(
      presentationDocument.sourceRange(
        forPresentationRange: textView.selectedRange()
      ),
      sourceSelection
    )
    XCTAssertEqual(
      coordinator.readOnlyPresentationEditableAttributedSnapshot?.attribute(
        preservedAttribute,
        at: sourceSelection.location,
        effectiveRange: nil
      ) as? String,
      "source-highlight"
    )
    XCTAssertEqual(state.text, source)

    // Refocusing restores the captured editable attributed source before the
    // responder transition completes. Verify both source selection mapping and
    // the ability to continue editing through NSTextView's real insertion API.
    XCTAssertTrue(window.makeFirstResponder(textView))
    XCTAssertTrue(window.firstResponder === textView)
    XCTAssertTrue(textView.isEditable)
    XCTAssertTrue(textView.isSelectable)
    XCTAssertEqual(textView.string, source)
    XCTAssertEqual(textView.selectedRange(), sourceSelection)
    XCTAssertEqual(
      textView.textStorage?.attribute(
        preservedAttribute,
        at: sourceSelection.location,
        effectiveRange: nil
      ) as? String,
      "source-highlight"
    )
    XCTAssertNil(coordinator.readOnlyPresentationEditableAttributedSnapshot)

    let insertionRange = NSRange(
      location: (source as NSString).length,
      length: 0
    )
    textView.setSelectedRange(insertionRange)
    textView.insertText("!", replacementRange: insertionRange)
    XCTAssertEqual(textView.string, source + "!")
    XCTAssertTrue(textView.isEditable)
  }

  func testMountedReadOnlyEditorConflictsLocalHistoryOnExternalReplacement() async throws {
    let source = "before $x$ after"
    let state = FocusLifecyclePresentationBindingState(source: source)
    let target = MarkdownEditorCommandTarget()
    let documentID = UUID()
    let controller = MacLiveEditingController()
    let hosting = NSHostingView(
      rootView: FocusLifecycleMountedEditor(state: state, target: target, documentID: documentID))
    hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
    let sibling = makeSiblingResponder()
    let window = makeWindow(textView: hosting, sibling: sibling)
    window.makeKeyAndOrderFront(nil)
    defer {
      controller.detach()
      _ = window.makeFirstResponder(nil)
      window.orderOut(nil)
    }

    try await waitForMountedEditor { target.coordinator?.textView != nil }
    let coordinator = try XCTUnwrap(target.coordinator)
    let view = try XCTUnwrap(coordinator.textView)
    XCTAssertTrue(window.makeFirstResponder(view))
    controller.configure(
      target: target, providerSummary: "Synthetic", readiness: { false },
      snapshot: { target.liveEditingSnapshot(documentID: documentID, revision: state.revision) },
      request: { _ in throw CancellationError() }, apply: { _, _, _ in false },
      cancel: { _ in })
    controller.beginHistoryObservation()

    let insertion = NSRange(location: source.utf16.count, length: 0)
    view.insertText(" local edit", replacementRange: insertion)
    try await waitForMountedEditor { controller.historyRows.count == 1 }
    let originalRow = try XCTUnwrap(controller.historyRows.first)
    XCTAssertTrue(originalRow.canUndo)
    XCTAssertTrue(target.flushPendingWrites(for: documentID))
    let undo = try XCTUnwrap(view.undoManager)
    XCTAssertTrue(window.makeFirstResponder(sibling))
    try await waitForMountedEditor {
      coordinator.readOnlyPresentationDocument?.source == source + " local edit"
    }
    XCTAssertTrue(undo.canUndo)

    let external = source + " remote edit"
    state.revision += 1
    state.text = external
    try await waitForMountedEditor { coordinator.representedText == external }
    XCTAssertTrue(window.makeFirstResponder(view))
    controller.beginHistoryObservation()

    XCTAssertEqual(view.string, external)
    XCTAssertFalse(undo.canUndo)
    XCTAssertEqual(controller.historyRows.map(\.id), [originalRow.id])
    XCTAssertNotNil(controller.historyRows.first?.conflictReason)
  }

  private func waitForMountedEditor(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    guard condition() else {
      XCTFail("Timed out waiting for the mounted editor.")
      throw CocoaError(.coderReadCorrupt)
    }
  }

  private func makeReadOnlyPresentationCoordinator(
    state: FocusLifecyclePresentationBindingState
  ) -> MacMarkdownTextView.Coordinator {
    MacMarkdownTextView.Coordinator(
      text: Binding(
        get: { state.text },
        set: { state.text = $0 }
      ),
      bodyMarkdown: state.text,
      bodyUTF16Offset: 0,
      selectedRange: Binding(
        get: { state.selectedRange },
        set: { state.selectedRange = $0 }
      ),
      isFrontMatterSelection: Binding(
        get: { state.isFrontMatterSelection },
        set: { state.isFrontMatterSelection = $0 }
      ),
      comfortConfiguration: MarkdownEditorComfortConfiguration(),
      diagnostics: [],
      readOnlyNativePresentationEnabled: true,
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
  }

  private func makeTextView() -> DroppableMarkdownTextView {
    let textView = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 320, height: 180)
    )
    textView.frame = NSRect(x: 0, y: 0, width: 320, height: 180)
    return textView
  }

  private func makeSiblingResponder() -> NSView {
    FocusLifecycleTestResponderView(
      frame: NSRect(x: 0, y: 185, width: 320, height: 24)
    )
  }

  private func makeWindow(
    textView: NSView,
    sibling: NSView
  ) -> NSWindow {
    let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 220))
    rootView.addSubview(textView)
    rootView.addSubview(sibling)

    let window = NSWindow(
      contentRect: rootView.frame,
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = rootView
    return window
  }
}

@MainActor
private final class FocusLifecyclePresentationBindingState: ObservableObject {
  @Published var text: String
  var revision: UInt64 = 0
  var selectedRange = NSRange(location: 0, length: 0)
  var isFrontMatterSelection = false

  init(source: String) {
    text = source
  }
}

@MainActor
private struct FocusLifecycleMountedEditor: View {
  @ObservedObject var state: FocusLifecyclePresentationBindingState
  let target: MarkdownEditorCommandTarget
  let documentID: UUID

  var body: some View {
    MacMarkdownTextView(
      text: $state.text, bodyMarkdown: state.text, bodyUTF16Offset: 0,
      selectedRange: .constant(NSRange(location: 0, length: 0)),
      isFrontMatterSelection: .constant(false),
      comfortConfiguration: MarkdownEditorComfortConfiguration(), diagnostics: [], attachments: [],
      readOnlyNativePresentationEnabled: true, ghostText: "", ssgSnippets: [],
      commandTarget: target, commandTargetDocumentID: documentID,
      onStatisticsChanged: { _ in }, onFileDropTargetChanged: { _ in },
      onPasteMessage: { _ in }, onEditRequestHandled: { _ in },
      onGhostTextAccepted: { _ in }, onGhostTextDismissed: {},
      onInlineAICompletionRequested: {}, onSSGSnippetShortcut: { _ in },
      onLiveBodyChange: { _, _ in state.revision += 1 },
      onScrollPositionChanged: { _ in }, onDroppedFiles: { _ in },
      onDroppedMarkdown: { _, _, _ in })
  }
}

private final class FocusLifecycleTestResponderView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
