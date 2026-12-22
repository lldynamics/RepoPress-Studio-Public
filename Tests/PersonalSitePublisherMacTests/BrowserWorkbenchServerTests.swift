import Foundation
import Network
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import XCTest
import os

@testable import PersonalSitePublisherMac

@MainActor
final class BrowserWorkbenchServerTests: XCTestCase {
  func testPairingGroupsConnectionsByHostAndSharesAnUnknownPeerBudget() {
    let first = NWEndpoint.hostPort(host: "192.0.2.7", port: 1234)
    let second = NWEndpoint.hostPort(host: "192.0.2.7", port: 5678)
    XCTAssertEqual(BrowserWorkbenchServer.pairingPeer(for: first), "192.0.2.7")
    XCTAssertEqual(
      BrowserWorkbenchServer.pairingPeer(for: first),
      BrowserWorkbenchServer.pairingPeer(for: second))
    XCTAssertEqual(BrowserWorkbenchServer.pairingPeer(for: nil), "unknown")
    XCTAssertEqual(BrowserWorkbenchServer.pairingPeer(for: .unix(path: "/tmp/test")), "unknown")
  }

  func testRememberedBrowserSurvivesListenerRestartAndCanSignOut() async throws {
    try await verifyRememberedBrowser(directHTTP: false)
  }

  func testCertificateFreeLANPairsRestoresAndRevokesWithoutCookies() async throws {
    try await verifyRememberedBrowser(directHTTP: true)
  }

  private func verifyRememberedBrowser(directHTTP: Bool) async throws {
    let suite = "BrowserDeviceTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let port = reservation.port
    reservation.listener.cancel()
    let base = "127.0.0.1:" + String(port)
    let origin = try XCTUnwrap(URL(string: (directHTTP ? "http://" : "https://") + base))
    let scope = BrowserWorkbenchTrustedLAN.Scope(
      workspace: "Test", site: UUID(), origin: origin.absoluteString,
      identity: directHTTP ? nil : "Fixture")
    // Exercise the direct-listener routing and HTTP protocol using an isolated transport.
    func launch(_ scope: BrowserWorkbenchTrustedLAN.Scope) async throws -> BrowserWorkbenchServer {
      let server = BrowserWorkbenchServer(defaults: defaults) { _, _, _ in
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(
          host: .ipv4(.loopback), port: .init(integerLiteral: port))
        return params
      }
      try await server.start(
        remoteOrigin: origin, lanIdentityID: scope.identity, directHTTP: directHTTP,
        deviceScope: scope
      ) {
        _, _ in
        XCTAssertFalse(BrowserWorkbenchRequestContext.current.localBrowser)
        return ["areas": ["writing", "library", "reading", "images", "site"]]
      }
      return server
    }
    var key = UUID().uuidString
    func post(
      _ path: String, _ fields: [String: String] = [:], bearer: String? = nil,
      cookie: String? = nil, browserKey: String? = nil
    ) async throws -> (HTTPURLResponse, [String: Any]) {
      let url = try XCTUnwrap(URL(string: "http://" + base + "/api/" + path))
      var req = URLRequest(url: url)
      req.httpMethod = "POST"
      req.httpShouldHandleCookies = false
      req.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.setValue(bearer.map { "Bearer " + $0 }, forHTTPHeaderField: "Authorization")
      req.setValue(cookie, forHTTPHeaderField: "Cookie")
      req.setValue(
        browserKey, forHTTPHeaderField: directHTTP ? "X-RepoPress-LAN-Device" : "X-RepoPress-Device"
      )
      req.httpBody = try JSONSerialization.data(withJSONObject: fields)
      let (data, response) = try await URLSession.shared.data(for: req)
      return (
        try XCTUnwrap(response as? HTTPURLResponse),
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      )
    }
    let first = try await launch(scope)
    defer { first.stop() }
    let url = try first.remotePairingURL()
    let code = try XCTUnwrap(url.fragment).dropFirst("code=".count)
    let paired = try await post("pair", ["code": String(code)])
    let bearer = try XCTUnwrap(paired.1["token"] as? String)
    let enrolled = try await post("remember", bearer: bearer, browserKey: key)
    XCTAssertEqual(enrolled.0.statusCode, 200)
    let header = enrolled.0.value(forHTTPHeaderField: "Set-Cookie")
    let cookie: String?
    if directHTTP {
      XCTAssertNil(header)
      key = try XCTUnwrap(enrolled.1["deviceKey"] as? String)
      XCTAssertEqual(key.count, 64)
      cookie = nil
    } else {
      XCTAssertTrue(try XCTUnwrap(header).contains("Secure; HttpOnly; SameSite=Strict"))
      cookie = header?.components(separatedBy: ";").first
    }
    first.stop()
    let wrong = try await launch(
      .init(workspace: "Other", site: scope.site, origin: scope.origin, identity: scope.identity))
    let otherWorkspace = try await post("list", cookie: cookie, browserKey: key)
    XCTAssertEqual(otherWorkspace.0.statusCode, 401)
    wrong.stop()
    let restored = try await launch(scope)
    defer { restored.stop() }
    let noKey = try await post("list", cookie: cookie)
    XCTAssertEqual(noKey.0.statusCode, 401)
    let accepted = try await post("list", cookie: cookie, browserKey: key)
    XCTAssertEqual(accepted.0.statusCode, 200)
    XCTAssertEqual((accepted.1["areas"] as? [String])?.count, 5)
    let signedOut = try await post("logout", cookie: cookie, browserKey: key)
    XCTAssertEqual(signedOut.0.statusCode, 200)
    let afterLogout = try await post("list", cookie: cookie, browserKey: key)
    XCTAssertEqual(afterLogout.0.statusCode, 401)
  }

