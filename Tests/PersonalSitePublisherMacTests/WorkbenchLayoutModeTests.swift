import AppKit
import Combine
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WorkbenchLayoutModeTests: XCTestCase {
  func testRestoredWindowsExpandOnceAndLaterResizingSurvivesBridgeRecreation() throws {
    _ = NSApplication.shared
    let firstWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
      styleMask: [.titled], backing: .buffered, defer: true
    )
    let firstContent = try XCTUnwrap(firstWindow.contentView)
    let firstBridge = MainWindowSizingView()
    firstContent.addSubview(firstBridge)
    let screen = try XCTUnwrap(firstWindow.screen ?? NSScreen.main)
    let expectedWidth =
      screen.visibleFrame.width >= WorkbenchLayoutMode.minimumInspectorWorkspaceWidth
      ? min(WorkbenchLayoutMode.defaultWindowWidth, screen.visibleFrame.width)
      : 1080
    XCTAssertEqual(firstWindow.contentLayoutRect.width, expectedWidth, accuracy: 1)

    firstWindow.setContentSize(NSSize(width: 1080, height: 720))
    firstBridge.removeFromSuperview()
    firstContent.addSubview(MainWindowSizingView())
    XCTAssertEqual(firstWindow.contentLayoutRect.width, 1080, accuracy: 1)

    let secondWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
      styleMask: [.titled], backing: .buffered, defer: true
    )
    let secondContent = try XCTUnwrap(secondWindow.contentView)
    secondContent.addSubview(MainWindowSizingView())
    XCTAssertEqual(secondWindow.contentLayoutRect.width, expectedWidth, accuracy: 1)
  }

  func testRestoredTallWindowKeepsHeightAndTopLeftAnchorInsteadOfRecentering() throws {
    _ = NSApplication.shared
    let screen = try XCTUnwrap(NSScreen.main)
    let visible = screen.visibleFrame
    guard visible.width >= WorkbenchLayoutMode.minimumInspectorWorkspaceWidth,
      visible.height >= WorkbenchLayoutMode.defaultWindowHeight + 120
    else { throw XCTSkip("Requires a screen tall and wide enough for the expanded layout.") }
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1080, height: visible.height - 80),
      styleMask: [.titled], backing: .buffered, defer: true
    )
    window.setFrameTopLeftPoint(NSPoint(x: visible.minX + 8, y: visible.maxY - 8))
    let restoredFrame = window.frame
    try XCTUnwrap(window.contentView).addSubview(MainWindowSizingView())

    XCTAssertEqual(
      window.contentLayoutRect.width,
      min(WorkbenchLayoutMode.defaultWindowWidth, visible.width), accuracy: 1)
    XCTAssertEqual(window.frame.height, restoredFrame.height, accuracy: 1)
    XCTAssertEqual(window.frame.maxY, restoredFrame.maxY, accuracy: 1)
    XCTAssertGreaterThanOrEqual(window.frame.minX, visible.minX)
    XCTAssertLessThanOrEqual(window.frame.maxX, visible.maxX + 1)
  }

  func testDefaultWindowSizeStartsInExpandedInspectorLayout() {
    XCTAssertEqual(WorkbenchLayoutMode.defaultWindowWidth, 1473)
    XCTAssertEqual(WorkbenchLayoutMode.defaultWindowHeight, 768)
    XCTAssertEqual(WorkbenchLayoutMode.defaultSidebarWidth, 300)
    XCTAssertGreaterThanOrEqual(
      WorkbenchLayoutMode.defaultWindowWidth,
      WorkbenchLayoutMode.minimumInspectorWorkspaceWidth
    )
    XCTAssertFalse(WorkbenchLayoutMode.isCompact(width: WorkbenchLayoutMode.defaultWindowWidth))
  }

  func testRuntimeLayoutUsesCompactShellAtMinimum900Width() {
    XCTAssertEqual(WorkbenchLayoutMode.minimumWindowWidth, 900)
    XCTAssertTrue(WorkbenchLayoutMode.isCompact(width: 900))
  }

  func testRuntimeLayoutUsesExpandedShellWhenRailAndThreeColumnsFit() {
    XCTAssertFalse(WorkbenchLayoutMode.isCompact(width: 1244))
    XCTAssertTrue(WorkbenchLayoutMode.isCompact(width: 1243))
  }

  func testInspectorIsTemporarilyHiddenUntilWorkspaceCanFitThreeColumns() {
    XCTAssertFalse(WorkbenchLayoutMode.allowsInspector(width: 980))
    XCTAssertFalse(WorkbenchLayoutMode.allowsInspector(width: 1243))
    XCTAssertTrue(WorkbenchLayoutMode.allowsInspector(width: 1244))
    XCTAssertEqual(
      WorkbenchLayoutMode.minimumInspectorWorkspaceWidth,
      62 + 2 + 300 + 560 + 320,
      "The standard band must fit the rail, default sidebar, editor, and Inspector at its ideal width."
    )
  }

  func testCompactWritingCanRevealInspectorByYieldingSidebar() {
    XCTAssertFalse(
      WorkbenchLayoutMode.canManuallyRevealInspector(width: 899)
    )
    XCTAssertTrue(
      WorkbenchLayoutMode.canManuallyRevealInspector(width: 900)
    )
    XCTAssertFalse(
      WorkbenchLayoutMode.canManuallyRevealInspector(width: 1244)
    )
  }

  func testCompactInspectorResizeBudgetPreservesTheEditorAtMinimumWindowWidth() {
    let remainingEditorWidth =
      WorkbenchLayoutMode.minimumWindowWidth
      - WorkbenchLayoutMode.primaryNavigationRailWidth
      - WorkbenchLayoutMode.workspaceSplitDividerBudget
      - WorkbenchLayoutMode.compactInspectorMaximumWidth
    XCTAssertEqual(remainingEditorWidth, 460)
    XCTAssertGreaterThanOrEqual(
      WorkbenchLayoutMode.compactInspectorMaximumWidth,
      WorkbenchLayoutMode.inspectorIdealWidth
    )
    XCTAssertTrue(WorkbenchLayoutMode.canManuallyRevealInspector(width: 959))
    XCTAssertTrue(WorkbenchLayoutMode.canManuallyRevealInspector(width: 960))
    XCTAssertTrue(WorkbenchLayoutMode.canManuallyRevealInspector(width: 1243))
  }

  func testInspectorLayoutTemporarilyCompressesWideSidebar() {
    XCTAssertEqual(
      WorkbenchLayoutMode.sidebarWidth(
        storedWidth: 380,
        workspaceWidth: 1244,
        centerMinimumWidth: 560,
        inspectorPresented: true
      ),
      300
    )
    XCTAssertEqual(
      WorkbenchLayoutMode.sidebarWidth(
        storedWidth: 380,
        workspaceWidth: 1440,
        centerMinimumWidth: 560,
        inspectorPresented: true
      ),
      380
    )
  }

  func testSidebarDragPreviewsLocallyAndCommitsOnlyTheFinalVisibleWidth() {
    let resize = WorkbenchPaneResize(preferred: 380, trailing: false) { requested in
      WorkbenchLayoutMode.sidebarWidth(
        storedWidth: requested, workspaceWidth: 1244, centerMinimumWidth: 560,
        inspectorPresented: true
      )
    }
    XCTAssertEqual(resize.initial, 300)
    var writes: [CGFloat] = []
    for delta in 1...100 {
      XCTAssertEqual(resize.width(translation: -CGFloat(delta)), max(240, 300 - CGFloat(delta)))
    }
    for blocked in [CGFloat.zero, 40, .infinity, .nan] {
      resize.commit(translation: blocked) { writes.append($0) }
    }
    XCTAssertTrue(writes.isEmpty)
    resize.commit(translation: -20) { writes.append($0) }
    XCTAssertEqual(writes, [280])
    XCTAssertEqual(resize.width(translation: 0), 300)
  }

  func testPreviewAndComparisonRespectTheDividerAndResizeFromTheVisibleEdge() {
    let previewSpace: CGFloat = 620 - WorkbenchSpacing.control
    let preview = WorkbenchPaneResize.split(
      contentWidth: previewSpace, fraction: 0.68, trailing: true,
      paneWidth: MarkdownSplitPreviewPresentationPolicy.previewWidth
    )
    XCTAssertEqual(preview.initial, previewSpace - 260)
    XCTAssertEqual(preview.width(translation: 16), preview.initial - 16)
    XCTAssertEqual(preview.width(translation: 500), 260)
    XCTAssertEqual(preview.width(translation: -500), preview.initial)

    let comparisonSpace: CGFloat = 680 - WorkbenchSpacing.control
    let comparison = WorkbenchPaneResize.split(
      contentWidth: comparisonSpace, fraction: 0.30, trailing: false,
      paneWidth: WritingDualEditorLayoutPolicy.primaryWidth
    )
    XCTAssertEqual(comparison.initial, 300)
    XCTAssertEqual(comparison.width(translation: 12), 312)
    XCTAssertEqual(comparison.width(translation: 500), comparisonSpace - 300)
    XCTAssertEqual(comparison.width(translation: -500), 300)

    let tabs = WorkspaceWritingTabsState()
    var writes = 0
    let subscription = tabs.$splitFraction.dropFirst().sink { _ in writes += 1 }
    for delta in 1...50 { _ = comparison.width(translation: CGFloat(delta)) }
    XCTAssertEqual(writes, 0)
    comparison.commit(translation: 50) { width in
      tabs.splitFraction = Double(width / comparisonSpace)
    }
    XCTAssertEqual(writes, 1)
    XCTAssertEqual(tabs.splitFraction * comparisonSpace, 350, accuracy: 0.001)
    subscription.cancel()
  }

  func testSidebarNarrowsWithTheWindowWithoutInspector() {
    func width(_ workspaceWidth: CGFloat) -> CGFloat {
      WorkbenchLayoutMode.sidebarWidth(
        storedWidth: 300,
        workspaceWidth: workspaceWidth,
        centerMinimumWidth: 460,
        inspectorPresented: false
      )
    }
    XCTAssertEqual(width(900), 240)
    XCTAssertEqual(width(1_000), 243.36, accuracy: 0.001)
    XCTAssertEqual(width(1_473), 300)
  }

  func testDefaultExpandedWorkspaceKeepsRSSReaderSplitOpenAlongsideInspector() {
    let defaultCenterWidth =
      WorkbenchLayoutMode.defaultWindowWidth
      - WorkbenchLayoutMode.primaryNavigationRailWidth
      - WorkbenchLayoutMode.workspaceSplitDividerBudget
      - WorkbenchLayoutMode.defaultSidebarWidth
      - WorkbenchLayoutMode.inspectorIdealWidth
    XCTAssertFalse(
      WorkbenchLayoutMode.isCompactRSSReader(width: defaultCenterWidth),
      "Default 1473pt workspace with open sidebar and Inspector (\(defaultCenterWidth)pt center) must keep RSS list + reader side-by-side."
    )
    XCTAssertTrue(WorkbenchLayoutMode.isCompactRSSReader(width: 759))
  }

}
