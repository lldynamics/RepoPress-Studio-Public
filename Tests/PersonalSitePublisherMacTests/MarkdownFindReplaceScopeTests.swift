import AppKit
import Foundation
import PublishingMarkdownCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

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

extension MarkdownBatchReplaceScopeTests {
  private func recoveryFixture(_ count: Int) throws -> (
    WorkbenchStore, URL, MarkdownBatchReplaceScope, [MarkdownBatchBodyTransaction.Change]
  ) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("state/workbench.json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: url), safeMode: true,
      knowledgeStartsAutomaticServices: false,
      rssReaderFileURL: root.appendingPathComponent("rss.sqlite"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let drafts = (0..<count).map { index in
      ArticleDraft(
        siteProfileID: store.activeProfileID, title: "Document \(index)",
        slug: "article-\(index)", bodyMarkdown: "original \(index)")
    }
    store.setDrafts(drafts)
    let scope = MarkdownBatchReplaceScope(
      drafts: drafts, siteProfileID: store.activeProfileID,
      masksPrivateContent: store.privacySettings.masksPrivateContent)
    return (
      store, url, scope,
      drafts.map { .init(id: $0.id, title: $0.title, before: $0.bodyMarkdown, after: "changed") }
    )
  }

  func testBatchRejectsTooManyTargetsWithoutWritingOrEvictingAnyVersion() throws {
    let (store, _, scope, changes) = try recoveryFixture(
      DraftLifecycleService.maximumTotalVersions + 1)
    XCTAssertTrue(store.createManualVersion(for: changes[0].id))
    let previous = store.draftVersions
    let outcome = MarkdownBatchBodyTransaction.perform(changes, in: store, scope: scope)
    XCTAssertFalse(outcome.completed)
    XCTAssertTrue(outcome.states.allSatisfy { $0 == .pending })
    XCTAssertTrue(store.draftVersions == previous)
    XCTAssertTrue(store.drafts.map(\.bodyMarkdown) == changes.map(\.before))
  }

  func testBatchRequiresAStoredCheckpointAndLeavesHistoryIntactOnSaveFailure() throws {
    let (store, url, scope, changes) = try recoveryFixture(2)
    let parent = url.deletingLastPathComponent()
    if FileManager.default.fileExists(atPath: parent.path) {
      try FileManager.default.moveItem(at: parent, to: parent.appendingPathExtension("original"))
    }
    try Data("blocked".utf8).write(to: parent)
    let previous = store.draftVersions
    let outcome = MarkdownBatchBodyTransaction.perform(changes, in: store, scope: scope)
    XCTAssertFalse(outcome.completed)
    XCTAssertTrue(outcome.states.allSatisfy { $0 == .pending })
    XCTAssertEqual(store.draftVersions, previous)
    XCTAssertEqual(store.drafts.map(\.bodyMarkdown), changes.map(\.before))
    XCTAssertEqual(try String(contentsOf: parent, encoding: .utf8), "blocked")
  }

  func testBatchCheckpointsLiveBufferAndReusesDuplicateBeforeApplyAndUndo() throws {
    let (store, url, scope, changes) = try recoveryFixture(2)
    let first = changes[0]
    let second = changes[1]
    XCTAssertTrue(store.createManualVersion(for: second.id))
    let duplicate = try XCTUnwrap(store.versions(for: second.id).first)
    let revision = store.draftBodyEditorBuffer(for: first.id).revision
    XCTAssertEqual(
      store.replaceDraftBody("live", for: first.id, expectedRevision: revision)?.wasAccepted, true)
    let selected: [MarkdownBatchBodyTransaction.Change] = [
      .init(id: first.id, title: first.title, before: "live", after: "edited"), second,
    ]
    let stale = MarkdownBatchBodyTransaction.perform(changes, in: store, scope: scope)
    XCTAssertFalse(stale.completed)
    XCTAssertEqual(store.draftVersions.map(\.id), [duplicate.id])
    XCTAssertTrue(MarkdownBatchBodyTransaction.perform(selected, in: store, scope: scope).completed)
    let saved = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    XCTAssertEqual(saved.draftVersions.filter { $0.draftID == second.id }.map(\.id), [duplicate.id])
    XCTAssertTrue(
      saved.draftVersions.contains {
        $0.draftID == first.id && $0.draft.bodyMarkdown == "live"
          && $0.reason == .beforeBatchProcessing
      })
    XCTAssertEqual(store.drafts.map(\.bodyMarkdown), selected.map(\.after))
    let undo = selected.map {
      MarkdownBatchBodyTransaction.Change(
        id: $0.id, title: $0.title, before: $0.after, after: $0.before)
    }
    XCTAssertTrue(MarkdownBatchBodyTransaction.perform(undo, in: store, scope: scope).completed)
    XCTAssertEqual(store.drafts.map(\.bodyMarkdown), selected.map(\.before))
    let beforeUndo = try XCTUnwrap(WorkbenchPersistence(fileURL: url).load())
    for change in selected {
      XCTAssertTrue(
        beforeUndo.draftVersions.contains {
          $0.draftID == change.id && $0.draft.bodyMarkdown == change.after
        })
    }
  }

  func testMaskedAndGeneralDraftsAreExcludedBeforeBuildingDocuments() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment())
    let site = store.activeProfileID
    let visible = ArticleDraft(siteProfileID: site, title: "Visible", bodyMarkdown: "copy")
    let hidden = ArticleDraft(
      siteProfileID: site, title: "Secret", visibility: .private, bodyMarkdown: "private copy")
    let general = ArticleDraft(siteProfileID: site, scope: .general, title: "Local")
    store.setDrafts([visible, hidden, general])
    store.updatePrivacySettings(.init(masksPrivateContent: false))
    let previous = MarkdownBatchReplaceScope(
      drafts: store.drafts, siteProfileID: site, masksPrivateContent: false)
    XCTAssertEqual(Set(previous.documents(in: store).map(\.id)), [visible.id, hidden.id])