  func testOnlyReverseProxyRequiresTheFixedLoopbackPort() throws {
    let origin = try XCTUnwrap(URL(string: "https://studio.local:18462"))
    XCTAssertEqual(
      BrowserWorkbenchController.requestedLoopbackPort(remoteOrigin: nil, lanIdentityID: nil), 0)
    XCTAssertEqual(
      BrowserWorkbenchController.requestedLoopbackPort(remoteOrigin: origin, lanIdentityID: nil),
      18461)
    XCTAssertEqual(
      BrowserWorkbenchController.requestedLoopbackPort(remoteOrigin: origin, lanIdentityID: "cert"),
      0)
  }

  func testPairingAndSessionsAreBoundToOriginAndExpire() throws {
    var time = ContinuousClock.now
    let remote = try XCTUnwrap(URL(string: "https://workbench.example:443/"))
    var access = try BrowserWorkbenchAccess(port: 4567, remoteOrigin: remote, now: { time })
    let local = access.localOrigin
    let other = try XCTUnwrap(access.remoteOrigin)
    XCTAssertEqual(other, "https://workbench.example")

    let link = try access.pairingURL(remote: true)
    XCTAssertNil(link.query)
    let code = try XCTUnwrap(link.fragment?.dropFirst("code=".count)).description
    XCTAssertThrowsError(try access.pair(code: code, origin: local))
    let token = try access.pair(code: code, origin: other)
    XCTAssertThrowsError(try access.pair(code: code, origin: other))

    let headers = ["authorization": "Bearer \(token)"]
    try access.authenticate(headers, origin: other)
    XCTAssertThrowsError(try access.authenticate(headers, origin: local))
    let second = try access.pairingURL(remote: false)
    let expired = try XCTUnwrap(second.fragment?.dropFirst("code=".count)).description
    time = time.advanced(by: .seconds(121))
    XCTAssertThrowsError(try access.pair(code: expired, origin: local))
    try access.authenticate(headers, origin: other)
    time = time.advanced(by: .seconds(8 * 3600))
    XCTAssertThrowsError(try access.authenticate(headers, origin: other))
  }

