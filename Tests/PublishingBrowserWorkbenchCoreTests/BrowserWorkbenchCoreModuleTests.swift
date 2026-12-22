import CoreGraphics
import Foundation
import ImageIO
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts
import UniformTypeIdentifiers
import XCTest

final class BrowserWorkbenchCoreModuleTests: XCTestCase {
  func testPairingCapacityRejectsNewGrantsAndPreservesExistingSessions() throws {
    var access = try BrowserWorkbenchAccess(port: 18461, remoteOrigin: nil)
    let origin = access.localOrigin
    func code(from url: URL) throws -> String {
      String(try XCTUnwrap(url.fragment?.dropFirst("code=".count)))
    }

    var pending: [String] = []
    for _ in 0..<24 { pending.append(try code(from: access.pairingURL(remote: false))) }
    XCTAssertThrowsError(try access.pairingURL(remote: false)) {
      XCTAssertEqual(($0 as? BrowserWorkbenchFailure)?.status, 429)
    }

    var sessions: [String] = []
    for value in pending {
      sessions.append(try access.pair(code: value, origin: origin))
    }
    while sessions.count < 32 {
      let value = try code(from: access.pairingURL(remote: false))
      sessions.append(try access.pair(code: value, origin: origin))
    }
    let nextCode = try code(from: access.pairingURL(remote: false))
    XCTAssertThrowsError(try access.pair(code: nextCode, origin: origin)) {
      XCTAssertEqual(($0 as? BrowserWorkbenchFailure)?.status, 429)
    }
    let first = try XCTUnwrap(sessions.first)
    let firstAuthorization = "Bearer \(first)"
    XCTAssertTrue(access.isAuthorized(authorization: firstAuthorization, origin: origin))
    access.revokeSession(id: BrowserWorkbenchAccess.credentialID(firstAuthorization))
    let replacement = try access.pair(code: nextCode, origin: origin)
    XCTAssertFalse(access.isAuthorized(authorization: firstAuthorization, origin: origin))
    XCTAssertTrue(
      sessions.dropFirst().allSatisfy {
        access.isAuthorized(authorization: "Bearer \($0)", origin: origin)
      })
    XCTAssertTrue(access.isAuthorized(authorization: "Bearer \(replacement)", origin: origin))
  }

  func testRememberedDeviceCapacityRetainsExistingDevicesAndAllowsReplacement() throws {
    let suite = "BrowserWorkbenchDeviceCapacity." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var lan = BrowserWorkbenchTrustedLAN(
      scope: .init(
        workspace: "fixture", site: UUID(), origin: "https://studio.local",
        identity: "Fixture"))
    let originalDevices = (0..<32).map { "fixture-device-\($0)" }
    for proof in originalDevices { try lan.register(proof, replacing: nil, defaults: defaults) }

    let replacement = "fixture-replacement"
    XCTAssertThrowsError(try lan.register(replacement, replacing: nil, defaults: defaults)) {
      XCTAssertEqual(($0 as? BrowserWorkbenchFailure)?.status, 429)
    }
    XCTAssertTrue(originalDevices.allSatisfy(lan.accepts))
    XCTAssertFalse(lan.accepts(replacement))

    let oldProof = try XCTUnwrap(originalDevices.first)
    try lan.register(replacement, replacing: oldProof, defaults: defaults)
    let persisted = try XCTUnwrap(BrowserWorkbenchTrustedLAN.load(defaults))
    XCTAssertFalse(persisted.accepts(oldProof))
    XCTAssertTrue(persisted.accepts(replacement))
    XCTAssertTrue(originalDevices.dropFirst().allSatisfy(persisted.accepts))
  }

