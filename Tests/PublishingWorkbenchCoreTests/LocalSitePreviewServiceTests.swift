import CoreServices
import XCTest
import os

@testable import PublishingPreviewCore
@testable import PublishingWorkbenchCore

#if canImport(Darwin)
  import Darwin
#endif

final class LocalSitePreviewServiceTests: XCTestCase {
  private var serviceWithAvailableDefaultPorts: LocalSitePreviewService {
    LocalSitePreviewService(
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true },
        dynamicPort: { nil }
      )
    )
  }

  func testZolaPreviewPlanUsesDraftServeCommand() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = "/tmp/site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/site' && 'zola' 'serve' '--drafts' '--interface' '127.0.0.1'"
    )
    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "zola")
    XCTAssertEqual(plan.arguments, ["serve", "--drafts", "--interface", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:1111")
  }

  func testAstroPreviewPlanUsesNpmDev() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .astro
    profile.localRepositoryRootPath = "/tmp/astro-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/astro-site' && 'npm' 'run' 'dev' '--' '--host' '127.0.0.1'"
    )
    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "npm")
    XCTAssertEqual(plan.arguments, ["run", "dev", "--", "--host", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:4321")
  }

  func testVitePressPreviewPlanUsesNpmDev() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .vitePress
    profile.localRepositoryRootPath = "/tmp/vitepress-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/vitepress-site' && 'npm' 'run' 'dev' '--' '--host' '127.0.0.1'"
    )
    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "npm")
    XCTAssertEqual(plan.arguments, ["run", "dev", "--", "--host", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:5173")
  }

  func testNextJSPreviewPlanUsesNpmDev() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .nextJS
    profile.localRepositoryRootPath = "/tmp/next-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/next-site' && 'npm' 'run' 'dev' '--' '--hostname' '127.0.0.1'"
    )
    XCTAssertEqual(plan.arguments, ["run", "dev", "--", "--hostname", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:3000")
  }

  func testQuartzPreviewPlanUsesIsolatedStaticSnapshotInsteadOfQuartzServe() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .quartz
    profile.localRepositoryRootPath = "/tmp/quartz-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "node")
    XCTAssertEqual(plan.arguments, QuartzStaticPreviewRunner.buildArguments)
    XCTAssertFalse(plan.arguments.contains("--serve"))
    XCTAssertTrue(plan.command.contains("quartz/bootstrap-cli.mjs build"))
    XCTAssertTrue(plan.command.contains("<native-loopback-static-preview> 8080"))
    XCTAssertFalse(plan.command.contains("python3"))
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:8080")
    XCTAssertFalse(plan.diagnostics.isReadyToStart)
  }

  func testQuartzPreviewPlanDoesNotRequirePythonInterpreter() throws {
    let root = try temporaryDirectory(named: "quartz-no-python-plan")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("quartz", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("node_modules", isDirectory: true),
      withIntermediateDirectories: true
    )
    try Data("{}".utf8).write(to: root.appendingPathComponent("package.json"))
    try Data("export default {}".utf8).write(to: root.appendingPathComponent("quartz.config.ts"))
    try Data("exit 0\n".utf8).write(to: root.appendingPathComponent("quartz/bootstrap-cli.mjs"))
    var profile = SiteProfile(name: "Quartz fixture", siteKind: .quartz)
    profile.localRepositoryRootPath = root.path
    let planner = LocalSitePreviewService(
      executableResolver: { name in
        XCTAssertNotEqual(name, "python3")
        return name == "node" ? "/bin/sh" : nil
      },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true }, dynamicPort: { nil }
      )
    )

    let plan = try XCTUnwrap(planner.plan(profile: profile))
    XCTAssertTrue(plan.diagnostics.isReadyToStart)
    XCTAssertTrue(QuartzStaticPreviewRunner.isValid(plan: plan))
    XCTAssertEqual(plan.executablePath, "/bin/sh")
    XCTAssertFalse(plan.diagnostics.dependencies.contains { $0.name == "python3" })
  }

  func testQuartzRunnerValidationRejectsServeFlagAndTamperedArguments() throws {
    let root = try temporaryDirectory(named: "quartz-validation")
    defer { try? FileManager.default.removeItem(at: root) }
    let validURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8080"))
    let basePlan = LocalSitePreviewPlan(
      siteKind: .quartz,
      rootPath: root.path,
      executablePath: "/bin/sh",
      arguments: QuartzStaticPreviewRunner.buildArguments,
      command: "quartz build",
      previewURL: validURL,
      notes: []
    )
    XCTAssertTrue(QuartzStaticPreviewRunner.isValid(plan: basePlan))

    let servePlan = LocalSitePreviewPlan(
      siteKind: .quartz,
      rootPath: root.path,
      executablePath: "/bin/sh",
      arguments: QuartzStaticPreviewRunner.buildArguments + ["--serve"],
      command: "quartz build",
      previewURL: validURL,
      notes: []
    )
    XCTAssertFalse(QuartzStaticPreviewRunner.isValid(plan: servePlan))

    let missingPortPlan = LocalSitePreviewPlan(
      siteKind: .quartz,
      rootPath: root.path,
      executablePath: "/bin/sh",
      arguments: QuartzStaticPreviewRunner.buildArguments,
      command: "quartz build",
      previewURL: try XCTUnwrap(URL(string: "http://127.0.0.1")),
      notes: []
    )
    XCTAssertFalse(QuartzStaticPreviewRunner.isValid(plan: missingPortPlan))

    let wrongKindPlan = LocalSitePreviewPlan(
      siteKind: .hugo,
      rootPath: root.path,
      executablePath: "/bin/sh",
      arguments: QuartzStaticPreviewRunner.buildArguments,
      command: "quartz build",
      previewURL: validURL,
      notes: []
    )
    XCTAssertFalse(QuartzStaticPreviewRunner.isValid(plan: wrongKindPlan))
  }

  func testQuartzUntrustedNodeCandidateIsNotReportedAvailable() throws {
    var profile = SiteProfile(name: "Quartz fixture", siteKind: .quartz)
    profile.localRepositoryRootPath = "/nonexistent-quartz-fixture"
    let planner = LocalSitePreviewService(
      executableResolver: { _ in "/nonexistent-quartz-fixture/node" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true }, dynamicPort: { nil }
      )
    )
    let plan = try XCTUnwrap(planner.plan(profile: profile))
    let node = try XCTUnwrap(plan.diagnostics.dependencies.first { $0.id == "executable" })
    XCTAssertEqual(node.name, "node")
    XCTAssertEqual(node.status, .missing)
    XCTAssertNil(node.resolvedPath)
    XCTAssertFalse(plan.diagnostics.isReadyToStart)
    XCTAssertFalse(QuartzStaticPreviewRunner.isValid(plan: plan))
  }

  func testQuartzLoopbackHTTPServerRejectsUnsupportedMethodsAndMalformedRequests() throws {
    let root = try temporaryDirectory(named: "quartz-http-unit")
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("<h1>Home</h1>".utf8).write(to: root.appendingPathComponent("index.html"))

    let postResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("POST / HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: root,
        probeToken: "tok-123"
      ),
      as: UTF8.self
    )
    XCTAssertTrue(postResponse.hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"))
    XCTAssertTrue(postResponse.contains("Allow: GET, HEAD\r\n"))

    let malformedResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("BROKEN\r\nHost: 127.0.0.1".utf8),
        publicRoot: root,
        probeToken: "tok-123"
      ),
      as: UTF8.self
    )
    XCTAssertTrue(malformedResponse.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))

    let traversalResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /../secret HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: root,
        probeToken: "tok-123"
      ),
      as: UTF8.self
    )
    XCTAssertTrue(traversalResponse.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))

    let probeResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /.__repopress_quartz_probe HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: root,
        probeToken: "tok-123"
      ),
      as: UTF8.self
    )
    XCTAssertTrue(probeResponse.hasPrefix("HTTP/1.1 200 OK\r\n"))
    XCTAssertTrue(probeResponse.contains("X-RepoPress-Quartz-Preview: tok-123\r\n"))
  }

  func testQuartzPreviewPlanUsesNativeLoopbackCommandWithDynamicPort() throws {
    let root = try temporaryDirectory(named: "quartz-dynamic-port")
    defer { try? FileManager.default.removeItem(at: root) }
    var profile = SiteProfile(name: "Quartz", siteKind: .quartz)
    profile.localRepositoryRootPath = root.path
    let firstService = LocalSitePreviewService(
      executableResolver: { name in name == "node" ? "/bin/sh" : nil },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 24_680 }, dynamicPort: { 24_680 }
      )
    )
    let secondService = LocalSitePreviewService(
      executableResolver: { name in name == "node" ? "/bin/sh" : nil },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 24_681 }, dynamicPort: { 24_681 }
      )
    )

    let firstPlan = try XCTUnwrap(firstService.plan(profile: profile))
    let secondPlan = try XCTUnwrap(secondService.plan(profile: profile))

    XCTAssertTrue(firstPlan.usesDynamicPort)
    XCTAssertEqual(firstPlan.port, 24_680)
    XCTAssertEqual(firstPlan.arguments, QuartzStaticPreviewRunner.buildArguments)
    XCTAssertTrue(firstPlan.command.contains("<native-loopback-static-preview> 24680"))
    XCTAssertNotEqual(
      firstPlan.executionIdentity?.fingerprint,
      secondPlan.executionIdentity?.fingerprint
    )
  }

  func testQuartzExecutionFingerprintChangesWithConfigAndBootstrap() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-manifest-\(UUID().uuidString)", isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("quartz", isDirectory: true),
      withIntermediateDirectories: true
    )
    let config = root.appendingPathComponent("quartz.config.ts")
    let bootstrap = root.appendingPathComponent("quartz/bootstrap-cli.mjs")
    try Data("config 1".utf8).write(to: config)
    try Data("bootstrap 1".utf8).write(to: bootstrap)

    let original = try LocalSitePreviewExecutionFingerprint.manifestDigest(
      rootPath: root.path, siteKind: .quartz
    )
    try Data("config 2".utf8).write(to: config)
    let afterConfigChange = try LocalSitePreviewExecutionFingerprint.manifestDigest(
      rootPath: root.path, siteKind: .quartz
    )
    try Data("bootstrap 2".utf8).write(to: bootstrap)
    let afterBootstrapChange = try LocalSitePreviewExecutionFingerprint.manifestDigest(
      rootPath: root.path, siteKind: .quartz
    )

    XCTAssertNotEqual(original, afterConfigChange)
    XCTAssertNotEqual(afterConfigChange, afterBootstrapChange)
  }

  func testQuartzPreviewPlanIsReadyForInstalledProjectWithTrustedTools() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-ready-preview-\(UUID().uuidString)", isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("quartz", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("node_modules", isDirectory: true),
      withIntermediateDirectories: true
    )
    try Data("{}".utf8).write(to: root.appendingPathComponent("package.json"))
    try Data("config".utf8).write(to: root.appendingPathComponent("quartz.config.ts"))
    try Data("cli".utf8).write(to: root.appendingPathComponent("quartz/bootstrap-cli.mjs"))
    var profile = SiteProfile(name: "Quartz", siteKind: .quartz)
    profile.localRepositoryRootPath = root.path
    let service = LocalSitePreviewService(
      executableResolver: { name in
        name == "node" ? "/bin/sh" : nil
      },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true }, dynamicPort: { nil }
      )
    )

    let plan = try XCTUnwrap(service.plan(profile: profile))

    XCTAssertTrue(plan.diagnostics.isReadyToStart)
    XCTAssertTrue(QuartzStaticPreviewRunner.isValid(plan: plan))
    XCTAssertNotNil(plan.executionIdentity)

    let trustStore = LocalSitePreviewTrustStore(
      fileURL: root.appendingPathComponent("preview-trust.json")
    )
    let processService = LocalSitePreviewProcessService(
      trustStore: trustStore,
      isPortAvailable: { _ in false }
    )
    try processService.authorize(
      plan: plan,
      matching: XCTUnwrap(processService.authorizationRequest(for: plan))
    )
    XCTAssertThrowsError(try processService.start(plan: plan)) { error in
      guard case LocalSitePreviewError.portUnavailable = error else {
        return XCTFail("Expected portUnavailable, got \(error)")
      }
    }
    XCTAssertFalse(trustStore.isAuthorized(try XCTUnwrap(plan.executionIdentity)))
    XCTAssertNotNil(try processService.authorizationRequest(for: plan))
  }

  func testQuartzProcessUsesOneTimeTrustAndItsOwnLoopbackProbe() async throws {
    let base = try temporaryDirectory(named: "quartz-process-probe")
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("quartz", isDirectory: true),
      withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("node_modules", isDirectory: true),
      withIntermediateDirectories: true
    )
    try Data("{}".utf8).write(to: root.appendingPathComponent("package.json"))
    try Data("export default {}".utf8).write(to: root.appendingPathComponent("quartz.config.ts"))
    try Data(
      """
      set -eu
      out="$3"
      mkdir -p "$out/nested"
      printf '%s' '<h1>Quartz fixture</h1>' > "$out/index.html"
      printf '%s' '<h1>Quartz note</h1><link href="./site.css">' > "$out/note.html"
      printf '%s' 'body { color: green; }' > "$out/site.css"
      printf '%s' '<h1>Nested note</h1><link href="../site.css">' > "$out/nested/article.html"
      """.utf8
    ).write(to: root.appendingPathComponent("quartz/bootstrap-cli.mjs"))
    var profile = SiteProfile(name: "Quartz", siteKind: .quartz)
    profile.localRepositoryRootPath = root.path
    let port = try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())
    let planner = LocalSitePreviewService(
      executableResolver: { name in
        name == "node" ? "/bin/sh" : nil
      },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true }, dynamicPort: { nil }
      )
    )
    let plan = try XCTUnwrap(
      planner.plan(profile: profile, repositoryReport: nil, preferredPort: port)
    )
    XCTAssertTrue(plan.diagnostics.isReadyToStart)
    let trustStore = LocalSitePreviewTrustStore(
      fileURL: base.appendingPathComponent("trust.json")
    )
    let processService = LocalSitePreviewProcessService(
      trustStore: trustStore,
      isPortAvailable: { _ in true }
    )
    try processService.authorize(
      plan: plan,
      matching: XCTUnwrap(processService.authorizationRequest(for: plan))
    )
    let started = try processService.start(plan: plan)
    defer { processService.stop() }
    XCTAssertTrue(started.isRunning)
    XCTAssertFalse(trustStore.isAuthorized(try XCTUnwrap(plan.executionIdentity)))

    var acceptedOwnProbe = false
    for _ in 0..<100 {
      guard processService.status.isRunning else { break }
      if let probe = processService.quartzReadinessProbe(for: plan) {
        var request = URLRequest(url: probe.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 0.2
        if let response = try? await LocalSitePreviewHTTPMetadataProbe.perform(request),
          response.statusCode == 200,
          response.responseHeaders["x-repopress-quartz-preview"] == probe.token
        {
          acceptedOwnProbe = true
          break
        }
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(acceptedOwnProbe)
    let configuration = URLSessionConfiguration.ephemeral
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    for (markdownPath, expectedBody, relativeResource) in [
      ("content/note.md", "<h1>Quartz note</h1><link href=\"./site.css\">", "./site.css"),
      (
        "content/nested/article.md",
        "<h1>Nested note</h1><link href=\"../site.css\">", "../site.css"
      ),
    ] {
      let articleURL = try XCTUnwrap(
        SiteArticleURLResolver().url(
          baseURL: plan.previewURL, markdownPath: markdownPath, profile: profile)
      )
      let slashURL = try XCTUnwrap(URL(string: articleURL.absoluteString + "/"))
      for requestedURL in [articleURL, slashURL] {
        var request = URLRequest(url: requestedURL)
        request.timeoutInterval = 2
        let (body, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, markdownPath)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), expectedBody, markdownPath)
        let finalURL = try XCTUnwrap(response.url)
        XCTAssertEqual(finalURL.path, articleURL.path, markdownPath)
        XCTAssertFalse(finalURL.absoluteString.hasSuffix("/"), markdownPath)
        let resourceURL = try XCTUnwrap(URL(string: relativeResource, relativeTo: finalURL))
        var resourceRequest = URLRequest(url: resourceURL)
        resourceRequest.timeoutInterval = 2
        let (resourceBody, resourceResponse) = try await session.data(for: resourceRequest)
        XCTAssertEqual((resourceResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: resourceBody, as: UTF8.self), "body { color: green; }")
      }
    }
    let identifier = try XCTUnwrap(started.processIdentifier)
    await processService.stopAsync()
    XCTAssertFalse(processService.status.isRunning)
    let temporaryRoot = FileManager.default.temporaryDirectory
    let retained = try FileManager.default.contentsOfDirectory(atPath: temporaryRoot.path).filter {
      $0.hasPrefix("RepoPress-Quartz-Preview-\(identifier)-")
    }
    XCTAssertTrue(retained.isEmpty, "Stopped Quartz preview retained its disposable build")
    XCTAssertNotNil(try processService.authorizationRequest(for: plan))
  }

  func testFoamWorkspaceDoesNotInventAStaticSitePreviewCommand() {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .foam
    profile.localRepositoryRootPath = "/tmp/foam-workspace"

    XCTAssertNil(serviceWithAvailableDefaultPorts.plan(profile: profile))
  }

  func testHugoPreviewPlanUsesDraftServerCommand() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .hugo
    profile.localRepositoryRootPath = "/tmp/hugo-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/hugo-site' && 'hugo' 'server' '-D' '--bind' '127.0.0.1'"
    )
    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "hugo")
    XCTAssertEqual(plan.arguments, ["server", "-D", "--bind", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:1313")
    XCTAssertTrue(plan.notes.contains("包含草稿预览参数 -D。"))
  }

  func testHexoPreviewPlanUsesServerScript() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .hexo
    profile.localRepositoryRootPath = "/tmp/hexo-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/hexo-site' && 'npm' 'run' 'server' '--' '--ip' '127.0.0.1'"
    )
    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "npm")
    XCTAssertEqual(plan.arguments, ["run", "server", "--", "--ip", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:4000")
    XCTAssertTrue(plan.notes.contains("如果没有 server script，可改用 hexo server。"))
  }

  func testJekyllPreviewPlanUsesBundleExecServeWithDrafts() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .jekyll
    profile.localRepositoryRootPath = "/tmp/jekyll-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/jekyll-site' && 'bundle' 'exec' 'jekyll' 'serve' '--drafts' '--host' '127.0.0.1'"
    )
    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "bundle")
    XCTAssertEqual(
      plan.arguments,
      ["exec", "jekyll", "serve", "--drafts", "--host", "127.0.0.1"]
    )
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:4000")
    XCTAssertTrue(plan.notes.contains("需要 Ruby bundle 环境可用。"))
  }

  func testDocusaurusPreviewPlanUsesStartScriptBoundToLoopback() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .docusaurus
    profile.localRepositoryRootPath = "/tmp/docusaurus-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(plan.arguments, ["run", "start", "--", "--host", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:3000")
  }

  func testMkDocsPreviewPlanUsesLoopbackDevAddress() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .mkDocs
    profile.localRepositoryRootPath = "/tmp/mkdocs-site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(URL(fileURLWithPath: plan.executablePath).lastPathComponent, "mkdocs")
    XCTAssertEqual(plan.arguments, ["serve", "--dev-addr", "127.0.0.1:8000"])
    XCTAssertEqual(plan.previewURL.absoluteString, "http://127.0.0.1:8000")
  }

  func testPreviewPlanCopiesRepositoryPathWithSpacesSafely() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = "/tmp/My Site"

    let plan = try XCTUnwrap(serviceWithAvailableDefaultPorts.plan(profile: profile))

    XCTAssertEqual(
      plan.command,
      "cd '/tmp/My Site' && 'zola' 'serve' '--drafts' '--interface' '127.0.0.1'"
    )
  }

  func testCurrentArticlePreviewUsesSharedSitePathRules() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .astro
    profile.localRepositoryRootPath = "/tmp/astro-site"
    profile.markdownPathPattern = "src/content/blog/{slug}.md"
    let draft = ArticleDraft(siteProfileID: profile.id, title: "预览文章", slug: "preview-post")

    let previewURL = try XCTUnwrap(
      serviceWithAvailableDefaultPorts.previewURL(for: draft, profile: profile))

    XCTAssertEqual(previewURL.absoluteString, "http://127.0.0.1:4321/preview-post")
  }

  func testPreviewDiagnosticParserExtractsRelativeHugoLocation() throws {
    let diagnostic = try XCTUnwrap(
      LocalSitePreviewDiagnosticParser.parse(
        line:
          #"ERROR render of \"page\" failed: \"content/posts/hello.md:12:7\": execute template"#,
        rootPath: "/tmp/preview-site"
      )
    )

    XCTAssertEqual(diagnostic.relativePath, "content/posts/hello.md")
    XCTAssertEqual(diagnostic.line, 12)
    XCTAssertEqual(diagnostic.column, 7)
    XCTAssertEqual(diagnostic.severity, .error)
  }

  func testPreviewDiagnosticResolvesRelativePathsUnderMissingDirectory() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("preview missing \(UUID().uuidString)")
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    let diagnostic = try XCTUnwrap(
      LocalSitePreviewDiagnosticParser.parse(
        line: "ERROR content/posts/hello.md:4:2 invalid", rootPath: root.path))
    XCTAssertEqual(diagnostic.relativePath, "content/posts/hello.md")
    XCTAssertNil(
      LocalSitePreviewDiagnosticParser.parse(
        line: "ERROR ../outside.md:4:2 invalid", rootPath: root.path))
  }

  func testPreviewDiagnosticParserExtractsAbsoluteAstroLocation() throws {
    let diagnostic = try XCTUnwrap(
      LocalSitePreviewDiagnosticParser.parse(
        line: "[ERROR] /tmp/preview-site/src/content/blog/hello.mdx:8:3 malformed frontmatter",
        rootPath: "/tmp/preview-site"
      )
    )

    XCTAssertEqual(diagnostic.relativePath, "src/content/blog/hello.mdx")
    XCTAssertEqual(diagnostic.line, 8)
    XCTAssertEqual(diagnostic.column, 3)
  }

  func testPreviewDiagnosticParserRejectsLocationsOutsideRepository() {
    XCTAssertNil(
      LocalSitePreviewDiagnosticParser.parse(
        line: "ERROR /tmp/another-site/secrets.md:4:2 invalid",
        rootPath: "/tmp/preview-site"
      )
    )
    XCTAssertNil(
      LocalSitePreviewDiagnosticParser.parse(
        line: "ERROR ../secrets.md:4:2 invalid",
        rootPath: "/tmp/preview-site"
      )
    )
  }

  func testPreviewDiagnosticOnlyTargetsItsMatchingArticlePath() throws {
    let diagnostic = try XCTUnwrap(
      LocalSitePreviewDiagnosticParser.parse(
        line: "ERROR content/posts/hello.md:4:2 invalid front matter",
        rootPath: "/tmp/preview-site"
      )
    )

    XCTAssertTrue(diagnostic.targets(relativeArticlePath: "content/posts/hello.md"))
    XCTAssertFalse(diagnostic.targets(relativeArticlePath: "content/posts/other.md"))
    XCTAssertFalse(diagnostic.targets(relativeArticlePath: nil))
  }

  func testPreviewLogCollectorKeepsSplitDiagnosticUntilLineIsComplete() throws {
    let collector = LocalSitePreviewLogCollector(maximumLineCount: 8)
    collector.append(Data("ERROR content/posts/hello".utf8))
    XCTAssertTrue(collector.lines().isEmpty)

    collector.append(Data(".md:12:7 invalid shortcode\n".utf8))
    let lines = collector.lines()
    XCTAssertEqual(lines, ["ERROR content/posts/hello.md:12:7 invalid shortcode"])

    let diagnostic = try XCTUnwrap(
      LocalSitePreviewDiagnosticParser.diagnostics(lines: lines, rootPath: "/tmp/preview-site")
        .first
    )
    XCTAssertEqual(diagnostic.relativePath, "content/posts/hello.md")
    XCTAssertEqual(diagnostic.line, 12)
  }

  func testPreviewLogCollectorDoesNotJoinInterleavedStreams() {
    let collector = LocalSitePreviewLogCollector(maximumLineCount: 8)
    collector.append(Data("ERROR content/post".utf8), stream: .standardError)
    collector.append(Data("ready\n".utf8), stream: .standardOutput)
    collector.append(Data(".md:4:2 invalid\n".utf8), stream: .standardError)

    XCTAssertEqual(collector.lines(), ["ready", "ERROR content/post.md:4:2 invalid"])
  }

  func testPreviewProcessServiceStartsAndStopsControlledProcess() throws {
    let trustRootURL = try temporaryDirectory(named: "local-preview-process-trust")
    defer { try? FileManager.default.removeItem(at: trustRootURL) }
    let service = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: trustRootURL.appendingPathComponent("trust.json")
      )
    )
    let plan = try makeSleepPreviewPlan()

    let request = try XCTUnwrap(service.authorizationRequest(for: plan))
    XCTAssertFalse(service.status.isRunning)
    try service.authorize(plan: plan, matching: request)

    let started = try service.start(plan: plan)
    XCTAssertTrue(started.isRunning)
    XCTAssertNotNil(started.processIdentifier)
    XCTAssertEqual(started.previewURL, plan.previewURL)

    service.stop()
    XCTAssertFalse(service.status.isRunning)
    #if canImport(Darwin)
      XCTAssertEqual(Darwin.kill(try XCTUnwrap(started.processIdentifier), 0), -1)
      XCTAssertEqual(errno, ESRCH)
    #endif
  }

  func testPreviewProcessServiceStopsAsynchronously() async throws {
    let trustRootURL = try temporaryDirectory(named: "local-preview-async-trust")
    defer { try? FileManager.default.removeItem(at: trustRootURL) }
    let service = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: trustRootURL.appendingPathComponent("trust.json")
      )
    )
    let plan = try makeSleepPreviewPlan()
    let request = try XCTUnwrap(service.authorizationRequest(for: plan))
    try service.authorize(plan: plan, matching: request)

    let started = try service.start(plan: plan)
    await service.stopAsync()

    XCTAssertFalse(service.status.isRunning)
    #if canImport(Darwin)
      XCTAssertEqual(Darwin.kill(try XCTUnwrap(started.processIdentifier), 0), -1)
      XCTAssertEqual(errno, ESRCH)
    #endif
  }

  func testPreviewProcessServiceStopsGrandchildProcessInIsolatedGroup() async throws {
    let rootURL = try temporaryDirectory(named: "local-preview-grandchild-group")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let childPIDFile = rootURL.appendingPathComponent("child.pid")
    let service = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: rootURL.appendingPathComponent("trust.json")
      )
    )
    let script = "/bin/sleep 30 & printf '%s' \"$!\" > \"\(childPIDFile.path)\"; wait"
    let plan = try makeSleepPreviewPlan(
      rootPath: rootURL.path,
      arguments: ["-c", script],
      siteKind: .zola,
      executablePath: "/bin/sh"
    )
    let request = try XCTUnwrap(service.authorizationRequest(for: plan))
    try service.authorize(plan: plan, matching: request)

    let started = try service.start(plan: plan)
    defer { service.stop() }
    XCTAssertTrue(started.isRunning)
    for _ in 0..<100 where !FileManager.default.fileExists(atPath: childPIDFile.path) {
      try await Task.sleep(for: .milliseconds(30))
    }
    let childPID = try XCTUnwrap(
      Int32(
        String(contentsOf: childPIDFile, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      )
    )

    await service.stopAsync()
    XCTAssertFalse(service.status.isRunning)
    #if canImport(Darwin)
      var grandchildAlive = true
      for _ in 0..<60 {
        if Darwin.kill(childPID, 0) == -1, errno == ESRCH {
          grandchildAlive = false
          break
        }
        try await Task.sleep(for: .milliseconds(30))
      }
      if grandchildAlive {
        _ = Darwin.kill(childPID, SIGKILL)
      }
      XCTAssertFalse(grandchildAlive, "Stopping preview left grandchild process alive")
    #endif
  }

  func testPreviewAuthorizationPersistsPerProfileAndSurvivesProfileRoundTrip() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-profile-authorization")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let trustFileURL = rootURL.appendingPathComponent("trust.json")
    let profileA = UUID()
    let profileB = UUID()
    let planA = try makeSleepPreviewPlan(profileID: profileA, rootPath: rootURL.path)
    let planB = try makeSleepPreviewPlan(profileID: profileB, rootPath: rootURL.path)

    let firstService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: trustFileURL)
    )
    let requestA = try XCTUnwrap(firstService.authorizationRequest(for: planA))
    try firstService.authorize(plan: planA, matching: requestA)

    let reloadedService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: trustFileURL)
    )
    XCTAssertNil(try reloadedService.authorizationRequest(for: planA))
    let requestB = try XCTUnwrap(reloadedService.authorizationRequest(for: planB))
    try reloadedService.authorize(plan: planB, matching: requestB)

    let roundTripService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: trustFileURL)
    )
    XCTAssertNil(try roundTripService.authorizationRequest(for: planA))
    XCTAssertNil(try roundTripService.authorizationRequest(for: planB))
    let permissions =
      try FileManager.default.attributesOfItem(atPath: trustFileURL.path)[
        .posixPermissions
      ] as? NSNumber
    XCTAssertEqual(permissions?.intValue, 0o600)
  }

  func testAuthorizingReplacementRemovesOnlyTheSameProfileAndRootBinding() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-binding-replacement")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let trustStore = LocalSitePreviewTrustStore(
      fileURL: rootURL.appendingPathComponent("trust.json")
    )
    let service = LocalSitePreviewProcessService(trustStore: trustStore)
    let profileID = UUID()
    let originalPlan = try makeSleepPreviewPlan(
      profileID: profileID,
      rootPath: rootURL.path,
      arguments: ["5"]
    )
    let replacementPlan = try makeSleepPreviewPlan(
      profileID: profileID,
      rootPath: rootURL.path,
      arguments: ["6"]
    )
    let originalRequest = try XCTUnwrap(service.authorizationRequest(for: originalPlan))
    try service.authorize(plan: originalPlan, matching: originalRequest)
    let replacementRequest = try XCTUnwrap(service.authorizationRequest(for: replacementPlan))
    try service.authorize(plan: replacementPlan, matching: replacementRequest)

    XCTAssertFalse(trustStore.isAuthorized(try XCTUnwrap(originalPlan.executionIdentity)))
    XCTAssertTrue(trustStore.isAuthorized(try XCTUnwrap(replacementPlan.executionIdentity)))
  }

  func testExecutableFrameworksRequireFreshLaunchConsent() {
    for kind in [SiteKind.astro, .nextJS, .docusaurus] {
      XCTAssertTrue(
        LocalSitePreviewExecutionFingerprint.requiresSingleLaunchAuthorization(for: kind))
    }
  }

  func testManifestChangeRevokesThePreviouslyAuthorizedExecutionIdentity() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-manifest-change")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let packageURL = rootURL.appendingPathComponent("package.json")
    try Data("{\"scripts\":{\"dev\":\"astro dev\"}}".utf8).write(to: packageURL)
    let trustStore = LocalSitePreviewTrustStore(
      fileURL: rootURL.appendingPathComponent("trust.json")
    )
    let service = LocalSitePreviewProcessService(trustStore: trustStore)
    let plan = try makeSleepPreviewPlan(
      profileID: UUID(),
      rootPath: rootURL.path,
      siteKind: .astro
    )
    let request = try XCTUnwrap(service.authorizationRequest(for: plan))
    try service.authorize(plan: plan, matching: request)

    try Data("{\"scripts\":{\"dev\":\"astro dev --host\"}}".utf8).write(to: packageURL)

    XCTAssertThrowsError(try service.authorizationRequest(for: plan)) { error in
      guard case LocalSitePreviewError.executionPlanChanged = error else {
        return XCTFail("Expected executionPlanChanged, got \(error)")
      }
    }
    XCTAssertFalse(trustStore.isAuthorized(try XCTUnwrap(plan.executionIdentity)))
  }

  func testCorruptUnknownAndOversizedTrustDocumentsFailClosed() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-corrupt-trust")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let trustFileURL = rootURL.appendingPathComponent("trust.json")
    let identity = try XCTUnwrap(
      makeSleepPreviewPlan(profileID: UUID(), rootPath: rootURL.path).executionIdentity
    )
    let trustStore = LocalSitePreviewTrustStore(fileURL: trustFileURL)

    try Data("{".utf8).write(to: trustFileURL)
    XCTAssertFalse(trustStore.isAuthorized(identity))
    XCTAssertThrowsError(try trustStore.authorize(identity))
    XCTAssertEqual(try Data(contentsOf: trustFileURL), Data("{".utf8))

    try Data("{\"schemaVersion\":999,\"records\":[]}".utf8).write(to: trustFileURL)
    XCTAssertFalse(trustStore.isAuthorized(identity))
    XCTAssertThrowsError(try trustStore.authorize(identity))
    XCTAssertEqual(
      try Data(contentsOf: trustFileURL),
      Data("{\"schemaVersion\":999,\"records\":[]}".utf8)
    )

    try Data(repeating: 0x41, count: 512 * 1_024 + 1).write(to: trustFileURL)
    XCTAssertFalse(trustStore.isAuthorized(identity))
  }

  func testTrustStoreRejectsSymbolicLinkFileAndContainer() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-symbolic-trust")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let identity = try XCTUnwrap(
      makeSleepPreviewPlan(profileID: UUID(), rootPath: rootURL.path).executionIdentity
    )
    let targetURL = rootURL.appendingPathComponent("target.json")
    try Data("{\"schemaVersion\":1,\"records\":[]}".utf8).write(to: targetURL)
    let fileLinkURL = rootURL.appendingPathComponent("trust-link.json")
    try FileManager.default.createSymbolicLink(at: fileLinkURL, withDestinationURL: targetURL)
    let fileLinkStore = LocalSitePreviewTrustStore(fileURL: fileLinkURL)
    XCTAssertFalse(fileLinkStore.isAuthorized(identity))
    XCTAssertThrowsError(try fileLinkStore.authorize(identity))

    let actualContainerURL = rootURL.appendingPathComponent("actual", isDirectory: true)
    try FileManager.default.createDirectory(
      at: actualContainerURL, withIntermediateDirectories: true)
    let containerLinkURL = rootURL.appendingPathComponent("container-link", isDirectory: true)
    try FileManager.default.createSymbolicLink(
      at: containerLinkURL,
      withDestinationURL: actualContainerURL
    )
    let containerLinkStore = LocalSitePreviewTrustStore(
      fileURL: containerLinkURL.appendingPathComponent("trust.json")
    )
    XCTAssertFalse(containerLinkStore.isAuthorized(identity))
    XCTAssertThrowsError(try containerLinkStore.authorize(identity))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: actualContainerURL.appendingPathComponent("trust.json").path
      )
    )
  }

  func testTrustStoreWriteFailureNeverCreatesAnInMemoryAuthorization() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-write-failure")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let nonDirectoryURL = rootURL.appendingPathComponent("not-a-directory")
    try Data("blocked".utf8).write(to: nonDirectoryURL)
    let trustStore = LocalSitePreviewTrustStore(
      fileURL: nonDirectoryURL.appendingPathComponent("trust.json")
    )
    let identity = try XCTUnwrap(
      makeSleepPreviewPlan(profileID: UUID(), rootPath: rootURL.path).executionIdentity
    )

    XCTAssertThrowsError(try trustStore.authorize(identity)) { error in
      guard case LocalSitePreviewError.authorizationStoreUnavailable = error else {
        return XCTFail("Expected authorizationStoreUnavailable, got \(error)")
      }
    }
    XCTAssertFalse(trustStore.isAuthorized(identity))
  }

  func testRunningProcessRejectsUnauthorizedAndDifferentAuthorizedPlans() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-running-plan")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let service = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(
        fileURL: rootURL.appendingPathComponent("trust.json")
      )
    )
    let activePlan = try makeSleepPreviewPlan(
      profileID: UUID(),
      rootPath: rootURL.path,
      arguments: ["5"]
    )
    let differentPlan = try makeSleepPreviewPlan(
      profileID: UUID(),
      rootPath: rootURL.path,
      arguments: ["6"]
    )
    let unauthorizedPlan = try makeSleepPreviewPlan(
      profileID: UUID(),
      rootPath: rootURL.path,
      arguments: ["7"]
    )
    try service.authorize(
      plan: activePlan,
      matching: XCTUnwrap(service.authorizationRequest(for: activePlan))
    )
    try service.authorize(
      plan: differentPlan,
      matching: XCTUnwrap(service.authorizationRequest(for: differentPlan))
    )
    let started = try service.start(plan: activePlan)
    defer { service.stop() }

    XCTAssertThrowsError(try service.start(plan: unauthorizedPlan)) { error in
      guard case LocalSitePreviewError.authorizationRequired = error else {
        return XCTFail("Expected authorizationRequired, got \(error)")
      }
    }
    XCTAssertThrowsError(try service.start(plan: differentPlan)) { error in
      guard case LocalSitePreviewError.executionPlanChanged = error else {
        return XCTFail("Expected executionPlanChanged, got \(error)")
      }
    }
    XCTAssertEqual(service.status.processIdentifier, started.processIdentifier)
    XCTAssertTrue(service.status.isRunning)
  }

  private func makeSleepPreviewPlan(
    profileID: UUID = UUID(),
    rootPath: String = FileManager.default.temporaryDirectory.path,
    arguments: [String] = ["5"],
    siteKind: SiteKind = .zola,
    executablePath: String = "/bin/sleep"
  ) throws -> LocalSitePreviewPlan {
    let command =
      "\(URL(fileURLWithPath: executablePath).lastPathComponent) "
      + arguments.joined(separator: " ")
    let identity = try LocalSitePreviewExecutionFingerprint.makeIdentity(
      profileID: profileID,
      rootPath: rootPath,
      siteKind: siteKind,
      executablePath: executablePath,
      arguments: arguments,
      command: command
    )
    return LocalSitePreviewPlan(
      siteKind: siteKind,
      rootPath: identity.canonicalRootPath,
      executablePath: executablePath,
      arguments: arguments,
      command: command,
      previewURL: try XCTUnwrap(URL(string: "http://127.0.0.1")),
      notes: [],
      executionIdentity: identity
    )
  }

  private func temporaryDirectory(named name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func testPreviewProcessEnvironmentUsesTrustedPathsAndDropsSecrets() {
    let environment = LocalSitePreviewProcessService.launchEnvironment(from: [
      "HOME": "/tmp/home",
      "PATH": "/tmp/home/.cargo/bin:/usr/bin:/tmp/untrusted:/tmp/home/.bun/bin",
      "OPENAI_API_KEY": "secret",
      "PRIVATE_TOKEN": "secret",
    ])
    let paths = environment["PATH"]?.split(separator: ":").map(String.init) ?? []

    XCTAssertEqual(paths.first, "/tmp/home/.cargo/bin")
    XCTAssertEqual(paths.dropFirst().first, "/usr/bin")
    XCTAssertTrue(paths.contains("/tmp/home/.local/bin"))
    XCTAssertTrue(paths.contains("/tmp/home/.bun/bin"))
    XCTAssertTrue(paths.contains("/tmp/home/.fnm/current/bin"))
    XCTAssertTrue(paths.contains("/tmp/home/.asdf/shims"))
    XCTAssertTrue(paths.contains("/tmp/home/.local/share/mise/shims"))
    XCTAssertTrue(paths.contains("/usr/local/bin"))
    XCTAssertEqual(paths.filter { $0 == "/usr/bin" }.count, 1)
    XCTAssertFalse(paths.contains("/tmp/untrusted"))
    XCTAssertEqual(environment["HOME"], "/tmp/home")
    XCTAssertNil(environment["OPENAI_API_KEY"])
    XCTAssertNil(environment["PRIVATE_TOKEN"])
  }

  func testTrustedToolDirectoriesDiscoverNVMVersionsNewestFirst() throws {
    let homeURL = try temporaryDirectory(named: "local-preview-nvm-home")
    defer { try? FileManager.default.removeItem(at: homeURL) }
    let versionsURL = homeURL.appendingPathComponent(".nvm/versions/node", isDirectory: true)
    for version in ["v18.20.4", "v22.14.0", "v20.19.1"] {
      try FileManager.default.createDirectory(
        at: versionsURL.appendingPathComponent(version).appendingPathComponent("bin"),
        withIntermediateDirectories: true
      )
    }

    let directories = LocalSitePreviewProcessService.trustedToolDirectories(
      homeDirectoryPath: homeURL.path,
      fileManager: .default
    )
    let nvmDirectories = directories.filter { $0.contains("/.nvm/versions/node/") }

    XCTAssertEqual(
      nvmDirectories.map { URL(fileURLWithPath: $0).deletingLastPathComponent().lastPathComponent },
      [
        "v22.14.0",
        "v20.19.1",
        "v18.20.4",
      ])
  }

  func testTrustedUserExecutableRejectsSymlinkOutsideManagedRoots() throws {
    let homeURL = try temporaryDirectory(named: "local-preview-tool-home")
    defer { try? FileManager.default.removeItem(at: homeURL) }
    let cargoBinURL = homeURL.appendingPathComponent(".cargo/bin", isDirectory: true)
    let downloadsURL = homeURL.appendingPathComponent("Downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: cargoBinURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: downloadsURL, withIntermediateDirectories: true)

    let trustedToolURL = cargoBinURL.appendingPathComponent("zola")
    try Data("#!/bin/sh\n".utf8).write(to: trustedToolURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: trustedToolURL.path
    )
    XCTAssertTrue(
      LocalSitePreviewProcessService.isTrustedExecutable(
        atPath: trustedToolURL.path,
        homeDirectoryPath: homeURL.path,
        inheritedPATH: nil
      ))

    let untrustedTargetURL = downloadsURL.appendingPathComponent("tool")
    try Data("#!/bin/sh\n".utf8).write(to: untrustedTargetURL)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: untrustedTargetURL.path
    )
    let escapingLinkURL = cargoBinURL.appendingPathComponent("unsafe-tool")
    try FileManager.default.createSymbolicLink(
      at: escapingLinkURL,
      withDestinationURL: untrustedTargetURL
    )

    XCTAssertFalse(
      LocalSitePreviewProcessService.isTrustedExecutable(
        atPath: escapingLinkURL.path,
        homeDirectoryPath: homeURL.path,
        inheritedPATH: nil
      ))
  }

  func testPreviewPlanUsesResolvedAbsoluteExecutable() throws {
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = "/tmp/site"
    let service = LocalSitePreviewService(
      executableResolver: { name in "/trusted/tools/\(name)" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true }, dynamicPort: { nil }
      )
    )

    let plan = try XCTUnwrap(service.plan(profile: profile))

    XCTAssertEqual(plan.executablePath, "/trusted/tools/zola")
    XCTAssertEqual(plan.arguments, ["serve", "--drafts", "--interface", "127.0.0.1"])
  }

  func testPreviewPlanSkipsUntrustedSymlinkAndEnforcesTrustForNonQuartzSites() throws {
    let homeURL = try temporaryDirectory(named: "local-preview-resolver-home")
    defer { try? FileManager.default.removeItem(at: homeURL) }
    let localBin = homeURL.appendingPathComponent(".local/bin", isDirectory: true)
    let cargoBin = homeURL.appendingPathComponent(".cargo/bin", isDirectory: true)
    let outside = homeURL.appendingPathComponent("Downloads", isDirectory: true)
    try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: cargoBin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    let untrustedTarget = outside.appendingPathComponent("hugo")
    try Data("#!/bin/sh\n".utf8).write(to: untrustedTarget)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: untrustedTarget.path)
    try FileManager.default.createSymbolicLink(
      at: localBin.appendingPathComponent("hugo"),
      withDestinationURL: untrustedTarget
    )

    let trustedTool = cargoBin.appendingPathComponent("hugo")
    try Data("#!/bin/sh\n".utf8).write(to: trustedTool)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: trustedTool.path)

    // `.local/bin` precedes `.cargo/bin` in inheritedPATH, yet untrusted symlink is skipped.
    let resolved = LocalSitePreviewService.resolveTrustedExecutable(
      named: "hugo",
      homeDirectoryPath: homeURL.path,
      inheritedPATH: "\(localBin.path):\(cargoBin.path)"
    )
    XCTAssertEqual(resolved, trustedTool.standardizedFileURL.path)

    let siteURL = try temporaryDirectory(named: "local-preview-enforced-trust-site")
    defer { try? FileManager.default.removeItem(at: siteURL) }
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .hugo
    profile.localRepositoryRootPath = siteURL.path
    let enforcedService = LocalSitePreviewService(
      executableResolver: { _ in localBin.appendingPathComponent("hugo").path },
      enforcesTrustedExecutableInPlan: true,
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { _ in true }, dynamicPort: { nil }
      )
    )
    let plan = try XCTUnwrap(enforcedService.plan(profile: profile))
    let dep = try XCTUnwrap(plan.diagnostics.dependencies.first { $0.id == "executable" })
    XCTAssertEqual(dep.status, .missing)
    XCTAssertFalse(plan.diagnostics.isReadyToStart)
  }

  func testPortAllocatorUsesDynamicPortWhenPreferredPortIsUnavailable() {
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { $0 == 23_456 },
      dynamicPort: { 23_456 }
    )

    let allocation = allocator.allocate(preferredPort: 1_111)

    XCTAssertEqual(allocation?.port, 23_456)
    XCTAssertEqual(allocation?.usesDynamicPort, true)
  }

  func testPortAllocatorRetriesCandidateClaimedBeforeAvailabilityCheck() {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { $0 == 23_458 },
      dynamicPort: {
        attempts.withLock { count in
          count += 1
          return 23_455 + count
        }
      }
    )

    let allocation = allocator.allocate(preferredPort: 1_111)

    XCTAssertEqual(allocation?.port, 23_458)
    XCTAssertEqual(allocation?.usesDynamicPort, true)
    XCTAssertEqual(attempts.withLock { $0 }, 3)
  }

  func testPortAllocatorStopsAfterThreeContendedCandidates() {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { _ in false },
      dynamicPort: {
        attempts.withLock { count in
          count += 1
          return 23_455 + count
        }
      }
    )

    XCTAssertNil(allocator.allocate(preferredPort: 1_111))
    XCTAssertEqual(attempts.withLock { $0 }, 3)
  }

  func testPortAllocatorDoesNotRetryWhenSystemCannotAllocateCandidate() {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { _ in false },
      dynamicPort: {
        attempts.withLock { $0 += 1 }
        return nil
      }
    )

    XCTAssertNil(allocator.allocate(preferredPort: 1_111))
    XCTAssertEqual(attempts.withLock { $0 }, 1)
  }

  func testPortAllocatorKeepsAvailablePreferredPortWithoutAllocatingCandidate() {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { _ in true },
      dynamicPort: {
        attempts.withLock { $0 += 1 }
        return 23_456
      }
    )

    let allocation = allocator.allocate(preferredPort: 1_111)

    XCTAssertEqual(allocation?.port, 1_111)
    XCTAssertEqual(allocation?.usesDynamicPort, false)
    XCTAssertEqual(attempts.withLock { $0 }, 0)
  }

  func testPortAllocatorForceDynamicBypassesAvailablePreferredPort() {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { $0 == 1_111 || $0 == 23_457 },
      dynamicPort: {
        attempts.withLock { count in
          count += 1
          return 23_455 + count
        }
      }
    )

    let allocation = allocator.allocate(preferredPort: 1_111, forceDynamicPort: true)

    XCTAssertEqual(allocation?.port, 23_457)
    XCTAssertEqual(allocation?.usesDynamicPort, true)
    XCTAssertEqual(attempts.withLock { $0 }, 2)
  }

  func testPreferredNonDefaultPortRemainsDynamicAndKeepsExecutionFingerprint() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-retained-port")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let service = LocalSitePreviewService(
      executableResolver: { _ in "/bin/sleep" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 23_456 },
        dynamicPort: { 23_456 }
      )
    )
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = rootURL.path

    let original = try XCTUnwrap(service.plan(profile: profile))
    let refreshed = try XCTUnwrap(
      service.plan(
        profile: profile,
        repositoryReport: nil,
        preferredPort: try XCTUnwrap(original.port)
      )
    )

    XCTAssertEqual(original.port, 23_456)
    XCTAssertTrue(original.usesDynamicPort)
    XCTAssertEqual(refreshed.port, 23_456)
    XCTAssertTrue(refreshed.usesDynamicPort)
    XCTAssertEqual(
      refreshed.arguments,
      [
        "serve", "--drafts", "--interface", "127.0.0.1", "--port", "23456",
      ])
    XCTAssertTrue(refreshed.notes.contains { $0.contains("1111") && $0.contains("23456") })
    XCTAssertEqual(
      refreshed.executionIdentity?.fingerprint,
      original.executionIdentity?.fingerprint
    )
  }

  func testPreferredPortReallocatesWhenItBecomesUnavailable() throws {
    let rootURL = try temporaryDirectory(named: "local-preview-reallocated-port")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let service = LocalSitePreviewService(
      executableResolver: { _ in "/bin/sleep" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 34_567 },
        dynamicPort: { 34_567 }
      )
    )
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = rootURL.path

    let plan = try XCTUnwrap(
      service.plan(profile: profile, repositoryReport: nil, preferredPort: 23_456)
    )

    XCTAssertEqual(plan.port, 34_567)
    XCTAssertTrue(plan.usesDynamicPort)
    XCTAssertEqual(
      plan.arguments,
      [
        "serve", "--drafts", "--interface", "127.0.0.1", "--port", "34567",
      ])
    XCTAssertTrue(plan.notes.contains { $0.contains("1111") && $0.contains("34567") })
  }

  func testDynamicPreviewPlanAddsFrameworkLoopbackAndPortArguments() throws {
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { $0 == 23_456 },
      dynamicPort: { 23_456 }
    )
    let service = LocalSitePreviewService(
      executableResolver: { name in "/trusted/\(name)" },
      portAllocator: allocator
    )
    let cases: [(kind: SiteKind, expectedArguments: [String])] = [
      (
        .zola,
        ["serve", "--drafts", "--interface", "127.0.0.1", "--port", "23456"]
      ),
      (.hugo, ["server", "-D", "--bind", "127.0.0.1", "--port", "23456"]),
      (.astro, ["run", "dev", "--", "--host", "127.0.0.1", "--port", "23456"]),
      (
        .vitePress,
        ["run", "dev", "--", "--host", "127.0.0.1", "--port", "23456"]
      ),
      (
        .nextJS,
        ["run", "dev", "--", "--hostname", "127.0.0.1", "--port", "23456"]
      ),
      (.hexo, ["run", "server", "--", "--ip", "127.0.0.1", "--port", "23456"]),
      (
        .jekyll,
        ["exec", "jekyll", "serve", "--drafts", "--host", "127.0.0.1", "--port", "23456"]
      ),
    ]

    for testCase in cases {
      var profile = SiteProfile.defaultProfile
      profile.siteKind = testCase.kind
      profile.localRepositoryRootPath = "/tmp/site"

      let plan = try XCTUnwrap(service.plan(profile: profile), "\(testCase.kind)")

      XCTAssertTrue(plan.usesDynamicPort, "\(testCase.kind)")
      XCTAssertEqual(plan.arguments, testCase.expectedArguments, "\(testCase.kind)")
      XCTAssertEqual(plan.previewURL.port, 23_456, "\(testCase.kind)")
      XCTAssertTrue(plan.command.contains("'--port' '23456'"), "\(testCase.kind)")
    }
  }

  func testPackageManagersForwardFrameworkSpecificLoopbackArguments() throws {
    for packageManager in ["npm", "pnpm", "yarn"] {
      let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
        "local-preview-\(packageManager)-\(UUID().uuidString)",
        isDirectory: true
      )
      try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: rootURL) }
      try Data("{\"scripts\":{\"dev\":\"next dev\",\"server\":\"hexo server\"}}".utf8)
        .write(to: rootURL.appendingPathComponent("package.json"))
      if packageManager == "pnpm" {
        try Data().write(to: rootURL.appendingPathComponent("pnpm-lock.yaml"))
      } else if packageManager == "yarn" {
        try Data().write(to: rootURL.appendingPathComponent("yarn.lock"))
      }
      let service = LocalSitePreviewService(
        executableResolver: { name in "/trusted/\(name)" },
        portAllocator: LocalSitePreviewPortAllocator(
          isPortAvailable: { _ in true },
          dynamicPort: { nil }
        )
      )
      let separator = packageManager == "yarn" ? [] : ["--"]

      var nextProfile = SiteProfile.defaultProfile
      nextProfile.siteKind = .nextJS
      nextProfile.localRepositoryRootPath = rootURL.path
      let nextPlan = try XCTUnwrap(service.plan(profile: nextProfile))
      XCTAssertEqual(
        nextPlan.arguments,
        ["run", "dev"] + separator + ["--hostname", "127.0.0.1"],
        packageManager
      )

      var hexoProfile = nextProfile
      hexoProfile.siteKind = .hexo
      let hexoPlan = try XCTUnwrap(service.plan(profile: hexoProfile))
      XCTAssertEqual(
        hexoPlan.arguments,
        ["run", "server"] + separator + ["--ip", "127.0.0.1"],
        packageManager
      )
    }
  }

  func testPreviewPlanUsesRepositoryDetectedKindAndStartupScript() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("local-preview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let packageJSON = "{\"scripts\":{\"dev\":\"astro dev\"}}"
    try Data(packageJSON.utf8).write(to: rootURL.appendingPathComponent("package.json"))

    var profile = SiteProfile.defaultProfile
    profile.siteKind = .zola
    profile.localRepositoryRootPath = rootURL.path
    let report = RepositoryScanReport(
      rootPath: rootURL.path,
      detectedKind: .astro,
      expectedKind: .zola,
      hasGitDirectory: false,
      contentRootExists: true,
      assetRootExists: true,
      markdownFileCount: 1,
      imageFileCount: 0,
      changedFiles: [],
      preflightIssues: []
    )
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { $0 == 4_321 },
      dynamicPort: { 4_321 }
    )
    let service = LocalSitePreviewService(
      executableResolver: { name in "/trusted/\(name)" },
      portAllocator: allocator
    )

    let plan = try XCTUnwrap(service.plan(profile: profile, repositoryReport: report))

    XCTAssertEqual(plan.siteKind, .astro)
    XCTAssertEqual(plan.arguments, ["run", "dev", "--", "--host", "127.0.0.1"])
    XCTAssertEqual(plan.previewURL.port, 4_321)
    XCTAssertEqual(plan.diagnostics.detectedSiteKind, .astro)
    XCTAssertEqual(plan.diagnostics.scriptName, "dev")
    XCTAssertTrue(plan.diagnostics.isReadyToStart)
  }

  func testPreviewPlanReportsMissingNodeScriptAndExecutable() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("local-preview-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    var profile = SiteProfile.defaultProfile
    profile.siteKind = .astro
    profile.localRepositoryRootPath = rootURL.path
    let allocator = LocalSitePreviewPortAllocator(
      isPortAvailable: { $0 == 4_322 },
      dynamicPort: { 4_322 }
    )
    let service = LocalSitePreviewService(
      executableResolver: { _ in nil },
      portAllocator: allocator
    )

    let plan = try XCTUnwrap(service.plan(profile: profile))

    XCTAssertFalse(plan.diagnostics.isReadyToStart)
    XCTAssertTrue(plan.diagnostics.dependencies.contains { $0.status == .missing })
    XCTAssertTrue(plan.diagnostics.dependencies.contains { $0.id == "package-json" })
    XCTAssertTrue(plan.diagnostics.blockingMessages.contains { $0.contains("package.json") })
  }

  func testPreviewPlanRejectsOversizedPackageJSON() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "local-preview-oversized-package-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    try Data(repeating: 0x41, count: 1_048_577)
      .write(to: rootURL.appendingPathComponent("package.json"))

    var profile = SiteProfile.defaultProfile
    profile.siteKind = .astro
    profile.localRepositoryRootPath = rootURL.path
    let service = LocalSitePreviewService(
      executableResolver: { name in "/trusted/\(name)" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 4_323 },
        dynamicPort: { 4_323 }
      )
    )

    let plan = try XCTUnwrap(service.plan(profile: profile))

    XCTAssertTrue(plan.diagnostics.dependencies.contains { $0.id == "package-json" })
    XCTAssertFalse(
      plan.diagnostics.dependencies.contains { $0.id == "script" && $0.status == .available })
  }

  func testPreviewPlanRejectsPackageJSONSymbolicLink() throws {
    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("local-preview-package-link-\(UUID().uuidString)", isDirectory: true)
    let outsideURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "local-preview-package-target-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outsideURL, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: outsideURL)
    }
    let targetURL = outsideURL.appendingPathComponent("package.json")
    try Data("{\"scripts\":{\"dev\":\"astro dev\"}}".utf8).write(to: targetURL)
    try FileManager.default.createSymbolicLink(
      at: rootURL.appendingPathComponent("package.json"),
      withDestinationURL: targetURL
    )

    var profile = SiteProfile.defaultProfile
    profile.siteKind = .astro
    profile.localRepositoryRootPath = rootURL.path
    let service = LocalSitePreviewService(
      executableResolver: { name in "/trusted/\(name)" },
      portAllocator: LocalSitePreviewPortAllocator(
        isPortAvailable: { $0 == 4_324 },
        dynamicPort: { 4_324 }
      )
    )

    let plan = try XCTUnwrap(service.plan(profile: profile))

    XCTAssertTrue(plan.diagnostics.dependencies.contains { $0.id == "package-json" })
    XCTAssertFalse(
      plan.diagnostics.dependencies.contains { $0.id == "script" && $0.status == .available })
  }

  // start() installs the stream and directory descriptors on a utility queue.
  // Measure event delivery only after the watched directories are registered.
  private func startWatcher(
    _ watcher: LocalSitePreviewFileWatcher, directories: Int,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    watcher.start()
    await watcher.flushPendingFileEvents()
    XCTAssertEqual(watcher.watchedDirectoryCount, directories, file: file, line: line)
  }

  func testPreviewFileWatcherIgnoresGeneratedAndDependencyDirectories() async throws {
    let created = UInt32(kFSEventStreamEventFlagItemCreated)
    func covered(_ flags: UInt32, modified: TimeInterval = 1, changed: TimeInterval = 1) -> Bool {
      LocalSitePreviewFileWatcher.isCoveredCreation(
        flags: flags, modified: modified, changed: changed, lastRefresh: 2)
    }
    XCTAssertTrue(covered(created))
    XCTAssertFalse(covered(created, modified: 2))
    XCTAssertFalse(covered(created, changed: 3))
    XCTAssertFalse(covered(UInt32(kFSEventStreamEventFlagItemModified)))
    XCTAssertFalse(covered(created | UInt32(kFSEventStreamEventFlagMustScanSubDirs)))
    XCTAssertFalse(covered(created | UInt32(kFSEventStreamEventFlagItemRenamed)))
    XCTAssertFalse(covered(created | UInt32(kFSEventStreamEventFlagItemRemoved)))

    let rootURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("local-preview-watcher-\(UUID().uuidString)", isDirectory: true)
    let sourceURL = rootURL.appendingPathComponent("content", isDirectory: true)
    let nodeModulesURL = rootURL.appendingPathComponent("node_modules", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: nodeModulesURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let changeExpectation = expectation(description: "source change is observed")
    let laterChange = expectation(description: "a subsequent source edit is still delivered")
    let state = LockedWatcherTestState()
    let watcher = LocalSitePreviewFileWatcher(rootPath: rootURL.path) {
      let shouldFulfill = state.recordChange()
      if shouldFulfill {
        changeExpectation.fulfill()
      } else if state.changeCount == 2 {
        laterChange.fulfill()
      }
    }
    await startWatcher(watcher, directories: 2)
    try await waitForFileEventDelivery(in: nodeModulesURL) {
      await watcher.flushPendingFileEvents()
    }
    XCTAssertEqual(state.changeCount, 0, "a dependency change must not trigger a reload")

    for index in 0..<5 {
      try Data("# post \(index)".utf8).write(
        to: sourceURL.appendingPathComponent("post-\(index).md")
      )
    }
    // Directory descriptors and the FSEvents daemon report the same burst.
    // Request the buffered events before checking the watcher's coalescing.
    await watcher.flushPendingFileEvents()
    await fulfillment(of: [changeExpectation], timeout: 2)
    try await Task.sleep(for: .milliseconds(450))
    let sourceChangeCount = state.changeCount
    XCTAssertEqual(sourceChangeCount, 1, "a file-event burst should be delivered once")

    try Data("dependency".utf8).write(to: nodeModulesURL.appendingPathComponent("package.js"))
    await watcher.flushPendingFileEvents()
    try await Task.sleep(for: .milliseconds(450))
    XCTAssertEqual(state.changeCount, sourceChangeCount)
    try Data("another edit".utf8).write(to: sourceURL.appendingPathComponent("later.md"))
    await watcher.flushPendingFileEvents()
    await fulfillment(of: [laterChange], timeout: 2)
    XCTAssertEqual(state.changeCount, 2)
    watcher.stop()
  }

  func testPreviewFileWatcherClassifiesOnlyManifestChangesAsExecutionConfiguration() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "local-preview-watcher-config-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    try Data("{\"scripts\":{\"dev\":\"astro dev\"}}".utf8)
      .write(to: rootURL.appendingPathComponent("package.json"))
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let contentChange = expectation(description: "content change")
    let manifestChange = expectation(description: "manifest change")
    let state = LockedPreviewWatcherClassificationState()
    let watcher = LocalSitePreviewFileWatcher(rootPath: rootURL.path, siteKind: .astro) { change in
      switch state.record(change) {
      case .content:
        contentChange.fulfill()
      case .configuration:
        manifestChange.fulfill()
      case .none:
        break
      }
    }
    await startWatcher(watcher, directories: 1)

    try Data("# ordinary content".utf8).write(to: rootURL.appendingPathComponent("post.md"))
    await fulfillment(of: [contentChange], timeout: 2)
    try Data("{\"scripts\":{\"dev\":\"astro dev --host\"}}".utf8)
      .write(to: rootURL.appendingPathComponent("package.json"))
    await fulfillment(of: [manifestChange], timeout: 2)
    watcher.stop()
  }

  func testPreviewFileWatcherRejectsManifestChangedBeforeWatchingStarts() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "local-preview-watcher-start-race-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    let manifestURL = rootURL.appendingPathComponent("package.json")
    try Data("{\"scripts\":{\"dev\":\"astro dev\"}}".utf8).write(to: manifestURL)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let expectedDigest = try LocalSitePreviewExecutionFingerprint.manifestDigest(
      rootPath: rootURL.path,
      siteKind: .astro
    )
    try Data("{\"scripts\":{\"dev\":\"astro dev --host\"}}".utf8).write(to: manifestURL)

    let changeExpectation = expectation(description: "stale execution manifest")
    let watcher = LocalSitePreviewFileWatcher(
      rootPath: rootURL.path,
      siteKind: .astro,
      expectedExecutionManifestDigest: expectedDigest
    ) { change in
      if change.executionConfigurationChanged {
        changeExpectation.fulfill()
      }
    }

    await startWatcher(watcher, directories: 1)
    await fulfillment(of: [changeExpectation], timeout: 2)
    watcher.stop()
  }

  func testPreviewFileWatcherRestartDropsOldDelayedDelivery() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "local-preview-watcher-restart-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let state = LockedWatcherTestState()
    let watcher = LocalSitePreviewFileWatcher(rootPath: rootURL.path) {
      _ = state.recordChange()
    }
    await startWatcher(watcher, directories: 1)

    try Data("old generation".utf8).write(to: rootURL.appendingPathComponent("old.md"))
    try await Task.sleep(for: .milliseconds(50))
    watcher.stop()
    await startWatcher(watcher, directories: 1)
    try await Task.sleep(for: .milliseconds(450))
    XCTAssertEqual(state.changeCount, 0)

    try Data("new generation".utf8).write(to: rootURL.appendingPathComponent("new.md"))
    await watcher.flushPendingFileEvents()
    try await Task.sleep(for: .milliseconds(450))
    XCTAssertEqual(state.changeCount, 1)
    watcher.stop()
  }

  func testPreviewFileWatcherUsesCloseOnExecAndCleansUpOnDeinit() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "local-preview-watcher-cloexec-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: rootURL) }

    let state = LockedWatcherTestState()
    weak var weakWatcher: LocalSitePreviewFileWatcher?
    var openedDescriptor: Int32?

    do {
      let watcher = LocalSitePreviewFileWatcher(rootPath: rootURL.path) {
        _ = state.recordChange()
      }
      weakWatcher = watcher
      await startWatcher(watcher, directories: 1)

      let expectedSuffix = "/" + rootURL.lastPathComponent
      for fd: Int32 in 3..<2048 {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if Darwin.fcntl(fd, F_GETPATH, &pathBuffer) != -1 {
          let endIndex = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
          let bytes = pathBuffer[..<endIndex].map { UInt8(bitPattern: $0) }
          let path = String(decoding: bytes, as: UTF8.self)
          if path.hasSuffix(expectedSuffix) {
            openedDescriptor = fd
            let flags = Darwin.fcntl(fd, F_GETFD)
            XCTAssertNotEqual(flags & FD_CLOEXEC, 0, "Directory watcher fd must enable FD_CLOEXEC")
            break
          }
        }
      }
      XCTAssertNotNil(
        openedDescriptor, "Expected open watcher descriptor ending in \(expectedSuffix)")
    }

    // Do not call watcher.stop(); deinit must cancel sources and release FDs.
    XCTAssertNil(weakWatcher)
    try await Task.sleep(for: .milliseconds(250))

    var descriptorClosedOrReusedElsewhere = true
    if let fd = openedDescriptor {
      var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      if Darwin.fcntl(fd, F_GETPATH, &pathBuffer) != -1 {
        let endIndex = pathBuffer.firstIndex(of: 0) ?? pathBuffer.count
        let bytes = pathBuffer[..<endIndex].map { UInt8(bitPattern: $0) }
        let path = String(decoding: bytes, as: UTF8.self)
        descriptorClosedOrReusedElsewhere = !path.hasSuffix("/" + rootURL.lastPathComponent)
      }
    }
    XCTAssertTrue(descriptorClosedOrReusedElsewhere)

    try Data("after-deinit".utf8).write(to: rootURL.appendingPathComponent("after.md"))
    try await Task.sleep(for: .milliseconds(350))
    XCTAssertEqual(state.changeCount, 0)
  }

  func testRuntimeStatusCodableAndLogCollectorEdgeCases() throws {
    let original = LocalSitePreviewRuntimeStatus(
      isRunning: true,
      isReachable: true,
      processIdentifier: 4_242,
      previewURL: try XCTUnwrap(URL(string: "http://127.0.0.1:1111")),
      message: "运行中",
      startedAt: Date(timeIntervalSince1970: 1_700_000_000),
      recentLogLines: ["line-1", "line-2"],
      diagnostics: []
    )
    let encoded = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(LocalSitePreviewRuntimeStatus.self, from: encoded)
    XCTAssertEqual(decoded, original)

    let minimal = try JSONDecoder().decode(
      LocalSitePreviewRuntimeStatus.self,
      from: Data("{\"isRunning\":false,\"message\":\"stopped\"}".utf8)
    )
    XCTAssertFalse(minimal.isRunning)
    XCTAssertFalse(minimal.isReachable)
    XCTAssertTrue(minimal.recentLogLines.isEmpty)
    XCTAssertTrue(minimal.diagnostics.isEmpty)

    let collector = LocalSitePreviewLogCollector(maximumLineCount: 2)
    collector.append(Data("first\r\nsecond\r\nthird\r\n".utf8), stream: .standardOutput)
    XCTAssertEqual(collector.lines(), ["second", "third"])

    collector.append(Data(repeating: UInt8(ascii: "a"), count: 5_000), stream: .standardOutput)
    XCTAssertEqual(collector.lines(includePendingLine: true), ["second", "third"])

    collector.append(Data("pending-err".utf8), stream: .standardError)
    XCTAssertEqual(collector.lines(includePendingLine: true), ["second", "third", "pending-err"])
  }

  func testProcessServiceStartAndAuthorizationEdgeBranches() async throws {
    let rootURL = try temporaryDirectory(named: "local-preview-process-edges")
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let trustURL = rootURL.appendingPathComponent("trust.json")

    // Default home fallback and non-existent trusted executable lstat rejection.
    XCTAssertFalse(
      LocalSitePreviewProcessService.defaultHomeDirectoryPath(environment: [:]).isEmpty)
    XCTAssertFalse(
      LocalSitePreviewProcessService.isTrustedExecutable(
        atPath: "/usr/bin/repopress-nonexistent-binary-check"))

    // 1. Failing diagnostics throws dependencyDiagnostics.
    var missingProfile = SiteProfile(name: "Missing Tool", siteKind: .zola)
    missingProfile.localRepositoryRootPath = rootURL.path
    let missingPlan = try XCTUnwrap(
      LocalSitePreviewService(executableResolver: { _ in nil }).plan(profile: missingProfile))
    let defaultService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: trustURL))
    XCTAssertThrowsError(try defaultService.start(plan: missingPlan)) { error in
      guard case LocalSitePreviewError.dependencyDiagnostics = error else {
        return XCTFail("Expected dependencyDiagnostics, got \(error)")
      }
    }

    // 2. Plan without executionIdentity throws authorizationRequired.
    let identitylessPlan = LocalSitePreviewPlan(
      siteKind: .zola,
      rootPath: rootURL.path,
      executablePath: "/usr/bin/true",
      arguments: [],
      command: "true",
      previewURL: try XCTUnwrap(URL(string: "http://127.0.0.1")),
      notes: [],
      executionIdentity: nil
    )
    XCTAssertThrowsError(try defaultService.start(plan: identitylessPlan)) { error in
      guard case LocalSitePreviewError.authorizationRequired = error else {
        return XCTFail("Expected authorizationRequired, got \(error)")
      }
    }

    // 3. Plan with mutated arguments mismatching identity throws executionPlanChanged.
    let validPlan = try makeSleepPreviewPlan(
      profileID: UUID(), rootPath: rootURL.path, arguments: [], executablePath: "/usr/bin/true")
    var tamperedPlan = validPlan
    tamperedPlan.arguments = ["--tampered"]
    XCTAssertThrowsError(try defaultService.start(plan: tamperedPlan)) { error in
      guard case LocalSitePreviewError.executionPlanChanged = error else {
        return XCTFail("Expected executionPlanChanged, got \(error)")
      }
    }

    // 4. Current identity read error (unreadable config file) throws executionPlanChanged.
    let astroDir = rootURL.appendingPathComponent("astro-site", isDirectory: true)
    try FileManager.default.createDirectory(at: astroDir, withIntermediateDirectories: true)
    let packageJSON = astroDir.appendingPathComponent("package.json")
    try Data("{}".utf8).write(to: packageJSON)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: packageJSON.path)
    }
    let astroPlan = try makeSleepPreviewPlan(
      profileID: UUID(), rootPath: astroDir.path, arguments: [], siteKind: .astro,
      executablePath: "/usr/bin/true")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: packageJSON.path)
    XCTAssertThrowsError(try defaultService.start(plan: astroPlan)) { error in
      guard case LocalSitePreviewError.executionPlanChanged = error else {
        return XCTFail("Expected executionPlanChanged when fingerprint fails, got \(error)")
      }
    }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: packageJSON.path)

    // 5. Authorization read-back failure throws authorizationStoreUnavailable.
    let unverifiedService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: rootURL.appendingPathComponent("t2.json")),
      verifyAuthorized: { _ in false }
    )
    let request = try XCTUnwrap(unverifiedService.authorizationRequest(for: validPlan))
    XCTAssertThrowsError(try unverifiedService.authorize(plan: validPlan, matching: request)) {
      error in
      guard case LocalSitePreviewError.authorizationStoreUnavailable = error else {
        return XCTFail("Expected authorizationStoreUnavailable, got \(error)")
      }
    }

    // 6. Launch failure wraps into LocalSitePreviewError.launchFailed.
    let failingLaunchService = LocalSitePreviewProcessService(
      trustStore: LocalSitePreviewTrustStore(fileURL: rootURL.appendingPathComponent("t3.json")),
      processLauncher: { _, _, _, _, _, _ in
        throw POSIXError(.ENOENT)
      }
    )
    try failingLaunchService.authorize(
      plan: validPlan,
      matching: XCTUnwrap(failingLaunchService.authorizationRequest(for: validPlan)))
    XCTAssertThrowsError(try failingLaunchService.start(plan: validPlan)) { error in
      guard case LocalSitePreviewError.launchFailed = error else {
        return XCTFail("Expected launchFailed, got \(error)")
      }
    }

    // 7. Default isPortAvailable + starting again after a prior short-lived process exited clears state.
    let freePort = try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())
    var portPlan = validPlan
    portPlan.previewURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(freePort)"))
    try defaultService.authorize(
      plan: portPlan,
      matching: XCTUnwrap(defaultService.authorizationRequest(for: portPlan)))
    _ = try defaultService.start(plan: portPlan)
    let exitDeadline = ContinuousClock.now + .seconds(3)
    while defaultService.status.isRunning && ContinuousClock.now < exitDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(defaultService.status.isRunning)
    _ = try defaultService.start(plan: portPlan)
    defaultService.stop()
  }
}

private final class LockedWatcherTestState: Sendable {
  private struct State: Sendable {
    var count = 0
    var didFulfill = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var changeCount: Int {
    state.withLock { $0.count }
  }

  @discardableResult
  func recordChange() -> Bool {
    state.withLock { current in
      current.count += 1
      let shouldFulfill = !current.didFulfill
      current.didFulfill = true
      return shouldFulfill
    }
  }
}

private final class LockedPreviewWatcherClassificationState: Sendable {
  enum RecordedChange {
    case none
    case content
    case configuration
  }

  private let contentDelivered = OSAllocatedUnfairLock(initialState: false)

  func record(_ change: LocalSitePreviewFileChange) -> RecordedChange {
    contentDelivered.withLock { delivered in
      if change.executionConfigurationChanged { return .configuration }
      guard !delivered else { return .none }
      delivered = true
      return .content
    }
  }
}
