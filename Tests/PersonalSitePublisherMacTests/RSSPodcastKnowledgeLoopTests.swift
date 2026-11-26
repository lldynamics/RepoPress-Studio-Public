import AppKit
import Foundation
import PublishingCoreSupport
import SwiftUI
import WebKit
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

@MainActor
final class RSSPodcastKnowledgeLoopTests: XCTestCase {
  func testProgressKeysMigrateWithoutPersistingURLsOrMergingDistinctQueries() throws {
    let suite = "SyntheticURLProgress.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let remote = try XCTUnwrap(URL(string: "https://example.com/audio?id=1&token=fixture-secret"))
    let local = URL(fileURLWithPath: "/private/synthetic/episode.wav")
    let positionsKey = "rssPodcastPlaybackPositionsByURL"
    let orderKey = "rssPodcastPlaybackOrderByURL"
    defaults.set(
      try JSONEncoder().encode([remote.absoluteString: 42.0, local.path: 12.0]),
      forKey: positionsKey)
    defaults.set(try JSONEncoder().encode([remote.absoluteString, local.path]), forKey: orderKey)
    XCTAssertEqual(
      RSSPodcastPlaybackProgressStore.savedPosition(for: remote, defaults: defaults), 42)
    XCTAssertEqual(
      RSSPodcastPlaybackProgressStore.savedPosition(for: local, defaults: defaults), 12)
    XCTAssertEqual(RSSPodcastPlaybackProgressStore.loadOrder(defaults: defaults).count, 2)
    for key in [positionsKey, orderKey] {
      let text = String(decoding: try XCTUnwrap(defaults.data(forKey: key)), as: UTF8.self)
      XCTAssertFalse(text.contains("fixture-secret"))
      XCTAssertFalse(text.contains("example.com"))
      XCTAssertFalse(text.contains("synthetic"))
      XCTAssertTrue(text.contains("sha256:"))
    }
    let other = try XCTUnwrap(URL(string: "https://example.com/audio?id=2&token=fixture-other"))
    RSSPodcastPlaybackProgressStore.recordPosition(
      35, duration: 100, for: other, defaults: defaults)
    XCTAssertEqual(
      RSSPodcastPlaybackProgressStore.savedPosition(for: remote, defaults: defaults), 42)
    XCTAssertEqual(
      RSSPodcastPlaybackProgressStore.savedPosition(for: other, defaults: defaults), 35)
    RSSPodcastPlaybackProgressStore.clearPosition(for: remote, defaults: defaults)
    XCTAssertNil(RSSPodcastPlaybackProgressStore.savedPosition(for: remote, defaults: defaults))
    XCTAssertEqual(
      RSSPodcastPlaybackProgressStore.savedPosition(for: other, defaults: defaults), 35)
  }

  func testCitationPrivacyPreservesOrdinaryQueriesAndExplainsOmittedCredentials() throws {
    let signed = try XCTUnwrap(
      URL(string: "https://example.com/audio?episode=3&X-Amz-Signature=fixture-secret"))
    let ordinary = try XCTUnwrap(URL(string: "https://example.com/article?id=3&page=2"))
    let enclosure = RSSArticleEnclosure(url: signed, mimeType: "audio/mpeg", durationSeconds: 90)
    let plain = RSSPodcastTimestampCitationFormatter.markdown(
      timestampSeconds: 12, enclosure: enclosure,
      context: RSSPodcastEpisodeContext(articleTitle: "Synthetic", articleLink: ordinary))
    XCTAssertTrue(plain.contains(ordinary.absoluteString))
    XCTAssertFalse(plain.contains("fixture-secret"))
    let omitted = RSSPodcastTimestampCitationFormatter.markdown(
      timestampSeconds: 12, enclosure: enclosure,
      context: RSSPodcastEpisodeContext(articleTitle: "Synthetic", articleLink: signed),
      locale: Locale(identifier: "en"))
    XCTAssertFalse(omitted.contains("fixture-secret"))
    XCTAssertFalse(omitted.contains("X-Amz-Signature"))
    XCTAssertTrue(omitted.contains("Source link omitted"))
    let entries = [signed, ordinary].enumerated().map { index, link in
      RSSHighlightCompilationArticleEntry(
        articleID: "synthetic-\(index)", articleTitle: "Synthetic", articleLink: link,
        feedTitle: "Fixture", publishedAt: nil, highlights: [])
    }
    for style in RSSHighlightCompilationStyle.allCases {
      let markdown = RSSHighlightCompilationFormatter.synthesizeMarkdown(
        style: style, entries: entries, locale: Locale(identifier: "zh-Hans"))
      XCTAssertFalse(markdown.contains("fixture-secret"))
      XCTAssertTrue(markdown.contains(ordinary.absoluteString))
      XCTAssertTrue(markdown.contains("来源链接可能包含凭据，已省略。"))
    }
  }

