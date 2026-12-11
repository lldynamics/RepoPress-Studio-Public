import Foundation
import PublishingDomainContracts
import PublishingPreviewCore
import XCTest

private actor ProbeCallRecorder {
  private var count = 0

  func record() {
    count += 1
  }

  func currentCount() -> Int {
    count
  }
}

final class PublishingPreviewCoreModuleTests: XCTestCase {
  func testDiagnosticsInfersReadinessBlockingMessagesAndStatusTitle() {
    let clean = LocalSitePreviewDiagnostics(
      siteKind: .astro,
      rootPath: "/tmp/astro-site",
      dependencies: [
        LocalSitePreviewDependencyDiagnostic(
          id: "node",
          name: "Node.js",
          requirement: ">= 20",
          status: .available,
          resolvedPath: "/usr/local/bin/node",
          detail: "Node.js 22.4.0"
        )
      ]
    )
    XCTAssertTrue(clean.isReadyToStart)
    XCTAssertTrue(clean.blockingMessages.isEmpty)
    XCTAssertEqual(clean.statusTitle(locale: Locale(identifier: "zh-Hans")), "依赖检查通过")
    XCTAssertEqual(clean.statusTitle(locale: Locale(identifier: "en")), "Dependency checks passed")
    XCTAssertFalse(clean.statusTitle.isEmpty)

    let withWarning = LocalSitePreviewDiagnostics(
      siteKind: .hugo,
      rootPath: "/tmp/hugo-site",
      issues: [
        LocalSitePreviewIssue(
          id: "port-hint",
          title: "动态端口",
          message: "将使用空闲本地端口",
          severity: .warning
        )
      ]
    )
    XCTAssertTrue(withWarning.isReadyToStart)
    XCTAssertTrue(withWarning.blockingMessages.isEmpty)
    XCTAssertEqual(withWarning.statusTitle(locale: Locale(identifier: "zh-Hans")), "可以启动（有提示）")
    XCTAssertEqual(withWarning.statusTitle(locale: Locale(identifier: "en")), "Ready with warnings")
    XCTAssertFalse(withWarning.statusTitle.isEmpty)

    let blocked = LocalSitePreviewDiagnostics(
      siteKind: .jekyll,
      rootPath: "/tmp/jekyll-site",
      dependencies: [
        LocalSitePreviewDependencyDiagnostic(
          id: "bundle",
          name: "Bundler",
          requirement: ">= 2.4",
          status: .missing,
          detail: "未找到 bundle 可执行文件"
        )
      ],
      issues: [
        LocalSitePreviewIssue(
          id: "config",
          title: "缺少配置",
          message: "未找到 _config.yml",
          severity: .error
        )
      ]
    )
    XCTAssertFalse(blocked.isReadyToStart)
    XCTAssertEqual(blocked.blockingMessages, ["未找到 bundle 可执行文件", "未找到 _config.yml"])
    XCTAssertEqual(blocked.statusTitle(locale: Locale(identifier: "zh-Hans")), "需要处理启动问题")
    XCTAssertEqual(
      blocked.statusTitle(locale: Locale(identifier: "en")),
      "Startup issues require attention"
    )
    XCTAssertFalse(blocked.statusTitle.isEmpty)
  }

  func testPreviewPlanCodableRoundTripAndLegacyDefaults() throws {
    let previewURL = try XCTUnwrap(URL(string: "http://127.0.0.1:4321/posts/hello"))
    let plan = LocalSitePreviewPlan(
      siteKind: .astro,
      rootPath: "/tmp/site",
      executablePath: "/usr/local/bin/npm",
      arguments: ["run", "dev", "--", "--port", "4321"],
      command: "npm run dev -- --port 4321",
      previewURL: previewURL,
      notes: ["本地回环预览"],
      usesDynamicPort: true
    )
    XCTAssertEqual(plan.port, 4321)

    let encoded = try JSONEncoder().encode(plan)
    let decoded = try JSONDecoder().decode(LocalSitePreviewPlan.self, from: encoded)
    XCTAssertEqual(decoded, plan)

    let legacyJSON = """
      {
        "siteKind": "hugo",
        "rootPath": "/tmp/hugo",
        "executablePath": "/opt/homebrew/bin/hugo",
        "arguments": ["server"],
        "command": "hugo server",
        "previewURL": "http://127.0.0.1:1313",
        "notes": []
      }
      """
    let legacyPlan = try JSONDecoder().decode(
      LocalSitePreviewPlan.self,
      from: Data(legacyJSON.utf8)
    )
    XCTAssertFalse(legacyPlan.usesDynamicPort)
    XCTAssertTrue(legacyPlan.diagnostics.isReadyToStart)
    XCTAssertEqual(legacyPlan.port, 1313)
  }

