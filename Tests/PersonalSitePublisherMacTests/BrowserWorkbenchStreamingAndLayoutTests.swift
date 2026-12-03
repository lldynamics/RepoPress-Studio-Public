import AppKit
import Network
import PublishingAICore
import PublishingDomainContracts
import WebKit
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class BrowserWorkbenchStreamingAndLayoutTests: XCTestCase {
  func testBrowserTransferInspectionAndReceiptHaveSeparateActions() async throws {
    @MainActor final class ReceiptProof {
      var verified = false
    }
    let siteID = UUID().uuidString
    let articleID = UUID().uuidString
    let cancelledPlanID = UUID().uuidString
    let receiptID = UUID().uuidString
    let path = "content/field-notes.md"
    var isLocal = true
    var isSiteDraft = true
    var edition = 1
    var prepares = 0
    var confirms = 0
    var receiptRequests = [String]()
    var historyRequests = [String]()
    let proof = ReceiptProof()
    func opened() -> [String: Any] {
      [
        "id": articleID, "title": "Field notes", "version": "v\(edition)",
        "body": "First paragraph\nStale link", "siteDraft": isSiteDraft, "draft": isSiteDraft,
        "isLocalDraft": isLocal, "localDraft": isLocal, "slug": "field-notes",
      ]
    }
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { route, payload in
      switch route {
      case "/api/list":
        return [
          "siteID": siteID, "siteName": "Field Journal", "areas": ["writing", "site"],
          "recoveryScope": String(repeating: "a", count: 64),
          "drafts": [opened()],
        ]
      case "/api/open": return opened()
      case "/api/areas": return ["areas": ["writing", "site"]]
      case "/api/transfer-to-site":
        XCTAssertTrue(isLocal)
        XCTAssertEqual(payload["siteID"] as? String, siteID)
        XCTAssertEqual(payload["version"] as? String, "v1")
        XCTAssertEqual(payload["confirmed"] as? Bool, true)
        isLocal = false
        edition += 1
        return opened()
      case "/api/save":
        XCTAssertFalse(isLocal)
        isSiteDraft = try XCTUnwrap(payload["siteDraft"] as? Bool)
        edition += 1
        return opened()
      case "/api/publish/preflight":
        return [
          "canPublish": false, "errorCount": 2, "warningCount": 0,
          "issues": [
            [
              "severity": "error", "title": "Review the title", "message": "Use a better title",
              "field": "title", "draftID": articleID, "source": "preflight",
            ],
            [
              "severity": "error", "title": "Review this link", "message": "Check the destination",
              "field": "body", "draftID": articleID, "source": "preflight",
              "range": [
                "location": "First paragraph\n".utf16.count, "length": "Stale link".utf16.count,
              ],
            ],
          ],
        ]
      case "/api/publish/prepare":
        prepares += 1
        XCTAssertFalse(isLocal)
        XCTAssertFalse(isSiteDraft)
        return [
          "plan": prepares == 1 ? cancelledPlanID : receiptID,
          "version": "v\(edition)", "title": "Field notes", "siteID": siteID,
          "siteName": "Field Journal", "branch": "main", "path": path, "files": [path],
        ]
      case "/api/publish/confirm":
        confirms += 1
        XCTAssertEqual(payload["plan"] as? String, receiptID)
        throw BrowserWorkbenchFailure(status: 503, message: "No result available from the fixture")
      case "/api/publish/receipt":
        let requestedID = try XCTUnwrap(payload["id"] as? String)
        receiptRequests.append(requestedID)
        return [
          "id": requestedID, "phase": proof.verified ? "pushed" : "unknown", "title": "Field notes",
          "branch": "main", "draftID": articleID,
        ]
      case "/api/site/overview":
        return [
          "name": "Field Journal", "kind": "Markdown", "branch": "main", "pages": [],
          "sites": [["id": siteID, "name": "Field Journal", "isActive": true]],
        ]
      case "/api/site/history":
        guard let requestedID = payload["id"] as? String else { return ["records": []] }
        historyRequests.append(requestedID)
        return [
          "records": [
            [
              "id": receiptID, "title": "Field notes", "kind": "Git", "status": "Pushed",
              "at": "2026-11-28T00:00:00Z",
            ]
          ]
        ]
      default: return [:]
      }
    }
    defer { server.stop() }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 744, height: 900), configuration: config)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1800, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench("!!document.querySelector('#drafts button')")
    func act(_ script: String) async throws {
      _ = try await page.evaluateJavaScript(script + "; true")
    }
    try await act(
      "const q = selector => document.querySelector(selector); window.confirm = () => true; q('#drafts button').click()"
    )
    try await page.waitForWorkbench(
      "!q('#transfer-draft').disabled && !q('#transfer-draft').hidden")
    try await act("q('#prepare').click(); q('#transfer-draft').click()")
    try await page.waitForWorkbench("q('#site-draft').checked && q('#transfer-draft').hidden")
    XCTAssertEqual(prepares, 0)
    XCTAssertEqual(confirms, 0)

    try await act("q('#details-toggle').click(); q('[data-inspector-tab=preflight]').click()")
    try await page.waitForWorkbench("!!q('#preflightIssues [data-preflight-field=title]')")
    try await act("q('#preflightIssues [data-preflight-field=title]').click()")
    try await page.waitForWorkbench("document.activeElement === q('#edit-title')")
    try await act("q('#site-draft').click(); q('#save').click()")
    try await page.waitForWorkbench("!q('#prepare').disabled")
    try await act("q('[data-inspector-tab=preflight]').click()")
    try await page.waitForWorkbench("!!q('#preflightIssues [data-preflight-field=body]')")
    try await act("q('#preflightIssues [data-preflight-field=body]').click()")
    try await page.waitForWorkbench(
      "document.activeElement === q('#body') && q('#body').value.slice(q('#body').selectionStart, q('#body').selectionEnd) === 'Stale link'"
    )
    try await act("q('#prepare').click()")
    try await page.waitForWorkbench(
      "!q('#publish-panel').hidden && q('#publish-summary').textContent.includes('Field Journal') && !q('#confirm-publish').disabled"
    )
    try await act("q('#cancel-publish').click()")
    XCTAssertEqual(confirms, 0)
    try await act("q('#prepare').click()")
    try await page.waitForWorkbench("!q('#confirm-publish').disabled")
    try await act("q('#confirm-publish').click()")
    try await page.waitForWorkbench("q('#publish-receipt').dataset.phase === 'unknown'")
    XCTAssertEqual(confirms, 1)

    proof.verified = true
    page.reload()
    try await page.waitForWorkbench(
      "document.querySelector('#publish-receipt')?.dataset.phase === 'pushed'")
    XCTAssertEqual(confirms, 1)
    XCTAssertFalse(receiptRequests.isEmpty)
    XCTAssertTrue(receiptRequests.allSatisfy { $0 == receiptID })
    try await act("document.getElementById('publish-receipt-history').click()")
    try await page.waitForWorkbench(
      "!!document.querySelector('[data-release-id=\"\(receiptID)\"]')")
    XCTAssertEqual(historyRequests, [receiptID])
  }

  func testControllerForwardsSessionAIStreamEventsOverSSE() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "bw-streaming-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch {} }

    let suite = "BrowserStreamingTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let aiSSEBody =
      "data: {\"choices\":[{\"delta\":{\"content\":\"Streamed \"},\"finish_reason\":null}]}\n\n"
      + "data: {\"choices\":[{\"delta\":{\"content\":\"reply\"},\"finish_reason\":\"stop\"}]}\n\n"
      + "data: [DONE]\n\n"
    let aiHTTPHeader =
      "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n"
      + "Content-Length: \(aiSSEBody.utf8.count)\r\nConnection: close\r\n\r\n"
    let aiStub = try await startStaticLoopbackHTTPServer(
      responseData: Data((aiHTTPHeader + aiSSEBody).utf8))
    defer { aiStub.listener.cancel() }

    let (coordinator, _) =
      try await WorkbenchLaunchCoordinatorTests.makeTwoSiteBrowserLaunchCoordinator(
        root: root, defaults: defaults)
    let store = try XCTUnwrap(coordinator.store)
    store.updateActiveProfile {
      $0.aiConnectionProfileID = nil
      $0.aiProviderConfig = AIProviderConfig(
        preset: .local,
        baseURL: "http://127.0.0.1:\(aiStub.port)/v1",
        model: "stub-model",
        requiresAPIKey: false)
    }

    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let host = "127.0.0.1:\(port)"
    let origin = "http://\(host)"

    let controller = BrowserWorkbenchController(defaults: defaults) { _, _, _ in
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return parameters
    }
    defer { controller.stopAndForget() }

    await controller.connect(
      coordinator, remote: true, address: origin, lanIdentityID: nil, directHTTP: true)
    XCTAssertTrue(controller.running)
    func pairBrowser() async throws -> String {
      let pairingURL = try XCTUnwrap(controller.pairingURL)
      let code = try XCTUnwrap(pairingURL.fragment?.dropFirst("code=".count))
      let paired = try await postJSON(origin + "/api/pair", ["code": String(code)], origin: origin)
      XCTAssertEqual(paired.0, 200)
      return try XCTUnwrap(paired.1["token"] as? String)
    }
    let bearer = try await pairBrowser()
    await controller.connect(
      coordinator, remote: true, address: origin, lanIdentityID: nil, directHTTP: true)
    let otherBearer = try await pairBrowser()

    func observe(bearer: String, tab: String) async throws -> LoopbackSSEClient {
      let stream = LoopbackSSEClient()
      try await stream.connect(port: port)
      let body = Data("{}".utf8)
      let headers =
        "POST /api/events HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin)\r\n"
        + "Authorization: Bearer \(bearer)\r\nX-RepoPress-Tab: \(tab)\r\n"
        + "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
      try await stream.send(Data(headers.utf8) + body)
      let config = try await stream.readSSEHeaders()
      XCTAssertEqual(config.status, 200)
      try await stream.waitForText(": connected\n\n")
      return stream
    }

    let tab = String(repeating: "a", count: 64)
    let otherTab = String(repeating: "b", count: 64)
    let sse = try await observe(bearer: bearer, tab: tab)
    defer { sse.close() }
    let otherTabSSE = try await observe(bearer: bearer, tab: otherTab)
    defer { otherTabSSE.close() }
    let otherBrowserSSE = try await observe(bearer: otherBearer, tab: tab)
    defer { otherBrowserSSE.close() }

    let chat = try await postJSON(
      origin + "/api/ai/chat",
      ["prompt": "Summarize this", "stream": true, "streamID": "stream-1"],
      origin: origin, bearer: bearer, tab: tab)
    XCTAssertEqual(chat.0, 200)
    XCTAssertEqual(chat.1["streamed"] as? Bool, true)
    XCTAssertEqual(chat.1["streamID"] as? String, "stream-1")
    XCTAssertEqual(chat.1["reply"] as? String, "Streamed reply")

    try await sse.waitForText("event: ai-stream\n")
    try await sse.waitForText("\"streamID\":\"stream-1\"")
    try await sse.waitForText("\"kind\":\"done\"")
    XCTAssertTrue(sse.accumulatedText.contains("Streamed reply"))

    // The shared workspace notification follows the completed reply on every stream.
    let created = try await postJSON(
      origin + "/api/create", ["title": "Shared draft"], origin: origin, bearer: bearer, tab: tab)
    XCTAssertEqual(created.0, 200)
    let notification = try JSONSerialization.data(withJSONObject: ["path": "/api/create"])
    let createFrame =
      "event: drafts-changed\ndata: " + String(decoding: notification, as: UTF8.self)
    for stream in [otherTabSSE, otherBrowserSSE] {
      try await stream.waitForText(createFrame)
      XCTAssertFalse(stream.accumulatedText.contains("event: ai-stream"))
      XCTAssertFalse(stream.accumulatedText.contains("Streamed reply"))
    }
  }

  func testDesktopSplitPreviewTableToolbarAndCommandPaletteSmoke() async throws {
    let initialBody = """
      Intro line

      | Name | Score |
      | --- | --- |
      | Alice | 10 |

      Inline math $a^2 + b^2 = c^2$ here.

      ```mermaid
      graph TD; A-->B;
      ```
      """
    var draft: [String: Any] = [
      "id": "article-1", "title": "Parity Draft", "body": initialBody, "version": "1",
    ]
    var recordedRoutes: [String] = []
    let previewHTML =
      "<table><thead><tr><th>Name</th><th>Score</th></tr></thead>"
      + "<tbody><tr><td>Alice</td><td>10</td></tr></tbody></table>"
      + "<p>Inline math $a^2 + b^2 = c^2$ here.</p>"
      + "<pre><code class=\"language-mermaid\">graph TD; A--&gt;B;\n</code></pre>"

    let suite = "BrowserSmokeTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let server = BrowserWorkbenchServer(defaults: defaults)
    try await server.start(remoteOrigin: nil) { path, payload in
      recordedRoutes.append(path)
      switch path {
      case "/api/list":
        return [
          "siteID": "site-1",
          "siteName": "Test Site",
          "drafts": [["id": "article-1", "title": "Parity Draft"]],
        ]
      case "/api/open":
        return draft
      case "/api/save":
        draft["body"] = payload["body"] as? String ?? initialBody
        draft["version"] = "2"
        return draft
      case "/api/preview":
        return ["html": previewHTML, "figures": []]
      case "/api/editor/table-edit":
        XCTAssertEqual(payload["command"] as? String, "insertRowBelow")
        let body = try XCTUnwrap(payload["bodyMarkdown"] as? String)
        let nsBody = body as NSString
        let target = "| Alice | 10 |"
        let found = nsBody.range(of: target)
        XCTAssertNotEqual(found.location, NSNotFound)
        let replacement = "| Alice | 10 |\n| Bob   | 20 |"
        return [
          "edited": true,
          "replacement": replacement,
          "range": ["location": found.location, "length": found.length],
          "selection": ["location": found.location + target.utf16.count + 3, "length": 0],
        ]
      default:
        return [:]
      }
    }
    defer { server.stop() }

    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.addUserScript(
      WKUserScript(
        source: "Object.defineProperty(navigator,'language',{value:'zh-CN'})",
        injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let page = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 900), configuration: config)
    let window = NSWindow(
      contentRect: page.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = page
    window.setFrameOrigin(NSPoint(x: -1800, y: 0))
    window.orderFront(nil)
    defer { window.orderOut(nil) }

    page.load(URLRequest(url: try server.localPairingURL()))
    try await page.waitForWorkbench(
      "!!document.querySelector('#drafts button[data-id]') && !document.getElementById('refresh').disabled"
    )
    _ = try await page.evaluateJavaScript(
      "document.querySelector('#drafts button[data-id]').click(); true")
    try await page.waitForWorkbench(
      "document.getElementById('body').value.includes('| Alice | 10 |') && !document.getElementById('split-preview').disabled"
    )

    _ = try await page.evaluateJavaScript(
      """
      (() => {
        document.getElementById('autosave-mac').checked = false;
        const body = document.getElementById('body');
        body.focus();
        body.value = 'Updated intro\\n' + body.value;
        body.setSelectionRange(0, 0);
        body.dispatchEvent(new Event('input', { bubbles: true }));
        return true;
      })()
      """)
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertFalse(recordedRoutes.contains("/api/editor/table-edit"))
    XCTAssertFalse(recordedRoutes.contains("/api/ai/budget"))

    _ = try await page.evaluateJavaScript("document.getElementById('split-preview').click(); true")
    try await page.waitForWorkbench(
      """
      document.getElementById('workspace').classList.contains('split-editing') &&
      !document.getElementById('preview-panel').hidden &&
      !!document.querySelector('#preview-content table') &&
      !!document.querySelector('#preview-content math') &&
      (document.querySelector('#preview-content iframe.mermaid-diagram')?.getAttribute('src') || '').startsWith('/diagram.html#')
      """)
    let sideBySide = try await page.evaluateJavaScript(
      """
      (() => {
        const srcRect = document.querySelector('.source-editor').getBoundingClientRect();
        const prevRect = document.getElementById('preview-panel').getBoundingClientRect();
        return srcRect.width >= 180 && prevRect.width >= 180 &&
          prevRect.left >= srcRect.right - 2 &&
          Math.abs(prevRect.top - srcRect.top) < 40;
      })()
      """)
    XCTAssertEqual(sideBySide as? Bool, true)

    try await page.waitForWorkbench("document.getElementById('inspector').hidden")
    _ = try await page.evaluateJavaScript("document.getElementById('split-preview').click(); true")
    try await page.waitForWorkbench("!document.getElementById('inspector').hidden")
    _ = try await page.evaluateJavaScript("document.getElementById('split-preview').click(); true")

    let routesBeforeCursorMove = recordedRoutes.count
    _ = try await page.evaluateJavaScript(
      """
      (() => {
        const body = document.getElementById('body');
        const idx = body.value.indexOf('Alice');
        body.focus();
        body.setSelectionRange(idx, idx);
        body.dispatchEvent(new KeyboardEvent('keyup', { key: 'ArrowRight', bubbles: true }));
        return true;
      })()
      """)
    try await page.waitForWorkbench(
      """
      !document.getElementById('tableToolbar').hidden &&
      !document.getElementById('tableToolbar').classList.contains('hidden') &&
      document.getElementById('tableToolbar').getClientRects().length > 0
      """)
    let routesDuringCursorMove = Array(recordedRoutes.dropFirst(routesBeforeCursorMove))
    XCTAssertFalse(routesDuringCursorMove.contains("/api/editor/table-context"))
    XCTAssertFalse(routesDuringCursorMove.contains("/api/editor/table-edit"))

    _ = try await page.evaluateJavaScript(
      "document.querySelector('#tableToolbar [data-table-cmd=\"insertRowBelow\"]').click(); true")
    try await page.waitForWorkbench(
      "document.getElementById('body').value.includes('| Bob   | 20 |')")
    XCTAssertTrue(recordedRoutes.contains("/api/editor/table-edit"))

    _ = try await page.evaluateJavaScript(
      """
      (() => {
        document.dispatchEvent(new KeyboardEvent('keydown', {
          key: 'k', metaKey: true, bubbles: true, cancelable: true
        }));
        return true;
      })()
      """)
    try await page.waitForWorkbench(
      """
      document.getElementById('global-dialog').open === true &&
      document.getElementById('global-query').value === '' &&
      document.querySelector('#global-results h3')?.textContent === '快捷命令' &&
      document.querySelectorAll('#global-results button').length > 0
      """)
  }

  private func postJSON(
    _ urlString: String, _ payload: [String: Any], origin: String, bearer: String? = nil,
    tab: String? = nil
  ) async throws -> (Int, [String: Any]) {
    var req = URLRequest(url: try XCTUnwrap(URL(string: urlString)))
    req.httpMethod = "POST"
    req.setValue(origin, forHTTPHeaderField: "Origin")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    if let tab { req.setValue(tab, forHTTPHeaderField: "X-RepoPress-Tab") }
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    let (data, resp) = try await URLSession.shared.data(for: req)
    return (
      try XCTUnwrap((resp as? HTTPURLResponse)?.statusCode),
      try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    )
  }
}

