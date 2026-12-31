import AppKit
import Combine
import PublishingGitCore
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

final class MarkdownComposerPerformanceTests: XCTestCase {
  @MainActor
  func testWritingHomeBoundedGroupsMatchFullSortIncludingTiesAndLocalArticles() {
    let cutoff = Date(timeIntervalSince1970: 500)
    let items = (0..<90).map { index in
      WritingHomeView.Article(
        id: UUID(), title: String(index), updated: cutoff.addingTimeInterval(Double(index % 7 - 3)),
        isLocal: index.isMultiple(of: 3), isReady: index.isMultiple(of: 2),
        needsReview: index.isMultiple(of: 4), due: nil)
    }
    let sorted = items.sorted {
      $0.updated == $1.updated ? $0.id.uuidString < $1.id.uuidString : $0.updated > $1.updated
    }
    let summary = WritingHomeView.Summary(items, cutoff: cutoff)
    func check(_ group: WritingHomeView.Group, _ expected: [WritingHomeView.Article]) {
      XCTAssertEqual(group.count, expected.count)
      XCTAssertEqual(group.rows.map(\.id), expected.prefix(5).map(\.id))
    }
    check(summary.recent, sorted)
    check(summary.ready, sorted.filter { !$0.isLocal && $0.isReady })
    check(summary.review, sorted.filter(\.needsReview))
    check(summary.overdue, sorted.filter { !$0.isLocal && $0.updated < cutoff })
  }

  @MainActor
  func testBacklinkRequestsSeparatePrivacyAndDocumentRevisions() async throws {
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft.empty(profile: profile)
    var hidden = ArticleDraft.empty(profile: profile)
    hidden.visibility = .private
    let general = ArticleDraft(siteProfileID: profile.id, scope: .general, title: "本地")
    typealias Request = ArticleBacklinksSection.Request
    XCTAssertNil(Request(draft: general, profile: profile, revision: 0, includePrivate: true))
    XCTAssertNil(Request(draft: hidden, profile: profile, revision: 0, includePrivate: false))
    let visible = try XCTUnwrap(
      Request(draft: draft, profile: profile, revision: 1, includePrivate: false))
    let full = try XCTUnwrap(
      Request(draft: draft, profile: profile, revision: 1, includePrivate: true))
    XCTAssertNotEqual(visible, full)
    XCTAssertNotEqual(
      visible, Request(draft: draft, profile: profile, revision: 2, includePrivate: false))
    let drafts = [draft, hidden, general]
    let publicReport = await visible.load(drafts: drafts)
    let fullReport = await full.load(drafts: drafts)
    XCTAssertNotNil(publicReport.summary(for: draft.id))
    XCTAssertNil(publicReport.summary(for: hidden.id))
    XCTAssertNotNil(fullReport.summary(for: hidden.id))
    XCTAssertNil(fullReport.summary(for: general.id))
  }

  @MainActor
  func testLiveReturnToPublishedTextAdvancesOnlyRevision() {
    let state = makeSession()
    let version = state.markdownCompletionBodyVersion
    var changes = 0
    let cancellable = state.objectWillChange.sink { changes += 1 }
    var buffer = DraftBodyEditorBuffer(
      draftID: UUID(), bodyMarkdown: "正文🚀", revision: 1, isDirty: true)
    state.liveBodyRevision = buffer.revision
    state.liveBodyMarkdown = buffer.bodyMarkdown
    XCTAssertTrue(state.acknowledgeLiveBuffer(buffer))
    XCTAssertEqual(state.editorBodyRevision, 0)
    XCTAssertEqual(changes, 0)

    buffer.revision = 2
    buffer.bodyMarkdown = "正文"
    state.liveBodyRevision = buffer.revision
    state.liveBodyMarkdown = buffer.bodyMarkdown
    XCTAssertTrue(state.acknowledgeLiveBuffer(buffer))
    XCTAssertTrue(state.acknowledgeLiveBuffer(buffer))
    XCTAssertEqual(state.editorBodyRevision, 2)
    XCTAssertEqual(state.markdownCompletionBodyVersion, version)
    XCTAssertEqual(changes, 1)
    withExtendedLifetime(cancellable) {}
  }

  @MainActor
  func testLiveAcknowledgmentRequiresMatchingRevisionAndExactSource() {
    let state = makeSession(body: "é")
    state.liveBodyRevision = 1
    var buffer = DraftBodyEditorBuffer(
      draftID: UUID(), bodyMarkdown: "é", revision: 2, isDirty: true)
    XCTAssertFalse(state.acknowledgeLiveBuffer(buffer))
    buffer.revision = 1
    buffer.bodyMarkdown = "e\u{301}"
    XCTAssertFalse(state.acknowledgeLiveBuffer(buffer))
    state.liveBodyMarkdown = buffer.bodyMarkdown
    XCTAssertTrue(state.acknowledgeLiveBuffer(buffer))
    XCTAssertEqual(state.editorBodyRevision, 0)
  }

