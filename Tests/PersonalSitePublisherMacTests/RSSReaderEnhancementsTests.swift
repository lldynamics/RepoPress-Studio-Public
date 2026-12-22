import AVFoundation
import AppKit
import Combine
import CoreMedia
import Dispatch
import Foundation
import ObjectiveC
import PublishingCoreSupport
import SwiftUI
import UserNotifications
import WebKit
import XCTest
import os

@testable import PersonalSitePublisherMac
@testable import PublishingKnowledgeCore

@MainActor
final class RSSReaderEnhancementsTests: XCTestCase {
  func testUncachedImageWithoutAltHasPlaceholderWithoutRemoteRequestURL() {
    let html = RSSArticleHTMLRenderer.render(
      source: "<p>Body</p><img src='https://example.invalid/private.png'>", baseURL: nil,
      allowRemoteImages: true, locale: Locale(identifier: "en"))
    XCTAssertTrue(html.contains("Image not cached yet"))
    XCTAssertFalse(html.contains("src=\"https://example.invalid/private.png"))
  }

  func testReaderPublicationDateUsesRequestedLocale() {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let article = RSSArticle(
      id: "locale-date-synthetic", feedID: UUID(), title: "Date", publishedAt: date,
      contentHTML: "<p>Text</p>")
    var results: [String] = []
    for identifier in ["en_US", "zh_CN", "fr_FR"] {
      let locale = Locale(identifier: identifier)
      let formatter = DateFormatter()
      formatter.locale = locale
      formatter.dateStyle = .medium
      formatter.timeStyle = .short
      let html = RSSArticleHTMLRenderer.render(
        article: article, allowRemoteImages: false, locale: locale)
      XCTAssertTrue(html.contains(formatter.string(from: date)))
      results.append(html)
    }
    XCTAssertEqual(Set(results).count, 3)
  }

