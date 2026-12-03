import AppKit
import Network
import PublishingPreviewCore
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

extension WKWebView {
  func waitForWorkbench(_ condition: String) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while ContinuousClock.now < deadline {
      if (try await evaluateJavaScript(condition)) as? Bool == true { return }
      try await Task.sleep(for: .milliseconds(30))
    }
    throw NSError(
      domain: "BrowserWorkbenchPreviewTests", code: 1,
      userInfo: [NSLocalizedDescriptionKey: "WebKit did not reach the expected state: " + condition]
    )
  }
}

@MainActor
final class BrowserWorkbenchPreviewTests: XCTestCase {
  func testPairedDeviceCanBeNamedAndRetainsItsNameWhenPairedAgain() async throws {
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, _ in
      XCTAssertEqual(path, "/api/list")
      return ["drafts": []]
    }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 414, height: 800), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench(
      "/^[0-9A-F]{8}$/.test(document.getElementById('device-profile')?.textContent)"
        + " && !document.getElementById('device-profile').disabled")
    let firstConnection = ContinuousClock.now + .seconds(3)
    while server.devices.isEmpty && ContinuousClock.now < firstConnection {
      try await Task.sleep(for: .milliseconds(20))
    }
    let first = try XCTUnwrap(server.devices.first)
    let initial = try await page.evaluateJavaScript(
      """
      const device = id => document.getElementById(id);
      device('compact-open').click();
      device('device-profile').click();
      device('device-short-id').textContent;
      """)
    XCTAssertEqual(initial as? String, first.profile.shortID)
    _ = try await page.evaluateJavaScript(
      """
      device('device-name').value = '书房 iPad';
      device('device-name-form').requestSubmit();
      true;
      """)
    try await page.waitForWorkbench(
      "!device('device-dialog').open && localStorage.getItem('repopress.deviceName') === '书房 iPad'")
    XCTAssertEqual(server.devices.first?.profile.name, "书房 iPad")

    try server.revokeDevice(id: first.id)
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench(
      "/^[0-9A-F]{8}$/.test(document.getElementById('device-profile')?.textContent)"
        + " && document.getElementById('device-profile').textContent !== '\(first.profile.shortID)'"
    )
    let newID =
      try await page.evaluateJavaScript("document.getElementById('device-profile').textContent")
      as? String
    let reconnection = ContinuousClock.now + .seconds(3)
    while !server.devices.contains(where: { $0.profile.shortID == newID }),
      ContinuousClock.now < reconnection
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(
      server.devices.first(where: { $0.profile.shortID == newID })?.profile.name, "书房 iPad")
  }

  func testOfflineCopyIsComparedBeforeSavingWhileTheProjectFileIsPending() async throws {
    var macBody = "Original"
    var writes = 0
    let suite = "BrowserOfflineCopy." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let server = BrowserWorkbenchServer(defaults: defaults)
    try await server.start(remoteOrigin: nil) { path, payload in
      if path == "/api/list" {
        return ["drafts": [["id": "article", "title": "Field notes"]]]
      }
      if path == "/api/save" {
        writes += 1
        macBody = try XCTUnwrap(payload["body"] as? String)
      }
      return [
        "id": "article", "title": "Field notes", "body": macBody, "version": macBody,
        "filePending": true,
      ]
    }
    defer { server.stop() }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.addUserScript(
      WKUserScript(
        source: "localStorage.setItem('repopress.language','en')", injectionTime: .atDocumentStart,
        forMainFrameOnly: true))
    let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 900, height: 800), configuration: config)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1800, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench(
      "!!document.querySelector('#drafts button') && !document.getElementById('refresh').disabled")
    _ = try await page.evaluateJavaScript(
      "const el = id => document.getElementById(id); document.querySelector('#drafts button').click()"
    )
    try await page.waitForWorkbench(
      "el('body').value === 'Original' && !el('project-save-state').hidden")
    _ = try await page.evaluateJavaScript(
      """
      window.dispatchEvent(new Event('offline'));
      el('body').value='Recovered text';
      el('body').dispatchEvent(new Event('input',{bubbles:true}));
      """)
    try await page.waitForWorkbench(
      """
      !el('project-save-state').hidden && el('save').disabled && !el('review-copy').hidden &&
      el('save-state').textContent === 'Edits are held in this browser and have not reached the Mac'
      """)
    macBody = "New Mac text"
    _ = try await page.evaluateJavaScript("window.dispatchEvent(new Event('online'))")
    try await page.waitForWorkbench(
      """
      el('copy-dialog').open && el('connection').textContent === ui('已连接 Mac') &&
      el('copy-mac').textContent.includes('New Mac text') &&
      el('copy-local').textContent.includes('Recovered text')
      """)
    _ = try await page.evaluateJavaScript("el('load-copy').click()")
    try await page.waitForWorkbench(
      "!el('copy-dialog').open && !el('save').disabled && el('body').value==='Recovered text'")
    XCTAssertEqual(writes, 0)
    _ = try await page.evaluateJavaScript("el('save').click()")
    try await page.waitForWorkbench(
      "!el('article-history').disabled && el('save-state').textContent === ui('当前为 Mac 已保存版本') && !el('project-save-state').hidden"
    )
    XCTAssertEqual(writes, 1)
    XCTAssertEqual(macBody, "Recovered text")
  }

  func testNarrowPreviewReturnsToEditorAndSavedFormattingCanBeUndone() async throws {
    var draft = ["id": "article", "title": "Test article", "body": "Saved text", "version": "1"]
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, payload in
      switch path {
      case "/api/list": return ["drafts": [draft]]
      case "/api/open": return draft
      case "/api/save":
        draft["body"] = try XCTUnwrap(payload["body"] as? String)
        draft["version"] = "2"
        return draft
      case "/api/preview": return ["html": "<p>Body preview</p>"]
      case "/api/site-preview":
        XCTAssertTrue(BrowserWorkbenchRequestContext.current.localBrowser)
        return [
          "mimeType": "image/png",
          "image": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAA"
            + "DElEQVR4nGMoaJgAAALkAYHgYVwLAAAAAElFTkSuQmCC",
        ]
      default:
        XCTFail("Unexpected test route: " + path)
        return [:]
      }
    }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench(
      "!!document.querySelector('#drafts button') && !document.getElementById('refresh').disabled")
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    try await act(
      """
      const el = id => document.getElementById(id);
      const visible = id => el(id).getClientRects().length > 0;
      const format = name => document.querySelector('[data-format="' + name + '"]');
      document.querySelector('#drafts button').click()
      """)
    try await page.waitForWorkbench("visible('body') && !el('preview').disabled")
    try await act("el('details-toggle').click()")
    try await page.waitForWorkbench("visible('site-preview') && !visible('body')")
    let writingControlsBelongToInspector = try await page.evaluateJavaScript(
      """
      [...document.querySelectorAll('[id]')].every(node => el(node.id) === node) &&
      ['edit-title', 'edit-summary', 'edit-tags', 'replace-all', 'replace-batch',
       'load-versions', 'create-version'].every(id => el('inspector').contains(el(id))) &&
      el('edit-title').value === 'Test article'
      """)
    XCTAssertEqual(writingControlsBelongToInspector as? Bool, true)
    try await act("el('site-preview').click()")
    try await page.waitForWorkbench(
      """
      visible('body') && visible('preview-panel') &&
      document.querySelector('#preview-content img')?.naturalWidth === 1
      """)
    try await act("el('close-preview').click(); el('back-to-list').click()")
    try await page.waitForWorkbench(
      "visible('drafts') && !visible('body') && visible('preview') && !el('preview').disabled")
    try await act("el('preview').click()")
    try await page.waitForWorkbench(
      """
      !visible('body') && visible('preview-panel') &&
      el('preview-content').textContent === 'Body preview'
      """)

    try await act(
      """
      el('close-preview').click(); el('body').focus();
      el('body').setSelectionRange(0, 5); format('bold').click()
      """)
    try await page.waitForWorkbench("el('body').value === '**Saved** text' && !el('save').disabled")
    try await act("el('save').click()")
    try await page.waitForWorkbench("el('save').disabled && !format('undo').disabled")
    XCTAssertEqual(draft["body"], "**Saved** text")
    try await act("format('undo').click()")
    try await page.waitForWorkbench(
      """
      el('body').value === 'Saved text' && !el('save').disabled && !format('redo').disabled &&
      el('body').selectionStart === 0 && el('body').selectionEnd === 5
      """)
    // Undo edits the document just like typing; background persistence must preserve the selection.
    try await page.waitForWorkbench(
      "el('save').disabled && !el('refresh').disabled && el('body').selectionEnd === 5")
    XCTAssertEqual(draft["body"], "Saved text")
  }

  func testCleanWindowCannotEraseAnotherWindowsMetadataCheckpoint() async throws {
    let draft: [String: Any] = [
      "id": "article", "title": "Article", "body": "Saved text", "version": "1",
      "categories": ["Original"], "authors": [], "tags": [],
    ]
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, _ in
      switch path {
      case "/api/list": return ["siteID": "test", "drafts": [draft]]
      case "/api/open": return draft
      default: return [:]
      }
    }
    defer { server.stop() }
    let dataStore = WKWebsiteDataStore.nonPersistent()
    let idle = "!document.getElementById('refresh').disabled"
    func openPage(recover: Bool = false) async throws -> WKWebView {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = dataStore
      let page = WKWebView(
        frame: CGRect(x: 0, y: 0, width: 960, height: 720), configuration: configuration)
      page.load(URLRequest(url: try server.localPairingURL()))
      try await page.waitForWorkbench(
        "!!document.querySelector('#drafts button[data-id]') && \(idle)")
      _ = try await page.evaluateJavaScript(
        "document.querySelector('#drafts button[data-id]').click()")
      if recover {
        try await page.waitForWorkbench(
          """
          document.getElementById('copy-dialog').open &&
          document.getElementById('copy-mac').textContent.includes('Original') &&
          document.getElementById('copy-local').textContent.includes('Field notes')
          """)
        _ = try await page.evaluateJavaScript("document.getElementById('load-copy').click()")
      }
      try await page.waitForWorkbench(
        "workbenchBridge.getCurrentDraftId() === 'article' && \(idle)")
      return page
    }
    let writer = try await openPage()
    let reader = try await openPage()
    _ = try await writer.evaluateJavaScript(
      """
      document.getElementById('autosave-mac').checked = false;
      const categories = document.getElementById('edit-categories');
      categories.value = 'Field notes';
      categories.dispatchEvent(new Event('input', {bubbles:true}));
      """)
    _ = try await reader.evaluateJavaScript("document.getElementById('refresh').click()")
    try await reader.waitForWorkbench("!document.getElementById('refresh').disabled")
    let reopened = try await openPage(recover: true)
    try await reopened.waitForWorkbench(
      "document.getElementById('edit-categories').value === 'Field notes'")
    let original = try await reader.evaluateJavaScript(
      "document.getElementById('edit-categories').value")
    XCTAssertEqual(original as? String, "Original")
  }

  func testSamePagePairingLinkSurvivesBusyRequestAndPreservesAnActiveEditor() async throws {
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, _ in
      switch path {
      case "/api/list": return ["drafts": [["id": "article", "title": "Article"]]]
      case "/api/open":
        return ["id": "article", "title": "Article", "body": "Saved", "version": "1"]
      default:
        XCTFail("Unexpected test route: " + path)
        return [:]
      }
    }
    defer { server.stop() }
    let port = try XCTUnwrap(server.port)
    let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(frame: .zero, configuration: configuration)
    page.load(URLRequest(url: base))

    let waitFor = page.waitForWorkbench
    func followPairingLink(_ link: URL) async throws {
      _ = try await page.callAsyncJavaScript(
        """
        window.sawPairingFragment = false;
        window.addEventListener('hashchange', () => { window.sawPairingFragment = true; }, { once: true });
        location.assign(link);
        return true;
        """, arguments: ["link": link.absoluteString],
        in: nil, contentWorld: .page)
      try await waitFor("window.sawPairingFragment && location.hash === ''")
    }

    try await waitFor("document.getElementById('connection')?.textContent === '未配对'")
    // Hold a manual pairing request open until WebKit receives and removes the new fragment.
    _ = try await page.evaluateJavaScript(
      """
      const fetchFromMac = window.fetch.bind(window);
      window.fetch = async (...args) => {
        window.fetch = fetchFromMac;
        await new Promise(resolve => { window.resumePair = resolve; });
        return fetchFromMac(...args);
      };
      document.getElementById('pair-code').value = 'invalid-test-code';
      document.getElementById('pair-form').requestSubmit();
      true;
      """)
    try await waitFor("typeof window.resumePair === 'function'")
    try await followPairingLink(server.localPairingURL())
    try await waitFor("location.hash === ''")
    _ = try await page.evaluateJavaScript("window.resumePair(); true;")
    try await waitFor(
      "!!document.querySelector('#drafts button') && !document.getElementById('refresh').disabled")
    _ = try await page.evaluateJavaScript("document.querySelector('#drafts button').click(); true;")
    try await waitFor("document.getElementById('body').value === 'Saved'")
    _ = try await page.evaluateJavaScript(
      """
      const editor = window.testEditor = document.getElementById('body');
      editor.value = 'Still editing';
      editor.dispatchEvent(new Event('input'));
      editor.setSelectionRange(2, 6);
      window.firstSession = sessionStorage.getItem('repopress.session');
      true;
      """)
    let spare = try server.localPairingURL()
    try await followPairingLink(spare)
    try await waitFor("location.hash === '' && !document.getElementById('refresh').disabled")
    let preserved = try await page.evaluateJavaScript(
      """
      window.firstSession === sessionStorage.getItem('repopress.session') &&
      window.testEditor.value === 'Still editing' &&
      window.testEditor.selectionStart === 2 && window.testEditor.selectionEnd === 6
      """)
    XCTAssertEqual(preserved as? Bool, true)
    let spareStillValid = try await page.callAsyncJavaScript(
      """
      const code = new URLSearchParams(fragment).get('code');
      const response = await fetch('/api/pair', {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({code})
      });
      return response.ok;
      """, arguments: ["fragment": try XCTUnwrap(spare.fragment)], in: nil, contentWorld: .page)
    XCTAssertEqual(spareStillValid as? Bool, true)

    server.revokeAll()
    // A revoked connection can drop the session check before the Mac sends an HTTP status.
    _ = try await page.evaluateJavaScript(
      """
      window.fetch = (...args) => {
        if (args[0] === '/api/list' && args[1]?.headers?.Authorization === 'Bearer ' + window.firstSession) {
          window.fetch = fetchFromMac;
          return Promise.reject(new TypeError('Closed connection'));
        }
        return fetchFromMac(...args);
      };
      true;
      """)
    try await followPairingLink(server.localPairingURL())
    try await waitFor(
      """
      document.getElementById('copy-dialog').open &&
      document.getElementById('copy-mac').textContent.includes('Saved') &&
      document.getElementById('copy-local').textContent.includes('Still editing')
      """)
    _ = try await page.evaluateJavaScript("document.getElementById('load-copy').click()")
    try await waitFor(
      """
      location.hash === '' && !!sessionStorage.getItem('repopress.session') &&
      sessionStorage.getItem('repopress.session') !== window.firstSession &&
      !document.getElementById('refresh').disabled && window.testEditor.value === 'Still editing'
      """)
  }

  func testSiteSwitchPreservesUnsubmittedBrowserDraftInItsOriginalSite() async throws {
    @MainActor
    final class WorkspaceState {
      var site: String
      var saves = 0

      init(site: String) { self.site = site }
    }

    let first = UUID().uuidString
    let second = UUID().uuidString
    let state = WorkspaceState(site: first)
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { path, _ in
      let draft = [
        "id": "shared-local-draft", "title": "Field notes", "version": "1", "body": "Mac version",
      ]
      switch path {
      case "/api/list":
        return [
          "siteID": state.site, "siteName": state.site == first ? "First" : "Second",
          "drafts": [draft],
        ]
      case "/api/open": return draft
      case "/api/save":
        state.saves += 1
        return draft
      default: return [:]
      }
    }
    defer { server.stop() }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let page = WKWebView(frame: .zero, configuration: configuration)
    page.load(URLRequest(url: try server.localPairingURL()))

    try await page.waitForWorkbench(
      "!!document.querySelector('#drafts button') && !document.getElementById('refresh').disabled")
    _ = try await page.evaluateJavaScript("document.querySelector('#drafts button').click()")
    try await page.waitForWorkbench("document.getElementById('body').value === 'Mac version'")
    let connectedBy = ContinuousClock.now.advanced(by: .seconds(5))
    while server.sseClients.isEmpty, ContinuousClock.now < connectedBy {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(server.sseClients.count, 1)
    _ = try await page.evaluateJavaScript(
      """
      document.getElementById('autosave-mac').checked = false;
      document.getElementById('body').value = 'Browser-only edit';
      document.getElementById('body').dispatchEvent(new Event('input', {bubbles:true}));
      """)

    state.site = second
    server.broadcast(event: "site-changed", payload: ["siteID": second])
    try await page.waitForWorkbench(
      """
      document.getElementById('site-name').textContent === 'Second' &&
      document.getElementById('editor').hidden &&
      !document.getElementById('refresh').disabled
      """)
    _ = try await page.evaluateJavaScript("document.querySelector('#drafts button').click()")
    try await page.waitForWorkbench(
      """
      document.getElementById('body').value === 'Mac version' &&
      !document.getElementById('copy-dialog').open
      """)

    state.site = first
    server.broadcast(event: "site-changed", payload: ["siteID": first])
    try await page.waitForWorkbench(
      """
      document.getElementById('site-name').textContent === 'First' &&
      document.getElementById('editor').hidden &&
      !document.getElementById('refresh').disabled
      """)
    _ = try await page.evaluateJavaScript("document.querySelector('#drafts button').click()")
    try await page.waitForWorkbench(
      """
      document.getElementById('copy-dialog').open &&
      document.getElementById('copy-local').textContent.includes('Browser-only edit')
      """)
    _ = try await page.evaluateJavaScript("document.getElementById('load-copy').click()")
    try await page.waitForWorkbench("document.getElementById('body').value === 'Browser-only edit'")
    XCTAssertEqual(state.saves, 0)
  }

  func testRemoteConfigurationUsesOneExplicitHTTPSOrigin() throws {
    let url = try BrowserWorkbenchController.remoteOrigin("  https://Studio.local:18462/ ")
    XCTAssertEqual(url.absoluteString, "https://studio.local:18462")
    for value in [
      "http://studio.local", "https://studio.local/editor", "https://studio.local/#code=x",
    ] {
      XCTAssertThrowsError(try BrowserWorkbenchController.remoteOrigin(value))
    }
    XCTAssertFalse(LocalSitePreviewPageReadinessService.isAllowedLoopbackURL(url))
  }

  func testActualWebKitCaptureProducesJPEGFromLocalPage() async throws {
    let html = """
      <!doctype html><html><head><title>Preview fixture</title>
      <style>
        body { margin: 0; display: flex; height: 100vh; }
        main { width: 50%; background: white; color: black; }
        aside { flex: 1; background: black; }
      </style></head>
      <body><main><h1>Static article</h1></main><aside></aside></body></html>
      """
    let header =
      "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
      + "Content-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n"
    let server = try await startStaticLoopbackHTTPServer(responseData: Data((header + html).utf8))
    defer { server.listener.cancel() }
    let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/article/"))
    let bytes = try await BrowserWorkbenchSnapshotRenderer().render(address)
    XCTAssertEqual(Array(bytes.prefix(2)), [0xff, 0xd8])
    let image = try XCTUnwrap(NSBitmapImageRep(data: bytes))
    XCTAssertEqual(image.pixelsWide, 1024)
    XCTAssertGreaterThan(image.pixelsHigh, 900)
    let left = try XCTUnwrap(image.colorAt(x: 256, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    let right = try XCTUnwrap(
      image.colorAt(x: 768, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    XCTAssertEqual(left.redComponent, 1, accuracy: 0.01)
    XCTAssertEqual(left.greenComponent, 1, accuracy: 0.01)
    XCTAssertEqual(left.blueComponent, 1, accuracy: 0.01)
    XCTAssertEqual(right.redComponent, 0, accuracy: 0.01)
    XCTAssertEqual(right.greenComponent, 0, accuracy: 0.01)
    XCTAssertEqual(right.blueComponent, 0, accuracy: 0.01)
  }
}