  func testPlaybackControllerCanBeReleasedOffMainActor() async {
    await Task.detached {
      let controller = await MainActor.run {
        RSSAudioEnclosurePlaybackController(
          progressDefaults: UserDefaults(suiteName: "SyntheticLifecycle"))
      }
      withExtendedLifetime(controller) {}
    }.value
  }

  func testPreparedPlaybackControllerCanBeReleasedOffMainActor() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("synthetic.wav")
    try makeSilentWAVData(durationSeconds: 1).write(to: url)
    let suite = "SyntheticPreparedLifecycle.\(UUID().uuidString)"
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    await Task.detached {
      let controller = await MainActor.run {
        let controller = RSSAudioEnclosurePlaybackController(
          progressDefaults: UserDefaults(suiteName: suite))
        controller.prepare(url: url, knownDuration: 1, allowedLocalDirectoryURL: directory)
        return controller
      }
      withExtendedLifetime(controller) {}
    }.value
    await Task.yield()
  }

  func testRSSCoordinatorCanBeReleasedOffMainActor() async {
    await Task.detached {
      let coordinator = await MainActor.run {
        RSSArticleWebView.Coordinator(
          onSelectionChanged: { _ in }, onReadingProgress: { _ in },
          onNavigationError: { _ in }, onFindMatchChanged: { _, _ in }, onImageTapped: { _ in })
      }
      withExtendedLifetime(coordinator) {}
    }.value
  }

  func testPodcastPlaybackRateSkipAndProgressStorePersistenceAndLRUEviction() throws {
    let expectedRates: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    XCTAssertEqual(RSSPodcastPlaybackRate.allCases.map(\.rawValue), expectedRates)
    XCTAssertEqual(RSSPodcastPlaybackRate.threeQuarters.label, "0.75x")
    XCTAssertEqual(RSSPodcastPlaybackRate.double.label, "2.0x")
    XCTAssertEqual(RSSPodcastPlaybackRate.normalized(-1), .normal)
    XCTAssertEqual(RSSPodcastPlaybackRate.normalized(.nan), .normal)
    XCTAssertEqual(RSSPodcastPlaybackRate.normalized(0.6), .threeQuarters)
    XCTAssertEqual(RSSPodcastPlaybackRate.normalized(1.48), .onePointFive)
    XCTAssertEqual(RSSPodcastPlaybackRate.normalized(3.0), .double)
    XCTAssertEqual(RSSPodcastPlaybackRate.threeQuarters.nextRate, .normal)
    XCTAssertEqual(RSSPodcastPlaybackRate.double.nextRate, .threeQuarters)

    let suiteName = "RSSPodcastProgressTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    XCTAssertEqual(RSSPodcastPlaybackProgressStore.loadRate(defaults: defaults), .normal)
    RSSPodcastPlaybackProgressStore.saveRate(.onePointFive, defaults: defaults)
    XCTAssertEqual(RSSPodcastPlaybackProgressStore.loadRate(defaults: defaults), .onePointFive)

    let epURL = try XCTUnwrap(URL(string: "https://cdn.example.com/episodes/42.mp3"))
    RSSPodcastPlaybackProgressStore.recordPosition(
      0.4,
      duration: 600,
      for: epURL,
      defaults: defaults
    )
    XCTAssertNil(RSSPodcastPlaybackProgressStore.savedPosition(for: epURL, defaults: defaults))

    RSSPodcastPlaybackProgressStore.recordPosition(
      142.5,
      duration: 600,
      for: epURL,
      defaults: defaults
    )
    let restored = try XCTUnwrap(
      RSSPodcastPlaybackProgressStore.savedPosition(for: epURL, defaults: defaults)
    )
    XCTAssertEqual(restored, 142.5, accuracy: 0.01)

    // Near completion clears saved progress so finished episodes restart cleanly.
    RSSPodcastPlaybackProgressStore.recordPosition(
      598.5,
      duration: 600,
      for: epURL,
      defaults: defaults
    )
    XCTAssertNil(RSSPodcastPlaybackProgressStore.savedPosition(for: epURL, defaults: defaults))

    // LRU eviction caps stored URLs at maximumEntryCount (256).
    for index in 0..<(RSSPodcastPlaybackProgressStore.maximumEntryCount + 4) {
      let itemURL = try XCTUnwrap(
        URL(string: "https://cdn.example.com/ep-\(index).mp3")
      )
      RSSPodcastPlaybackProgressStore.recordPosition(
        TimeInterval(10 + index),
        duration: 1_200,
        for: itemURL,
        defaults: defaults
      )
    }
    let positions = RSSPodcastPlaybackProgressStore.loadPositions(defaults: defaults)
    XCTAssertEqual(positions.count, RSSPodcastPlaybackProgressStore.maximumEntryCount)
    let oldestURL = try XCTUnwrap(URL(string: "https://cdn.example.com/ep-0.mp3"))
    let newestIndex = RSSPodcastPlaybackProgressStore.maximumEntryCount + 3
    let newestURL = try XCTUnwrap(
      URL(string: "https://cdn.example.com/ep-\(newestIndex).mp3")
    )
    XCTAssertNil(RSSPodcastPlaybackProgressStore.savedPosition(for: oldestURL, defaults: defaults))
    XCTAssertNotNil(
      RSSPodcastPlaybackProgressStore.savedPosition(for: newestURL, defaults: defaults)
    )

    let controller = RSSAudioEnclosurePlaybackController(progressDefaults: defaults)
    XCTAssertEqual(controller.playbackRate, .onePointFive)
    controller.cyclePlaybackRate()
    XCTAssertEqual(controller.playbackRate, .onePointSevenFive)
    XCTAssertEqual(
      RSSPodcastPlaybackProgressStore.loadRate(defaults: defaults),
      .onePointSevenFive
    )
  }

  func testPodcastTimestampCitationMarkdownFormattingAndSecurity() throws {
    let enclosure = RSSArticleEnclosure(
      url: try XCTUnwrap(URL(string: "https://cdn.example.com/audio/ep9.mp3")),
      mimeType: "audio/mpeg",
      durationSeconds: 1_800,
      title: "Fallback Audio Title"
    )
    let richContext = RSSPodcastEpisodeContext(
      articleID: "ep-9",
      articleTitle: "Swift [6.2] 并发实战",
      articleLink: URL(string: "https://podcast.example.com/episodes/9"),
      feedTitle: "系统工程电台"
    )
    let markdown = RSSPodcastTimestampCitationFormatter.markdown(
      timestampSeconds: 135,
      enclosure: enclosure,
      context: richContext
    )
    XCTAssertEqual(
      markdown,
      "> 🎙️ **[02:15]** — [Swift \\[6.2\\] 并发实战](https://podcast.example.com/episodes/9)（系统工程电台）"
    )

    let fallbackWebMarkdown = RSSPodcastTimestampCitationFormatter.markdown(
      timestampSeconds: 3_723,
      enclosure: enclosure,
      context: RSSPodcastEpisodeContext(articleID: "ep-9")
    )
    XCTAssertEqual(
      fallbackWebMarkdown,
      "> 🎙️ **[1:02:03]** — [Fallback Audio Title](https://cdn.example.com/audio/ep9.mp3)"
    )

    let localFileEnclosure = RSSArticleEnclosure(
      url: URL(fileURLWithPath: "/tmp/private-local-episode.wav"),
      mimeType: "audio/wav",
      title: "离线缓存单集"
    )
    let localMarkdown = RSSPodcastTimestampCitationFormatter.markdown(
      timestampSeconds: 45,
      enclosure: localFileEnclosure,
      context: RSSPodcastEpisodeContext(
        articleID: "local-1",
        articleTitle: "离线缓存单集",
        articleLink: URL(
          fileURLWithPath: ["", "Users", "secret", "local.html"].joined(separator: "/")),
        feedTitle: "内网电台"
      )
    )
    XCTAssertEqual(localMarkdown, "> 🎙️ **[00:45]** — 离线缓存单集（内网电台）")
    XCTAssertFalse(localMarkdown.contains("file://"))
    XCTAssertFalse(localMarkdown.contains("/Users/"))
  }

  func testWorkspaceMiniPodcastPlayerBarControlsAndCallbacks() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MiniPodcastUITest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: tempDir)
      } catch {}
    }

    let wavURL = tempDir.appendingPathComponent("sample.wav")
    try makeSilentWAVData(durationSeconds: 2).write(to: wavURL, options: .atomic)

    let suiteName = "MiniPodcastUI.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    RSSPodcastPlaybackProgressStore.recordPosition(
      20,
      duration: 120,
      for: wavURL,
      defaults: defaults
    )
    let controller = RSSAudioEnclosurePlaybackController(progressDefaults: defaults)
    defer { controller.stop() }

    let enclosure = RSSArticleEnclosure(
      url: wavURL,
      mimeType: "audio/wav",
      durationSeconds: 120,
      title: "架构访谈第 12 期"
    )
    controller.togglePlay(
      url: wavURL,
      knownDuration: 120,
      enclosure: enclosure,
      articleID: "pod-art-12",
      articleTitle: "架构访谈第 12 期",
      articleLink: URL(string: "https://example.com/episodes/12"),
      feedTitle: "工程播客",
      allowedLocalDirectoryURL: tempDir,
      enforcesManagedLocalDirectory: true
    )
    XCTAssertTrue(controller.hasActiveSession)
    XCTAssertEqual(controller.elapsedSeconds, 20, accuracy: 0.5)
    XCTAssertEqual(controller.activeArticleID, "pod-art-12")
    XCTAssertEqual(controller.activeFeedTitle, "工程播客")

    var insertedCount = 0
    var returnedCount = 0
    let miniBar = RSSWorkspaceMiniPodcastPlayerBar(
      playback: controller,
      onInsertTimestampCitation: { insertedCount += 1 },
      onReturnToEpisode: { returnedCount += 1 }
    )
    let fixture = EditorAccessibilityFixture(miniBar, width: 760, height: 120)
    defer { fixture.tearDown() }

    try await fixture.wait {
      fixture.element(identifier: "workspace-mini-podcast-insert-timestamp") != nil
    }
    try fixture.press(identifier: "workspace-mini-podcast-skip-forward-15")
    XCTAssertEqual(controller.elapsedSeconds, 35, accuracy: 0.5)

    try fixture.press(identifier: "workspace-mini-podcast-skip-back-15")
    XCTAssertEqual(controller.elapsedSeconds, 20, accuracy: 0.5)

    try fixture.press(identifier: "workspace-mini-podcast-insert-timestamp")
    XCTAssertEqual(insertedCount, 1)

    try fixture.press(identifier: "workspace-mini-podcast-return")
    XCTAssertEqual(returnedCount, 1)

    try fixture.press(identifier: "workspace-mini-podcast-close")
    XCTAssertFalse(controller.hasActiveSession)
  }

  func testMultiColorHighlightCSSWebViewLocateAndLiveRecolor() async throws {
    for color in RSSHighlightColor.allCases {
      XCTAssertNotNil(NSColor(color.swatchColor).usingColorSpace(.sRGB))
      XCTAssertTrue(
        RSSHTMLHeadingImageSupport.extraCSS.contains("data-highlight-color=\"\(color.rawValue)\"")
      )
    }
    XCTAssertTrue(RSSHTMLHeadingImageSupport.extraCSS.contains("rss-highlight-focused"))

    let article = RSSArticle(
      id: "hl-web-1",
      feedID: UUID(),
      title: "多色语义高亮定位测试",
      contentHTML: """
        <p>第一段背景介绍。</p>
        <p>关键结论段落需要支持点击批注直接滚动定位与动态换色。</p>
        """
    )
    let highlightID = UUID()
    let initialHighlight = RSSArticleHighlight(
      id: highlightID,
      articleID: article.id,
      text: "关键结论段落需要支持点击批注直接滚动定位与动态换色。",
      color: .emerald
    )

    final class HighlightWebState: ObservableObject {
      @Published var highlights: [RSSArticleHighlight]
      @Published var scrollToID: UUID?
      @Published var scrollTrigger: Int = 0

      init(highlights: [RSSArticleHighlight]) {
        self.highlights = highlights
      }
    }

    struct HostedHighlightWebHarness: View {
      @ObservedObject var state: HighlightWebState
      let article: RSSArticle

      var body: some View {
        RSSArticleWebView(
          article: article,
          allowRemoteImages: false,
          highlights: state.highlights,
          mediaAssets: [],
          mediaCacheDirectoryURL: nil,
          fontSize: 16,
          lineSpacing: 1.6,
          paragraphSpacing: 12,
          fontFamily: .system,
          textAlignment: .natural,
          codeHighlightTheme: .adaptive,
          theme: .warmPaper,
          renderRevision: "rev-hl-1",
          scrollToHighlightID: state.scrollToID,
          scrollToHighlightTrigger: state.scrollTrigger,
          onSelectionChanged: { _ in },
          onNavigationError: { _ in }
        )
        .frame(height: 240)
      }
    }

    let state = HighlightWebState(highlights: [initialHighlight])
    let fixture = EditorAccessibilityFixture(
      HostedHighlightWebHarness(state: state, article: article),
      width: 640,
      height: 280
    )
    defer { fixture.tearDown() }

    func findWebView(in view: NSView) -> WKWebView? {
      if let wk = view as? WKWebView { return wk }
      for child in view.subviews {
        if let found = findWebView(in: child) { return found }
      }
      return nil
    }

    let idAttr = highlightID.uuidString
    try await fixture.wait(timeout: .seconds(5)) {
      guard let wk = findWebView(in: fixture.window.contentView ?? NSView()) else { return false }
      return !wk.isLoading && wk.url?.isFileURL == true
    }
    let webView = try XCTUnwrap(findWebView(in: fixture.window.contentView ?? NSView()))
    let colorQuery =
      "document.querySelector('mark[data-highlight-id=\"\(idAttr)\"]')"
      + "?.getAttribute('data-highlight-color') || ''"
    let focusQuery =
      "Boolean(document.querySelector('mark[data-highlight-id=\"\(idAttr)\"]')"
      + "?.classList.contains('rss-highlight-focused'))"

    let initialColor = try await waitForStringValue(
      expected: "emerald",
      script: colorQuery,
      in: webView
    )
    XCTAssertEqual(initialColor, "emerald")

    // Live color update recolors the existing <mark> in-place.
    var recolored = initialHighlight
    recolored.color = .violet
    state.highlights = [recolored]
    let updatedColor = try await waitForStringValue(
      expected: "violet",
      script: colorQuery,
      in: webView
    )
    XCTAssertEqual(updatedColor, "violet")

    // Trigger click-to-scroll spotlight on the highlight.
    state.scrollToID = highlightID
    state.scrollTrigger += 1
    let isFocused = try await waitForBoolValue(script: focusQuery, in: webView)
    XCTAssertTrue(isFocused)
  }

  func testAnnotationPopoverLocateColorSelectionAndMultiArticleCompilationSheet() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSCompileUITest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: rootURL)
      } catch {}
    }

    let suiteName = "RSSCompileUI.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let dbURL = rootURL.appendingPathComponent("reader.sqlite")
    let feed = RSSFeed(
      title: "分布式系统周刊",
      url: try XCTUnwrap(URL(string: "https://example.com/distributed.xml"))
    )
    let articleA = RSSArticle(
      id: "comp-art-1",
      feedID: feed.id,
      title: "Raft 共识算法工程实践",
      link: URL(string: "https://example.com/raft"),
      publishedAt: Date(timeIntervalSince1970: 1_750_000_000),
      contentHTML: "<p>Leader lease 降低了只读查询延迟。</p>"
    )
    let articleB = RSSArticle(
      id: "comp-art-2",
      feedID: feed.id,
      title: "SQLite WAL 并发吞吐剖析",
      link: URL(string: "https://example.com/sqlite-wal"),
      publishedAt: Date(timeIntervalSince1970: 1_750_086_400),
      contentHTML: "<p>Checkpoint 策略决定了尾延迟上界。</p>"
    )
    do {
      let db = try RSSReaderDatabase(fileURL: dbURL)
      try db.upsertFeed(feed)
      try db.upsertArticles([articleA, articleB])
    }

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
    try store.saveHighlight(
      articleID: articleA.id,
      text: "Leader lease 降低了只读查询延迟。",
      note: "生产需校验时钟漂移边界。",
      tags: ["Consensus", "Raft"],
      color: .emerald
    )
    try store.saveHighlight(
      articleID: articleB.id,
      text: "Checkpoint 策略决定了尾延迟上界。",
      note: "建议配合忙等待超时监控。",
      tags: ["SQLite", "Storage"],
      color: .coral
    )

    let highlightA = try XCTUnwrap(store.highlights(for: articleA.id).first)
    var locatedIDs: [UUID] = []
    var openedCompile = false
    let popover = RSSReaderAnnotationSummaryPopover(
      article: articleA,
      highlights: [highlightA],
      onEditTags: {},
      onDeleteHighlight: { _ in },
      onClose: {},
      onSelectHighlight: { locatedIDs.append($0.id) },
      onUpdateHighlightColor: { id, color in store.updateHighlightColor(id, color: color) },
      onOpenHighlightCompilation: { openedCompile = true }
    )
    let popoverFixture = EditorAccessibilityFixture(popover, width: 440, height: 420)
    defer { popoverFixture.tearDown() }

    try await popoverFixture.wait {
      popoverFixture.element(identifier: "rss-annotation-locate-\(highlightA.id.uuidString)") != nil
    }
    try popoverFixture.press(identifier: "rss-annotation-locate-\(highlightA.id.uuidString)")
    XCTAssertEqual(locatedIDs, [highlightA.id])

    try popoverFixture.press(identifier: "rss-annotation-compile-draft")
    XCTAssertTrue(openedCompile)

    var editorSavedColor: RSSHighlightColor?
    let editorSheet = RSSHighlightEditorSheet(
      text: "被选中的正文句子",
      initialNote: "初始批注",
      initialTags: ["精读"],
      initialColor: .amber,
      isSaveUnavailable: false
    ) { _, _, color in
      editorSavedColor = color
    }
    let editorFixture = EditorAccessibilityFixture(editorSheet, width: 560, height: 420)
    defer { editorFixture.tearDown() }
    try await editorFixture.wait {
      editorFixture.element(identifier: "rss-highlight-color-sapphire") != nil
    }
    try editorFixture.press(identifier: "rss-highlight-color-sapphire")
    try editorFixture.press(identifier: "rss-highlight-editor-save")
    XCTAssertEqual(editorSavedColor, .sapphire)

    let entries = RSSHighlightCompilationFormatter.buildEntries(from: store)
    XCTAssertEqual(entries.count, 2)
    XCTAssertEqual(
      Set(RSSHighlightCompilationFormatter.mergedTags(from: entries)),
      Set(["Consensus", "Raft", "SQLite", "Storage"])
    )

    let readingNotesMD = RSSHighlightCompilationFormatter.synthesizeMarkdown(
      introduction: "本周分布式存储精读记录。",
      style: .readingNotes,
      entries: entries,
      locale: Locale(identifier: "zh-Hans")
    )
    XCTAssertTrue(readingNotesMD.contains("本周分布式存储精读记录。"))
    XCTAssertTrue(readingNotesMD.contains("Leader lease 降低了只读查询延迟。"))
    XCTAssertTrue(readingNotesMD.contains("Checkpoint 策略决定了尾延迟上界。"))
    XCTAssertTrue(readingNotesMD.contains("## 参考来源"))

    let digestEN = RSSHighlightCompilationFormatter.synthesizeMarkdown(
      introduction: "Weekly systems digest.",
      style: .weeklyDigest,
      entries: entries,
      locale: Locale(identifier: "en")
    )
    XCTAssertTrue(digestEN.contains("Weekly systems digest."))
    XCTAssertTrue(digestEN.contains("## [Raft 共识算法工程实践](https://example.com/raft)"))
    XCTAssertTrue(digestEN.contains("## Sources"))

    let siteProfileID = UUID()
    var compiledPayloads: [RSSHighlightCompiledDraftPayload] = []
    let compileSheet = RSSHighlightCompilationSheet(
      rssStore: store,
      profileOptions: [RSSHighlightCompilationProfileOption(id: siteProfileID, name: "技术主站")],
      defaultProfileID: siteProfileID,
      initialArticleID: articleA.id
    ) { payload in
      compiledPayloads.append(payload)
    }
    let compileFixture = EditorAccessibilityFixture(compileSheet, width: 620, height: 560)
    defer { compileFixture.tearDown() }

    try await compileFixture.wait {
      compileFixture.element(identifier: "rss-highlight-compile-confirm") != nil
    }
    try compileFixture.press(identifier: "rss-highlight-compile-only-current")
    try compileFixture.press(identifier: "rss-highlight-compile-select-all")
    try compileFixture.press(identifier: "rss-highlight-compile-confirm")

    try await compileFixture.wait { compiledPayloads.count == 1 }
    let payload = try XCTUnwrap(compiledPayloads.first)
    XCTAssertEqual(payload.articleCount, 2)
    XCTAssertEqual(payload.highlightCount, 2)
    XCTAssertFalse(payload.asGeneralDraft)
    XCTAssertEqual(payload.targetProfileID, siteProfileID)
    XCTAssertTrue(payload.bodyMarkdown.contains("Leader lease"))
    XCTAssertTrue(payload.bodyMarkdown.contains("Checkpoint"))
  }

  private func makeSilentWAVData(durationSeconds: Int) -> Data {
    let sampleRate: UInt32 = 8_000
    let numChannels: UInt16 = 1
    let bitsPerSample: UInt16 = 16
    let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
    let blockAlign = numChannels * (bitsPerSample / 8)
    let dataSize = UInt32(max(1, durationSeconds)) * byteRate
    let chunkSize = 36 + dataSize

    var data = Data()
    data.append(contentsOf: "RIFF".utf8)
    data.append(littleEndianBytes(chunkSize))
    data.append(contentsOf: "WAVEfmt ".utf8)
    data.append(littleEndianBytes(UInt32(16)))
    data.append(littleEndianBytes(UInt16(1)))
    data.append(littleEndianBytes(numChannels))
    data.append(littleEndianBytes(sampleRate))
    data.append(littleEndianBytes(byteRate))
    data.append(littleEndianBytes(blockAlign))
    data.append(littleEndianBytes(bitsPerSample))
    data.append(contentsOf: "data".utf8)
    data.append(littleEndianBytes(dataSize))
    data.append(Data(count: Int(dataSize)))
    return data
  }

  private func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> Data {
    var little = value.littleEndian
    return withUnsafeBytes(of: &little) { Data($0) }
  }

  private func evaluateBool(_ script: String, in webView: WKWebView) async throws -> Bool {
    let raw = try await webView.evaluateJavaScript(script)
    return (raw as? Bool) ?? ((raw as? NSNumber)?.boolValue ?? false)
  }

  private func evaluateString(_ script: String, in webView: WKWebView) async throws -> String {
    let raw = try await webView.evaluateJavaScript(script)
    return (raw as? String) ?? ""
  }

  private func waitForStringValue(
    expected: String,
    script: String,
    in webView: WKWebView
  ) async throws -> String {
    let deadline = ContinuousClock.now + .seconds(3)
    var lastValue = ""
    while ContinuousClock.now < deadline {
      lastValue = try await evaluateString(script, in: webView)
      if lastValue == expected { return lastValue }
      try await Task.sleep(for: .milliseconds(25))
    }
    return try await evaluateString(script, in: webView)
  }

  private func waitForBoolValue(script: String, in webView: WKWebView) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
      if try await evaluateBool(script, in: webView) { return true }
      try await Task.sleep(for: .milliseconds(25))
    }
    return try await evaluateBool(script, in: webView)
  }
}
