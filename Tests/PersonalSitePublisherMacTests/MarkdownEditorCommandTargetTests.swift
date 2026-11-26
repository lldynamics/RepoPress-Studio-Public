import AppKit
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorCommandTargetTests: MarkdownEditorAppKitInteractionTestCase {
  func testExplicitSaveDrainsOnlyItsMountedEditor() {
    let first = makeCoordinator(source: "first", bodyMarkdown: "first", bodyUTF16Offset: 0)
    let second = makeCoordinator(source: "second", bodyMarkdown: "second", bodyUTF16Offset: 0)
    let firstView = NSTextView()
    let secondView = NSTextView()
    first.textView = firstView
    second.textView = secondView
    firstView.string = "first edited"
    secondView.string = "second edited"
    first.textDidChange(Notification(name: NSText.didChangeNotification, object: firstView))
    second.textDidChange(Notification(name: NSText.didChangeNotification, object: secondView))
    let target = MarkdownEditorCommandTarget()
    target.bind(to: first, documentID: nil)

    XCTAssertEqual(first.text, "first")
    XCTAssertTrue(target.flushPendingWrites())
    XCTAssertEqual(first.text, "first edited")
    XCTAssertEqual(second.text, "second")
    second.flushPendingBindingWrites()
  }

  func testExplicitSaveDoesNotCommitMarkedInput() {
    let coordinator = makeCoordinator(source: "body", bodyMarkdown: "body", bodyUTF16Offset: 0)
    let textView = ComposingTextView()
    coordinator.textView = textView
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: nil)

    XCTAssertFalse(target.flushPendingWrites())
    XCTAssertEqual(coordinator.text, "body")
  }

  func testUnmountedEditorCannotClaimInputWasFlushed() {
    XCTAssertFalse(MarkdownEditorCommandTarget().flushPendingWrites())
  }

  func testStaleCommandCannotFlushAnotherDraftAfterSelectionChanges() {
    let coordinator = makeCoordinator(source: "body", bodyMarkdown: "body", bodyUTF16Offset: 0)
    let textView = NSTextView()
    coordinator.textView = textView
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: UUID())
    XCTAssertFalse(target.flushPendingWrites(for: UUID()))
    XCTAssertTrue(target.flushPendingWrites(for: target.documentID))
  }

  func testSaveCheckpointChangesWithNativeTextBeforeTheBindingFlushes() throws {
    let fixture = makeHistoryFixture(source: "body")
    defer { fixture.coordinator.flushPendingBindingWrites() }
    let before = try XCTUnwrap(fixture.target.saveCheckpoint(for: fixture.documentID))

    insert(" edited", in: fixture.view)

    XCTAssertEqual(fixture.view.string, "body edited")
    XCTAssertEqual(fixture.coordinator.text, "body")
    let after = try XCTUnwrap(fixture.target.saveCheckpoint(for: fixture.documentID))
    XCTAssertNotEqual(after, before)
    XCTAssertEqual(after.documentID, before.documentID)
    XCTAssertEqual(after.textViewID, before.textViewID)
    XCTAssertGreaterThan(after.revision, before.revision)
  }

  func testSaveCheckpointRejectsMarkedInputWrongDocumentAndStaleMount() {
    let fixture = makeHistoryFixture(source: "body")
    XCTAssertNotNil(fixture.target.saveCheckpoint(for: fixture.documentID))
    XCTAssertNil(fixture.target.saveCheckpoint(for: UUID()))

    fixture.view.isComposing = true
    XCTAssertNil(fixture.target.saveCheckpoint(for: fixture.documentID))
    fixture.view.isComposing = false
    XCTAssertNotNil(fixture.target.saveCheckpoint(for: fixture.documentID))

    let replacement = PrivateUndoTextView()
    fixture.coordinator.textView = replacement
    XCTAssertNil(fixture.target.saveCheckpoint(for: fixture.documentID))
    fixture.target.bind(to: fixture.coordinator, documentID: fixture.documentID)
    XCTAssertNotNil(fixture.target.saveCheckpoint(for: fixture.documentID))
    fixture.target.unbind(from: fixture.coordinator)
    XCTAssertNil(fixture.target.saveCheckpoint(for: fixture.documentID))
  }

  func testUndoAndRedoReuseTheMountedNativeManagerAndFlushOnlyItsEditor() {
    let first = makeHistoryFixture(source: "first")
    let second = makeHistoryFixture(source: "second")
    XCTAssertFalse(first.target.canUndo(for: first.documentID))
    XCTAssertFalse(first.target.canRedo(for: first.documentID))
    insert(" changed", in: first.view)
    insert(" pending", in: second.view)

    XCTAssertTrue(first.target.canUndo(for: first.documentID))
    XCTAssertFalse(first.target.canRedo(for: first.documentID))
    XCTAssertTrue(first.target.undo(for: first.documentID))
    XCTAssertEqual(first.view.string, "first")
    XCTAssertEqual(first.coordinator.text, "first")
    XCTAssertFalse(first.target.canUndo(for: first.documentID))
    XCTAssertTrue(first.target.canRedo(for: first.documentID))
    XCTAssertEqual(second.view.string, "second pending")
    XCTAssertEqual(second.coordinator.text, "second")

    XCTAssertTrue(first.target.redo(for: first.documentID))
    XCTAssertEqual(first.view.string, "first changed")
    XCTAssertEqual(first.coordinator.text, "first changed")
    XCTAssertTrue(first.target.canUndo(for: first.documentID))
    XCTAssertFalse(first.target.canRedo(for: first.documentID))
    second.coordinator.flushPendingBindingWrites()
  }

  func testWrongDocumentAndMarkedInputCannotUndoOrRedo() {
    let fixture = makeHistoryFixture(source: "body")
    insert(" edited", in: fixture.view)
    let wrongDocumentID = UUID()
    XCTAssertFalse(fixture.target.canUndo(for: wrongDocumentID))
    XCTAssertFalse(fixture.target.canRedo(for: wrongDocumentID))
    XCTAssertFalse(fixture.target.undo(for: wrongDocumentID))
    XCTAssertFalse(fixture.target.redo(for: wrongDocumentID))
    fixture.view.isComposing = true
    XCTAssertFalse(fixture.target.canUndo(for: fixture.documentID))
    XCTAssertFalse(fixture.target.undo(for: fixture.documentID))
    XCTAssertEqual(fixture.view.string, "body edited")

    fixture.view.isComposing = false
    XCTAssertTrue(fixture.target.undo(for: fixture.documentID))
    fixture.view.isComposing = true
    XCTAssertFalse(fixture.target.canRedo(for: fixture.documentID))
    XCTAssertFalse(fixture.target.redo(for: fixture.documentID))
    fixture.view.isComposing = false
    XCTAssertTrue(fixture.target.redo(for: fixture.documentID))
    XCTAssertEqual(fixture.coordinator.text, "body edited")
  }

  func testRebindingAndOldMountDismantleCannotTouchTheOtherEditorHistory() {
    let first = makeHistoryFixture(source: "first")
    let second = makeHistoryFixture(source: "second")
    insert(" A", in: first.view)
    insert(" B", in: second.view)
    first.target.bind(to: second.coordinator, documentID: second.documentID)
    first.target.unbind(from: first.coordinator)

    XCTAssertNil(first.coordinator.commandTarget)
    XCTAssertFalse(first.target.undo(for: first.documentID))
    XCTAssertFalse(second.target.undo(for: second.documentID))
    XCTAssertTrue(first.target.undo(for: second.documentID))
    XCTAssertEqual(first.view.string, "first A")
    XCTAssertEqual(second.view.string, "second")
    XCTAssertTrue(first.view.undoManager?.canUndo == true)
    first.target.unbind(from: second.coordinator)
    XCTAssertFalse(first.target.canRedo(for: second.documentID))
    XCTAssertFalse(first.target.redo(for: second.documentID))
    first.coordinator.flushPendingBindingWrites()
  }

  func testChangingDocumentOnTheSameNativeEditorClearsItsOldUndoStack() {
    let fixture = makeHistoryFixture(source: "old document")
    insert(" edit", in: fixture.view)
    XCTAssertTrue(fixture.target.canUndo(for: fixture.documentID))
    let nextDocumentID = UUID()
    fixture.target.bind(to: fixture.coordinator, documentID: nextDocumentID)
    XCTAssertFalse(fixture.target.undo(for: fixture.documentID))
    XCTAssertFalse(fixture.target.canUndo(for: nextDocumentID))
    XCTAssertFalse(fixture.target.canRedo(for: nextDocumentID))
    XCTAssertEqual(fixture.view.string, "old document edit")
    fixture.coordinator.flushPendingBindingWrites()
  }

  func testReplacedNativeTextViewCannotUseTheOldMount() {
    let fixture = makeHistoryFixture(source: "old view")
    insert(" edit", in: fixture.view)
    let replacement = PrivateUndoTextView()
    fixture.coordinator.textView = replacement
    XCTAssertFalse(fixture.target.canUndo(for: fixture.documentID))
    XCTAssertFalse(fixture.target.undo(for: fixture.documentID))
    XCTAssertFalse(fixture.target.flushPendingWrites(for: fixture.documentID))
    XCTAssertEqual(fixture.view.string, "old view edit")
    fixture.coordinator.textView = fixture.view
    fixture.coordinator.flushPendingBindingWrites()
  }

  func testPublishedAvailabilityTracksNativeUndoRedoCompositionAndUnbinding() async {
    let fixture = makeHistoryFixture(source: "body")
    await drainHistoryRefresh()
    XCTAssertEqual(fixture.target.historyAvailability.documentID, fixture.documentID)
    XCTAssertFalse(fixture.target.historyAvailability.canUndo)
    insert(" edited", in: fixture.view)
    await drainHistoryRefresh()
    XCTAssertTrue(fixture.target.historyAvailability.canUndo)

    // Exercise the same native manager used by responder-chain Cmd-Z, without
    // calling the toolbar bridge. Notifications must update its state too.
    fixture.view.undoManager?.undo()
    await drainHistoryRefresh()
    XCTAssertFalse(fixture.target.historyAvailability.canUndo)
    XCTAssertTrue(fixture.target.historyAvailability.canRedo)
    fixture.view.isComposing = true
    NotificationCenter.default.post(
      name: NSTextView.didChangeSelectionNotification,
      object: fixture.view)
    await drainHistoryRefresh()
    XCTAssertFalse(fixture.target.historyAvailability.canRedo)
    fixture.view.isComposing = false
    NotificationCenter.default.post(
      name: NSTextView.didChangeSelectionNotification,
      object: fixture.view)
    await drainHistoryRefresh()
    XCTAssertTrue(fixture.target.historyAvailability.canRedo)
    fixture.view.undoManager?.redo()
    await drainHistoryRefresh()
    XCTAssertTrue(fixture.target.historyAvailability.canUndo)

    _ = fixture.coordinator.updateRepresentedText("external document")
    fixture.coordinator.replaceDocumentTextFromExternalUpdate("external document", in: fixture.view)
    await drainHistoryRefresh()
    XCTAssertFalse(fixture.target.historyAvailability.canUndo)
    XCTAssertFalse(fixture.target.historyAvailability.canRedo)

    fixture.target.unbind(from: fixture.coordinator)
    await drainHistoryRefresh()
    XCTAssertNil(fixture.target.historyAvailability.documentID)
    XCTAssertFalse(fixture.target.historyAvailability.canUndo)
    XCTAssertFalse(fixture.target.historyAvailability.canRedo)
    fixture.coordinator.flushPendingBindingWrites()
  }

  private func drainHistoryRefresh() async {
    // Bounded actor turns, not a WindowServer run loop or wall-clock delay.
    for _ in 0..<4 { await Task.yield() }
  }

  private func makeHistoryFixture(source: String) -> (
    coordinator: MacMarkdownTextView.Coordinator, view: PrivateUndoTextView,
    target: MarkdownEditorCommandTarget, documentID: UUID
  ) {
    let coordinator = makeCoordinator(source: source, bodyMarkdown: source, bodyUTF16Offset: 0)
    let view = PrivateUndoTextView()
    view.string = source
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    let target = MarkdownEditorCommandTarget()
    let documentID = UUID()
    target.bind(to: coordinator, documentID: documentID)
    return (coordinator, view, target, documentID)
  }

  private func insert(_ text: String, in view: PrivateUndoTextView) {
    guard let manager = view.undoManager else {
      XCTFail("Synthetic editor must own its private undo manager")
      return
    }
    manager.beginUndoGrouping()
    view.insertText(
      text,
      replacementRange: NSRange(
        location: (view.string as NSString).length,
        length: 0))
    manager.endUndoGrouping()
    view.breakUndoCoalescing()
  }
}