  func testOnlyConfiguredOriginsAndUnambiguousFixedLengthRequestsAreAccepted() throws {
    let local = "127.0.0.1:4321"
    let remote = "https://workbench.example"
    let access = try BrowserWorkbenchAccess(port: 4321, remoteOrigin: URL(string: remote))
    XCTAssertEqual(try access.checkOrigin(["host": local, "origin": remote]), remote)
    XCTAssertThrowsError(try access.checkOrigin(["host": local]))
    XCTAssertThrowsError(try access.checkOrigin(["host": "other.example", "origin": remote]))
    XCTAssertThrowsError(
      try access.checkOrigin(["host": local, "origin": "https://other.example"]))
    XCTAssertThrowsError(
      try access.checkOrigin(["host": "workbench.example", "origin": access.localOrigin]))
    for raw in ["http://example.org", "https://user@example.org", "https://example.org/admin"] {
      let url = try XCTUnwrap(URL(string: raw))
      XCTAssertThrowsError(try BrowserWorkbenchAccess.canonicalRemoteOrigin(url))
    }

    func parse(_ extra: String) throws -> BrowserWorkbenchRequestHead {
      try .init(Data(("POST /api/save HTTP/1.1\r\nHost: " + local + "\r\n" + extra).utf8))
    }
    XCTAssertEqual(try parse("Content-Length: 42").bodySize, 42)
    for header in [
      "Content-Length: -1", "Content-Length: 4194305", "Transfer-Encoding: chunked",
      "Content-Length: 0\r\nContent-Length: 3", "Content-Length: 0\r\nHost: workbench.example",
    ] {
      XCTAssertThrowsError(try parse(header))
    }
  }

  func testDirectTLSAndLoopbackHaveSeparateOriginRules() throws {
    let auth = try BrowserWorkbenchAccess(
      port: 4567, remoteOrigin: URL(string: "https://studio.local:18462"))
    let local = ["host": "127.0.0.1:4567", "origin": auth.localOrigin]
    let remote = ["host": "studio.local:18462", "origin": "https://studio.local:18462"]
    XCTAssertEqual(try auth.checkOrigin(local, via: .local), auth.localOrigin)
    XCTAssertEqual(try auth.checkOrigin(remote, via: .directTLS), auth.remoteOrigin)
    XCTAssertThrowsError(try auth.checkOrigin(local, via: .directTLS))
    XCTAssertThrowsError(try auth.checkOrigin(remote, via: .local))
    XCTAssertThrowsError(
      try auth.checkOrigin(
        ["host": "127.0.0.1:4567", "origin": "https://studio.local:18462"], via: .local))
    for address in ["10.1.2.3", "172.31.0.1", "192.168.1.12", "fdab::3"] {
      XCTAssertTrue(BrowserWorkbenchLANIdentity.isLANAddress(address))
    }
    for address in [
      "0.0.0.0", "127.0.0.1", "172.32.0.1", "203.0.113.1", "::1", "::", "2001:db8::1",
    ] {
      XCTAssertFalse(BrowserWorkbenchLANIdentity.isLANAddress(address))
    }
  }

  func testBonjourPrefersReachableHardwareOverVirtualBridge() {
    let resolved = ["192.168.111.1", "169.254.20.10", "192.168.5.10"]
    XCTAssertEqual(
      BrowserWorkbenchLANIdentity.preferredLANAddress(
        resolved: resolved, active: Set(resolved), physical: ["169.254.20.10", "192.168.5.10"]),
      "192.168.5.10")
    XCTAssertEqual(
      BrowserWorkbenchLANIdentity.preferredLANAddress(
        resolved: [resolved[0]], active: Set(resolved), physical: ["169.254.20.10", "192.168.5.10"]),
      resolved[0])
    XCTAssertNil(
      BrowserWorkbenchLANIdentity.preferredLANAddress(
        resolved: ["127.0.0.1"], active: ["127.0.0.1"], physical: []))
  }