  func testRSSNotificationCoordinatorPayloadsShortcutsAndDelivery() async throws {
    let feedID = try XCTUnwrap(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
    let vipEvent = RSSImportantArticleNotificationEvent(
      feedID: feedID,
      feedTitle: "Swift 博客",
      articleID: "art-1",
      articleTitle: "Swift 6.2 并发更新",
      reason: .vipFeed
    )
    let ruleEvent = RSSImportantArticleNotificationEvent(
      feedID: feedID,
      feedTitle: "系统架构",
      articleID: "art-2",
      articleTitle: "SQLite WAL 调优",
      reason: .automationRule
    )

    let vipPayload = RSSNotificationCoordinator.makePayload(for: vipEvent)
    XCTAssertEqual(vipPayload.identifier, "rss-important-\(vipEvent.id)")
    XCTAssertTrue(vipPayload.title.contains("VIP"))
    XCTAssertTrue(vipPayload.title.contains("Swift 博客"))
    XCTAssertEqual(vipPayload.body, "Swift 6.2 并发更新")
    XCTAssertEqual(vipPayload.userInfo["rssArticleID"], "art-1")
    XCTAssertEqual(vipPayload.userInfo["rssFeedID"], feedID.uuidString)

    let rulePayload = RSSNotificationCoordinator.makePayload(for: ruleEvent)
    XCTAssertTrue(rulePayload.title.contains("系统架构"))

    let request = RSSNotificationCoordinator.makeNotificationRequest(from: vipPayload)
    XCTAssertEqual(request.identifier, vipPayload.identifier)
    XCTAssertEqual(request.content.title, vipPayload.title)
    XCTAssertEqual(request.content.body, vipPayload.body)
    XCTAssertEqual(request.content.userInfo["rssArticleID"] as? String, "art-1")

    XCTAssertEqual(
      RSSNotificationCoordinator.shortcutRequest(from: vipPayload.userInfo),
      .openRSSArticle(articleID: "art-1", feedID: feedID)
    )
    XCTAssertEqual(
      RSSNotificationCoordinator.shortcutRequest(from: ["rssArticleID": "  trimmed-id  "]),
      .openRSSArticle(articleID: "trimmed-id", feedID: nil)
    )
    XCTAssertNil(RSSNotificationCoordinator.shortcutRequest(from: ["rssArticleID": "   "]))
    XCTAssertNil(RSSNotificationCoordinator.shortcutRequest(from: [:]))

    XCTAssertTrue(
      RSSNotificationCoordinator.canUseSystemNotificationCenter(
        bundleExtension: "app",
        isTestProcess: false
      )
    )
    XCTAssertFalse(
      RSSNotificationCoordinator.canUseSystemNotificationCenter(
        bundleExtension: "xctest",
        isTestProcess: false
      )
    )
    XCTAssertFalse(
      RSSNotificationCoordinator.canUseSystemNotificationCenter(
        bundleExtension: "app",
        isTestProcess: true
      )
    )
    let defaultStatus = await RSSNotificationCoordinator.defaultAuthorizationStatus()
    XCTAssertEqual(defaultStatus, .notDetermined)
    try await RSSNotificationCoordinator.defaultAddRequest(vipPayload)

    let emptySent = await RSSNotificationCoordinator(
      authorizationStatusProvider: { .authorized },
      requestAdder: { _ in XCTFail("Should not deliver empty event list") }
    ).deliver([])
    XCTAssertEqual(emptySent, 0)

    let deniedSent = await RSSNotificationCoordinator(
      authorizationStatusProvider: { .denied },
      requestAdder: { _ in XCTFail("Should not deliver when denied") }
    ).deliver([vipEvent])
    XCTAssertEqual(deniedSent, 0)

    actor RecordedPayloads {
      private(set) var items: [RSSNotificationCoordinator.DeliveryPayload] = []

      func append(_ payload: RSSNotificationCoordinator.DeliveryPayload) {
        items.append(payload)
      }
    }
    let recorded = RecordedPayloads()
    let partialCoordinator = RSSNotificationCoordinator(
      authorizationStatusProvider: { .authorized },
      requestAdder: { payload in
        if payload.userInfo["rssArticleID"] == "art-1" {
          throw RSSReaderError.persistence("Simulated center error")
        }
        await recorded.append(payload)
      }
    )
    let authorizedSent = await partialCoordinator.deliver([vipEvent, ruleEvent])
    XCTAssertEqual(authorizedSent, 1)
    let recordedItems = await recorded.items
    XCTAssertEqual(recordedItems, [rulePayload])

    let provisionalCoordinator = RSSNotificationCoordinator(
      authorizationStatusProvider: { .provisional },
      requestAdder: { _ in }
    )
    let provisionalSent = await provisionalCoordinator.deliver([vipEvent])
    XCTAssertEqual(provisionalSent, 1)

    let draftID = try XCTUnwrap(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"))
    XCTAssertTrue(
      ArticlePublishReminderCoordinator.shouldPresentNotification(
        identifier: "repopress.publish-reminder.\(draftID.uuidString)"
      )
    )
    XCTAssertTrue(
      ArticlePublishReminderCoordinator.shouldPresentNotification(
        identifier: "rss-important-123"
      )
    )
    XCTAssertFalse(
      ArticlePublishReminderCoordinator.shouldPresentNotification(identifier: "other-123")
    )
    XCTAssertEqual(
      ArticlePublishReminderCoordinator.shortcutRequest(for: ["draftID": draftID.uuidString]),
      .openArticle(draftID)
    )
    XCTAssertEqual(
      ArticlePublishReminderCoordinator.shortcutRequest(for: vipPayload.userInfo),
      .openRSSArticle(articleID: "art-1", feedID: feedID)
    )
    XCTAssertNil(ArticlePublishReminderCoordinator.shortcutRequest(for: [:]))
  }

  func testHeadingExtractionAndRenderCacheLRUEvictionAndInvalidation() {
    let article = RSSArticle(
      id: "headings-article",
      feedID: UUID(),
      title: "大纲文章",
      link: URL(string: "https://example.com/headings"),
      contentHTML: """
        <h1>   总览 &amp; <i>引言</i>  </h1>
        <h2>&lt;核心&gt; &quot;架构&quot; &#39;A&#39; &apos;B&apos;</h2>
        <h3>   </h3>
        <h6>尾注   细节</h6>
        """
    )

    let headings = RSSHTMLHeadingImageSupport.extractHeadings(from: article)
    XCTAssertEqual(headings.count, 3)
    XCTAssertEqual(headings[0], RSSArticleHeading(id: 0, level: 1, title: "总览 & 引言"))
    XCTAssertEqual(headings[1], RSSArticleHeading(id: 1, level: 2, title: "<核心> \"架构\" 'A' 'B'"))
    XCTAssertEqual(headings[2], RSSArticleHeading(id: 2, level: 6, title: "尾注 细节"))
    XCTAssertEqual(RSSHTMLHeadingImageSupport.extractHeadings(fromSanitizedBody: ""), [])
    XCTAssertTrue(RSSHTMLHeadingImageSupport.extraCSS.contains("rss-cached-image"))

    let cache = RSSArticleHTMLRenderer.RSSArticleRenderCache(costLimit: 10)
    cache.setHTML("1234", forKey: "a1|k1")
    cache.setHTML("5678", forKey: "a1|k2")
    XCTAssertEqual(cache.count, 2)
    XCTAssertEqual(cache.byteCost, 8)
    // Touch a1|k1 so a1|k2 becomes oldest and gets evicted when adding 5 bytes.
    XCTAssertEqual(cache.html(forKey: "a1|k1"), "1234")
    XCTAssertNil(cache.html(forKey: "missing"))
    cache.setHTML("12345", forKey: "a2|k1")
    XCTAssertNil(cache.html(forKey: "a1|k2"))
    XCTAssertEqual(cache.html(forKey: "a1|k1"), "1234")
    XCTAssertEqual(cache.html(forKey: "a2|k1"), "12345")

    // Updating existing key subtracts old byte cost.
    cache.setHTML("12", forKey: "a2|k1")
    XCTAssertEqual(cache.byteCost, 6)

    // Oversized item is rejected without clearing existing entries.
    cache.setHTML("0123456789ABCDEF", forKey: "huge|k1")
    XCTAssertNil(cache.html(forKey: "huge|k1"))
    XCTAssertEqual(cache.count, 2)

    cache.invalidate(articleID: "a1")
    XCTAssertNil(cache.html(forKey: "a1|k1"))
    XCTAssertEqual(cache.count, 1)

    cache.clear()
    XCTAssertEqual(cache.count, 0)
    XCTAssertEqual(cache.byteCost, 0)

    RSSArticleHTMLRenderer.RSSArticleRenderCache.shared.clear()
    let firstRender = RSSArticleHTMLRenderer.render(
      article: article,
      feedTitle: "技术日报",
      readingMinutes: 3,
      allowRemoteImages: false
    )
    let secondRender = RSSArticleHTMLRenderer.render(
      article: article,
      feedTitle: "技术日报",
      readingMinutes: 3,
      allowRemoteImages: false
    )
    XCTAssertEqual(firstRender, secondRender)
    XCTAssertTrue(firstRender.contains("rss-find-match"))
  }

  func testWebViewRenderSupportStagingNavigationImagesFindAndScripts() async throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSWebRenderSupport-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { removeItemIfExists(rootURL) }

    let mediaDir = rootURL.appendingPathComponent("media", isDirectory: true)
    let renderedSubdir = mediaDir.appendingPathComponent(".rendered", isDirectory: true)
    try FileManager.default.createDirectory(at: renderedSubdir, withIntermediateDirectories: true)

    let staleHTML = renderedSubdir.appendingPathComponent("stale.html")
    try Data("old".utf8).write(to: staleHTML)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-7200)],
      ofItemAtPath: staleHTML.path
    )
    let freshHTML = renderedSubdir.appendingPathComponent("fresh.html")
    try Data("fresh".utf8).write(to: freshHTML)
    let nonHTML = renderedSubdir.appendingPathComponent("keep.txt")
    try Data("keep".utf8).write(to: nonHTML)

    let stagedWithMedia = try RSSArticleWebViewRenderSupport.stageHTMLDocument(
      "<html><body><p>Hello</p></body></html>",
      mediaCacheDirectoryURL: mediaDir,
      temporaryDirectory: rootURL
    )
    XCTAssertEqual(stagedWithMedia.readAccessURL, mediaDir.standardizedFileURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: staleHTML.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: freshHTML.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: nonHTML.path))
    XCTAssertEqual(
      try String(contentsOf: stagedWithMedia.htmlURL, encoding: .utf8),
      "<html><body><p>Hello</p></body></html>"
    )

    let stagedTemp = try RSSArticleWebViewRenderSupport.stageHTMLDocument(
      "<p>Temp</p>",
      mediaCacheDirectoryURL: nil,
      temporaryDirectory: rootURL
    )
    XCTAssertEqual(
      stagedTemp.readAccessURL,
      rootURL.appendingPathComponent("RepoPressRSSRendered", isDirectory: true).standardizedFileURL
    )

    XCTAssertTrue(
      RSSArticleWebViewRenderSupport.isPermittedNavigationFileURL(
        stagedWithMedia.htmlURL,
        navigationType: .other,
        activeHTMLURL: stagedWithMedia.htmlURL
      )
    )
    XCTAssertFalse(
      RSSArticleWebViewRenderSupport.isPermittedNavigationFileURL(
        stagedWithMedia.htmlURL,
        navigationType: .linkActivated,
        activeHTMLURL: stagedWithMedia.htmlURL
      )
    )
    XCTAssertFalse(
      RSSArticleWebViewRenderSupport.isPermittedNavigationFileURL(
        freshHTML,
        navigationType: .other,
        activeHTMLURL: stagedWithMedia.htmlURL
      )
    )
    XCTAssertFalse(
      RSSArticleWebViewRenderSupport.isPermittedNavigationFileURL(
        stagedWithMedia.htmlURL,
        navigationType: .other,
        activeHTMLURL: nil
      )
    )
    XCTAssertFalse(
      RSSArticleWebViewRenderSupport.isPermittedNavigationFileURL(
        try XCTUnwrap(URL(string: "https://example.com")),
        navigationType: .other,
        activeHTMLURL: stagedWithMedia.htmlURL
      )
    )

    let insideImage = mediaDir.appendingPathComponent("img.png")
    let outsideImage = rootURL.appendingPathComponent("outside.png")
    XCTAssertEqual(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": insideImage.absoluteString, "alt": "  图例  "],
        mediaCacheDirectoryURL: mediaDir
      ),
      RSSArticleTappedImage(src: insideImage.absoluteString, alt: "图例")
    )
    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": outsideImage.absoluteString, "alt": "escaped"],
        mediaCacheDirectoryURL: mediaDir
      )
    )
    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": outsideImage.absoluteString],
        mediaCacheDirectoryURL: nil
      )
    )
    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": "https://example.com/a.png"],
        mediaCacheDirectoryURL: nil
      )
    )
    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: "invalid",
        mediaCacheDirectoryURL: mediaDir
      )
    )

    let findValid = RSSArticleWebViewRenderSupport.parsedFindStatus(
      from: ["total": 5, "current": 2]
    )
    XCTAssertEqual(findValid?.total, 5)
    XCTAssertEqual(findValid?.current, 2)
    let findClamped = RSSArticleWebViewRenderSupport.parsedFindStatus(
      from: ["total": -3, "current": -1]
    )
    XCTAssertEqual(findClamped?.total, 0)
    XCTAssertEqual(findClamped?.current, 0)
    XCTAssertNil(RSSArticleWebViewRenderSupport.parsedFindStatus(from: ["total": "bad"]))

    let scripts = RSSArticleWebViewScripts.allUserScripts()
    XCTAssertEqual(scripts.count, 8)
    for script in scripts {
      XCTAssertEqual(script.injectionTime, .atDocumentEnd)
      XCTAssertTrue(script.isForMainFrameOnly)
    }
    let combinedSource = scripts.map(\.source).joined(separator: "\n")
    XCTAssertTrue(combinedSource.contains("rssApplyHighlight"))
    XCTAssertTrue(combinedSource.contains("rssApplySpeechHighlight"))
    XCTAssertTrue(combinedSource.contains("rssApplyReadingPreferences"))
    XCTAssertTrue(combinedSource.contains("rss-code-"))
    XCTAssertTrue(combinedSource.contains("rssApplyReadingProgress"))
    XCTAssertTrue(combinedSource.contains("rssImageTap"))
    XCTAssertTrue(combinedSource.contains("rssFindInPage"))
    XCTAssertTrue(combinedSource.contains("rssScrollToHeading"))

    let webViewWrapper = RSSArticleWebView(
      article: RSSArticle(
        id: "wv-1",
        feedID: UUID(),
        title: "WebView 协作测试",
        contentHTML: "<h2>章节一</h2><p>正文内容</p>"
      ),
      feedTitle: "测试源",
      readingMinutes: 2,
      allowRemoteImages: false,
      highlights: [],
      renderRevision: "rev-1",
      onSelectionChanged: { _ in },
      onNavigationError: { _ in }
    )
    let coordinator = webViewWrapper.makeCoordinator()
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let webView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300),
      configuration: config
    )
    coordinator.pendingHighlights = [
      RSSArticleHighlight(articleID: "wv-1", text: "正文内容")
    ]
    coordinator.pendingSpeechHighlight = RSSArticleSpeechHighlight(
      location: 0,
      length: 2,
      text: "正文"
    )
    coordinator.applyReadingPreferences(to: webView)
    coordinator.applyFindQuery("正文", to: webView)
    coordinator.stepFind(direction: 1, to: webView)
    coordinator.scrollToHeading(index: 0, to: webView)
    coordinator.hideHorizontalScrollers(in: webView, allowDeferredRetry: false)
    let navErrorExpectation = expectation(description: "provisional nav error")
    let coordinatorWithError = RSSArticleWebView.Coordinator(
      onSelectionChanged: { _ in },
      onReadingProgress: { _ in },
      onNavigationError: { _ in navErrorExpectation.fulfill() },
      onFindMatchChanged: { _, _ in },
      onImageTapped: { _ in }
    )
    coordinatorWithError.updateCallbacks(
      onSelectionChanged: { _ in },
      onReadingProgress: { _ in },
      onNavigationError: { message in
        if message == "模拟错误" {
          navErrorExpectation.fulfill()
        }
      },
      onFindMatchChanged: { _, _ in },
      onImageTapped: { _ in }
    )
    coordinatorWithError.onNavigationError("模拟错误")
    await fulfillment(of: [navErrorExpectation], timeout: 1.0)
  }

  func testKeyboardShortcutMapperAndLocalKeyEventHandling() throws {
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "f",
        modifierFlags: [.command],
        isEditingText: true,
        hasAttachedSheet: false
      ),
      .findInPage
    )
    XCTAssertNil(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "f",
        modifierFlags: [.command],
        isEditingText: false,
        hasAttachedSheet: true
      )
    )
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "j",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      ),
      .nextArticle
    )
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "K",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      ),
      .previousArticle
    )
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "m",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      ),
      .toggleRead
    )
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "s",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      ),
      .toggleStarred
    )
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "v",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      ),
      .openOriginal
    )
    XCTAssertEqual(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "g",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      ),
      .toggleFullText
    )
    XCTAssertNil(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "j",
        modifierFlags: [],
        isEditingText: true,
        hasAttachedSheet: false
      )
    )
    XCTAssertNil(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "j",
        modifierFlags: [.option],
        isEditingText: false,
        hasAttachedSheet: false
      )
    )
    XCTAssertNil(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: "x",
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      )
    )
    XCTAssertNil(
      RSSReaderKeyboardShortcutMapper.action(
        forCharacters: nil,
        modifierFlags: [],
        isEditingText: false,
        hasAttachedSheet: false
      )
    )

    XCTAssertTrue(RSSReaderKeyboardShortcutMapper.isTextInputResponder(NSTextView()))
    XCTAssertFalse(RSSReaderKeyboardShortcutMapper.isTextInputResponder(NSView()))
    XCTAssertFalse(RSSReaderKeyboardShortcutMapper.isTextInputResponder(nil))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    defer { window.orderOut(nil) }
    let keyEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: "j",
        charactersIgnoringModifiers: "j",
        isARepeat: false,
        keyCode: 38
      )
    )
    var triggered: [RSSReaderTriageShortcut] = []
    let handled = RSSReaderKeyboardShortcutMapper.handleLocalKeyEvent(keyEvent) { shortcut in
      triggered.append(shortcut)
    }
    XCTAssertNil(handled)
    XCTAssertEqual(triggered, [.nextArticle])

    // Cross-window isolation: events targeting a different window (Settings, Preview, Popover)
    // must pass through untouched when requiresHostWindowMatch is enabled.
    window.makeKeyAndOrderFront(nil)
    let otherWindow = NSWindow(
      contentRect: NSRect(x: 40, y: 40, width: 240, height: 160),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    defer { otherWindow.orderOut(nil) }
    otherWindow.makeKeyAndOrderFront(nil)
    let otherWindowKeyEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [.command],
        timestamp: 0,
        windowNumber: otherWindow.windowNumber,
        context: nil,
        characters: "f",
        charactersIgnoringModifiers: "f",
        isARepeat: false,
        keyCode: 3
      )
    )
    let otherUnhandled = RSSReaderKeyboardShortcutMapper.handleLocalKeyEvent(
      otherWindowKeyEvent,
      hostWindow: window,
      keyWindow: otherWindow,
      requiresHostWindowMatch: true
    ) { _ in
      XCTFail("Should not hijack shortcuts from another window or popover")
    }
    XCTAssertNotNil(otherUnhandled)

    let matchingHostHandled = RSSReaderKeyboardShortcutMapper.handleLocalKeyEvent(
      keyEvent,
      hostWindow: window,
      keyWindow: window,
      requiresHostWindowMatch: true
    ) { shortcut in
      triggered.append(shortcut)
    }
    XCTAssertNil(matchingHostHandled)
    XCTAssertEqual(triggered, [.nextArticle, .nextArticle])

    let textResponder = NSTextView()
    window.contentView = textResponder
    window.makeFirstResponder(textResponder)
    let passthrough = RSSReaderKeyboardShortcutMapper.handleLocalKeyEvent(keyEvent) { _ in
      XCTFail("Should not fire triage shortcut while editing text")
    }
    XCTAssertNotNil(passthrough)
  }

  func testAudioEnclosurePlaybackControllerLifecycleAndFormatting() async throws {
    XCTAssertTrue(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "https://example.com/a.mp3"))
      )
    )
    XCTAssertTrue(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "http://example.com/a.mp3"))
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "http://127.0.0.1:8080/a.mp3"))
      )
    )
    XCTAssertTrue(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "http://127.0.0.1:8080/a.mp3")),
        allowsPrivateNetworkAccess: true
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "http://localhost/a.mp3"))
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "https://user:pass@example.com/a.mp3")),
        allowsPrivateNetworkAccess: true
      )
    )
    XCTAssertTrue(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        URL(fileURLWithPath: "/tmp/a.wav")
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        URL(fileURLWithPath: "/tmp/a.wav"),
        enforcesManagedLocalDirectory: true
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "file://remote-host/share/a.wav"))
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        try XCTUnwrap(URL(string: "ftp://example.com/a.mp3"))
      )
    )
    XCTAssertEqual(RSSAudioEnclosurePlaybackController.formatTime(-5), "00:00")
    XCTAssertEqual(RSSAudioEnclosurePlaybackController.formatTime(.nan), "00:00")
    XCTAssertEqual(RSSAudioEnclosurePlaybackController.formatTime(65), "01:05")
    XCTAssertEqual(RSSAudioEnclosurePlaybackController.formatTime(3661), "1:01:01")

    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSAudioTest-\(UUID().uuidString)", isDirectory: true)
    let managedDir = rootURL.appendingPathComponent("RSSMedia", isDirectory: true)
    try FileManager.default.createDirectory(at: managedDir, withIntermediateDirectories: true)
    defer { removeItemIfExists(rootURL) }
    let wavURL = managedDir.appendingPathComponent("silent.wav")
    let outsideWAVURL = rootURL.appendingPathComponent("outside.wav")
    try makeSilentWAVData(sampleCount: 16_000).write(to: wavURL)
    try makeSilentWAVData().write(to: outsideWAVURL)

    XCTAssertTrue(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        wavURL,
        allowedLocalDirectoryURL: managedDir,
        enforcesManagedLocalDirectory: true
      )
    )
    XCTAssertFalse(
      RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
        outsideWAVURL,
        allowedLocalDirectoryURL: managedDir,
        enforcesManagedLocalDirectory: true
      )
    )
    XCTAssertThrowsError(
      try RSSAudioEnclosureURLPolicy.validatedPlaybackURL(
        try XCTUnwrap(URL(string: "relative-path-without-scheme"))
      )
    )
    XCTAssertThrowsError(
      try RSSAudioEnclosureURLPolicy.validatedPlaybackURL(
        outsideWAVURL,
        allowedLocalDirectoryURL: managedDir,
        enforcesManagedLocalDirectory: true
      )
    )
    let validatedLocal = try RSSAudioEnclosureURLPolicy.validatedPlaybackURL(
      wavURL,
      allowedLocalDirectoryURL: managedDir,
      enforcesManagedLocalDirectory: true
    )
    XCTAssertEqual(
      validatedLocal.standardizedFileURL,
      wavURL.resolvingSymlinksInPath().standardizedFileURL
    )

    let controller = RSSAudioEnclosurePlaybackController()
    controller.prepare(
      url: try XCTUnwrap(URL(string: "javascript:alert(1)")),
      knownDuration: 10
    )
    XCTAssertNil(controller.currentURL)
    controller.prepare(
      url: try XCTUnwrap(URL(string: "https://example.com/remote.mp3")),
      knownDuration: 10
    )
    XCTAssertNil(controller.currentURL)

    controller.prepare(url: wavURL, knownDuration: nil)
    XCTAssertEqual(controller.currentURL, wavURL)
    XCTAssertEqual(controller.durationSeconds, 0)
    // Preparing the same URL again populates knownDuration when previously 0.
    controller.prepare(url: wavURL, knownDuration: 42)
    XCTAssertEqual(controller.durationSeconds, 42)
    controller.seek(to: 0.5)
    XCTAssertEqual(controller.elapsedSeconds, 21, accuracy: 0.01)
    controller.seek(to: 2.0)
    XCTAssertEqual(controller.elapsedSeconds, 42, accuracy: 0.01)
    controller.seek(to: 0)

    controller.togglePlay(
      url: wavURL,
      knownDuration: 42,
      articleTitle: "播客单集标题"
    )
    let readyDeadline = Date().addingTimeInterval(2)
    while !controller.isPlaying && Date() < readyDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(controller.isPlaying)
    XCTAssertFalse(controller.isLoading)
    XCTAssertNil(controller.errorMessage)
    XCTAssertEqual(controller.activeEnclosure?.url, wavURL)
    XCTAssertEqual(controller.activeArticleTitle, "播客单集标题")
    controller.togglePlay(url: wavURL, knownDuration: 42)
    XCTAssertFalse(controller.isPlaying)
    controller.togglePlay(url: wavURL, knownDuration: 42)
    XCTAssertTrue(controller.isPlaying)

    // Once AVPlayerItem becomes readyToPlay, durationSeconds reflects the actual WAV duration (2.0s).
    let resolvedDuration = controller.durationSeconds
    XCTAssertEqual(resolvedDuration, 2.0, accuracy: 0.05)
    controller.seek(to: 0.5)
    XCTAssertEqual(controller.elapsedSeconds, resolvedDuration * 0.5, accuracy: 0.05)
    controller.seek(to: 2.0)
    XCTAssertEqual(controller.elapsedSeconds, resolvedDuration, accuracy: 0.05)

    controller.handlePeriodicTime(CMTime(seconds: 7.5, preferredTimescale: 600))
    XCTAssertEqual(controller.elapsedSeconds, 7.5, accuracy: 0.01)

    controller.handlePlaybackDidFinish()
    XCTAssertFalse(controller.isPlaying)
    XCTAssertEqual(controller.elapsedSeconds, 0, accuracy: 0.01)
    controller.togglePlay(url: wavURL, knownDuration: 42)
    XCTAssertTrue(controller.isPlaying)
    controller.handlePlaybackDidFail()
    XCTAssertFalse(controller.isPlaying)
    XCTAssertNotNil(controller.errorMessage)

    // Corrupt audio file triggers AVPlayerItem.status == .failed with visible error feedback.
    let corruptURL = managedDir.appendingPathComponent("corrupt.mp3")
    try Data("not-valid-audio-bytes".utf8).write(to: corruptURL)
    controller.togglePlay(url: corruptURL, knownDuration: 10)
    let failDeadline = Date().addingTimeInterval(2)
    while controller.errorMessage == nil && Date() < failDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(controller.isPlaying)
    XCTAssertFalse(controller.isLoading)
    XCTAssertEqual(controller.failedURL, corruptURL)
    XCTAssertNotNil(controller.errorMessage)

    // Disallowed loopback URL stops current playback and reports validation error.
    let disallowedURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/private.mp3"))
    controller.togglePlay(url: disallowedURL, knownDuration: 10)
    XCTAssertNil(controller.currentURL)
    XCTAssertFalse(controller.isPlaying)
    XCTAssertEqual(controller.failedURL, disallowedURL)
    XCTAssertNotNil(controller.errorMessage)

    let rebindURL = try XCTUnwrap(URL(string: "https://rebind.example/episode.mp3"))
    let rebindController = RSSAudioEnclosurePlaybackController { _ in
      guard let loopback = KnowledgeResolvedAddress(presentation: "127.0.0.1") else { return [] }
      return [loopback]
    }
    rebindController.togglePlay(url: rebindURL, knownDuration: 15)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertNil(rebindController.currentURL)
    XCTAssertFalse(rebindController.isPlaying)
    XCTAssertFalse(rebindController.isLoading)
    XCTAssertEqual(rebindController.failedURL, rebindURL)
    XCTAssertNotNil(rebindController.errorMessage)

    let publicRemoteURL = try XCTUnwrap(URL(string: "https://cdn.example/episode.mp3"))
    let validation = OSAllocatedUnfairLock(
      initialState: (didAttach: false, controllerResolutions: 0))
    let allowInitialResolution = DispatchSemaphore(value: 0)
    let publicController = RSSAudioEnclosurePlaybackController { _ in
      let firstControllerResolution = validation.withLock { state in
        guard !state.didAttach else { return false }
        state.controllerResolutions += 1
        return state.controllerResolutions == 1
      }
      if firstControllerResolution,
        allowInitialResolution.wait(timeout: .now() + .seconds(5)) == .timedOut
      {
        return []
      }
      guard let pub = KnowledgeResolvedAddress(presentation: "93.184.216.34") else { return [] }
      return [pub]
    }
    // The controller publishes its URL immediately before creating the asset. DNS
    // checks from the resource loader belong to the attached player.
    let attachment = publicController.$currentURL.sink { url in
      if url == publicRemoteURL { validation.withLock { $0.didAttach = true } }
    }
    defer {
      allowInitialResolution.signal()
      attachment.cancel()
      publicController.stop()
    }
    publicController.togglePlay(url: publicRemoteURL, knownDuration: 15)
    let resolveDeadline = ContinuousClock.now.advanced(by: .seconds(2))
    while validation.withLock({ $0.controllerResolutions }) == 0,
      ContinuousClock.now < resolveDeadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(validation.withLock { $0.controllerResolutions }, 1)
    XCTAssertTrue(publicController.isLoading)
    XCTAssertFalse(publicController.isPlaying)
    XCTAssertNil(publicController.currentURL)
    // Rapid second tap while validating the same URL must not cancel & restart DNS validation.
    publicController.togglePlay(url: publicRemoteURL, knownDuration: 15)
    allowInitialResolution.signal()
    let attachDeadline = Date().addingTimeInterval(2)
    while publicController.currentURL == nil && Date() < attachDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(validation.withLock { $0.controllerResolutions }, 1)
    XCTAssertEqual(publicController.currentURL, publicRemoteURL)
    XCTAssertFalse(publicController.isPlaying)

    controller.stop()
    XCTAssertNil(controller.currentURL)
    XCTAssertFalse(controller.isPlaying)
    XCTAssertEqual(controller.elapsedSeconds, 0)
    XCTAssertEqual(controller.durationSeconds, 0)
  }

  func testPreferencesOPMLImageHelperShortcutRequestsAndMenuBarSummary() async throws {
    let feedFollow = RSSFeed(
      title: "默认源",
      url: try XCTUnwrap(URL(string: "https://example.com/follow.xml")),
      folder: "工程",
      autoFullTextOverride: nil,
      autoTranslateOverride: nil
    )
    let feedOverride = RSSFeed(
      title: "覆盖源",
      url: try XCTUnwrap(URL(string: "https://example.com/override.xml")),
      siteURL: try XCTUnwrap(URL(string: "https://example.com")),
      folder: "后端",
      customTitle: "我的工程",
      isPinned: true,
      isMutedFromUnreadCounts: true,
      isVIP: true,
      autoFullTextOverride: false,
      autoTranslateOverride: true
    )

    XCTAssertTrue(
      RSSReaderUserPreferences.effectiveAutomaticFullTextExtraction(
        feed: feedFollow,
        globalDefault: true
      )
    )
    XCTAssertFalse(
      RSSReaderUserPreferences.effectiveAutomaticFullTextExtraction(
        feed: feedOverride,
        globalDefault: true
      )
    )
    XCTAssertFalse(
      RSSReaderUserPreferences.effectiveAutomaticTranslation(
        feed: feedFollow,
        globalDefault: false
      )
    )
    XCTAssertTrue(
      RSSReaderUserPreferences.effectiveAutomaticTranslation(
        feed: feedOverride,
        globalDefault: false
      )
    )

    XCTAssertEqual(
      RSSReaderUserPreferences.normalizedBackgroundRefreshIntervalMinutes(20),
      15
    )
    XCTAssertEqual(
      RSSReaderUserPreferences.backgroundRefreshIntervalSeconds(45),
      30 * 60
    )
    XCTAssertTrue(
      RSSReaderBackgroundRefreshPolicy.shouldRefreshStaleFeedsOnEntry(
        isSceneActive: true,
        isSafeMode: false,
        isEnabled: true,
        isRSSSectionSelected: true
      )
    )
    XCTAssertFalse(
      RSSReaderBackgroundRefreshPolicy.shouldRefreshStaleFeedsOnEntry(
        isSceneActive: true,
        isSafeMode: true,
        isEnabled: true,
        isRSSSectionSelected: true
      )
    )

    let suiteName = "RSSReaderEnhancementsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSStoreEnhancements-\(UUID().uuidString)", isDirectory: true)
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
    let subscriptions = [
      RSSOPMLSubscription(
        title: "导入博客",
        url: try XCTUnwrap(URL(string: "https://imported.example.com/feed.xml")),
        siteURL: try XCTUnwrap(URL(string: "https://imported.example.com")),
        folder: "架构"
      )
    ]
    let importedIDs = try RSSOPMLFileTransferService.applyImportedSubscriptions(
      subscriptions,
      into: store
    )
    XCTAssertEqual(importedIDs.count, 1)
    let importedFeed = try XCTUnwrap(store.feeds.first(where: { $0.id == importedIDs[0] }))
    XCTAssertEqual(importedFeed.normalizedFolder, "架构")

    let exported = RSSOPMLFileTransferService.makeExportSubscriptions(
      from: [feedOverride, importedFeed]
    )
    XCTAssertEqual(exported.map(\.title), ["我的工程", "导入博客"])
    XCTAssertEqual(exported.map(\.folder), ["后端", "架构"])

    // Image helper: direct PNG passthrough, TIFF->PNG conversion, invalid data error
    let directPNG = rootURL.appendingPathComponent("direct.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: directPNG)
    let directPrepared = try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
      from: directPNG,
      preferredTitle: "Direct"
    )
    XCTAssertEqual(directPrepared.importURL, directPNG)
    XCTAssertNil(directPrepared.temporaryURL)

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
    let tiffData = try XCTUnwrap(rep.tiffRepresentation)
    let tiffURL = rootURL.appendingPathComponent("photo.tiff")
    try tiffData.write(to: tiffURL)
    let converted = try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
      from: tiffURL,
      preferredTitle: "图:片/预览",
      temporaryDirectory: rootURL
    )
    XCTAssertEqual(converted.importURL.pathExtension, "png")
    XCTAssertNotNil(converted.temporaryURL)
    XCTAssertTrue(converted.importURL.lastPathComponent.hasPrefix("图-片-预览-"))

    let defaultTitleConverted = try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
      from: tiffURL,
      preferredTitle: "   ",
      temporaryDirectory: rootURL
    )
    XCTAssertTrue(defaultTitleConverted.importURL.lastPathComponent.hasPrefix("rss-image-"))

    let brokenBMP = rootURL.appendingPathComponent("broken.bmp")
    try Data("not-an-image".utf8).write(to: brokenBMP)
    XCTAssertThrowsError(
      try RSSCachedImageKnowledgeHelper.prepareImportFileURL(
        from: brokenBMP,
        preferredTitle: "Broken",
        temporaryDirectory: rootURL
      )
    )

    // Full-text failure presentation
    let deniedPresentation = RSSFullTextFailurePresentation(
      error: RSSReaderError.privateNetworkAccessDenied
    )
    XCTAssertTrue(deniedPresentation.isNetworkAccessDenied)
    XCTAssertEqual(deniedPresentation.recoveryDestination, .rssNetwork)
    XCTAssertTrue(deniedPresentation.guidance.contains("内网"))

    let genericPresentation = RSSFullTextFailurePresentation(message: "超时")
    XCTAssertFalse(genericPresentation.isNetworkAccessDenied)
    XCTAssertNil(genericPresentation.recoveryDestination)
    XCTAssertTrue(genericPresentation.guidance.contains("反爬虫"))

    // WorkbenchShortcutRequest RSS URL parsing
    XCTAssertEqual(
      WorkbenchShortcutRequest(url: try XCTUnwrap(URL(string: "feed://example.com/rss.xml"))),
      .subscribeRSSFeed(try XCTUnwrap(URL(string: "https://example.com/rss.xml")))
    )
    for invalid in ["feed:http://example.com/rss.xml", "feed:https://example.com/rss#fragment"] {
      XCTAssertNil(WorkbenchShortcutRequest(url: try XCTUnwrap(URL(string: invalid))))
    }
    XCTAssertEqual(
      WorkbenchShortcutRequest(
        url: try XCTUnwrap(URL(string: "feed:https://example.com/feed?token=a%2Fb"))),
      .subscribeRSSFeed(try XCTUnwrap(URL(string: "https://example.com/feed?token=a%2Fb")))
    )
    XCTAssertEqual(
      WorkbenchShortcutRequest(
        url: try XCTUnwrap(
          URL(string: "repopress://subscribe?url=https%3A%2F%2Fexample.com%2Ffeed.xml")
        )
      ),
      .subscribeRSSFeed(try XCTUnwrap(URL(string: "https://example.com/feed.xml")))
    )
    let routeFeedID = try XCTUnwrap(UUID(uuidString: "BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF"))
    XCTAssertEqual(
      WorkbenchShortcutRequest(
        url: try XCTUnwrap(
          URL(string: "repopress://open-rss?articleID=item-9&feedID=\(routeFeedID.uuidString)")
        )
      ),
      .openRSSArticle(articleID: "item-9", feedID: routeFeedID)
    )
    XCTAssertEqual(
      WorkbenchShortcutRequest(url: try XCTUnwrap(URL(string: "repopress://open-rss"))),
      .openRSSArticle(articleID: nil, feedID: nil)
    )
    XCTAssertNil(
      WorkbenchShortcutRequest(url: try XCTUnwrap(URL(string: "feed://user:pass@example.com/rss")))
    )
    XCTAssertNil(
      WorkbenchShortcutRequest(url: try XCTUnwrap(URL(string: "repopress://open-rss?articleID=")))
    )
    XCTAssertNil(
      WorkbenchShortcutRequest(url: try XCTUnwrap(URL(string: "repopress://open-rss?unknown=1")))
    )

    // Menu bar peek summary + deduplicatedMatchingArticles + RSSShortcutRouting
    let visibleFeed = try XCTUnwrap(store.feeds.first)
    let secondFeedID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://second.example.com/rss.xml")),
      title: "第二订阅"
    )
    let mutedFeedID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://muted.example.com/rss.xml")),
      title: "静音源"
    )
    try store.updateFeedMetadata(
      feedID: mutedFeedID,
      customTitle: nil,
      folder: nil,
      isPinned: false,
      isPaused: false,
      isMutedFromUnreadCounts: true,
      isVIP: false,
      autoFullTextOverride: nil,
      autoTranslateOverride: nil,
      customRefreshIntervalMinutes: nil
    )

    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
    let db = try RSSReaderDatabase(fileURL: dbURL)
    try db.upsertArticles([
      RSSArticle(
        id: "menu-1",
        feedID: visibleFeed.id,
        title: "最新未读文章",
        link: URL(string: "https://example.com/dup"),
        publishedAt: baseDate.addingTimeInterval(200),
        summaryHTML: "<p>A</p>",
        contentHTML: "<p>A</p>",
        fetchedAt: baseDate.addingTimeInterval(200)
      ),
      RSSArticle(
        id: "menu-2",
        feedID: secondFeedID,
        title: "重复链接文章",
        link: URL(string: "https://example.com/dup"),
        publishedAt: baseDate.addingTimeInterval(100),
        summaryHTML: "<p>B</p>",
        contentHTML: "<p>B</p>",
        fetchedAt: baseDate.addingTimeInterval(100)
      ),
      RSSArticle(
        id: "menu-muted",
        feedID: mutedFeedID,
        title: "静音未读",
        link: URL(string: "https://muted.example.com/1"),
        publishedAt: baseDate.addingTimeInterval(300),
        fetchedAt: baseDate.addingTimeInterval(300)
      ),
    ])
    let reloadedStore = RSSReaderStore(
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
    reloadedStore.updateCrossFeedDeduplicationSettings(enabled: true)

    let menuSummary = RSSMenuBarPeekPresentation.unreadSummary(in: reloadedStore, limit: 1)
    XCTAssertEqual(menuSummary.totalUnreadCount, 2)
    XCTAssertEqual(menuSummary.items.map(\.id), ["menu-1"])
    XCTAssertEqual(menuSummary.items.first?.feedTitle, "导入博客")

    let pagedBootstrap = await RSSReaderStore.prepareBootstrap(fileURL: dbURL, pageSize: 1)
    let pagedStore = RSSReaderStore(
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
      userDefaults: defaults,
      bootstrap: pagedBootstrap
    )
    XCTAssertFalse(pagedStore.articleHeadersAreComplete)
    XCTAssertEqual(pagedStore.articleHeaders.map(\.id), ["menu-muted"])
    let pagedSummary = RSSMenuBarPeekPresentation.unreadSummary(in: pagedStore, limit: 1)
    XCTAssertEqual(pagedSummary.totalUnreadCount, 2)
    XCTAssertEqual(pagedSummary.items.map(\.id), ["menu-1"])
    XCTAssertEqual(pagedSummary.items.first?.feedTitle, "导入博客")
    let digestURL = rootURL.appendingPathComponent("unread_digest.json")
    pagedStore.configureSharedDigestOutputURL(digestURL)
    let digestData = try Data(contentsOf: digestURL)
    let digestJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: digestData) as? [String: Any])
    XCTAssertEqual(digestJSON["totalUnreadCount"] as? Int, 2)

    let presentation = RSSReaderPresentationState()
    presentation.selectedScope = .all
    XCTAssertEqual(
      presentation.deduplicatedMatchingArticles(
        reloadedStore.articleHeaders,
        in: reloadedStore
      ).count,
      2
    )
    presentation.selectedScope = .feed(visibleFeed.id)
    XCTAssertEqual(
      presentation.deduplicatedMatchingArticles(
        reloadedStore.articleHeaders(for: .feed(visibleFeed.id)),
        in: reloadedStore
      ).count,
      1
    )

    XCTAssertNil(presentation.fullTextError(for: "menu-1"))
    var selectedRSSCount = 0
    RSSShortcutRouting.applyOpenRSS(
      articleID: "menu-1",
      feedID: nil,
      rssEnabled: false,
      presentation: presentation,
      rssStore: reloadedStore,
      selectRSSSection: { selectedRSSCount += 1 }
    )
    XCTAssertEqual(selectedRSSCount, 0)

    RSSShortcutRouting.applyOpenRSS(
      articleID: "menu-1",
      feedID: visibleFeed.id,
      rssEnabled: true,
      presentation: presentation,
      rssStore: reloadedStore,
      selectRSSSection: { selectedRSSCount += 1 }
    )
    XCTAssertEqual(selectedRSSCount, 1)
    XCTAssertEqual(presentation.selectedScope, .feed(visibleFeed.id))
    XCTAssertEqual(presentation.selectedArticleID, "menu-1")

    RSSShortcutRouting.applyOpenRSS(
      articleID: nil,
      feedID: nil,
      rssEnabled: true,
      presentation: presentation,
      rssStore: reloadedStore,
      selectRSSSection: { selectedRSSCount += 1 }
    )
    XCTAssertEqual(selectedRSSCount, 2)
    XCTAssertEqual(presentation.selectedScope, .all)
    XCTAssertNil(presentation.selectedArticleID)

    RSSShortcutRouting.applySubscribeFeed(
      try XCTUnwrap(URL(string: "https://sub.example.com/feed.xml")),
      rssEnabled: true,
      presentation: presentation,
      rssStore: reloadedStore,
      selectRSSSection: { selectedRSSCount += 1 }
    )
    XCTAssertEqual(selectedRSSCount, 3)
  }

  func testDefaultCoordinatorsShortcutRequestsTappedImageAndOPMLHelpers() async throws {
    let coordinator = RSSNotificationCoordinator()
    let deliveredCount = await coordinator.deliver([])
    XCTAssertEqual(deliveredCount, 0)

    let tapped = RSSArticleTappedImage(src: "file:///tmp/image.png", alt: "图示")
    XCTAssertEqual(tapped.id, "file:///tmp/image.png")

    XCTAssertEqual(
      WorkbenchShortcutRequest.validatedFeedSubscriptionURL(
        try XCTUnwrap(URL(string: "feed://example.com/rss.xml"))
      ),
      URL(string: "https://example.com/rss.xml")
    )

    let reminderCoordinator = ArticlePublishReminderCoordinator()
    var opened = false
    reminderCoordinator.openWorkbench = { opened = true }
    var receivedShortcut: WorkbenchShortcutRequest?
    let windowID = UUID()
    WorkbenchShortcutCoordinator.shared.register(windowID: windowID, isKeyWindow: true) {
      receivedShortcut = $0
    }
    defer { WorkbenchShortcutCoordinator.shared.unregister(windowID: windowID) }
    let (matchedPresentation, unrelatedPresentation) = try await Self.exerciseNotificationDelegate(
      coordinator: reminderCoordinator
    )
    XCTAssertTrue(matchedPresentation)
    XCTAssertTrue(unrelatedPresentation)
    XCTAssertEqual(receivedShortcut, .openRSSArticle(articleID: "art-notify", feedID: nil))
    XCTAssertTrue(opened)

    let emptyRiskReport = RSSSubscriptionURLPrivacyReport(findings: [
      RSSSubscriptionURLPrivacyFinding(
        subscriptionIndex: 0,
        subscriptionTitle: "Empty Query Finding",
        location: .feed,
        containsUserInfo: false,
        suspectedCredentialQueryParameterNames: [],
        redactedURL: "https://example.com/feed.xml"
      )
    ])
    let emptyRiskDescription = RSSOPMLFileTransferService.credentialRiskDescription(
      report: emptyRiskReport,
      actionDescription: "请确认。"
    )
    XCTAssertTrue(emptyRiskDescription.contains("未识别具体参数名"))

    let namedRiskReport = RSSSubscriptionURLPrivacyReport(findings: [
      RSSSubscriptionURLPrivacyFinding(
        subscriptionIndex: 0,
        subscriptionTitle: "Token Feed",
        location: .feed,
        containsUserInfo: false,
        suspectedCredentialQueryParameterNames: ["token", "secret"],
        redactedURL: "https://example.com/feed.xml?token=..."
      )
    ])
    let namedRiskDescription = RSSOPMLFileTransferService.credentialRiskDescription(
      report: namedRiskReport,
      actionDescription: "请确认。"
    )
    XCTAssertTrue(namedRiskDescription.contains("token、secret"))

    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSOPMLExportUserInfo-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }
    let opmlSuite = "RSSOPMLExportTests-\(UUID().uuidString)"
    let opmlDefaults = try XCTUnwrap(UserDefaults(suiteName: opmlSuite))
    defer { opmlDefaults.removePersistentDomain(forName: opmlSuite) }
    let dbURL = root.appendingPathComponent("rss.sqlite")
    let credentialFeed = RSSFeed(
      title: "Private Feed",
      url: try XCTUnwrap(URL(string: "https://user:pass@example.com/private.xml"))
    )
    let opmlDB = try RSSReaderDatabase(fileURL: dbURL)
    try opmlDB.upsertFeed(credentialFeed)
    let seededStore = RSSReaderStore(fileURL: dbURL, userDefaults: opmlDefaults)
    do {
      _ = try await RSSOPMLFileTransferService.exportOPML(from: seededStore)
      XCTFail("Expected blocking userInfo error")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("用户名或密码"))
    }
  }

  func testAudioPlaybackPeriodicObserverDurationAndEnclosureSwitch() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSAudioPlayerLive-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let audioURL1 = root.appendingPathComponent("sample-1.wav")
    let audioURL2 = root.appendingPathComponent("sample-2.wav")
    let longWAV = makeSilentWAVData(sampleCount: 4000)
    try longWAV.write(to: audioURL1)
    try longWAV.write(to: audioURL2)

    let controller = RSSAudioEnclosurePlaybackController()
    defer { controller.stop() }
    controller.togglePlay(url: audioURL1, knownDuration: nil)
    let deadline = Date().addingTimeInterval(3)
    while controller.durationSeconds <= 0 && Date() < deadline {
      try await Task.sleep(for: .milliseconds(30))
    }
    XCTAssertGreaterThan(controller.durationSeconds, 0)

    final class EnclosureHolder: ObservableObject {
      @Published var enclosure: RSSArticleEnclosure

      init(enclosure: RSSArticleEnclosure) {
        self.enclosure = enclosure
      }
    }

    struct HostedAudioBar: View {
      @ObservedObject var holder: EnclosureHolder

      var body: some View {
        RSSAudioEnclosurePlayerBar(enclosure: holder.enclosure, articleTitle: "Episode")
          .padding(8)
      }
    }

    let holder = EnclosureHolder(enclosure: RSSArticleEnclosure(url: audioURL1, kind: .audio))
    let fixture = EditorAccessibilityFixture(
      HostedAudioBar(holder: holder),
      width: 480,
      height: 140
    )
    defer { fixture.tearDown() }
    try await Task.sleep(for: .milliseconds(60))
    holder.enclosure = RSSArticleEnclosure(url: audioURL2, kind: .audio)
    try await Task.sleep(for: .milliseconds(80))
  }

  func testArticleWebViewLiveRenderFindImageTapAndDefaultMenuBarPeek() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSWebViewLive-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let cacheDir = root.appendingPathComponent("MediaCache", isDirectory: true)
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let imageURL = cacheDir.appendingPathComponent("pic.png")
    try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: imageURL)

    let article = RSSArticle(
      id: "web-live-1",
      feedID: UUID(),
      title: "WebView 实机渲染测试",
      link: URL(string: "https://example.com/posts/web-live"),
      contentHTML: """
        <h1>第一节 SwiftUI</h1>
        <p>第一段 包含关键词 SwiftUI 和 WKWebView。</p>
        <p><img src="https://example.com/pic.png" alt="缓存配图" /></p>
        """,
      fetchedAt: Date()
    )
    let asset = RSSMediaAsset(
      articleID: article.id,
      remoteURL: try XCTUnwrap(URL(string: "https://example.com/pic.png")),
      relativePath: "pic.png",
      contentType: "image/png",
      byteCount: 8
    )

    final class WebViewHarnessState: ObservableObject {
      @Published var showsWebViews = true
      @Published var fontSize: Double = 15
      @Published var findQuery: String = ""
      @Published var findStepDirection: Int = 1
      @Published var findStepTrigger: Int = 0
      @Published var scrollToHeadingIndex: Int?
      @Published var scrollToHeadingTrigger: Int = 0
      @Published var renderRevision: String = "rev-1"
    }

    final class CallbackLifetimeProbe {}

    struct HostedWebViewHarness: View {
      @ObservedObject var state: WebViewHarnessState
      let article: RSSArticle
      let asset: RSSMediaAsset
      let cacheDir: URL
      let onSelection: (String) -> Void
      let onFind: (Int, Int) -> Void
      let onImageTap: (RSSArticleTappedImage) -> Void

      var body: some View {
        VStack(spacing: 0) {
          if state.showsWebViews {
            RSSArticleWebView(
              article: article,
              allowRemoteImages: false,
              highlights: [],
              mediaAssets: [asset],
              mediaCacheDirectoryURL: cacheDir,
              fontSize: state.fontSize,
              lineSpacing: 1.6,
              paragraphSpacing: 12,
              fontFamily: .system,
              textAlignment: .natural,
              codeHighlightTheme: .adaptive,
              theme: .warmPaper,
              renderRevision: state.renderRevision,
              onSelectionChanged: onSelection,
              onNavigationError: { _ in }
            )
            .frame(height: 120)

            RSSArticleWebView(
              article: article,
              allowRemoteImages: false,
              highlights: [],
              mediaAssets: [asset],
              mediaCacheDirectoryURL: cacheDir,
              fontSize: state.fontSize,
              lineSpacing: 1.6,
              paragraphSpacing: 12,
              fontFamily: .system,
              textAlignment: .natural,
              codeHighlightTheme: .adaptive,
              theme: .warmPaper,
              renderRevision: state.renderRevision,
              findQuery: state.findQuery,
              findStepDirection: state.findStepDirection,
              findStepTrigger: state.findStepTrigger,
              scrollToHeadingIndex: state.scrollToHeadingIndex,
              scrollToHeadingTrigger: state.scrollToHeadingTrigger,
              onSelectionChanged: onSelection,
              onNavigationError: { _ in },
              onFindMatchChanged: onFind,
              onImageTapped: onImageTap
            )
            .frame(height: 220)
          }
        }
      }
    }

    let harnessState = WebViewHarnessState()
    var findUpdates: [(Int, Int)] = []
    var tappedImages: [RSSArticleTappedImage] = []
    weak var weakLifetimeProbe: CallbackLifetimeProbe?
    let fixture: EditorAccessibilityFixture = {
      let probe = CallbackLifetimeProbe()
      weakLifetimeProbe = probe
      return EditorAccessibilityFixture(
        HostedWebViewHarness(
          state: harnessState,
          article: article,
          asset: asset,
          cacheDir: cacheDir,
          onSelection: { _ in _ = probe },
          onFind: { findUpdates.append(($0, $1)) },
          onImageTap: { tappedImages.append($0) }
        ),
        width: 600,
        height: 360
      )
    }()
    defer { fixture.tearDown() }

    func findWKWebViews(in view: NSView) -> [WKWebView] {
      var result: [WKWebView] = []
      if let wk = view as? WKWebView { result.append(wk) }
      for child in view.subviews { result.append(contentsOf: findWKWebViews(in: child)) }
      return result
    }

    try await fixture.wait(timeout: .seconds(5)) {
      let views = findWKWebViews(in: fixture.window.contentView ?? NSView())
      return views.count >= 2 && views.allSatisfy { !$0.isLoading && $0.url?.isFileURL == true }
    }
    let webViews = findWKWebViews(in: fixture.window.contentView ?? NSView())
    let interactiveWebView = try XCTUnwrap(webViews.last)

    // Exercise default closure on first webView & JS message bridges on second webView.
    _ = try await webViews[0].evaluateJavaScript(
      "window.webkit.messageHandlers.rssFind.postMessage({total: 0, current: 0}); true",
      in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld
    )
    let firstTapScript =
      "window.webkit.messageHandlers.rssImageTap.postMessage("
      + "{src: '\(imageURL.absoluteString)', alt: 'A'}); true"
    _ = try await webViews[0].evaluateJavaScript(
      firstTapScript, in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld)

    harnessState.findQuery = "SwiftUI"
    harnessState.scrollToHeadingIndex = 0
    harnessState.scrollToHeadingTrigger += 1
    try await Task.sleep(for: .milliseconds(120))
    harnessState.findStepDirection = 1
    harnessState.findStepTrigger += 1
    harnessState.findQuery = ""
    try await Task.sleep(for: .milliseconds(120))
    harnessState.fontSize = 18
    try await Task.sleep(for: .milliseconds(200))

    _ = try await interactiveWebView.evaluateJavaScript(
      "window.webkit.messageHandlers.rssFind.postMessage({total: 3, current: 2}); true",
      in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld
    )
    let secondTapScript =
      "window.webkit.messageHandlers.rssImageTap.postMessage("
      + "{src: '\(imageURL.absoluteString)', alt: '缓存配图'}); true"
    _ = try await interactiveWebView.evaluateJavaScript(
      secondTapScript, in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld)
    try await fixture.wait(timeout: .seconds(2)) {
      !findUpdates.isEmpty && !tappedImages.isEmpty
    }
    XCTAssertEqual(tappedImages.last?.alt, "缓存配图")
    XCTAssertNotNil(weakLifetimeProbe)

    let stagedDir = cacheDir.appendingPathComponent(".rendered", isDirectory: true)
    harnessState.showsWebViews = false
    try await fixture.wait(timeout: .seconds(2)) {
      findWKWebViews(in: fixture.window.contentView ?? NSView()).isEmpty
    }
    let stagedHTMLFiles = try FileManager.default.contentsOfDirectory(
      at: stagedDir,
      includingPropertiesForKeys: nil
    )
    let remainingHTMLFiles = stagedHTMLFiles.filter { $0.pathExtension.lowercased() == "html" }
    XCTAssertTrue(remainingHTMLFiles.isEmpty)
    fixture.tearDown()
    for _ in 0..<20 where weakLifetimeProbe != nil {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertNil(weakLifetimeProbe)

    // Also test RSSMenuBarPeekView omitting enqueueShortcut default closure.
    let peekSuite = "RSSMenuBarPeekDefaultTests-\(UUID().uuidString)"
    let peekDefaults = try XCTUnwrap(UserDefaults(suiteName: peekSuite))
    defer { peekDefaults.removePersistentDomain(forName: peekSuite) }
    let peekDBURL = root.appendingPathComponent("peek-default.sqlite")
    let seedPeekStore = RSSReaderStore(fileURL: peekDBURL, userDefaults: peekDefaults)
    let peekFeedID = try seedPeekStore.addFeed(
      url: try XCTUnwrap(URL(string: "https://peek-default.example.com/feed.xml")),
      title: "Peek Default"
    )
    let peekArticle = RSSArticle(
      id: "peek-default-1",
      feedID: peekFeedID,
      title: "默认入队菜单栏文章",
      publishedAt: Date(),
      fetchedAt: Date()
    )
    let peekDatabase = try RSSReaderDatabase(fileURL: peekDBURL)
    try peekDatabase.upsertArticles([peekArticle])
    let peekStore = RSSReaderStore(fileURL: peekDBURL, userDefaults: peekDefaults)
    var openedFromPeek = false
    let peekFixture = EditorAccessibilityFixture(
      RSSMenuBarPeekView(rssStore: peekStore, openWorkbench: { openedFromPeek = true }),
      width: 360,
      height: 360
    )
    defer { peekFixture.tearDown() }
    try await peekFixture.wait {
      peekFixture.element(identifier: "rss-menu-bar-item-peek-default-1") != nil
    }
    try peekFixture.press(identifier: "rss-menu-bar-item-peek-default-1")
    XCTAssertTrue(openedFromPeek)
  }

  nonisolated private static func exerciseNotificationDelegate(
    coordinator: ArticlePublishReminderCoordinator
  ) async throws -> (Bool, Bool) {
    let centerPlaceholder = NSObject()
    let willPresentSel = NSSelectorFromString(
      "userNotificationCenter:willPresentNotification:withCompletionHandler:"
    )
    let didReceiveSel = NSSelectorFromString(
      "userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"
    )
    typealias WillPresentIMP =
      @convention(c) (
        AnyObject, Selector, AnyObject, UNNotification, AnyObject
      ) -> Void
    typealias DidReceiveIMP =
      @convention(c) (
        AnyObject, Selector, AnyObject, UNNotificationResponse, AnyObject
      ) -> Void

    let willPresentIMP = try XCTUnwrap(
      class_getMethodImplementation(ArticlePublishReminderCoordinator.self, willPresentSel)
    )
    let callWillPresent = unsafeBitCast(willPresentIMP, to: WillPresentIMP.self)
    let didReceiveIMP = try XCTUnwrap(
      class_getMethodImplementation(ArticlePublishReminderCoordinator.self, didReceiveSel)
    )
    let callDidReceive = unsafeBitCast(didReceiveIMP, to: DidReceiveIMP.self)

    let content = UNMutableNotificationContent()
    content.userInfo = ["rssArticleID": "art-notify"]
    let matchingRequest = UNNotificationRequest(
      identifier: "\(RSSNotificationCoordinator.sharedIdentifierPrefix)1",
      content: content,
      trigger: nil
    )
    let matchingNotification = try makeArchivedNotification(request: matchingRequest)
    let willPresentRaw: UInt = await withCheckedContinuation { continuation in
      let completion: @convention(block) (UInt) -> Void = { raw in
        continuation.resume(returning: raw)
      }
      callWillPresent(
        coordinator,
        willPresentSel,
        centerPlaceholder,
        matchingNotification,
        unsafeBitCast(completion, to: AnyObject.self)
      )
    }

    let otherRequest = UNNotificationRequest(
      identifier: "unrelated-notification",
      content: UNNotificationContent(),
      trigger: nil
    )
    let otherNotification = try makeArchivedNotification(request: otherRequest)
    let otherRaw: UInt = await withCheckedContinuation { continuation in
      let completion: @convention(block) (UInt) -> Void = { raw in
        continuation.resume(returning: raw)
      }
      callWillPresent(
        coordinator,
        willPresentSel,
        centerPlaceholder,
        otherNotification,
        unsafeBitCast(completion, to: AnyObject.self)
      )
    }

    let responseNotification = try makeArchivedNotification(request: matchingRequest)
    let response = try makeArchivedNotificationResponse(notification: responseNotification)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let completion: @convention(block) () -> Void = {
        continuation.resume()
      }
      callDidReceive(
        coordinator,
        didReceiveSel,
        centerPlaceholder,
        response,
        unsafeBitCast(completion, to: AnyObject.self)
      )
    }
    return (
      UNNotificationPresentationOptions(rawValue: willPresentRaw) == [.banner, .list, .sound],
      UNNotificationPresentationOptions(rawValue: otherRaw) == []
    )
  }

  nonisolated private static func makeArchivedNotification(
    request: UNNotificationRequest
  ) throws -> UNNotification {
    let coder = DictionaryUnarchiver(values: [
      "request": request,
      "date": Date(),
    ])
    return try XCTUnwrap(UNNotification(coder: coder))
  }

  nonisolated private static func makeArchivedNotificationResponse(
    notification: UNNotification
  ) throws -> UNNotificationResponse {
    let coder = DictionaryUnarchiver(values: [
      "notification": notification,
      "actionIdentifier": UNNotificationDefaultActionIdentifier,
    ])
    return try XCTUnwrap(UNNotificationResponse(coder: coder))
  }

  private final class DictionaryUnarchiver: NSCoder {
    private let values: [String: Any]

    init(values: [String: Any]) {
      self.values = values
    }

    override var allowsKeyedCoding: Bool { true }
    override var requiresSecureCoding: Bool { false }
    override func containsValue(forKey key: String) -> Bool { values[key] != nil }
    override func decodeObject(forKey key: String) -> Any? { values[key] }
    override func __decodeObject(ofClasses classes: Set<AnyHashable>?, forKey key: String) -> Any? {
      values[key]
    }
  }

  private func makeSilentWAVData(sampleCount: Int = 800) -> Data {
    let byteCount = UInt32(sampleCount * 2)
    var data = Data()
    data.append(contentsOf: "RIFF".utf8)
    data.append(contentsOf: withUnsafeBytes(of: UInt32(36) + byteCount.littleEndian, Array.init))
    data.append(contentsOf: "WAVE".utf8)
    data.append(contentsOf: "fmt ".utf8)
    data.append(contentsOf: withUnsafeBytes(of: UInt32(16).littleEndian, Array.init))
    data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
    data.append(contentsOf: withUnsafeBytes(of: UInt16(1).littleEndian, Array.init))
    data.append(contentsOf: withUnsafeBytes(of: UInt32(8000).littleEndian, Array.init))
    data.append(contentsOf: withUnsafeBytes(of: UInt32(16000).littleEndian, Array.init))
    data.append(contentsOf: withUnsafeBytes(of: UInt16(2).littleEndian, Array.init))
    data.append(contentsOf: withUnsafeBytes(of: UInt16(16).littleEndian, Array.init))
    data.append(contentsOf: "data".utf8)
    data.append(contentsOf: withUnsafeBytes(of: byteCount.littleEndian, Array.init))
    data.append(Data(count: Int(byteCount)))
    return data
  }

  func testOPMLFileTransferImportAndExportFlows() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "RSSOPMLFullFlow-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { removeItemIfExists(root) }

    let suiteName = "RSSOPMLFullFlow.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let dbURL = root.appendingPathComponent("rss.sqlite")
    let store = RSSReaderStore(fileURL: dbURL, userDefaults: defaults)

    // Empty store throws on export.
    do {
      _ = try await RSSOPMLFileTransferService.exportOPML(from: store)
      XCTFail("Expected empty export error")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("没有可导出"))
    }

    // Import cancelled when URL selection returns nil.
    let cancelledImport = try await RSSOPMLFileTransferService.importOPML(
      into: store,
      selectImportURL: { nil }
    )
    XCTAssertNil(cancelledImport)

    // Oversized OPML (> 5 MB) fails validation.
    let oversizedURL = root.appendingPathComponent("oversized.opml")
    try Data(repeating: 0x41, count: 5 * 1024 * 1024 + 1).write(to: oversizedURL)
    do {
      _ = try await RSSOPMLFileTransferService.importOPML(
        into: store,
        selectImportURL: { oversizedURL }
      )
      XCTFail("Expected oversized OPML error")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("5 MB"))
    }

    // OPML with siteURL userinfo throws.
    let badSiteOPML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <head><title>Bad Site</title></head>
        <body>
          <outline text="Bad" title="Bad" type="rss"
            xmlUrl="https://example.com/feed.xml"
            htmlUrl="https://user:pass@example.com/" />
        </body>
      </opml>
      """
    let badSiteURL = root.appendingPathComponent("bad-site.opml")
    try Data(badSiteOPML.utf8).write(to: badSiteURL)
    do {
      _ = try await RSSOPMLFileTransferService.importOPML(
        into: store,
        selectImportURL: { badSiteURL }
      )
      XCTFail("Expected siteURL userInfo error")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("用户名或密码"))
    }

    // Credential query param OPML: cancel returns nil, redact imports safely.
    let tokenOPML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <head><title>Token</title></head>
        <body>
          <outline text="Tech" title="Tech">
            <outline text="Feed A" title="Feed A" type="rss"
              xmlUrl="https://example.com/a.xml?token=secret123"
              htmlUrl="https://example.com/" />
          </outline>
        </body>
      </opml>
      """
    let tokenURL = root.appendingPathComponent("token.opml")
    try Data(tokenOPML.utf8).write(to: tokenURL)
    let declinedImport = try await RSSOPMLFileTransferService.importOPML(
      into: store,
      selectImportURL: { tokenURL },
      confirmPrivacyAction: { _ in nil }
    )
    XCTAssertNil(declinedImport)

    let plainOPML = """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <head><title>Plain</title></head>
        <body>
          <outline text="开发精选" title="开发精选">
            <outline text="Plain Feed" title="Plain Feed" type="rss"
              xmlUrl="https://example.com/plain.xml"
              htmlUrl="https://example.com/" />
          </outline>
        </body>
      </opml>
      """
    let plainURL = root.appendingPathComponent("plain.opml")
    try Data(plainOPML.utf8).write(to: plainURL)
    let importedPlain = try await RSSOPMLFileTransferService.importOPML(
      into: store,
      selectImportURL: { plainURL }
    )
    XCTAssertEqual(importedPlain?.feedIDs.count, 1)

    let importedToken = try await RSSOPMLFileTransferService.importOPML(
      into: store,
      selectImportURL: { tokenURL },
      confirmPrivacyAction: { _ in .redactCredentialQueryValues }
    )
    XCTAssertEqual(importedToken?.feedIDs.count, 1)

    // Export paths: cancelled selection, missing .opml extension, explicit .opml extension.
    let cancelledExport = try await RSSOPMLFileTransferService.exportOPML(
      from: store,
      confirmPrivacyAction: { _ in .excludeSubscriptionsWithCredentialQuery },
      selectExportURL: { nil }
    )
    XCTAssertNil(cancelledExport)

    let declinedExport = try await RSSOPMLFileTransferService.exportOPML(
      from: store,
      confirmPrivacyAction: { _ in nil },
      selectExportURL: { root.appendingPathComponent("unused") }
    )
    XCTAssertNil(declinedExport)

    let noExtTarget = root.appendingPathComponent("exported-no-ext")
    let exportWithoutExt = try await RSSOPMLFileTransferService.exportOPML(
      from: store,
      confirmPrivacyAction: { _ in .redactCredentialQueryValues },
      selectExportURL: { noExtTarget }
    )
    XCTAssertEqual(exportWithoutExt?.destinationURL.pathExtension, "opml")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: exportWithoutExt?.destinationURL.path ?? "")
    )

    // Also export when no credential query parameters remain (all clean).
    for feed in store.feeds where feed.url.query != nil {
      store.removeFeed(id: feed.id)
    }
    let cleanTarget = root.appendingPathComponent("clean.opml")
    let cleanExport = try await RSSOPMLFileTransferService.exportOPML(
      from: store,
      selectExportURL: { cleanTarget }
    )
    let unwrappedClean = try XCTUnwrap(cleanExport)
    XCTAssertEqual(unwrappedClean.destinationURL, cleanTarget)
    XCTAssertEqual(unwrappedClean.exportedSubscriptionCount, 1)

    // Exercise native NSAlert sheet & open/save panel defaults using a key host window.
    let sheetFixture = EditorAccessibilityFixture(Text("OPML Sheet Host"), width: 420, height: 220)
    defer { sheetFixture.tearDown() }
    sheetFixture.window.makeKeyAndOrderFront(nil)

    let riskReport = RSSSubscriptionURLPrivacyReport(findings: [
      RSSSubscriptionURLPrivacyFinding(
        subscriptionIndex: 0,
        subscriptionTitle: "Token Feed",
        location: .feed,
        containsUserInfo: false,
        suspectedCredentialQueryParameterNames: ["token"],
        redactedURL: "https://example.com/a.xml?token=REDACTED"
      )
    ])

    func driveAttachedSheet(_ response: NSApplication.ModalResponse) async {
      let deadline = Date().addingTimeInterval(2)
      while sheetFixture.window.attachedSheet == nil && Date() < deadline {
        do { try await Task.sleep(for: .milliseconds(20)) } catch {}
      }
      if let sheet = sheetFixture.window.attachedSheet {
        sheetFixture.window.endSheet(sheet, returnCode: response)
      }
    }

    async let firstImportChoice = RSSOPMLFileTransferService.defaultConfirmImportPrivacyAction(
      for: riskReport,
      presentingWindow: sheetFixture.window
    )
    await driveAttachedSheet(.alertFirstButtonReturn)
    let firstImportValue = await firstImportChoice
    XCTAssertEqual(firstImportValue, .redactCredentialQueryValues)

    async let secondImportChoice = RSSOPMLFileTransferService.defaultConfirmImportPrivacyAction(
      for: riskReport,
      presentingWindow: sheetFixture.window
    )
    await driveAttachedSheet(.alertSecondButtonReturn)
    let secondImportValue = await secondImportChoice
    XCTAssertEqual(secondImportValue, .excludeSubscriptionsWithCredentialQuery)

    async let cancelledAlertChoice = RSSOPMLFileTransferService.defaultConfirmExportPrivacyAction(
      for: riskReport,
      presentingWindow: sheetFixture.window
    )
    await driveAttachedSheet(.alertThirdButtonReturn)
    let cancelledAlertValue = await cancelledAlertChoice
    XCTAssertNil(cancelledAlertValue)

    async let cancelledOpenPanel = RSSOPMLFileTransferService.importOPML(
      into: store,
      presentingWindow: sheetFixture.window
    )
    await driveAttachedSheet(.cancel)
    let openPanelValue = try await cancelledOpenPanel
    XCTAssertNil(openPanelValue)

    async let cancelledDefaultImportPrivacy = RSSOPMLFileTransferService.importOPML(
      into: store,
      presentingWindow: sheetFixture.window,
      selectImportURL: { tokenURL }
    )
    await driveAttachedSheet(.alertThirdButtonReturn)
    let defaultImportPrivacyValue = try await cancelledDefaultImportPrivacy
    XCTAssertNil(defaultImportPrivacyValue)

    // Temporarily add token feed again to exercise default export privacy prompt cancellation, then default save panel.
    let extraFeedID = try store.addFeed(
      url: try XCTUnwrap(URL(string: "https://example.com/temp-token.xml?token=secret")),
      title: "Temp Token"
    )
    async let cancelledDefaultExportPrivacy = RSSOPMLFileTransferService.exportOPML(
      from: store,
      presentingWindow: sheetFixture.window
    )
    await driveAttachedSheet(.alertThirdButtonReturn)
    let defaultExportPrivacyValue = try await cancelledDefaultExportPrivacy
    XCTAssertNil(defaultExportPrivacyValue)
    store.removeFeed(id: extraFeedID)

    async let cancelledSavePanel = RSSOPMLFileTransferService.exportOPML(
      from: store,
      presentingWindow: sheetFixture.window
    )
    await driveAttachedSheet(.cancel)
    let savePanelValue = try await cancelledSavePanel
    XCTAssertNil(savePanelValue)
  }

  @MainActor
  func testHideHorizontalScrollersDisablesHorizontalScrollingOnDescendantScrollViews() {
    let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
    scrollView.hasHorizontalScroller = true
    scrollView.horizontalScrollElasticity = .allowed
    webView.addSubview(scrollView)

    RSSArticleWebViewRenderSupport.hideHorizontalScrollers(in: webView, allowDeferredRetry: false)

    XCTAssertFalse(scrollView.hasHorizontalScroller)
    XCTAssertEqual(scrollView.horizontalScrollElasticity, .none)
  }

  private func removeItemIfExists(_ url: URL) {
    do {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    } catch {}
  }
}
