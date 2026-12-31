import AppKit
import Combine
import CoreGraphics
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class MarkdownOutlineLayoutTests: XCTestCase {
  func testDockedWidthClampsPreferenceAndReservesReadableEditorSpace() {
    XCTAssertEqual(MarkdownOutlinePresentationPolicy.dockedWidth(availableWidth: 600), 220)
    XCTAssertEqual(MarkdownOutlinePresentationPolicy.dockedWidth(availableWidth: 1_000), 280)
    XCTAssertEqual(MarkdownOutlinePresentationPolicy.dockedWidth(availableWidth: 2_000), 280)
    for available: CGFloat in [780, 800, 900, 1_000, 2_000] {
      for preferred: CGFloat in [-500, 0, 220, 280, 400, 10_000] {
        let width = MarkdownOutlinePresentationPolicy.dockedWidth(
          availableWidth: available, preferredWidth: preferred)
        XCTAssertGreaterThanOrEqual(width, 220)
        XCTAssertLessThanOrEqual(width, 400)
        XCTAssertGreaterThanOrEqual(
          available - width - MarkdownOutlinePresentationPolicy.resizeHandleWidth, 480)
      }
    }
  }

  func testInvalidWidthsUseSafeFallbackAndNeverEnableDocking() {
    for width in [CGFloat.nan, .infinity, -.infinity] {
      XCTAssertEqual(MarkdownOutlinePresentationPolicy.dockedWidth(availableWidth: width), 220)
      XCTAssertFalse(
        MarkdownOutlinePresentationPolicy.usesDockedLayout(
          isPresented: true, availableWidth: width))
      XCTAssertEqual(
        MarkdownOutlinePresentationPolicy.dockedWidth(
          availableWidth: 1_000, preferredWidth: width), 280)
    }
  }

  func testDockingRequiresPresentationAndMinimumEditorWidth() {
    XCTAssertFalse(
      MarkdownOutlinePresentationPolicy.usesDockedLayout(isPresented: false, availableWidth: 1_000))
    XCTAssertFalse(
      MarkdownOutlinePresentationPolicy.usesDockedLayout(isPresented: true, availableWidth: 779))
    XCTAssertTrue(
      MarkdownOutlinePresentationPolicy.usesDockedLayout(isPresented: true, availableWidth: 780))
  }

  func testDragDirectionBoundsAndSavedWidthRecovery() {
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.resizedWidth(
        startingWidth: 280, translation: 60, side: .left, availableWidth: 1_000), 340)
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.resizedWidth(
        startingWidth: 280, translation: 60, side: .right, availableWidth: 1_000), 220)
    for side in [MarkdownOutlineDockSide.left, .right] {
      let widths = [-10_000.0, 10_000.0].map {
        MarkdownOutlinePresentationPolicy.resizedWidth(
          startingWidth: 280, translation: CGFloat($0), side: side, availableWidth: 1_000)
      }
      XCTAssertEqual(Set(widths), [220, 400])
    }
    let savedPreference: CGFloat = 400
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.dockedWidth(
        availableWidth: 780, preferredWidth: savedPreference), 292)
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.dockedWidth(
        availableWidth: 1_000, preferredWidth: savedPreference), 400)
  }
}

@MainActor
final class MarkdownOutlineDockHostedLayoutTests: XCTestCase {
  func testNativeDragMovesTheDockButDoesNotPublishUntilMouseUp() async throws {
    let state = OutlineLayoutProbeState()
    state.preferredWidth = 280
    let fixture = EditorAccessibilityFixture(OutlineLayoutHarness(state: state), width: 1_000)
    defer { fixture.tearDown() }
    try await fixture.wait { state.outline?.bounds.width == 280 }
    let outline = try XCTUnwrap(state.outline)
    let window = fixture.window
    let frame = outline.convert(outline.bounds, to: nil)
    let start = frame.minX - MarkdownOutlinePresentationPolicy.resizeHandleWidth / 2
    func send(_ type: NSEvent.EventType, _ delta: CGFloat) throws {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: NSPoint(x: start + delta, y: frame.midY), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      NSApp.sendEvent(event)
    }
    var writes: [Double] = []
    let observer = state.$preferredWidth.dropFirst().sink { writes.append($0) }
    defer { observer.cancel() }
    try send(.leftMouseDown, 0)
    try send(.leftMouseDragged, -10)
    try await fixture.wait { abs(outline.bounds.width - 290) < 1 }
    try send(.leftMouseDragged, -40)
    try await fixture.wait { abs(outline.bounds.width - 320) < 1 }
    XCTAssertTrue(writes.isEmpty)
    try send(.leftMouseUp, -40)
    try await fixture.wait { !writes.isEmpty }
    XCTAssertEqual(writes, [320])
    XCTAssertEqual(state.editorMakeCount, 1)
  }