  func testPlainHTTPRequiresExplicitModeAndAnAssignedPrivateAddress() throws {
    let url = try XCTUnwrap(URL(string: "http://studio.local:18463"))
    XCTAssertThrowsError(try BrowserWorkbenchController.remoteOrigin(url.absoluteString))
    XCTAssertEqual(
      try BrowserWorkbenchController.remoteOrigin(url.absoluteString, directHTTP: true), url)
    XCTAssertEqual(
      BrowserWorkbenchController.requestedLoopbackPort(remoteOrigin: url, lanIdentityID: nil), 0)
    for value in [
      "http://studio.local", "http://studio.local:80", "https://studio.local:18463",
      "http://studio.local:18463/path",
    ] {
      XCTAssertThrowsError(try BrowserWorkbenchController.remoteOrigin(value, directHTTP: true))
    }
    for host in ["127.0.0.1", "0.0.0.0", "203.0.113.2"] {
      let invalid = try XCTUnwrap(URL(string: "http://" + host + ":18463"))
      XCTAssertThrowsError(
        try BrowserWorkbenchLANIdentity.listenParameters(
          origin: invalid, identityID: nil, localPort: 0))
    }
    let access = try BrowserWorkbenchAccess(port: 4567, remoteOrigin: url, directHTTP: true)
    let remote = ["origin": url.absoluteString, "host": "studio.local:18463"]
    XCTAssertEqual(try access.checkOrigin(remote, via: .directHTTP), url.absoluteString)
    XCTAssertThrowsError(try access.checkOrigin(remote, via: .local))
    XCTAssertThrowsError(
      try access.checkOrigin(
        ["origin": url.absoluteString, "host": "wrong.local:18463"], via: .directHTTP))
    XCTAssertNil(
      BrowserWorkbenchTrustedLAN.proof(
        in: [
          "cookie": "__Host-RepoPressDevice=" + String(repeating: "a", count: 64),
          "x-repopress-device": UUID().uuidString,
        ], via: .directHTTP))
    XCTAssertNil(
      BrowserWorkbenchTrustedLAN.proof(
        in: ["x-repopress-lan-device": String(repeating: "a", count: 64)], via: .directTLS))
  }