  @MainActor
  private func makeSession(body: String = "正文") -> MarkdownComposerEditorSessionState {
    MarkdownComposerEditorSessionState(
      editorBody: body,
      editorDocument: body,
      selectedRange: NSRange(location: 0, length: 0),
      isFindReplacePresented: false,
      findQuery: "",
      replacementText: "",
      isFindCaseSensitive: false,
      isFindWholeWord: false,
      isFindRegularExpression: false,
      findMatchSnapshot: .empty,
      editorScrollRestorationUpdate: nil,
      editorScrollProgress: 0,
      editorBodyRevision: 0
    )
  }

  @MainActor
  func testFirstMountAcceptsAnEditBeforeBackgroundAnalysis() async throws {
    let measure = ProcessInfo.processInfo.environment["REPOPRESS_MEASURE_FIRST_MOUNT"] == "1"
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
    defer {
      defaults.removePersistentDomain(forName: root.lastPathComponent)
      try? FileManager.default.removeItem(at: root)
    }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workspace.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    let paragraph = String(repeating: "一段正文，带有 Markdown 和 emoji 🌲。\n", count: 50)
    let body = (0..<(measure ? 160 : 6)).map { "## Chapter \($0)\n\(paragraph)" }
      .joined(separator: "\n")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfileID, scope: .general, title: "首开🌲", bodyMarkdown: body)
    store.setDrafts([draft])
    store.setSelectedDraftID(draft.id)
    let router = WorkspaceSceneCommandRouter()
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 60, y: 60, width: 1100, height: 800),
      styleMask: [.titled], backing: .buffered, defer: false)
    defer {
      window.contentView = nil
      window.orderOut(nil)
    }
    var target: MarkdownEditorCommandTarget?
    func composer() -> MacMarkdownComposerView {
      MacMarkdownComposerView(
        draft: .constant(draft), store: store, initialSplitPreviewPresented: false,
        onCommandTargetReady: { target = $0 })
    }
    let start = ContinuousClock.now
    let view = composer()
    let constructed = ContinuousClock.now
    let host = NSHostingView(
      rootView: view.environmentObject(router).defaultAppStorage(defaults)
        .frame(width: 1100, height: 800))
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    host.layoutSubtreeIfNeeded()
    let deadline = start.advanced(by: .seconds(30))
    while target?.coordinator?.textView == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    let coordinator = try XCTUnwrap(target?.coordinator)
    let editor = try XCTUnwrap(coordinator.textView)
    let ready = ContinuousClock.now
    XCTAssertTrue(editor.isEditable)
    let offset = coordinator.bodyUTF16Offset
    let insertStart = ContinuousClock.now
    editor.insertText("新🌲", replacementRange: NSRange(location: offset, length: 0))
    let inserted = ContinuousClock.now
    let expected = "新🌲" + body
    XCTAssertEqual((editor.string as NSString).substring(from: offset), expected)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, expected)
    await coordinator.waitForPendingBindingFlush()
    XCTAssertEqual((editor.string as NSString).substring(from: offset), expected)
    XCTAssertEqual(store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown, expected)
    if measure {
      let repeated = ContinuousClock.now
      for _ in 0..<30 { withExtendedLifetime(composer()) {} }
      let rebuild = repeated.duration(to: .now)
      print(
        "First mount utf16=\(body.utf16.count) construct=\(start.duration(to: constructed))"
          + " ready=\(start.duration(to: ready)) insert=\(insertStart.duration(to: inserted))"
          + " rebuild30=\(rebuild)")
    }

    // Exercise a return to identical text, when equality cannot stop at
    // the first differing scalar. AppKit may vend a bridged NSString.
    let insertion = "e\u{301}🚀"
    let end = (editor.string as NSString).length
    editor.insertText(insertion, replacementRange: NSRange(location: end, length: 0))
    let live = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    XCTAssertTrue(live.utf16.elementsEqual((expected + insertion).utf16))
    XCTAssertTrue(live.isContiguousUTF8)
    editor.insertText("", replacementRange: NSRange(location: end, length: insertion.utf16.count))
    await coordinator.waitForPendingBindingFlush()
    let restored = store.draftBodyEditorBuffer(for: draft.id).bodyMarkdown
    XCTAssertTrue(restored.utf16.elementsEqual(expected.utf16))
    XCTAssertTrue(restored.isContiguousUTF8)
    XCTAssertTrue(coordinator.text.isContiguousUTF8)
    XCTAssertTrue(coordinator.text.utf16.elementsEqual(editor.string.utf16))
  }

  @MainActor
  func testStatisticsStatePublishesOnlyDistinctSnapshots() {
    let state = MarkdownComposerStatisticsState()
    var publicationCount = 0
    let cancellable = state.objectWillChange.sink {
      publicationCount += 1
    }

    XCTAssertTrue(state.isPending)
    state.update(.empty)
    XCTAssertFalse(state.isPending)
    XCTAssertEqual(publicationCount, 1)
    state.update(.empty)
    XCTAssertEqual(publicationCount, 1)

    let updated = MarkdownEditorStatistics.make(for: "正文 words")
    state.update(updated)
    XCTAssertEqual(state.value, updated)
    XCTAssertEqual(publicationCount, 2)

    state.update(updated)
    XCTAssertEqual(publicationCount, 2)
    state.reset()
    XCTAssertTrue(state.isPending)
    XCTAssertEqual(publicationCount, 3)
    state.reset()
    XCTAssertEqual(publicationCount, 3)
    withExtendedLifetime(cancellable) {}
  }

  func testAIAvailabilitySnapshotUsesOneBoundedContextProjection() {
    let draftID = UUID()
    let draft = ArticleDraft(
      id: draftID,
      siteProfileID: UUID(),
      title: "标题",
      summary: "摘要",
      bodyMarkdown: String(repeating: "正文内容\n", count: 20_000)
    )
    let snapshot = MarkdownComposerAIAvailabilitySnapshot(
      draft: draft,
      selectedText: "选中的正文",
      isAIEnabled: true,
      activeAction: nil,
      isAIActionRunning: false
    )

    XCTAssertEqual(snapshot.draftID, draftID)
    XCTAssertTrue(snapshot.hasSelectedText)
    XCTAssertTrue(snapshot.hasBodyText)
    XCTAssertTrue(snapshot.hasArticleSeedText)
    XCTAssertTrue(snapshot.isAIEnabled)
    XCTAssertNil(snapshot.activeAction)
    XCTAssertFalse(snapshot.isAIActionRunning)
    XCTAssertTrue(snapshot.selectionAvailability(for: .rewriteSelection).isEnabled)
    XCTAssertTrue(snapshot.articleAvailability(for: .suggestTitles).isEnabled)
  }

  func testAIAvailabilitySnapshotPreservesActiveActionAndRunningFallback() {
    let draft = ArticleDraft(
      siteProfileID: UUID(),
      title: "标题",
      bodyMarkdown: "正文"
    )
    let activeSnapshot = MarkdownComposerAIAvailabilitySnapshot(
      draft: draft,
      selectedText: "选区",
      isAIEnabled: true,
      activeAction: .rewriteSelection,
      isAIActionRunning: false
    )
    XCTAssertEqual(activeSnapshot.activeAction, .rewriteSelection)
    XCTAssertEqual(
      activeSnapshot.selectionAvailability(for: .rewriteSelection).unavailableReason,
      "AI 正在处理"
    )
    XCTAssertEqual(
      activeSnapshot.articleAvailability(for: .suggestTitles).unavailableReason,
      "AI 正在处理"
    )

    let runningSnapshot = MarkdownComposerAIAvailabilitySnapshot(
      draft: draft,
      selectedText: "选区",
      isAIEnabled: true,
      activeAction: nil,
      isAIActionRunning: true
    )
    XCTAssertNil(runningSnapshot.activeAction)
    XCTAssertEqual(
      runningSnapshot.selectionAvailability(for: .rewriteSelection).unavailableReason,
      "AI 正在处理"
    )
    XCTAssertEqual(
      runningSnapshot.articleAvailability(for: .suggestTitles).unavailableReason,
      "AI 正在处理"
    )
  }

  func testAIAvailabilitySnapshotUsesLiveEditorBodyInsteadOfPersistedDraftBody() {
    let draft = ArticleDraft(siteProfileID: UUID(), title: "", bodyMarkdown: "")
    let snapshot = MarkdownComposerAIAvailabilitySnapshot(
      draft: draft,
      bodyMarkdown: "尚未刷新到 draft 的实时正文",
      selectedText: "",
      isAIEnabled: true,
      activeAction: nil,
      isAIActionRunning: false
    )

    XCTAssertTrue(snapshot.hasBodyText)
    XCTAssertTrue(snapshot.articleAvailability(for: .draftArticleFAQ).isEnabled)
  }

  @MainActor
  func testKnowledgeQueryCoordinatorPreservesSnapshotUntilIdleRefresh() async throws {
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("knowledge-query-coordinator-" + UUID().uuidString + ".json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: fileURL), keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment())
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = "初始标题"
    let initialBuffer = store.draftBodyEditorBuffer(for: draft.id)
    _ = store.stageDraftBody(
      "初始正文",
      for: draft.id,
      baseRevision: initialBuffer.revision,
      replacingBaseBody: initialBuffer.bodyMarkdown,
      notifyEditorObservers: false
    )
    let clock = ManualClock()
    let coordinator = KnowledgeContextQueryRefreshCoordinator(
      draft: draft,
      store: store,
      debounceDuration: .milliseconds(60),
      clock: clock
    )
    await clock.waitForSleepCount(1)
    clock.advance(by: .milliseconds(60))
    await coordinator.waitUntilIdle()
    XCTAssertTrue(coordinator.query.contains("初始正文"))
    let initialQuery = coordinator.query
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    _ = store.stageDraftBody(
      "停止输入后才应出现的新正文",
      for: draft.id,
      baseRevision: buffer.revision,
      replacingBaseBody: buffer.bodyMarkdown,
      notifyEditorObservers: false
    )

    await clock.waitForSleepCount(2)
    clock.advance(by: .milliseconds(59))
    XCTAssertEqual(coordinator.query, initialQuery)

    clock.advance(by: .milliseconds(1))
    await coordinator.waitUntilIdle()
    XCTAssertTrue(coordinator.query.contains("新正文"))
  }

  func testSSGDerivedDataKeyUsesRevisionForConstantSizeBodyIdentity() {
    let draftID = UUID()
    let profileID = UUID()
    let base = MarkdownComposerSSGDerivedDataKey(
      bodyRevision: 7,
      draftID: draftID,
      siteProfileID: profileID,
      title: "Title",
      slug: "title",
      customSnippets: []
    )
    let same = MarkdownComposerSSGDerivedDataKey(
      bodyRevision: 7,
      draftID: draftID,
      siteProfileID: profileID,
      title: "Title",
      slug: "title",
      customSnippets: []
    )
    let changedBody = MarkdownComposerSSGDerivedDataKey(
      bodyRevision: 8,
      draftID: draftID,
      siteProfileID: profileID,
      title: "Title",
      slug: "title",
      customSnippets: []
    )

    XCTAssertEqual(base, same)
    XCTAssertNotEqual(base, changedBody)
  }

  func testScrollSyncPositionNormalizesAnchorAndProgressFallback() {
    XCTAssertEqual(
      MarkdownScrollSyncPosition(sourceLine: 45, progress: 1.4),
      MarkdownScrollSyncPosition(sourceLine: 45, progress: 1)
    )
    XCTAssertEqual(
      MarkdownScrollSyncPosition(sourceLine: 0, progress: -.infinity),
      MarkdownScrollSyncPosition(sourceLine: nil, progress: 0)
    )
  }

  func testScrollProgressCoalescerDeliversOnlyLatestProgressPerIdleBurst() {
    var coalescer = MarkdownScrollProgressCoalescer()

    XCTAssertTrue(coalescer.receive(0.10))
    XCTAssertTrue(coalescer.receive(0.35))
    XCTAssertTrue(coalescer.receive(0.80))
    XCTAssertEqual(coalescer.deliverLatest(), 0.80)
    XCTAssertNil(coalescer.deliverLatest())

    XCTAssertFalse(coalescer.receive(0.8005))
    XCTAssertNil(coalescer.deliverLatest())
    XCTAssertTrue(coalescer.receive(0.82))
    XCTAssertEqual(coalescer.deliverLatest(), 0.82)
  }

  func testScrollProgressCoalescerClampsInvalidValuesAndPreservesLastValue() {
    var coalescer = MarkdownScrollProgressCoalescer()

    XCTAssertTrue(coalescer.receive(.infinity))
    XCTAssertEqual(coalescer.deliverLatest(), 0)
    XCTAssertFalse(coalescer.receive(-1))
    XCTAssertNil(coalescer.deliverLatest())
    XCTAssertTrue(coalescer.receive(2))
    XCTAssertEqual(coalescer.deliverLatest(), 1)
  }
}

