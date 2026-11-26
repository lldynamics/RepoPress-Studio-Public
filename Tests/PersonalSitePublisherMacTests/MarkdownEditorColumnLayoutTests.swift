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

  func testOptionalOffscreenProductComponentsPreviewAtNarrowAndWideWidths() async throws {
    guard ProcessInfo.processInfo.environment["REPOPRESS_EDITOR_COLUMN_PREVIEW"] == "1" else {
      throw XCTSkip(
        "Set REPOPRESS_EDITOR_COLUMN_PREVIEW=1 for the explicitly selected component preview")
    }
    let defaultRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent(".build/tmp/mac-editor-width-20261102-v4/previews", isDirectory: true)
    let root =
      ProcessInfo.processInfo.environment["REPOPRESS_EDITOR_COLUMN_PREVIEW_DIR"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultRoot
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for width in [700, 1500] {
      let host = NSHostingView(
        rootView: EditorColumnComponentPreview()
          .frame(width: CGFloat(width), height: 700)
          .environment(\.colorScheme, .light))
      host.frame = NSRect(x: 0, y: 0, width: CGFloat(width), height: 700)
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(100))
      host.layoutSubtreeIfNeeded()
      XCTAssertNil(host.window)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try png.write(
        to: root.appendingPathComponent("editor-column-component-\(width).png"), options: .atomic)
    }
    try
      "Component preview only: actual ColumnLayout, FormattingToolbar, MetadataPills and native MarkdownEditorScrollView; preview title is synthetic Text. No complete App, window or activation.\n"
      .write(
        to: root.appendingPathComponent("preview-scope.txt"), atomically: true, encoding: .utf8)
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

private struct EditorColumnComponentPreview: View {
  @State private var geometry: MarkdownEditorColumnGeometry?
  @StateObject private var zenMode = ZenModeController()
  var body: some View {
    VStack(spacing: 0) {
      Text("Component preview · synthetic title, not the complete App")
        .font(.caption).foregroundStyle(.secondary).padding(8)
      MarkdownEditorColumnLayout(preferredBodyWidth: 1080, geometry: geometry) {
        VStack(alignment: .leading, spacing: 12) {
          Text("预览标题 · 随编辑区域流动的正文列").font(.system(size: 26, weight: .semibold))
          MarkdownMetadataPills(
            draft: .init(
              id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
              siteProfileID: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
              title: "Synthetic component preview",
              date: Date(timeIntervalSince1970: 1_793_491_200), tags: ["布局", "Synthetic"]),
            isEnabled: false, onApplyDate: { _, _ in false }, onApplyTags: { _, _ in false },
            onApplyCategories: { _, _ in false }, onApplyDraft: { _, _, _ in false })
          MacMarkdownFormattingToolbar(
            onApplyMarkdownFormatting: { _ in }, onApplyAdvancedFormatting: { _ in },
            onInsertCodeBlock: {}, onInsertTable: {}, onInsertHorizontalRule: {},
            onInsertInternalLink: {}, onShowSnippets: {}, onInsertImage: {}, onInsertVideo: {},
            presentation: .integrated)
        }.padding(.vertical, 12)
      }
      Divider()
      ColumnPreviewNativeBody { geometry = $0 }
    }
    .environmentObject(zenMode)
    .background(Color(nsColor: .textBackgroundColor))
  }
}

private struct ColumnPreviewNativeBody: NSViewRepresentable {
  let geometryChanged: (MarkdownEditorColumnGeometry) -> Void
  func makeNSView(context: Context) -> MarkdownEditorScrollView {
    let scroll = MarkdownEditorScrollView()
    scroll.onColumnGeometryChange = geometryChanged
    let text = DroppableMarkdownTextView.makeTextKit2(
      containerSize: NSSize(width: 1080, height: CGFloat.greatestFiniteMagnitude))
    text.textContainer?.widthTracksTextView = false
    text.textContainer?.heightTracksTextView = false
    text.isEditable = false
    text.isSelectable = false
    text.font = .systemFont(ofSize: 16)
    text.string =
      "# 合成组件预览\n\n"
      + (1...12).map {
        "第 \($0) 段：这是离屏合成文本，用来观察标题、工具栏、元数据与原生正文列的宽窄对齐。The writing column follows the available pane and stops at the configured cap."
      }.joined(separator: "\n\n")
    scroll.documentView = text
    return scroll
  }
  func updateNSView(_ nsView: MarkdownEditorScrollView, context: Context) {
    nsView.onColumnGeometryChange = geometryChanged
    nsView.invalidateDocumentHeight(immediately: true)
  }
}