  func testFailedDirectTLSSetupNeverLeavesAPlaintextFallback() async throws {
    let server = BrowserWorkbenchServer { _, _, _ in
      throw BrowserWorkbenchFailure(status: 400, message: "测试证书不可用")
    }
    do {
      try await server.start(
        remoteOrigin: URL(string: "https://studio.local:18462"), lanIdentityID: "fixture"
      ) { _, _ in [:] }
      XCTFail("Expected TLS setup to fail")
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, 400)
    }
    XCTAssertNil(server.port)
    XCTAssertThrowsError(try server.localPairingURL())
    XCTAssertThrowsError(try server.remotePairingURL())
  }

  func testLoopbackServesStaticResourcesAndOnlyPairedAPICallsReachHandler() async throws {
    let server = BrowserWorkbenchServer()
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 5
    let session = URLSession(configuration: config)
    defer {
      session.invalidateAndCancel()
      server.stop()
    }
    var handled: [String] = []
    try await server.start(remoteOrigin: nil) { route, _ in
      handled.append(route)
      return ["ok": true]
    }
    let port = try XCTUnwrap(server.port)
    let origin = "http://127.0.0.1:\(port)"
    let link = try server.localPairingURL()
    let code = try XCTUnwrap(link.fragment?.dropFirst("code=".count)).description
    XCTAssertThrowsError(try server.remotePairingURL())

    func post(_ route: String, _ json: [String: String], token: String? = nil) async throws -> (
      Int, [String: Any]
    ) {
      var request = URLRequest(url: try XCTUnwrap(URL(string: origin + route)))
      request.httpMethod = "POST"
      request.setValue(origin, forHTTPHeaderField: "Origin")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
      request.httpBody = try JSONSerialization.data(withJSONObject: json)
      let (data, details) = try await session.data(for: request)
      return (
        try XCTUnwrap((details as? HTTPURLResponse)?.statusCode),
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      )
    }
    for path in ["/", "/workbench.css", "/workbench.js"] {
      let (body, details) = try await session.data(from: try XCTUnwrap(URL(string: origin + path)))
      let http = try XCTUnwrap(details as? HTTPURLResponse)
      XCTAssertEqual(http.statusCode, 200)
      XCTAssertNotNil(http.value(forHTTPHeaderField: "Content-Security-Policy"))
      XCTAssertFalse(body.isEmpty)
    }
    let denied = try await post("/api/list", [:])
    XCTAssertEqual(denied.0, 401)
    let paired = try await post("/api/pair", ["code": code])
    XCTAssertEqual(paired.0, 200)
    let token = try XCTUnwrap(paired.1["token"] as? String)
    let replayed = try await post("/api/pair", ["code": code])
    XCTAssertEqual(replayed.0, 401)
    let allowed = try await post("/api/list", [:], token: token)
    XCTAssertEqual(allowed.0, 200)
    server.revokeAll()
    let revoked = try await post("/api/list", [:], token: token)
    XCTAssertEqual(revoked.0, 401)
    XCTAssertEqual(handled, ["/api/list"])
    server.stop()
    XCTAssertNil(server.port)
    XCTAssertThrowsError(try server.localPairingURL())
  }

  func testISOLatin1NonASCIICookieHeaderAcceptedAndStrictASCIIRejected() throws {
    let rawCookieRequest =
      "GET / HTTP/1.1\r\nHost: 127.0.0.1:4321\r\n"
      + "Cookie: theme=caf\u{00E9}\r\nCookie: locale=M\u{00FC}nchen"
    let cookieData = try XCTUnwrap(rawCookieRequest.data(using: .isoLatin1))
    let head = try BrowserWorkbenchRequestHead(cookieData)
    XCTAssertEqual(head.headers["cookie"], "theme=caf\u{00E9}; locale=M\u{00FC}nchen")

    let rawStrictRequest =
      "GET / HTTP/1.1\r\nHost: 127.0.0.1:4321\r\nOrigin: https://caf\u{00E9}.example"
    let strictData = try XCTUnwrap(rawStrictRequest.data(using: .isoLatin1))
    XCTAssertThrowsError(try BrowserWorkbenchRequestHead(strictData)) { error in
      XCTAssertEqual((error as? BrowserWorkbenchFailure)?.status, 400)
    }
  }

  func testLoopbackAndLANConnectionPoolsAreIsolatedAtSixteenConnections() async throws {
    let suite = "BrowserPoolIsolationTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reservation = try await startStaticLoopbackHTTPServer(responseData: Data())
    let lanPort = reservation.port
    reservation.listener.cancel()
    let origin = try XCTUnwrap(URL(string: "http://127.0.0.1:\(lanPort)"))
    let scope = BrowserWorkbenchTrustedLAN.Scope(
      workspace: "PoolTest", site: UUID(), origin: origin.absoluteString, identity: nil)

    let server = BrowserWorkbenchServer(defaults: defaults) { _, _, _ in
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(
        host: .ipv4(.loopback), port: .init(integerLiteral: lanPort))
      return params
    }
    try await server.start(
      remoteOrigin: origin, lanIdentityID: nil, directHTTP: true, deviceScope: scope
    ) { _, _ in [:] }
    defer { server.stop() }
    let loopbackPort = try XCTUnwrap(server.port)

    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 5
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }

    let queue = DispatchQueue(label: "BrowserWorkbenchPoolIsolationTests")

    func openHeldConnection(to port: UInt16) async throws -> NWConnection {
      let connection = NWConnection(
        host: .ipv4(.loopback),
        port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)),
        using: .tcp
      )
      let resumed = OSAllocatedUnfairLock(initialState: false)
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, Error>) in
        connection.stateUpdateHandler = { state in
          switch state {
          case .ready:
            let shouldResume = resumed.withLock { done -> Bool in
              if done { return false }
              done = true
              return true
            }
            if shouldResume { continuation.resume() }
          case .failed(let error):
            let shouldResume = resumed.withLock { done -> Bool in
              if done { return false }
              done = true
              return true
            }
            if shouldResume { continuation.resume(throwing: error) }
          case .cancelled:
            let shouldResume = resumed.withLock { done -> Bool in
              if done { return false }
              done = true
              return true
            }
            if shouldResume { continuation.resume(throwing: CancellationError()) }
          default:
            break
          }
        }
        connection.start(queue: queue)
      }
      return connection
    }

    func attemptHTTPGet(on port: UInt16) async -> Data {
      guard let nwPort = NWEndpoint.Port(rawValue: port) else { return Data() }
      let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
      defer { connection.cancel() }
      let resumed = OSAllocatedUnfairLock(initialState: false)
      return await withCheckedContinuation { continuation in
        let finish: @Sendable (Data) -> Void = { data in
          let shouldResume = resumed.withLock { done -> Bool in
            if done { return false }
            done = true
            return true
          }
          if shouldResume { continuation.resume(returning: data) }
        }
        connection.stateUpdateHandler = { state in
          switch state {
          case .ready:
            let payload = Data(
              "GET / HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
            connection.send(
              content: payload,
              completion: .contentProcessed { error in
                if error != nil {
                  finish(Data())
                  return
                }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) {
                  data, _, _, _ in
                  finish(data ?? Data())
                }
              }
            )
          case .failed, .cancelled:
            finish(Data())
          default:
            break
          }
        }
        connection.start(queue: queue)
      }
    }

    var lanHeld: [NWConnection] = []
    defer { for conn in lanHeld { conn.cancel() } }
    for _ in 0..<16 {
      lanHeld.append(try await openHeldConnection(to: lanPort))
    }
    for _ in 0..<100 where server.clients.values.filter({ $0.kind == .directHTTP }).count < 16 {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(server.clients.values.filter { $0.kind == .directHTTP }.count, 16)

    let rejectedLAN = await attemptHTTPGet(on: lanPort)
    XCTAssertTrue(rejectedLAN.isEmpty)
    XCTAssertEqual(server.clients.values.filter { $0.kind == .directHTTP }.count, 16)

    let loopbackProbeSession = URLSession(configuration: config)
    let (_, loopbackResp) = try await loopbackProbeSession.data(
      from: try XCTUnwrap(URL(string: "http://127.0.0.1:\(loopbackPort)/"))
    )
    loopbackProbeSession.invalidateAndCancel()
    XCTAssertEqual((loopbackResp as? HTTPURLResponse)?.statusCode, 200)

    for conn in lanHeld { conn.cancel() }
    lanHeld.removeAll()
    for _ in 0..<100 where !server.clients.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(server.clients.isEmpty)

    var loopbackHeld: [NWConnection] = []
    defer { for conn in loopbackHeld { conn.cancel() } }
    for _ in 0..<16 {
      loopbackHeld.append(try await openHeldConnection(to: loopbackPort))
    }
    for _ in 0..<100 where server.clients.values.filter({ $0.kind == .local }).count < 16 {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(server.clients.values.filter { $0.kind == .local }.count, 16)

    let rejectedLoopback = await attemptHTTPGet(on: loopbackPort)
    XCTAssertTrue(rejectedLoopback.isEmpty)
    XCTAssertEqual(server.clients.values.filter { $0.kind == .local }.count, 16)

    let (_, lanResp) = try await session.data(
      from: try XCTUnwrap(URL(string: "http://127.0.0.1:\(lanPort)/"))
    )
    XCTAssertEqual((lanResp as? HTTPURLResponse)?.statusCode, 200)
  }
}
