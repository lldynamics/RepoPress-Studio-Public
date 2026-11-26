import Foundation
import Network
import XCTest
import os

@testable import PublishingPreviewCore
@testable import PublishingWorkbenchCore

#if canImport(Darwin)
  import Darwin
#endif

final class QuartzStaticPreviewRunnerTests: XCTestCase {
  private enum ProcessExitError: Error, CustomStringConvertible {
    case timedOut(String)

    var description: String {
      switch self {
      case .timedOut(let context): "Timed out waiting for \(context)"
      }
    }
  }

  private func waitForExit(_ process: Process, within timeout: Duration, context: String)
    async throws
  {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while process.isRunning {
      guard ContinuousClock.now < deadline else { throw ProcessExitError.timedOut(context) }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private func waitForSessionStop(
    _ session: QuartzStaticPreviewSession,
    within timeout: Duration,
    context: String
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while session.isRunning {
      guard ContinuousClock.now < deadline else { throw ProcessExitError.timedOut(context) }
      try await Task.sleep(for: .milliseconds(30))
    }
  }

  private func waitForSessionReady(
    _ session: QuartzStaticPreviewSession,
    within timeout: Duration,
    context: String
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !session.isReady {
      guard session.isRunning else {
        throw ProcessExitError.timedOut("\(context) (session exited early)")
      }
      guard ContinuousClock.now < deadline else { throw ProcessExitError.timedOut(context) }
      try await Task.sleep(for: .milliseconds(30))
    }
  }

  private static func pauseForCleanup() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(50)) {
        continuation.resume()
      }
    }
  }

  private static func waitForCleanupExit(_ process: Process, within timeout: Duration) async -> Bool
  {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while process.isRunning, ContinuousClock.now < deadline {
      await Self.pauseForCleanup()
    }
    return !process.isRunning
  }

  private static func cleanupOwnedProcess(_ process: Process) async {
    guard process.isRunning else { return }
    #if canImport(Darwin)
      _ = Darwin.kill(process.processIdentifier, SIGTERM)
    #else
      process.terminate()
    #endif
    if !(await Self.waitForCleanupExit(process, within: .seconds(2))) {
      #if canImport(Darwin)
        _ = Darwin.kill(process.processIdentifier, SIGKILL)
      #else
        process.terminate()
      #endif
      if !(await Self.waitForCleanupExit(process, within: .seconds(2))) {
        XCTFail("Owned Quartz test process remained alive after cleanup")
      }
    }
  }

  #if canImport(Darwin)
    private static func cleanupOwnedBuildGroup(buildPIDFile: URL, childPIDFile: URL) async {
      guard
        let buildPIDText = try? String(contentsOf: buildPIDFile, encoding: .utf8),
        let buildPID = Int32(buildPIDText.trimmingCharacters(in: .whitespacesAndNewlines)),
        buildPID > 0
      else { return }
      let childPID = (try? String(contentsOf: childPIDFile, encoding: .utf8)).flatMap {
        Int32($0.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      func groupIsOwned() -> Bool {
        Darwin.getpgid(buildPID) == buildPID
          || (childPID.map { Darwin.getpgid($0) == buildPID } ?? false)
      }
      guard groupIsOwned() else { return }
      _ = Darwin.kill(-buildPID, SIGTERM)
      let deadline = ContinuousClock.now.advanced(by: .seconds(2))
      while groupIsOwned(), ContinuousClock.now < deadline {
        await Self.pauseForCleanup()
      }
      if groupIsOwned() {
        _ = Darwin.kill(-buildPID, SIGKILL)
        let forcedDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while groupIsOwned(), ContinuousClock.now < forcedDeadline {
          await Self.pauseForCleanup()
        }
        if groupIsOwned() {
          XCTFail("Owned Quartz build process group remained alive after cleanup")
        }
      }
    }
  #endif

  func testBuildLogLimitStopsNoisyBuilder() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-log-limit-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try Data("export default {}".utf8).write(
      to: site.appendingPathComponent("quartz.config.ts")
    )
    try Data(
      """
      /bin/dd if=/dev/zero bs=1024 count=100 2>/dev/null | /usr/bin/tr '\\0' 'x'
      /bin/sleep 30
      """.utf8
    ).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))
    let capturedLog = OSAllocatedUnfairLock(initialState: "")
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()),
      probeToken: "log-test-token",
      temporaryRoot: base
    ) { chunk in
      capturedLog.withLock { $0 += chunk }
    }
    session.start()
    defer { session.stop() }
    try await waitForSessionStop(session, within: .seconds(5), context: "noisy builder log limit")
    let log = capturedLog.withLock { $0 }
    XCTAssertTrue(log.contains("exceeded its log limit"))
    XCTAssertLessThan(log.utf8.count, 80_000)
  }

  func testBuildTimeoutStopsStalledBuilder() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-timeout-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try Data("export default {}".utf8).write(
      to: site.appendingPathComponent("quartz.config.ts")
    )
    try Data("/bin/sleep 30\n".utf8).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))
    let capturedLog = OSAllocatedUnfairLock(initialState: "")
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()),
      probeToken: "timeout-test-token",
      temporaryRoot: base,
      buildTimeoutSeconds: 0.4
    ) { chunk in
      capturedLog.withLock { $0 += chunk }
    }
    session.start()
    defer { session.stop() }
    try await waitForSessionStop(session, within: .seconds(5), context: "stalled builder timeout")
    let log = capturedLog.withLock { $0 }
    XCTAssertTrue(log.contains("timed out"))
    let retained = try FileManager.default.contentsOfDirectory(atPath: base.path).filter {
      $0.hasPrefix("RepoPress-Quartz-Preview-")
    }
    XCTAssertTrue(retained.isEmpty)
  }

  func testSessionDeinitStopsServerAndRemovesTemporaryCopy() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-deinit-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try Data("export default {}".utf8).write(
      to: site.appendingPathComponent("quartz.config.ts")
    )
    try Data(
      """
      set -eu
      mkdir -p "$3"
      printf '%s' 'ready' > "$3/index.html"
      """.utf8
    ).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))

    let port = try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())
    var session: QuartzStaticPreviewSession? = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: port,
      probeToken: "deinit-test-token",
      temporaryRoot: base
    ) { _ in }
    session?.start()
    try await waitForSessionReady(
      try XCTUnwrap(session), within: .seconds(5), context: "deinit fixture readiness"
    )
    let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
    let (data, response) = try await URLSession.shared.data(from: url)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    XCTAssertEqual(String(decoding: data, as: UTF8.self), "ready")

    session = nil
    let retained = try FileManager.default.contentsOfDirectory(atPath: base.path).filter {
      $0.hasPrefix("RepoPress-Quartz-Preview-")
    }
    XCTAssertTrue(retained.isEmpty)
  }

  func testTemporaryDirectoryInsideRepositoryFailsBeforeCopy() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-nested-temp-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let capturedLog = OSAllocatedUnfairLock(initialState: "")
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()),
      probeToken: "nested-test-token",
      temporaryRoot: site
    ) { chunk in
      capturedLog.withLock { $0 += chunk }
    }
    session.start()
    defer { session.stop() }
    try await waitForSessionStop(
      session, within: .seconds(5), context: "nested temporary directory rejection"
    )
    let log = capturedLog.withLock { $0 }
    XCTAssertTrue(log.contains("temporary directory is inside the repository"))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: site.path), [])
  }

  func testStoppingBuildTerminatesItsChildProcess() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-child-preview-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try Data("export default {}".utf8).write(
      to: site.appendingPathComponent("quartz.config.ts")
    )
    try Data(
      """
      printf '%s' "$$" > "$BUILD_PID_FILE"
      /bin/sleep 30 &
      printf '%s' "$!" > "$CHILD_PID_FILE"
      wait
      """.utf8
    ).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))
    let buildPIDFile = base.appendingPathComponent("build.pid")
    let childPIDFile = base.appendingPathComponent("child.pid")
    let port = try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())
    var environment = LocalSitePreviewProcessService.launchEnvironment()
    environment["BUILD_PID_FILE"] = buildPIDFile.path
    environment["CHILD_PID_FILE"] = childPIDFile.path
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: port,
      probeToken: "child-test-token",
      baseEnvironment: environment,
      temporaryRoot: base
    ) { _ in }
    session.start()
    do {
      for _ in 0..<100 where !FileManager.default.fileExists(atPath: childPIDFile.path) {
        try await Task.sleep(for: .milliseconds(50))
      }
      let childPID = try XCTUnwrap(
        Int32(
          String(contentsOf: childPIDFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        )
      )
      session.stop()
      XCTAssertFalse(session.isRunning)
      #if canImport(Darwin)
        var childStillRunning = true
        for _ in 0..<100 {
          if Darwin.kill(childPID, 0) == -1, errno == ESRCH {
            childStillRunning = false
            break
          }
          try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(childStillRunning, "Quartz build child remained alive after stop")
      #endif
    } catch {
      session.stop()
      #if canImport(Darwin)
        await Self.cleanupOwnedBuildGroup(buildPIDFile: buildPIDFile, childPIDFile: childPIDFile)
      #endif
      throw error
    }
    #if canImport(Darwin)
      await Self.cleanupOwnedBuildGroup(buildPIDFile: buildPIDFile, childPIDFile: childPIDFile)
    #endif
  }

  func testEscapingRepositoryLinkStopsBeforeQuartzBuild() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-link-preview-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try Data("export default {}".utf8).write(
      to: site.appendingPathComponent("quartz.config.ts")
    )
    try Data("exit 1\n".utf8).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))
    try FileManager.default.createSymbolicLink(
      at: site.appendingPathComponent("outside"), withDestinationURL: base
    )

    let capturedLog = OSAllocatedUnfairLock(initialState: "")
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()),
      probeToken: "link-test-token",
      temporaryRoot: base
    ) { chunk in
      capturedLog.withLock { $0 += chunk }
    }
    session.start()
    defer { session.stop() }
    try await waitForSessionStop(session, within: .seconds(10), context: "escaping link rejection")
    let log = capturedLog.withLock { $0 }
    XCTAssertTrue(log.contains("escaping symbolic link"))
    XCTAssertFalse(log.contains(QuartzStaticPreviewRunner.readyLogLine))
  }

  func testStaticSnapshotServesLoopbackAndRemovesTemporaryCopy() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-static-preview-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    try Data("export default {}".utf8).write(
      to: site.appendingPathComponent("quartz.config.ts")
    )
    try Data(
      """
      set -eu
      out="$3"
      mkdir -p "$out/nested" "$out/section" "$out/empty"
      printf '%s' '<h1>Quartz fixture</h1>' > "$out/index.html"
      printf '%s' '<h1>Note</h1><link href="./site.css">' > "$out/note.html"
      printf '%s' 'body { color: green; }' > "$out/site.css"
      printf '%s' '<h1>Nested</h1><link href="../site.css">' > "$out/nested/article.html"
      printf '%s' 'encoded article' > "$out/nested/two words.html"
      printf '%s' 'directory index' > "$out/section/index.html"
      printf '%s' 'shadowed article' > "$out/section.html"
      printf '%s' 'must not shadow directory' > "$out/empty.html"
      ln -s "$out/note.html" "$out/alias.html"
      printf '%s\\n' 'content/note.md:4: fixture diagnostic'
      """.utf8
    ).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))
    defer { try? FileManager.default.removeItem(at: base) }

    let port = try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())
    let capturedLog = OSAllocatedUnfairLock(initialState: "")
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: port,
      probeToken: "ready-test-token",
      temporaryRoot: base
    ) { chunk in
      capturedLog.withLock { $0 += chunk }
    }
    session.start()
    defer { session.stop() }
    try await waitForSessionReady(
      session, within: .seconds(5), context: "static Quartz preview readiness"
    )
    let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
    let configuration = URLSessionConfiguration.ephemeral
    let urlSession = URLSession(
      configuration: configuration,
      delegate: QuartzPreviewNoRedirectDelegate(),
      delegateQueue: nil
    )
    defer { urlSession.invalidateAndCancel() }

    let (rootData, rootResponse) = try await urlSession.data(from: baseURL)
    XCTAssertEqual((rootResponse as? HTTPURLResponse)?.statusCode, 200)
    XCTAssertEqual(String(decoding: rootData, as: UTF8.self), "<h1>Quartz fixture</h1>")

    let successfulPaths = [
      ("note", "<h1>Note</h1><link href=\"./site.css\">"),
      ("note.html", "<h1>Note</h1><link href=\"./site.css\">"),
      ("note?version=1", "<h1>Note</h1><link href=\"./site.css\">"),
      ("nested/article", "<h1>Nested</h1><link href=\"../site.css\">"),
      ("nested/two%20words", "encoded article"),
      ("section/", "directory index"),
      ("alias", "<h1>Note</h1><link href=\"./site.css\">"),
      ("site.css", "body { color: green; }"),
    ]
    for (path, body) in successfulPaths {
      var request = URLRequest(url: try XCTUnwrap(URL(string: path, relativeTo: baseURL)))
      request.timeoutInterval = 2
      let (data, response) = try await urlSession.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, path)
      XCTAssertEqual(String(decoding: data, as: UTF8.self), body, path)
      request.httpMethod = "HEAD"
      let (headData, headResponse) = try await urlSession.data(for: request)
      XCTAssertEqual((headResponse as? HTTPURLResponse)?.statusCode, 200, path)
      XCTAssertTrue(headData.isEmpty, path)
      XCTAssertEqual(
        (headResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length"),
        String(body.utf8.count), path
      )
    }
    for (path, location) in [
      ("note/?version=1", "/note?version=1"),
      ("nested/article/", "/nested/article"),
      ("nested/two%20words/", "/nested/two%20words"),
      ("section?version=1", "/section/?version=1"),
    ] {
      for method in ["GET", "HEAD"] {
        var request = URLRequest(url: try XCTUnwrap(URL(string: path, relativeTo: baseURL)))
        request.httpMethod = method
        request.timeoutInterval = 2
        let (data, response) = try await urlSession.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 301, path)
        XCTAssertEqual(
          (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), location, path)
        XCTAssertTrue(data.isEmpty, path)
      }
    }
    for (path, status) in [
      ("missing", 404), ("empty/", 403), ("empty", 301), ("site.css/", 404),
      ("%2e%2e/note.html", 400), ("nested/%2e%2e/note.html", 400),
      ("%5cnote", 400), ("%00note", 400), ("%2fexample.invalid/note/", 400),
    ] {
      let requestURL = try XCTUnwrap(URL(string: path, relativeTo: baseURL))
      var request = URLRequest(url: requestURL)
      request.timeoutInterval = 2
      let (_, response) = try await urlSession.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status, path)
      if status != 301 {
        XCTAssertNil((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), path)
      }
    }
    var postRequest = URLRequest(url: baseURL)
    postRequest.httpMethod = "POST"
    postRequest.timeoutInterval = 2
    let (_, postResponse) = try await urlSession.data(for: postRequest)
    XCTAssertEqual((postResponse as? HTTPURLResponse)?.statusCode, 405)

    let probeURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/.__repopress_quartz_probe"))
    var probeRequest = URLRequest(url: probeURL)
    probeRequest.timeoutInterval = 2.0
    let (_, probeResponse) = try await urlSession.data(for: probeRequest)
    XCTAssertEqual(
      (probeResponse as? HTTPURLResponse)?.value(
        forHTTPHeaderField: "X-RepoPress-Quartz-Preview"),
      "ready-test-token"
    )
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: site.appendingPathComponent("public").path)
    )

    session.stop()
    XCTAssertFalse(session.isRunning)
    let log = capturedLog.withLock { $0 }
    XCTAssertTrue(log.contains("content/note.md:4: fixture diagnostic"))
    let retained = try FileManager.default.contentsOfDirectory(atPath: base.path).filter {
      $0.hasPrefix("RepoPress-Quartz-Preview-")
    }
    XCTAssertTrue(retained.isEmpty)
  }

  func testEscapingGeneratedLinkFailsBeforeServingSnapshot() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-output-link-test-\(UUID().uuidString)", isDirectory: true
    )
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try Data("export default {}".utf8).write(to: site.appendingPathComponent("quartz.config.ts"))
    try Data(
      """
      set -eu
      out="$3"
      mkdir -p "$out"
      printf '%s' 'root' > "$out/index.html"
      printf '%s' 'outside snapshot' > "$out/../secret.html"
      ln -s "$out/../secret.html" "$out/escape.html"
      """.utf8
    ).write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))

    let capturedLog = OSAllocatedUnfairLock(initialState: "")
    let session = QuartzStaticPreviewSession(
      sourceRootPath: site.path,
      nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()),
      probeToken: "output-link-test-token",
      temporaryRoot: base
    ) { chunk in
      capturedLog.withLock { $0 += chunk }
    }
    session.start()
    defer { session.stop() }
    try await waitForSessionStop(session, within: .seconds(5), context: "generated link rejection")
    let log = capturedLog.withLock { $0 }
    XCTAssertTrue(log.contains("escaping symbolic link"))
    XCTAssertFalse(log.contains(QuartzStaticPreviewRunner.readyLogLine))
    let retained = try FileManager.default.contentsOfDirectory(atPath: base.path).filter {
      $0.hasPrefix("RepoPress-Quartz-Preview-")
    }
    XCTAssertTrue(retained.isEmpty)
  }

  func testCancelledCleanupReapsTermIgnoringFixtureAfterTimeout() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-cleanup-test-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let readyFile = base.appendingPathComponent("ready")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c",
      "trap '' TERM; printf '%s' 'ready' > \"$1\"; exec /bin/sleep 30",
      "fixture",
      readyFile.path,
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    do {
      for _ in 0..<100 where !FileManager.default.fileExists(atPath: readyFile.path) {
        try await Task.sleep(for: .milliseconds(50))
      }
      guard FileManager.default.fileExists(atPath: readyFile.path) else {
        throw ProcessExitError.timedOut("TERM-ignoring fixture startup")
      }
      var timedOut = false
      do {
        try await waitForExit(process, within: .milliseconds(200), context: "TERM-ignoring fixture")
      } catch ProcessExitError.timedOut {
        timedOut = true
      }
      XCTAssertTrue(timedOut, "The live fixture must report a timeout before cleanup")

      withUnsafeCurrentTask { $0?.cancel() }
      await Self.cleanupOwnedProcess(process)
      XCTAssertFalse(process.isRunning, "Cancelled cleanup left the owned fixture alive")
    } catch {
      await Self.cleanupOwnedProcess(process)
      throw error
    }
  }

  func testStagingEnforcesAllCopyLimitsNonRegularFilesAndPermissions() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-staging-limits-\(UUID().uuidString)", isDirectory: true
    )
    let source = base.appendingPathComponent("src", isDirectory: true)
    let nested = source.appendingPathComponent("nested", isDirectory: true)
    let workspace = base.appendingPathComponent("ws", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let fileA = source.appendingPathComponent("a.txt")
    let fileB = source.appendingPathComponent("b.txt")
    try Data("123456".utf8).write(to: fileA)
    try Data("abcdef".utf8).write(to: fileB)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileA.path)
      try? FileManager.default.removeItem(at: base)
    }

    XCTAssertTrue(
      QuartzStaticPreviewStaging.copyIOError("io-failure").localizedDescription
        .contains("io-failure"))

    // 1. Timeout exceeded.
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: source, to: workspace.appendingPathComponent("t1"), workspace: workspace,
        timeoutSeconds: -1, checkNotStopped: {})
    )
    // 2. Directory count limit.
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: source, to: workspace.appendingPathComponent("t2"), workspace: workspace,
        timeoutSeconds: 10, limits: .init(maximumDirectoryCount: 1), checkNotStopped: {})
    )
    // 3. Entry count limit.
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: source, to: workspace.appendingPathComponent("t3"), workspace: workspace,
        timeoutSeconds: 10, limits: .init(maximumEntryCount: 1), checkNotStopped: {})
    )
    // 4. File / byte size limit.
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: source, to: workspace.appendingPathComponent("t4"), workspace: workspace,
        timeoutSeconds: 10, limits: .init(maximumCopiedBytes: 4), checkNotStopped: {})
    )
    // 5. Disk headroom exhaustion.
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: source, to: workspace.appendingPathComponent("t5"), workspace: workspace,
        timeoutSeconds: 10,
        limits: .init(minimumFreeDiskBytes: Int64.max / 2, diskCheckChunkBytes: 0),
        checkNotStopped: {})
    )
    // 6. Unreadable source file (open failure).
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileA.path)
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: source, to: workspace.appendingPathComponent("t6"), workspace: workspace,
        timeoutSeconds: 10, checkNotStopped: {})
    )
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileA.path)

    // 7. copyRegularFile directly rejects directory (fstat S_IFREG) and existing destination (O_EXCL).
    var buf = [UInt8](repeating: 0, count: 1024)
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRegularFile(
        from: nested, to: workspace.appendingPathComponent("dir-out"), buffer: &buf,
        checkBudget: {})
    )
    let existingDest = workspace.appendingPathComponent("existing.txt")
    try Data("x".utf8).write(to: existingDest)
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRegularFile(
        from: fileA, to: existingDest, buffer: &buf, checkBudget: {})
    )

    // 8. Named pipe (FIFO) in source directory triggers non-regular file rejection.
    let fifoSource = base.appendingPathComponent("fifo-src", isDirectory: true)
    try FileManager.default.createDirectory(at: fifoSource, withIntermediateDirectories: true)
    let fifoPath = fifoSource.appendingPathComponent("pipe.fifo").path
    XCTAssertEqual(Darwin.mkfifo(fifoPath, 0o600), 0)
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRepository(
        from: fifoSource, to: workspace.appendingPathComponent("t8"), workspace: workspace,
        timeoutSeconds: 10, checkNotStopped: {})
    )

    // 9. copyRegularFile enforces maximumBytes during read loop.
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.copyRegularFile(
        from: fileA, to: workspace.appendingPathComponent("over-max.txt"),
        buffer: &buf, maximumBytes: 4, checkBudget: {})
    )
  }

  func testStagingRejectsDanglingAndCyclicSymlinksWhileAllowingContainedDanglingLink() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-dangling-links-\(UUID().uuidString)", isDirectory: true
    )
    let root = base.appendingPathComponent("staged", isDirectory: true)
    let nested = root.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }

    // Dangling link whose target remains inside staged root is allowed.
    try FileManager.default.createSymbolicLink(
      atPath: nested.appendingPathComponent("contained-dangling").path,
      withDestinationPath: "./future-note.html"
    )
    XCTAssertNoThrow(
      try QuartzStaticPreviewStaging.rejectEscapingLinks(in: root, checkNotStopped: {})
    )

    // Dangling absolute link pointing outside root must be rejected.
    let absEscape = root.appendingPathComponent("abs-escape")
    try FileManager.default.createSymbolicLink(
      atPath: absEscape.path,
      withDestinationPath: base.appendingPathComponent("nonexistent-outside.html").path
    )
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.rejectEscapingLinks(in: root, checkNotStopped: {})
    ) { error in
      guard case QuartzStaticPreviewError.escapingSymbolicLink = error else {
        return XCTFail("Expected escapingSymbolicLink for absolute dangling link, got \(error)")
      }
    }
    try FileManager.default.removeItem(at: absEscape)

    // Dangling relative link escaping staged root must be rejected.
    let relEscape = nested.appendingPathComponent("rel-escape")
    try FileManager.default.createSymbolicLink(
      atPath: relEscape.path,
      withDestinationPath: "../../outside-nonexistent.html"
    )
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.rejectEscapingLinks(in: root, checkNotStopped: {})
    ) { error in
      guard case QuartzStaticPreviewError.escapingSymbolicLink = error else {
        return XCTFail("Expected escapingSymbolicLink for relative dangling link, got \(error)")
      }
    }
    try FileManager.default.removeItem(at: relEscape)

    // Symlink cycle exceeding hop budget must be rejected.
    let cycleA = root.appendingPathComponent("cycle-a")
    let cycleB = root.appendingPathComponent("cycle-b")
    try FileManager.default.createSymbolicLink(atPath: cycleA.path, withDestinationPath: "cycle-b")
    try FileManager.default.createSymbolicLink(atPath: cycleB.path, withDestinationPath: "cycle-a")
    XCTAssertThrowsError(
      try QuartzStaticPreviewStaging.rejectEscapingLinks(in: root, checkNotStopped: {})
    ) { error in
      guard case QuartzStaticPreviewError.escapingSymbolicLink = error else {
        return XCTFail("Expected escapingSymbolicLink for symlink cycle, got \(error)")
      }
    }
  }

  func testRunnerCleanupInvalidInputsSpawnFailurePipeCloseAndMissingIndex() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-runner-edges-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let lockedParent = base.appendingPathComponent("locked", isDirectory: true)
    try FileManager.default.createDirectory(at: lockedParent, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: lockedParent.path)
      try? FileManager.default.removeItem(at: base)
    }

    // 1. removeTemporaryDirectories: missing root, removable dir, symlink skipped, locked dir logged.
    QuartzStaticPreviewRunner.removeTemporaryDirectories(
      processIdentifier: 99_999, temporaryRoot: base.appendingPathComponent("does-not-exist"))
    let matchDir = base.appendingPathComponent(
      "RepoPress-Quartz-Preview-88888-a", isDirectory: true)
    let matchLink = base.appendingPathComponent("RepoPress-Quartz-Preview-88888-link")
    let keepDir = base.appendingPathComponent("unrelated", isDirectory: true)
    try FileManager.default.createDirectory(at: matchDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: keepDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: matchLink, withDestinationURL: keepDir)
    QuartzStaticPreviewRunner.removeTemporaryDirectories(
      processIdentifier: 88_888, temporaryRoot: base)
    XCTAssertFalse(FileManager.default.fileExists(atPath: matchDir.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: keepDir.path))
    XCTAssertTrue(
      (try? FileManager.default.destinationOfSymbolicLink(atPath: matchLink.path)) != nil)

    let lockedMatch = lockedParent.appendingPathComponent(
      "RepoPress-Quartz-Preview-77777-locked", isDirectory: true)
    try FileManager.default.createDirectory(at: lockedMatch, withIntermediateDirectories: true)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o555], ofItemAtPath: lockedParent.path)
    QuartzStaticPreviewRunner.removeTemporaryDirectories(
      processIdentifier: 77_777, temporaryRoot: lockedParent)
    QuartzStaticPreviewSession.removeWorkspaceDirectory(lockedMatch)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: lockedParent.path)

    // 2. Invalid port / missing source / missing quartz.config.ts.
    let portLog = OSAllocatedUnfairLock(initialState: "")
    let badPortSession = QuartzStaticPreviewSession(
      sourceRootPath: base.path, nodeExecutablePath: "/bin/sh", port: 0, probeToken: "tok",
      temporaryRoot: base
    ) { chunk in portLog.withLock { $0 += chunk } }
    badPortSession.start()
    try await waitForSessionStop(badPortSession, within: .seconds(3), context: "bad port")
    XCTAssertTrue(portLog.withLock { $0 }.contains("Invalid Quartz preview inputs"))

    let missingSrcLog = OSAllocatedUnfairLock(initialState: "")
    let missingSrcSession = QuartzStaticPreviewSession(
      sourceRootPath: base.appendingPathComponent("nope").path, nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()), probeToken: "tok",
      temporaryRoot: base
    ) { chunk in missingSrcLog.withLock { $0 += chunk } }
    missingSrcSession.start()
    try await waitForSessionStop(missingSrcSession, within: .seconds(3), context: "missing source")
    XCTAssertTrue(missingSrcLog.withLock { $0 }.contains("Invalid Quartz preview inputs"))

    let emptySite = base.appendingPathComponent("empty-site", isDirectory: true)
    try FileManager.default.createDirectory(at: emptySite, withIntermediateDirectories: true)
    let noConfigLog = OSAllocatedUnfairLock(initialState: "")
    let noConfigSession = QuartzStaticPreviewSession(
      sourceRootPath: emptySite.path, nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()), probeToken: "tok",
      temporaryRoot: base
    ) { chunk in noConfigLog.withLock { $0 += chunk } }
    noConfigSession.start()
    try await waitForSessionStop(noConfigSession, within: .seconds(3), context: "missing config")
    XCTAssertTrue(noConfigLog.withLock { $0 }.contains("unavailable"))

    // 3. Spawn failure (invalid empty executable -> ENOEXEC).
    let site = base.appendingPathComponent("site", isDirectory: true)
    let quartz = site.appendingPathComponent("quartz", isDirectory: true)
    try FileManager.default.createDirectory(at: quartz, withIntermediateDirectories: true)
    try Data("export default {}".utf8).write(to: site.appendingPathComponent("quartz.config.ts"))
    try Data("exec >/dev/null 2>&1\nsleep 0.08\nexit 0\n".utf8)
      .write(to: quartz.appendingPathComponent("bootstrap-cli.mjs"))
    let badBinary = base.appendingPathComponent("bad-node")
    try Data().write(to: badBinary)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: badBinary.path)

    let spawnFailLog = OSAllocatedUnfairLock(initialState: "")
    let spawnFailSession = QuartzStaticPreviewSession(
      sourceRootPath: site.path, nodeExecutablePath: badBinary.path,
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()), probeToken: "tok",
      temporaryRoot: base
    ) { chunk in spawnFailLog.withLock { $0 += chunk } }
    spawnFailSession.start()
    try await waitForSessionStop(spawnFailSession, within: .seconds(3), context: "spawn failure")
    XCTAssertTrue(spawnFailLog.withLock { $0 }.contains("failed to spawn"))

    // 4. Builder closes pipe early while running (hits pipeClosed sleep) and exits without index.html.
    let noIndexLog = OSAllocatedUnfairLock(initialState: "")
    let noIndexSession = QuartzStaticPreviewSession(
      sourceRootPath: site.path, nodeExecutablePath: "/bin/sh",
      port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort()), probeToken: "tok",
      temporaryRoot: base
    ) { chunk in noIndexLog.withLock { $0 += chunk } }
    noIndexSession.start()
    try await waitForSessionStop(noIndexSession, within: .seconds(5), context: "missing index.html")
    XCTAssertTrue(noIndexLog.withLock { $0 }.contains("no index.html"))
  }

  func testLoopbackHTTPServerEdgeResponsesTimeoutsAndStartupFailures() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quartz-http-edges-\(UUID().uuidString)", isDirectory: true
    )
    let publicRoot = base.appendingPathComponent("public", isDirectory: true)
    let subDir = publicRoot.appendingPathComponent("sub", isDirectory: true)
    let outsideSecret = base.appendingPathComponent("secret.html")
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    try Data("secret".utf8).write(to: outsideSecret)
    let pngFile = publicRoot.appendingPathComponent("photo.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pngFile)
    let unreadableFile = publicRoot.appendingPathComponent("locked.txt")
    try Data("nope".utf8).write(to: unreadableFile)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: unreadableFile.path)
    let fifoURL = publicRoot.appendingPathComponent("stream.fifo")
    XCTAssertEqual(Darwin.mkfifo(fifoURL.path, 0o600), 0)
    try FileManager.default.createSymbolicLink(
      at: publicRoot.appendingPathComponent("escape.html"), withDestinationURL: outsideSecret)
    try FileManager.default.createSymbolicLink(
      at: subDir.appendingPathComponent("index.html"), withDestinationURL: outsideSecret)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: unreadableFile.path)
      try? FileManager.default.removeItem(at: base)
    }

    // 1. Direct buildResponse checks: UTType MIME (.png), escaping symlinks, unreadable & FIFO -> 404.
    let pngResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /photo.png HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: publicRoot, probeToken: "tok"),
      as: UTF8.self
    )
    XCTAssertTrue(pngResponse.contains("200 OK"))
    XCTAssertTrue(pngResponse.contains("Content-Type: image/png"))

    let escapeResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /escape.html HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: publicRoot, probeToken: "tok"),
      as: UTF8.self
    )
    XCTAssertTrue(escapeResponse.hasPrefix("HTTP/1.1 400"))

    let indexEscapeResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /sub/ HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: publicRoot, probeToken: "tok"),
      as: UTF8.self
    )
    XCTAssertTrue(indexEscapeResponse.hasPrefix("HTTP/1.1 404"))

    let unreadableResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /locked.txt HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: publicRoot, probeToken: "tok"),
      as: UTF8.self
    )
    XCTAssertTrue(unreadableResponse.hasPrefix("HTTP/1.1 404"))

    let fifoResponse = String(
      decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
        headerData: Data("GET /stream.fifo HTTP/1.1\r\nHost: 127.0.0.1".utf8),
        publicRoot: publicRoot, probeToken: "tok"),
      as: UTF8.self
    )
    XCTAssertTrue(fifoResponse.hasPrefix("HTTP/1.1 404"))

    // 2. Invalid port, pre-stopped start, accept-after-stop, startup timeout, and port collision.
    let invalidPortServer = QuartzLoopbackStaticHTTPServer(
      publicRoot: publicRoot, probeToken: "tok")
    XCTAssertThrowsError(try invalidPortServer.start(port: 0))

    let preStoppedServer = QuartzLoopbackStaticHTTPServer(publicRoot: publicRoot, probeToken: "tok")
    preStoppedServer.stop()
    XCTAssertThrowsError(
      try preStoppedServer.start(
        port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())))
    preStoppedServer.accept(NWConnection(host: .ipv4(.loopback), port: 1, using: .tcp))

    let timeoutServer = QuartzLoopbackStaticHTTPServer(
      publicRoot: publicRoot, probeToken: "tok", startupTimeout: 0)
    XCTAssertThrowsError(
      try timeoutServer.start(
        port: try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())))

    let port = try XCTUnwrap(LocalSitePreviewPortAllocator.allocateDynamicPort())
    let server = QuartzLoopbackStaticHTTPServer(
      publicRoot: publicRoot, probeToken: "edge-token",
      connectionIdleTimeout: 0.15, peerCloseTimeout: 0.15
    )
    try server.start(port: port)
    defer { server.stop() }

    let collidingServer = QuartzLoopbackStaticHTTPServer(publicRoot: publicRoot, probeToken: "tok")
    XCTAssertThrowsError(try collidingServer.start(port: port))

    // 3. Raw loopback TCP socket tests:
    //    (a) immediate EOF (empty buffer)
    let emptyFD = try connectLoopback(port: port)
    Darwin.close(emptyFD)

    //    (b) incomplete header then half-close -> 400 Bad Request
    let partialFD = try connectLoopback(port: port)
    defer { Darwin.close(partialFD) }
    try writeAll(Data("GET /partial".utf8), to: partialFD)
    Darwin.shutdown(partialFD, SHUT_WR)
    let partialResponse = String(decoding: readAll(from: partialFD), as: UTF8.self)
    XCTAssertTrue(partialResponse.hasPrefix("HTTP/1.1 400"))

    //    (c) > 16 KiB header across multiple chunks -> 431 Request Header Fields Too Large
    let largeFD = try connectLoopback(port: port)
    defer { Darwin.close(largeFD) }
    let chunk = Data(("X-Pad: " + String(repeating: "a", count: 4_000) + "\r\n").utf8)
    for _ in 0..<5 { try writeAll(chunk, to: largeFD) }
    let largeResponse = String(decoding: readAll(from: largeFD), as: UTF8.self)
    XCTAssertTrue(largeResponse.hasPrefix("HTTP/1.1 431"))

    //    (d) idle connection closed by server after connectionIdleTimeout
    let idleFD = try connectLoopback(port: port)
    defer { Darwin.close(idleFD) }
    let idleRead = readAll(from: idleFD)
    XCTAssertTrue(idleRead.isEmpty)

    let largePayload = Data(repeating: 0x41, count: 150_000)
    let largeAsset = publicRoot.appendingPathComponent("large.txt")
    try largePayload.write(to: largeAsset)

    //    (e) valid request where client stays open past peerCloseTimeout -> server closes cleanly
    let lingerFD = try connectLoopback(port: port)
    defer { Darwin.close(lingerFD) }
    try writeAll(
      Data("GET /.__repopress_quartz_probe HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8),
      to: lingerFD)
    let lingerResponse = String(decoding: readAll(from: lingerFD), as: UTF8.self)
    XCTAssertTrue(lingerResponse.contains("X-RepoPress-Quartz-Preview: edge-token"))

    //    (f) streamed multi-chunk response (>128 KiB) + Host header & query validation
    let streamFD = try connectLoopback(port: port)
    defer { Darwin.close(streamFD) }
    try writeAll(
      Data("GET /large.txt HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n".utf8),
      to: streamFD)
    let streamRaw = readAll(from: streamFD)
    let separator = Data("\r\n\r\n".utf8)
    let sepRange = try XCTUnwrap(streamRaw.range(of: separator))
    let streamedBody = streamRaw.subdata(in: sepRange.upperBound..<streamRaw.endIndex)
    XCTAssertEqual(streamedBody, largePayload)

    for (rawHeader, expectedPrefix) in [
      ("GET /photo.png HTTP/1.1\r\nUser-Agent: test", "HTTP/1.1 400"),
      ("GET /photo.png HTTP/1.1\r\nMalformedHeaderLine", "HTTP/1.1 400"),
      ("GET /photo.png HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: localhost", "HTTP/1.1 400"),
      ("GET /photo.png HTTP/1.1\r\nHost: attacker.example", "HTTP/1.1 403"),
      ("GET /photo.png HTTP/1.1\r\nHost: [::1", "HTTP/1.1 403"),
      ("GET /photo.png HTTP/1.1\r\nHost: [::1]extra", "HTTP/1.1 403"),
      ("GET /photo.png HTTP/1.1\r\nHost: 127.0.0.1:0", "HTTP/1.1 403"),
      ("GET /photo.png HTTP/1.1\r\nHost: 127.0.0.1:abc", "HTTP/1.1 403"),
      ("GET /photo.png HTTP/1.1\r\nHost: 127.0.0.1:9999", "HTTP/1.1 403"),
      ("GET /photo.png?q=a\u{0007}b HTTP/1.1\r\nHost: 127.0.0.1:8080", "HTTP/1.1 400"),
      ("GET /photo.png HTTP/1.1\r\nHost: localhost:8080", "HTTP/1.1 200"),
      ("GET /photo.png HTTP/1.1\r\nHost: [::1]:8080", "HTTP/1.1 200"),
      ("GET /photo.png HTTP/1.1\r\nHost: [::1]", "HTTP/1.1 200"),
    ] {
      let responseText = String(
        decoding: QuartzLoopbackStaticHTTPServer.buildResponse(
          headerData: Data(rawHeader.utf8),
          publicRoot: publicRoot,
          probeToken: "tok",
          expectedPort: 8080
        ),
        as: UTF8.self
      )
      XCTAssertTrue(responseText.hasPrefix(expectedPrefix), rawHeader)
    }

    //    (g) slow-loris chunked request exceeding deadline closes connection
    let slowFD = try connectLoopback(port: port)
    defer { Darwin.close(slowFD) }
    try writeAll(Data("GET /photo.png HTTP/1.1\r\n".utf8), to: slowFD)
    try await Task.sleep(for: .milliseconds(250))
    XCTAssertTrue(readAll(from: slowFD).isEmpty)

    //    (h) client TCP RST mid-stream closes file descriptor and connection cleanly
    let hugeFile = publicRoot.appendingPathComponent("abort-stream.bin")
    try Data(repeating: 0x42, count: 8 * 1_024 * 1_024).write(to: hugeFile)
    let abortFD = try connectLoopback(port: port)
    var recvBuf = Int32(4_096)
    _ = Darwin.setsockopt(
      abortFD, SOL_SOCKET, SO_RCVBUF, &recvBuf, socklen_t(MemoryLayout<Int32>.size))
    var resetLinger = linger(l_onoff: 1, l_linger: 0)
    _ = Darwin.setsockopt(
      abortFD, SOL_SOCKET, SO_LINGER, &resetLinger, socklen_t(MemoryLayout<linger>.size))
    try writeAll(
      Data("GET /abort-stream.bin HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8),
      to: abortFD
    )
    var prefixBytes = [UInt8](repeating: 0, count: 64)
    let firstRead = Darwin.read(abortFD, &prefixBytes, prefixBytes.count)
    XCTAssertGreaterThan(firstRead, 0)
    Darwin.close(abortFD)
    try await Task.sleep(for: .milliseconds(100))

    let verifyFD = try connectLoopback(port: port)
    defer { Darwin.close(verifyFD) }
    try writeAll(
      Data("GET /.__repopress_quartz_probe HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8),
      to: verifyFD
    )
    let verifyResponse = String(decoding: readAll(from: verifyFD), as: UTF8.self)
    XCTAssertTrue(verifyResponse.contains("X-RepoPress-Quartz-Preview: edge-token"))
  }

  private func connectLoopback(port: Int) throws -> Int32 {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(fd, 0)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let result = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    if result != 0 {
      Darwin.close(fd)
      throw POSIXError(.ECONNREFUSED)
    }
    return fd
  }

  private func writeAll(_ data: Data, to fd: Int32) throws {
    try data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var written = 0
      while written < data.count {
        let count = Darwin.write(fd, base.advanced(by: written), data.count - written)
        if count <= 0 { throw POSIXError(.EPIPE) }
        written += count
      }
    }
  }

  private func readAll(from fd: Int32) -> Data {
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while true {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count <= 0 { break }
      result.append(buffer, count: count)
    }
    return result
  }
}

private final class QuartzPreviewNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
