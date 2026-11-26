import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class SettingsSearchFieldBehaviorTests: XCTestCase {
  func testNativeEditingNavigationAndFocusCleanup() async throws {
    var query = ""
    var focused = false
    var directions: [SettingsSearchSession.ResultDirection] = []
    var opens = 0
    let view = SettingsSearchField(
      text: Binding(get: { query }, set: { query = $0 }),
      isFocused: Binding(get: { focused }, set: { focused = $0 }),
      moveSelection: { direction in
        directions.append(direction)
        return true
      },
      openSelection: { opens += 1 }
    )
    let ui = EditorAccessibilityFixture(view, width: 400, height: 80)
    defer { ui.tearDown() }
    let fieldElement = try XCTUnwrap(ui.element(identifier: "settings-search-field"))
    let field = try XCTUnwrap(fieldElement.object as? NSTextField)
    XCTAssertEqual(field.accessibilityLabel(), "搜索所有设置")
    XCTAssertTrue(ui.window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.insertText("主题", replacementRange: editor.selectedRange())
    try await ui.wait { query == "主题" && focused }

    editor.doCommand(by: #selector(NSResponder.moveUp(_:)))
    editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    XCTAssertEqual(directions, [.previous, .next])
    XCTAssertEqual(opens, 1)
    editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    try await ui.wait { query == "主" }
    XCTAssertEqual(opens, 1)

    XCTAssertTrue(ui.window.makeFirstResponder(nil))
    try await ui.wait { !focused }
    ui.window.contentView = NSHostingView(rootView: EmptyView())
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertNil(field.currentEditor())
    XCTAssertFalse(ui.window.firstResponder === editor)
  }
}
