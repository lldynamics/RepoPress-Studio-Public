import AppKit
import Foundation
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import SwiftUI
import XCTest
import os

@testable import PersonalSitePublisherMac

@MainActor
final class BrowserWorkbenchTransportEnhancementsTests: XCTestCase {
  func testMenuShowsCurrentSiteAndOffersPairingWithConnectionSettingsCollapsed() async throws {
    let suite = "BrowserWorkbenchMenuTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: root) }
    let (coordinator, siteBID) =
      try await WorkbenchLaunchCoordinatorTests
      .makeTwoSiteBrowserLaunchCoordinator(root: root, defaults: defaults)
    let store = try XCTUnwrap(coordinator.store)
    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let origin = "http://127.0.0.1:\(port)"
    defaults.set(true, forKey: "BrowserWorkbenchHTTP")
    defaults.set(origin, forKey: "BrowserWorkbenchHTTPAddress")

    let listenerStarts = OSAllocatedUnfairLock(initialState: 0)
    let browser = BrowserWorkbenchController(defaults: defaults, pairingLifetime: .seconds(4)) {
      _, _, _ in
      listenerStarts.withLock { $0 += 1 }
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return parameters
    }
    defer { browser.stop() }
    await browser.connect(coordinator, remote: false, address: "", restoring: true)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    var macWindowRequests = 0
    let ui = EditorAccessibilityFixture(
      BrowserWorkbenchMenu(coordinator: coordinator, browser: browser, pasteboard: pasteboard) {
        macWindowRequests += 1
      }
      .defaultAppStorage(defaults),
      width: 330, height: 640)
    defer { ui.tearDown() }
    let site = "browser-workbench-current-site"
    let status = "browser-workbench-service-status"
    let quickPair = "browser-workbench-quick-pair"
    let qr = "browser-workbench-pairing-qr"
    let copy = "browser-workbench-copy-pairing-link"
    let countdown = "browser-workbench-pairing-countdown"
    let expired = "browser-workbench-pairing-expired"
    let success = "browser-workbench-pairing-success"
    let advancedToggle = "browser-workbench-auto-approve-build"

    try await ui.wait {
      ui.element(identifier: site)?.accessibilityValue() as? String == "Site A"
        && ui.element(identifier: status)?.accessibilityValue() as? String == "仅本机可用"
        && ui.element(identifier: quickPair) != nil
    }
    XCTAssertTrue(
      ui.element(identifier: "browser-workbench-open-browser")?.isAccessibilityEnabled() == true)
    try ui.press(identifier: "browser-workbench-open-mac")
    XCTAssertEqual(macWindowRequests, 1)
    XCTAssertNil(ui.element(identifier: advancedToggle))

    try ui.press(identifier: quickPair)
    try await ui.wait {
      ui.element(identifier: qr) != nil && ui.element(identifier: copy) != nil
        && ui.element(identifier: countdown) != nil
        && ui.element(identifier: status)?.accessibilityValue() as? String == "已启用远程访问"
    }
    let overview = "browser-workbench-device-overview"
    try ui.press(identifier: overview)
    try await ui.wait { ui.element(identifier: qr) == nil }
    try ui.press(identifier: overview)
    try await ui.wait { ui.element(identifier: qr) != nil }
    try ui.press(identifier: copy)
    let firstLink = try XCTUnwrap(browser.pairingURL)
    XCTAssertEqual(pasteboard.string(forType: .string), firstLink.absoluteString)
    XCTAssertNil(ui.element(identifier: advancedToggle))

    let initialCountdown = try XCTUnwrap(ui.element(identifier: countdown))
    let initialTime = try XCTUnwrap(
      initialCountdown.accessibilityValue() as? String ?? initialCountdown.accessibilityLabel())
    try await ui.wait {
      guard let display = ui.element(identifier: countdown),
        let text = display.accessibilityValue() as? String ?? display.accessibilityLabel()
      else { return false }
      return text != initialTime
    }
    try await ui.wait(timeout: .seconds(7)) {
      ui.element(identifier: expired) != nil && ui.element(identifier: qr) == nil
        && ui.element(identifier: copy) == nil && ui.element(identifier: countdown) == nil
    }
    XCTAssertEqual(ui.element(identifier: quickPair)?.accessibilityLabel(), "重新生成")
    let expiredCode = try XCTUnwrap(firstLink.fragment?.dropFirst("code=".count))
    let rejected = try await postJSON(
      origin + "/api/pair", ["code": String(expiredCode)], origin: origin)
    XCTAssertEqual(rejected.0, 401)
    XCTAssertNil(ui.element(identifier: success))

    try ui.press(identifier: quickPair)
    try await ui.wait { browser.pairingURL != nil && browser.pairingURL != firstLink }
    XCTAssertEqual(listenerStarts.withLock { $0 }, 1)
    let link = try XCTUnwrap(browser.pairingURL)
    let code = try XCTUnwrap(link.fragment?.dropFirst("code=".count))
    let paired = try await postJSON(origin + "/api/pair", ["code": String(code)], origin: origin)
    XCTAssertEqual(paired.0, 200)
    try await ui.wait {
      ui.element(identifier: success) != nil && ui.element(identifier: qr) == nil
        && ui.element(identifier: copy) == nil && ui.element(identifier: countdown) == nil
    }

    store.selectProfile(siteBID)
    try await ui.wait {
      ui.element(identifier: site)?.accessibilityValue() as? String == "Site B"
        && ui.element(identifier: status)?.accessibilityValue() as? String == "已停止"
        && ui.element(identifier: success) == nil
    }
  }

