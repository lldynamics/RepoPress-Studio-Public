import AppKit
import Foundation
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class MarkdownFindReplaceScopeTests: XCTestCase {
  private let service = MarkdownFindReplaceService()

  func testSelectionScopeFreezesUTF16RangeAndDoesNotFollowLaterCursor() throws {
    let draftID = UUID()
    let body = "开头 😀甲 中间 😀甲 结尾"
    let source = body as NSString
    let frozenRange = source.range(of: "😀甲 中间 😀甲")
    let snapshot = MarkdownFindScopeSnapshot(
      draftID: draftID,
      bodyRevision: 12,
      range: frozenRange,
      selectedText: source.substring(with: frozenRange)
    )

    let scope = try XCTUnwrap(
      MarkdownFindReplaceScopePlanner.scopeRange(
        scope: .selection,
        snapshot: snapshot,
        draftID: draftID,
        bodyRevision: 12,
        body: body
      )
    )
    let matches = try MarkdownFindReplaceScopePlanner.matches(
      in: body,
      scopeRange: scope,
      query: "😀甲",
      options: MarkdownFindOptions(),
      service: service
    )

    XCTAssertEqual(matches.count, 2)
    XCTAssertEqual(matches.first?.location, frozenRange.location)
    XCTAssertEqual(matches.last?.location, frozenRange.location + 7)
  }

  func testSelectionScopeAndPreviewRejectNewBodyRevision() throws {
    let draftID = UUID()
    let body = "前缀 甲甲 后缀"
    let source = body as NSString
    let range = source.range(of: "甲甲")
    let snapshot = MarkdownFindScopeSnapshot(
      draftID: draftID,
      bodyRevision: 3,
      range: range,
      selectedText: "甲甲"
    )
    let preview = try MarkdownFindReplaceScopePlanner.previewReplaceAll(
      in: body,
      draftID: draftID,
      bodyRevision: 3,
      scope: .selection,
      scopeRange: range,
      query: "甲",
      replacement: "乙",
      options: MarkdownFindOptions(),
      service: service
    )

    XCTAssertFalse(snapshot.isValid(for: draftID, bodyRevision: 4, body: body))
    XCTAssertFalse(preview.isValid(for: draftID, bodyRevision: 4, body: body))
    XCTAssertFalse(snapshot.isValid(for: draftID, bodyRevision: 3, body: "前缀 乙甲 后缀"))
    XCTAssertFalse(preview.isValid(for: draftID, bodyRevision: 3, body: "前缀 乙甲 后缀"))
  }

  func testRegexPreviewUsesScopedUTF16TextAndSingleEdit() throws {
    let draftID = UUID()
    let body = "外部 😀甲 内部 😀乙"
    let source = body as NSString
    let range = source.range(of: "😀甲")
    let preview = try MarkdownFindReplaceScopePlanner.previewReplaceAll(
      in: body,
      draftID: draftID,
      bodyRevision: 7,
      scope: .selection,
      scopeRange: range,
      query: "😀(甲)",
      replacement: "$1✨",
      options: MarkdownFindOptions(usesRegularExpression: true),
      service: service
    )

    XCTAssertEqual(preview.replacementCount, 1)
    XCTAssertEqual(preview.originalScope, "😀甲")
    XCTAssertEqual(preview.proposedScope, "甲✨")
    XCTAssertEqual(preview.edit.replacedRange, range)
    XCTAssertEqual(preview.edit.selectedRange, NSRange(location: range.location, length: 0))
  }

  func testBodyPreviewRejectsDifferentTextEvenBeforeRevisionPublication() throws {
    let id = UUID()
    let preview = try MarkdownFindReplaceScopePlanner.previewReplaceAll(
      in: "甲乙", draftID: id, bodyRevision: 1, scope: .body,
      scopeRange: NSRange(location: 0, length: 2), query: "甲", replacement: "一",
      options: MarkdownFindOptions(), service: service
    )
    XCTAssertFalse(preview.isValid(for: id, bodyRevision: 1, body: "甲丙"))
    XCTAssertFalse(preview.isValid(for: UUID(), bodyRevision: 1, body: "甲乙"))
    XCTAssertTrue(preview.isValid(for: id, bodyRevision: 1, body: "甲乙"))
  }

  func testOwnReplacementRebasesSelectionOnlyForItsAcknowledgedRevision() throws {
    let id = UUID()
    let snapshot = MarkdownFindScopeSnapshot(
      draftID: id, bodyRevision: 5, range: NSRange(location: 2, length: 2), selectedText: "甲甲"
    )
    let pending = MarkdownPendingFindReplacement(
      requestID: UUID(), draftID: id, selection: snapshot,
      edit: MarkdownSmartEdit(
        replacedRange: NSRange(location: 2, length: 1), replacement: "😀",
        selectedRange: NSRange(location: 4, length: 0)
      ), count: 1
    )
    let updated = try XCTUnwrap(pending.rebasedSelection(bodyRevision: 6, body: "前缀😀甲后缀"))
    XCTAssertEqual(updated.range, NSRange(location: 2, length: 3))
    XCTAssertEqual(updated.selectedText, "😀甲")
    XCTAssertNil(pending.rebasedSelection(bodyRevision: 7, body: "前缀😀甲后缀"))
    XCTAssertNil(pending.rebasedSelection(bodyRevision: 6, body: "前缀乙甲后缀"))
  }

  func testPreviewReplaceAllPreservesCallerSelectionAndMinimalChangedSpan() throws {
    let id = UUID()
    let body = "固定头部\n旧词 中间光标处 旧词\n固定尾部"
    let ns = body as NSString
    let caretLocation = ns.range(of: "中间光标处").location + 2
    let preview = try MarkdownFindReplaceScopePlanner.previewReplaceAll(
      in: body,
      draftID: id,
      bodyRevision: 9,
      scope: .body,
      scopeRange: NSRange(location: 0, length: ns.length),
      query: "旧词",
      replacement: "替换新词",
      options: MarkdownFindOptions(),
      selectedRange: NSRange(location: caretLocation, length: 0),
      service: service
    )
    XCTAssertEqual(preview.replacementCount, 2)
    XCTAssertGreaterThan(preview.edit.replacedRange.location, 0)
    XCTAssertLessThan(NSMaxRange(preview.edit.replacedRange), ns.length)
    let applied = ns.replacingCharacters(
      in: preview.edit.replacedRange, with: preview.edit.replacement)
    let expectedCaret = (applied as NSString).range(of: "中间光标处").location + 2
    XCTAssertEqual(preview.edit.selectedRange, NSRange(location: expectedCaret, length: 0))
  }
}

