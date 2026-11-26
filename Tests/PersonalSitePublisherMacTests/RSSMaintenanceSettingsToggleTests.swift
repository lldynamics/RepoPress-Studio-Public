import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class RSSMaintenanceSettingsToggleTests: XCTestCase {
  func testAccessibleToggleChangesBindingInBothDirections() async throws {
    var enabled = false
    let ui = EditorAccessibilityFixture(
      RSSMaintenanceSettingsToggle(
        title: "自动清理", detail: "定期清理已读内容",
        isOn: Binding(get: { enabled }, set: { enabled = $0 }),
        accessibilityIdentifier: "test-rss-cleanup-toggle"), width: 400, height: 100)
    defer { ui.tearDown() }

    let toggle = try XCTUnwrap(ui.element(identifier: "test-rss-cleanup-toggle"))
    XCTAssertEqual(toggle.accessibilityLabel(), "自动清理")
    XCTAssertEqual(toggle.object.accessibilityHelp?(), "定期清理已读内容")
    XCTAssertFalse(enabled)
    try ui.press(identifier: "test-rss-cleanup-toggle")
    try await ui.wait { enabled }
    try ui.press(identifier: "test-rss-cleanup-toggle")
    try await ui.wait { !enabled }
  }
}