  func testExecutionFingerprintTracksManifestChangesAndArguments() throws {
    let rootURL = try makeTemporaryDirectory(prefix: "preview-fingerprint")
    defer { removeTemporaryDirectory(rootURL) }

    XCTAssertEqual(
      LocalSitePreviewExecutionFingerprint.manifestRelativePaths(for: .astro),
      ["package.json"]
    )
    XCTAssertEqual(
      LocalSitePreviewExecutionFingerprint.manifestRelativePaths(for: .jekyll),
      ["Gemfile", "Gemfile.lock"]
    )
    XCTAssertTrue(LocalSitePreviewExecutionFingerprint.manifestRelativePaths(for: .zola).isEmpty)

    let packageURL = rootURL.appendingPathComponent("package.json")
    try Data("{\"scripts\":{\"dev\":\"astro dev\"}}\n".utf8).write(to: packageURL, options: .atomic)

    let profileID = UUID()
    let initialIdentity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .astro,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "dev"],
      command: "npm run dev"
    )
    let changedArgsIdentity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .astro,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "preview"],
      command: "npm run preview"
    )
    XCTAssertNotEqual(initialIdentity.fingerprint, changedArgsIdentity.fingerprint)

    try Data("{\"scripts\":{\"dev\":\"astro dev --host 127.0.0.1\"}}\n".utf8)
      .write(to: packageURL, options: .atomic)
    let updatedManifestIdentity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .astro,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "dev"],
      command: "npm run dev"
    )
    XCTAssertNotEqual(initialIdentity.manifestDigest, updatedManifestIdentity.manifestDigest)
    XCTAssertNotEqual(initialIdentity.fingerprint, updatedManifestIdentity.fingerprint)
  }

  func testTrustStoreOneTimeAuthorizationConsumptionAndInvalidation() throws {
    let rootURL = try makeTemporaryDirectory(prefix: "preview-trust")
    defer { removeTemporaryDirectory(rootURL) }

    let store = LocalSitePreviewTrustStore(
      fileURL: rootURL.appendingPathComponent("trust/local-site-preview-trust.json"),
      maximumRecordCount: 4
    )
    let identity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: UUID(),
      rootPath: rootURL.path,
      siteKind: .hugo,
      executablePath: "/usr/bin/true",
      arguments: ["server"],
      command: "hugo server"
    )

    XCTAssertFalse(store.isAuthorized(identity))
    XCTAssertThrowsError(try store.consume(identity))

    try store.authorize(identity)
    XCTAssertTrue(store.isAuthorized(identity))

    try store.consume(identity)
    XCTAssertFalse(store.isAuthorized(identity))
    XCTAssertThrowsError(try store.consume(identity))

    try store.authorize(identity)
    XCTAssertTrue(store.isAuthorized(identity))
    store.invalidate(identity)
    XCTAssertFalse(store.isAuthorized(identity))
  }

  func testVitePressTrustFingerprintRejectsARegularFileInPlaceOfItsConfigDirectory() throws {
    let root = try makeTemporaryDirectory(prefix: "preview-fingerprint-directory")
    defer { removeTemporaryDirectory(root) }
    let invalidConfig = root.appendingPathComponent(".vitepress")
    let contents = Data("A regular file, not a configuration directory".utf8)
    try contents.write(to: invalidConfig)

    XCTAssertThrowsError(
      try LocalSitePreviewExecutionFingerprint.makeIdentity(
        profileID: UUID(), rootPath: root.path, siteKind: .vitePress,
        executablePath: "/usr/bin/env", arguments: ["npm", "run", "docs:dev"],
        command: "npm run docs:dev")
    ) {
      XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoPermission)
    }
    XCTAssertEqual(try Data(contentsOf: invalidConfig), contents)
  }

  func testPageReadinessRejectsNonNumericLoopbackWithoutProbing() async throws {
    let recorder = ProbeCallRecorder()
    let service = LocalSitePreviewPageReadinessService { request in
      await recorder.record()
      return LocalSitePreviewPageProbeResult(statusCode: 200, responseURL: request.url)
    }

    let hostnameLoopback = try XCTUnwrap(URL(string: "http://localhost:4321/"))
    let remoteHTTPS = try XCTUnwrap(URL(string: "https://example.com/"))

    let localhostReady = await service.waitUntilReady(hostnameLoopback, maxAttempts: 2)
    let remoteReady = await service.waitUntilReady(remoteHTTPS, maxAttempts: 2)
    let probeCount = await recorder.currentCount()

    XCTAssertFalse(localhostReady)
    XCTAssertFalse(remoteReady)
    XCTAssertEqual(probeCount, 0)
  }

  func testExecutionFingerprintCoversConfigExtensionsAndOptionalJinfangScripts() throws {
    let rootURL = try makeTemporaryDirectory(prefix: "preview-framework-configs")
    defer { removeTemporaryDirectory(rootURL) }
    try FileManager.default.createDirectory(
      at: rootURL.appendingPathComponent("engine", isDirectory: true),
      withIntermediateDirectories: true
    )
    try Data("{\"name\":\"site\"}\n".utf8).write(to: rootURL.appendingPathComponent("package.json"))
    try Data("export default {}\n".utf8).write(
      to: rootURL.appendingPathComponent("astro.config.mjs"))
    try Data("console.log('dev')\n".utf8).write(
      to: rootURL.appendingPathComponent("engine/dev.mjs"))

    let astroID = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: UUID(),
      rootPath: rootURL.path,
      siteKind: .astro,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "dev"],
      command: "npm run dev"
    )
    XCTAssertTrue(astroID.manifestRelativePaths.contains("astro.config.mjs"))
    XCTAssertTrue(astroID.manifestRelativePaths.contains(".npmrc"))

    let jinfangID = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: UUID(),
      rootPath: rootURL.path,
      siteKind: .jinfang,
      executablePath: "/usr/bin/env",
      arguments: ["node", "engine/dev.mjs"],
      command: "node engine/dev.mjs"
    )
    XCTAssertTrue(jinfangID.manifestRelativePaths.contains("engine/dev.mjs"))
  }

  func testTrustStoreAndFingerprintCoverConfigExtensionsTsconfigAndVitePress() throws {
    let rootURL = try makeTemporaryDirectory(prefix: "preview-vitepress-configs")
    defer { removeTemporaryDirectory(rootURL) }
    let vitePressDir = rootURL.appendingPathComponent(".vitepress", isDirectory: true)
    try FileManager.default.createDirectory(at: vitePressDir, withIntermediateDirectories: true)

    try Data("{\"name\":\"site\"}\n".utf8).write(to: rootURL.appendingPathComponent("package.json"))
    let tsconfigURL = rootURL.appendingPathComponent("tsconfig.json")
    try Data("{\"compilerOptions\":{}}\n".utf8).write(to: tsconfigURL)
    let vitePressConfigURL = vitePressDir.appendingPathComponent("config.mts")
    try Data("export default { title: 'Initial' }\n".utf8).write(to: vitePressConfigURL)
    try Data("module.exports = {}\n".utf8).write(
      to: rootURL.appendingPathComponent("astro.config.cjs"))
    try Data("export default {}\n".utf8).write(
      to: rootURL.appendingPathComponent("astro.config.mts"))
    try Data("export default {}\n".utf8).write(
      to: rootURL.appendingPathComponent("astro.config.cts"))

    let profileID = UUID()
    let astroID = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .astro,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "dev"],
      command: "npm run dev"
    )
    for expected in [
      "tsconfig.json", "astro.config.cjs", "astro.config.mts", "astro.config.cts",
    ] {
      XCTAssertTrue(astroID.manifestRelativePaths.contains(expected), expected)
    }

    let vitePressID = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .vitePress,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "docs:dev"],
      command: "npm run docs:dev"
    )
    XCTAssertTrue(vitePressID.manifestRelativePaths.contains("tsconfig.json"))
    XCTAssertTrue(vitePressID.manifestRelativePaths.contains(".vitepress/config.mts"))

    let store = LocalSitePreviewTrustStore(
      fileURL: rootURL.appendingPathComponent("trust/local-site-preview-trust.json"),
      maximumRecordCount: 4
    )
    try store.authorize(vitePressID)
    XCTAssertTrue(store.isAuthorized(vitePressID))

    try Data("export default { title: 'Changed' }\n".utf8).write(
      to: vitePressConfigURL, options: .atomic)
    let updatedVitePressID = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .vitePress,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "docs:dev"],
      command: "npm run docs:dev"
    )
    XCTAssertNotEqual(vitePressID.manifestDigest, updatedVitePressID.manifestDigest)
    XCTAssertFalse(store.isAuthorized(updatedVitePressID))

    try store.authorize(astroID)
    XCTAssertTrue(store.isAuthorized(astroID))
    try Data("{\"compilerOptions\":{\"strict\":true}}\n".utf8).write(
      to: tsconfigURL, options: .atomic)
    let updatedAstroID = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .astro,
      executablePath: "/usr/bin/env",
      arguments: ["npm", "run", "dev"],
      command: "npm run dev"
    )
    XCTAssertNotEqual(astroID.manifestDigest, updatedAstroID.manifestDigest)
    XCTAssertFalse(store.isAuthorized(updatedAstroID))
  }

  func testMkDocsSingleLaunchAuthorizationAndHugoConfigFingerprinting() throws {
    XCTAssertTrue(
      LocalSitePreviewExecutionFingerprint.requiresSingleLaunchAuthorization(for: .mkDocs))
    XCTAssertEqual(
      LocalSitePreviewExecutionFingerprint.manifestRelativePaths(for: .mkDocs),
      ["mkdocs.yml", "mkdocs.yaml"]
    )

    let rootURL = try makeTemporaryDirectory(prefix: "preview-mkdocs-hugo")
    defer { removeTemporaryDirectory(rootURL) }

    let mkdocsURL = rootURL.appendingPathComponent("mkdocs.yml")
    try Data("site_name: Demo\n".utf8).write(to: mkdocsURL)
    let profileID = UUID()
    let mkInitial = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .mkDocs,
      executablePath: "/usr/bin/env",
      arguments: ["mkdocs", "serve"],
      command: "mkdocs serve"
    )
    try Data("site_name: Demo\nhooks: [hooks/run.py]\n".utf8).write(to: mkdocsURL)
    let mkUpdated = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .mkDocs,
      executablePath: "/usr/bin/env",
      arguments: ["mkdocs", "serve"],
      command: "mkdocs serve"
    )
    XCTAssertNotEqual(mkInitial.manifestDigest, mkUpdated.manifestDigest)
    XCTAssertNotEqual(mkInitial.fingerprint, mkUpdated.fingerprint)

    let hugoConfigDir = rootURL.appendingPathComponent("config/_default", isDirectory: true)
    try FileManager.default.createDirectory(at: hugoConfigDir, withIntermediateDirectories: true)
    let hugoToml = rootURL.appendingPathComponent("hugo.toml")
    let hugoDefaultToml = hugoConfigDir.appendingPathComponent("hugo.toml")
    try Data("title = 'A'\n".utf8).write(to: hugoToml)
    try Data("baseURL = 'https://example.com/'\n".utf8).write(to: hugoDefaultToml)
    let hugoInitial = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .hugo,
      executablePath: "/usr/bin/env",
      arguments: ["hugo", "server"],
      command: "hugo server"
    )
    XCTAssertTrue(hugoInitial.manifestRelativePaths.contains("hugo.toml"))
    XCTAssertTrue(hugoInitial.manifestRelativePaths.contains("config/_default/hugo.toml"))
    try Data("baseURL = 'https://changed.example/'\n".utf8).write(to: hugoDefaultToml)
    let hugoUpdated = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootURL.path,
      siteKind: .hugo,
      executablePath: "/usr/bin/env",
      arguments: ["hugo", "server"],
      command: "hugo server"
    )
    XCTAssertNotEqual(hugoInitial.manifestDigest, hugoUpdated.manifestDigest)
  }

  private func makeTemporaryDirectory(prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func removeTemporaryDirectory(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      return
    }
  }
}