final class MarkdownOutlinePresentationPolicyTests: XCTestCase {
  func testCurrentHeadingUsesCursorLocationAndCollapsedChildrenAreHidden() {
    let items = [
      item(title: "一", level: 1, location: 0),
      item(title: "一点一", level: 2, location: 10),
      item(title: "二", level: 1, location: 20),
    ]

    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.activeItemID(
        in: items,
        selectedRange: NSRange(location: 14, length: 0)
      ),
      items[1].id
    )
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.visibleItems(items, collapsedItemIDs: [items[0].id]).map(
        \.id),
      [items[0].id, items[2].id]
    )
  }

  func testPresentedOutlineUsesDockOnlyWhenEditorHasEnoughWidth() {
    XCTAssertTrue(
      MarkdownOutlinePresentationPolicy.usesDockedLayout(
        isPresented: true,
        availableWidth: MarkdownOutlinePresentationPolicy.dockMinimumWidth
      )
    )
    XCTAssertFalse(
      MarkdownOutlinePresentationPolicy.usesDockedLayout(
        isPresented: true,
        availableWidth: MarkdownOutlinePresentationPolicy.dockMinimumWidth - 1
      )
    )
    XCTAssertFalse(
      MarkdownOutlinePresentationPolicy.usesDockedLayout(isPresented: false, availableWidth: 2_000)
    )
  }

  private func item(title: String, level: Int, location: Int) -> MarkdownOutlineItem {
    MarkdownOutlineItem(
      level: level,
      title: title,
      headingLocation: location,
      headingLength: 3,
      sectionLocation: location,
      sectionLength: 8,
      publicRiskSummary: PublicRiskSummary(issues: [])
    )
  }
}

final class MarkdownOutlineStateTests: XCTestCase {
  private let service = MarkdownOutlineService()