  func testMenuOffersConnectionSettingsForAnInvalidAddressAndRetryForAnOccupiedPort() async throws {
    let suite = "BrowserWorkbenchRecoveryTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: root) }
    let (coordinator, _) =
      try await WorkbenchLaunchCoordinatorTests
      .makeTwoSiteBrowserLaunchCoordinator(root: root, defaults: defaults)
    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    defer { reservation.listener.cancel() }
    let port = reservation.port
    defaults.set(true, forKey: "BrowserWorkbenchHTTP")
    defaults.set("https://127.0.0.1:\(port)", forKey: "BrowserWorkbenchHTTPAddress")
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let browser = BrowserWorkbenchController(defaults: defaults) { _, _, _ in
      attempts.withLock { $0 += 1 }
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return parameters
    }
    defer { browser.stop() }
    let ui = EditorAccessibilityFixture(
      BrowserWorkbenchMenu(coordinator: coordinator, browser: browser, presentNativeWindow: {})
        .defaultAppStorage(defaults),
      width: 330, height: 640)
    defer { ui.tearDown() }
    let quickPair = "browser-workbench-quick-pair"
    let settings = "browser-workbench-check-connection-settings"
    let retry = "browser-workbench-retry-connection"

    try await ui.wait { ui.element(identifier: quickPair) != nil }
    try ui.press(identifier: quickPair)
    try await ui.wait { ui.element(identifier: settings) != nil }
    XCTAssertNil(ui.element(identifier: retry))
    XCTAssertEqual(attempts.withLock { $0 }, 0)
    try ui.press(identifier: settings)
    try await ui.wait { ui.element(label: "设备访问地址") != nil }

    let address = "http://127.0.0.1:\(port)"
    defaults.set(address, forKey: "BrowserWorkbenchHTTPAddress")
    try await ui.wait { browser.connectionRecovery == nil }
    await browser.connect(coordinator, remote: true, address: address, directHTTP: true)
    try await ui.wait { ui.element(identifier: retry) != nil }
    XCTAssertEqual(browser.message, "连接端口已被占用。释放端口后重试，或更改连接配置。")
    reservation.listener.cancel()
    try ui.press(identifier: retry)
    try await ui.wait { ui.element(identifier: "browser-workbench-pairing-qr") != nil }
    XCTAssertNil(ui.element(identifier: retry))
    XCTAssertEqual(attempts.withLock { $0 }, 2)
    XCTAssertEqual(browser.activeRemoteOrigin?.absoluteString, address)
  }

  func testMenuRevokesOnlyTheSelectedDeviceAndPreservesRememberedDevicesOnStop() async throws {
    let suite = "BrowserWorkbenchDeviceMenuTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer { try? FileManager.default.removeItem(at: root) }
    let (coordinator, _) =
      try await WorkbenchLaunchCoordinatorTests
      .makeTwoSiteBrowserLaunchCoordinator(root: root, defaults: defaults)
    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let host = "127.0.0.1:\(port)"
    let origin = "http://\(host)"
    let browser = BrowserWorkbenchController(defaults: defaults) { _, _, _ in
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return parameters
    }
    defer { browser.stop() }
    await browser.connect(coordinator, remote: true, address: origin, directHTTP: true)

    func pair() async throws -> String {
      let link = try XCTUnwrap(browser.pairingURL)
      let code = try XCTUnwrap(link.fragment?.dropFirst("code=".count))
      let reply = try await postJSON(origin + "/api/pair", ["code": String(code)], origin: origin)
      XCTAssertEqual(reply.0, 200)
      return try XCTUnwrap(reply.1["token"] as? String)
    }

    func remember(_ bearer: String, replacing key: String? = nil) async throws -> String {
      let reply = try await postJSON(
        origin + "/api/remember", [:], origin: origin, bearer: bearer, deviceKey: key)
      XCTAssertEqual(reply.0, 200)
      return try XCTUnwrap(reply.1["deviceKey"] as? String)
    }

    let bearerA = try await pair()
    let renamedA = try await postJSON(
      origin + "/api/device", ["name": "  书房 iPad  "], origin: origin, bearer: bearerA)
    let identityA = try XCTUnwrap(renamedA.1["device"] as? [String: String])
    XCTAssertEqual(renamedA.0, 200)
    XCTAssertEqual(identityA["name"], "书房 iPad")
    let invalidName = try await postJSON(
      origin + "/api/device", ["name": "第一行\n第二行"], origin: origin, bearer: bearerA)
    XCTAssertEqual(invalidName.0, 400)
    let originalA = try await remember(bearerA)
    let deviceA = try await remember(bearerA, replacing: originalA)
    XCTAssertNotEqual(originalA, deviceA)
    let rotatedA = try await postJSON(origin + "/api/list", [:], origin: origin, deviceKey: deviceA)
    XCTAssertEqual(rotatedA.1["device"] as? [String: String], identityA)
    let streamA = try await openSSE(
      port: port, host: host, method: "GET",
      headers: ["Origin: \(origin)", "X-RepoPress-LAN-Device: \(deviceA)"])
    defer { streamA.close() }
    let aliasA = try await openSSE(
      port: port, host: host, method: "GET",
      headers: ["Origin: \(origin)", "Authorization: Bearer \(bearerA)"])
    defer { aliasA.close() }

    await browser.pairUsingActiveConnection(coordinator)
    let bearerB = try await pair()
    let streamB = try await openSSE(
      port: port, host: host, method: "GET",
      headers: ["Origin: \(origin)", "Authorization: Bearer \(bearerB)"])
    defer { streamB.close() }
    let idA = BrowserWorkbenchAccess.credentialID("http:" + deviceA)
    let idB = BrowserWorkbenchAccess.credentialID("Bearer " + bearerB)
    XCTAssertEqual(Set(browser.devices.map(\.id)), [idA, idB])
    XCTAssertEqual(browser.devices.filter(\.isOnline).count, 2)

    let ui = EditorAccessibilityFixture(
      BrowserWorkbenchMenu(coordinator: coordinator, browser: browser, presentNativeWindow: {})
        .defaultAppStorage(defaults),
      width: 330, height: 640)
    defer { ui.tearDown() }
    let overview = "browser-workbench-device-overview"
    let summary = try XCTUnwrap(ui.element(identifier: overview)?.accessibilityLabel())
    XCTAssertTrue(summary.contains("2 台在线"))
    XCTAssertTrue(summary.contains("1 台已记住"))
    XCTAssertNil(ui.element(label: "当前在线"))
    XCTAssertNil(ui.element(identifier: "browser-workbench-pairing-qr"))
    try ui.press(identifier: overview)
    let revokeA = "browser-workbench-revoke-" + (try XCTUnwrap(identityA["id"]))
    try await ui.wait {
      ui.element(label: "当前在线") != nil && ui.element(identifier: revokeA) != nil
    }
    XCTAssertEqual(ui.element(identifier: revokeA)?.accessibilityLabel(), "撤销 书房 iPad 的连接")
    try ui.press(identifier: revokeA)
    let revokedStream = try await streamA.waitForEOF()
    let revokedAlias = try await aliasA.waitForEOF()
    XCTAssertTrue(revokedStream)
    XCTAssertTrue(revokedAlias)
    let removed = try await postJSON(origin + "/api/list", [:], origin: origin, deviceKey: deviceA)
    let removedAlias = try await postJSON(
      origin + "/api/list", [:], origin: origin, bearer: bearerA)
    let unaffected = try await postJSON(origin + "/api/list", [:], origin: origin, bearer: bearerB)
    XCTAssertEqual(removed.0, 401)
    XCTAssertEqual(removedAlias.0, 401)
    XCTAssertEqual(unaffected.0, 200)

    let deviceB = try await remember(bearerB)
    let savedB = BrowserWorkbenchAccess.credentialID("http:" + deviceB)
    let profileB = BrowserWorkbenchDeviceProfile(credentialID: idB)
    XCTAssertEqual(
      browser.devices,
      [
        BrowserWorkbenchDevice(
          id: savedB, isOnline: true, isRemembered: true, isLocal: false, profile: profileB)
      ])
    let stop = "browser-workbench-stop"
    let impact = "browser-workbench-stop-impact"
    try ui.press(identifier: stop)
    try await ui.wait { ui.element(identifier: impact) != nil }
    XCTAssertTrue(browser.running)
    try ui.press(identifier: "browser-workbench-cancel-stop")
    try await ui.wait { ui.element(identifier: impact) == nil }
    XCTAssertTrue(browser.running)
    try ui.press(identifier: stop)
    try await ui.wait { ui.element(identifier: "browser-workbench-confirm-stop") != nil }
    try ui.press(identifier: "browser-workbench-confirm-stop")
    let stoppedStream = try await streamB.waitForEOF()
    XCTAssertTrue(stoppedStream)
    XCTAssertFalse(browser.running)
    XCTAssertEqual(
      browser.devices,
      [
        BrowserWorkbenchDevice(
          id: savedB, isOnline: false, isRemembered: true, isLocal: false, profile: profileB)
      ])
    try await ui.wait { ui.element(label: "已记住 · 离线") != nil }

    await browser.restoreIfRemembered(coordinator)
    let restored = try await postJSON(origin + "/api/list", [:], origin: origin, deviceKey: deviceB)
    let stoppedSession = try await postJSON(
      origin + "/api/list", [:], origin: origin, bearer: bearerB)
    XCTAssertEqual(restored.0, 200)
    XCTAssertEqual(stoppedSession.0, 401)
  }

