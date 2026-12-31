import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class EditorAIReviewPresentationTests: XCTestCase {
  func testGhostCommandPolicyRejectsMarkedTextAndNonCollapsedSelections() {
    let cursor = NSRange(location: 3, length: 0)
    XCTAssertFalse(
      MarkdownGhostTextCommandPolicy.shouldAccept(
        ghostText: "续写", selectedRange: cursor, bodyUTF16Offset: 0, hasMarkedText: true
      ))
    XCTAssertFalse(
      MarkdownGhostTextCommandPolicy.shouldAccept(
        ghostText: "续写", selectedRange: NSRange(location: 3, length: 1), bodyUTF16Offset: 0,
        hasMarkedText: false
      ))
    XCTAssertFalse(
      MarkdownGhostTextCommandPolicy.shouldDismiss(ghostText: "续写", hasMarkedText: true))
  }

  func testGhostCommandPolicyAcceptsOnlyCollapsedBodyCursor() {
    XCTAssertTrue(
      MarkdownGhostTextCommandPolicy.shouldAccept(
        ghostText: "续写", selectedRange: NSRange(location: 4, length: 0), bodyUTF16Offset: 4,
        hasMarkedText: false
      ))
    XCTAssertFalse(
      MarkdownGhostTextCommandPolicy.shouldAccept(
        ghostText: "续写", selectedRange: NSRange(location: 3, length: 0), bodyUTF16Offset: 4,
        hasMarkedText: false
      ))
  }

  @MainActor
  func testGhostOverlayDoesNotInterceptPointerEvents() {
    let overlay = MarkdownGhostTextOverlayView(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
    XCTAssertNil(overlay.hitTest(NSPoint(x: 10, y: 10)))
  }

  @MainActor
  func testReviewKeysLeaveModifiedShortcutsAndPlainReturnAlone() throws {
    for (key, flags): (String, NSEvent.ModifierFlags) in [
      ("n", .command), ("y", .command), ("k", [.command, .shift]), ("j", .control),
      ("y", .option), ("n", .shift), ("\r", []), ("\r", [.command, .shift]),
      ("\u{1B}", .command), ("\t", []), ("a", []),
    ] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
          isARepeat: false, keyCode: 0))
      XCTAssertNil(EditorAIReviewShortcut(event: event), "Unexpected shortcut for \(flags) \(key)")
    }
  }

  @MainActor
  func testReviewKeysAreScopedToTheFocusedReviewControl() async throws {
    // An offscreen XCTest host can be non-key. Forward unclaimed Command-Return to
    // the same SwiftUI window equivalent that AppKit dispatches in an active app.
    final class ChatInput: NSTextView {
      override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.keyCode == 36,
          window?.performKeyEquivalent(with: event) == true
        {
          return
        }
        super.keyDown(with: event)
      }
    }
    struct Input: NSViewRepresentable {
      let textView: NSTextView
      func makeNSView(context: Context) -> NSTextView { textView }
      func updateNSView(_ nsView: NSTextView, context: Context) {}
    }
    let textView = ChatInput()
    var actions: [String] = []
    let ui = EditorAccessibilityFixture(
      VStack {
        Input(textView: textView).frame(height: 30)
        Button("Send") { actions.append("chat") }
          .keyboardShortcut(.return, modifiers: [.command])
        EditorAIReviewBar(
          hunk: .init(
            id: "one", originalRange: NSRange(location: 0, length: 3),
            originalText: "old", replacementText: "new", reason: "Clarity"),
          position: (current: 1, total: 3), decision: .pending,
          decisionSummary: .init(pending: 2, accepted: 1, rejected: 0),
          onPrevious: { actions.append("previous") }, onNext: { actions.append("next") },
          onAccept: { actions.append("accept") }, onReject: { actions.append("reject") },
          onAcceptAll: { actions.append("all") }, onRejectAll: { actions.append("none") },
          onApply: { actions.append("apply") }, onExit: { actions.append("exit") }
        )
      }, width: 440, height: 560)
    defer { ui.tearDown() }
    let window = ui.window
    func send(
      _ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = [],
      repeated: Bool = false
    ) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: characters, isARepeat: repeated, keyCode: code))
      NSApp.sendEvent(event)
    }

    try await ui.wait { ui.element(identifier: "editor-ai-review-keyboard") != nil }
    XCTAssertNotNil(ui.element(identifier: "editor-ai-review-key-hints"))
    XCTAssertTrue(window.makeFirstResponder(textView))
    try send("j", code: 38)
    try send("n", code: 45)
    XCTAssertEqual(textView.string, "jn")
    XCTAssertTrue(actions.isEmpty)
    try send("\r", code: 36, flags: .command)
    try await ui.wait { actions == ["chat"] }
    actions.removeAll()

    try ui.press(identifier: "editor-ai-review-keyboard")
    try await ui.wait {
      (window.firstResponder as? NSButton)?.accessibilityIdentifier() == "editor-ai-review-keyboard"
    }
    try send("j", code: 38)
    try send("k", code: 40)
    try send("y", code: 16)
    try send("y", code: 16, repeated: true)
    try send("n", code: 45)
    try send("\r", code: 36, flags: .command)
    try send("\u{1B}", code: 53)
    XCTAssertEqual(actions, ["next", "previous", "accept", "reject", "apply", "exit"])

    XCTAssertTrue(window.makeFirstResponder(textView))
    try send("y", code: 16)
    XCTAssertEqual(textView.string, "jny")
    try send("\r", code: 36, flags: .command)
    try await ui.wait { actions.last == "chat" }
    XCTAssertEqual(actions.last, "chat")
    XCTAssertEqual(actions.count, 7)
  }
}