@MainActor
private final class ComposingTextView: NSTextView {
  override func hasMarkedText() -> Bool { true }
}

@MainActor
private final class PrivateUndoTextView: NSTextView {
  private let privateUndoManager: UndoManager = {
    let manager = UndoManager()
    manager.groupsByEvent = false
    return manager
  }()
  var isComposing = false

  override var undoManager: UndoManager? { privateUndoManager }
  override func hasMarkedText() -> Bool { isComposing }
}

// Merge these functions into the owning test lane; imports intentionally omitted.
extension MarkdownEditorCommandTargetTests {
  func testLiveEditingMarkerOverlayPreservesNativeTextSelectionAndUndo() {
    let fixture = makeHistoryFixture(source: "A😀 body")
    fixture.view.setSelectedRange(NSRange(location: 3, length: 2))
    let selection = fixture.view.selectedRanges
    let undo = fixture.view.undoManager
    let marker = MarkdownLiveEditingMarker(
      id: UUID(), range: NSRange(location: 1, length: 2), authorName: "Fixture assistant",
      isAssistant: true)
    fixture.target.updateLiveEditingMarkers(
      [marker], expectedBody: fixture.view.string, documentID: fixture.documentID)
    let overlay = fixture.view.subviews.compactMap { $0 as? MarkdownLiveEditingOverlayView }.first
    XCTAssertNotNil(overlay)
    XCTAssertNil(overlay?.hitTest(.zero))
    XCTAssertFalse(overlay?.acceptsFirstResponder ?? true)
    XCTAssertTrue(
      fixture.target.revealLiveEditingMarker(
        range: marker.range, expectedBody: fixture.view.string, documentID: fixture.documentID))
    XCTAssertEqual(fixture.view.string, "A😀 body")
    XCTAssertEqual(fixture.view.selectedRanges, selection)
    XCTAssertTrue(fixture.view.undoManager === undo)
    XCTAssertFalse(undo?.canUndo ?? true)
    fixture.view.isComposing = true
    XCTAssertNil(overlay?.accessibilityValue())
    XCTAssertFalse(
      fixture.target.revealLiveEditingMarker(
        range: marker.range, expectedBody: fixture.view.string, documentID: fixture.documentID))
    fixture.view.isComposing = false
    XCTAssertFalse(
      fixture.target.revealLiveEditingMarker(
        range: marker.range, expectedBody: "stale", documentID: fixture.documentID))
    fixture.target.clearLiveEditingMarkers()
    XCTAssertFalse(fixture.view.subviews.contains { $0 is MarkdownLiveEditingOverlayView })
  }