@MainActor
final class MarkdownEditorStatusBarPresentationTests: XCTestCase {
  func testVisibleStatisticsShowCountOrGoalProgress() {
    XCTAssertEqual(
      MarkdownEditorStatusBarPresentation.writingProgressSummary(
        writingUnitCount: 640, targetWordCount: 0
      ),
      String(format: String(localized: "%lld 字/词"), locale: .current, Int64(640))
    )
    for (count, target, percent) in [(640, 800, 80), (960, 800, 120), (0, 800, 0)] {
      XCTAssertEqual(
        MarkdownEditorStatusBarPresentation.writingProgressSummary(
          writingUnitCount: count, targetWordCount: target
        ),
        String(
          format: String(localized: "%lld / %lld 字/词 · %lld%%"), locale: .current,
          Int64(count), Int64(target), Int64(percent)
        )
      )
    }
  }

  func testDiagnosticTitleDoesNotUnderreportMoreThan99Issues() {
    XCTAssertEqual(
      MarkdownEditorStatusBarPresentation.diagnosticsTitle(count: 125),
      String(format: String(localized: "%lld 项正文问题"), locale: .current, Int64(125))
    )
  }

  func testStatisticsKeepsWritingUnitsAndReadingTimeTogether() {
    XCTAssertEqual(
      MarkdownEditorStatusBarPresentation.statisticsSummary(
        writingUnitCount: 1_284, readingMinutes: 4
      ),
      String(
        format: String(localized: "%1$lld 字/词 · 约 %2$lld 分钟"),
        locale: .current, Int64(1_284), Int64(4)
      )
    )
  }
}

