import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorStatusAccessibilityLayoutTests: XCTestCase {
  func testCompletionMenuOccupiesVisibleSpaceInProseBeforePointerHover() {
    // No cursor/fence/completion and no hover event: the menu must still be
    // mounted beside the position button so its triggers are discoverable.
    let withMenu = NSHostingView(rootView: workflow(showsCompletionMenu: true).fixedSize())
    let withoutMenu = NSHostingView(rootView: workflow(showsCompletionMenu: false).fixedSize())
    XCTAssertGreaterThan(withMenu.fittingSize.width, withoutMenu.fittingSize.width + 20)
    XCTAssertGreaterThan(withMenu.fittingSize.height, 0)
  }

  func testNarrowStatusLayoutAddsARowInsteadOfOverflowingTheEditor() {
    let narrow = NSHostingView(rootView: statusLayout.frame(width: 436))
    let wide = NSHostingView(rootView: statusLayout.frame(width: 1100))

    XCTAssertEqual(narrow.fittingSize.width, 436, accuracy: 1)
    XCTAssertEqual(wide.fittingSize.width, 1100, accuracy: 1)
    XCTAssertGreaterThan(narrow.fittingSize.height, wide.fittingSize.height + 20)
    XCTAssertLessThan(narrow.fittingSize.height, 100)
  }

  func testLargeLocalizedStatisticsWrapWithoutChangingTheColumnWidth() {
    let layout = MarkdownEditorAdaptiveStatusLayout(
      saveStatus: Text("Saved locally").frame(width: 150, height: 28),
      compactSaveStatus: Image(systemName: "checkmark.circle").frame(width: 30, height: 30),
      workflow: workflow(showsCompletionMenu: true),
      statistics: Text("1,000,000 / 1,000,000 words and characters · 100%")
        .font(.system(size: 24))
    )
    let host = NSHostingView(rootView: layout.frame(width: 436))

    XCTAssertEqual(host.fittingSize.width, 436, accuracy: 1)
    XCTAssertGreaterThan(host.fittingSize.height, 50)
    XCTAssertLessThan(host.fittingSize.height, 180)
  }

  private var statusLayout: some View {
    MarkdownEditorAdaptiveStatusLayout(
      saveStatus: Text("Saved locally").frame(width: 160, height: 30),
      compactSaveStatus: Image(systemName: "checkmark.circle").frame(width: 30, height: 30),
      workflow: Text("Line 100, Column 100").frame(width: 300, height: 30),
      statistics: Text("1,000 / 2,000 words").frame(width: 240, height: 30)
    )
  }

  private func workflow(showsCompletionMenu: Bool) -> MarkdownCursorWorkflowControls {
    MarkdownCursorWorkflowControls(
      position: nil,
      lineCount: 100,
      fenceMatch: nil,
      completion: nil,
      showsCompletionMenu: showsCompletionMenu,
      showsTitle: false,
      onJumpToLine: { _ in },
      onJumpToCounterpartFence: {},
      onApplyCompletion: { _ in },
      onInsertCompletionTrigger: { _ in }
    )
  }
}
