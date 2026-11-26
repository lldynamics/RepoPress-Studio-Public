import AppKit
import XCTest

@testable import PersonalSitePublisherMac

/// AI inspector acceptance must join the editor's native Undo stack instead of
/// arriving as an external replacement that clears it.
@MainActor
final class MarkdownEditorUndoableReplacementTests: MarkdownEditorAppKitInteractionTestCase {
  func testBodyReplacementIsOneUndoStepAndKeepsEarlierUserHistory() throws {
    let prefix = "---\ntitle: Synthetic\n---\n"
    let body = "alpha beta"
    let coordinator = makeCoordinator(
      source: prefix + body, bodyMarkdown: body, bodyUTF16Offset: (prefix as NSString).length)
    let view = ReplacementPrivateUndoTextView()
    view.string = prefix + body
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    let id = UUID()
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: id)
    let manager = try XCTUnwrap(view.undoManager)
    manager.beginUndoGrouping()
    view.insertText(
      " gamma", replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
    manager.endUndoGrouping()
    view.breakUndoCoalescing()
    if !coordinator.representedText.utf16.elementsEqual(view.string.utf16) {
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }

    XCTAssertTrue(
      target.applyUndoableBodyReplacement(
        documentID: id, expectedBody: "alpha beta gamma",
        updatedBody: "alpha beta gamma\n\nAI tail", actionName: "AI"))
    XCTAssertEqual(view.string, prefix + "alpha beta gamma\n\nAI tail")
    XCTAssertEqual(coordinator.bodyMarkdown, "alpha beta gamma\n\nAI tail")
    XCTAssertEqual(view.selectedRange().location, (view.string as NSString).length)

    manager.undo()
    XCTAssertEqual(view.string, prefix + "alpha beta gamma")
    manager.undo()
    XCTAssertEqual(view.string, prefix + body)
    manager.redo()
    manager.redo()
    XCTAssertEqual(view.string, prefix + "alpha beta gamma\n\nAI tail")
    coordinator.flushPendingBindingWrites()
  }

  func testStaleBodyOrComposingInputFailsClosedWithoutHistory() throws {
    let body = "draft body"
    let coordinator = makeCoordinator(source: body, bodyMarkdown: body, bodyUTF16Offset: 0)
    let view = ReplacementPrivateUndoTextView()
    view.string = body
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    let id = UUID()
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: id)

    XCTAssertFalse(
      target.applyUndoableBodyReplacement(
        documentID: id, expectedBody: "older body", updatedBody: "new", actionName: "AI"))
    XCTAssertFalse(
      target.applyUndoableBodyReplacement(
        documentID: UUID(), expectedBody: body, updatedBody: "new", actionName: "AI"))
    view.isComposing = true
    XCTAssertFalse(
      target.applyUndoableBodyReplacement(
        documentID: id, expectedBody: body, updatedBody: "new", actionName: "AI"))
    XCTAssertEqual(view.string, body)
    XCTAssertFalse(view.undoManager?.canUndo == true)
    coordinator.flushPendingBindingWrites()
  }

  func testMountedTargetLookupIsScopedToHostWindowAndDocument() {
    let body = "body"
    let coordinator = makeCoordinator(source: body, bodyMarkdown: body, bodyUTF16Offset: 0)
    let view = ReplacementPrivateUndoTextView()
    view.string = body
    coordinator.textView = view
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled], backing: .buffered, defer: true)
    window.contentView = view
    let otherWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled], backing: .buffered, defer: true)
    let id = UUID()
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: id)

    XCTAssertTrue(MarkdownEditorCommandTarget.mountedTarget(for: id, in: window) === target)
    XCTAssertNil(MarkdownEditorCommandTarget.mountedTarget(for: id, in: otherWindow))
    XCTAssertNil(MarkdownEditorCommandTarget.mountedTarget(for: UUID(), in: window))
    XCTAssertNil(MarkdownEditorCommandTarget.mountedTarget(for: id, in: nil))
    target.unbind(from: coordinator)
    XCTAssertNil(MarkdownEditorCommandTarget.mountedTarget(for: id, in: window))
    coordinator.flushPendingBindingWrites()
  }
}

@MainActor
private final class ReplacementPrivateUndoTextView: NSTextView {
  private let history: UndoManager = {
    let manager = UndoManager()
    manager.groupsByEvent = false
    return manager
  }()
  var isComposing = false
  override var undoManager: UndoManager? { history }
  override func hasMarkedText() -> Bool { isComposing }
}
