import AppKit
import Foundation
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

@MainActor
final class RSSReaderEnhancementViewsUITests: XCTestCase {
  func testFeedIconsLoadOnlyValidatedLocalBytesAndInvalidateReplacedFiles() async throws {
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = cache.appendingPathComponent("favicons")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: cache) }
    let feedID = UUID()
    let svg = directory.appendingPathComponent("\(feedID.uuidString).svg")
    let remote = RSSFeedIconView.Source(cachedFileURL: URL(string: "https://example.invalid/icon"))
    let remoteImage = await remote.load()
    XCTAssertNil(remoteImage)
    let source = RSSFeedIconView.Source(cachedFileURL: nil, feedID: feedID, cacheDirectory: cache)
    let missing = await source.load()
    XCTAssertNil(missing)
    let valid = """
      <svg xmlns="http://www.w3.org/2000/svg" width="512" height="256">
        <rect width="512" height="256" fill="blue"/>
      </svg>
      """
    try Data(valid.utf8).write(to: svg, options: .atomic)
    let icon = await source.load()
    XCTAssertEqual(icon?.value.width, 64)
    XCTAssertEqual(icon?.value.height, 32)
    let cached = RSSFeedIconView.Source(cachedFileURL: svg)
    let repeated = await cached.load()
    XCTAssertTrue(icon?.value === repeated?.value)
    try Data("<svg><script>bad()</script></svg>".utf8).write(to: svg, options: .atomic)
    let rejected = await cached.load()
    XCTAssertNil(rejected)
    XCTAssertTrue(FileManager.default.fileExists(atPath: svg.path))
  }

  func testFeedSettingsSheetTriStateOverridesDraftAndValidation() async throws {
    XCTAssertEqual(RSSFeedTriStateOverride(optionalBool: nil), .followGlobal)
    XCTAssertEqual(RSSFeedTriStateOverride(optionalBool: true), .enabled)
    XCTAssertEqual(RSSFeedTriStateOverride(optionalBool: false), .disabled)
    XCTAssertNil(RSSFeedTriStateOverride.followGlobal.optionalBool)
    XCTAssertEqual(RSSFeedTriStateOverride.enabled.optionalBool, true)
    XCTAssertEqual(RSSFeedTriStateOverride.disabled.optionalBool, false)
    for option in RSSFeedTriStateOverride.allCases {
      XCTAssertFalse(option.title.isEmpty)
    }

    let feed = RSSFeed(
      title: "原始订阅标题",
      url: try XCTUnwrap(URL(string: "https://example.com/feed.xml")),
      folder: "工程",
      customTitle: "我的订阅",
      isPinned: false,
      isPaused: false,
      isMutedFromUnreadCounts: false,
      isVIP: false,
      autoFullTextOverride: true,
      autoTranslateOverride: false,
      customRefreshIntervalMinutes: 30
    )
    var savedDrafts: [RSSFeedSettingsDraft] = []
    let sheet = RSSFeedSettingsSheet(
      feed: feed,
      availableFolders: ["工程", "新闻"]
    ) { draft in
      savedDrafts.append(draft)
    }
    let fixture = EditorAccessibilityFixture(sheet, width: 560, height: 520)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "rss-feed-settings-save") != nil
    }
    try fixture.press(identifier: "rss-feed-settings-pinned")
    try fixture.press(identifier: "rss-feed-settings-vip")
    try fixture.press(identifier: "rss-feed-settings-paused")
    try fixture.press(identifier: "rss-feed-settings-muted")
    try fixture.press(identifier: "rss-feed-settings-save")

    try await fixture.wait { savedDrafts.count == 1 }
    let saved = try XCTUnwrap(savedDrafts.first)
    XCTAssertEqual(saved.customTitle, "我的订阅")
    XCTAssertEqual(saved.folder, "工程")
    XCTAssertTrue(saved.isPinned)
    XCTAssertTrue(saved.isVIP)
    XCTAssertTrue(saved.isPaused)
    XCTAssertTrue(saved.isMutedFromUnreadCounts)
    XCTAssertEqual(saved.autoFullText, .enabled)
    XCTAssertEqual(saved.autoTranslate, .disabled)
    XCTAssertEqual(saved.customRefreshMinutes, 30)

    let failingSheet = RSSFeedSettingsSheet(
      feed: feed,
      availableFolders: []
    ) { _ in
      throw RSSReaderError.persistence("保存订阅设置失败")
    }
    let errorFixture = EditorAccessibilityFixture(failingSheet, width: 560, height: 520)
    defer { errorFixture.tearDown() }
    try await errorFixture.wait {
      errorFixture.element(identifier: "rss-feed-settings-save") != nil
    }
    try errorFixture.press(identifier: "rss-feed-settings-save")
    try await errorFixture.wait {
      hasAccessibleText("保存订阅设置失败", in: errorFixture)
    }
    try errorFixture.press(identifier: "rss-feed-settings-cancel")
  }

  func testSmartViewEditorSheetCreateEditAndDeleteFlows() async throws {
    XCTAssertEqual(
      RSSSmartViewEditorSheet.parseTags("Swift， macOS , AI , "),
      ["Swift", "macOS", "AI"]
    )

    var createdViews: [RSSSmartView] = []
    let createSheet = RSSSmartViewEditorSheet(
      existingView: nil,
      availableFolders: ["精选"]
    ) { view in
      createdViews.append(view)
    }
    XCTAssertEqual(createSheet.builtSmartView().kind, .custom)
    let createFixture = EditorAccessibilityFixture(createSheet, width: 540, height: 560)
    defer { createFixture.tearDown() }

    let nameField = try XCTUnwrap(
      createFixture.element(identifier: "rss-smart-view-name")
    )
    try nameField.enterText("周末深读")
    try createFixture.press(identifier: "rss-smart-view-unread")
    try createFixture.press(identifier: "rss-smart-view-starred")
    try createFixture.press(identifier: "rss-smart-view-highlights")
    try createFixture.press(identifier: "rss-smart-view-audio")
    try await createFixture.wait {
      createFixture.element(identifier: "rss-smart-view-save")?.isAccessibilityEnabled() == true
    }
    try createFixture.press(identifier: "rss-smart-view-save")
    try await createFixture.wait { createdViews.count == 1 }
    XCTAssertEqual(createdViews.first?.name, "周末深读")
    XCTAssertTrue(createdViews.first?.unreadOnly == true)

    let existing = RSSSmartView(
      name: "待清理视图",
      iconName: "tag",
      unreadOnly: true,
      publishedWithinDays: 7,
      tags: ["Swift"],
      query: "Concurrency"
    )
    var deletedIDs: [UUID] = []
    let editSheet = RSSSmartViewEditorSheet(
      existingView: existing,
      availableFolders: ["精选"],
      onSave: { _ in throw RSSReaderError.persistence("智能视图保存校验失败") },
      onDelete: { deletedIDs.append($0) }
    )
    let editFixture = EditorAccessibilityFixture(editSheet, width: 540, height: 560)
    defer { editFixture.tearDown() }
    try await editFixture.wait {
      editFixture.element(identifier: "rss-smart-view-save") != nil
    }
    try editFixture.press(identifier: "rss-smart-view-save")
    try await editFixture.wait {
      hasAccessibleText("智能视图保存校验失败", in: editFixture)
    }
    try editFixture.press(identifier: "rss-smart-view-delete")
    try await editFixture.wait { deletedIDs == [existing.id] }
  }

  func testAutomationRuleEditorSheetAndGovernanceSettingsSectionInteractions() async throws {
    let suiteName = "RSSGovernanceUITests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(
      false,
      forKey: RSSReaderUserPreferences.crossFeedDeduplicationEnabledKey
    )
    defaults.set(true, forKey: RSSReaderUserPreferences.vipNotificationsEnabledKey)
    defaults.set(false, forKey: RSSReaderUserPreferences.menuBarPeekEnabledKey)

    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSGovernanceUITest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { removeItemIfExists(rootURL) }

    let dbURL = rootURL.appendingPathComponent("reader.sqlite")
    let store = RSSReaderStore(
      fileURL: dbURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: defaults
    )
    let feedID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/gov.xml")),
      title: "工程精选"
    )
    let db = try RSSReaderDatabase(fileURL: dbURL)
    try db.upsertArticles([
      RSSArticle(
        id: "gov-art-1",
        feedID: feedID,
        title: "Swift 规则命中文章",
        contentHTML: "<p>正文</p>"
      )
    ])
    let loadedStore = RSSReaderStore(
      fileURL: dbURL,
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: defaults
    )
    XCTAssertNotNil(loadedStore.articleHeader(id: "gov-art-1"))
    let existingRule = RSSAutomationRule(
      name: "Swift 标签规则",
      isEnabled: true,
      targetFeedIDs: [],
      matchField: .title,
      matchMode: .contains,
      pattern: "Swift",
      actionKind: .addTag,
      actionTag: "精选"
    )
    try loadedStore.upsertAutomationRule(existingRule)

    for field in RSSAutomationRule.MatchField.allCases {
      XCTAssertFalse(RSSAutomationRuleEditorSheet.fieldTitle(field).isEmpty)
    }
    for mode in RSSAutomationRule.MatchMode.allCases {
      XCTAssertFalse(RSSAutomationRuleEditorSheet.modeTitle(mode).isEmpty)
    }
    for action in RSSAutomationRule.ActionKind.allCases {
      XCTAssertFalse(RSSAutomationRuleEditorSheet.actionTitle(action).isEmpty)
    }
    XCTAssertTrue(RSSAutomationRuleEditorSheet.ruleSummary(for: existingRule).contains("精选"))
    let starRule = RSSAutomationRule(
      name: "标星规则",
      matchField: .body,
      matchMode: .regex,
      pattern: "SQLite",
      actionKind: .star
    )
    XCTAssertTrue(RSSAutomationRuleEditorSheet.ruleSummary(for: starRule).contains("→"))

    let ruleFixture = EditorAccessibilityFixture(
      RSSAutomationRuleEditorSheet(store: loadedStore),
      width: 780,
      height: 540
    )
    defer { ruleFixture.tearDown() }

    try await ruleFixture.wait {
      ruleFixture.element(identifier: "rss-automation-run-now") != nil
    }
    try ruleFixture.press(identifier: "rss-automation-run-now")
    try await ruleFixture.wait {
      loadedStore.articleHeader(id: "gov-art-1")?.tags.contains("精选") == true
    }

    try ruleFixture.press(identifier: "rss-automation-edit-\(existingRule.id.uuidString)")
    try await ruleFixture.wait {
      ruleFixture.element(identifier: "rss-automation-cancel-edit") != nil
    }
    try ruleFixture.press(identifier: "rss-automation-cancel-edit")

    let nameField = try XCTUnwrap(ruleFixture.element(identifier: "rss-automation-name"))
    try nameField.enterText("通知规则")
    let patternField = try XCTUnwrap(ruleFixture.element(identifier: "rss-automation-pattern"))
    try patternField.enterText("命中文章")
    try await ruleFixture.wait {
      ruleFixture.element(identifier: "rss-automation-submit")?.isAccessibilityEnabled() == true
    }
    try ruleFixture.press(identifier: "rss-automation-submit")
    try await ruleFixture.wait { loadedStore.automationRules.count == 2 }

    try ruleFixture.press(identifier: "rss-automation-toggle-\(existingRule.id.uuidString)")
    try await ruleFixture.wait {
      loadedStore.automationRules.first(where: { $0.id == existingRule.id })?.isEnabled == false
    }
    try ruleFixture.press(identifier: "rss-automation-delete-\(existingRule.id.uuidString)")
    try await ruleFixture.wait { loadedStore.automationRules.count == 1 }
    try ruleFixture.press(identifier: "rss-automation-done")

    let govFixture = EditorAccessibilityFixture(
      Form {
        RSSGovernanceSettingsSection(store: loadedStore)
      }
      .formStyle(.grouped)
      .defaultAppStorage(defaults),
      width: 600,
      height: 360
    )
    defer { govFixture.tearDown() }
    try await govFixture.wait {
      govFixture.element(identifier: "rss-cross-feed-deduplication") != nil
    }
    try govFixture.press(identifier: "rss-cross-feed-deduplication")
    try govFixture.press(identifier: "rss-vip-notifications")
    try govFixture.press(identifier: "rss-menu-bar-peek")
    try await govFixture.wait {
      loadedStore.crossFeedDeduplicationEnabled
        && !loadedStore.vipNotificationsEnabled
        && loadedStore.menuBarPeekEnabled
    }
    try govFixture.press(identifier: "rss-manage-automation-rules")
  }

  func testReaderEnhancementControlsLightBoxAISummaryAnnotationAndFeedbackViews() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSEnhancementViews-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { removeItemIfExists(rootURL) }

    // Write valid 1x1 PNG file for Lightbox & RSSFeedIconView
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 2,
        pixelsHigh: 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      )
    )
    let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let pngURL = rootURL.appendingPathComponent("cached.png")
    try pngData.write(to: pngURL)
    let cachedIcon = await RSSFeedIconView.Source(cachedFileURL: pngURL).load()
    XCTAssertNotNil(cachedIcon)

    // Write valid silent WAV file for RSSAudioEnclosurePlayerBar
    let wavURL = rootURL.appendingPathComponent("episode.wav")
    var wav = Data()
    wav.append(contentsOf: "RIFF".utf8)
    wav.append(contentsOf: withUnsafeBytes(of: UInt32(44).littleEndian, Array.init))
    wav.append(contentsOf: "WAVE".utf8)
    wav.append(contentsOf: "fmt ".utf8)
    wav.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian, Array.init))
    wav.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
    wav.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
    wav.append(contentsOf: withUnsafeBytes(of: UInt32(8000).littleEndian, Array.init))
    wav.append(contentsOf: withUnsafeBytes(of: UInt32(16000).littleEndian, Array.init))
    wav.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian, Array.init))
    wav.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian, Array.init))
    wav.append(contentsOf: "data".utf8)
    wav.append(contentsOf: withUnsafeBytes(of: UInt32(8).littleEndian, Array.init))
    wav.append(Data(count: 8))
    try wav.write(to: wavURL)

    // 1. Lightbox sheet
    var savedImages: [(URL, String)] = []
    let lightboxFixture = EditorAccessibilityFixture(
      RSSArticleImageLightboxSheet(
        image: RSSArticleTappedImage(src: pngURL.absoluteString, alt: "架构图"),
        articleTitle: "系统设计文章",
        onSaveToKnowledge: { url, alt in
          savedImages.append((url, alt))
        }
      ),
      width: 720,
      height: 580
    )
    defer { lightboxFixture.tearDown() }
    try await lightboxFixture.wait {
      lightboxFixture.element(identifier: "rss-lightbox-zoom-in") != nil
    }
    try lightboxFixture.press(identifier: "rss-lightbox-zoom-in")
    try lightboxFixture.press(identifier: "rss-lightbox-zoom-reset")
    try lightboxFixture.press(identifier: "rss-lightbox-zoom-out")
    try lightboxFixture.press(identifier: "rss-lightbox-save-to-knowledge")
    try await lightboxFixture.wait { savedImages.count == 1 }
    XCTAssertEqual(savedImages.first?.0, pngURL)
    XCTAssertEqual(savedImages.first?.1, "架构图")
    try lightboxFixture.press(identifier: "rss-lightbox-close")

    // 2. Enhancement Strip (TOC + FindBar + Audio + AI Summary)
    let article = RSSArticle(
      id: "strip-article",
      feedID: UUID(),
      title: "增强工具条测试文章",
      link: try XCTUnwrap(URL(string: "https://example.com/strip")),
      contentHTML: "<h1>第一章</h1><h2>1.1 小节</h2><h3>细节</h3><h4>脚注</h4>",
      enclosures: [
        RSSArticleEnclosure(
          url: wavURL,
          mimeType: "audio/wav",
          durationSeconds: 30,
          title: "测试播客",
          kind: .audio
        )
      ]
    )
    let summary = RSSArticleAISummary(
      articleID: article.id,
      bullets: ["要点一", "要点二"],
      thesis: "核心结论：原生能力可离线协同。",
      suggestedTags: ["SwiftUI", "RSS"],
      model: "gpt-4o-mini",
      providerName: "OpenAI",
      contentHash: "hash-1"
    )

    struct StripHarness: View {
      let article: RSSArticle
      let summary: RSSArticleAISummary
      @State var showsFindBar = true
      @State var findQuery = "测试"
      @State var showsAISummaryCard = true
      let onHeading: (Int) -> Void
      let onStepFind: (Int) -> Void
      let onGenerate: () -> Void
      let onApplyTags: ([String]) -> Void

      var body: some View {
        RSSReaderEnhancementStrip(
          article: article,
          headings: [
            RSSArticleHeading(id: 0, level: 1, title: "第一章"),
            RSSArticleHeading(id: 1, level: 2, title: "1.1 小节"),
            RSSArticleHeading(id: 2, level: 3, title: "细节"),
            RSSArticleHeading(id: 3, level: 4, title: "脚注"),
          ],
          showsFindBar: $showsFindBar,
          findQuery: $findQuery,
          findTotalMatches: 4,
          findCurrentMatch: 2,
          showsAISummaryCard: $showsAISummaryCard,
          aiSummary: summary,
          isGeneratingAISummary: false,
          aiSummaryError: nil,
          onSelectHeading: { onHeading($0.id) },
          onStepFind: onStepFind,
          onCloseFind: { showsFindBar = false },
          onGenerateAISummary: onGenerate,
          onApplySuggestedTags: onApplyTags
        )
        .padding()
      }
    }

    var selectedHeadings: [Int] = []
    var findSteps: [Int] = []
    var generateCount = 0
    var appliedTags: [[String]] = []
    let stripFixture = EditorAccessibilityFixture(
      StripHarness(
        article: article,
        summary: summary,
        onHeading: { selectedHeadings.append($0) },
        onStepFind: { findSteps.append($0) },
        onGenerate: { generateCount += 1 },
        onApplyTags: { appliedTags.append($0) }
      ),
      width: 680,
      height: 520
    )
    defer { stripFixture.tearDown() }

    try await stripFixture.wait {
      stripFixture.element(identifier: "rss-reader-find-next") != nil
    }
    try stripFixture.press(identifier: "rss-reader-find-next")
    try stripFixture.press(identifier: "rss-reader-find-previous")
    try stripFixture.press(identifier: "rss-ai-summary-generate")
    try stripFixture.press(identifier: "rss-ai-summary-apply-tags")
    try stripFixture.press(identifier: "rss-audio-play-toggle")
    try stripFixture.press(identifier: "rss-reader-toc-button")
    try await stripFixture.wait {
      stripFixture.element(identifier: "rss-reader-toc-item-0", includePopovers: true) != nil
    }
    try stripFixture.press(identifier: "rss-reader-toc-item-0", includePopovers: true)
    try stripFixture.press(identifier: "rss-reader-find-close")
    try await stripFixture.wait {
      stripFixture.element(identifier: "rss-reader-find-bar") == nil
    }
    try stripFixture.press(identifier: "rss-reader-toggle-find")
    try await stripFixture.wait {
      stripFixture.element(identifier: "rss-reader-find-bar") != nil
    }
    try stripFixture.press(identifier: "rss-reader-toggle-ai-summary")
    try stripFixture.press(identifier: "rss-reader-toggle-ai-summary")

    XCTAssertEqual(findSteps, [1, -1])
    XCTAssertEqual(generateCount, 1)
    XCTAssertEqual(appliedTags, [["SwiftUI", "RSS"]])
    XCTAssertEqual(selectedHeadings, [0])

    // 3. Annotation popover + AI summary generating/error/empty + Feedback & Undo + FailureBanner + FeedIcon + Sidebar rows
    let highlight = RSSArticleHighlight(
      articleID: article.id,
      text: "被高亮的正文句子",
      note: "附带批注说明",
      tags: ["架构"]
    )
    var editedTagsCount = 0
    var deletedHighlightIDs: [UUID] = []
    var closedAnnotation = false
    let annotationFixture = EditorAccessibilityFixture(
      RSSReaderAnnotationSummaryPopover(
        article: article,
        highlights: [highlight],
        onEditTags: { editedTagsCount += 1 },
        onDeleteHighlight: { deletedHighlightIDs.append($0) },
        onClose: { closedAnnotation = true }
      ),
      width: 440,
      height: 380
    )
    defer { annotationFixture.tearDown() }
    try await annotationFixture.wait {
      annotationFixture.element(identifier: "rss-annotation-edit-tags") != nil
    }
    try annotationFixture.press(identifier: "rss-annotation-edit-tags")
    try annotationFixture.press(identifier: "rss-annotation-delete-\(highlight.id.uuidString)")
    try annotationFixture.press(identifier: "rss-annotation-close")
    XCTAssertEqual(editedTagsCount, 1)
    XCTAssertEqual(deletedHighlightIDs, [highlight.id])
    XCTAssertTrue(closedAnnotation)

    var feedbackDismissed = false
    var undoDeleted = false
    var undoBatch = false
    var openedNetSettings = false
    var retried = false
    let miscView = VStack {
      RSSAISummaryCardView(
        summary: nil,
        isGenerating: true,
        errorMessage: nil,
        onGenerate: {},
        onApplySuggestedTags: { _ in }
      )
      RSSAISummaryCardView(
        summary: nil,
        isGenerating: false,
        errorMessage: "模型未配置",
        onGenerate: {},
        onApplySuggestedTags: { _ in }
      )
      RSSAISummaryCardView(
        summary: nil,
        isGenerating: false,
        errorMessage: nil,
        onGenerate: {},
        onApplySuggestedTags: { _ in }
      )
      RSSFeedIconView(
        source: .init(cachedFileURL: pngURL),
        fallbackSystemImage: "checkmark.circle.fill",
        fallbackTint: .green
      )
      RSSFeedIconView(
        source: .init(cachedFileURL: URL(string: "https://example.com/favicon.png")),
        fallbackSystemImage: "circle.dashed",
        fallbackTint: .gray
      )
      RSSFullTextFailureBanner(
        failure: RSSFullTextFailurePresentation(error: RSSReaderError.privateNetworkAccessDenied),
        onRetry: { retried = true },
        onOpenOriginal: {},
        onOpenNetworkSettings: { openedNetSettings = true }
      )
      RSSWorkflowFeedback(message: "操作完成") {
        feedbackDismissed = true
      }
      RSSUndoToastOverlay(
        canUndoLastDeletion: true,
        canUndoLastBatchRead: true,
        undoLastDeletion: { undoDeleted = true },
        undoLastBatchRead: { undoBatch = true }
      )
    }
    let miscFixture = EditorAccessibilityFixture(miscView, width: 620, height: 680)
    defer { miscFixture.tearDown() }
    try await miscFixture.wait {
      miscFixture.element(identifier: "rss-feedback-dismiss") != nil
    }
    try miscFixture.press(identifier: "rss-feedback-dismiss")
    try miscFixture.press(identifier: "rss-undo-batch-read")
    try miscFixture.press(identifier: "rss-undo-deletion")
    try miscFixture.press(identifier: "rss-open-network-settings")
    XCTAssertTrue(feedbackDismissed)
    XCTAssertTrue(undoDeleted)
    XCTAssertTrue(undoBatch)
    XCTAssertTrue(openedNetSettings)
    XCTAssertFalse(retried)
  }

  func testSidebarSectionsFeedRowStatusesAndActions() async throws {
    let suiteName = "RSSSidebarRowTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSSidebarRow-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { removeItemIfExists(rootURL) }

    let store = RSSReaderStore(
      fileURL: rootURL.appendingPathComponent("reader.sqlite"),
      fetchOperation: { _, _, _ in
        RSSFeedFetchResult(
          parsedFeed: nil,
          responseURL: nil,
          etag: nil,
          lastModified: nil,
          notModified: true
        )
      },
      userDefaults: defaults
    )
    let feedID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/sidebar.xml")),
      title: "侧边栏测试源"
    )
    let feed = try XCTUnwrap(store.feeds.first(where: { $0.id == feedID }))

    let now = Date()
    let pausedStatus = RSSSidebarFeedRow.secondaryStatus(
      for: RSSFeed(title: "Paused", url: feed.url, isPaused: true),
      now: now
    )
    XCTAssertFalse(pausedStatus.isFailure)
    XCTAssertTrue(pausedStatus.text.contains("暂停"))

    let healthyStatus = RSSSidebarFeedRow.secondaryStatus(
      for: RSSFeed(
        title: "Healthy",
        url: feed.url,
        lastUpdatedAt: now.addingTimeInterval(-120)
      ),
      now: now
    )
    XCTAssertFalse(healthyStatus.isFailure)
    XCTAssertTrue(healthyStatus.text.contains("上次成功刷新"))

    let neverStatus = RSSSidebarFeedRow.secondaryStatus(
      for: RSSFeed(title: "Never", url: feed.url),
      now: now
    )
    XCTAssertFalse(neverStatus.isFailure)

    let actionIssue = RSSFeedIssue(
      stage: .validation,
      category: .invalidAddress,
      retryStrategy: .requiresAction,
      retryAt: nil,
      userMessage: "页面不存在"
    )
    let requiresActionFeed = RSSFeed(
      title: "ErrAction",
      url: feed.url,
      lastError: "404",
      lastIssue: actionIssue
    )
    XCTAssertTrue(
      RSSSidebarFeedRow.secondaryStatus(for: requiresActionFeed, now: now).isFailure
    )

    let manualIssue = RSSFeedIssue(
      stage: .response,
      category: .permissionDenied,
      retryStrategy: .manual,
      retryAt: nil,
      userMessage: "禁止访问"
    )
    XCTAssertTrue(
      RSSSidebarFeedRow.secondaryStatus(
        for: RSSFeed(title: "ErrManual", url: feed.url, lastIssue: manualIssue),
        now: now
      ).text.contains("手动重试")
    )

    let noneIssue = RSSFeedIssue(
      stage: .response,
      category: .serverUnavailable,
      retryStrategy: .none,
      retryAt: nil,
      userMessage: "错误"
    )
    XCTAssertTrue(
      RSSSidebarFeedRow.secondaryStatus(
        for: RSSFeed(title: "ErrNone", url: feed.url, lastIssue: noneIssue),
        now: now
      ).isFailure
    )

    let pastRetryFeed = RSSFeed(
      title: "ErrPastRetry",
      url: feed.url,
      lastError: "临时错误",
      nextRetryAt: now.addingTimeInterval(-60)
    )
    XCTAssertTrue(
      RSSSidebarFeedRow.secondaryStatus(for: pastRetryFeed, now: now).text.contains("等待后台刷新")
    )

    let futureRetryFeed = RSSFeed(
      title: "ErrFutureRetry",
      url: feed.url,
      lastError: "限流",
      nextRetryAt: now.addingTimeInterval(600)
    )
    XCTAssertTrue(
      RSSSidebarFeedRow.secondaryStatus(for: futureRetryFeed, now: now).text.contains("自动重试")
    )

    // togglePinned success + nonexistent error report
    RSSSidebarFeedRow.togglePinned(for: feed, store: store)
    XCTAssertTrue(store.feeds.first(where: { $0.id == feedID })?.isPinned == true)
    var reportedErrors: [String] = []
    RSSSidebarFeedRow.togglePinned(
      for: RSSFeed(id: UUID(), title: "Missing", url: feed.url),
      store: store,
      onReportError: { reportedErrors.append($0) }
    )
    XCTAssertEqual(reportedErrors.count, 1)

    // deleteSmartView helper & presentation
    let smartView = RSSSmartView(name: "待删除视图", unreadOnly: true)
    try store.upsertSmartView(smartView)
    let presentation = RSSReaderPresentationState()
    var selectedScope: RSSArticleScope? = .smartView(smartView.id)
    let scopeBinding = Binding<RSSArticleScope?>(
      get: { selectedScope },
      set: { selectedScope = $0 }
    )
    RSSFeedSidebar.deleteSmartView(
      smartView,
      store: store,
      presentation: presentation,
      selectedScope: scopeBinding
    )
    XCTAssertEqual(selectedScope, .all)
    XCTAssertFalse(store.smartViews.contains(where: { $0.id == smartView.id }))

    // Host RSSSidebarSmartViewsSection & RSSSidebarFeedRow
    let customView = RSSSmartView(name: "自定义", unreadOnly: true)
    let hostedFeed = try XCTUnwrap(store.feeds.first)
    let listFixture = EditorAccessibilityFixture(
      List {
        RSSSidebarSmartViewsSection(
          smartViews: [customView],
          onEditSmartView: { _ in },
          onDeleteSmartView: { _ in }
        )
        RSSSidebarFeedRow(
          store: store,
          feed: hostedFeed,
          unreadCount: 3,
          now: now,
          editFeedSettings: { _ in },
          editFeedAddress: { _ in },
          removeFeed: { _ in }
        )
      },
      width: 320,
      height: 420
    )
    defer { listFixture.tearDown() }
    try await listFixture.wait {
      hasAccessibleText("自定义", in: listFixture)
    }
    XCTAssertTrue(hasAccessibleText("自定义", in: listFixture))
  }

  func testAutomationRuleEmptyAndErrorsSmartViewDeleteErrorAndSidebarContextMenus() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for UI interaction")
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSUIEdgeBranches-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let suiteName = "RSSUIEdgeBranches.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sqliteURL = root.appendingPathComponent("rss.sqlite")
    let store = RSSReaderStore(fileURL: sqliteURL, userDefaults: defaults)
    let feed = RSSFeed(
      title: "VIP Feed",
      url: try XCTUnwrap(URL(string: "https://vip.example.com/feed.xml")),
      isPinned: false,
      isPaused: true,
      isVIP: true
    )

    // 1. RSSAutomationRuleEditorSheet empty state, create, edit/cancel, and persistence errors
    let emptyStore = RSSReaderStore(
      fileURL: root.appendingPathComponent("empty-rules.sqlite"),
      userDefaults: defaults
    )
    let autoFixture = EditorAccessibilityFixture(
      RSSAutomationRuleEditorSheet(store: emptyStore),
      width: 780,
      height: 540
    )
    defer { autoFixture.tearDown() }
    try await autoFixture.wait {
      autoFixture.element(identifier: "rss-automation-new") != nil
    }
    try autoFixture.press(identifier: "rss-automation-new")
    let nameField = try XCTUnwrap(autoFixture.element(identifier: "rss-automation-name"))
    try nameField.enterText("Swift规则")
    let patternField = try XCTUnwrap(autoFixture.element(identifier: "rss-automation-pattern"))
    try patternField.enterText("Swift")
    try autoFixture.press(identifier: "rss-automation-submit")
    try await autoFixture.wait {
      !emptyStore.automationRules.isEmpty
    }
    if let createdID = emptyStore.automationRules.first?.id.uuidString {
      try autoFixture.press(identifier: "rss-automation-edit-\(createdID)")
      try await autoFixture.wait {
        autoFixture.element(identifier: "rss-automation-cancel-edit") != nil
      }
      try autoFixture.press(identifier: "rss-automation-cancel-edit")
    }

    // Save, delete & run-now persistence errors via read-only directory
    let lockDir = root.appendingPathComponent("locked-db", isDirectory: true)
    try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
    defer {
      _ = try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: lockDir.path)
    }
    let lockedDBURL = lockDir.appendingPathComponent("locked.sqlite")
    let lockedStore = RSSReaderStore(fileURL: lockedDBURL, userDefaults: defaults)
    let validRule = RSSAutomationRule(
      name: "有效规则",
      matchField: .title,
      matchMode: .contains,
      pattern: "Swift",
      actionKind: .star
    )
    try lockedStore.upsertAutomationRule(validRule)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockDir.path)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o444],
      ofItemAtPath: lockedDBURL.path
    )
    defer {
      _ = try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: lockedDBURL.path)
    }

    let lockedAutoFixture = EditorAccessibilityFixture(
      RSSAutomationRuleEditorSheet(store: lockedStore),
      width: 780,
      height: 540
    )
    defer { lockedAutoFixture.tearDown() }
    let deleteRuleID = "rss-automation-delete-\(validRule.id.uuidString)"
    try await lockedAutoFixture.wait {
      lockedAutoFixture.element(identifier: deleteRuleID) != nil
    }
    let lockedName = try XCTUnwrap(lockedAutoFixture.element(identifier: "rss-automation-name"))
    try lockedName.enterText("只读写入失败")
    let lockedPattern = try XCTUnwrap(
      lockedAutoFixture.element(identifier: "rss-automation-pattern")
    )
    try lockedPattern.enterText("fail")
    try lockedAutoFixture.press(identifier: "rss-automation-submit")
    try lockedAutoFixture.press(identifier: deleteRuleID)
    try lockedAutoFixture.press(identifier: "rss-automation-run-now")
    try await Task.sleep(for: .milliseconds(80))

    // 2. RSSSmartViewEditorSheet delete error branch
    enum TestUIError: LocalizedError {
      case forcedDeleteFailure
      var errorDescription: String? { "删除智能视图失败（模拟）" }
    }
    let existingSmartView = RSSSmartView(name: "待删视图", unreadOnly: true, isBuiltIn: false)
    let smartFixture = EditorAccessibilityFixture(
      RSSSmartViewEditorSheet(
        existingView: existingSmartView,
        availableFolders: ["科技"],
        onSave: { _ in },
        onDelete: { _ in throw TestUIError.forcedDeleteFailure }
      ),
      width: 520,
      height: 520
    )
    defer { smartFixture.tearDown() }
    try await smartFixture.wait {
      smartFixture.element(identifier: "rss-smart-view-delete") != nil
    }
    try smartFixture.press(identifier: "rss-smart-view-delete")
    try await smartFixture.wait {
      hasAccessibleText("删除智能视图失败（模拟）", in: smartFixture)
    }

    // 3. RSSReaderAnnotationSummaryPopover empty highlights + non-empty tags
    let taggedArticle = RSSArticle(
      id: "tagged-empty-highlights",
      feedID: feed.id,
      title: "带标签无高亮文章",
      tags: ["Swift", "macOS"]
    )
    let popoverFixture = EditorAccessibilityFixture(
      RSSReaderAnnotationSummaryPopover(
        article: taggedArticle,
        highlights: [],
        onEditTags: {},
        onDeleteHighlight: { _ in },
        onClose: {}
      ),
      width: 420,
      height: 360
    )
    defer { popoverFixture.tearDown() }
    try await popoverFixture.wait {
      hasAccessibleText("暂无高亮与批注", in: popoverFixture)
        && hasAccessibleText("#Swift  #macOS", in: popoverFixture)
    }

    // 4. RSSAISummaryCardView without suggested tags + RSSArticleFindBar 0/0 status
    let summaryNoTags = RSSArticleAISummary(
      articleID: "no-tags",
      bullets: ["要点一"],
      thesis: "无建议标签的论点",
      suggestedTags: [],
      model: "gpt-test",
      providerName: "Mock",
      contentHash: "no-tags-hash"
    )
    let findNoMatchBar = VStack {
      RSSAISummaryCardView(
        summary: summaryNoTags,
        isGenerating: false,
        errorMessage: nil,
        onGenerate: {},
        onApplySuggestedTags: { _ in }
      )
      RSSArticleFindBar(
        query: .constant("missing"),
        totalMatches: 0,
        currentMatchIndex: 0,
        onPrevious: {},
        onNext: {},
        onClose: {}
      )
    }
    let miscFixture = EditorAccessibilityFixture(findNoMatchBar, width: 520, height: 280)
    defer { miscFixture.tearDown() }
    try await miscFixture.wait {
      hasAccessibleText("0/0", in: miscFixture) && hasAccessibleText("无建议标签的论点", in: miscFixture)
    }

    // 5. RSSSidebarFeedRow (VIP + Paused), feedContextMenuItems, smartViewMenuItems, togglePinned
    _ = try store.addFeed(url: feed.url, title: feed.title)
    let addedFeed = try XCTUnwrap(store.feeds.first)
    try store.updateFeedMetadata(
      feedID: addedFeed.id,
      customTitle: addedFeed.customTitle,
      folder: nil,
      isPinned: false,
      isPaused: true,
      isMutedFromUnreadCounts: false,
      isVIP: true,
      autoFullTextOverride: nil,
      autoTranslateOverride: nil,
      customRefreshIntervalMinutes: nil
    )
    let latestFeed = try XCTUnwrap(store.feeds.first)
    var editedSettingsCount = 0
    var editedAddressCount = 0
    var removedCount = 0
    var reportedErrors: [String] = []
    let feedRow = RSSSidebarFeedRow(
      store: store,
      feed: latestFeed,
      unreadCount: 2,
      now: Date(),
      editFeedSettings: { _ in editedSettingsCount += 1 },
      editFeedAddress: { _ in editedAddressCount += 1 },
      removeFeed: { _ in removedCount += 1 },
      onReportError: { reportedErrors.append($0) }
    )
    let menuActionsView = VStack {
      feedRow
      feedRow.feedContextMenuItems(isRefreshing: false)
      RSSSidebarSmartViewsSection.smartViewMenuItems(
        for: existingSmartView,
        onEditSmartView: { _ in editedSettingsCount += 1 },
        onDeleteSmartView: { _ in removedCount += 1 }
      )
    }
    let menuFixture = EditorAccessibilityFixture(menuActionsView, width: 340, height: 480)
    defer { menuFixture.tearDown() }
    try await menuFixture.wait {
      menuFixture.element(identifier: "rss-feed-context-copy-url") != nil
    }
    try menuFixture.press(identifier: "rss-feed-context-refresh")
    try menuFixture.press(identifier: "rss-feed-context-settings")
    try menuFixture.press(identifier: "rss-feed-context-pin")
    try menuFixture.press(identifier: "rss-feed-context-copy-url")
    try menuFixture.press(identifier: "rss-feed-context-edit-url")
    try menuFixture.press(identifier: "rss-feed-context-delete")
    try menuFixture.press(identifier: "rss-smart-view-edit-\(existingSmartView.id.uuidString)")
    try menuFixture.press(identifier: "rss-smart-view-delete-\(existingSmartView.id.uuidString)")
    XCTAssertGreaterThanOrEqual(editedSettingsCount, 2)
    XCTAssertEqual(editedAddressCount, 1)
    XCTAssertEqual(removedCount, 2)

    // togglePinned omitting default onReportError closure with non-existent feed
    let ghostURL = try XCTUnwrap(URL(string: "https://ghost.example.com/rss"))
    RSSSidebarFeedRow.togglePinned(
      for: RSSFeed(title: "Ghost", url: ghostURL),
      store: store
    )
    XCTAssertTrue(reportedErrors.isEmpty)

    // 6. RSSReaderKeyboardTriageModifier mount + toggle isEnabled + unmount
    final class TriageHostState: ObservableObject {
      @Published var isEnabled = true
    }
    struct TriageHostView: View {
      @ObservedObject var state: TriageHostState
      var body: some View {
        Text("Triage Target")
          .padding()
          .rssReaderKeyboardTriage(isEnabled: state.isEnabled) { _ in }
      }
    }
    let triageState = TriageHostState()
    let triageFixture = EditorAccessibilityFixture(
      TriageHostView(state: triageState),
      width: 240,
      height: 120
    )
    defer { triageFixture.tearDown() }
    try await Task.sleep(for: .milliseconds(50))
    triageState.isEnabled = false
    try await Task.sleep(for: .milliseconds(50))
    triageState.isEnabled = true
    try await Task.sleep(for: .milliseconds(50))
  }

  private func hasAccessibleText(_ text: String, in fixture: EditorAccessibilityFixture) -> Bool {
    fixture.elements().contains {
      ($0.accessibilityLabel() ?? "").contains(text)
        || (($0.accessibilityValue() as? String) ?? "").contains(text)
    }
  }

  private func removeItemIfExists(_ url: URL) {
    do {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    } catch {}
  }
}
