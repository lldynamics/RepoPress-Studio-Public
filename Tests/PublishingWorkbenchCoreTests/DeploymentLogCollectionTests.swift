import Foundation
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class DeploymentLogCollectionTests: XCTestCase {
  func testSourcePreviewReadsRepositoryFileAndSelectsUnicodeLine() throws {
    let root = try makeSourcePreviewRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("文章.md")
    let source = "标题😀\r\n错误所在行🪶\r\n结尾"
    try source.write(to: file, atomically: true, encoding: .utf8)
    let service = DeploymentSourceFileService()
    let profile = SiteProfile(name: "Source", localRepositoryRootPath: root.path)
    for path in ["./文章.md", file.path] {
      let document = try service.open(profile: profile, entry: sourceEntry(path, line: 2))
      XCTAssertEqual(document.repositoryPath, "文章.md")
      XCTAssertEqual(document.text, source)
      XCTAssertEqual(document.lineNumber, 2)
      XCTAssertEqual((source as NSString).substring(with: document.selectionRange), "错误所在行🪶")
      XCTAssertFalse(document.didClampLine)
    }
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
  }

  func testSourcePreviewAcceptsConfiguredSystemPathAliasWithoutFollowingLinks() throws {
    let root = try makeSourcePreviewRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let canonicalPath = root.standardizedFileURL.path
    guard canonicalPath.hasPrefix("/tmp/") || canonicalPath.hasPrefix("/var/") else {
      throw XCTSkip("This fixture requires a macOS system temporary-directory alias")
    }
    let configuredPath = "/private" + canonicalPath
    guard FileManager.default.fileExists(atPath: configuredPath) else {
      throw XCTSkip("The macOS system temporary-directory alias is unavailable")
    }
    let file = root.appendingPathComponent("article.md")
    try "original".write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("linked.md"), withDestinationURL: file)
    let profile = SiteProfile(name: "Alias", localRepositoryRootPath: configuredPath)
    let service = DeploymentSourceFileService()

    let document = try service.open(
      profile: profile, entry: sourceEntry(configuredPath + "/article.md"))
    XCTAssertEqual(document.repositoryPath, "article.md")
    XCTAssertEqual(document.text, "original")
    XCTAssertThrowsError(
      try service.open(profile: profile, entry: sourceEntry(configuredPath + "/linked.md")))
    XCTAssertThrowsError(
      try service.open(profile: profile, entry: sourceEntry(configuredPath + "/../article.md")))
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "original")
  }

  func testSourcePreviewLineBoundsIncludeEmptyTrailingLine() {
    let cases: [(String, Int?, Int, String, Bool)] = [
      ("", 8, 1, "", true), ("one", nil, 1, "one", false),
      ("one", 99, 1, "one", true), ("one\n", 2, 2, "", false),
      ("one\r\n", 99, 2, "", true), ("\n\n", 2, 2, "", false),
      ("one\nlast", 99, 2, "last", true),
    ]
    for (source, requested, line, selected, clamped) in cases {
      let result = DeploymentSourceFileService.lineSelection(in: source, requestedLine: requested)
      XCTAssertEqual(result.line, line)
      XCTAssertEqual((source as NSString).substring(with: result.range), selected)
      XCTAssertEqual(result.wasClamped, clamped)
    }
  }

  func testSourcePreviewRejectsUntrustedPathsBeforeReading() throws {
    let root = try makeSourcePreviewRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let service = DeploymentSourceFileService()
    let unsafePaths = [
      "../outside.md", "content/../outside.md", "/other/root/article.md",
      root.path + "-other/article.md", "https://example.com/article.md", "file:///tmp/article.md",
      "content\\article.md", "content//article.md", "content/./article.md", ".git/config.json",
      ".env.json", "content/hidden\u{0001}.md",
    ]
    for path in unsafePaths {
      XCTAssertThrowsError(try service.repositoryPath(path, root: root), path)
    }
    XCTAssertThrowsError(try service.repositoryPath(nil, root: root))
    XCTAssertThrowsError(try service.repositoryPath("asset.png", root: root))
    XCTAssertEqual(
      try service.repositoryPath(".github/workflows/build.yml", root: root),
      ".github/workflows/build.yml")
  }

  func testSourcePreviewRejectsSymlinksAndUnsupportedFileContents() throws {
    let root = try makeSourcePreviewRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appendingPathComponent("real.md")
    try "source".write(to: target, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("linked.md"), withDestinationURL: target)
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("linked-directory"), withDestinationURL: root)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("directory.md"), withIntermediateDirectories: false)
    try Data([0xFF, 0xFE]).write(to: root.appendingPathComponent("binary.md"))
    try "before\0after".write(
      to: root.appendingPathComponent("nul.md"), atomically: true, encoding: .utf8)
    try Data(repeating: 65, count: DeploymentSourceFileService.maximumByteCount + 1)
      .write(to: root.appendingPathComponent("large.md"))
    let profile = SiteProfile(name: "Source", localRepositoryRootPath: root.path)
    for path in [
      "linked.md", "linked-directory/real.md", "directory.md", "binary.md", "nul.md", "large.md",
      "missing.md",
    ] {
      XCTAssertThrowsError(
        try DeploymentSourceFileService().open(profile: profile, entry: sourceEntry(path)), path)
    }
  }

  func testSourcePreviewPathValidationPreservesUnicodeAndRejectsEmbeddedControls() throws {
    let root = URL(fileURLWithPath: "/synthetic/repository", isDirectory: true)
    let service = DeploymentSourceFileService()
    for path in ["content/article.md", "content/文章😀.mdx", ".github/workflows/build.yml"] {
      XCTAssertEqual(try service.repositoryPath(path, root: root), path)
      XCTAssertEqual(try service.repositoryPath(root.path + "/" + path, root: root), path)
    }
    let controls = ["\0", "\t", "\n", "\r", "\u{007F}", "\u{0085}", "\u{200B}", "\u{202E}"]
    let unsafePaths =
      controls.map { "content/hidden\($0).md" } + [
        "content/../文章.md", "../文章.md", "/synthetic/repository-other/文章.md",
      ]
    for path in unsafePaths {
      XCTAssertThrowsError(try service.repositoryPath(path, root: root), String(reflecting: path)) {
        XCTAssertEqual($0 as? DeploymentSourceFileError, .unsafePath)
      }
    }
  }

  private func makeSourcePreviewRepository() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("DeploymentSourceTests-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func sourceEntry(_ path: String, line: Int? = nil) -> DeploymentLogEntry {
    DeploymentLogEntry(
      level: .error, source: "test", message: "Build failed", filePath: path, line: line)
  }

  func testLegacySignalJSONDecodesWithoutLogExcerpt() throws {
    let id = UUID()
    let data = try JSONSerialization.data(withJSONObject: [
      "id": id.uuidString,
      "level": "failed",
      "title": "GitHub Actions",
      "message": "Build failed",
    ])

    let signal = try JSONDecoder().decode(DeploymentStatusSignal.self, from: data)

    XCTAssertEqual(signal.id, id)
    XCTAssertEqual(signal.level, .failed)
    XCTAssertTrue(signal.logExcerpt.isEmpty)
  }

  func testLogExcerptIsBoundedAndRedactedAtTheModelBoundary() {
    let entries = (0..<40).map { index in
      DeploymentLogEntry(
        level: .error,
        source: "provider",
        message: "Authorization: Bearer secret-\(index)"
      )
    }

    let signal = DeploymentStatusSignal(
      level: .failed,
      title: "Build",
      message: "Build failed",
      logExcerpt: entries
    )

    XCTAssertEqual(signal.logExcerpt.count, 32)
    XCTAssertTrue(signal.logExcerpt.allSatisfy { !$0.message.contains("secret-") })
    XCTAssertTrue(
      signal.logExcerpt.allSatisfy { !$0.message.localizedCaseInsensitiveContains("authorization") }
    )
  }

  func testFailedGitHubRunCollectsFailedStepAndCheckAnnotation() async throws {
    let transport = DeploymentLogTestTransport(responses: [
      deploymentLogResponse(
        json: #"{"status":"built","html_url":"https://owner.github.io/site/"}"#),
      deploymentLogResponse(
        json:
          #"{"workflow_runs":[{"id":123,"name":"Deploy Pages","status":"completed","conclusion":"failure","html_url":"https://github.com/owner/site/actions/runs/123"}]}"#
      ),
      deploymentLogResponse(
        json:
          #"{"jobs":[{"id":456,"name":"Build site","status":"completed","conclusion":"failure","check_run_url":"https://api.github.com/repos/owner/site/check-runs/789","steps":[{"number":1,"name":"Build SSG","status":"completed","conclusion":"failure"}]}]}"#
      ),
      deploymentLogResponse(
        json:
          #"[{"path":"content/posts/article.md","start_line":42,"start_column":3,"annotation_level":"failure","message":"SSG compile error: missing front matter"}]"#
      ),
      deploymentLogResponse(json: #"{"ok":true}"#),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.repositoryProvider = .github
    profile.repositoryBaseURL = "https://api.github.com"
    profile.repoOwner = "owner"
    profile.repoName = "site"
    profile.branch = "main"
    profile.deploymentProvider = .githubPages
    profile.deploymentSiteURL = "https://owner.github.io/site/"

    let snapshot = await service.check(profile: profile, token: "github-token")

    let signal = try XCTUnwrap(snapshot.signals.first(where: { $0.title == "Deploy Pages" }))
    XCTAssertEqual(signal.level, .failed)
    XCTAssertEqual(signal.logExcerpt.count, 2)
    XCTAssertTrue(
      signal.logExcerpt.contains(where: {
        $0.level == .error && $0.stepName == "Build SSG" && $0.message.contains("步骤 Build SSG")
      }))
    let annotation = try XCTUnwrap(signal.logExcerpt.first(where: { $0.filePath != nil }))
    XCTAssertEqual(annotation.filePath, "content/posts/article.md")
    XCTAssertEqual(annotation.line, 42)
    XCTAssertEqual(annotation.column, 3)
    XCTAssertTrue(annotation.message.contains("SSG compile error"))

    let requests = await transport.capturedRequests()
    XCTAssertEqual(
      requests.map { $0.url?.path },
      [
        "/repos/owner/site/pages",
        "/repos/owner/site/actions/runs",
        "/repos/owner/site/actions/runs/123/jobs",
        "/repos/owner/site/check-runs/789/annotations",
        "/site",
      ])
    XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer github-token")
    XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Authorization"), "Bearer github-token")
  }

  func testFailedVercelDeploymentParsesEventsAndRedactsCredentials() async throws {
    let transport = DeploymentLogTestTransport(responses: [
      deploymentLogResponse(
        json:
          #"{"deployments":[{"uid":"dpl_123","name":"personal-site","readyState":"ERROR","target":"preview","inspectorUrl":"https://vercel.com/team/personal-site/dpl_123","errorMessage":"Build failed","meta":{"githubCommitRef":"draft/preview-article","githubCommitSha":"abc123"}}]}"#
      ),
      deploymentLogResponse(
        json:
          #"[{"type":"stdout","payload":{"text":"starting build"}},{"type":"stderr","payload":{"text":"SSG failed at content/index.md:12:4"}},{"type":"fatal","message":"Authorization: Bearer very-secret-token"},{"type":"exit","payload":{"code":1}}]"#
      ),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .vercel
    profile.deploymentProjectID = "prj_123"
    profile.deploymentAccountID = "team_456"
    profile.branch = "main"

    let releaseRecord = ReleaseRecord(
      kind: .remoteDirectCommit,
      title: "Preview",
      summary: "Preview branch",
      branchName: "draft/preview-article",
      targetBranch: "main"
    )
    let snapshot = await service.check(
      profile: profile,
      releaseRecord: releaseRecord,
      token: "vercel-token"
    )

    let signal = try XCTUnwrap(snapshot.signals.first)
    XCTAssertEqual(snapshot.level, .failed)
    XCTAssertEqual(signal.level, .failed)
    XCTAssertEqual(signal.logExcerpt.count, 4)
    XCTAssertTrue(signal.logExcerpt.contains(where: { $0.message == "starting build" }))
    let compilerEntry = try XCTUnwrap(
      signal.logExcerpt.first(where: { $0.message.contains("SSG failed") }))
    XCTAssertEqual(compilerEntry.filePath, "content/index.md")
    XCTAssertEqual(compilerEntry.line, 12)
    XCTAssertEqual(compilerEntry.column, 4)
    let redactedEntry = try XCTUnwrap(
      signal.logExcerpt.first(where: { $0.source.contains("fatal") }))
    XCTAssertFalse(redactedEntry.message.contains("very-secret-token"))
    XCTAssertFalse(redactedEntry.message.localizedCaseInsensitiveContains("authorization"))
    XCTAssertTrue(snapshot.clipboardSummary.contains("SSG failed"))
    XCTAssertFalse(snapshot.clipboardSummary.contains("very-secret-token"))

    let requests = await transport.capturedRequests()
    XCTAssertEqual(requests.count, 2)
    XCTAssertEqual(requests[1].url?.path, "/v3/deployments/dpl_123/events")
    XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer vercel-token")
    let queryItems =
      URLComponents(url: try XCTUnwrap(requests[1].url), resolvingAgainstBaseURL: false)?.queryItems
      ?? []
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "direction", value: "backward")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "follow", value: "0")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "limit", value: "100")))
    XCTAssertTrue(queryItems.contains(URLQueryItem(name: "teamId", value: "team_456")))
    let deploymentQueryItems =
      URLComponents(
        url: try XCTUnwrap(requests[0].url),
        resolvingAgainstBaseURL: false
      )?.queryItems ?? []
    XCTAssertTrue(deploymentQueryItems.contains(URLQueryItem(name: "target", value: "preview")))
  }

  func testLogRequestFailurePreservesDeploymentStatus() async throws {
    let transport = DeploymentLogTestTransport(responses: [
      deploymentLogResponse(
        json:
          #"{"deployments":[{"uid":"dpl_failed","name":"personal-site","readyState":"ERROR","target":"production","errorMessage":"SSG failed"}]}"#
      ),
      deploymentLogResponse(statusCode: 503, json: #"{"error":"logs unavailable"}"#),
    ])
    let service = DeploymentStatusService(transport: transport)
    var profile = SiteProfile.defaultProfile
    profile.deploymentProvider = .vercel
    profile.deploymentProjectID = "prj_123"

    let snapshot = await service.check(profile: profile, token: "vercel-token")

    XCTAssertEqual(snapshot.level, .failed)
    XCTAssertEqual(snapshot.signals.first?.level, .failed)
    XCTAssertTrue(snapshot.signals.first?.logExcerpt.isEmpty == true)
    XCTAssertTrue(snapshot.signals.first?.message.contains("SSG failed") == true)
  }
}

private actor DeploymentLogTestTransport: RemoteRepositoryHTTPTransport {
  private var responses: [DeploymentLogTestResponse]
  private var requests: [URLRequest] = []

  init(responses: [DeploymentLogTestResponse]) {
    self.responses = responses
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    guard !responses.isEmpty else {
      throw DeploymentLogTestError.unexpectedRequest(request.url?.absoluteString ?? "")
    }
    let response = responses.removeFirst()
    guard let url = request.url,
      let httpResponse = HTTPURLResponse(
        url: url,
        statusCode: response.statusCode,
        httpVersion: nil,
        headerFields: nil
      )
    else {
      throw DeploymentLogTestError.invalidResponse
    }
    return (response.data, httpResponse)
  }

  func capturedRequests() -> [URLRequest] {
    requests
  }
}

private enum DeploymentLogTestError: Error {
  case unexpectedRequest(String)
  case invalidResponse
}

private struct DeploymentLogTestResponse {
  var statusCode: Int
  var data: Data
}

private func deploymentLogResponse(statusCode: Int = 200, json: String) -> DeploymentLogTestResponse
{
  DeploymentLogTestResponse(statusCode: statusCode, data: Data(json.utf8))
}
