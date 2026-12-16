import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorColumnLayoutTests: XCTestCase {
  func testDefaultColumnFlowsContinuouslyWithAvailablePaneWidth() {
    for paneWidth in stride(from: CGFloat(580), through: 1080, by: 1) {
      let geometry = MarkdownEditorColumnGeometry.fitting(
        paneWidth: paneWidth, preferredBodyWidth: 1080)
      XCTAssertEqual(geometry.paneWidth, paneWidth)
      XCTAssertEqual(geometry.leading, 21)
      XCTAssertEqual(geometry.width, paneWidth - 42)
    }
  }

  func testDefaultColumnCapsAt1080AndCentersAboveTheCap() {
    for paneWidth: CGFloat in [1200, 1300, 1500] {
      let geometry = MarkdownEditorColumnGeometry.fitting(
        paneWidth: paneWidth, preferredBodyWidth: 1080)
      XCTAssertEqual(geometry.width, 1070)
      XCTAssertEqual(geometry.leading, floor((paneWidth - 1080) / 2) + 5)
    }
    let below = MarkdownEditorColumnGeometry.fitting(paneWidth: 1111, preferredBodyWidth: 1080)
    let atCap = MarkdownEditorColumnGeometry.fitting(paneWidth: 1112, preferredBodyWidth: 1080)
    XCTAssertEqual(atCap.width - below.width, 1)
  }

  func testExplicit720900And1200CapsRemainIndependentOfTheNewDefault() {
    for cap: CGFloat in [720, 900, 1200] {
      let wide = MarkdownEditorColumnGeometry.fitting(paneWidth: 1500, preferredBodyWidth: cap)
      XCTAssertEqual(wide.width, cap - 10)
      XCTAssertEqual(wide.leading, floor((1500 - cap) / 2) + 5)
      let narrow = MarkdownEditorColumnGeometry.fitting(paneWidth: 580, preferredBodyWidth: cap)
      XCTAssertEqual(narrow.width, 538)
      XCTAssertEqual(narrow.leading, 21)
    }
  }

  func testIsolatedAppStorageUses1080OnlyWhenTheExistingKeyIsAbsent() throws {
    let suite = "MarkdownEditorColumnLayoutTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = MarkdownEditorComfortPreferences.bodyWidthKey
    XCTAssertEqual(key, "markdownEditorBodyWidth")
    let initial = AppStorage(
      wrappedValue: MarkdownEditorComfortConfiguration.defaultBodyWidth,
      key, store: defaults)
    XCTAssertEqual(initial.wrappedValue, 1080)
    XCTAssertNil(defaults.object(forKey: key))
    for cap in [720.0, 900.0, 1200.0] {
      defaults.set(cap, forKey: key)
      let restored = AppStorage(
        wrappedValue: MarkdownEditorComfortConfiguration.defaultBodyWidth,
        key, store: defaults)
      XCTAssertEqual(restored.wrappedValue, cap)
      XCTAssertEqual(defaults.double(forKey: key), cap)
    }
  }

  func testColumnLayoutPlacesItsActualSubviewOnTheNativeVisibleTextColumn() throws {
    for paneWidth: CGFloat in [700, 1500] {
      var probe: NSView?
      let root = MarkdownEditorColumnLayout(preferredBodyWidth: 1080) {
        ColumnPlacementProbe { probe = $0 }.frame(height: 44)
      }.frame(width: paneWidth, height: 44)
      let host = NSHostingView(rootView: root)
      host.frame = NSRect(x: 0, y: 0, width: paneWidth, height: 44)
      host.layoutSubtreeIfNeeded()
      let nativeProbe = try XCTUnwrap(probe)
      let frame = nativeProbe.convert(nativeProbe.bounds, to: host)
      let expected = MarkdownEditorColumnGeometry.fitting(
        paneWidth: paneWidth, preferredBodyWidth: 1080)
      XCTAssertEqual(frame.minX, expected.leading, accuracy: 1)
      XCTAssertEqual(frame.width, expected.width, accuracy: 1)
      XCTAssertNil(host.window)
    }
  }

  func testNativeResizePreservesTextSelectionAndPrivateUndoRedoHistory() throws {
    let fixture = try makeNativeFixture(width: 1000)
    let original = fixture.textView.string
    let replacementRange = (original as NSString).range(of: "Synthetic paragraph 2")
    fixture.undo.beginUndoGrouping()
    fixture.textView.insertText("Edited paragraph two", replacementRange: replacementRange)
    fixture.undo.endUndoGrouping()
    let edited = fixture.textView.string
    let selection = fixture.textView.selectedRange()
    XCTAssertNotEqual(edited, original)
    XCTAssertTrue(fixture.undo.canUndo)
    for width: CGFloat in [580, 1500, 900, 1300] {
      fixture.scrollView.setFrameSize(NSSize(width: width, height: 400))
      fixture.scrollView.layout()
      fixture.scrollView.completeDeferredFrameReflow()
      fixture.scrollView.layout()
      XCTAssertEqual(fixture.textView.string, edited)
      XCTAssertEqual(fixture.textView.selectedRange(), selection)
      XCTAssertTrue(fixture.undo.canUndo)
      XCTAssertNil(fixture.scrollView.window)
    }
    fixture.undo.undo()
    XCTAssertEqual(fixture.textView.string, original)
    fixture.undo.redo()
    XCTAssertEqual(fixture.textView.string, edited)
  }

  func testNativeResizeDefersReflowWhileMarkedTextIsActiveThenCommits() throws {
    let fixture = try makeNativeFixture(width: 1000)
    let originalWidth = try XCTUnwrap(fixture.textView.textContainer?.containerSize.width)
    fixture.undo.beginUndoGrouping()
    defer { fixture.undo.endUndoGrouping() }
    fixture.textView.setMarkedText(
      "ni", selectedRange: NSRange(location: 2, length: 0),
      replacementRange: NSRange(location: 0, length: 0))
    XCTAssertTrue(fixture.textView.hasMarkedText())
    let marked = fixture.textView.markedRange()
    let markedBody = fixture.textView.string
    let selected = fixture.textView.selectedRange()
    fixture.scrollView.setFrameSize(NSSize(width: 580, height: 400))
    fixture.scrollView.layout()
    fixture.scrollView.completeDeferredFrameReflow()
    fixture.scrollView.layout()
    XCTAssertEqual(fixture.textView.textContainer?.containerSize.width, originalWidth)
    XCTAssertEqual(fixture.textView.markedRange(), marked)
    XCTAssertEqual(fixture.textView.selectedRange(), selected)
    XCTAssertEqual(fixture.textView.string, markedBody)
    fixture.textView.insertText("你", replacementRange: marked)
    XCTAssertFalse(fixture.textView.hasMarkedText())
    fixture.scrollView.invalidateDocumentHeight(immediately: true)
    fixture.scrollView.layout()
    fixture.scrollView.completeDeferredFrameReflow()
    fixture.scrollView.layout()
    XCTAssertEqual(fixture.textView.textContainer?.containerSize.width, 548)
    XCTAssertTrue(fixture.textView.string.hasPrefix("你"))
    XCTAssertNil(fixture.scrollView.window)
  }

  func testInspectorWidthChangeRepaintsCardsEvenWithTheSameTextInset() async throws {
    let fixture = try makeNativeFixture(width: 990)
    let scroll = fixture.scrollView
    let text = fixture.textView
    let inset = text.textContainerInset
    let repainted = expectation(description: "Card geometry follows the committed column width")
    repainted.assertForOverFulfill = true
    var widths: [CGFloat] = []
    scroll.onTextColumnReflow = {
      widths.append(text.textContainer?.containerSize.width ?? 0)
      repainted.fulfill()
    }
    defer { scroll.onTextColumnReflow = nil }
    scroll.setFrameSize(NSSize(width: 670, height: 400))
    scroll.layout()
    scroll.completeDeferredFrameReflow()
    scroll.layout()
    XCTAssertEqual(text.textContainerInset, inset)
    await fulfillment(of: [repainted], timeout: 2)
    XCTAssertEqual(widths, [638])
  }

  func testNativeColumnGeometryPublishesCoalescedFinalWidthWithoutAWindow() async throws {
    let fixture = try makeNativeFixture(width: 1000)
    var delivered: [MarkdownEditorColumnGeometry] = []
    let published = expectation(description: "Coalesced native column geometry")
    published.assertForOverFulfill = true
    fixture.scrollView.onColumnGeometryChange = { geometry in
      delivered.append(geometry)
      published.fulfill()
    }
    for width: CGFloat in [940, 820, 700, 580] {
      fixture.scrollView.setFrameSize(NSSize(width: width, height: 400))
      fixture.scrollView.layout()
    }
    fixture.scrollView.completeDeferredFrameReflow()
    fixture.scrollView.layout()
    await fulfillment(of: [published], timeout: 2)
    XCTAssertEqual(delivered.count, 1)
    let geometry = try XCTUnwrap(delivered.last)
    XCTAssertEqual(geometry.paneWidth, 580, accuracy: 1)
    XCTAssertEqual(geometry.width, 538, accuracy: 1)
    XCTAssertEqual(geometry.leading, 21, accuracy: 1)
    XCTAssertNil(fixture.scrollView.window)
  }

  func testAlreadyScheduledReflowCannotInterruptANewMarkedTextSession() throws {
    let fixture = try makeNativeFixture(width: 1000)
    fixture.undo.beginUndoGrouping()
    defer { fixture.undo.endUndoGrouping() }
    let widthBefore = try XCTUnwrap(fixture.textView.textContainer?.containerSize.width)
    fixture.scrollView.setFrameSize(NSSize(width: 580, height: 400))
    fixture.scrollView.layout()
    fixture.textView.setMarkedText(
      "zhong", selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: 0, length: 0))
    let marked = fixture.textView.markedRange()
    let selection = fixture.textView.selectedRange()
    let body = fixture.textView.string
    fixture.scrollView.completeDeferredFrameReflow()
    fixture.scrollView.layout()
    XCTAssertEqual(fixture.textView.textContainer?.containerSize.width, widthBefore)
    XCTAssertEqual(fixture.textView.markedRange(), marked)
    XCTAssertEqual(fixture.textView.selectedRange(), selection)
    XCTAssertEqual(fixture.textView.string, body)
    fixture.textView.insertText("中", replacementRange: marked)
    fixture.scrollView.invalidateDocumentHeight(immediately: true)
    fixture.scrollView.layout()
    XCTAssertEqual(fixture.textView.textContainer?.containerSize.width, 548)
  }

  private func makeNativeFixture(width: CGFloat) throws
    -> (
      scrollView: MarkdownEditorScrollView, textView: ColumnPrivateUndoTextView, undo: UndoManager
    )
  {
    _ = NSApplication.shared
    let scroll = MarkdownEditorScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
    let text = ColumnPrivateUndoTextView(usingTextLayoutManager: true)
    text.textContainer?.widthTracksTextView = false
    text.textContainer?.heightTracksTextView = false
    text.textContainer?.lineFragmentPadding = 5
    text.isVerticallyResizable = false
    text.isHorizontallyResizable = false
    text.autoresizingMask = [.width]
    text.allowsUndo = true
    text.font = .systemFont(ofSize: 16)
    text.string = (0..<100).map {
      "Synthetic paragraph \($0): " + String(repeating: "Local isolated editor text. ", count: 5)
    }.joined(separator: "\n\n")
    text.frame = NSRect(x: 0, y: 0, width: width, height: 400)
    scroll.documentView = text
    let manager = try XCTUnwrap(text.textLayoutManager)
    manager.ensureLayout(for: manager.documentRange)
    scroll.layout()
    scroll.invalidateDocumentHeight(immediately: true)
    scroll.layout()
    text.privateUndo.removeAllActions()
    return (scroll, text, text.privateUndo)
  }
}

@MainActor
private final class ColumnPrivateUndoTextView: NSTextView {
  let privateUndo: UndoManager = {
    let manager = UndoManager()
    manager.groupsByEvent = false
    return manager
  }()
  override var undoManager: UndoManager? { privateUndo }
}

private struct ColumnPlacementProbe: NSViewRepresentable {
  let capture: (NSView) -> Void
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    capture(view)
    return view
  }
  func updateNSView(_ nsView: NSView, context: Context) {}
}