@MainActor
final class MarkdownDuplicateTitleRemovalAdmissionTests: XCTestCase {
  func testAdmissionRejectsOtherDraftConcurrentBodyMetadataAndFrontMatterChanges() {
    let draftID = UUID()
    let snapshot = MarkdownDuplicateTitleRemovalSnapshot(
      requestID: UUID(), draftID: draftID, metadataRevision: 3, bodyRevision: 7)
    let buffer = DraftBodyEditorBuffer(
      draftID: draftID, bodyMarkdown: "# Title\nBody", revision: 7, isDirty: true)
    func admits(
      draft: UUID = draftID, metadata: UInt64 = 3, stored: UInt64? = 3,
      body: DraftBodyEditorBuffer = buffer, conflict: Bool = false
    ) -> Bool {
      snapshot.admits(
        draftID: draft, metadataRevision: metadata, storedMetadataRevision: stored, buffer: body,
        expectedBody: "# Title\nBody", hasFrontMatterConflict: conflict)
    }
    XCTAssertTrue(admits())
    XCTAssertFalse(admits(draft: UUID()))
    XCTAssertFalse(admits(metadata: 4))
    XCTAssertFalse(admits(stored: 4))
    XCTAssertFalse(admits(stored: nil))
    XCTAssertFalse(admits(conflict: true))
    var changedBuffer = buffer
    changedBuffer.revision += 1
    XCTAssertFalse(admits(body: changedBuffer))
    changedBuffer = buffer
    changedBuffer.bodyMarkdown += " typed"
    XCTAssertFalse(admits(body: changedBuffer))
    changedBuffer = buffer
    changedBuffer.draftID = UUID()
    XCTAssertFalse(admits(body: changedBuffer))
  }
}

