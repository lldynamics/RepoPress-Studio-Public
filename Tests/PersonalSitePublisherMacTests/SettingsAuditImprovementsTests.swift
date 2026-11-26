import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class SettingsAuditImprovementsTests: XCTestCase {
  func testWarmPaperSearchFindsTheSpecificControl() throws {
    let result = try XCTUnwrap(
      SettingsSearchIndex.search(query: "暖纸").first {
        $0.control == .editorWarmPaperBackground
      })
    XCTAssertEqual(result.subsection, .editorAssistance)
    XCTAssertEqual(result.sectionTitle, "柔和纸张背景")
  }

  func testScaledMenuPickerRespectsDisabledState() {
    var selection = "30"
    let picker = WorkbenchScaledMenuPicker(
      title: "RSS 自动刷新间隔",
      selection: Binding(get: { selection }, set: { selection = $0 }),
      options: [.init(value: "30", title: "30 分钟")],
      accessibilityIdentifier: "rss-background-refresh-interval"
    )
    let control = NSPopUpButton(frame: .zero, pullsDown: false)
    picker.configure(control, scale: 1.5, isEnabled: false)
    XCTAssertFalse(control.isEnabled)
    XCTAssertEqual(control.font?.pointSize, 20)
    XCTAssertEqual(control.accessibilityLabel(), "RSS 自动刷新间隔")

    picker.configure(control, scale: 1.5, isEnabled: true)
    XCTAssertTrue(control.isEnabled)
    XCTAssertEqual(control.selectedItem?.representedObject as? String, "30")
  }

  func testScaledMenuPickerReflectsASelectionDeferredForConfirmation() {
    let picker = WorkbenchScaledMenuPicker(
      title: "站点类型",
      selection: Binding(get: { "zola" }, set: { _ in }),
      options: [
        .init(value: "zola", title: "Zola"),
        .init(value: "hugo", title: "Hugo"),
      ],
      accessibilityIdentifier: "settings-site-kind-picker"
    )
    let control = NSPopUpButton(frame: .zero, pullsDown: false)
    picker.configure(control, scale: 1.5)
    control.selectItem(at: 1)
    picker.makeCoordinator().selectOption(control)
    XCTAssertEqual(control.selectedItem?.representedObject as? String, "zola")
  }
}
