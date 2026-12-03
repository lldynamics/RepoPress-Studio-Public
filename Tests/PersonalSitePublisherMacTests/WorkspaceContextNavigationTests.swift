import Foundation
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WorkspaceContextNavigationTests: XCTestCase {
  func testCompactInspectorBandKeepsTheSharedRailAvailable() {
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 959).band, .constrained)
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 960).band, .compactInspector)
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 1_180).band, .compactInspector)
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 1_243).band, .compactInspector)
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 1_244).band, .standardInspector)
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 1_423).band, .standardInspector)
    XCTAssertEqual(WorkspaceResponsiveLayoutSnapshot(width: 1_424).band, .standardInspector)
  }

  func testVisualRailAndCommandMenuKeepSeparateStableOrders() {
    XCTAssertEqual(
      WorkspaceNavigationRouteDescriptor.primarySections,
      [.writing, .library, .rss, .images, .sync]
    )
    XCTAssertEqual(
      WorkspaceNavigationRouteDescriptor.primarySections,
      WorkspacePrimaryNavigationRail.primarySections
    )
    XCTAssertEqual(
      WorkspaceNavigationPresentation.commandMenuItems.map(\.section),
      [.writing, .library, .rss, .sync, .contentHealth, .images]
    )
    XCTAssertEqual(
      WorkspaceNavigationPresentation.commandMenuItems.map(\.keyboardShortcutKey),
      ["1", "2", "3", "4", "5", "6"]
    )
    XCTAssertEqual(WorkspaceNavigationRouteDescriptor.primarySection(for: .images), .images)
    XCTAssertEqual(WorkspaceNavigationRouteDescriptor.primarySection(for: .contentHealth), .sync)
    XCTAssertEqual(WorkspaceSection.sync.systemImage, "globe")
    XCTAssertTrue(
      WorkspaceNavigationRouteDescriptor.checksHint(for: .sync, issueCount: 3).contains("3")
    )
    XCTAssertEqual(WorkspaceNavigationRouteDescriptor.checksHint(for: .writing, issueCount: 3), "")
    XCTAssertEqual(WorkspaceNavigationRouteDescriptor.checksHint(for: .sync, issueCount: nil), "")
  }

  func testSectionSwitchKeepsAnExistingDraftContextAvailableToTheWindowSession() {
    let draftID = UUID()
    let session = WorkspaceWindowSession(selectedSection: .rss, selectedDraftID: draftID)

    session.selectSection(.library) { _ in }

    XCTAssertEqual(session.selectedSection, .library)
    XCTAssertEqual(session.selectedDraftID, draftID)
  }

  func testRSSShortcutRoutingAndContentViewWorkspaceRSSSectionAndShortcuts() async throws {
    let feedSchemeURL = try XCTUnwrap(URL(string: "feed://example.com/rss.xml"))
    XCTAssertEqual(
      WorkbenchShortcutRequest.validatedFeedSubscriptionURL(feedSchemeURL),
      URL(string: "https://example.com/rss.xml")
    )

    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("WorkspaceContextNav-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch {} }

    let suiteName = "WorkspaceContextNav.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defaults.set(true, forKey: "didCompleteFirstRunSetup")
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let visibilityKey = WorkspaceModuleVisibility.rssEnabledKey
    defaults.set(true, forKey: visibilityKey)
    // ContentView.handleRSSShortcut strictly reads WorkspaceModuleVisibility.load(defaults: .standard).
    let originalVisibility = UserDefaults.standard.object(forKey: visibilityKey)
    UserDefaults.standard.set(true, forKey: visibilityKey)
    defer {
      if let originalVisibility {
        UserDefaults.standard.set(originalVisibility, forKey: visibilityKey)
      } else {
        UserDefaults.standard.removeObject(forKey: visibilityKey)
      }
    }

    let persistence = WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json"))
    let knowledge = KnowledgeLibraryService(rootURL: root.appendingPathComponent("knowledge"))
    let attachments = ManagedAttachmentFileStore(
      rootDirectoryURL: root.appendingPathComponent("attachments"))
    let rssFileURL = root.appendingPathComponent("rss.sqlite")
    let backups = root.appendingPathComponent("backups")

    let store = WorkbenchStore(
      persistence: persistence,
      safeMode: true,
      knowledgeLibraryService: knowledge,
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: attachments,
      rssReaderFileURL: rssFileURL,
      workspaceBackupDirectoryURL: backups,
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults)
    )
    let rssStore = RSSReaderStore(
      fileURL: rssFileURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil, responseURL: nil, etag: nil, lastModified: nil, notModified: true
        )
      },
      userDefaults: defaults
    )
    let feedID = try rssStore.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      title: "导航测试订阅"
    )
    store.selectSection(.rss)

    let coordinator = WorkbenchLaunchCoordinator(
      persistence: persistence,
      knowledgeLibraryService: knowledge,
      rssReaderFileURL: rssFileURL,
      managedAttachmentFileStore: attachments,
      workspaceBackupDirectoryURL: backups,
      sessionRecovery: WorkbenchSessionRecovery(defaults: defaults)
    )

    let sidebarHost = EditorAccessibilityFixture(
      WorkspacePrimarySidebar(
        store: store,
        selectedSection: .rss,
        selectedDraftID: nil,
        writingListState: WritingListWindowPresentationState(),
        contentHealthFilter: .constant(.overview),
        imageWorkbenchContextStage: .constant(.resources),
        imageBrowserSession: RepositoryImageBrowserSession(),
        repositoryContextStage: .constant(.overview),
        contentHealthSidebarProjection: ContentHealthSidebarProjection(),
        rssStore: rssStore,
        rssPresentation: RSSReaderPresentationState(),
        onSelectSection: { _ in },
        onSelectDraft: { _ in },
        onFocusDraft: { _, _ in }
      )
      .defaultAppStorage(defaults),
      width: 320,
      height: 600
    )
    defer { sidebarHost.tearDown() }
    try await Task.sleep(for: .milliseconds(80))

    let contentHost = EditorAccessibilityFixture(
      ContentView(store: store, rssStore: rssStore)
        .environmentObject(coordinator)
        .defaultAppStorage(defaults),
      width: 1200,
      height: 760
    )
    defer { contentHost.tearDown() }
    try await Task.sleep(for: .milliseconds(120))

    let shortcutPresentation = RSSReaderPresentationState()
    var switchedCount = 0
    let subscribeTarget = try XCTUnwrap(URL(string: "https://example.com/new-sub.xml"))
    RSSShortcutRouting.applySubscribeFeed(
      subscribeTarget,
      rssEnabled: false,
      presentation: shortcutPresentation,
      rssStore: rssStore,
      selectRSSSection: { switchedCount += 1 }
    )
    XCTAssertEqual(switchedCount, 0)
    RSSShortcutRouting.applySubscribeFeed(
      subscribeTarget,
      rssEnabled: true,
      presentation: shortcutPresentation,
      rssStore: rssStore,
      selectRSSSection: { switchedCount += 1 }
    )
    XCTAssertEqual(switchedCount, 1)
    XCTAssertTrue(shortcutPresentation.isAddSubscriptionPresented)
    XCTAssertEqual(shortcutPresentation.subscriptionURLInput, subscribeTarget.absoluteString)
    XCTAssertTrue(rssStore.feeds.allSatisfy { $0.url != subscribeTarget })

    RSSShortcutRouting.applyOpenRSS(
      articleID: "missing-id",
      feedID: feedID,
      rssEnabled: true,
      presentation: shortcutPresentation,
      rssStore: rssStore,
      selectRSSSection: { switchedCount += 1 }
    )
    RSSShortcutRouting.applyOpenRSS(
      articleID: nil,
      feedID: nil,
      rssEnabled: true,
      presentation: shortcutPresentation,
      rssStore: rssStore,
      selectRSSSection: { switchedCount += 1 }
    )
    XCTAssertNil(shortcutPresentation.selectedArticleID)

    let directContentView = ContentView(store: store, rssStore: rssStore)
    directContentView.handleRSSShortcut(.subscribeRSSFeed(subscribeTarget))
    directContentView.handleRSSShortcut(.openRSSArticle(articleID: nil, feedID: feedID))
    directContentView.handleRSSShortcut(.newArticle)
    directContentView.selectWorkspaceSection(.library)
    directContentView.selectWorkspaceSection(.rss)

    WorkbenchShortcutCoordinator.shared.enqueue(.subscribeRSSFeed(subscribeTarget))
    WorkbenchShortcutCoordinator.shared.enqueue(.openRSSArticle(articleID: nil, feedID: feedID))
    try await Task.sleep(for: .milliseconds(150))

    _ = store.flushPendingChanges()
  }

}
