import Darwin
import Foundation
import PublishingCoreSupport
import PublishingPreviewCore
import os

enum QuartzStaticPreviewError: LocalizedError, Sendable {
  case invalidInputs(String)
  case copyLimitExceeded(String)
  case escapingSymbolicLink(String)
  case buildFailed(String)
  case serverStartFailed(String)
  case cancelled

  var errorDescription: String? {
    switch self {
    case .invalidInputs(let message),
      .copyLimitExceeded(let message),
      .escapingSymbolicLink(let message),
      .buildFailed(let message),
      .serverStartFailed(let message):
      return message
    case .cancelled:
      return "Quartz preview stopped"
    }
  }
}

/// Runs a Quartz 4 build in a disposable copy, then serves only its generated
/// files on loopback via a native Swift HTTP server. Quartz's own `--serve`
/// opens a second WebSocket listener without a host-binding option, so the
/// preview never invokes it.
enum QuartzStaticPreviewRunner {
  static let readyLogLine = "Quartz static preview ready on 127.0.0.1"
  static let buildArguments = ["quartz/bootstrap-cli.mjs", "build", "--output", "<temporary>"]
  static let maximumDirectoryCount = 20_000
  static let maximumEntryCount = 200_000
  static let maximumFileCount = 200_000
  static let maximumCopiedBytes: Int64 = 2 * 1_024 * 1_024 * 1_024
  static let minimumFreeDiskBytes: Int64 = 512 * 1_024 * 1_024
  static let maximumBuildLogBytes = 65_536

  static func isValid(plan: LocalSitePreviewPlan) -> Bool {
    guard let port = plan.port,
      port > 0, port < 65_536,
      plan.siteKind == .quartz,
      plan.arguments == buildArguments,
      LocalSitePreviewProcessService.isTrustedExecutable(atPath: plan.executablePath)
    else { return false }
    return true
  }

  static func removeTemporaryDirectories(
    processIdentifier: Int32,
    temporaryRoot: URL = FileManager.default.temporaryDirectory
  ) {
    let manager = FileManager.default
    let root = temporaryRoot.standardizedFileURL.resolvingSymlinksInPath()
    let prefix = "RepoPress-Quartz-Preview-\(processIdentifier)-"
    let entries: [URL]
    do {
      entries = try manager.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
      )
    } catch { return }
    for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
      guard
        let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        values.isDirectory == true,
        values.isSymbolicLink != true,
        entry.deletingLastPathComponent().standardizedFileURL == root
      else { continue }
      do {
        try manager.removeItem(at: entry)
      } catch {
        NSLog(
          "RepoPress could not remove a Quartz preview temporary directory: %@",
          error.localizedDescription
        )
      }
    }
  }
}

/// Manages one bounded Quartz 4 copy-build-serve lifecycle without external Python.
final class QuartzStaticPreviewSession: Sendable {
  private struct State: Sendable {
    var isRunning = false
    var isReady = false
    var isStopped = false
    var workspaceURL: URL?
    var buildProcessID: pid_t?
    var server: QuartzLoopbackStaticHTTPServer?
  }

  private let sourceRootPath: String
  private let nodeExecutablePath: String
  private let port: Int
  private let probeToken: String
  private let baseEnvironment: [String: String]
  private let temporaryRoot: URL
  private let copyTimeoutSeconds: TimeInterval
  private let buildTimeoutSeconds: TimeInterval
  private let logHandler: @Sendable (String) -> Void
  private let workerQueue = DispatchQueue(
    label: "PersonalSitePublisherMac.QuartzStaticPreviewSession",
    qos: .userInitiated
  )
  private let lifecycleGroup = DispatchGroup()
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(
    sourceRootPath: String,
    nodeExecutablePath: String,
    port: Int,
    probeToken: String,
    baseEnvironment: [String: String] = LocalSitePreviewProcessService.launchEnvironment(),
    temporaryRoot: URL? = nil,
    copyTimeoutSeconds: TimeInterval = TimeInterval(
      LocalSitePreviewStartupBudget.quartzCopyTimeoutSeconds),
    buildTimeoutSeconds: TimeInterval = TimeInterval(
      LocalSitePreviewStartupBudget.quartzBuildTimeoutSeconds),
    logHandler: @escaping @Sendable (String) -> Void
  ) {
    self.sourceRootPath = sourceRootPath
    self.nodeExecutablePath = nodeExecutablePath
    self.port = port
    self.probeToken = probeToken
    self.baseEnvironment = baseEnvironment
    self.temporaryRoot =
      temporaryRoot
      ?? baseEnvironment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
      ?? FileManager.default.temporaryDirectory
    self.copyTimeoutSeconds = copyTimeoutSeconds
    self.buildTimeoutSeconds = buildTimeoutSeconds
    self.logHandler = logHandler
  }

