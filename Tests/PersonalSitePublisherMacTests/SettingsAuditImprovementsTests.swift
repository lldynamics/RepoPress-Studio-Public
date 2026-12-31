import AppKit
import Foundation
import PublishingBrowserWorkbenchCore
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class SettingsAuditImprovementsTests: XCTestCase {
  func testWarmPaperSearchFindsTheSpecificControl() throws {
    let result = try XCTUnwrap(
      SettingsSearchIndex.search(query: "暖纸").first {
        $0.control == .editorWarmPaperBackground
      })
    XCTAssertEqual(result.subsection, .editorAssistance)
    XCTAssertEqual(result.sectionTitle, "柔和纸张背景")
  }

  func testScaledMenuPickerRespectsDisabledState() {
    var selection = "30"
    let picker = WorkbenchScaledMenuPicker(
      title: "RSS 自动刷新间隔",
      selection: Binding(get: { selection }, set: { selection = $0 }),
      options: [.init(value: "30", title: "30 分钟")],
      accessibilityIdentifier: "rss-background-refresh-interval"
    )
    let control = NSPopUpButton(frame: .zero, pullsDown: false)
    picker.configure(control, scale: 1.5, isEnabled: false)
    XCTAssertFalse(control.isEnabled)
    XCTAssertEqual(control.font?.pointSize, 20)
    XCTAssertEqual(control.accessibilityLabel(), "RSS 自动刷新间隔")

    picker.configure(control, scale: 1.5, isEnabled: true)
    XCTAssertTrue(control.isEnabled)
    XCTAssertEqual(control.selectedItem?.representedObject as? String, "30")
  }

  func testScaledMenuPickerReflectsASelectionDeferredForConfirmation() {
    let picker = WorkbenchScaledMenuPicker(
      title: "站点类型",
      selection: Binding(get: { "zola" }, set: { _ in }),
      options: [
        .init(value: "zola", title: "Zola"),
        .init(value: "hugo", title: "Hugo"),
      ],
      accessibilityIdentifier: "settings-site-kind-picker"
    )
    let control = NSPopUpButton(frame: .zero, pullsDown: false)
    picker.configure(control, scale: 1.5)
    control.selectItem(at: 1)
    picker.makeCoordinator().selectOption(control)
    XCTAssertEqual(control.selectedItem?.representedObject as? String, "zola")
  }
}

@MainActor
final class SettingsEnhancementsTests: XCTestCase {
  func testMultiTokenSearchMatchesNonAdjacentTermsAndRanksTitleHitsFirst() throws {
    let multiTokenCases: [(String, String)] = [
      ("RSS 菜单栏", "rss.governance"),
      ("AI 密钥", "ai.credentials"),
      ("自动 备份", "data.backup"),
      ("内网 RSS", "rss.privateNetwork"),
      ("检查更新 版本", "appearance.updates"),
      ("浏览器 远程设备", "appearance.browserDevices"),
      ("右上角 Studio", "appearance.studioMenuBar"),
    ]
    for (query, expectedID) in multiTokenCases {
      let results = SettingsSearchIndex.search(query: query)
      XCTAssertTrue(
        results.contains { $0.id == expectedID },
        "Expected \(query) to match \(expectedID), got \(results.map(\.id))"
      )
    }

    // Exact/title hit ranks ahead of broader section description hits.
    let fontSizeResults = SettingsSearchIndex.search(query: "字号")
    XCTAssertEqual(fontSizeResults.first?.id, "editor.fontSize")
    XCTAssertTrue(SettingsSearchIndex.search(query: "RSS 不存在的关键词xyz").isEmpty)
  }

  func testSearchFieldEscapeClearsQueryThenUnfocuses() async throws {
    var query = "深色 主题"
    var focused = true
    let view = SettingsSearchField(
      text: Binding(get: { query }, set: { query = $0 }),
      isFocused: Binding(get: { focused }, set: { focused = $0 }),
      moveSelection: { _ in false },
      openSelection: {}
    )
    let ui = EditorAccessibilityFixture(view, width: 360, height: 80)
    defer { ui.tearDown() }

    let fieldElement = try XCTUnwrap(ui.element(identifier: "settings-search-field"))
    let field = try XCTUnwrap(fieldElement.object as? NSTextField)
    XCTAssertTrue(ui.window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)

    // First Escape clears text while keeping focus
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    try await ui.wait { query.isEmpty && focused }

    // Second Escape when empty unfocuses the search field
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    try await ui.wait { !focused }
  }

