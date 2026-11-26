import AppKit
import Foundation
import Network
import PublishingAICore
import PublishingCoreSupport
import PublishingTestSupport
import PublishingWorkbenchCore
import SwiftUI
import WebKit
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

final class RSSDraftInsertionTargetTests: XCTestCase {
  @MainActor
  func testCapturedTargetWritesOriginalDraftAfterSelectionChanges() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let original = try makeDraft(named: "原文章", body: "原始正文", in: store)
    store.updateActiveEditorSelection(
      draftID: original.id,
      selectedRange: NSRange(location: 0, length: 0),
      selectedText: "",
      bodyUTF16Count: original.bodyMarkdown.utf16.count
    )
    let target = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(in: store)
    )
    let laterSelection = try makeDraft(named: "后来选择的文章", body: "不要写这里", in: store)

    XCTAssertTrue(
      KnowledgeArticleInsertionService.insertRSSReference(
        article: article(),
        summary: "安全摘要",
        excerpt: "可核对摘录",
        citation: nil,
        targeting: target,
        into: store
      )
    )

    XCTAssertEqual(store.selectedDraftID, laterSelection.id)
    XCTAssertTrue(draft(original.id, in: store).bodyMarkdown.hasPrefix("### 目标写入测试"))
    XCTAssertTrue(draft(original.id, in: store).bodyMarkdown.contains("安全摘要"))
    XCTAssertFalse(draft(laterSelection.id, in: store).bodyMarkdown.contains("安全摘要"))
  }

  @MainActor
  func testCapturedTargetRejectsOriginalDraftChangedWhileAwaiting() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let original = try makeDraft(named: "原文章", body: "原始正文", in: store)
    let target = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(in: store)
    )
    var changed = draft(original.id, in: store)
    changed.bodyMarkdown = "另一窗口的新正文"
    store.updateDraft(changed)
    XCTAssertNotEqual(store.draftBodyEditorBuffer(for: original.id).revision, target.bodyRevision)

    XCTAssertFalse(
      KnowledgeArticleInsertionService.insertRSSReference(
        article: article(),
        summary: "不应写入",
        excerpt: "不应写入",
        citation: nil,
        targeting: target,
        into: store
      )
    )
    XCTAssertEqual(draft(original.id, in: store).bodyMarkdown, "另一窗口的新正文")
  }

  @MainActor
  func testCapturedTargetRejectsDeletedOriginalWithoutWritingCurrentDraft() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let original = try makeDraft(named: "原文章", body: "原始正文", in: store)
    let target = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(in: store)
    )
    let laterSelection = try makeDraft(named: "保留文章", body: "保持不变", in: store)
    store.deleteDraft(id: original.id)

    XCTAssertFalse(
      KnowledgeArticleInsertionService.insertRSSReference(
        article: article(),
        summary: "不应写入",
        excerpt: "不应写入",
        citation: nil,
        targeting: target,
        into: store
      )
    )
    XCTAssertEqual(store.selectedDraftID, laterSelection.id)
    XCTAssertEqual(draft(laterSelection.id, in: store).bodyMarkdown, "保持不变")
  }

  @MainActor
  func testCapturedTargetRejectsSiteProfileMismatchWithoutWriting() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let original = try makeDraft(named: "原文章", body: "原始正文", in: store)
    let captured = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(in: store)
    )
    let mismatchedTarget = RSSDraftInsertionTarget(
      draftID: captured.draftID,
      siteProfileID: UUID(),
      bodyMarkdown: captured.bodyMarkdown,
      bodyRevision: captured.bodyRevision,
      selectionRange: captured.selectionRange
    )

    XCTAssertFalse(
      KnowledgeArticleInsertionService.insertRSSReference(
        article: article(),
        summary: "不应写入",
        excerpt: "不应写入",
        citation: nil,
        targeting: mismatchedTarget,
        into: store
      )
    )
    XCTAssertEqual(draft(original.id, in: store).bodyMarkdown, "原始正文")
  }

  @MainActor
  func testNewGeneralDraftTargetRemainsFixedAfterAnotherSelection() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    store.createGeneralDraft()
    let inspiration = try XCTUnwrap(store.selectedDraft)
    let target = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(in: store)
    )
    let laterSelection = try makeDraft(named: "后来文章", body: "不要写这里", in: store)

    XCTAssertEqual(target.draftID, inspiration.id)
    XCTAssertTrue(
      KnowledgeArticleInsertionService.insertRSSReference(
        article: article(),
        summary: "灵感摘要",
        excerpt: "灵感摘录",
        citation: nil,
        appendingFootnote: true,
        targeting: target,
        into: store
      )
    )

    XCTAssertTrue(draft(inspiration.id, in: store).bodyMarkdown.contains("灵感摘要"))
    XCTAssertFalse(draft(laterSelection.id, in: store).bodyMarkdown.contains("灵感摘要"))
  }

  @MainActor
  func testExplicitWindowTargetDoesNotFollowSharedSelectionOrLeaveReader() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let windowDraft = try makeDraft(named: "Window", body: "Window body", in: store)
    let otherDraft = try makeDraft(named: "Other", body: "Other body", in: store)
    store.selectSection(.rss)
    let target = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(
        in: store, draftID: windowDraft.id
      ))
    XCTAssertEqual(target.draftID, windowDraft.id)
    XCTAssertTrue(
      KnowledgeArticleInsertionService.insertRSSContent(
        article: article(), highlight: nil, style: .blockquote,
        targeting: target, into: store, returnsToWriting: false
      ))
    XCTAssertEqual(store.selectedDraftID, otherDraft.id)
    XCTAssertEqual(store.selectedSection, .rss)
    XCTAssertEqual(draft(otherDraft.id, in: store).bodyMarkdown, "Other body")
    XCTAssertTrue(
      draft(windowDraft.id, in: store).bodyMarkdown.contains(
        "https://example.com/targeted-rss-reference"))
  }

  @MainActor
  func testMissingExplicitWindowTargetNeverFallsBackOrCreatesDraft() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let other = try makeDraft(named: "Other", body: "Other body", in: store)
    let before = store.drafts.count
    XCTAssertNil(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(
        in: store, draftID: UUID()
      ))
    XCTAssertEqual(store.drafts.count, before)
    XCTAssertEqual(store.selectedDraftID, other.id)
    XCTAssertEqual(draft(other.id, in: store).bodyMarkdown, "Other body")
  }

  @MainActor
  func testExplicitReaderTargetNeverReplacesAnotherWindowsSelectionInSameDraft() throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let original = try makeDraft(named: "Shared", body: "Keep this entire paragraph", in: store)
    store.updateActiveEditorSelection(
      draftID: original.id,
      selectedRange: NSRange(location: 0, length: original.bodyMarkdown.utf16.count),
      selectedText: original.bodyMarkdown,
      bodyUTF16Count: original.bodyMarkdown.utf16.count
    )
    let target = try XCTUnwrap(
      KnowledgeArticleInsertionService.captureRSSDraftInsertionTarget(
        in: store, draftID: original.id
      ))
    XCTAssertNil(target.selectionRange)
    store.selectSection(.rss)
    XCTAssertTrue(
      KnowledgeArticleInsertionService.insertRSSContent(
        article: article(), highlight: nil, style: .blockquote,
        targeting: target, into: store, returnsToWriting: false
      ))
    XCTAssertTrue(draft(original.id, in: store).bodyMarkdown.hasPrefix(original.bodyMarkdown))
    XCTAssertEqual(store.selectedSection, .rss)
  }

  @MainActor
  func testLibraryAndRSSInspectorsRenderAtNarrowWidths() async throws {
    let fixture = try makeStore()
    defer { try? FileManager.default.removeItem(at: fixture.rootURL) }
    let store = fixture.store
    let draft = try makeDraft(named: "阅读札记", body: "保留的草稿正文", in: store)
    let feed = RSSFeed(title: "写作与阅读", url: URL(string: "https://example.com/feed.xml")!)
    let article = RSSArticle(
      id: "inspector-snapshot", feedID: feed.id, title: "阅读札记：从资料到写作",
      link: URL(string: "https://example.com/reading"),
      contentHTML: "<p>值得记录的文字。</p><a href='/guide'>阅读指南</a>", tags: ["阅读"]
    )
    let rssURL = fixture.rootURL.appendingPathComponent("reader.sqlite")
    let database = try RSSReaderDatabase(fileURL: rssURL)
    try database.upsertFeed(feed)
    try database.upsertArticles([article])
    let rss = RSSReaderStore(fileURL: rssURL)
    _ = try rss.saveHighlight(articleID: article.id, text: "值得记录的文字。")
    let presentation = RSSReaderPresentationState()
    presentation.selectedArticleID = article.id
    presentation.selectedReaderText = "值得记录的文字。"

    let service = KnowledgeLibraryService(
      rootURL: fixture.rootURL.appendingPathComponent("library"))
    let note = try service.createNote(KnowledgeNote(title: "阅读笔记", markdown: "第一段：记录阅读的思考。"))
    let document = try XCTUnwrap(try service.document(id: note.id))
    _ = try service.saveAnnotation(
      KnowledgeAnnotation(
        documentID: document.id, revisionID: document.currentRevisionID, locator: "段落 1",
        highlightedText: "记录阅读的思考", note: "写作时可复用的观点"
      ))
    let knowledge = KnowledgeStore(service: service)
    await knowledge.reload(selecting: document.id)
    knowledge.selectDocument(document.id)
    for width in [280.0, 320.0] {
      let rootView = HStack(spacing: 0) {
        RSSReaderInspectorPanel(
          rssStore: rss, presentation: presentation, workbenchStore: store,
          selectedDraftID: draft.id, onOpenDraft: { _ in }, onOpenDocument: { _ in }
        ).frame(width: width)
        Divider()
        KnowledgeLibraryInspectorPanel(
          store: store, knowledge: knowledge, document: document, activeSearchResult: nil,
          onEditMetadata: {}, onAddAnnotation: {}, onAnnotateSearchHit: {},
          onEditAnnotation: { _ in }, onDeleteAnnotation: { _ in },
          onOpenSourceHistory: {}, onReportContentIssue: {}
        ).frame(width: width)
      }
      .frame(width: width * 2 + 1, height: 960)
      .background(WorkbenchSurface.inspector)
      .environment(\.workspaceWindowIsKey, true)
      .environment(\.colorScheme, width == 280 ? .dark : .light)
      let host = NSHostingView(rootView: rootView)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width * 2 + 1, height: 960),
        styleMask: [.borderless], backing: .buffered, defer: false
      )
      window.appearance = NSAppearance(named: width == 280 ? .darkAqua : .aqua)
      window.isReleasedWhenClosed = false
      window.contentView = host
      window.layoutIfNeeded()
      for _ in 0..<15 {
        try await Task.sleep(for: .milliseconds(100))
        window.displayIfNeeded()
        host.displayIfNeeded()
      }
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      XCTAssertGreaterThan(png.count, 10_000)
      if let output = ProcessInfo.processInfo.environment["INSPECTOR_SNAPSHOT_DIRECTORY"] {
        try png.write(
          to: URL(fileURLWithPath: output).appendingPathComponent("inspector-\(Int(width)).png"))
      }
      window.close()
    }
  }

  @MainActor
  func testRSSEcosystemCoordinatorAndExternalSubscriptionImport() async throws {
    let containerURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSDigestContainer-\(UUID().uuidString)", isDirectory: true)
    XCTAssertNil(
      WorkbenchLaunchCoordinator.sharedDigestOutputURL(
        isSharedInboxEnabled: false,
        appGroupContainerURL: { containerURL }
      )
    )
    XCTAssertNil(
      WorkbenchLaunchCoordinator.sharedDigestOutputURL(
        isSharedInboxEnabled: true,
        appGroupContainerURL: { nil }
      )
    )
    XCTAssertEqual(
      WorkbenchLaunchCoordinator.sharedDigestOutputURL(
        isSharedInboxEnabled: true,
        appGroupContainerURL: { containerURL }
      ),
      containerURL
        .appendingPathComponent("RSSReader", isDirectory: true)
        .appendingPathComponent("unread_digest.json", isDirectory: false)
    )

    let isolated = try makeIsolatedWorkbenchFixture()
    defer {
      ExternalKnowledgeImportCoordinator.shared.setRSSReaderStore(nil)
    }
    addTeardownBlock { @MainActor in
      _ = isolated.store.flushPendingChanges()
      isolated.tearDown()
    }

    let rssStore = RSSReaderStore(
      fileURL: isolated.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: isolated.defaults
    )
    var receivedEvents: [[RSSImportantArticleNotificationEvent]] = []
    let digestURL = isolated.rootURL.appendingPathComponent("digest.json")
    isolated.coordinator.configureRSSEcosystem(
      for: rssStore,
      sharedDigestURL: digestURL,
      isSharedInboxEnabled: true,
      notificationHandler: { events in
        receivedEvents.append(events)
      }
    )
    XCTAssertTrue(receivedEvents.isEmpty)

    // Exercise default notificationHandler path with shared inbox disabled.
    isolated.coordinator.configureRSSEcosystem(
      for: rssStore,
      sharedDigestURL: digestURL,
      isSharedInboxEnabled: false,
      notificationHandler: nil
    )

    let shortcutWindowID = UUID()
    var enqueuedShortcuts: [WorkbenchShortcutRequest] = []
    WorkbenchShortcutCoordinator.shared.register(
      windowID: shortcutWindowID,
      isKeyWindow: true
    ) { request in
      enqueuedShortcuts.append(request)
    }
    defer { WorkbenchShortcutCoordinator.shared.unregister(windowID: shortcutWindowID) }

    let emptyContainer = isolated.rootURL.appendingPathComponent("AppGroup", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyContainer, withIntermediateDirectories: true)
    let importer = ExternalKnowledgeImportCoordinator(
      isSharedInboxEnabled: true,
      inboxContainerURL: { emptyContainer },
      rssVisibilityDefaults: isolated.defaults
    )
    let ftpURL = try XCTUnwrap(URL(string: "ftp://example.com/feed.xml"))
    do {
      _ = try await importer.importRSSSubscriptionURL(ftpURL)
      XCTFail("Expected invalidWebURL error for ftp URL")
    } catch {
      XCTAssertFalse(error.localizedDescription.isEmpty)
    }

    let validFeedURL = try XCTUnwrap(URL(string: "https://example.com/ext-import.xml"))
    do {
      _ = try await importer.importRSSSubscriptionURL(validFeedURL)
      XCTFail("Expected dataRootUnavailable error before rssStore is set")
    } catch {
      XCTAssertFalse(error.localizedDescription.isEmpty)
    }

    importer.install(store: isolated.store, rssStore: rssStore)
    isolated.defaults.set(true, forKey: WorkspaceModuleVisibility.rssEnabledKey)
    isolated.store.selectSection(.writing)
    let resultMessage = try await importer.importRSSSubscriptionURL(validFeedURL)
    XCTAssertEqual(resultMessage, "已添加 RSS 订阅。")
    XCTAssertEqual(isolated.store.selectedSection, .rss)
    XCTAssertEqual(rssStore.feeds.count, 1)
    let addedFeedID = try XCTUnwrap(rssStore.feeds.first?.id)
    XCTAssertTrue(
      enqueuedShortcuts.contains(.openRSSArticle(articleID: nil, feedID: addedFeedID))
    )

    isolated.defaults.set(false, forKey: WorkspaceModuleVisibility.rssEnabledKey)
    isolated.store.selectSection(.writing)
    let hiddenFeedURL = try XCTUnwrap(URL(string: "https://example.com/ext-hidden.xml"))
    _ = try await importer.importRSSSubscriptionURL(hiddenFeedURL)
    XCTAssertEqual(isolated.store.selectedSection, .writing)
    if let drainTask = importer.drainTask {
      await drainTask.value
    }
  }

  @MainActor
  func testRSSDigestComposerMatchingHeadersAndDraftCreationUI() async throws {
    for mode in RSSDigestSourceSelectionMode.allCases {
      XCTAssertEqual(mode.id, mode.rawValue)
      XCTAssertFalse(mode.title.isEmpty)
    }

    let isolated = try makeIsolatedWorkbenchFixture()
    addTeardownBlock { @MainActor in
      _ = isolated.store.flushPendingChanges()
      isolated.tearDown()
    }

    let rssStore = RSSReaderStore(
      fileURL: isolated.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: isolated.defaults
    )
    let feedID = try rssStore.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/digest.xml")),
      title: "日报源"
    )
    let now = Date()
    let database = try RSSReaderDatabase(fileURL: isolated.rssFileURL)
    try database.upsertArticles([
      RSSArticle(
        id: "digest-recent-unread",
        feedID: feedID,
        title: "近期未读架构文章",
        link: URL(string: "https://example.com/1"),
        publishedAt: now.addingTimeInterval(-3600),
        contentHTML: "<p>近期未读内容摘要。</p>",
        fetchedAt: now.addingTimeInterval(-3600),
        tags: ["Swift"]
      ),
      RSSArticle(
        id: "digest-recent-starred",
        feedID: feedID,
        title: "近期稍后阅读文章",
        link: URL(string: "https://example.com/2"),
        publishedAt: now.addingTimeInterval(-86_400),
        contentHTML: "<p>标星内容摘要。</p>",
        fetchedAt: now.addingTimeInterval(-86_400),
        readAt: now,
        isStarred: true,
        tags: ["macOS"]
      ),
      RSSArticle(
        id: "digest-old-unread",
        feedID: feedID,
        title: "历史未读文章",
        link: URL(string: "https://example.com/3"),
        publishedAt: now.addingTimeInterval(-20 * 86_400),
        contentHTML: "<p>历史文章正文。</p>",
        fetchedAt: now.addingTimeInterval(-20 * 86_400)
      ),
    ])
    let loadedRSS = RSSReaderStore(
      fileURL: isolated.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: isolated.defaults
    )

    XCTAssertEqual(
      RSSDigestComposerSheet.matchingHeaders(
        from: loadedRSS,
        mode: .recentSevenDays,
        selectedScope: .all,
        limit: 20,
        now: now
      ).count,
      2
    )
    XCTAssertEqual(
      RSSDigestComposerSheet.matchingHeaders(
        from: loadedRSS,
        mode: .starredOnly,
        selectedScope: .all,
        limit: 20,
        now: now
      ).map(\.id),
      ["digest-recent-starred"]
    )
    XCTAssertEqual(
      RSSDigestComposerSheet.matchingHeaders(
        from: loadedRSS,
        mode: .unreadOnly,
        selectedScope: .all,
        limit: 20,
        now: now
      ).count,
      2
    )
    XCTAssertEqual(
      RSSDigestComposerSheet.matchingHeaders(
        from: loadedRSS,
        mode: .selectedScope,
        selectedScope: .feed(feedID),
        limit: 20,
        now: now
      ).count,
      3
    )
    XCTAssertEqual(
      RSSDigestComposerSheet.matchingHeaders(
        from: loadedRSS,
        mode: .selectedScope,
        selectedScope: nil,
        limit: 1,
        now: now
      ).count,
      1
    )

    let sheetFixture = EditorAccessibilityFixture(
      RSSDigestComposerSheet(
        rssStore: loadedRSS,
        workbenchStore: isolated.store,
        selectedScope: .all
      ),
      width: 600,
      height: 580
    )
    defer { sheetFixture.tearDown() }

    try await sheetFixture.wait {
      sheetFixture.element(identifier: "rss-digest-generate") != nil
    }
    try sheetFixture.press(identifier: "rss-digest-use-ai")
    let initialDraftCount = isolated.store.drafts.count
    try sheetFixture.press(identifier: "rss-digest-generate")
    try await sheetFixture.wait(timeout: .seconds(5)) {
      isolated.store.drafts.count == initialDraftCount + 1
    }
    let generatedDraft = try XCTUnwrap(isolated.store.selectedDraft)
    XCTAssertTrue(generatedDraft.bodyMarkdown.contains("近期未读架构文章"))

    let cancelFixture = EditorAccessibilityFixture(
      RSSDigestComposerSheet(
        rssStore: loadedRSS,
        workbenchStore: isolated.store,
        selectedScope: .all
      ),
      width: 600,
      height: 580
    )
    defer { cancelFixture.tearDown() }
    try await cancelFixture.wait {
      cancelFixture.element(identifier: "rss-digest-cancel") != nil
    }
    try cancelFixture.press(identifier: "rss-digest-cancel")
  }

  @MainActor
  func testRSSInspectorRelatedContentAndMenuBarPeekUI() async throws {
    let originalLibraryKey = UserDefaults.standard.object(
      forKey: WorkspaceModuleVisibility.libraryEnabledKey
    )
    defer {
      if let originalLibraryKey {
        UserDefaults.standard.set(
          originalLibraryKey,
          forKey: WorkspaceModuleVisibility.libraryEnabledKey
        )
      } else {
        UserDefaults.standard.removeObject(forKey: WorkspaceModuleVisibility.libraryEnabledKey)
      }
    }
    UserDefaults.standard.set(true, forKey: WorkspaceModuleVisibility.libraryEnabledKey)

    let isolated = try makeIsolatedWorkbenchFixture()
    addTeardownBlock { @MainActor in
      _ = isolated.store.flushPendingChanges()
      isolated.tearDown()
    }

    let relatedDraft = try makeDraft(named: "Swift 并发实战指南", body: "并发设计笔记", in: isolated.store)
    let createdNote = await isolated.store.knowledge.createNote(
      KnowledgeNote(
        title: "Swift Actor 笔记",
        tags: ["Swift"],
        sourceURL: URL(string: "https://example.com/swift-post"),
        markdown: "讨论 Swift 并发执行模型。"
      )
    )
    let noteDocument = try XCTUnwrap(createdNote)

    let rssStore = RSSReaderStore(
      fileURL: isolated.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: isolated.defaults
    )
    let feedID = try rssStore.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/swift.xml")),
      title: "Swift 周刊"
    )
    let article = RSSArticle(
      id: "related-art-1",
      feedID: feedID,
      title: "Swift 并发架构精要",
      link: URL(string: "https://example.com/swift-post"),
      contentHTML: "<p>深入理解 Swift Actor 与 Sendable 语义。</p>",
      tags: ["Swift"]
    )
    let database = try RSSReaderDatabase(fileURL: isolated.rssFileURL)
    try database.upsertArticles([article])
    let loadedRSS = RSSReaderStore(
      fileURL: isolated.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: isolated.defaults
    )
    let header = try XCTUnwrap(loadedRSS.articleHeader(id: article.id))

    var openedDraftIDs: [UUID] = []
    var openedDocIDs: [UUID] = []
    let relatedView = Form {
      RSSInspectorRelatedContent(
        article: header,
        loadedArticle: article,
        feedTitle: "Swift 周刊",
        highlights: [RSSArticleHighlight(articleID: article.id, text: "Sendable 语义")],
        knowledge: isolated.store.knowledge,
        publishing: isolated.store.publishing,
        store: isolated.store,
        onOpenDraft: { openedDraftIDs.append($0) },
        onOpenDocument: { openedDocIDs.append($0) }
      )
    }
    let relatedFixture = EditorAccessibilityFixture(relatedView, width: 380, height: 560)
    defer { relatedFixture.tearDown() }

    let relatedDraftID = relatedDraft.id.uuidString
    try await relatedFixture.wait {
      relatedFixture.element(identifier: "rss-inspector-related-draft-\(relatedDraftID)") != nil
        && relatedFixture.element(
          identifier: "rss-inspector-related-doc-\(noteDocument.id.uuidString)"
        ) != nil
    }
    try relatedFixture.press(
      identifier: "rss-inspector-related-draft-\(relatedDraftID)"
    )
    try relatedFixture.press(
      identifier: "rss-inspector-related-doc-\(noteDocument.id.uuidString)"
    )
    XCTAssertEqual(openedDraftIDs, [relatedDraft.id])
    XCTAssertEqual(openedDocIDs, [noteDocument.id])

    try relatedFixture.press(identifier: "rss-inspector-sync-knowledge-note")
    try await relatedFixture.wait(timeout: .seconds(5)) {
      relatedFixture.element(identifier: "rss-inspector-open-synced-note") != nil
    }
    try relatedFixture.press(identifier: "rss-inspector-open-synced-note")
    XCTAssertEqual(openedDocIDs.count, 2)

    // MenuBarPeek unavailable state
    var unavailableOpenCount = 0
    let unavailableFixture = EditorAccessibilityFixture(
      RSSMenuBarPeekView(
        rssStore: nil,
        openWorkbench: { unavailableOpenCount += 1 },
        enqueueShortcut: { _ in }
      ),
      width: 340,
      height: 220
    )
    defer { unavailableFixture.tearDown() }
    XCTAssertNotNil(unavailableFixture.element(identifier: "rss-menu-bar-peek-unavailable"))
    try await unavailableFixture.wait {
      unavailableFixture.element(identifier: "rss-menu-bar-unavailable-open") != nil
    }
    try unavailableFixture.press(identifier: "rss-menu-bar-unavailable-open")
    XCTAssertEqual(unavailableOpenCount, 1)

    // MenuBarPeek populated state -> mark read -> empty state
    var menuOpenCount = 0
    var menuShortcuts: [WorkbenchShortcutRequest] = []
    let peekFixture = EditorAccessibilityFixture(
      RSSMenuBarPeekView(
        rssStore: loadedRSS,
        openWorkbench: { menuOpenCount += 1 },
        enqueueShortcut: { menuShortcuts.append($0) }
      ),
      width: 380,
      height: 440
    )
    defer { peekFixture.tearDown() }

    try await peekFixture.wait {
      peekFixture.element(identifier: "rss-menu-bar-item-\(article.id)") != nil
    }
    try peekFixture.press(identifier: "rss-menu-bar-item-\(article.id)")
    try peekFixture.press(identifier: "rss-menu-bar-open-rss")
    try peekFixture.press(identifier: "rss-menu-bar-open-workbench")
    try peekFixture.press(identifier: "rss-menu-bar-refresh")
    XCTAssertEqual(menuOpenCount, 3)
    XCTAssertEqual(
      menuShortcuts,
      [
        .openRSSArticle(articleID: article.id, feedID: feedID),
        .openRSSArticle(articleID: nil, feedID: nil),
      ]
    )

    try peekFixture.press(identifier: "rss-menu-bar-mark-read-\(article.id)")
    try await peekFixture.wait {
      loadedRSS.articleHeader(id: article.id)?.isRead == true
    }
    try await peekFixture.wait {
      peekFixture.elements().contains {
        $0.accessibilityLabel() == "暂无未读文章"
          || ($0.accessibilityValue() as? String) == "暂无未读文章"
      }
    }
  }

  @MainActor
  private struct IsolatedWorkbenchFixture {
    let rootURL: URL
    let rssFileURL: URL
    let defaults: UserDefaults
    let suiteName: String
    let store: WorkbenchStore
    let coordinator: WorkbenchLaunchCoordinator

    func tearDown() {
      defaults.removePersistentDomain(forName: suiteName)
      do {
        if FileManager.default.fileExists(atPath: rootURL.path) {
          try FileManager.default.removeItem(at: rootURL)
        }
      } catch {}
    }
  }

  @MainActor
  private func makeIsolatedWorkbenchFixture() throws -> IsolatedWorkbenchFixture {
    let rootURL = TestTemporaryDirectory.rootURL.appendingPathComponent(
      "RSSDraftEcosystem-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let suiteName = "RSSDraftEcosystem.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json")
    )
    let knowledge = KnowledgeLibraryService(rootURL: rootURL.appendingPathComponent("knowledge"))
    let attachments = ManagedAttachmentFileStore(
      rootDirectoryURL: rootURL.appendingPathComponent("attachments")
    )
    let rssURL = rootURL.appendingPathComponent("rss.sqlite")
    let backups = rootURL.appendingPathComponent("backups")
    let aiKeys = KeychainTokenStore.inMemoryAI()
    let store = WorkbenchStore(
      persistence: persistence,
      safeMode: true,
      knowledgeLibraryService: knowledge,
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: attachments,
      rssReaderFileURL: rssURL,
      workspaceBackupDirectoryURL: backups,
      keychainTokenStore: aiKeys,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeys,
        localFileURL: rootURL.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" }
    )
    let coordinator = WorkbenchLaunchCoordinator(
      persistence: persistence,
      knowledgeLibraryService: knowledge,
      rssReaderFileURL: rssURL,
      managedAttachmentFileStore: attachments,
      workspaceBackupDirectoryURL: backups,
      sessionRecovery: WorkbenchSessionRecovery(defaults: defaults)
    )
    return IsolatedWorkbenchFixture(
      rootURL: rootURL,
      rssFileURL: rssURL,
      defaults: defaults,
      suiteName: suiteName,
      store: store,
      coordinator: coordinator
    )
  }

  @MainActor
  private func makeStore() throws -> (store: WorkbenchStore, rootURL: URL) {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "RSSDraftInsertionTargetTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    return (
      WorkbenchStore(
        persistence: WorkbenchPersistence(
          fileURL: rootURL.appendingPathComponent("workbench.json")),
        keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
        deploymentTokenStore: .inMemoryDeployment()
      ),
      rootURL
    )
  }

  @MainActor
  private func makeDraft(named title: String, body: String, in store: WorkbenchStore) throws
    -> ArticleDraft
  {
    store.createDraft()
    var draft = try XCTUnwrap(store.selectedDraft)
    draft.title = title
    draft.bodyMarkdown = body
    store.updateDraft(draft)
    store.flushDraftBodyEditorBuffer(for: draft.id)
    return try XCTUnwrap(store.drafts.first(where: { $0.id == draft.id }))
  }

  @MainActor
  private func draft(_ id: UUID, in store: WorkbenchStore) -> ArticleDraft {
    store.drafts.first(where: { $0.id == id })!
  }

  private func article() -> RSSArticle {
    RSSArticle(
      id: "targeted-rss-reference",
      feedID: UUID(),
      title: "目标写入测试",
      link: URL(string: "https://example.com/targeted-rss-reference"),
      contentHTML: "<p>正文</p>"
    )
  }

  @MainActor
  func testRSSSidebarSheetsFoldersSmartViewsAndDeletion() async throws {
    let isolated = try makeIsolatedWorkbenchFixture()
    addTeardownBlock { @MainActor in
      _ = isolated.store.flushPendingChanges()
      isolated.tearDown()
    }

    let now = Date()
    let pinnedID = UUID()
    let pausedFolderID = UUID()
    let regularID = UUID()
    let failingID = UUID()

    let db = try RSSReaderDatabase(fileURL: isolated.rssFileURL)
    let pinnedFeed = RSSFeed(
      id: pinnedID,
      title: "Pinned 原名",
      url: try XCTUnwrap(URL(string: "https://pinned.example.com/rss.xml")),
      addedAt: now.addingTimeInterval(-300),
      folder: "工程",
      customTitle: "置顶 VIP",
      isPinned: true,
      isVIP: true,
      autoFullTextOverride: true,
      autoTranslateOverride: false,
      customRefreshIntervalMinutes: 30
    )
    let pausedFolderFeed = RSSFeed(
      id: pausedFolderID,
      title: "Folder Paused",
      url: try XCTUnwrap(URL(string: "https://folder.example.com/rss.xml")),
      addedAt: now.addingTimeInterval(-200),
      folder: "工程",
      isPaused: true
    )
    let regularFeedSeed = RSSFeed(
      id: regularID,
      title: "Regular Feed",
      url: try XCTUnwrap(URL(string: "https://regular.example.com/rss.xml")),
      addedAt: now.addingTimeInterval(-100)
    )
    let failingFeedSeed = RSSFeed(
      id: failingID,
      title: "Failing Feed",
      url: try XCTUnwrap(URL(string: "https://failing.example.com/rss.xml")),
      addedAt: now.addingTimeInterval(-50),
      lastError: "HTTP 503",
      refreshFailureCount: 2,
      nextRetryAt: now.addingTimeInterval(300)
    )
    for feed in [pinnedFeed, pausedFolderFeed, regularFeedSeed, failingFeedSeed] {
      try db.upsertFeed(feed)
    }
    try db.upsertArticles([
      RSSArticle(
        id: "sb-1",
        feedID: pausedFolderID,
        title: "文件夹文章",
        link: URL(string: "https://folder.example.com/1"),
        publishedAt: now,
        fetchedAt: now
      ),
      RSSArticle(
        id: "sb-2",
        feedID: regularID,
        title: "普通订阅文章",
        link: URL(string: "https://regular.example.com/2"),
        publishedAt: now.addingTimeInterval(-30),
        fetchedAt: now.addingTimeInterval(-30)
      ),
    ])

    let rssStore = RSSReaderStore(
      fileURL: isolated.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: isolated.defaults
    )
    let customView = RSSSmartView(name: "自定义精选", iconName: "sparkles", unreadOnly: true)
    try rssStore.upsertSmartView(customView)

    let presentation = RSSReaderPresentationState()
    presentation.selectedScope = .smartView(customView.id)

    let sidebarHost = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store
      ),
      width: 340,
      height: 640
    )
    defer { sidebarHost.tearDown() }
    try await sidebarHost.wait {
      sidebarHost.element(identifier: "rss-add-subscription") != nil
    }
    try sidebarHost.press(identifier: "rss-add-subscription")
    XCTAssertTrue(presentation.isAddSubscriptionPresented)
    presentation.isAddSubscriptionPresented = false

    // Exercise management menu, section smartView & feed context action helpers directly in view.
    let regularFeed = try XCTUnwrap(rssStore.feeds.first { $0.id == regularID })
    let failingFeed = try XCTUnwrap(rssStore.feeds.first { $0.id == failingID })
    var editedAddressCount = 0
    var editedSettingsCount = 0
    var createdSmartCount = 0
    var automationCount = 0
    var digestCount = 0
    let actionHarness = VStack(spacing: 4) {
      RSSFeedSidebar(
        store: rssStore,
        presentation: presentation,
        counts: presentation.sidebarCounts(in: rssStore),
        selectedScope: Binding(
          get: { presentation.selectedScope },
          set: { presentation.selectedScope = $0 }
        ),
        searchDraft: presentation.searchDraft,
        isAddSubscriptionPresented: Binding(
          get: { presentation.isAddSubscriptionPresented },
          set: { presentation.isAddSubscriptionPresented = $0 }
        ),
        canComposeDigest: true,
        removeFeed: { _ in },
        editFeedAddress: { _ in editedAddressCount += 1 },
        editFeedSettings: { _ in editedSettingsCount += 1 },
        createSmartView: { createdSmartCount += 1 },
        presentAutomationRules: { automationCount += 1 },
        presentDigestComposer: { digestCount += 1 }
      )
      .managementMenuItems(failedFeedCount: 1)

      RSSSidebarSmartViewsSection.smartViewMenuItems(
        for: customView,
        onEditSmartView: { _ in editedSettingsCount += 1 },
        onDeleteSmartView: { view in
          RSSFeedSidebar.deleteSmartView(
            view,
            store: rssStore,
            presentation: presentation,
            selectedScope: Binding(
              get: { presentation.selectedScope },
              set: { presentation.selectedScope = $0 }
            )
          )
        }
      )

      RSSSidebarFeedRow(
        store: rssStore,
        feed: failingFeed,
        unreadCount: 0,
        now: now,
        editFeedSettings: { _ in editedSettingsCount += 1 },
        editFeedAddress: { _ in editedAddressCount += 1 },
        removeFeed: { _ in }
      )
      .feedContextMenuItems(isRefreshing: false)
    }
    let menuFixture = EditorAccessibilityFixture(actionHarness, width: 320, height: 480)
    defer { menuFixture.tearDown() }
    try await menuFixture.wait {
      menuFixture.element(identifier: "rss-feed-context-pin") != nil
    }
    try menuFixture.press(identifier: "rss-refresh-all-feeds")
    try menuFixture.press(identifier: "rss-retry-failed-feeds")
    try menuFixture.press(identifier: "rss-refresh-favicons")
    try menuFixture.press(identifier: "rss-create-smart-view")
    try menuFixture.press(identifier: "rss-automation-rules")
    try menuFixture.press(identifier: "rss-compose-digest")
    try menuFixture.press(identifier: "rss-feed-context-refresh")
    try menuFixture.press(identifier: "rss-feed-context-settings")
    try menuFixture.press(identifier: "rss-feed-context-pin")
    try menuFixture.press(identifier: "rss-feed-context-copy-url")
    try menuFixture.press(identifier: "rss-feed-context-edit-url")
    try menuFixture.press(identifier: "rss-feed-context-delete")
    try menuFixture.press(identifier: "rss-smart-view-edit-\(customView.id.uuidString)")
    try menuFixture.press(identifier: "rss-smart-view-delete-\(customView.id.uuidString)")
    XCTAssertEqual(createdSmartCount, 1)
    XCTAssertEqual(automationCount, 1)
    XCTAssertEqual(digestCount, 1)
    XCTAssertEqual(editedAddressCount, 1)
    XCTAssertEqual(editedSettingsCount, 2)

    // Delete smartView against a read-only fallback store to exercise RSSFeedSidebar.deleteSmartView catch branch.
    let lockDir = isolated.rootURL.appendingPathComponent("locked-smartview-db", isDirectory: true)
    try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: lockDir.path)
      } catch {}
    }
    let lockedJSONURL = lockDir.appendingPathComponent("locked.json")
    let lockedDBURL = lockDir.appendingPathComponent("locked.sqlite")
    let lockedView = RSSSmartView(name: "只读保护视图", iconName: "sparkles", unreadOnly: true)
    let snapshotEncoder = JSONEncoder()
    snapshotEncoder.dateEncodingStrategy = .iso8601
    let snapshotData = try snapshotEncoder.encode(RSSReaderSnapshot(smartViews: [lockedView]))
    try snapshotData.write(to: lockedJSONURL)
    try Data("not-sqlite".utf8).write(to: lockedDBURL)
    let lockedRSSStore = RSSReaderStore(fileURL: lockedJSONURL, userDefaults: isolated.defaults)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockDir.path)
    presentation.selectedScope = .smartView(lockedView.id)
    RSSFeedSidebar.deleteSmartView(
      lockedView,
      store: lockedRSSStore,
      presentation: presentation,
      selectedScope: Binding(
        get: { presentation.selectedScope },
        set: { presentation.selectedScope = $0 }
      )
    )
    XCTAssertEqual(presentation.selectedScope, .all)
    XCTAssertNotNil(presentation.errorMessage)
    presentation.errorMessage = nil
    presentation.selectedScope = .all

    // Exercise sidebar sheet flows: feed settings save, smartView create & edit/delete.
    let feedSettingsFixture = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store,
        feedPendingSettings: regularFeed
      ),
      width: 560,
      height: 540
    )
    defer { feedSettingsFixture.tearDown() }
    try await feedSettingsFixture.wait {
      feedSettingsFixture.element(identifier: "rss-feed-settings-save", includePopovers: true)
        != nil
    }
    try feedSettingsFixture.press(identifier: "rss-feed-settings-vip", includePopovers: true)
    try feedSettingsFixture.press(identifier: "rss-feed-settings-save", includePopovers: true)
    try await feedSettingsFixture.wait {
      rssStore.feeds.first { $0.id == regularID }?.isVIP == true
    }

    let createSmartFixture = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store,
        isCreatingSmartView: true
      ),
      width: 560,
      height: 540
    )
    defer { createSmartFixture.tearDown() }
    try await createSmartFixture.wait {
      createSmartFixture.element(identifier: "rss-smart-view-name", includePopovers: true) != nil
    }
    let smartNameField = try XCTUnwrap(
      createSmartFixture.element(identifier: "rss-smart-view-name", includePopovers: true)
    )
    try smartNameField.enterText("自动化新建视图")
    try await createSmartFixture.wait {
      createSmartFixture.element(identifier: "rss-smart-view-save", includePopovers: true)?
        .isAccessibilityEnabled() == true
    }
    try createSmartFixture.press(identifier: "rss-smart-view-save", includePopovers: true)
    try await createSmartFixture.wait {
      rssStore.smartViews.contains { $0.name == "自动化新建视图" }
    }
    let createdView = try XCTUnwrap(rssStore.smartViews.first { $0.name == "自动化新建视图" })
    XCTAssertEqual(presentation.selectedScope, .smartView(createdView.id))

    let editSmartFixture = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store,
        smartViewPendingEdit: createdView
      ),
      width: 560,
      height: 540
    )
    defer { editSmartFixture.tearDown() }
    try await editSmartFixture.wait {
      editSmartFixture.element(identifier: "rss-smart-view-delete", includePopovers: true) != nil
    }
    try editSmartFixture.press(identifier: "rss-smart-view-delete", includePopovers: true)
    try await editSmartFixture.wait {
      !rssStore.smartViews.contains { $0.id == createdView.id }
    }
    XCTAssertEqual(presentation.selectedScope, .all)

    // Exercise individual sheet flows separately so SwiftUI mounts every sheet body.
    let editURLFixture = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store,
        feedPendingAddressEdit: regularFeed
      ),
      width: 560,
      height: 360
    )
    defer { editURLFixture.tearDown() }
    try await editURLFixture.wait {
      editURLFixture.element(label: "新的 RSS 或 Atom 订阅地址", includePopovers: true) != nil
    }
    let editURLField = try XCTUnwrap(
      editURLFixture.element(label: "新的 RSS 或 Atom 订阅地址", includePopovers: true)
    )
    try editURLField.enterText("https://regular.example.com/updated-feed.xml")
    try await editURLFixture.wait {
      editURLFixture.element(label: "保存并重试", includePopovers: true)?
        .isAccessibilityEnabled() == true
    }
    try editURLFixture.press(label: "保存并重试", includePopovers: true)
    try await editURLFixture.wait {
      rssStore.feeds.first { $0.id == regularID }?.url.absoluteString
        == "https://regular.example.com/updated-feed.xml"
    }

    let automationFixture = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store,
        isAutomationRulesPresented: true
      ),
      width: 780,
      height: 560
    )
    defer { automationFixture.tearDown() }
    try await automationFixture.wait {
      automationFixture.element(identifier: "rss-automation-done", includePopovers: true) != nil
    }
    try automationFixture.press(identifier: "rss-automation-done", includePopovers: true)

    let digestFixture = EditorAccessibilityFixture(
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: presentation,
        workbenchStore: isolated.store,
        isDigestComposerPresented: true
      ),
      width: 680,
      height: 540
    )
    defer { digestFixture.tearDown() }
    try await digestFixture.wait {
      digestFixture.element(identifier: "rss-digest-cancel", includePopovers: true) != nil
    }
    try digestFixture.press(identifier: "rss-digest-cancel", includePopovers: true)

    let deleteCancelSidebar = RSSReaderWorkspaceSidebar(
      store: rssStore,
      presentation: presentation,
      workbenchStore: isolated.store,
      feedPendingDeletion: failingFeed
    )
    deleteCancelSidebar.cancelFeedDeletion()
    XCTAssertTrue(rssStore.feeds.contains { $0.id == failingID })

    presentation.selectedScope = .feed(failingID)
    presentation.selectedArticleID = "sb-1"
    let deleteConfirmSidebar = RSSReaderWorkspaceSidebar(
      store: rssStore,
      presentation: presentation,
      workbenchStore: isolated.store,
      feedPendingDeletion: failingFeed
    )
    deleteConfirmSidebar.confirmFeedDeletion()
    XCTAssertEqual(presentation.selectedScope, .all)
    XCTAssertNil(presentation.selectedArticleID)
    XCTAssertFalse(rssStore.feeds.contains { $0.id == failingID })
  }

  @MainActor
  func testRSSReaderSplitViewListEnhancementsShortcutsAndErrors() async throws {
    let originalDefaultsKeys = [
      WorkspaceModuleVisibility.libraryEnabledKey,
      RSSReaderUserPreferences.automaticFullTextExtractionEnabledKey,
      RSSReaderUserPreferences.automaticTranslationEnabledKey,
      RSSReaderUserPreferences.remoteImagesEnabledKey,
      RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey,
      RSSReaderUserPreferences.translationBackendKey,
      "rssReaderTranslationTargetCode",
    ]
    let savedDefaults: [String: Any?] = Dictionary(
      uniqueKeysWithValues: originalDefaultsKeys.map {
        ($0, UserDefaults.standard.object(forKey: $0))
      }
    )
    defer {
      for (key, value) in savedDefaults {
        if let value {
          UserDefaults.standard.set(value, forKey: key)
        } else {
          UserDefaults.standard.removeObject(forKey: key)
        }
      }
    }
    UserDefaults.standard.set(true, forKey: WorkspaceModuleVisibility.libraryEnabledKey)
    UserDefaults.standard.set(
      false,
      forKey: RSSReaderUserPreferences.automaticFullTextExtractionEnabledKey
    )
    UserDefaults.standard.set(
      false, forKey: RSSReaderUserPreferences.automaticTranslationEnabledKey)
    UserDefaults.standard.set(false, forKey: RSSReaderUserPreferences.remoteImagesEnabledKey)
    UserDefaults.standard.set(
      false,
      forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey
    )
    UserDefaults.standard.set(
      RSSArticleTranslationBackend.ai.rawValue,
      forKey: RSSReaderUserPreferences.translationBackendKey
    )

    // Loopback server 1: returns too-short HTML so full-text quality validation fails.
    let shortHTML =
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n"
      + "<html><body><p>短</p></body></html>"
    let shortBody = Data(shortHTML.utf8)
    let shortServer = try await Self.startStaticLoopbackHTTPServer(responseData: shortBody)
    defer { shortServer.listener.cancel() }

    let transport = StaticRSSAIStreamingTransport()
    let aiFixture = try makeAIEnabledWorkbenchFixture(transport: transport)
    addTeardownBlock { @MainActor in
      _ = aiFixture.store.flushPendingChanges()
      aiFixture.tearDown()
    }

    let now = Date()
    let feedA = UUID()
    let db = try RSSReaderDatabase(fileURL: aiFixture.rssFileURL)
    let seededFeedA = RSSFeed(
      id: feedA,
      title: "架构周刊",
      url: try XCTUnwrap(URL(string: "https://example.com/feed-a.xml")),
      addedAt: now.addingTimeInterval(-200),
      folder: "工程",
      pendingPermanentRedirectURL: URL(string: "https://new-host.example.com/rss.xml"),
      nextPageURL: URL(string: "https://127.0.0.1:\(shortServer.port)/page2.xml")
    )
    try db.upsertFeed(seededFeedA)

    let richArticle = RSSArticle(
      id: "rv-rich",
      feedID: feedA,
      title: "SwiftUI 阅读器精解",
      link: URL(string: "http://127.0.0.1:\(shortServer.port)/short"),
      author: "Alice",
      publishedAt: now,
      summaryHTML: "<p>摘要</p>",
      contentHTML: """
        <h1>总览章节</h1>
        <p>正文包含 架构 与 并发 细节，适合进行页内查找。</p>
        <h2>核心细节</h2>
        <p>第二段继续讨论 架构 模式与渲染流程。</p>
        """,
      fetchedAt: now,
      tags: ["Swift"]
    )
    let secondArticle = RSSArticle(
      id: "rv-truncated",
      feedID: feedA,
      title: "短摘要文章",
      link: URL(string: "http://127.0.0.1:\(shortServer.port)/short2"),
      author: "Bob",
      publishedAt: now.addingTimeInterval(-100),
      summaryHTML: "<p>仅摘要...</p>",
      contentHTML: "",
      fetchedAt: now.addingTimeInterval(-100)
    )
    try db.upsertArticles([richArticle, secondArticle])
    try db.saveHighlight(
      RSSArticleHighlight(articleID: richArticle.id, text: "架构 与 并发", note: "重点批注")
    )

    let rssStore = RSSReaderStore(
      fileURL: aiFixture.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: aiFixture.defaults
    )
    rssStore.updatePrivateNetworkAccessSettings(enabled: false)
    let smartView = RSSSmartView(name: "阅读器视图", iconName: "sparkles", unreadOnly: false)
    try rssStore.upsertSmartView(smartView)

    // Pre-cache images in mediaCacheDirectoryURL to exercise helper + live lightbox save & error.
    let cacheDir = rssStore.mediaCacheDirectoryURL
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let corruptImgURL = cacheDir.appendingPathComponent("corrupt.bin")
    try Data([0x00, 0x01, 0x02]).write(to: corruptImgURL)
    let pngImgURL = cacheDir.appendingPathComponent("ok.png")
    let sampleImage = NSImage(size: NSSize(width: 4, height: 4))
    sampleImage.lockFocus()
    NSColor.red.setFill()
    NSRect(x: 0, y: 0, width: 4, height: 4).fill()
    sampleImage.unlockFocus()
    let tiffData = try XCTUnwrap(sampleImage.tiffRepresentation)
    let bitmapRep = try XCTUnwrap(NSBitmapImageRep(data: tiffData))
    let pngData = try XCTUnwrap(bitmapRep.representation(using: .png, properties: [:]))
    try pngData.write(to: pngImgURL)

    // Exercise RSSCachedImageKnowledgeHelper directly (PNG, TIFF->PNG conversion, and failure).
    let directPNG = try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
      from: pngImgURL,
      preferredTitle: "测试配图"
    )
    XCTAssertEqual(directPNG.importURL, pngImgURL)
    XCTAssertNil(directPNG.temporaryURL)

    let tiffURL = cacheDir.appendingPathComponent("sample.tiff")
    try tiffData.write(to: tiffURL)
    let converted = try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
      from: tiffURL,
      preferredTitle: "TIFF:标题/演示"
    )
    XCTAssertEqual(converted.importURL.pathExtension, "png")
    if let tempURL = converted.temporaryURL {
      do { try FileManager.default.removeItem(at: tempURL) } catch {}
    }
    do {
      _ = try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
        from: corruptImgURL,
        preferredTitle: ""
      )
      XCTFail("Expected invalid image conversion error")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("无法将当前图片格式"))
    }

    let presentation = RSSReaderPresentationState()
    presentation.selectedScope = .folder("工程")
    presentation.selectedArticleID = richArticle.id

    let sceneRouter = WorkspaceSceneCommandRouter()
    var openedSettingsCount = 0
    let settingsAction = SettingsWorkspaceCommandAction(open: { _ in
      openedSettingsCount += 1
    })

    let readerHost = EditorAccessibilityFixture(
      RSSReaderView(
        store: rssStore,
        workbenchStore: aiFixture.store,
        presentation: presentation
      )
      .environmentObject(sceneRouter)
      .environment(\.settingsWorkspaceCommandAction, settingsAction),
      width: 1200,
      height: 760
    )
    defer { readerHost.tearDown() }

    func findWKWebViews(in view: NSView) -> [WKWebView] {
      var result: [WKWebView] = []
      if let wk = view as? WKWebView { result.append(wk) }
      for child in view.subviews { result.append(contentsOf: findWKWebViews(in: child)) }
      return result
    }

    try await readerHost.wait(timeout: .seconds(5)) {
      let views = findWKWebViews(in: readerHost.window.contentView ?? NSView())
      return readerHost.element(identifier: "rss-reader-detail") != nil
        && readerHost.element(identifier: "rss-reader-toggle-find") != nil
        && !views.isEmpty
        && views.allSatisfy { !$0.isLoading && $0.url?.isFileURL == true }
    }

    let webView = try XCTUnwrap(findWKWebViews(in: readerHost.window.contentView ?? NSView()).first)
    var webBodyReady = false
    var lastWebError: String?
    var lastBodySnippet = ""
    let deadline = ContinuousClock.now + .seconds(5)
    while !webBodyReady && ContinuousClock.now < deadline {
      do {
        let ready =
          try await webView.evaluateJavaScript(
            "Boolean(document.body && document.body.innerText.includes('总览章节'))"
          ) as? Bool
        webBodyReady = ready == true
        if !webBodyReady {
          lastBodySnippet =
            (try await webView.evaluateJavaScript("document.body ? document.body.innerText : ''")
              as? String) ?? ""
        }
      } catch {
        lastWebError = error.localizedDescription
      }
      if !webBodyReady {
        try await Task.sleep(for: .milliseconds(50))
      }
    }
    XCTAssertTrue(
      webBodyReady,
      "url=\(webView.url?.absoluteString ?? "nil") err=\(lastWebError ?? "none") body=\(lastBodySnippet.prefix(120))"
    )

    // 1. Live WKWebView find bar + TOC + image lightbox -> save PNG & error BIN to knowledge.
    try readerHost.press(identifier: "rss-reader-toc-button")
    try await readerHost.wait {
      readerHost.element(identifier: "rss-reader-toc-item-0", includePopovers: true) != nil
    }
    try readerHost.press(identifier: "rss-reader-toc-item-0", includePopovers: true)

    try readerHost.press(identifier: "rss-reader-toggle-find")
    try await readerHost.wait {
      readerHost.element(identifier: "rss-reader-find-field") != nil
    }
    let findField = try XCTUnwrap(readerHost.element(identifier: "rss-reader-find-field"))
    try findField.enterText("架构")
    try await readerHost.wait(timeout: .seconds(3)) {
      readerHost.element(identifier: "rss-reader-find-next")?.isAccessibilityEnabled() == true
    }
    try readerHost.press(identifier: "rss-reader-find-next")
    try readerHost.press(identifier: "rss-reader-find-previous")
    // Exercise toggle-when-open (RSSReaderEnhancementStrip:37) and reopen + close button.
    try readerHost.press(identifier: "rss-reader-toggle-find")
    try readerHost.press(identifier: "rss-reader-toggle-find")
    try await readerHost.wait {
      readerHost.element(identifier: "rss-reader-find-close") != nil
    }
    try readerHost.press(identifier: "rss-reader-find-close")

    // Trigger live lightbox -> save cached PNG to knowledge library -> close lightbox.
    _ = try await webView.evaluateJavaScript(
      """
      window.webkit.messageHandlers.rssImageTap.postMessage({
        src: '\(pngImgURL.absoluteString)',
        alt: '缓存架构图'
      });
      true
      """,
      in: nil,
      contentWorld: RSSArticleWebViewScripts.contentWorld
    )
    try await readerHost.wait {
      readerHost.element(identifier: "rss-lightbox-save-to-knowledge", includePopovers: true) != nil
    }
    try readerHost.press(identifier: "rss-lightbox-save-to-knowledge", includePopovers: true)
    try await readerHost.wait(timeout: .seconds(5)) {
      readerHost.element(identifier: "rss-workflow-feedback") != nil
    }
    try readerHost.press(identifier: "rss-lightbox-close", includePopovers: true)
    if let dismissFeedback = readerHost.element(identifier: "rss-feedback-dismiss") {
      _ = dismissFeedback.accessibilityPerformPress()
    }

    // Trigger live lightbox with corrupt image to hit saveCachedImageToKnowledge catch branch.
    _ = try await webView.evaluateJavaScript(
      """
      window.webkit.messageHandlers.rssImageTap.postMessage({
        src: '\(corruptImgURL.absoluteString)',
        alt: ''
      });
      true
      """,
      in: nil,
      contentWorld: RSSArticleWebViewScripts.contentWorld
    )
    try await readerHost.wait {
      readerHost.element(identifier: "rss-lightbox-save-to-knowledge", includePopovers: true) != nil
    }
    try readerHost.press(identifier: "rss-lightbox-save-to-knowledge", includePopovers: true)
    try await readerHost.wait(timeout: .seconds(3)) {
      readerHost.element(identifier: "rss-workflow-feedback") != nil
    }
    try readerHost.press(identifier: "rss-lightbox-close", includePopovers: true)

    // 2. Scope display titles + redirect accept/dismiss + load-more + wide filter syntax help.
    presentation.selectedScope = .smartView(smartView.id)
    try await Task.sleep(for: .milliseconds(50))
    presentation.selectedScope = .feed(feedA)
    try await readerHost.wait {
      readerHost.element(identifier: "rss-redirect-dismiss") != nil
        && readerHost.element(identifier: "rss-list-load-more-remote") != nil
    }
    try readerHost.press(identifier: "rss-list-load-more-remote")
    try await Task.sleep(for: .milliseconds(80))
    try readerHost.press(identifier: "rss-redirect-dismiss")
    try await readerHost.wait {
      rssStore.feeds.first { $0.id == feedA }?.pendingPermanentRedirectURL == nil
    }

    // Exercise acceptPermanentRedirect and wideFilterControls syntax help popover on standalone RSSArticleList.
    let acceptFeedID = UUID()
    let acceptFeed = RSSFeed(
      id: acceptFeedID,
      title: "Accept Redirect Feed",
      url: try XCTUnwrap(URL(string: "https://accept-source.example.com/rss.xml")),
      pendingPermanentRedirectURL: URL(string: "https://accepted.example.com/rss.xml")
    )
    try db.upsertFeed(acceptFeed)
    let acceptArticle = RSSArticle(
      id: "rv-accept-article",
      feedID: acceptFeedID,
      title: "重定向测试文章",
      link: URL(string: "https://accept-source.example.com/post"),
      publishedAt: now,
      summaryHTML: "<p>摘要</p>",
      contentHTML: "<p>正文</p>",
      fetchedAt: now
    )
    try db.upsertArticles([acceptArticle])
    let acceptRSSStore = RSSReaderStore(
      fileURL: aiFixture.rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: aiFixture.defaults
    )
    let acceptPresentation = RSSReaderPresentationState()
    acceptPresentation.selectedScope = .feed(acceptFeedID)
    let acceptHost = EditorAccessibilityFixture(
      RSSArticleList(
        store: acceptRSSStore,
        presentation: acceptPresentation,
        searchDraft: acceptPresentation.searchDraft,
        selectedArticleID: Binding(
          get: { acceptPresentation.selectedArticleID },
          set: { acceptPresentation.selectedArticleID = $0 }
        ),
        workflowIsBusy: false,
        readingProgressByArticle: [:],
        onBatchSaveToKnowledge: { _ in }
      ),
      width: 820,
      height: 520
    )
    defer { acceptHost.tearDown() }
    try await acceptHost.wait {
      acceptHost.element(identifier: "rss-redirect-accept") != nil
        && acceptHost.element(identifier: "rss-search-syntax-help") != nil
    }
    try acceptHost.press(identifier: "rss-search-syntax-help")
    try acceptHost.press(identifier: "rss-redirect-accept")
    try await acceptHost.wait {
      acceptRSSStore.feeds.first { $0.id == acceptFeedID }?.url.absoluteString
        == "https://accepted.example.com/rss.xml"
    }

    // 3. AI summary toggle & apply tags + collapse.
    presentation.selectedArticleID = richArticle.id
    try await readerHost.wait {
      readerHost.element(identifier: "rss-reader-toggle-ai-summary") != nil
    }
    try readerHost.press(identifier: "rss-reader-toggle-ai-summary")
    try await readerHost.wait(timeout: .seconds(5)) {
      rssStore.aiSummary(for: richArticle.id) != nil
    }
    try await readerHost.wait {
      readerHost.element(identifier: "rss-ai-summary-apply-tags") != nil
    }
    try readerHost.press(identifier: "rss-ai-summary-apply-tags")
    try await readerHost.wait {
      rssStore.articleHeader(id: richArticle.id)?.tags.contains("AI总结") == true
    }
    try readerHost.press(identifier: "rss-reader-toggle-ai-summary")

    // Annotation summary popover with highlights & tags, then close
    if let annotationButton = readerHost.element(identifier: "rss-reader-annotation-summary") {
      _ = annotationButton.accessibilityPerformPress()
      try await Task.sleep(for: .milliseconds(100))
      if let closeButton = readerHost.element(
        identifier: "rss-annotation-close",
        includePopovers: true
      ) {
        _ = closeButton.accessibilityPerformPress()
      }
    }

    // Outside-results banner + return button
    presentation.unreadOnly = true
    rssStore.markRead(richArticle.id, isRead: true)
    try await readerHost.wait {
      readerHost.element(identifier: "rss-outside-results-return") != nil
    }
    try readerHost.press(identifier: "rss-outside-results-return")

    // Switch to secondArticle (truncated) & trigger AI failure + full-text network recovery button.
    presentation.unreadOnly = false
    presentation.selectedArticleID = secondArticle.id
    try await readerHost.wait {
      readerHost.element(identifier: "rss-reader-detail") != nil
    }
    await transport.setShouldFail(true)
    if let summaryToggle = readerHost.element(identifier: "rss-reader-toggle-ai-summary") {
      _ = summaryToggle.accessibilityPerformPress()
      try await Task.sleep(for: .milliseconds(150))
    }

    await presentation.fetchFullText(for: secondArticle, store: rssStore, forceRefresh: true)
    try await readerHost.wait {
      readerHost.element(identifier: "rss-open-network-settings") != nil
    }
    try readerHost.press(identifier: "rss-open-network-settings")
    XCTAssertGreaterThanOrEqual(openedSettingsCount, 1)

    // Enable private network access -> hit RSSReaderPresentationState lines 686-687 (short HTML fails validation)
    rssStore.updatePrivateNetworkAccessSettings(enabled: true)
    await presentation.fetchFullText(for: secondArticle, store: rssStore, forceRefresh: true)
    XCTAssertEqual(
      presentation.fullTextError(for: secondArticle.id)?.message,
      "页面结构置信度过低，已保留 Feed 原文。"
    )

    // Toggle UserDefaults AppStorage observers in RSSReaderView while view is mounted
    let observedDefaultsKeys = [
      RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey,
      "rssReaderTranslationTargetCode",
      RSSReaderUserPreferences.automaticTranslationEnabledKey,
      RSSReaderUserPreferences.automaticFullTextExtractionEnabledKey,
      RSSReaderUserPreferences.remoteImagesEnabledKey,
    ]
    let savedDefaultsValues = Dictionary(
      uniqueKeysWithValues: observedDefaultsKeys.map { key in
        (key, UserDefaults.standard.object(forKey: key))
      }
    )
    defer {
      for key in observedDefaultsKeys {
        if let original = savedDefaultsValues[key] ?? nil {
          UserDefaults.standard.set(original, forKey: key)
        } else {
          UserDefaults.standard.removeObject(forKey: key)
        }
      }
    }
    UserDefaults.standard.set(
      true,
      forKey: RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey
    )
    UserDefaults.standard.set("en", forKey: "rssReaderTranslationTargetCode")
    UserDefaults.standard.set(true, forKey: RSSReaderUserPreferences.automaticTranslationEnabledKey)
    UserDefaults.standard.set(
      true,
      forKey: RSSReaderUserPreferences.automaticFullTextExtractionEnabledKey
    )
    UserDefaults.standard.set(true, forKey: RSSReaderUserPreferences.remoteImagesEnabledKey)
    try await Task.sleep(for: .milliseconds(80))

    // Empty annotation popover + close
    let emptyListHost = EditorAccessibilityFixture(
      RSSReaderAnnotationSummaryPopover(
        article: secondArticle,
        highlights: [],
        onEditTags: {},
        onDeleteHighlight: { _ in },
        onClose: {}
      ),
      width: 420,
      height: 300
    )
    defer { emptyListHost.tearDown() }
    try await emptyListHost.wait {
      emptyListHost.element(identifier: "rss-annotation-edit-tags") != nil
    }

    // Exercise keyboard triage modifier enable -> key event -> disable -> disappear
    struct KeyboardHarness: View {
      @State var enabled = true
      let onShortcut: (RSSReaderTriageShortcut) -> Void
      var body: some View {
        Button("Disable") { enabled.toggle() }
          .accessibilityIdentifier("rss-kbd-toggle")
          .rssReaderKeyboardTriage(isEnabled: enabled, onAction: onShortcut)
      }
    }
    var capturedShortcuts: [RSSReaderTriageShortcut] = []
    let kbdHost = EditorAccessibilityFixture(
      KeyboardHarness(onShortcut: { capturedShortcuts.append($0) }),
      width: 220,
      height: 120
    )
    defer { kbdHost.tearDown() }
    try await kbdHost.wait { kbdHost.element(identifier: "rss-kbd-toggle") != nil }
    kbdHost.window.makeFirstResponder(nil)
    if let jEvent = NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [],
      timestamp: 0,
      windowNumber: kbdHost.window.windowNumber,
      context: nil,
      characters: "j",
      charactersIgnoringModifiers: "j",
      isARepeat: false,
      keyCode: 38
    ) {
      NSApp.sendEvent(jEvent)
    }
    try kbdHost.press(identifier: "rss-kbd-toggle")
    try await Task.sleep(for: .milliseconds(40))
    try kbdHost.press(identifier: "rss-kbd-toggle")
  }

  @MainActor
  private func makeAIEnabledWorkbenchFixture(
    transport: StaticRSSAIStreamingTransport
  ) throws -> IsolatedWorkbenchFixture {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "RSSReaderViewAI-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let suiteName = "RSSReaderViewAI.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    var profile = SiteProfile.defaultProfile
    profile.aiProviderConfig = AIProviderConfig(
      preset: .local,
      baseURL: "http://127.0.0.1:11434/v1",
      model: "rss-local-model",
      requiresAPIKey: false
    )
    let snapshot = WorkbenchSnapshot(
      profiles: [profile],
      activeProfileID: profile.id,
      drafts: [],
      releaseRecords: []
    )
    let persistence = WorkbenchPersistence(
      fileURL: rootURL.appendingPathComponent("workbench.json")
    )
    let knowledge = KnowledgeLibraryService(rootURL: rootURL.appendingPathComponent("knowledge"))
    let attachments = ManagedAttachmentFileStore(
      rootDirectoryURL: rootURL.appendingPathComponent("attachments")
    )
    let rssURL = rootURL.appendingPathComponent("rss.sqlite")
    let backups = rootURL.appendingPathComponent("backups")
    let aiKeys = KeychainTokenStore.inMemoryAI()
    let store = WorkbenchStore(
      persistence: persistence,
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      safeMode: true,
      knowledgeLibraryService: knowledge,
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: attachments,
      rssReaderFileURL: rssURL,
      workspaceBackupDirectoryURL: backups,
      keychainTokenStore: aiKeys,
      aiCredentialStore: AICredentialStore(
        keychainTokenStore: aiKeys,
        localFileURL: rootURL.appendingPathComponent("credentials.json"),
        userDefaults: defaults
      ),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)
      ),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults),
      newArticleFrontMatterPreset: { "" }
    )
    let coordinator = WorkbenchLaunchCoordinator(
      persistence: persistence,
      knowledgeLibraryService: knowledge,
      rssReaderFileURL: rssURL,
      managedAttachmentFileStore: attachments,
      workspaceBackupDirectoryURL: backups,
      sessionRecovery: WorkbenchSessionRecovery(defaults: defaults)
    )
    return IsolatedWorkbenchFixture(
      rootURL: rootURL,
      rssFileURL: rssURL,
      defaults: defaults,
      suiteName: suiteName,
      store: store,
      coordinator: coordinator
    )
  }

  private static func startStaticLoopbackHTTPServer(
    responseData: Data
  ) async throws -> (listener: NWListener, port: UInt16) {
    let parameters = NWParameters.tcp
    let listener = try NWListener(using: parameters, on: .any)
    let queue = DispatchQueue(label: "RSSDraftInsertionTargetTests.LoopbackHTTP")
    let readyStream = AsyncThrowingStream<Void, Error> { continuation in
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          continuation.yield(())
          continuation.finish()
        case .failed(let error):
          continuation.finish(throwing: error)
        case .cancelled:
          continuation.finish()
        default:
          break
        }
      }
    }
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { _, _, _, _ in
        connection.send(
          content: responseData,
          completion: .contentProcessed { _ in
            connection.cancel()
          }
        )
      }
    }
    listener.start(queue: queue)
    for try await _ in readyStream {
      break
    }
    let port = try XCTUnwrap(listener.port?.rawValue)
    return (listener, port)
  }
}

private actor StaticRSSAIStreamingTransport: AIChatStreamingTransport {
  private var shouldFail = false

  func setShouldFail(_ fail: Bool) {
    shouldFail = fail
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    if shouldFail {
      throw URLError(.cannotLoadFromNetwork)
    }
    guard let url = request.url,
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
      )
    else {
      throw URLError(.badServerResponse)
    }
    let payload = """
      {
        "model": "rss-local-model",
        "choices": [
          {
            "message": {
              "role": "assistant",
              "content": "{\\"thesis\\":\\"AI 核心总结\\",\\"bullets\\":[\\"要点 A\\"],\\"suggested_tags\\":[\\"AI总结\\"]}"
            }
          }
        ]
      }
      """
    return (Data(payload.utf8), response)
  }

  func lines(for request: URLRequest) async throws
    -> (AsyncThrowingStream<String, Error>, URLResponse)
  {
    let (responseData, response) = try await data(for: request)
    let text = String(decoding: responseData, as: UTF8.self)
    let stream = AsyncThrowingStream<String, Error> { continuation in
      continuation.yield(text)
      continuation.finish()
    }
    return (stream, response)
  }
}