extension MarkdownComposerPerformanceTests {
  @MainActor
  func testCompletionArticleCatalogReusesDestinationsAndTracksRoutingAndDocumentChanges() throws {
    let catalog = MarkdownCompletionArticleCatalog()
    var profile = SiteProfile(name: "Site", markdownPathPattern: "content/posts/{slug}.md")
    let current = ArticleDraft(siteProfileID: profile.id, title: "Current", slug: "current")
    var target = ArticleDraft(siteProfileID: profile.id, title: "Target", slug: "target")
    let drafts = [current, target]
    let first = catalog.articles(among: drafts, currentDraft: current, profile: profile)
    for _ in 0..<10 {
      XCTAssertEqual(
        catalog.articles(among: drafts, currentDraft: current, profile: profile), first)
    }
    XCTAssertEqual(catalog.destinationBuildCount, 1)
    target.permalink = "/changed/"
    XCTAssertEqual(
      catalog.articles(among: [current, target], currentDraft: current, profile: profile)
        .first?.destination, "/changed/")
    XCTAssertEqual(catalog.destinationBuildCount, 2)
    profile.contentRoot = "other"
    _ = catalog.articles(among: [current, target], currentDraft: current, profile: profile)
    XCTAssertEqual(catalog.destinationBuildCount, 3)
    let switched = catalog.articles(
      among: [current, target], currentDraft: target, profile: profile)
    XCTAssertEqual(switched.map(\.id), [current.id])
    XCTAssertEqual(catalog.destinationBuildCount, 4)
    XCTAssertTrue(catalog.articles(among: [], currentDraft: target, profile: profile).isEmpty)
  }
}