  deinit {
    stop()
  }

  var isRunning: Bool {
    state.withLock { $0.isRunning }
  }

  var isReady: Bool {
    state.withLock { $0.isReady }
  }

  var activeProcessIdentifier: Int32? {
    state.withLock { $0.isRunning ? ProcessInfo.processInfo.processIdentifier : nil }
  }

  func start() {
    let shouldStart = state.withLock { current -> Bool in
      guard !current.isRunning, !current.isStopped else { return false }
      current.isRunning = true
      return true
    }
    guard shouldStart else { return }
    let group = lifecycleGroup
    group.enter()
    workerQueue.async { [weak self] in
      defer { group.leave() }
      self?.runLifecycle()
    }
  }

  func stop() {
    let server = state.withLock { current -> QuartzLoopbackStaticHTTPServer? in
      current.isStopped = true
      current.isRunning = false
      current.isReady = false
      if let pid = current.buildProcessID {
        _ = Darwin.kill(-pid, SIGTERM)
      }
      let server = current.server
      current.server = nil
      return server
    }
    server?.stop()
    let exited = lifecycleGroup.wait(timeout: .now() + .seconds(5)) == .success
    guard exited else { return }
    let workspace = state.withLock { current -> URL? in
      let url = current.workspaceURL
      current.workspaceURL = nil
      return url
    }
    if let workspace {
      Self.removeWorkspaceDirectory(workspace)
    }
  }

  private func checkNotStopped() throws {
    if state.withLock({ $0.isStopped }) {
      throw QuartzStaticPreviewError.cancelled
    }
  }