@MainActor
private final class LoopbackSSEClient {
  private var connection: NWConnection?
  private var buffer = Data()
  private var seenText = ""
  private var closed = false
  private var waiters: [UUID: (CheckedContinuation<Bool, Never>, Task<Void, Never>)] = [:]
  private var connectContinuation: CheckedContinuation<Void, Error>?

  var accumulatedText: String { seenText }

  func connect(port: UInt16) async throws {
    let conn = NWConnection(
      host: .ipv4(.loopback), port: NWEndpoint.Port(integerLiteral: port), using: .tcp)
    connection = conn
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      connectContinuation = continuation
      conn.stateUpdateHandler = { [weak self] state in
        Task { @MainActor in
          switch state {
          case .ready:
            self?.finishConnect(.success(()))
            self?.receiveLoop()
          case .failed(let error):
            self?.markClosed()
            self?.finishConnect(.failure(error))
          case .cancelled:
            self?.markClosed()
            self?.finishConnect(.failure(CancellationError()))
          default: break
          }
        }
      }
      conn.start(queue: .main)
    }
  }

  func send(_ data: Data) async throws {
    guard let connection else { throw CancellationError() }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      connection.send(
        content: data,
        completion: .contentProcessed { error in
          if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }
  }

  func readSSEHeaders() async throws -> (status: Int, headers: [String: String]) {
    let separator = Data([13, 10, 13, 10])
    try await waitUntil("Timed out waiting for SSE headers") { buffer.range(of: separator) != nil }
    guard let split = buffer.range(of: separator) else { throw CancellationError() }
    let headText = String(decoding: buffer[..<split.lowerBound], as: UTF8.self)
    buffer = Data(buffer[split.upperBound...])
    seenText = String(decoding: buffer, as: UTF8.self)
    let lines = headText.components(separatedBy: "\r\n")
    let status = lines.first?.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let idx = line.firstIndex(of: ":") else { continue }
      headers[line[..<idx].lowercased()] = line[line.index(after: idx)...].trimmingCharacters(
        in: .whitespaces)
    }
    return (status, headers)
  }

  func waitForText(_ substring: String) async throws {
    try await waitUntil("Timed out waiting for SSE text: \(substring)") {
      seenText.contains(substring)
    }
  }

  func close() {
    markClosed()
    connection?.cancel()
    connection = nil
  }

  private func finishConnect(_ result: Result<Void, Error>) {
    guard let pending = connectContinuation else { return }
    connectContinuation = nil
    pending.resume(with: result)
  }

  private func receiveLoop() {
    guard let connection, !closed else { return }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
      [weak self] data, _, complete, error in
      Task { @MainActor in
        guard let self else { return }
        if let data, !data.isEmpty {
          self.buffer.append(data)
          self.seenText += String(decoding: data, as: UTF8.self)
        }
        if complete || error != nil {
          self.markClosed()
        } else {
          self.wakeWaiters(true)
          self.receiveLoop()
        }
      }
    }
  }

  private func waitUntil(_ failure: String, _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !predicate() {
      if !(await waitForData(until: deadline)) && !predicate() {
        throw NSError(
          domain: "LoopbackSSEClient", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
      }
    }
  }

  private func waitForData(until deadline: ContinuousClock.Instant) async -> Bool {
    if closed { return false }
    let remaining = ContinuousClock.now.duration(to: deadline)
    guard remaining > .zero else { return false }
    return await withCheckedContinuation { continuation in
      let id = UUID()
      let timer = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: remaining) } catch { return }
        guard let self, let pending = self.waiters.removeValue(forKey: id) else { return }
        pending.0.resume(returning: false)
      }
      waiters[id] = (continuation, timer)
    }
  }

  private func wakeWaiters(_ result: Bool) {
    let pending = waiters
    waiters.removeAll()
    for (_, entry) in pending {
      entry.1.cancel()
      entry.0.resume(returning: result)
    }
  }

  private func markClosed() {
    closed = true
    wakeWaiters(false)
  }
}
