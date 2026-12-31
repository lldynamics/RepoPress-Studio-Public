import AppKit
import Foundation
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class RSSArticleWebViewIsolationTests: XCTestCase {
  private final class Recorder: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var messages: [WKScriptMessage] = []
    var loaded = false
    var failure: Error?

    func userContentController(
      _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      messages.append(message)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      loaded = true
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      failure = error
    }
  }

  func testLocalDocumentDisablesContentScriptsButPreservesIsolatedReaderInteractions() async throws
  {
    let recorder = Recorder()
    let configuration = RSSArticleWebView.makeConfiguration(messageHandler: recorder)
    XCTAssertFalse(configuration.defaultWebpagePreferences.allowsContentJavaScript)
    let webView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
    webView.navigationDelegate = recorder
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSIsolationTests-\(UUID().uuidString)", isDirectory: true)
    defer {
      webView.stopLoading()
      webView.navigationDelegate = nil
      webView.configuration.userContentController.removeAllScriptMessageHandlers()
      try? FileManager.default.removeItem(at: root)
    }
    // No remote resources, user data, or executable attack fixture. The content script
    // merely sets a marker so this test can distinguish content from application JS.
    let html = """
      <!doctype html><html><body>
      <script>document.body.dataset.contentScriptRan = 'yes';</script>
      <main id="rss-article-container"><article id="rss-article-body">
      <h2>Chapter</h2><p id="paragraph">Alpha beta Alpha.</p>
      <pre><code class="language-swift">let value = 1</code></pre>
      <img class="rss-cached-image" alt="Synthetic" data-rss-image-src="file:///synthetic.png">
      <div style="height:2000px"></div></article></main></body></html>
      """
    let staged = try RSSArticleWebViewRenderSupport.stageHTMLDocument(
      html, mediaCacheDirectoryURL: nil, temporaryDirectory: root)
    webView.loadFileURL(staged.htmlURL, allowingReadAccessTo: staged.readAccessURL)
    try await waitUntil { recorder.loaded || recorder.failure != nil }
    if let failure = recorder.failure { throw failure }

    let pageState = try await webView.evaluateJavaScript(
      """
      [document.body.dataset.contentScriptRan === undefined,
       typeof window.rssFindInPage === 'undefined',
       ['rssSelection','rssProgress','rssFind','rssImageTap'].every(
         name => !window.webkit?.messageHandlers?.[name])].every(Boolean)
      """, in: nil, contentWorld: .page)
    XCTAssertEqual(pageState as? Bool, true)

    let result = try await webView.evaluateJavaScript(
      """
      (() => {
        rssApplyReadingPreferences(19, 1.7, 0.9, 'serif', 'justify', 'adaptive',
          'system', 'white', 'black', 'gray', 'blue', 'light');
        rssFindInPage('Alpha');
        const count = document.querySelectorAll('mark.rss-find-match').length;
        rssStepFindMatch(1);
        rssClearFindMatches();
        rssApplyHighlight('beta', 'synthetic-highlight', 'amber');
        const highlightFound = rssScrollToHighlight('synthetic-highlight', 'beta', 'amber');
        rssApplySpeechHighlight('Alpha');
        rssScrollToHeading(0);
        rssApplyReadingProgress(0.5);
        const range = document.createRange();
        range.selectNodeContents(document.getElementById('paragraph'));
        window.getSelection().removeAllRanges();
        window.getSelection().addRange(range);
        document.dispatchEvent(new Event('selectionchange'));
        document.querySelector('img').dispatchEvent(new MouseEvent('click', {bubbles:true}));
        return {count, highlightFound,
          cleared: document.querySelectorAll('mark.rss-find-match').length === 0,
          speech: document.querySelectorAll('mark.rss-speech-highlight').length > 0,
          font: document.documentElement.style.getPropertyValue('--rss-font-size'),
          code: document.querySelector('code').dataset.rssHighlighted};
      })()
      """, in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld)
    let values = try XCTUnwrap(result as? [String: Any])
    XCTAssertEqual(values["count"] as? Int, 2)
    XCTAssertEqual(values["highlightFound"] as? Bool, true)
    XCTAssertEqual(values["cleared"] as? Bool, true)
    XCTAssertEqual(values["speech"] as? Bool, true)
    XCTAssertEqual(values["font"] as? String, "19px")
    XCTAssertEqual(values["code"] as? String, "true")
    try await waitUntil {
      Set(recorder.messages.map(\.name))
        .isSuperset(of: ["rssSelection", "rssProgress", "rssFind", "rssImageTap"])
    }
    XCTAssertTrue(
      recorder.messages.allSatisfy {
        $0.frameInfo.isMainFrame && $0.world == RSSArticleWebViewScripts.contentWorld
          && $0.frameInfo.request.url?.standardizedFileURL == staged.htmlURL.standardizedFileURL
      })
    let progress = recorder.messages.filter { $0.name == "rssProgress" }
      .compactMap { ($0.body as? NSNumber)?.doubleValue }
    XCTAssertTrue(progress.contains { abs($0 - 0.5) < 0.02 })
    let selections = recorder.messages.filter { $0.name == "rssSelection" }
      .compactMap { $0.body as? String }
    XCTAssertTrue(selections.contains("Alpha beta Alpha."))

    let highlighted = try await webView.evaluateJavaScript(
      #"""
      (() => {
        const body = document.getElementById('rss-article-body');
        body.innerHTML = '<p>前😀   甲<strong>乙</strong>\t  丙。后</p><p>跨段</p><p>结尾</p>';
        rssApplyHighlight('😀 甲乙 丙', 'unicode', 'coral');
        const mark = body.querySelector('mark.rss-highlight');
        const original = mark?.textContent;
        rssApplyHighlight('甲乙', 'overlap', 'violet');
        rssApplyHighlight('ignored', 'unicode', 'emerald');
        rssApplySpeechHighlight('甲乙');
        const inside = mark?.querySelector('mark.rss-speech-highlight')?.textContent;
        rssApplySpeechHighlight('跨段 结尾');
        const speech = [...body.querySelectorAll('mark.rss-speech-highlight')];
        return [original, mark?.dataset.highlightColor, inside, speech[0]?.textContent,
                String(speech.length), String(body.querySelectorAll('mark.rss-highlight').length)];
      })()
      """#, in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld)
    XCTAssertEqual(highlighted as? [String], ["😀   甲乙\t  丙", "emerald", "甲乙", "跨段结尾", "1", "1"])
  }

  func testParsedTappedImageContainmentAndUnicodeCaseFoldingFindInPage() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RSSIsolationBoundary-\(UUID().uuidString)", isDirectory: true)
    let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
    let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let insideFile = cacheDir.appendingPathComponent("inside.png")
    try Data([1, 2, 3]).write(to: insideFile)
    let outsideFile = outsideDir.appendingPathComponent("secret.png")
    try Data([4, 5, 6]).write(to: outsideFile)
    let symlinkInCache = cacheDir.appendingPathComponent("escape.png")
    try FileManager.default.createSymbolicLink(at: symlinkInCache, withDestinationURL: outsideFile)

    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": insideFile.absoluteString, "alt": "ok"],
        mediaCacheDirectoryURL: nil
      )
    )
    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": symlinkInCache.absoluteString, "alt": "escape"],
        mediaCacheDirectoryURL: cacheDir
      )
    )
    XCTAssertNil(
      RSSArticleWebViewRenderSupport.parsedTappedImage(
        from: ["src": "https://example.com/remote.png", "alt": "remote"],
        mediaCacheDirectoryURL: cacheDir
      )
    )
    let validTap = RSSArticleWebViewRenderSupport.parsedTappedImage(
      from: ["src": insideFile.absoluteString, "alt": "  Inside  "],
      mediaCacheDirectoryURL: cacheDir
    )
    XCTAssertEqual(validTap, RSSArticleTappedImage(src: insideFile.absoluteString, alt: "Inside"))

    let recorder = Recorder()
    let configuration = RSSArticleWebView.makeConfiguration(messageHandler: recorder)
    let webView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
    webView.navigationDelegate = recorder
    defer {
      webView.stopLoading()
      webView.navigationDelegate = nil
      webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }
    let html = """
      <!doctype html><html><head><meta charset="utf-8"></head><body>
      <main id="rss-article-container"><div id="rss-article-body">
      <p id="turkish">İstanbul İ Alpha</p>
      </div></main></body></html>
      """
    let staged = try RSSArticleWebViewRenderSupport.stageHTMLDocument(
      html, mediaCacheDirectoryURL: cacheDir, temporaryDirectory: root)
    webView.loadFileURL(staged.htmlURL, allowingReadAccessTo: staged.readAccessURL)
    try await waitUntil { recorder.loaded || recorder.failure != nil }
    if let failure = recorder.failure { throw failure }

    let marksRaw = try await webView.evaluateJavaScript(
      """
      (() => {
        rssFindInPage('Alpha');
        const alphaMarks = Array.from(document.querySelectorAll('mark.rss-find-match')).map(m => m.textContent);
        rssFindInPage('İ');
        const dottedIMarks = Array.from(document.querySelectorAll('mark.rss-find-match')).map(m => m.textContent);
        rssFindInPage('i');
        const lowerIMarks = Array.from(document.querySelectorAll('mark.rss-find-match')).map(m => m.textContent);
        const paragraph = document.getElementById('turkish');
        const sample = '🌍İx'.repeat(8000);
        paragraph.textContent = sample;
        rssFindInPage('🌍İ');
        const longCount = paragraph.querySelectorAll('mark.rss-find-match').length;
        rssClearFindMatches();
        const restored = paragraph.textContent === sample && paragraph.childNodes.length === 1;
        return {alphaMarks, dottedIMarks, lowerIMarks, longCount, restored};
      })()
      """, in: nil, contentWorld: RSSArticleWebViewScripts.contentWorld)
    let marks = try XCTUnwrap(marksRaw as? [String: Any])
    XCTAssertEqual(marks["alphaMarks"] as? [String], ["Alpha"])
    XCTAssertEqual(marks["dottedIMarks"] as? [String], ["İ", "İ"])
    XCTAssertEqual(marks["lowerIMarks"] as? [String], [])
    XCTAssertEqual(marks["longCount"] as? Int, 500)
    XCTAssertEqual(marks["restored"] as? Bool, true)
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertTrue(condition(), "Timed out waiting for local WebKit fixture")
  }
}