  func testMenuOnlyLaunchPreferenceUsesTheExistingKeyInGeneralSettings() async throws {
    let suite = "BrowserWorkbenchLaunchPreferenceTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: BrowserWorkbenchController.menuOnlyKey)
    let ui = EditorAccessibilityFixture(
      AppearanceSettingsView(
        autoRunPreflightBinding: .constant(false), scanRepositoryOnLaunch: .constant(false),
        masksPrivateContent: .constant(false)
      ).defaultAppStorage(defaults),
      width: 740, height: 680)
    defer { ui.tearDown() }
    let toggle = "browser-workbench-menu-only-launch"
    try await ui.wait { ui.element(identifier: toggle) != nil }
    XCTAssertTrue(defaults.bool(forKey: BrowserWorkbenchController.menuOnlyKey))
    try ui.press(identifier: toggle)
    try await ui.wait { !defaults.bool(forKey: BrowserWorkbenchController.menuOnlyKey) }
  }

  func testRequestHeadKeepAliveETagAndResponseHeaders() throws {
    let keepAliveCases: [(String, Bool)] = [
      ("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080", true),
      ("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nConnection: close", false),
      ("GET / HTTP/1.0\r\nHost: 127.0.0.1:8080", false),
      ("GET / HTTP/1.0\r\nHost: 127.0.0.1:8080\r\nConnection: keep-alive", true),
      (
        "GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nConnection: keep-alive\r\nConnection: close",
        false
      ),
    ]
    for (raw, expected) in keepAliveCases {
      XCTAssertEqual(try BrowserWorkbenchRequestHead(Data(raw.utf8)).wantsKeepAlive, expected)
    }

    let etagCases: [(String, Bool)] = [
      ("*", true), ("\"abc\"", true), ("W/\"abc\"", true),
      ("\"old\", w/\"abc\", \"other\"", true), ("\"other\"", false),
    ]
    for (value, expected) in etagCases {
      let head = try BrowserWorkbenchRequestHead(
        Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nIf-None-Match: \(value)".utf8))
      XCTAssertEqual(head.matchesETag("\"abc\""), expected)
    }

    let notModified = BrowserWorkbenchHTTPResponse.notModified(
      etag: "\"abc\"", cacheControl: "no-cache", keepAlive: true)
    let raw304 = String(decoding: notModified.bytes, as: UTF8.self)
    XCTAssertTrue(raw304.hasPrefix("HTTP/1.1 304 Not Modified\r\n"))
    XCTAssertFalse(raw304.contains("Content-Length:"))
    XCTAssertTrue(raw304.hasSuffix("\r\n\r\n"))
    for line in [
      "Connection: keep-alive\r\n", "ETag: \"abc\"\r\n", "Cache-Control: no-cache\r\n",
      "manifest-src 'self'",
    ] { XCTAssertTrue(raw304.contains(line)) }

    let sse = String(decoding: BrowserWorkbenchHTTPResponse.sseHeaders(), as: UTF8.self)
    XCTAssertTrue(sse.hasPrefix("HTTP/1.1 200 OK\r\n"))
    for line in [
      "Content-Type: text/event-stream; charset=utf-8\r\n", "Connection: close\r\n",
      "Cache-Control: no-store\r\n", "X-Accel-Buffering: no\r\n", "manifest-src 'self'",
    ] { XCTAssertTrue(sse.contains(line)) }
    XCTAssertFalse(sse.contains("Connection: keep-alive"))

    // Accept-Encoding parsing and body read timeout scaling.
    let gzipHead = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nAccept-Encoding: br, gzip;q=0.8".utf8))
    XCTAssertTrue(gzipHead.acceptsGzip)
    let noGzipHead = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nAccept-Encoding: gzip;q=0, deflate".utf8))
    XCTAssertFalse(noGzipHead.acceptsGzip)
    XCTAssertEqual(BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: 1_024), 15)
    XCTAssertEqual(BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: 10 * 1_024 * 1_024), 90)
    XCTAssertEqual(BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: 50 * 1_024 * 1_024), 120)
  }

  func testLoopbackServerKeepAliveSequentialAndPipelinedRequestsOverSingleSocket() async throws {
    let server = BrowserWorkbenchServer()
    var handled: [String] = []
    try await server.start(remoteOrigin: nil) { path, _ in
      handled.append(path)
      return ["ok": true, "path": path]
    }
    defer { server.stop() }

    let port = try XCTUnwrap(server.port)
    let host = "127.0.0.1:\(port)"
    let origin = "http://\(host)"
    let code = try XCTUnwrap(try server.localPairingURL().fragment?.dropFirst("code=".count))

    let socket = LoopbackTCPClient()
    defer { socket.close() }
    try await socket.connect(port: port)

    try await socket.send(httpPacket("GET", "/workbench.css", host: host))
    let css = try await socket.readHTTPResponse()
    XCTAssertEqual(css.status, 200)
    XCTAssertEqual(css.headers["connection"], "keep-alive")
    let cssETag = try XCTUnwrap(css.headers["etag"])
    XCTAssertFalse(css.body.isEmpty)

    try await socket.send(
      httpPacket("GET", "/workbench.css", host: host, headers: ["If-None-Match: \(cssETag)"]))
    let cached = try await socket.readHTTPResponse()
    XCTAssertEqual(cached.status, 304)
    XCTAssertEqual(cached.headers["connection"], "keep-alive")
    XCTAssertEqual(cached.headers["etag"], cssETag)
    XCTAssertTrue(cached.body.isEmpty)

    // Pipeline manifest, katex, and workbench-ai on the same Keep-Alive TCP connection.
    var pipeline = Data()
    pipeline.append(httpPacket("GET", "/manifest.webmanifest", host: host))
    pipeline.append(httpPacket("GET", "/katex.min.js", host: host))
    pipeline.append(httpPacket("GET", "/workbench-ai.js", host: host))
    try await socket.send(pipeline)

    let manifestResp = try await socket.readHTTPResponse()
    XCTAssertEqual(manifestResp.status, 200)
    XCTAssertEqual(manifestResp.headers["content-type"], "application/manifest+json; charset=utf-8")
    let manifestJSON = try XCTUnwrap(
      JSONSerialization.jsonObject(with: manifestResp.body) as? [String: Any])
    XCTAssertEqual(manifestJSON["short_name"] as? String, "RepoPress")

    let katexResp = try await socket.readHTTPResponse()
    XCTAssertEqual(katexResp.status, 200)
    XCTAssertFalse(katexResp.body.isEmpty)

    let aiResp = try await socket.readHTTPResponse()
    XCTAssertEqual(aiResp.status, 200)
    XCTAssertFalse(aiResp.body.isEmpty)

    let pairBody = try JSONSerialization.data(withJSONObject: ["code": String(code)])
    try await socket.send(
      httpPacket(
        "POST", "/api/pair", host: host,
        headers: ["Origin: \(origin)", "Content-Type: application/json"], body: pairBody))
    let paired = try await socket.readHTTPResponse()
    XCTAssertEqual(paired.status, 200)
    let pairedJSON = try XCTUnwrap(
      JSONSerialization.jsonObject(with: paired.body) as? [String: Any])
    let token = try XCTUnwrap(pairedJSON["token"] as? String)

    try await socket.send(
      httpPacket(
        "POST", "/api/list", host: host,
        headers: [
          "Origin: \(origin)", "Authorization: Bearer \(token)",
          "Content-Type: application/json",
        ],
        body: Data("{}".utf8)))
    let listed = try await socket.readHTTPResponse()
    XCTAssertEqual(listed.status, 200)
    XCTAssertEqual(handled, ["/api/list"])
  }

  func testAuthenticatedSSEStreamsBroadcastAndCloseOnLogoutRevokeAndStop() async throws {
    let server = BrowserWorkbenchServer()
    try await server.start(remoteOrigin: nil) { _, _ in ["ok": true] }
    defer { server.stop() }

    let port = try XCTUnwrap(server.port)
    let host = "127.0.0.1:\(port)"
    let origin = "http://\(host)"

    func pairToken() async throws -> String {
      let code = try XCTUnwrap(try server.localPairingURL().fragment?.dropFirst("code=".count))
      let (_, json) = try await postJSON(
        origin + "/api/pair", ["code": String(code)], origin: origin)
      return try XCTUnwrap(json["token"] as? String)
    }

    let token1 = try await pairToken()
    let token2 = try await pairToken()

    for (method, headers, body) in [
      ("GET", ["Origin: \(origin)"], Data()),
      ("POST", ["Origin: \(origin)", "Content-Type: application/json"], Data("{}".utf8)),
    ] {
      let unauth = LoopbackTCPClient()
      defer { unauth.close() }
      try await unauth.connect(port: port)
      try await unauth.send(
        httpPacket(method, "/api/events", host: host, headers: headers, body: body))
      let response = try await unauth.readHTTPResponse()
      XCTAssertEqual(response.status, 401)
    }

    let ssePost = try await openSSE(
      port: port, host: host, method: "POST",
      headers: [
        "Origin: \(origin)", "Authorization: Bearer \(token1)", "Content-Type: application/json",
      ],
      body: Data("{}".utf8))
    defer { ssePost.close() }

    let sseGet = try await openSSE(
      port: port, host: host, method: "GET", headers: ["Authorization: Bearer \(token2)"])
    defer { sseGet.close() }

    server.broadcast(event: "drafts-changed", payload: ["revision": 42])
    try await ssePost.waitForText("event: drafts-changed\ndata: {\"revision\":42}\n\n")
    try await sseGet.waitForText("event: drafts-changed\ndata: {\"revision\":42}\n\n")

    let (logoutStatus, _) = try await postJSON(
      origin + "/api/logout", [:], origin: origin, bearer: token1)
    XCTAssertEqual(logoutStatus, 200)
    let postClosed = try await ssePost.waitForEOF()
    XCTAssertTrue(postClosed)

    server.broadcast(event: "health-changed", payload: ["version": 3])
    try await sseGet.waitForText("event: health-changed\ndata: {\"version\":3}\n\n")

    server.revokeAll()
    let getClosedAfterRevoke = try await sseGet.waitForEOF()
    XCTAssertTrue(getClosedAfterRevoke)

    let token3 = try await pairToken()
    let sseStop = try await openSSE(
      port: port, host: host, method: "GET", headers: ["Authorization: Bearer \(token3)"])
    defer { sseStop.close() }
    server.stop()
    let closedOnStop = try await sseStop.waitForEOF()
    XCTAssertTrue(closedOnStop)
  }

  func testTrustedLANCapabilitiesAndSiteScopeUpdate() throws {
    let suite = "TrustedLANScopeTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    XCTAssertEqual(Set(BrowserWorkbenchTrustedLAN.Capability.allCases), [.building, .updatingSite])
    XCTAssertFalse(BrowserWorkbenchTrustedLAN.isAutoApproved(.building, defaults: defaults))
    XCTAssertFalse(BrowserWorkbenchTrustedLAN.isAutoApproved(.updatingSite, defaults: defaults))

    BrowserWorkbenchTrustedLAN.setAutoApproved(.building, true, defaults: defaults)
    XCTAssertTrue(BrowserWorkbenchTrustedLAN.isAutoApproved(.building, defaults: defaults))
    XCTAssertFalse(BrowserWorkbenchTrustedLAN.isAutoApproved(.updatingSite, defaults: defaults))

    BrowserWorkbenchTrustedLAN.setAutoApproved(.updatingSite, true, defaults: defaults)
    XCTAssertTrue(BrowserWorkbenchTrustedLAN.isAutoApproved(.updatingSite, defaults: defaults))
    BrowserWorkbenchTrustedLAN.setAutoApproved(.building, false, defaults: defaults)
    XCTAssertFalse(BrowserWorkbenchTrustedLAN.isAutoApproved(.building, defaults: defaults))

    let siteA = UUID()
    let siteB = UUID()
    let scopeA = BrowserWorkbenchTrustedLAN.Scope(
      workspace: "/tmp/workspace.json", site: siteA, origin: "http://127.0.0.1:18463",
      identity: nil)
    let scopeB = scopeA.updatingSite(siteB)
    XCTAssertEqual(
      scopeB,
      .init(
        workspace: scopeA.workspace, site: siteB, origin: scopeA.origin, identity: scopeA.identity))

    var grants = BrowserWorkbenchTrustedLAN(scope: scopeA)
    let proof = "http:" + BrowserWorkbenchAccess.randomSecret()
    try grants.register(proof, replacing: nil, defaults: defaults)
    try grants.updateSite(siteB, defaults: defaults)
    XCTAssertEqual(grants.scope, scopeB)
    let reloaded = try XCTUnwrap(BrowserWorkbenchTrustedLAN.load(defaults))
    XCTAssertEqual(reloaded.scope, scopeB)
    XCTAssertTrue(reloaded.accepts(proof))
  }

  func testControllerSiteSwitchRebindsSessionAndBroadcastsSafely() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "bw-controller-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { do { try FileManager.default.removeItem(at: root) } catch {} }

    let suite = "BrowserControllerTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let (coordinator, siteBID) =
      try await WorkbenchLaunchCoordinatorTests.makeTwoSiteBrowserLaunchCoordinator(
        root: root, defaults: defaults)
    let store = try XCTUnwrap(coordinator.store)
    let siteAID = store.activeProfileID

    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let host = "127.0.0.1:\(port)"
    let origin = "https://\(host)"

    let controller = BrowserWorkbenchController(defaults: defaults) { _, _, _ in
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return parameters
    }
    defer { controller.stopAndForget() }

    await controller.connect(
      coordinator, remote: true, address: origin, lanIdentityID: "Fixture", directHTTP: false)
    XCTAssertTrue(controller.running)
    let pairingURL = try XCTUnwrap(controller.pairingURL)
    let code = try XCTUnwrap(pairingURL.fragment?.dropFirst("code=".count))

    let paired = try await postJSON(
      "http://\(host)/api/pair", ["code": String(code)], origin: origin)
    XCTAssertEqual(paired.0, 200)
    let bearer = try XCTUnwrap(paired.1["token"] as? String)
    let browserKey = UUID().uuidString
    let remembered = try await postJSONWithHeaders(
      "http://\(host)/api/remember", [:], origin: origin, bearer: bearer, browserKey: browserKey)
    XCTAssertEqual(remembered.status, 200)
    let cookie = try XCTUnwrap(
      remembered.setCookie?.components(separatedBy: ";").first)

    let sse = try await openSSE(
      port: port, host: host, method: "POST",
      headers: [
        "Origin: \(origin)", "Cookie: \(cookie)", "X-RepoPress-Device: \(browserKey)",
        "Content-Type: application/json",
      ],
      body: Data("{}".utf8))
    defer { sse.close() }

    BrowserWorkbenchTrustedLAN.setAutoApproved(.updatingSite, true, defaults: defaults)
    let switched = try await postJSONWithHeaders(
      "http://\(host)/api/site/switch", ["name": "Site B"], origin: origin,
      cookie: cookie, browserKey: browserKey)
    XCTAssertEqual(switched.status, 200)
    XCTAssertEqual(switched.json["switched"] as? Bool, true)
    XCTAssertTrue(controller.running)
    XCTAssertEqual(store.activeProfileID, siteBID)
    XCTAssertEqual(BrowserWorkbenchTrustedLAN.load(defaults)?.scope.site, siteBID)

    try await sse.waitForText("event: site-changed")
    let listed = try await postJSONWithHeaders(
      "http://\(host)/api/list", [:], origin: origin, cookie: cookie, browserKey: browserKey)
    XCTAssertEqual(listed.status, 200)
    XCTAssertEqual(listed.json["siteID"] as? String, siteBID.uuidString)
    XCTAssertEqual(listed.json["siteName"] as? String, "Site B")
    let titles = (listed.json["drafts"] as? [[String: Any]])?.compactMap { $0["title"] as? String }
    XCTAssertEqual(titles, ["Draft B"])
    let staleSite = try await postJSONWithHeaders(
      "http://\(host)/api/create", ["title": "Stale site draft"], origin: origin,
      cookie: cookie, browserKey: browserKey, expectedSite: siteAID)
    XCTAssertEqual(staleSite.status, 412)
    XCTAssertFalse(store.drafts.contains { $0.title == "Stale site draft" })

    let secretMarker = "CONFIDENTIAL_BODY_MARKER_991"
    let created = try await postJSONWithHeaders(
      "http://\(host)/api/create", ["title": secretMarker], origin: origin,
      cookie: cookie, browserKey: browserKey)
    XCTAssertEqual(created.status, 200)
    try await sse.waitForText("event: drafts-changed")
    try await sse.waitForText("event: health-changed")
    let sseLog = sse.accumulatedText
    XCTAssertFalse(sseLog.contains(secretMarker))
    XCTAssertFalse(sseLog.contains(browserKey))
    XCTAssertFalse(sseLog.contains(bearer))

    let rotated = try await postJSONWithHeaders(
      "http://\(host)/api/remember", [:], origin: origin, bearer: bearer,
      cookie: cookie, browserKey: browserKey)
    XCTAssertEqual(rotated.status, 200)
    let newCookie = try XCTUnwrap(rotated.setCookie?.components(separatedBy: ";").first)
    XCTAssertNotEqual(newCookie, cookie)
    let closedAfterRotation = try await sse.waitForEOF()
    XCTAssertTrue(closedAfterRotation)
    let originalDevice = try await postJSONWithHeaders(
      "http://\(host)/api/list", [:], origin: origin, cookie: cookie, browserKey: browserKey)
    XCTAssertEqual(originalDevice.status, 401)
    let currentDevice = try await postJSONWithHeaders(
      "http://\(host)/api/list", [:], origin: origin, cookie: newCookie, browserKey: browserKey)
    XCTAssertEqual(currentDevice.status, 200)

    // Concurrent auto-rebindable site switch is serialized with 409, and an unrelated manual
    // profile switch still stops the server even while another target rebind is pending.
    let siteAName = try XCTUnwrap(store.profiles.first { $0.id == siteAID }?.name)
    controller.pendingAutoRebindTargetID = UUID()
    let overlappingSwitch = try await postJSONWithHeaders(
      "http://\(host)/api/site/switch", ["name": siteAName], origin: origin,
      cookie: newCookie, browserKey: browserKey)
    XCTAssertEqual(overlappingSwitch.status, 409)
    store.selectProfile(siteAID)
    XCTAssertFalse(controller.running)
    controller.pendingAutoRebindTargetID = nil

    // Render BrowserWorkbenchMenu in both HTTP and TLS modes to exercise disabled toggle states.
    _ = NSApplication.shared
    let menuWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 360, height: 640),
      styleMask: [.titled], backing: .buffered, defer: false)
    defer {
      menuWindow.contentView = NSHostingView(rootView: EmptyView())
      menuWindow.orderOut(nil)
    }
    for (httpMode, lanMode) in [(true, false), (false, true)] {
      defaults.set(httpMode, forKey: "BrowserWorkbenchHTTP")
      defaults.set(lanMode, forKey: "BrowserWorkbenchDirectLAN")
      menuWindow.contentView = NSHostingView(
        rootView: BrowserWorkbenchMenu(
          coordinator: coordinator, browser: controller, showingDevices: true,
          presentNativeWindow: {}
        )
        .defaultAppStorage(defaults))
      menuWindow.orderBack(nil)
      menuWindow.contentView?.layoutSubtreeIfNeeded()
      menuWindow.displayIfNeeded()
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  func testDirectHTTPNeverGrantsTrustedLANAutoApprovalAndGzipSSEExpiryAndPromptCancel() async throws
  {
    let suite = "BrowserHardeningTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let host = "127.0.0.1:\(port)"
    let origin = "http://\(host)"
    let scope = BrowserWorkbenchTrustedLAN.Scope(
      workspace: "/tmp/ws.json", site: UUID(), origin: origin, identity: nil)

    var observedTrustedFlags: [Bool] = []
    let server = BrowserWorkbenchServer(defaults: defaults) { _, _, _ in
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: port))
      return params
    }
    try await server.start(
      remoteOrigin: try XCTUnwrap(URL(string: origin)), lanIdentityID: nil, directHTTP: true,
      deviceScope: scope
    ) { _, _ in
      observedTrustedFlags.append(BrowserWorkbenchRequestContext.current.isTrustedLANPeer)
      return ["ok": true]
    }
    defer { server.stop() }

    // 1. Direct HTTP remembered device never receives isTrustedLANPeer == true.
    let code = try XCTUnwrap(try server.remotePairingURL().fragment?.dropFirst("code=".count))
    let paired = try await postJSON(origin + "/api/pair", ["code": String(code)], origin: origin)
    let bearer = try XCTUnwrap(paired.1["token"] as? String)
    let remembered = try await postJSON(
      origin + "/api/remember", [:], origin: origin, bearer: bearer)
    XCTAssertEqual(remembered.0, 200)
    let deviceKey = try XCTUnwrap(remembered.1["deviceKey"] as? String)
    let listed = try await postJSON(origin + "/api/list", [:], origin: origin, deviceKey: deviceKey)
    XCTAssertEqual(listed.0, 200)
    XCTAssertEqual(observedTrustedFlags, [false, false])

    // 2. Gzip negotiation, Vary header, and 304 ETag matching over raw TCP.
    let socket = LoopbackTCPClient()
    defer { socket.close() }
    try await socket.connect(port: port)
    try await socket.send(
      httpPacket("GET", "/workbench.js", host: host, headers: ["Accept-Encoding: gzip"]))
    let gzipped = try await socket.readHTTPResponse()
    XCTAssertEqual(gzipped.status, 200)
    XCTAssertEqual(gzipped.headers["content-encoding"], "gzip")
    XCTAssertEqual(gzipped.headers["vary"], "Accept-Encoding")
    let gzipETag = try XCTUnwrap(gzipped.headers["etag"])
    XCTAssertTrue(gzipETag.hasSuffix("-gzip\""))
    XCTAssertEqual(gzipped.body.prefix(2), Data([0x1f, 0x8b]))

    try await socket.send(
      httpPacket(
        "GET", "/workbench.js", host: host,
        headers: ["Accept-Encoding: gzip", "If-None-Match: \(gzipETag)"]))
    let gzip304 = try await socket.readHTTPResponse()
    XCTAssertEqual(gzip304.status, 304)
    XCTAssertEqual(gzip304.headers["vary"], "Accept-Encoding")
    XCTAssertTrue(gzip304.body.isEmpty)

    // Small asset (< 1024 bytes) stays uncompressed cleanly.
    try await socket.send(
      httpPacket("GET", "/workbench-diagram.js", host: host, headers: ["Accept-Encoding: gzip"]))
    let smallAsset = try await socket.readHTTPResponse()
    XCTAssertEqual(smallAsset.status, 200)
    XCTAssertNil(smallAsset.headers["content-encoding"])

    // Chunked body upload hits extended body read timeout path cleanly.
    let uploadBody = Data("{\"hello\":\"world\"}".utf8)
    let uploadHead =
      "POST /api/list HTTP/1.1\r\nHost: \(host)\r\nOrigin: \(origin)\r\n"
      + "X-RepoPress-LAN-Device: \(deviceKey)\r\nContent-Type: application/json\r\n"
      + "Content-Length: \(uploadBody.count)\r\n\r\n"
    try await socket.send(Data(uploadHead.utf8))
    try await Task.sleep(for: .milliseconds(40))
    try await socket.send(uploadBody)
    let uploadResp = try await socket.readHTTPResponse()
    XCTAssertEqual(uploadResp.status, 200)

    // 3. SSE expiry pruning (bearer session expired + device revoked) and backpressure disconnect.
    var fakeNow = ContinuousClock.now
    let localPort = try XCTUnwrap(server.port)
    let localHost = "127.0.0.1:\(localPort)"
    let localOrigin = "http://\(localHost)"
    server.access = try BrowserWorkbenchAccess(
      port: localPort, remoteOrigin: URL(string: origin), directHTTP: true, now: { fakeNow })
    let localCode = try XCTUnwrap(try server.localPairingURL().fragment?.dropFirst("code=".count))
    let localPaired = try await postJSON(
      localOrigin + "/api/pair", ["code": String(localCode)], origin: localOrigin)
    let localBearer = try XCTUnwrap(localPaired.1["token"] as? String)
    let bearerSSE = try await openSSE(
      port: localPort, host: localHost, method: "POST",
      headers: [
        "Origin: \(localOrigin)", "Authorization: Bearer \(localBearer)",
        "Content-Type: application/json",
      ],
      body: Data("{}".utf8))
    defer { bearerSSE.close() }
    fakeNow = fakeNow.advanced(by: .seconds(9 * 3600))
    server.broadcast(event: "drafts-changed", payload: ["revision": 1])
    let expiredClosed = try await bearerSSE.waitForEOF()
    XCTAssertTrue(expiredClosed)

    // Backpressure disconnects a client whose pending queue exceeds cap.
    let deviceSSE = try await openSSE(
      port: port, host: host, method: "POST",
      headers: [
        "Origin: \(origin)", "X-RepoPress-LAN-Device: \(deviceKey)",
        "Content-Type: application/json",
      ],
      body: Data("{}".utf8))
    defer { deviceSSE.close() }
    let sseID = try XCTUnwrap(server.sseClients.keys.first)
    server.sseClients[sseID]?.pendingSendCount = BrowserWorkbenchServer.SSEClient.maxPendingSends
    server.sendSSEData(Data(": ping\n\n".utf8), to: sseID)
    XCTAssertNil(server.sseClients[sseID])
    let backpressureClosed = try await deviceSSE.waitForEOF()
    XCTAssertTrue(backpressureClosed)

    // Revoked/removed LAN device grant is pruned on next SSE check.
    let deviceSSE2 = try await openSSE(
      port: port, host: host, method: "POST",
      headers: [
        "Origin: \(origin)", "X-RepoPress-LAN-Device: \(deviceKey)",
        "Content-Type: application/json",
      ],
      body: Data("{}".utf8))
    defer { deviceSSE2.close() }
    defaults.removeObject(forKey: BrowserWorkbenchTrustedLAN.key)
    server.pruneExpiredSSEClients()
    let revokedDeviceClosed = try await deviceSSE2.waitForEOF()
    XCTAssertTrue(revokedDeviceClosed)

    // 4. BrowserWorkbenchBuildPrompt.acquireLock cancels queued waiters immediately.
    let initialAcquired = await BrowserWorkbenchBuildPrompt.acquireLock()
    XCTAssertTrue(initialAcquired)
    let cancelledWaiter = Task { @MainActor in
      await BrowserWorkbenchBuildPrompt.acquireLock()
    }
    let nextWaiter = Task { @MainActor in
      await BrowserWorkbenchBuildPrompt.acquireLock()
    }
    await Task.yield()
    await Task.yield()
    cancelledWaiter.cancel()
    let cancelledResult = await cancelledWaiter.value
    XCTAssertFalse(cancelledResult)
    BrowserWorkbenchBuildPrompt.releaseLock()
    let nextResult = await nextWaiter.value
    XCTAssertTrue(nextResult)
    let preCancelled = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      return await BrowserWorkbenchBuildPrompt.acquireLock()
    }
    let preCancelledResult = await preCancelled.value
    XCTAssertFalse(preCancelledResult)
    BrowserWorkbenchBuildPrompt.releaseLock()
  }

  private func openSSE(
    port: UInt16, host: String, method: String, headers: [String], body: Data = Data()
  ) async throws -> LoopbackTCPClient {
    let client = LoopbackTCPClient()
    try await client.connect(port: port)
    try await client.send(
      httpPacket(method, "/api/events", host: host, headers: headers, body: body))
    let head = try await client.readSSEHeaders()
    XCTAssertEqual(head.status, 200)
    XCTAssertEqual(head.headers["content-type"], "text/event-stream; charset=utf-8")
    try await client.waitForText(": connected\n\n")
    return client
  }

  private func httpPacket(
    _ method: String, _ path: String, host: String, headers: [String] = [], body: Data = Data()
  ) -> Data {
    var lines = ["\(method) \(path) HTTP/1.1", "Host: \(host)"] + headers
    if method == "POST" { lines.append("Content-Length: \(body.count)") }
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
  }

  private func postJSON(
    _ urlString: String, _ payload: [String: Any], origin: String,
    bearer: String? = nil, deviceKey: String? = nil, expectedSite: UUID? = nil
  ) async throws -> (Int, [String: Any]) {
    var req = URLRequest(url: try XCTUnwrap(URL(string: urlString)))
    req.httpMethod = "POST"
    req.setValue(origin, forHTTPHeaderField: "Origin")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    if let deviceKey { req.setValue(deviceKey, forHTTPHeaderField: "X-RepoPress-LAN-Device") }
    if let expectedSite {
      req.setValue(expectedSite.uuidString, forHTTPHeaderField: "X-RepoPress-Site")
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    let (data, resp) = try await URLSession.shared.data(for: req)
    return (
      try XCTUnwrap((resp as? HTTPURLResponse)?.statusCode),
      try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    )
  }

  private func postJSONWithHeaders(
    _ urlString: String, _ payload: [String: Any], origin: String,
    bearer: String? = nil, cookie: String? = nil, browserKey: String? = nil,
    expectedSite: UUID? = nil
  ) async throws -> (status: Int, json: [String: Any], setCookie: String?) {
    var req = URLRequest(url: try XCTUnwrap(URL(string: urlString)))
    req.httpMethod = "POST"
    req.httpShouldHandleCookies = false
    req.setValue(origin, forHTTPHeaderField: "Origin")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
    if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
    if let browserKey { req.setValue(browserKey, forHTTPHeaderField: "X-RepoPress-Device") }
    if let expectedSite {
      req.setValue(expectedSite.uuidString, forHTTPHeaderField: "X-RepoPress-Site")
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let http = try XCTUnwrap(resp as? HTTPURLResponse)
    return (
      http.statusCode,
      try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]),
      http.value(forHTTPHeaderField: "Set-Cookie")
    )
  }
}