    store.updatePrivacySettings(.init(masksPrivateContent: true))
    let masked = MarkdownBatchReplaceScope(
      drafts: store.drafts, siteProfileID: site, masksPrivateContent: true)
    XCTAssertNotEqual(masked, previous)
    XCTAssertTrue(previous.documents(in: store).isEmpty)
    XCTAssertEqual(masked.documents(in: store).map(\.id), [visible.id])
    // Replaying either the old apply or an undo after masking fails atomically.
    for scope in [previous, masked] {
      let outcome = MarkdownBatchBodyTransaction.perform(
        [visible, hidden].map {
          .init(id: $0.id, title: $0.title, before: $0.bodyMarkdown, after: "replacement")
        }, in: store, scope: scope)
      XCTAssertFalse(outcome.completed)
      XCTAssertEqual(store.draftBodyEditorBuffer(for: visible.id).bodyMarkdown, "copy")
      XCTAssertEqual(store.draftBodyEditorBuffer(for: hidden.id).bodyMarkdown, "private copy")
    }
    var changed = visible
    changed.visibility = .private
    store.updateDraft(changed)
    XCTAssertFalse(masked.allows(visible.id, in: store))
  }

  func testScopeDetectsMovesAndVisibilityChangesAcrossAllSites() {
    let site = UUID()
    var draft = ArticleDraft(siteProfileID: site, title: "First")
    let current = MarkdownBatchReplaceScope(
      drafts: [draft], siteProfileID: site, masksPrivateContent: false)
    let all = MarkdownBatchReplaceScope(
      drafts: [draft], siteProfileID: nil, masksPrivateContent: false)
    draft.assignToSite(UUID())
    XCTAssertFalse(current.contains(draft))
    XCTAssertFalse(all.contains(draft))
    let moved = MarkdownBatchReplaceScope(
      drafts: [draft], siteProfileID: nil, masksPrivateContent: false)
    XCTAssertTrue(moved.contains(draft))
    draft.visibility = .private
    XCTAssertFalse(moved.contains(draft))
  }
}