  func testHTTPRequestHeadKeepAliveETagGzipNegotiationAndTimeoutScaling() throws {
    let head = try BrowserWorkbenchRequestHead(
      Data(
        """
        GET /workbench.js HTTP/1.1\r
        Host: 127.0.0.1:8080\r
        Accept-Encoding: br\r
        Accept-Encoding: gzip;q=0.9\r
        Cookie: a=1\r
        Cookie: b=2
        """.utf8))
    XCTAssertTrue(head.wantsKeepAlive)
    XCTAssertTrue(head.acceptsGzip)
    XCTAssertEqual(head.headers["cookie"], "a=1; b=2")

    let http11Close = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nConnection: close".utf8))
    XCTAssertFalse(http11Close.wantsKeepAlive)

    let http10Default = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.0\r\nHost: 127.0.0.1:8080".utf8))
    XCTAssertFalse(http10Default.wantsKeepAlive)
    XCTAssertFalse(http10Default.acceptsGzip)

    let http10Keep = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.0\r\nHost: 127.0.0.1:8080\r\nConnection: Keep-Alive".utf8))
    XCTAssertTrue(http10Keep.wantsKeepAlive)

    let disabledGzip = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nAccept-Encoding: gzip;q=0, identity".utf8))
    XCTAssertFalse(disabledGzip.acceptsGzip)

    let postHead = try BrowserWorkbenchRequestHead(
      Data("POST /api/image HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nContent-Length: 128".utf8))
    XCTAssertEqual(postHead.bodySize, 128)

    XCTAssertEqual(BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: 2_048), 15)
    XCTAssertEqual(BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: 10 * 1_024 * 1_024), 90)
    XCTAssertEqual(BrowserWorkbenchRequestHead.bodyReadTimeoutSeconds(for: 64 * 1_024 * 1_024), 120)

    let raw = Data(String(repeating: "hello browser workbench ", count: 200).utf8)
    let compressed = try XCTUnwrap(BrowserWorkbenchHTTPResponse.gzipCompress(raw))
    XCTAssertLessThan(compressed.count, raw.count)
    XCTAssertNil(BrowserWorkbenchHTTPResponse.gzipCompress(Data("tiny".utf8)))

    var asset = BrowserWorkbenchHTTPResponse(type: "text/javascript; charset=utf-8", body: raw)
    asset.etag = "\"abc\""
    asset.gzipETag = "\"abc-gzip\""
    asset.gzippedBody = compressed
    asset.cacheControl = "no-cache"

    let identityResponse = asset.negotiated(for: disabledGzip)
    XCTAssertEqual(identityResponse.status, 200)
    XCTAssertNil(identityResponse.contentEncoding)
    XCTAssertTrue(identityResponse.varyAcceptEncoding)

    var gzippedResponse = asset.negotiated(for: head)
    gzippedResponse.keepAlive = true
    gzippedResponse.diagramDocument = true
    gzippedResponse.cookie = BrowserWorkbenchTrustedLAN.cookie("abc", age: 60)
    XCTAssertEqual(gzippedResponse.status, 200)
    XCTAssertEqual(gzippedResponse.contentEncoding, "gzip")
    XCTAssertTrue(gzippedResponse.varyAcceptEncoding)
    let serialized = String(decoding: gzippedResponse.bytes.prefix(600), as: UTF8.self)
    XCTAssertTrue(serialized.contains("HTTP/1.1 200 OK"))
    XCTAssertTrue(serialized.contains("Connection: keep-alive"))
    XCTAssertTrue(serialized.contains("Content-Encoding: gzip"))
    XCTAssertTrue(serialized.contains("X-Frame-Options: SAMEORIGIN"))
    XCTAssertTrue(serialized.contains("Set-Cookie: __Host-RepoPressDevice=abc"))

    let revalidatedHead = try BrowserWorkbenchRequestHead(
      Data(
        """
        GET /workbench.js HTTP/1.1\r
        Host: 127.0.0.1:8080\r
        Accept-Encoding: gzip\r
        If-None-Match: W/"other", W/"abc-gzip"
        """.utf8))
    let notModified = asset.negotiated(for: revalidatedHead)
    XCTAssertEqual(notModified.status, 304)
    XCTAssertTrue(notModified.varyAcceptEncoding)
    let notModifiedText = String(decoding: notModified.bytes, as: UTF8.self)
    XCTAssertTrue(notModifiedText.contains("HTTP/1.1 304 Not Modified"))

    let wildcardHead = try BrowserWorkbenchRequestHead(
      Data("GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nIf-None-Match: *".utf8))
    XCTAssertTrue(wildcardHead.matchesETag("\"anything\""))

    let jsonResponse = try BrowserWorkbenchHTTPResponse.json(["ok": true])
    XCTAssertEqual(jsonResponse.status, 200)
    XCTAssertThrowsError(try BrowserWorkbenchHTTPResponse.json(["bad": Double.nan]))

    let sse = String(decoding: BrowserWorkbenchHTTPResponse.sseHeaders(), as: UTF8.self)
    XCTAssertTrue(sse.contains("Connection: close\r\n"))
    XCTAssertFalse(sse.contains("Connection: keep-alive"))
  }

  func testAccessPairingExpiryAndTrustedLANLifetimes() throws {
    let suite = "BrowserWorkbenchCoreModuleTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    XCTAssertEqual(
      try BrowserWorkbenchAccess.canonicalRemoteOrigin(
        try XCTUnwrap(URL(string: "HTTPS://Studio.Local:443/"))),
      "https://studio.local")
    XCTAssertEqual(
      try BrowserWorkbenchAccess.canonicalRemoteOrigin(
        try XCTUnwrap(URL(string: "http://192.168.1.8:18462")), directHTTP: true),
      "http://192.168.1.8:18462")
    XCTAssertThrowsError(
      try BrowserWorkbenchAccess.canonicalRemoteOrigin(
        try XCTUnwrap(URL(string: "http://192.168.1.8:80")), directHTTP: true))
    XCTAssertThrowsError(
      try BrowserWorkbenchAccess.canonicalRemoteOrigin(
        try XCTUnwrap(URL(string: "https://studio.local/path"))))

    var clock = ContinuousClock.now
    var access = try BrowserWorkbenchAccess(
      port: 18461,
      remoteOrigin: URL(string: "https://studio.local:18462"),
      directHTTP: false,
      now: { clock }
    )
    let localPairing = try access.pairingURL(remote: false)
    XCTAssertEqual(localPairing.host, "127.0.0.1")
    XCTAssertEqual(
      try access.checkOrigin(
        ["host": "127.0.0.1:18461", "origin": "http://127.0.0.1:18461"], via: .local),
      "http://127.0.0.1:18461")
    XCTAssertEqual(
      try access.checkOrigin(
        ["host": "studio.local:18462", "origin": "https://studio.local:18462"], via: .reverseProxy),
      "https://studio.local:18462")
    XCTAssertThrowsError(try access.checkHost([:], via: .local))
    XCTAssertThrowsError(
      try access.checkOrigin(["host": "studio.local:18462"], via: .directTLS))
    XCTAssertThrowsError(
      try access.checkOrigin(
        ["host": "studio.local:18462", "origin": "https://evil.example"], via: .directTLS))

    let link = try access.makePairingLink(remote: true)
    XCTAssertEqual(link.expiresAt, clock + BrowserWorkbenchAccess.defaultPairingLifetime)
    let code = try XCTUnwrap(link.url.fragment?.dropFirst("code=".count))
    let origin = try access.checkOrigin(
      ["host": "studio.local:18462", "origin": "https://studio.local:18462"], via: .directTLS)
    let token = try access.pair(code: String(code), origin: origin)
    try access.authenticate(["authorization": "Bearer \(token)"], origin: origin)
    XCTAssertThrowsError(try access.pair(code: "short", origin: origin))

    access.signOut(authorization: "Bearer \(token)")
    XCTAssertThrowsError(
      try access.authenticate(["authorization": "Bearer \(token)"], origin: origin))

    let secondURL = try access.pairingURL(remote: true)
    let secondCode = try XCTUnwrap(secondURL.fragment?.dropFirst("code=".count))
    let secondToken = try access.pair(code: String(secondCode), origin: origin)
    clock = clock.advanced(by: .seconds(9 * 3600))
    XCTAssertFalse(access.isAuthorized(authorization: "Bearer \(secondToken)", origin: origin))
    access.revokeAll()

    XCTAssertEqual(BrowserWorkbenchTrustedLAN.directHTTPLifetime, 14 * 24 * 3600)
    XCTAssertEqual(BrowserWorkbenchTrustedLAN.lifetime, 365 * 24 * 3600)
    BrowserWorkbenchTrustedLAN.setAutoApproved(.building, true, defaults: defaults)
    BrowserWorkbenchTrustedLAN.setAutoApproved(.updatingSite, true, defaults: defaults)
    XCTAssertTrue(BrowserWorkbenchTrustedLAN.isAutoApproved(.building, defaults: defaults))
    XCTAssertTrue(BrowserWorkbenchTrustedLAN.isAutoApproved(.updatingSite, defaults: defaults))

    let siteA = UUID()
    let siteB = UUID()
    var lan = BrowserWorkbenchTrustedLAN(
      scope: .init(
        workspace: "/tmp/ws.json", site: siteA, origin: "https://studio.local:18462",
        identity: "Fixture"))
    XCTAssertNil(BrowserWorkbenchTrustedLAN.load(defaults))
    XCTAssertThrowsError(
      try lan.enroll(browserKey: "not-a-uuid", replacing: nil, defaults: defaults))

    let browserKey = UUID().uuidString
    let cookieToken = try lan.enroll(browserKey: browserKey, replacing: nil, defaults: defaults)
    let proof = try XCTUnwrap(
      BrowserWorkbenchTrustedLAN.proof(
        in: [
          "cookie": "\(BrowserWorkbenchTrustedLAN.cookieName)=\(cookieToken)",
          "x-repopress-device": browserKey,
        ], via: .directTLS))
    XCTAssertTrue(lan.accepts(proof))
    XCTAssertNil(BrowserWorkbenchTrustedLAN.proof(in: [:], via: .directTLS))
    XCTAssertNil(BrowserWorkbenchTrustedLAN.proof(in: [:], via: .local))

    let hexKey = BrowserWorkbenchAccess.randomSecret()
    let httpProof = try XCTUnwrap(
      BrowserWorkbenchTrustedLAN.proof(
        in: ["x-repopress-lan-device": hexKey], via: .directHTTP))
    try lan.register(
      httpProof, replacing: nil, lifetime: BrowserWorkbenchTrustedLAN.directHTTPLifetime,
      defaults: defaults)
    XCTAssertTrue(lan.accepts(httpProof))
    try lan.updateSite(siteB, defaults: defaults)
    XCTAssertEqual(BrowserWorkbenchTrustedLAN.load(defaults)?.scope.site, siteB)
    try lan.forget(proof, defaults: defaults)
    try lan.forget(httpProof, defaults: defaults)
    XCTAssertFalse(lan.hasDevices)
    XCTAssertNil(BrowserWorkbenchTrustedLAN.load(defaults))
  }

  func testSVGAllowlistValidatorRejectsScriptNamespacesAndAllowsSafeVector() throws {
    let safeSVG = Data(
      """
      <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 24 24">
        <defs><linearGradient id="g"><stop offset="0%" stop-color="#000"/></linearGradient></defs>
        <path id="p" d="M0 0h10v10z" fill="url(#g)"/>
        <use xlink:href="#p"/>
      </svg>
      """.utf8)
    XCTAssertTrue(BrowserWorkbenchSVGValidator.isSafeStaticSVG(safeSVG))
    XCTAssertEqual(try BrowserWorkbenchSVGValidator.validateStaticSVG(safeSVG), safeSVG)

    for unsafe in [
      "<svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>",
      "<svg xmlns:s=\"http://www.w3.org/2000/svg\"><s:foreignObject/></svg>",
      "<svg xmlns=\"http://www.w3.org/2000/svg\"><rect fill=\"url(https://evil.example/x)\"/></svg>",
      "<svg xmlns=\"http://www.w3.org/2000/svg\"><use href=\"https://evil.example/a#b\"/></svg>",
      "<!DOCTYPE svg><svg xmlns=\"http://www.w3.org/2000/svg\"/>",
      "<html xmlns=\"http://www.w3.org/1999/xhtml\"/>",
      "<svg xmlns=\"http://www.w3.org/2000/svg\"><rect onclick=\"x\"/></svg>",
      "not xml at all",
    ] {
      XCTAssertFalse(BrowserWorkbenchSVGValidator.isSafeStaticSVG(Data(unsafe.utf8)))
    }
  }

  func testImageUploadStagesValidPNGHEICAndSafeSVGAndRejectsInvalidInputs() throws {
    let safeSVG = Data(
      "<svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"4\" height=\"4\"/></svg>".utf8)
    let stagedSVG = try BrowserWorkbenchImageUpload.stage(
      name: "diagram.svg", encoded: safeSVG.base64EncodedString(), allowSVG: true)
    defer {
      BrowserWorkbenchImageUpload.removeStagingDirectory(stagedSVG.deletingLastPathComponent())
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: stagedSVG.path))

    let unsafeSVG = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><script/></svg>".utf8)
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(
        name: "bad.svg", encoded: unsafeSVG.base64EncodedString(), allowSVG: true))
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(name: "bad.svg", encoded: "!!!", allowSVG: true))

    let pngData = try make1x1ImageData(type: .png)
    let stagedPNG = try BrowserWorkbenchImageUpload.stage(
      name: "pixel.png", encoded: pngData.base64EncodedString())
    defer {
      BrowserWorkbenchImageUpload.removeStagingDirectory(stagedPNG.deletingLastPathComponent())
    }
    XCTAssertEqual(stagedPNG.pathExtension, "png")

    if let heicData = try? make1x1ImageData(type: .heic) {
      let stagedHEIC = try BrowserWorkbenchImageUpload.stage(
        name: "photo.heic", encoded: heicData.base64EncodedString())
      defer {
        BrowserWorkbenchImageUpload.removeStagingDirectory(stagedHEIC.deletingLastPathComponent())
      }
      XCTAssertEqual(stagedHEIC.pathExtension, "jpg")
    }

    // Reject mismatches, invalid filenames, unsupported extensions, and oversized payloads.
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(
        name: "spoof.jpg", encoded: pngData.base64EncodedString()))
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(
        name: "spoof.heic", encoded: pngData.base64EncodedString()))
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(name: "../escape.png", encoded: ""))
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(name: "doc.pdf", encoded: "AAAA"))
    XCTAssertThrowsError(
      try BrowserWorkbenchImageUpload.stage(
        name: "huge.png", encoded: String(repeating: "A", count: 9 * 1024 * 1024)))
    BrowserWorkbenchImageUpload.removeStagingDirectory(
      FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)"))
  }

  func testHTTPRequestHeadRejectsMalformedAndUnsupportedRequests() {
    for raw in [
      "PUT / HTTP/1.1\r\nHost: x",
      "GET / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked",
      "GET / HTTP/1.1\r\nBadHeaderWithoutColon",
      "GET / HTTP/1.1\r\nHost: a\r\nHost: b",
      "POST /api/save HTTP/1.1\r\nHost: x",
      "GET / HTTP/1.1\r\nHost: x\r\nContent-Length: 4",
      "POST /api/image HTTP/1.1\r\nHost: x\r\nContent-Length: 20000000",
      "POST /api/library/source-check HTTP/1.1\r\nHost: x\r\nContent-Length: 20000000",
      "BAD_REQUEST_LINE",
    ] {
      XCTAssertThrowsError(try BrowserWorkbenchRequestHead(Data(raw.utf8)))
    }
    let sourceCheckUpload = try? BrowserWorkbenchRequestHead(
      Data("POST /api/library/source-check HTTP/1.1\r\nHost: x\r\nContent-Length: 8388608".utf8))
    XCTAssertEqual(sourceCheckUpload?.bodySize, 8_388_608)
    let failureResponse = BrowserWorkbenchHTTPResponse.failure(
      BrowserWorkbenchFailure(status: 418, message: "teapot"))
    XCTAssertEqual(failureResponse.status, 418)
    XCTAssertTrue(
      String(decoding: failureResponse.bytes, as: UTF8.self).contains("HTTP/1.1 418 Response"))

    let genericFailure = BrowserWorkbenchHTTPResponse.failure(
      NSError(domain: "test", code: 1))
    XCTAssertEqual(genericFailure.status, 500)
  }

  func testSharedSVGExamples() throws {
    struct Example: Decodable {
      let valid: Bool
      let svg: String
    }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Fixtures/browser-static-svg.json")
    for item in try JSONDecoder().decode([Example].self, from: Data(contentsOf: url)) {
      XCTAssertEqual(BrowserWorkbenchSVGValidator.isSafeStaticSVG(Data(item.svg.utf8)), item.valid)
    }
  }

  func testSVGValidatorRejectsCSSBackslashAndCommentObfuscation() {
    let escapedURL = Data(
      #"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" fill="u\72 l(https://evil.example/a.svg#p)"/></svg>"#
        .utf8
    )
    let commentedURL = Data(
      #"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" fill="u/**/rl(https://evil.example/a.svg#p)"/></svg>"#
        .utf8
    )
    XCTAssertFalse(BrowserWorkbenchSVGValidator.isSafeStaticSVG(escapedURL))
    XCTAssertFalse(BrowserWorkbenchSVGValidator.isSafeStaticSVG(commentedURL))
  }

  func testSVGAllowlistRejectsUnlistedAttributesAndAllowsSafeAriaAttributes() {
    let safeAria = Data(
      ##"<svg xmlns="http://www.w3.org/2000/svg" role="img" aria-label="Chart" viewBox="0 0 10 10"><rect width="10" height="10" fill="#123456"/></svg>"##
        .utf8
    )
    XCTAssertTrue(BrowserWorkbenchSVGValidator.isSafeStaticSVG(safeAria))

    for disallowed in [
      ##"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" style="fill:red"/></svg>"##,
      ##"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" begin="0s"/></svg>"##,
      ##"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"><use xlink:href="#a" xlink:show="new"/></svg>"##,
      ##"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" custom-attr="1"/></svg>"##,
    ] {
      XCTAssertFalse(BrowserWorkbenchSVGValidator.isSafeStaticSVG(Data(disallowed.utf8)))
    }
  }

  func testPairingRateLimitBlocksAfterTwentyFailuresAndRecoversAfterWindow() throws {
    var clock = ContinuousClock.now
    var access = try BrowserWorkbenchAccess(
      port: 18461,
      remoteOrigin: nil,
      now: { clock }
    )
    let origin = access.localOrigin
    let validURL = try access.pairingURL(remote: false)
    let validCode = String(try XCTUnwrap(validURL.fragment?.dropFirst("code=".count)))

    for _ in 0..<20 {
      XCTAssertThrowsError(try access.pair(code: "bad-code", origin: origin)) {
        XCTAssertEqual(($0 as? BrowserWorkbenchFailure)?.status, 401)
      }
    }

    // 21st attempt within 60s must be rate-limited (429) even with a valid code.
    XCTAssertThrowsError(try access.pair(code: validCode, origin: origin)) {
      XCTAssertEqual(($0 as? BrowserWorkbenchFailure)?.status, 429)
    }

    let otherURL = try access.pairingURL(remote: false)
    let otherCode = String(try XCTUnwrap(otherURL.fragment?.dropFirst("code=".count)))
    XCTAssertNoThrow(try access.pair(code: otherCode, origin: origin, peer: "other"))

    // After the 60s window expires, valid pairing succeeds again.
    clock = clock.advanced(by: .seconds(61))
    let token = try access.pair(code: validCode, origin: origin)
    XCTAssertTrue(access.isAuthorized(authorization: "Bearer \(token)", origin: origin))
  }

  private func make1x1ImageData(type: UTType) throws -> Data {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    var pixel: [UInt8] = [255, 0, 0, 255]
    guard
      let context = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = context.makeImage()
    else { throw BrowserWorkbenchFailure(status: 500, message: "failed to create test image") }
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
    else { throw BrowserWorkbenchFailure(status: 500, message: "failed to create destination") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw BrowserWorkbenchFailure(status: 500, message: "failed to encode image")
    }
    return data as Data
  }
}