@MainActor
private final class LoopbackTCPClient {
  private var connection: NWConnection?
  private var buffer = Data()
  private var seenText = ""
  private var closed = false
  private var waiters: [UUID: (CheckedContinuation<Bool, Never>, Task<Void, Never>)] = [:]
  private var connectContinuation: CheckedContinuation<Void, Error>?

  var accumulatedText: String { seenText }

  private func finishConnect(_ result: Result<Void, Error>) {
    guard let pending = connectContinuation else { return }
    connectContinuation = nil
    pending.resume(with: result)
  }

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

  func readHTTPResponse() async throws -> (status: Int, headers: [String: String], body: Data) {
    let parsed = try await readHead()
    if parsed.status == 304 { return (parsed.status, parsed.headers, Data()) }
    let length = Int(parsed.headers["content-length"] ?? "") ?? 0
    try await waitUntil("Incomplete HTTP response body") { buffer.count >= length }
    let body = Data(buffer.prefix(length))
    buffer = Data(buffer.dropFirst(length))
    return (parsed.status, parsed.headers, body)
  }

  func readSSEHeaders() async throws -> (status: Int, headers: [String: String]) {
    let head = try await readHead()
    seenText = String(decoding: buffer, as: UTF8.self)
    return head
  }

  func waitForText(_ substring: String) async throws {
    try await waitUntil("Timed out waiting for SSE text: \(substring)") {
      seenText.contains(substring)
    }
  }

  func waitForEOF() async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !closed { if !(await waitForData(until: deadline)) { break } }
    return closed
  }

  func close() {
    markClosed()
    connection?.cancel()
    connection = nil
  }

  private func readHead() async throws -> (status: Int, headers: [String: String]) {
    let separator = Data([13, 10, 13, 10])
    try await waitUntil("Timed out waiting for HTTP response head") {
      buffer.range(of: separator) != nil
    }
    guard let split = buffer.range(of: separator) else { throw CancellationError() }
    let headText = String(decoding: buffer[..<split.lowerBound], as: UTF8.self)
    buffer = Data(buffer[split.upperBound...])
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
          domain: "LoopbackTCPClient", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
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
