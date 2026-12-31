import AppKit
import Foundation
import PublishingDomainContracts
import PublishingMarkdownCore
import SwiftUI
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WritingTabsAndSplitPreviewTests: XCTestCase {
  func testSwitchingAcrossOverflowingTabsRevealsActiveTab() async throws {
    let ids = (0..<14).map { _ in UUID() }
    func bar(active: Int) -> WritingWorkspaceTabBarView {
      WritingWorkspaceTabBarView(
        items: ids.enumerated().map { index, id in
          WritingTabDisplayItem(
            id: id, title: "Long running article series, chapter \(index)", isPinned: false,
            isPreview: false, isPrimaryPane: index == active, isSecondaryPane: false,
            isActive: index == active)
        },
        comparisonCandidates: [], isSplitActive: false, isDualScrollSyncEnabled: .constant(false),
        isCompactHeaderEnabled: .constant(false), onSelectTab: { _ in }, onTogglePin: { _ in },
        onCloseTab: { _ in }, onCloseUnpinned: {}, onCloseOthers: { _ in },
        onOpenInSplit: { _ in }, onSwapSplitPanes: {}, onCloseSplit: {})
    }
    let host = NSHostingView(rootView: bar(active: 0))
    let window = NSWindow(
      contentRect: NSRect(x: -1_000, y: 20, width: 520, height: 80),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    func horizontalScroll(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      for subview in view.subviews {
        if let scroll = horizontalScroll(in: subview) { return scroll }
      }
      return nil
    }
    host.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(horizontalScroll(in: host))
    let document = try XCTUnwrap(scroll.documentView)
    XCTAssertGreaterThan(document.bounds.width, 2 * scroll.contentSize.width)
    for index in [ids.count - 1, 0] {
      host.rootView = bar(active: index)
      let deadline = ContinuousClock.now + .seconds(2)
      func visible() -> Bool {
        let rect = scroll.documentVisibleRect
        return index == 0 ? rect.minX < 10 : rect.maxX >= document.bounds.width - 10
      }
      while !visible(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(15))
      }
      XCTAssertTrue(visible(), "Tab \(index) outside \(scroll.documentVisibleRect)")
    }
  }

  func testOnlyAnActiveSingleUnpinnedArticleCanShareTheToolbar() {
    func tab(pinned: Bool = false, active: Bool = true) -> WritingTabDisplayItem {
      WritingTabDisplayItem(
        id: UUID(), title: "Title", isPinned: pinned, isPreview: !pinned,
        isPrimaryPane: active, isSecondaryPane: false, isActive: active)
    }
    let single = [tab()]
    let inline = WritingTabPlacement.usesInlineControls
    XCTAssertTrue(inline(single, false, false))
    XCTAssertFalse(inline([], false, false))
    XCTAssertFalse(inline([tab(pinned: true)], false, false))
    XCTAssertFalse(inline([tab(active: false)], false, false))
    XCTAssertFalse(inline(single + [tab(active: false)], false, false))
    XCTAssertFalse(inline(single, true, false))
    XCTAssertFalse(inline(single, false, true))
  }

  func testPreviewTabReplacementAndPinnedTabOrdering() {
    let first = UUID()
    let second = UUID()
    let third = UUID()
    let state = WorkspaceWritingTabsState(initialDraftID: first)

    XCTAssertEqual(state.tabs.map(\.draftID), [first])
    XCTAssertEqual(state.tabs.first?.isPreview, true)
    XCTAssertEqual(state.activeDraftID, first)

    // Casual sidebar selection replaces the unpinned preview tab instead of cluttering.
    state.selectDraft(second)
    XCTAssertEqual(state.tabs.map(\.draftID), [second])
    XCTAssertEqual(state.activeDraftID, second)

    // Pinning anchors the tab on the left; subsequent sidebar clicks open a new preview tab.
    state.togglePin(second)
    XCTAssertTrue(state.isPinned(second))
    state.selectDraft(third)
    XCTAssertEqual(state.tabs.map(\.draftID), [second, third])
    XCTAssertEqual(state.activeDraftID, third)

    // Pinning the second tab keeps pinned tabs ahead of unpinned tabs.
    let fourth = UUID()
    state.openTab(fourth, pinned: false, activate: true)
    state.togglePin(fourth)
    XCTAssertEqual(state.tabs.filter(\.isPinned).map(\.draftID), [second, fourth])
  }

  func testDualPaneSplitSwapCloseAndStorageRoundTrip() {
    let left = UUID()
    let right = UUID()
    let extra = UUID()
    let state = WorkspaceWritingTabsState(initialDraftID: left)

    state.openInSecondaryPane(right, pinPrimary: true)
    XCTAssertTrue(state.isSplitActive)
    XCTAssertTrue(state.isPinned(left))
    XCTAssertEqual(state.primaryDraftID, left)
    XCTAssertEqual(state.secondaryDraftID, right)
    XCTAssertEqual(state.activePane, .comparison)
    XCTAssertEqual(state.activeDraftID, right)

    state.isDualScrollSyncEnabled = true
    state.splitFraction = 0.62
    state.swapPanes()
    XCTAssertEqual(state.primaryDraftID, right)
    XCTAssertEqual(state.secondaryDraftID, left)
    XCTAssertEqual(state.activePane, .primary)
    XCTAssertEqual(state.activeDraftID, right)

    let encoded = state.encodedStorageString
    let restored = WorkspaceWritingTabsState()
    restored.restore(from: encoded, fallbackDraftID: nil)
    XCTAssertEqual(restored.primaryDraftID, right)
    XCTAssertEqual(restored.secondaryDraftID, left)
    XCTAssertTrue(restored.isDualScrollSyncEnabled)
    XCTAssertEqual(restored.splitFraction, 0.62, accuracy: 0.001)

    // Closing the primary tab promotes the secondary pane cleanly.
    restored.openTab(extra, pinned: false, activate: false)
    restored.closeTab(right)
    XCTAssertFalse(restored.isSplitActive)
    XCTAssertEqual(restored.primaryDraftID, left)
    XCTAssertFalse(restored.isDualScrollSyncEnabled)

    restored.closeOtherTabs(keeping: left)
    XCTAssertTrue(restored.containsTab(left))
    XCTAssertFalse(restored.containsTab(extra))

    restored.openTab(extra, pinned: false, activate: true)
    restored.closeUnpinnedTabs()
    XCTAssertEqual(restored.tabs.map(\.draftID), [left])
  }

  func testReconcileRemovesDeletedDraftsAndLayoutPoliciesClampBounds() {
    let a = UUID()
    let b = UUID()
    let fallback = UUID()
    let state = WorkspaceWritingTabsState(initialDraftID: a)
    state.openInSecondaryPane(b, pinPrimary: true)

    state.reconcile(validDraftIDs: [fallback], fallbackDraftID: fallback)
    XCTAssertFalse(state.isSplitActive)
    XCTAssertEqual(state.primaryDraftID, fallback)

    XCTAssertEqual(WritingDualEditorLayoutPolicy.clampedFraction(.nan), 0.5)
    XCTAssertEqual(WritingDualEditorLayoutPolicy.clampedFraction(0.05), 0.30)
    XCTAssertEqual(WritingDualEditorLayoutPolicy.clampedFraction(0.95), 0.70)
    XCTAssertTrue(WritingDualEditorLayoutPolicy.usesSideBySide(availableWidth: 900))
    XCTAssertFalse(WritingDualEditorLayoutPolicy.usesSideBySide(availableWidth: 520))
    XCTAssertEqual(
      WritingDualEditorLayoutPolicy.primaryWidth(availableWidth: 1000, fraction: 0.5),
      500,
      accuracy: 0.5
    )

    XCTAssertEqual(MarkdownSplitPreviewPresentationPolicy.clampedFraction(.infinity), 0.48)
    XCTAssertTrue(
      MarkdownSplitPreviewPresentationPolicy.usesDockedSplit(isPresented: true, availableWidth: 800)
    )
    XCTAssertFalse(
      MarkdownSplitPreviewPresentationPolicy.usesDockedSplit(
        isPresented: false, availableWidth: 800)
    )
    XCTAssertEqual(
      MarkdownSplitPreviewPresentationPolicy.previewWidth(
        availableWidth: 1000, preferredFraction: 0.5),
      500,
      accuracy: 0.5
    )
  }

  func testScriptBridgeRejectsNonrepresentableSourceLines() {
    let controller = MarkdownSplitPreviewController()
    var jumps: [Int] = []
    var lines: [Int?] = []
    controller.onJumpToSourceLine = { jumps.append($0) }
    controller.onPreviewScroll = { lines.append($0.sourceLine) }
    for value in [1e30, -1e30, Double.infinity, -Double.infinity, Double.nan, Double(Int.max)] {
      controller.handleScriptMessage(
        name: MarkdownSplitPreviewController.lineJumpMessageHandlerName,
        body: ["sourceLine": value])
      controller.handleScriptMessage(
        name: MarkdownSplitPreviewController.scrollMessageHandlerName,
        body: ["sourceLine": value, "progress": 0.5])
    }
    XCTAssertTrue(jumps.isEmpty)
    XCTAssertEqual(lines.count, 6)
    XCTAssertTrue(lines.allSatisfy { $0 == nil })
    controller.handleScriptMessage(
      name: MarkdownSplitPreviewController.lineJumpMessageHandlerName,
      body: ["sourceLine": 12.7])
    XCTAssertEqual(jumps, [13])
  }

  func testAttachmentDensePreviewReachesWebViewDOM() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWZkAAAAASUVORK5CYII="
      ))
    var payload = png
    payload.append(Data(repeating: 0, count: 256 * 1_024 - png.count))
    var attachments: [DraftAttachment] = []
    for index in 0..<24 {
      let name = "synthetic-\(index).png"
      let url = directory.appendingPathComponent(name)
      try payload.write(to: url)
      attachments.append(
        DraftAttachment(
          originalFilename: name, relativePublishPath: name, repositoryPath: name,
          altText: name, caption: "", byteSize: Int64(payload.count), sourceFilePath: url.path))
    }
    let markdown = attachments.map { "![synthetic](\($0.originalFilename))" }.joined(
      separator: "\n\n")
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let webView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    let controller = MarkdownSplitPreviewController()
    defer { controller.detach(webView) }
    let clock = ContinuousClock()
    let start = clock.now
    controller.attach(webView)
    controller.scheduleRender(
      draftID: UUID(), title: "Synthetic attachment fixture", bodyMarkdown: markdown,
      theme: MarkdownSplitPreviewTheme(), attachments: attachments, debounceMilliseconds: 0)
    var count = 0
    for _ in 0..<200 {
      count =
        (try? await webView.evaluateJavaScript(
          "document.querySelectorAll('#preview-root img[src^=\"data:image/\"]').length")) as? Int
        ?? 0
      if count == 24 { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertEqual(count, 24)
    print("Synthetic attachment DOM: 24 x 256 KiB, \(start.duration(to: clock.now))")
  }

  func testLongSyntheticPreviewRender() async throws {
    let markdown = (1...1_000).map {
      "## Synthetic section \($0)\n\nA **synthetic** paragraph with `inline code` and a [link](https://example.com).\n"
    }.joined(separator: "\n")
    let inputs = MarkdownSplitPreviewController.RenderInputs(
      draftID: UUID(), title: "Synthetic long document", bodyMarkdown: markdown,
      theme: MarkdownSplitPreviewTheme(), attachments: [])
    let clock = ContinuousClock()
    let start = clock.now
    let result = await MarkdownSplitPreviewController.renderDocument(inputs)
    let document = try XCTUnwrap(result).document
    XCTAssertTrue(document.bodyHTML.contains("Synthetic section 1000"))
    XCTAssertGreaterThanOrEqual(document.anchorLines.count, 1_000)
    print("Synthetic preview: \(markdown.utf8.count) bytes, \(start.duration(to: clock.now))")
  }

  func testBackgroundPreviewRenderPreservesOutputAndHonorsCancellation() async {
    let inputs = MarkdownSplitPreviewController.RenderInputs(
      draftID: UUID(), title: "Synthetic", bodyMarkdown: "# Heading\n\n**body**",
      theme: MarkdownSplitPreviewTheme(), attachments: [])
    let actual = await MarkdownSplitPreviewController.renderDocument(inputs)
    let expected = MarkdownSplitPreviewDocumentService.render(
      title: inputs.title, markdown: inputs.bodyMarkdown, attachmentDataURLs: [:],
      copyCodeLabel: String(localized: "复制代码"), copiedCodeLabel: String(localized: "已复制"))
    XCTAssertEqual(actual?.document, expected)

    let cancelled = Task { @MainActor in
      await MarkdownSplitPreviewController.renderDocument(inputs)
    }
    cancelled.cancel()
    let cancelledOutput = await cancelled.value
    XCTAssertNil(cancelledOutput)
  }

  func testSplitPreviewControllerMessageBridgeAndAttachmentLoader() throws {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "SplitPreviewTest-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let pngURL = tempDir.appendingPathComponent("diagram.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pngURL)
    let attachment = DraftAttachment(
      originalFilename: "diagram.png",
      relativePublishPath: "images/diagram.png",
      repositoryPath: "static/images/diagram.png",
      altText: "Diagram",
      caption: "",
      byteSize: 4,
      sourceFilePath: pngURL.path
    )
    var resolver = MarkdownSplitPreviewAttachmentResolver(attachments: [attachment])
    XCTAssertNil(resolver.dataURL(for: "diagram.png"))
    let dataURL = resolver.dataURL(for: "images/diagram.png")
    XCTAssertTrue(dataURL?.hasPrefix("data:image/png;base64,") == true)

    let controller = MarkdownSplitPreviewController()
    var receivedScroll: MarkdownScrollSyncPosition?
    var receivedJumpLine: Int?
    controller.onPreviewScroll = { receivedScroll = $0 }
    controller.onJumpToSourceLine = { receivedJumpLine = $0 }

    controller.handleScriptMessage(
      name: MarkdownSplitPreviewController.scrollMessageHandlerName,
      body: ["progress": 0.42, "sourceLine": 18]
    )
    XCTAssertEqual(receivedScroll?.progress ?? 0, 0.42, accuracy: 0.001)
    XCTAssertEqual(receivedScroll?.sourceLine, 18)

    controller.handleScriptMessage(
      name: MarkdownSplitPreviewController.lineJumpMessageHandlerName,
      body: ["sourceLine": 27]
    )
    XCTAssertEqual(receivedJumpLine, 27)
  }

  func testPreviewAttachmentCacheUsesFileVersionAndCountsRepeatedImagesAgainstBudget() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SplitPreviewCacheTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("cover.png")
    let unusedURL = directory.appendingPathComponent("unused.png")
    try Data([1, 2, 3]).write(to: url)
    try Data([4, 5, 6]).write(to: unusedURL)
    let attachments = [url, unusedURL].map {
      DraftAttachment(
        originalFilename: $0.lastPathComponent, relativePublishPath: $0.lastPathComponent,
        repositoryPath: "", sourceFilePath: $0.path)
    }
    var readPaths: [String] = []
    let readData: (URL, Int) throws -> Data = { source, maximumBytes in
      readPaths.append(source.lastPathComponent)
      let data = try Data(contentsOf: source)
      XCTAssertLessThanOrEqual(data.count, maximumBytes)
      return data
    }

    var firstRender = MarkdownSplitPreviewAttachmentResolver(
      attachments: attachments, readData: readData)
    XCTAssertTrue(readPaths.isEmpty)
    let initial = try XCTUnwrap(firstRender.dataURL(for: "cover.png"))
    XCTAssertEqual(readPaths, ["cover.png"])

    var tooLargeForBudget = MarkdownSplitPreviewAttachmentResolver(
      attachments: attachments, encodedByteLimit: initial.utf8.count - 1, readData: readData)
    XCTAssertNil(tooLargeForBudget.dataURL(for: "cover.png"))
    XCTAssertEqual(readPaths, ["cover.png"])

    var failedRead = MarkdownSplitPreviewAttachmentResolver(attachments: attachments) { _, _ in
      throw CocoaError(.fileReadNoPermission)
    }
    XCTAssertNil(failedRead.dataURL(for: "cover.png"))

    var nextRender = MarkdownSplitPreviewAttachmentResolver(
      attachments: attachments, previousCache: firstRender.cache,
      encodedByteLimit: initial.utf8.count * 2, readData: readData)
    XCTAssertEqual(nextRender.dataURL(for: "cover.png"), initial)
    XCTAssertEqual(nextRender.dataURL(for: "cover.png"), initial)
    XCTAssertNil(nextRender.dataURL(for: "cover.png"))
    XCTAssertEqual(readPaths, ["cover.png"])

    try Data([7, 8, 9]).write(to: url, options: .atomic)
    var revisedRender = MarkdownSplitPreviewAttachmentResolver(
      attachments: attachments, previousCache: nextRender.cache, readData: readData)
    let replacement = try XCTUnwrap(revisedRender.dataURL(for: "cover.png"))
    XCTAssertNotEqual(replacement, initial)
    XCTAssertEqual(readPaths, ["cover.png", "cover.png"])
  }

  func testTabBarAndSplitPreviewPaneAccessibilityControls() async throws {
    let idA = UUID()
    let idB = UUID()
    var selectedID: UUID?
    var pinnedID: UUID?
    var closedID: UUID?
    var compactHeader = false
    var syncEnabled = false

    let tabBar = WritingWorkspaceTabBarView(
      items: [
        WritingTabDisplayItem(
          id: idA,
          title: "第一篇系列文章",
          isPinned: true,
          isPreview: false,
          isPrimaryPane: true,
          isSecondaryPane: false,
          isActive: true
        ),
        WritingTabDisplayItem(
          id: idB,
          title: "English Translation",
          isPinned: false,
          isPreview: false,
          isPrimaryPane: false,
          isSecondaryPane: true,
          isActive: false
        ),
      ],
      comparisonCandidates: [
        WritingSplitComparisonCandidate(
          id: idB,
          title: "English Translation",
          isLinkedTranslation: true
        )
      ],
      isSplitActive: true,
      isDualScrollSyncEnabled: Binding(get: { syncEnabled }, set: { syncEnabled = $0 }),
      isCompactHeaderEnabled: Binding(get: { compactHeader }, set: { compactHeader = $0 }),
      onSelectTab: { selectedID = $0 },
      onTogglePin: { pinnedID = $0 },
      onCloseTab: { closedID = $0 },
      onCloseUnpinned: {},
      onCloseOthers: { _ in },
      onOpenInSplit: { _ in },
      onSwapSplitPanes: {},
      onCloseSplit: {}
    )

    let fixture = EditorAccessibilityFixture(tabBar, width: 780, height: 80)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "writing-tab-select-\(idB.uuidString)") != nil
    }
    try fixture.press(identifier: "writing-tab-select-\(idB.uuidString)")
    XCTAssertEqual(selectedID, idB)

    try fixture.press(identifier: "writing-tab-pin-\(idA.uuidString)")
    XCTAssertEqual(pinnedID, idA)

    try fixture.press(identifier: "writing-tab-close-\(idB.uuidString)")
    XCTAssertEqual(closedID, idB)

    try fixture.press(identifier: "writing-tabbar-compact-header-toggle")
    XCTAssertTrue(compactHeader)
    XCTAssertNotNil(fixture.element(identifier: "writing-split-comparison-menu"))

    var previewClosed = false
    var previewSync = true
    let previewSurface = MarkdownSplitPreviewDockSurface(isPresented: true) {
      Text("Editor Slot")
    } preview: {
      MarkdownSplitPreviewPane(
        controller: MarkdownSplitPreviewController(),
        draftID: idA,
        title: "预览标题",
        bodyMarkdown: "| A | B |\n| --- | --- |\n| 1 | 2 |\n\n$$x^2$$",
        theme: MarkdownSplitPreviewTheme(),
        attachments: [],
        isScrollSyncEnabled: Binding(get: { previewSync }, set: { previewSync = $0 }),
        onClose: { previewClosed = true }
      )
    }
    let previewFixture = EditorAccessibilityFixture(previewSurface, width: 920, height: 420)
    defer { previewFixture.tearDown() }

    try await previewFixture.wait {
      previewFixture.element(identifier: "markdown-split-preview-close") != nil
    }
    try previewFixture.press(identifier: "markdown-split-preview-sync-toggle")
    XCTAssertFalse(previewSync)
    try previewFixture.press(identifier: "markdown-split-preview-close")
    XCTAssertTrue(previewClosed)
  }
}