  func testTailInputKeepsCollapsedStateAndUnicodeOffsets() {
    let old = service.outline(in: "# 项目🙂\n## 进度\n正文")
    let updated = service.outline(in: "# 项目🙂\n## 进度\n正文\n普通输入")
    let collapsed = Set([old[0].id, old[1].id])

    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: old, newItems: updated, collapsedItemIDs: collapsed
      ),
      Set(updated.map(\.id))
    )
  }

  func testInsertionAboveHeadingRemapsLocationBasedID() {
    let old = service.outline(in: "# 第一章\n正文\n# 第二章\n内容")
    let updated = service.outline(in: "前置🙂\n# 第一章\n正文\n# 第二章\n内容")

    let remapped = MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
      oldItems: old, newItems: updated, collapsedItemIDs: [old[1].id]
    )

    XCTAssertEqual(remapped, [updated[1].id])
    XCTAssertNotEqual(old[1].id, updated[1].id)
  }

  func testDeletedHeadingReleasesCollapsedState() {
    let old = service.outline(in: "# 保留\n内容\n## 删除")
    let updated = service.outline(in: "# 保留\n内容")

    XCTAssertTrue(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: old, newItems: updated, collapsedItemIDs: [old[1].id]
      ).isEmpty
    )
  }

  func testDuplicateTitlesAreNotInheritedWhenMatchIsAmbiguous() {
    let old = service.outline(in: "# 相同\n## 子\n# 相同\n## 子")
    let updated = service.outline(in: "# 相同\n## 子\n# 相同\n## 子")

    XCTAssertTrue(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: old, newItems: updated, collapsedItemIDs: [old[1].id, old[3].id]
      ).isEmpty
    )
  }

  func testSameTitleUnderDifferentParentDoesNotCrossInherit() {
    let old = service.outline(in: "# 甲\n## 目标\n# 乙\n## 其他")
    let updated = service.outline(in: "# 甲\n## 新增\n# 乙\n## 目标\n## 其他")

    let remapped = MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
      oldItems: old, newItems: updated, collapsedItemIDs: [old[1].id]
    )

    XCTAssertTrue(remapped.isEmpty)
  }

  func testOldDuplicateTitleDoesNotCollapseWhenNewOutlineBecomesUnique() {
    let old = service.outline(in: "# 父\n## 目标\n## 目标")
    let updated = service.outline(in: "# 父\n## 目标")

    XCTAssertTrue(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: old, newItems: updated, collapsedItemIDs: [old[1].id, old[2].id]
      ).isEmpty
    )
  }

  func testExpandedDuplicateMakesOnlyItsOwnParentPathAmbiguous() {
    let unique = service.outline(in: "# 甲\n## 同名\n# 乙\n## 同名")
    let duplicate = service.outline(in: "前言🙂\n# 乙\n## 同名\n# 甲\n## 同名\n## 同名")

    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: unique, newItems: duplicate, collapsedItemIDs: [unique[1].id, unique[3].id]
      ),
      [duplicate[1].id]
    )
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: duplicate, newItems: unique,
        collapsedItemIDs: [duplicate[1].id, duplicate[3].id]
      ),
      [unique[3].id]
    )
  }

  func testLargeReorderedOutlineRemapsRepeatedHeadingsByCompleteAncestorPath() {
    let chapters = (0..<1_024).map { "# 章节 \($0)\n## 进度\n### 明细\n正文" }
    let old = service.outline(in: chapters.joined(separator: "\n"), scansPublicRisk: false)
    let updated = service.outline(
      in: "前言🙂\n" + chapters.reversed().joined(separator: "\n"), scansPublicRisk: false)
    guard old.count == chapters.count * 3, updated.count == old.count else {
      return XCTFail("Each generated chapter must contain three headings")
    }
    let selected = chapters.indices.filter { $0.isMultiple(of: 2) }
    let collapsed = Set(selected.map { old[$0 * 3 + 2].id })
    let expected = Set(selected.map { updated[(chapters.count - 1 - $0) * 3 + 2].id })
    XCTAssertEqual(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: old, newItems: updated, collapsedItemIDs: collapsed
      ),
      expected
    )
    XCTAssertTrue(
      MarkdownOutlinePresentationPolicy.remappedCollapsedItemIDs(
        oldItems: old, newItems: updated, collapsedItemIDs: []
      ).isEmpty
    )
  }

  func testPendingRefreshRetainsSameDraftDisplayButRejectsActions() {
    let draftID = UUID()
    var state = MarkdownComposerAnalysisState()
    state.markdownAnalysisDraftID = draftID
    state.markdownAnalysis = MarkdownEditorAnalysisSnapshot(
      diagnostics: [], outlineItems: service.outline(in: "# 标题")
    )
    state.markdownAnalysisGeneration = 2
    state.appliedMarkdownAnalysisGeneration = 1

    XCTAssertFalse(state.isOutlineSnapshotCurrent(for: draftID))
    XCTAssertFalse(state.isOutlineSnapshotCurrent(for: UUID()))
    XCTAssertEqual(state.displayedOutlineItems(for: draftID).count, 1)
    XCTAssertTrue(state.displayedOutlineItems(for: UUID()).isEmpty)
  }
}

@MainActor
final class MarkdownOutlineLongContentLayoutTests: XCTestCase {
  func testLongOutlineScrollsAtMinimumWidthWithoutShowingAWindow() throws {
    let markdown = (0..<200).map { "## Synthetic long chapter \($0) with a detailed title\nBody" }
      .joined(separator: "\n")
    let items = MarkdownOutlineService().outline(in: markdown, scansPublicRisk: false)
    let outline = MarkdownOutlinePopover(
      items: items, activeItemID: items.last?.id, collapsedItemIDs: .constant([]),
      isPinned: true, width: 220, fillsAvailableHeight: true,
      dockSide: .right, onSetDockSide: { _ in }, onSelect: { _ in },
      onAction: { _, _ in }, onTogglePinned: {}, onClose: {})
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 220, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: outline.frame(width: 220, height: 600))
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.03))
    host.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(descendants(host).compactMap { $0 as? NSScrollView }.first)
    let document = try XCTUnwrap(scroll.documentView)
    XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height * 3)
    scroll.contentView.scroll(
      to: NSPoint(x: 0, y: document.frame.height - scroll.contentView.bounds.height))
    scroll.reflectScrolledClipView(scroll.contentView)
    XCTAssertGreaterThan(scroll.contentView.bounds.origin.y, 0)
    XCTAssertLessThanOrEqual(scroll.convert(scroll.bounds, to: host).maxX, 220)
    XCTAssertFalse(window.isVisible)
    XCTAssertFalse(window.isKeyWindow)
  }

  private func descendants(_ view: NSView) -> [NSView] {
    view.subviews.flatMap { [$0] + descendants($0) }
  }
}