  func testBrowserDevicesUpdatesAttentionBannerAndCrossJumpControls() async throws {
    let suite = "SettingsGeneralExtrasTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let scope = BrowserWorkbenchTrustedLAN.Scope(
      workspace: "/tmp/ws.json",
      site: UUID(),
      origin: "http://studio.local:18463",
      identity: nil
    )
    var grants = BrowserWorkbenchTrustedLAN(scope: scope)
    try grants.register(
      "http:secret-device-token",
      replacing: nil,
      replacingDeviceID: nil,
      lifetime: BrowserWorkbenchTrustedLAN.directHTTPLifetime,
      profile: BrowserWorkbenchDeviceProfile(credentialID: "DEV12345678", name: "测试平板"),
      defaults: defaults
    )
    XCTAssertNotNil(BrowserWorkbenchTrustedLAN.load(defaults))

    let updateController = AppUpdateController(
      configuration: AppUpdateConfiguration(infoDictionary: [:]),
      startsUpdater: false
    )
    var revokedSessionsCount = 0
    var repoChooseCount = 0
    var openRulesCount = 0
    var jumpToSiteCount = 0

    let combinedView = Form {
      SettingsPublishingAttentionBanner(
        isMissingLocalRepository: true,
        isMissingSitePathRules: true,
        isMissingRemoteToken: true,
        chooseLocalRepository: { repoChooseCount += 1 },
        openSitePathRules: { openRulesCount += 1 }
      )
      SettingsBrowserWorkbenchDevicesSection(
        revokeActiveServerSessions: { revokedSessionsCount += 1 }
      )
      SettingsAboutAndUpdatesSection(updateController: updateController)
      EditorArticleDefaultsSection(openSiteFrontMatter: { jumpToSiteCount += 1 })
    }
    .formStyle(.grouped)
    .defaultAppStorage(defaults)

    let ui = EditorAccessibilityFixture(combinedView, width: 720, height: 1150)
    defer { ui.tearDown() }

    try await ui.wait {
      ui.element(identifier: "settings-attention-choose-repo") != nil
        && ui.element(identifier: "settings-attention-open-rules") != nil
        && ui.element(identifier: "settings-attention-missing-token") != nil
        && ui.element(identifier: "settings-revoke-remembered-browser-devices") != nil
        && ui.element(identifier: "settings-app-version-label") != nil
        && ui.element(identifier: "settings-check-for-updates") != nil
        && ui.element(identifier: "settings-jump-to-site-front-matter") != nil
    }

    try ui.press(identifier: "settings-attention-choose-repo")
    try ui.press(identifier: "settings-attention-open-rules")
    try ui.press(identifier: "settings-jump-to-site-front-matter")
    XCTAssertEqual(repoChooseCount, 1)
    XCTAssertEqual(openRulesCount, 1)
    XCTAssertEqual(jumpToSiteCount, 1)

    try ui.press(identifier: "settings-revoke-remembered-browser-devices")
    try await ui.wait {
      BrowserWorkbenchTrustedLAN.load(defaults) == nil
        && ui.element(identifier: "settings-browser-devices-feedback") != nil
    }
    XCTAssertEqual(revokedSessionsCount, 1)
  }
}