  private func runLifecycle() {
    do {
      try checkNotStopped()
      guard port > 0, port < 65_536, !probeToken.isEmpty else {
        throw QuartzStaticPreviewError.invalidInputs("Invalid Quartz preview inputs")
      }
      let sourceURL = URL(fileURLWithPath: sourceRootPath, isDirectory: true)
        .standardizedFileURL.resolvingSymlinksInPath()
      var sourceIsDir: ObjCBool = false
      guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &sourceIsDir),
        sourceIsDir.boolValue,
        FileManager.default.isExecutableFile(atPath: nodeExecutablePath)
      else {
        throw QuartzStaticPreviewError.invalidInputs("Invalid Quartz preview inputs")
      }

      let workspace = try createWorkspaceDirectory(outside: sourceURL)
      let staged = workspace.appendingPathComponent("source", isDirectory: true)
      let publicDirectory = workspace.appendingPathComponent("public", isDirectory: true)
      try QuartzStaticPreviewStaging.copyRepository(
        from: sourceURL,
        to: staged,
        workspace: workspace,
        timeoutSeconds: copyTimeoutSeconds,
        checkNotStopped: checkNotStopped
      )
      try QuartzStaticPreviewStaging.rejectEscapingLinks(
        in: staged, checkNotStopped: checkNotStopped
      )

      guard
        QuartzStaticPreviewStaging.isRegularFile(staged.appendingPathComponent("quartz.config.ts")),
        QuartzStaticPreviewStaging.isRegularFile(
          staged.appendingPathComponent("quartz/bootstrap-cli.mjs")
        )
      else {
        throw QuartzStaticPreviewError.invalidInputs("Quartz 4 configuration or CLI is unavailable")
      }

      try runQuartzBuild(
        staged: staged,
        source: sourceURL,
        publicDirectory: publicDirectory,
        workspace: workspace
      )
      try QuartzStaticPreviewStaging.rejectEscapingLinks(
        in: publicDirectory, checkNotStopped: checkNotStopped
      )
      try checkNotStopped()

      let server = QuartzLoopbackStaticHTTPServer(
        publicRoot: publicDirectory,
        probeToken: probeToken
      )
      let installed = state.withLock { current -> Bool in
        guard !current.isStopped else { return false }
        current.server = server
        return true
      }
      guard installed else { throw QuartzStaticPreviewError.cancelled }
      try server.start(port: port)
      state.withLock { current in
        if !current.isStopped {
          current.isReady = true
        }
      }
      try checkNotStopped()
      logHandler(QuartzStaticPreviewRunner.readyLogLine + "\n")
    } catch QuartzStaticPreviewError.cancelled {
      cleanupAfterFailure()
    } catch {
      logHandler(error.localizedDescription + "\n")
      cleanupAfterFailure()
    }
  }

  private func cleanupAfterFailure() {
    let snapshot = state.withLock { current -> (QuartzLoopbackStaticHTTPServer?, URL?) in
      let result = (current.server, current.workspaceURL)
      current.server = nil
      current.workspaceURL = nil
      return result
    }
    snapshot.0?.stop()
    if let workspace = snapshot.1 {
      Self.removeWorkspaceDirectory(workspace)
    }
    state.withLock { current in
      current.isRunning = false
      current.isReady = false
    }
  }

  private func createWorkspaceDirectory(outside sourceURL: URL) throws -> URL {
    let resolvedTemp = temporaryRoot.standardizedFileURL.resolvingSymlinksInPath()
    if QuartzLoopbackStaticHTTPServer.isContained(resolvedTemp, within: sourceURL) {
      throw QuartzStaticPreviewError.invalidInputs(
        "Quartz preview temporary directory is inside the repository"
      )
    }
    try checkNotStopped()
    let directoryName =
      "RepoPress-Quartz-Preview-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)"
    let workspace = resolvedTemp.appendingPathComponent(directoryName, isDirectory: true)
    try FileManager.default.createDirectory(
      at: workspace,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let resolvedWorkspace = workspace.standardizedFileURL.resolvingSymlinksInPath()
    state.withLock { current in
      current.workspaceURL = resolvedWorkspace
    }
    try checkNotStopped()
    return resolvedWorkspace
  }

  private func runQuartzBuild(
    staged: URL,
    source: URL,
    publicDirectory: URL,
    workspace: URL
  ) throws {
    try checkNotStopped()
    let outputPipe = Pipe()
    defer {
      Self.closeHandle(outputPipe.fileHandleForReading)
      Self.closeHandle(outputPipe.fileHandleForWriting)
    }
    let readFD = outputPipe.fileHandleForReading.fileDescriptor
    guard POSIXProcessGroup.makeNonblocking(readFD) else { throw Self.pipeConfigureError }

    var environment = baseEnvironment
    environment["CI"] = "1"
    environment["HOME"] = workspace.path
    environment["TMPDIR"] = workspace.path
    environment["XDG_CACHE_HOME"] = workspace.appendingPathComponent("cache").path
    let writeFD = outputPipe.fileHandleForWriting.fileDescriptor
    let processID: pid_t
    do {
      processID = try POSIXProcessGroup.spawn(
        executablePath: nodeExecutablePath,
        arguments: ["quartz/bootstrap-cli.mjs", "build", "--output", publicDirectory.path],
        environment: environment,
        workingDirectoryPath: staged.path,
        standardOutputFD: writeFD,
        standardErrorFD: writeFD
      )
    } catch {
      throw QuartzStaticPreviewError.buildFailed("Quartz preview failed to spawn builder")
    }
    Self.closeHandle(outputPipe.fileHandleForWriting)

    let registered = state.withLock { current -> Bool in
      guard !current.isStopped else { return false }
      current.buildProcessID = processID
      return true
    }

    var outputBytes = Data()
    var exceededLogLimit = false
    var pipeClosed = false
    var timedOut = false
    var leaderExited = false
    let deadline = ProcessInfo.processInfo.systemUptime + buildTimeoutSeconds

    func collectPipeOutput() {
      guard !pipeClosed else { return }
      var buffer = [UInt8](repeating: 0, count: 8_192)
      for _ in 0..<32 {
        let count = Darwin.read(readFD, &buffer, buffer.count)
        if count == -1, errno == EINTR { continue }
        if count == 0 {
          pipeClosed = true
          return
        }
        guard count > 0 else { return }
        let remaining = max(0, QuartzStaticPreviewRunner.maximumBuildLogBytes - outputBytes.count)
        if remaining > 0 {
          outputBytes.append(buffer, count: min(count, remaining))
        }
        if count > remaining {
          exceededLogLimit = true
          return
        }
      }
    }

    if registered {
      while true {
        collectPipeOutput()
        if exceededLogLimit || state.withLock({ $0.isStopped }) { break }
        var info = siginfo_t()
        let result = Darwin.waitid(P_PID, id_t(processID), &info, WEXITED | WNOWAIT | WNOHANG)
        if result == 0, info.si_pid == processID {
          leaderExited = true
          break
        }
        if result == -1, errno != EINTR { break }
        if ProcessInfo.processInfo.systemUptime >= deadline {
          timedOut = true
          break
        }
        if pipeClosed {
          Thread.sleep(forTimeInterval: 0.01)
        } else {
          var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
          _ = Darwin.poll(&descriptor, 1, 20)
        }
      }
    }

    // Clear buildProcessID before reaping so concurrent stop() cannot signal a
    // reused PID; keep the leader unreaped until terminateAndReap finishes.
    state.withLock { current in
      if current.buildProcessID == processID {
        current.buildProcessID = nil
      }
    }
    let (waitResult, status) = POSIXProcessGroup.terminateAndReap(
      processID: processID,
      leaderAlreadyExited: leaderExited,
      gracePeriod: 1.5,
      onPoll: collectPipeOutput
    )
    collectPipeOutput()

    if !outputBytes.isEmpty {
      let text = String(decoding: outputBytes, as: UTF8.self)
        .replacingOccurrences(of: staged.path, with: source.path)
      logHandler(text.hasSuffix("\n") ? text : text + "\n")
    }

    try checkNotStopped()
    if timedOut {
      throw QuartzStaticPreviewError.buildFailed("Quartz preview build timed out")
    }
    if exceededLogLimit {
      throw QuartzStaticPreviewError.buildFailed("Quartz preview build exceeded its log limit")
    }
    let exitedNormally = waitResult == processID && (status & 0x7f) == 0
    let exitCode = (status >> 8) & 0xff
    var publicInfo = stat()
    let publicExists = Darwin.lstat(publicDirectory.path, &publicInfo) == 0
    let publicIsSymlink = publicExists && (publicInfo.st_mode & S_IFMT) == S_IFLNK
    guard exitedNormally,
      exitCode == 0,
      !publicIsSymlink,
      QuartzStaticPreviewStaging.isRegularFile(publicDirectory.appendingPathComponent("index.html"))
    else {
      throw QuartzStaticPreviewError.buildFailed(
        "Quartz preview build failed or produced no index.html"
      )
    }
  }

  private static let pipeConfigureError = QuartzStaticPreviewError.buildFailed(
    "Quartz preview could not configure build pipe"
  )

  private static func closeHandle(_ handle: FileHandle) {
    do { try handle.close() } catch {}
  }

  static func removeWorkspaceDirectory(_ url: URL) {
    do {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    } catch {
      NSLog(
        "RepoPress could not remove a Quartz preview temporary directory: %@",
        error.localizedDescription
      )
    }
  }
}
