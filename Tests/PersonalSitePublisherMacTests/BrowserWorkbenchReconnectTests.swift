import AppKit
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class BrowserWorkbenchReconnectTests: XCTestCase {
  func testReopeningAfterAnUnavailableListAndAStreamDropKeepsEditsRecoverable() async throws {
    let siteID = UUID().uuidString
    var body = "Original article"
    var revision = 1
    var writes = 0
    func article() -> [String: Any] {
      ["id": "article", "title": "Field notes", "body": body, "version": String(revision)]
    }

    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, _ in
      switch path {
      case "/api/list": return ["siteID": siteID, "drafts": [article()]]
      case "/api/open": return article()
      case "/api/save":
        writes += 1
        return article()
      default: return [:]
      }
    }
    defer { server.stop() }

    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: """
          const fixtureFetch = window.fetch.bind(window);
          window.fixtureListFailures = 0;
          window.fixtureEventsOpened = 0;
          window.fetch = async (path, options) => {
            if (path === '/api/list' && sessionStorage.getItem('fixture-reopen') &&
                !window.fixtureListFailures) {
              window.fixtureListFailures++;
              throw new TypeError('Mac service is temporarily unavailable');
            }
            if (path === '/api/events') {
              if (window.fixtureHoldEvents) {
                await new Promise(resolve => { window.fixtureResumeEvents = resolve; });
              }
              const response = await fixtureFetch(path, options);
              if (response.ok) window.fixtureEventsOpened++;
              return response;
            }
            return fixtureFetch(path, options);
          };
          """,
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 820, height: 900), configuration: configuration)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1800, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench(
      """
      !!document.querySelector('#drafts button[data-id]') &&
      !document.getElementById('refresh').disabled
      """)
    _ = try await page.evaluateJavaScript(
      "document.querySelector('#drafts button[data-id]').click()")
    try await page.waitForWorkbench("document.getElementById('body').value === 'Original article'")

    _ = try await page.evaluateJavaScript("sessionStorage.setItem('fixture-reopen', '1')")
    page.reload()
    try await page.waitForWorkbench(
      """
      window.fixtureListFailures === 1 && window.fixtureEventsOpened === 1 &&
      document.getElementById('body').value === 'Original article' &&
      !document.getElementById('refresh').disabled
      """)
    _ = try await page.evaluateJavaScript(
      """
      const field = id => document.getElementById(id);
      window.fixtureHoldEvents = true;
      field('autosave-mac').checked = false;
      field('body').value = 'Browser edit';
      field('body').dispatchEvent(new Event('input', {bubbles: true}));
      """)
    server.closeAllSSEClients()
    try await page.waitForWorkbench(
      """
      field('connection').parentElement.dataset.online === 'false' &&
      field('save').disabled && !field('review-copy').hidden
      """)
    body = "Different Mac edit"
    revision = 2
    try await page.waitForWorkbench("typeof window.fixtureResumeEvents === 'function'")
    _ = try await page.evaluateJavaScript(
      "window.fixtureHoldEvents = false; window.fixtureResumeEvents()")
    try await page.waitForWorkbench(
      "window.fixtureEventsOpened === 2 && !field('review-copy').disabled")
    _ = try await page.evaluateJavaScript("field('review-copy').click()")
    try await page.waitForWorkbench(
      """
      field('copy-dialog').open &&
      field('copy-mac').textContent.includes('Different Mac edit') &&
      field('copy-local').textContent.includes('Browser edit')
      """)
    _ = try await page.evaluateJavaScript("field('load-copy').click()")
    try await page.waitForWorkbench(
      """
      !field('copy-dialog').open && field('body').value === 'Browser edit' &&
      !field('save').disabled
      """)
    XCTAssertEqual(writes, 0)
    XCTAssertEqual(body, "Different Mac edit")
  }
}