@MainActor
final class MainWorkbenchEnhancementsTests: XCTestCase {
  func testSingleTabBarExposesNewDraftCompactHeaderAndComparisonControls() async throws {
    let singleTabID = UUID()
    let translationCandidateID = UUID()
    var didCreateNewDraft = false
    var compactHeader = false
    var dualScrollSync = true

    let tabBar = WritingWorkspaceTabBarView(
      items: [
        WritingTabDisplayItem(
          id: singleTabID,
          title: "单篇写作文章",
          isPinned: false,
          isPreview: true,
          isPrimaryPane: true,
          isSecondaryPane: false,
          isActive: true
        )
      ],
      comparisonCandidates: [
        WritingSplitComparisonCandidate(
          id: translationCandidateID,
          title: "English Version",
          isLinkedTranslation: true
        )
      ],
      isSplitActive: false,
      isDualScrollSyncEnabled: Binding(get: { dualScrollSync }, set: { dualScrollSync = $0 }),
      isCompactHeaderEnabled: Binding(get: { compactHeader }, set: { compactHeader = $0 }),
      onSelectTab: { _ in },
      onTogglePin: { _ in },
      onCloseTab: { _ in },
      onCloseUnpinned: {},
      onCloseOthers: { _ in },
      onOpenInSplit: { _ in },
      onSwapSplitPanes: {},
      onCloseSplit: {},
      onCreateNewDraft: { didCreateNewDraft = true }
    )

    let fixture = EditorAccessibilityFixture(tabBar, width: 760, height: 64)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "writing-tabbar-new-draft") != nil
    }
    try fixture.press(identifier: "writing-tabbar-new-draft")
    XCTAssertTrue(didCreateNewDraft)

    try fixture.press(identifier: "writing-tabbar-compact-header-toggle")
    XCTAssertTrue(compactHeader)

    XCTAssertNotNil(fixture.element(identifier: "writing-split-comparison-menu"))
  }

  func testArticleInspectorWritingToolbarJumpAndToggleAllGroups() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: tempDir)
      } catch {}
    }
    let fileURL = tempDir.appendingPathComponent("hello-world.md")
    try Data("# Hello".utf8).write(to: fileURL)

    var expandedTabs: Set<ArticleInspectorTab> = [.metadata, .seo]
    var jumpedTab: ArticleInspectorTab?
    var didToggleAll = false

    let toolbar = ArticleInspectorWritingToolbar(
      markdownPath: "content/posts/2026/hello-world.md",
      existingFileURL: fileURL,
      availableTabs: [.metadata, .seo, .images, .knowledge],
      isTabExpanded: { expandedTabs.contains($0) },
      onJumpToTab: { tab in
        jumpedTab = tab
        expandedTabs.insert(tab)
      },
      onToggleAllGroups: {
        didToggleAll = true
      }
    )

    let fixture = EditorAccessibilityFixture(toolbar, width: 340, height: 110)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "article-inspector-jump-images") != nil
    }
    XCTAssertNotNil(fixture.element(identifier: "article-inspector-copy-path"))
    XCTAssertNotNil(fixture.element(identifier: "article-inspector-reveal-in-finder"))

    try fixture.press(identifier: "article-inspector-jump-images")
    XCTAssertEqual(jumpedTab, .images)

    try fixture.press(identifier: "article-inspector-toggle-all-groups")
    XCTAssertTrue(didToggleAll)
  }

  func testFrontMatterPreviewSectionExposesCopyButton() async throws {
    let view = InspectorFrontMatterPreviewSection(
      frontMatterPreview: "+++\ntitle = \"Hello\"\n+++",
      isExpanded: .constant(true)
    )
    .padding(WorkbenchSpacing.content)

    let fixture = EditorAccessibilityFixture(view, width: 340, height: 260)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "seo-copy-front-matter-button") != nil
    }
    XCTAssertNotNil(fixture.element(identifier: "seo-copy-front-matter-button"))
  }

  func testWorkspaceImagesToolbarRescanAction() async throws {
    let session = RepositoryImageBrowserSession()
    var rescanCount = 0

    let toolbar = HStack {
      WorkspaceImagesToolbar(session: session, profileID: UUID()) {
        rescanCount += 1
      }
    }
    .padding(WorkbenchSpacing.control)

    let fixture = EditorAccessibilityFixture(toolbar, width: 360, height: 64)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "workspace-images-rescan") != nil
        && fixture.element(identifier: "workspace-images-import-preset") != nil
    }
    try fixture.press(identifier: "workspace-images-rescan")
    XCTAssertEqual(rescanCount, 1)
  }

  func testPublishConfirmationTargetRowsAndReleaseHistoryFilterBar() async throws {
    let targetRows = VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      RepositoryWorktreeArticleTargetRows(
        markdownPath: "content/posts/2026/launch-guide.md",
        targetURL: "https://example.com/posts/launch-guide/",
        fallbackURLText: "待配置，无法确定"
      )
    }
    .padding(WorkbenchSpacing.content)

    let targetFixture = EditorAccessibilityFixture(targetRows, width: 460, height: 120)
    defer { targetFixture.tearDown() }

    try await targetFixture.wait {
      targetFixture.element(identifier: "publish-worktree-copy-target-url") != nil
    }
    XCTAssertNotNil(targetFixture.element(identifier: "publish-worktree-target-url"))
    XCTAssertNotNil(targetFixture.element(identifier: "publish-worktree-copy-target-url"))

    var searchText = "main"
    var statusFilter: ReleaseHistoryRecordStatusFilter = .all
    let filterBar = ReleaseHistoryRecordsFilterBar(
      searchText: Binding(get: { searchText }, set: { searchText = $0 }),
      statusFilter: Binding(get: { statusFilter }, set: { statusFilter = $0 })
    )
    .padding(WorkbenchSpacing.control)

    let filterFixture = EditorAccessibilityFixture(filterBar, width: 520, height: 90)
    defer { filterFixture.tearDown() }

    try await filterFixture.wait {
      filterFixture.element(identifier: "release-history-search-clear") != nil
    }
    try filterFixture.press(identifier: "release-history-search-clear")
    XCTAssertEqual(searchText, "")
    XCTAssertNotNil(filterFixture.element(identifier: "release-history-status-filter"))

    let notesCard = ContentHealthSiteNotesCard(
      notes: [
        PreflightIssue(
          severity: .info,
          title: "配置提示",
          message: "已使用默认社交预览图"
        )
      ]
    )
    let notesFixture = EditorAccessibilityFixture(notesCard, width: 420, height: 120)
    defer { notesFixture.tearDown() }

    try await notesFixture.wait {
      notesFixture.element(identifier: "content-health-site-notes") != nil
    }
    XCTAssertNotNil(notesFixture.element(identifier: "content-health-site-notes"))
  }

  func testRSSBasketFilterToolbarAndKnowledgeProtectionBanner() async throws {
    var basketQuery = "SwiftUI"
    var basketFilter: RSSLibraryEntryFilter = .highlights
    let toolbar = RSSLibraryFilterToolbar(
      searchText: Binding(get: { basketQuery }, set: { basketQuery = $0 }),
      filter: Binding(get: { basketFilter }, set: { basketFilter = $0 })
    )
    .padding(WorkbenchSpacing.control)

    let fixture = EditorAccessibilityFixture(toolbar, width: 320, height: 100)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "rss-basket-search-clear") != nil
    }
    try fixture.press(identifier: "rss-basket-search-clear")
    XCTAssertEqual(basketQuery, "")
    XCTAssertNotNil(fixture.element(identifier: "rss-basket-type-filter"))

    let banner = KnowledgeLongDocumentProtectionBanner(
      contentLimitMessage: "正文较长，当前详情只显示前 100,000 个字符。",
      sourceURL: URL(string: "https://example.com/guide")
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-long-document-banner-test")
    .padding(WorkbenchSpacing.control)

    let bannerFixture = EditorAccessibilityFixture(banner, width: 520, height: 110)
    defer { bannerFixture.tearDown() }
    try await bannerFixture.wait {
      bannerFixture.element(identifier: "knowledge-long-document-banner-test") != nil
    }
    XCTAssertNotNil(bannerFixture.element(identifier: "knowledge-long-document-banner-test"))
  }

  func testAIChatStarterPromptsAndCommandPaletteFooterAndSyntax() async throws {
    let draftPrompts = AIChatStarterPromptItem.items(hasDraft: true)
    let generalPrompts = AIChatStarterPromptItem.items(hasDraft: false)
    XCTAssertEqual(draftPrompts.count, 4)
    XCTAssertEqual(generalPrompts.count, 3)

    XCTAssertEqual(
      WorkspaceCommandPaletteArticleControls.appendingSyntaxToken("title:", to: "Swift"),
      "Swift title:"
    )
    XCTAssertEqual(
      WorkspaceCommandPaletteArticleControls.appendingSyntaxToken("status:draft ", to: ""),
      "status:draft "
    )

    let footer = WorkspaceCommandPaletteFooterBar(resultCount: 8)
    let fixture = EditorAccessibilityFixture(footer, width: 620, height: 60)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "workspace-command-palette-footer") != nil
    }
    XCTAssertNotNil(fixture.element(identifier: "workspace-command-palette-footer"))
  }

  func testRepositoryDiffParsingAndFiltering() {
    let sampleDiff = """
      diff --git a/content/post.md b/content/post.md
      index 1111111..2222222 100644
      --- a/content/post.md
      +++ b/content/post.md
      @@ -1,3 +1,4 @@
       title = "Hello"
      -draft = true
      +draft = false
      +tags = ["swift"]
      """
    let summary = RepositoryDiffPresentation.parse(sampleDiff)
    XCTAssertEqual(summary.addedCount, 2)
    XCTAssertEqual(summary.removedCount, 1)
    XCTAssertTrue(summary.lines.contains { $0.kind == .hunkHeader })
    XCTAssertTrue(summary.lines.contains { $0.kind == .metadata })

    let filtered = RepositoryDiffPresentation.filteredLines(summary.lines, searchText: "tags")
    XCTAssertEqual(filtered.count, 1)
    XCTAssertEqual(filtered.first?.kind, .addition)
  }

  func testContentMigrationNoticeMessagesAndReviewFilters() {
    XCTAssertFalse(ContentMigrationNotice.ready.isError)
    XCTAssertTrue(ContentMigrationNotice.fileTooLarge.isError)
    XCTAssertTrue(ContentMigrationNotice.completed(inserted: 3, updated: 2).message.contains("3"))
    XCTAssertEqual(
      ContentMigrationReviewFilter.allCases.map(\.rawValue),
      ["all", "importable", "conflicts", "unchanged"]
    )
  }

  func testKnowledgeImportWebURLHelperNormalizesAndValidates() {
    XCTAssertNil(KnowledgeImportWebURLHelper.validationHint(for: ""))
    XCTAssertNil(KnowledgeImportWebURLHelper.validationHint(for: "https://example.com/post"))
    XCTAssertEqual(
      KnowledgeImportWebURLHelper.normalizedHTTPSCandidate(for: "http://example.com/post"),
      "https://example.com/post"
    )
    XCTAssertEqual(
      KnowledgeImportWebURLHelper.normalizedHTTPSCandidate(for: "example.com/post"),
      "https://example.com/post"
    )
    XCTAssertNotNil(KnowledgeImportWebURLHelper.validationHint(for: "http://example.com/post"))
    XCTAssertNotNil(KnowledgeImportWebURLHelper.validationHint(for: "not a url"))
  }

  func testPhase13RSSCompilationFeedOverridesSmartViewAndRegexHelpers() throws {
    let highlight = RSSArticleHighlight(
      articleID: "article-1",
      text: "Structured concurrency simplifies cancellation.",
      note: "Important takeaway",
      tags: ["swift", "concurrency"],
      color: .amber
    )
    let entry1 = RSSHighlightCompilationArticleEntry(
      articleID: "article-1",
      articleTitle: "Swift Concurrency Deep Dive",
      articleLink: URL(string: "https://example.com/swift"),
      feedTitle: "Swift Weekly",
      publishedAt: nil,
      highlights: [highlight]
    )
    let entry2 = RSSHighlightCompilationArticleEntry(
      articleID: "article-2",
      articleTitle: "Design Systems on macOS",
      articleLink: URL(string: "https://example.com/design"),
      feedTitle: "UI Journal",
      publishedAt: nil,
      highlights: []
    )
    XCTAssertEqual(
      RSSHighlightCompilationFormatter.filterEntries([entry1, entry2], searchText: "takeaway")
        .map(\.articleID),
      ["article-1"]
    )
    XCTAssertEqual(
      RSSHighlightCompilationFormatter.filterEntries([entry1, entry2], searchText: "UI Journal")
        .map(\.articleID),
      ["article-2"]
    )

    let feedURL = try XCTUnwrap(URL(string: "https://example.com/feed.xml"))
    let feed = RSSFeed(
      title: "Example",
      url: feedURL,
      autoFullTextOverride: true,
      customRefreshIntervalMinutes: 30
    )
    var draft = RSSFeedSettingsDraft(feed: feed)
    XCTAssertTrue(draft.hasCustomOverrides)
    draft.resetOverridesToGlobal()
    XCTAssertFalse(draft.hasCustomOverrides)
    XCTAssertEqual(draft.customRefreshMinutes, 0)

    XCTAssertEqual(
      RSSSmartViewEditorSheet.appendingQueryToken("AND", to: "swift"),
      "swift AND"
    )
    XCTAssertEqual(
      RSSSmartViewEditorSheet.appendingQueryToken("\"phrase\"", to: "  "),
      "\"phrase\""
    )

    XCTAssertNil(
      RSSAutomationRuleEditorSheet.regexValidationMessage(
        pattern: "[unclosed",
        mode: .contains
      )
    )
    XCTAssertNil(
      RSSAutomationRuleEditorSheet.regexValidationMessage(
        pattern: "^Swift\\s+6$",
        mode: .regex
      )
    )
    XCTAssertNotNil(
      RSSAutomationRuleEditorSheet.regexValidationMessage(
        pattern: "[unclosed",
        mode: .regex
      )
    )
  }
}