  func testLiveEditingMarkerValidationRejectsInvalidAndSplitSurrogateRanges() {
    let body = "A😀e\u{301}Z"
    XCTAssertTrue(
      MarkdownLiveEditingMarkerValidation.isValid(NSRange(location: 1, length: 2), in: body))
    XCTAssertTrue(
      MarkdownLiveEditingMarkerValidation.isValid(NSRange(location: 3, length: 1), in: body))
    XCTAssertTrue(
      MarkdownLiveEditingMarkerValidation.isValid(NSRange(location: 6, length: 0), in: body))
    for range in [
      NSRange(location: 2, length: 0), NSRange(location: 1, length: 1),
      NSRange(location: -1, length: 0), NSRange(location: NSNotFound, length: 0),
      NSRange(location: 0, length: -1), NSRange(location: 1, length: Int.max),
    ] {
      XCTAssertFalse(MarkdownLiveEditingMarkerValidation.isValid(range, in: body))
    }
  }

  func testLiveEditingMarkerMappingRequiresExactBodyAndSafeOffsetArithmetic() {
    let prefix = "---\ntitle: fixture\n---\n"
    let body = "😀e\u{301}"
    XCTAssertTrue(
      MarkdownLiveEditingMarkerValidation.matches(
        document: prefix + body, body: body, offset: prefix.utf16.count))
    XCTAssertFalse(
      MarkdownLiveEditingMarkerValidation.matches(
        document: prefix + body, body: "😀é", offset: prefix.utf16.count))
    XCTAssertFalse(
      MarkdownLiveEditingMarkerValidation.matches(
        document: prefix + body, body: body, offset: prefix.utf16.count + 1))
    XCTAssertFalse(
      MarkdownLiveEditingMarkerValidation.matches(
        document: body, body: body, offset: Int.max))
    XCTAssertEqual(
      MarkdownLiveEditingMarkerValidation.documentRange(
        for: NSRange(location: 2, length: 0), body: body, offset: prefix.utf16.count),
      NSRange(location: prefix.utf16.count + 2, length: 0))
    XCTAssertNil(
      MarkdownLiveEditingMarkerValidation.documentRange(
        for: NSRange(location: 2, length: 1), body: body, offset: Int.max))
    XCTAssertEqual(MarkdownLiveEditingMarkerValidation.maximumMarkers, 50)
  }
}
