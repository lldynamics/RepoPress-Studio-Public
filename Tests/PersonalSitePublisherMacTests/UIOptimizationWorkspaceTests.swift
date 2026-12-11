import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class UIOptimizationWorkspaceTests: XCTestCase {
  func testPointerSelectionChangesReturnTargetWithoutScrolling() {
    var selection = WorkspaceCommandPaletteSelection()
    selection.synchronize(with: ["new", "save", "ai"])
    let initialRevision = selection.scrollRevision
    selection.select("save")
    XCTAssertEqual(selection.selectedID, "save")
    XCTAssertEqual(selection.scrollRevision, initialRevision)
    selection.move(by: 1, among: ["new", "save", "ai"])
    XCTAssertEqual(selection.selectedID, "ai")
    XCTAssertEqual(selection.scrollRevision, initialRevision + 1)
  }

  @MainActor
  func testSelectionModelDeduplicatesSelectionAndUpdatesScrollRevisionOnMove() {
    let model = WorkspaceCommandPaletteSelectionModel()
    model.synchronize(with: ["a", "b"])
    XCTAssertEqual(model.selectedID, "a")
    let rev = model.scrollRevision
    model.select("a")
    XCTAssertEqual(model.scrollRevision, rev)
    model.select("b")
    XCTAssertEqual(model.selectedID, "b")
    XCTAssertEqual(model.scrollRevision, rev)
    model.move(by: 1, among: ["a", "b"])
    XCTAssertEqual(model.selectedID, "a")
    XCTAssertEqual(model.scrollRevision, rev + 1)
  }

  @MainActor
  func testCommandPaletteRowAndScrollObserverRenderSelectedAndUnselectedRows() async throws {
    let model = WorkspaceCommandPaletteSelectionModel()
    model.synchronize(with: ["row-1", "row-2"])
    var invokedCount = 0
    let secondRow = WorkspaceCommandPaletteRowView(
      selectionState: model,
      id: "row-2",
      title: "Second",
      detail: "",
      systemImage: "gear",
      shortcut: nil,
      detailLineLimit: 1,
      identifierOverride: "custom-row-2",
      action: { invokedCount += 1 }
    )
    let content = ScrollViewReader { proxy in
      VStack {
        WorkspaceCommandPaletteRowView(
          selectionState: model,
          id: "row-1",
          title: "First",
          detail: "Detail line",
          systemImage: "doc.text",
          shortcut: "⌘1",
          detailLineLimit: 1,
          identifierOverride: nil,
          action: {}
        )
        secondRow
      }
      .background(WorkspaceCommandPaletteScrollObserver(selectionState: model, proxy: proxy))
    }
    let fixture = EditorAccessibilityFixture(content, width: 420, height: 180)
    defer { fixture.tearDown() }
    secondRow.handleHover(false)
    XCTAssertEqual(model.selectedID, "row-1")
    secondRow.handleHover(true)
    XCTAssertEqual(model.selectedID, "row-2")
    try fixture.press(identifier: "custom-row-2")
    XCTAssertEqual(invokedCount, 1)
    model.move(by: 1, among: ["row-1", "row-2"])
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(model.selectedID, "row-1")
  }

  func testFilteringCannotLeaveAnInvisibleActivationTarget() {
    var selection = WorkspaceCommandPaletteSelection()
    selection.select("old")
    selection.synchronize(with: ["new", "save"])
    XCTAssertEqual(selection.selectedID, "new")
    selection.move(by: -1, among: ["new", "save"])
    XCTAssertEqual(selection.selectedID, "save")
    selection.synchronize(with: [])
    XCTAssertNil(selection.selectedID)
  }

  func testAIRequestWaitsForBothSheetDismissalAndPresentingWindow() {
    var state = WorkspaceDeferredAIRequestState()
    let draftID = UUID()
    state.enqueue(draftID: draftID, quickPrompt: nil)
    XCTAssertNil(state.consume(isKeyWindow: true))
    state.sheetDidDismiss()
    XCTAssertNil(state.consume(isKeyWindow: false))
    XCTAssertEqual(state.consume(isKeyWindow: true)?.draftID, draftID)
    XCTAssertNil(state.consume(isKeyWindow: true))
  }

  func testCancellingDeferredAIRequestClearsItsActivationTarget() {
    var state = WorkspaceDeferredAIRequestState()
    state.enqueue(draftID: UUID(), quickPrompt: nil)
    state.cancel()
    state.sheetDidDismiss()
    XCTAssertNil(state.consume(isKeyWindow: true))
  }

  func testTemplateRequestSurvivesKeyRestorationBeforeDismissalAndDeliversOnce() {
    var state = WorkspaceDeferredAIRequestState()
    let draftID = UUID()
    state.enqueue(draftID: draftID, quickPrompt: .frontMatterPack)
    XCTAssertNil(state.consume(isKeyWindow: false))
    XCTAssertNil(state.consume(isKeyWindow: true))
    state.sheetDidDismiss()
    let request = state.consume(isKeyWindow: true)
    XCTAssertEqual(request?.draftID, draftID)
    XCTAssertEqual(request?.quickPrompt, .frontMatterPack)
    XCTAssertNil(state.consume(isKeyWindow: true))
  }
}