  func testActualPanesNeverOverlapAndEditorSurvivesResizeSideSwitchAndClose() throws {
    let state = OutlineLayoutProbeState()
    let host = NSHostingView(rootView: OutlineLayoutHarness(state: state))
    defer { host.rootView = OutlineLayoutHarness(state: OutlineLayoutProbeState()) }
    layout(host, width: 1_000)
    let editor = try XCTUnwrap(state.editor)
    XCTAssertEqual(editor.string, OutlineNativeEditorProbe.originalText)
    editor.setSelectedRange(NSRange(location: 10, length: 3))
    editor.privateUndoManager.beginUndoGrouping()
    editor.insertText("revised", replacementRange: editor.selectedRange())
    editor.privateUndoManager.endUndoGrouping()
    let text = editor.string
    let selection = editor.selectedRange()
    XCTAssertTrue(editor.privateUndoManager.canUndo)

    for side in [MarkdownOutlineDockSide.right, .left] {
      state.side = side
      for width: CGFloat in [1_000, 780, 1_400, 580, 1_000] {
        layout(host, width: width)
        XCTAssertTrue(state.editor === editor)
        XCTAssertEqual(editor.string, text)
        XCTAssertEqual(editor.selectedRange(), selection)
        XCTAssertTrue(editor.privateUndoManager.canUndo)
        let editorFrame = editor.convert(editor.bounds, to: host)
        if width >= 780 {
          let outline = try XCTUnwrap(state.outline)
          let outlineFrame = outline.convert(outline.bounds, to: host)
          XCTAssertFalse(editorFrame.intersects(outlineFrame))
          XCTAssertGreaterThanOrEqual(editorFrame.width, 480)
          XCTAssertEqual(outlineFrame.width, width == 780 ? 292 : 400, accuracy: 1)
          if side == .left {
            XCTAssertLessThanOrEqual(outlineFrame.maxX, editorFrame.minX)
          } else {
            XCTAssertLessThanOrEqual(editorFrame.maxX, outlineFrame.minX)
          }
        } else {
          XCTAssertEqual(editorFrame.width, width, accuracy: 1)
          XCTAssertFalse(state.isCompactExpanded)
        }
        XCTAssertEqual(state.preferredWidth, 400)
      }
    }
    state.isPresented = false
    layout(host, width: 1_000)
    XCTAssertEqual(editor.convert(editor.bounds, to: host).width, 1_000, accuracy: 1)
    layout(host, width: 580)
    layout(host, width: 1_000)
    XCTAssertFalse(state.isPresented)
    XCTAssertEqual(state.editorMakeCount, 1)
    editor.privateUndoManager.undo()
    XCTAssertEqual(editor.string, OutlineNativeEditorProbe.originalText)
  }

  func testCompactExpansionUsesSeparateVerticalSpaceAndWideDockRecovers() throws {
    let state = OutlineLayoutProbeState()
    let host = NSHostingView(rootView: OutlineLayoutHarness(state: state))
    layout(host, width: 580)
    XCTAssertFalse(state.isCompactExpanded)
    let collapsed = try XCTUnwrap(state.editor).convert(state.editor!.bounds, to: host)
    state.isCompactExpanded = true
    layout(host, width: 580)
    let editor = try XCTUnwrap(state.editor)
    let outline = try XCTUnwrap(state.outline)
    let editorFrame = editor.convert(editor.bounds, to: host)
    let outlineFrame = outline.convert(outline.bounds, to: host)
    XCTAssertFalse(editorFrame.intersects(outlineFrame))
    XCTAssertEqual(editorFrame.width, 580, accuracy: 1)
    XCTAssertLessThan(editorFrame.height, collapsed.height)
    XCTAssertGreaterThan(editorFrame.height, 300)
    layout(host, width: 1_000)
    XCTAssertFalse(state.isCompactExpanded)
    XCTAssertEqual(editor.convert(editor.bounds, to: host).width, 592, accuracy: 1)
    XCTAssertEqual(state.editorMakeCount, 1)
  }

  private func layout(_ host: NSHostingView<OutlineLayoutHarness>, width: CGFloat) {
    host.frame = NSRect(x: 0, y: 0, width: width, height: 700)
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.03))
    host.layoutSubtreeIfNeeded()
  }
}

@MainActor
private final class OutlineLayoutProbeState: ObservableObject {
  @Published var isPresented = true
  @Published var side = MarkdownOutlineDockSide.right
  @Published var preferredWidth = 400.0
  @Published var isCompactExpanded = false
  var editor: OutlineNativeEditorProbe?
  var outline: NSView?
  var editorMakeCount = 0
}

private struct OutlineLayoutHarness: View {
  @ObservedObject var state: OutlineLayoutProbeState

  var body: some View {
    MarkdownOutlineDockLayout(
      isPresented: state.isPresented, side: state.side,
      preferredWidth: $state.preferredWidth, isCompactExpanded: $state.isCompactExpanded,
      onClose: closeOutline
    ) {
      OutlineNativePaneProbe(state: state, isEditor: true)
    } outline: { _ in
      OutlineNativePaneProbe(state: state, isEditor: false)
    }
  }

  private func closeOutline() {
    state.isPresented = false
  }
}

private struct OutlineNativePaneProbe: NSViewRepresentable {
  let state: OutlineLayoutProbeState
  let isEditor: Bool

  func makeNSView(context: Context) -> NSView {
    if isEditor {
      let editor = OutlineNativeEditorProbe(frame: .zero, textContainer: nil)
      state.editor = editor
      state.editorMakeCount += 1
      return editor
    }
    let view = NSView()
    state.outline = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}
}

@MainActor
private final class OutlineNativeEditorProbe: NSTextView {
  static let originalText = "Synthetic outline layout verification text."
  let privateUndoManager = UndoManager()
  private let syntheticTextStorage: NSTextStorage
  override var undoManager: UndoManager? { privateUndoManager }

  override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
    let storage = NSTextStorage(string: Self.originalText)
    let layoutManager = NSLayoutManager()
    let textContainer = container ?? NSTextContainer(size: NSSize(width: 1_000, height: 1_000))
    storage.addLayoutManager(layoutManager)
    layoutManager.addTextContainer(textContainer)
    syntheticTextStorage = storage
    super.init(frame: frameRect, textContainer: textContainer)
    privateUndoManager.groupsByEvent = false
    allowsUndo = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
