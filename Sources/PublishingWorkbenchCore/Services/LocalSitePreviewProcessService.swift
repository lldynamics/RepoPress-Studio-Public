import Foundation
import PublishingCoreSupport
import PublishingPreviewCore
import os

#if canImport(Darwin)
  import Darwin
#endif

public final class LocalSitePreviewProcessService: Sendable {
  private struct RuntimeState: Sendable {
    var process: ManagedPOSIXProcessGroup?
    var quartzSession: QuartzStaticPreviewSession?
    var activePlan: LocalSitePreviewPlan?
    var startedAt: Date?
    var quartzProbeToken: String?
  }

  typealias ProcessLauncher =
    @Sendable (
      _ executablePath: String,
      _ arguments: [String],
      _ environment: [String: String],
      _ workingDirectoryPath: String,
      _ onOutput: @escaping @Sendable (Data) -> Void,
      _ onError: @escaping @Sendable (Data) -> Void
    ) throws -> ManagedPOSIXProcessGroup

  private let state = OSAllocatedUnfairLock(initialState: RuntimeState())
  private let logCollector = LocalSitePreviewLogCollector(maximumLineCount: 80)
  private let stopExecutor = LocalSitePreviewStopExecutor()
  private let trustStore: LocalSitePreviewTrustStore
  private let isPortAvailable: @Sendable (Int) -> Bool
  private let verifyAuthorized: (@Sendable (LocalSitePreviewExecutionIdentity) -> Bool)?
  private let processLauncher: ProcessLauncher

  public convenience init() {
    self.init(trustStore: LocalSitePreviewTrustStore())
  }

  init(
    trustStore: LocalSitePreviewTrustStore,
    isPortAvailable: @escaping @Sendable (Int) -> Bool = {
      LocalSitePreviewPortAllocator.isPortAvailable($0)
    },
    verifyAuthorized: (@Sendable (LocalSitePreviewExecutionIdentity) -> Bool)? = nil,
    processLauncher: @escaping ProcessLauncher = {
      executablePath, arguments, environment, workingDirectoryPath, onOutput, onError in
      try ManagedPOSIXProcessGroup.launch(
        executablePath: executablePath,
        arguments: arguments,
        environment: environment,
        workingDirectoryPath: workingDirectoryPath,
        onOutput: onOutput,
        onError: onError
      )
    }
  ) {
    self.trustStore = trustStore
    self.isPortAvailable = isPortAvailable
    self.verifyAuthorized = verifyAuthorized
    self.processLauncher = processLauncher
  }

  private static let systemTrustedToolDirectories = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/usr/sbin",
    "/sbin",
  ]

  private static let userTrustedToolDirectoryComponents = [
    [".fnm", "current", "bin"],
    [".local", "share", "fnm", "aliases", "default", "bin"],
    ["Library", "Application Support", "fnm", "aliases", "default", "bin"],
    [".asdf", "shims"],
    [".local", "share", "mise", "shims"],
    [".bun", "bin"],
    [".local", "share", "pnpm"],
    ["Library", "pnpm"],
    [".cargo", "bin"],
    [".volta", "bin"],
    [".rbenv", "shims"],
    ["go", "bin"],
    [".local", "bin"],
  ]

  static var trustedToolDirectories: [String] {
    let environment = ProcessInfo.processInfo.environment
    return trustedToolDirectories(
      homeDirectoryPath: environment["HOME"]
        ?? FileManager.default.homeDirectoryForCurrentUser.path,
      inheritedPATH: environment["PATH"]
    )
  }

  static func trustedToolDirectories(
    homeDirectoryPath: String,
    inheritedPATH: String? = nil,
    fileManager: FileManager = .default
  ) -> [String] {
    let homeURL = URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
      .standardizedFileURL
    let userDirectories = userTrustedToolDirectoryComponents.map { components in
      components.reduce(homeURL) { url, component in
        url.appendingPathComponent(component, isDirectory: true)
      }.path
    }
    let nvmDirectories = nvmToolDirectories(in: homeURL, fileManager: fileManager)
    let localNodeDirectories = localNodeToolDirectories(in: homeURL, fileManager: fileManager)
    let allowedDirectories =
      userDirectories + nvmDirectories + localNodeDirectories
      + systemTrustedToolDirectories
    let allowedDirectorySet = Set(allowedDirectories)
    let inheritedDirectories =
      inheritedPATH?
      .split(separator: ":")
      .map(String.init)
      .filter { allowedDirectorySet.contains($0) } ?? []
    return (inheritedDirectories + allowedDirectories).reduce(into: []) { result, directory in
      guard !result.contains(directory) else { return }
      result.append(directory)
    }
  }

  /// Official Node archives installed under ~/.local/opt, without broadening PATH to arbitrary opt tools.
  private static func localNodeToolDirectories(in homeURL: URL, fileManager: FileManager)
    -> [String]
  {
    #if arch(arm64)
      let architecture = "arm64"
    #else
      let architecture = "x64"
    #endif
    let localURL = homeURL.appendingPathComponent(".local", isDirectory: true)
    let optURL = localURL.appendingPathComponent("opt", isDirectory: true)
    guard isOwnedPrivateDirectory(localURL), isOwnedPrivateDirectory(optURL) else { return [] }
    let entries =
      (try? fileManager.contentsOfDirectory(
        at: optURL, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      )) ?? []
    return entries.filter { entry in
      let pattern = "^node-v[0-9]+\\.[0-9]+\\.[0-9]+-darwin-" + architecture + "$"
      guard entry.lastPathComponent.range(of: pattern, options: .regularExpression) != nil,
        isOwnedPrivateDirectory(entry)
      else { return false }
      return isOwnedPrivateDirectory(entry.appendingPathComponent("bin", isDirectory: true))
    }.sorted {
      $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending
    }.map {
      // Foundation may canonicalize /var to /private/var during enumeration.
      // Preserve the supplied home spelling used by the executable allowlist.
      optURL.appendingPathComponent($0.lastPathComponent, isDirectory: true)
        .appendingPathComponent("bin", isDirectory: true).path
    }
  }

  private static func isOwnedPrivateDirectory(_ url: URL) -> Bool {
    #if canImport(Darwin)
      var metadata = stat()
      guard url.path.withCString({ Darwin.lstat($0, &metadata) }) == 0 else { return false }
      return (metadata.st_mode & S_IFMT) == S_IFDIR
        && metadata.st_uid == getuid() && metadata.st_mode & 0o022 == 0
    #else
      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      return values?.isDirectory == true && values?.isSymbolicLink != true
    #endif
  }

  private static func nvmToolDirectories(
    in homeURL: URL,
    fileManager: FileManager
  ) -> [String] {
    let versionsURL =
      homeURL
      .appendingPathComponent(".nvm", isDirectory: true)
      .appendingPathComponent("versions", isDirectory: true)
      .appendingPathComponent("node", isDirectory: true)
    let versionURLs =
      (try? fileManager.contentsOfDirectory(
        at: versionsURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      )) ?? []
    return versionURLs.compactMap { versionURL -> URL? in
      let values = try? versionURL.resourceValues(forKeys: [
        .isDirectoryKey,
        .isSymbolicLinkKey,
      ])
      guard values?.isDirectory == true, values?.isSymbolicLink != true else { return nil }
      let binURL = versionURL.appendingPathComponent("bin", isDirectory: true)
      var isDirectory: ObjCBool = false
      guard fileManager.fileExists(atPath: binURL.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { return nil }
      return binURL
    }
    .sorted {
      $0.deletingLastPathComponent().lastPathComponent.compare(
        $1.deletingLastPathComponent().lastPathComponent,
        options: [.caseInsensitive, .numeric]
      ) == .orderedDescending
    }
    .map(\.path)
  }

  static func launchEnvironment(
    from baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    let allowedKeys = [
      "HOME",
      "LANG",
      "LC_ALL",
      "LC_CTYPE",
      "LOGNAME",
      "SHELL",
      "TMPDIR",
      "USER",
    ]
    var environment = baseEnvironment.filter { allowedKeys.contains($0.key) }
    let homeDirectoryPath =
      baseEnvironment["HOME"]
      ?? FileManager.default.homeDirectoryForCurrentUser.path
    environment["PATH"] = trustedToolDirectories(
      homeDirectoryPath: homeDirectoryPath,
      inheritedPATH: baseEnvironment["PATH"]
    ).joined(separator: ":")
    environment["NO_COLOR"] = "1"
    return environment
  }

  static func launchEnvironment(
    for plan: LocalSitePreviewPlan,
    from baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var environment = launchEnvironment(from: baseEnvironment)
    if plan.siteKind == .jinfang {
      environment["HOST"] = "127.0.0.1"
      environment["PORT"] = plan.port.map(String.init)
      // The reviewed argument list alone chooses draft visibility.
      environment["INCLUDE_DRAFTS"] = "0"
      environment["SSG_PREVIEW_DRAFTS"] = "0"
    }
    return environment
  }

  public var status: LocalSitePreviewRuntimeStatus {
    state.withLock { statusLocked($0) }
  }

  func quartzReadinessProbe(for plan: LocalSitePreviewPlan) -> (url: URL, token: String)? {
    state.withLock { current in
      guard plan.siteKind == .quartz,
        current.activePlan == plan,
        current.quartzSession?.isRunning == true,
        let quartzProbeToken = current.quartzProbeToken
      else { return nil }
      return (
        plan.previewURL.appendingPathComponent(".__repopress_quartz_probe"),
        quartzProbeToken
      )
    }
  }

  private func statusLocked(_ current: RuntimeState) -> LocalSitePreviewRuntimeStatus {
    guard let activePlan = current.activePlan else { return .stopped }
    let logLines = capturedLogLines()
    let diagnostics = capturedDiagnostics(rootPath: activePlan.rootPath)
    let isRunning: Bool
    let pid: Int32?
    let runningMessage: String
    if let quartzSession = current.quartzSession {
      isRunning = quartzSession.isRunning
      pid = quartzSession.activeProcessIdentifier
      runningMessage =
        !quartzSession.isReady
        ? "Quartz 4 静态快照正在构建，尚未提供预览端口。"
        : "本地预览运行中：\(activePlan.previewURL.absoluteString)"
    } else {
      isRunning = current.process?.isRunning == true
      pid = isRunning ? current.process?.processIdentifier : nil
      runningMessage = "本地预览运行中：\(activePlan.previewURL.absoluteString)"
    }
    return LocalSitePreviewRuntimeStatus(
      isRunning: isRunning,
      processIdentifier: pid,
      previewURL: activePlan.previewURL,
      message: isRunning ? runningMessage : "本地预览进程已退出。",
      startedAt: current.startedAt,
      recentLogLines: logLines,
      diagnostics: diagnostics
    )
  }

  @discardableResult
  public func start(plan: LocalSitePreviewPlan) throws -> LocalSitePreviewRuntimeStatus {
    try state.withLock { current in
      guard plan.diagnostics.isReadyToStart else {
        throw LocalSitePreviewError.dependencyDiagnostics(plan.diagnostics)
      }
      let identity = try validatedCurrentIdentity(for: plan)
      guard trustStore.isAuthorized(identity) else {
        throw LocalSitePreviewError.authorizationRequired
      }
      if current.process?.isRunning == true || current.quartzSession?.isRunning == true {
        guard current.activePlan == plan else {
          throw LocalSitePreviewError.executionPlanChanged
        }
        return statusLocked(current)
      }
      if current.process != nil || current.quartzSession != nil {
        clearState(&current)
      }
      if plan.siteKind == .quartz {
        // Consume confirmation for this build attempt before any failure path.
        try trustStore.consume(identity)
      }
      if let port = plan.port, !isPortAvailable(port) {
        throw LocalSitePreviewError.portUnavailable(port)
      }
      if plan.siteKind == .quartz, let port = plan.port {
        let probeToken = UUID().uuidString
        let logCollector = logCollector
        logCollector.reset()
        let session = QuartzStaticPreviewSession(
          sourceRootPath: plan.rootPath,
          nodeExecutablePath: plan.executablePath,
          port: port,
          probeToken: probeToken,
          baseEnvironment: Self.launchEnvironment()
        ) { line in
          logCollector.append(Data(line.utf8), stream: .standardOutput)
        }
        session.start()
        current.quartzSession = session
        current.activePlan = plan
        current.quartzProbeToken = probeToken
        current.startedAt = Date()
        return statusLocked(current)
      }

      let logCollector = logCollector
      logCollector.reset()
      let managed: ManagedPOSIXProcessGroup
      do {
        managed = try processLauncher(
          plan.executablePath,
          plan.arguments,
          Self.launchEnvironment(for: plan),
          plan.rootPath,
          { data in logCollector.append(data, stream: .standardOutput) },
          { data in logCollector.append(data, stream: .standardError) }
        )
      } catch {
        throw LocalSitePreviewError.launchFailed(error.localizedDescription)
      }

      current.process = managed
      current.activePlan = plan
      current.quartzProbeToken = nil
      current.startedAt = Date()
      return statusLocked(current)
    }
  }

  func authorizationRequest(
    for plan: LocalSitePreviewPlan
  ) throws -> LocalSitePreviewAuthorizationRequest? {
    let identity = try validatedCurrentIdentity(for: plan)
    guard !trustStore.isAuthorized(identity) else { return nil }
    return LocalSitePreviewAuthorizationRequest(
      profileID: identity.profileID,
      fingerprint: identity.fingerprint,
      repositoryPath: identity.canonicalRootPath,
      command: identity.command,
      siteKind: identity.siteKind
    )
  }

  func authorize(
    plan: LocalSitePreviewPlan,
    matching request: LocalSitePreviewAuthorizationRequest
  ) throws {
    let identity = try validatedCurrentIdentity(for: plan)
    guard
      request.profileID == identity.profileID,
      request.fingerprint == identity.fingerprint,
      request.repositoryPath == identity.canonicalRootPath,
      request.command == identity.command,
      request.siteKind == identity.siteKind
    else {
      throw LocalSitePreviewError.executionPlanChanged
    }
    try trustStore.authorize(identity)
    let isVerified = verifyAuthorized?(identity) ?? trustStore.isAuthorized(identity)
    guard isVerified else {
      throw LocalSitePreviewError.authorizationStoreUnavailable(
        CoreL10n.text("授权记录写入后无法重新读取。")
      )
    }
  }

  func isExecutionCurrent(for plan: LocalSitePreviewPlan) -> Bool {
    do {
      _ = try validatedCurrentIdentity(for: plan)
      return true
    } catch {
      return false
    }
  }

  func invalidateAuthorization(for plan: LocalSitePreviewPlan) {
    guard let identity = plan.executionIdentity else { return }
    trustStore.invalidate(identity)
  }

  private func validatedCurrentIdentity(
    for plan: LocalSitePreviewPlan
  ) throws -> LocalSitePreviewExecutionIdentity {
    guard let plannedIdentity = plan.executionIdentity else {
      throw LocalSitePreviewError.authorizationRequired
    }
    let canonicalRootPath = URL(fileURLWithPath: plan.rootPath, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
      .path
    var isDirectory: ObjCBool = false
    guard
      canonicalRootPath == plan.rootPath,
      canonicalRootPath == plannedIdentity.canonicalRootPath,
      FileManager.default.fileExists(atPath: canonicalRootPath, isDirectory: &isDirectory),
      isDirectory.boolValue,
      plan.siteKind == plannedIdentity.siteKind,
      plan.executablePath == plannedIdentity.executablePath,
      plan.arguments == plannedIdentity.arguments,
      plan.command == plannedIdentity.command,
      Self.isTrustedExecutable(atPath: plan.executablePath),
      plan.siteKind != .quartz || QuartzStaticPreviewRunner.isValid(plan: plan)
    else {
      trustStore.invalidate(plannedIdentity)
      throw LocalSitePreviewError.executionPlanChanged
    }

    let currentIdentity: LocalSitePreviewExecutionIdentity
    do {
      currentIdentity = try LocalSitePreviewExecutionFingerprint.currentIdentity(
        for: plan,
        plannedIdentity: plannedIdentity
      )
    } catch {
      trustStore.invalidate(plannedIdentity)
      throw LocalSitePreviewError.executionPlanChanged
    }
    guard currentIdentity == plannedIdentity else {
      trustStore.invalidate(plannedIdentity)
      throw LocalSitePreviewError.executionPlanChanged
    }
    return currentIdentity
  }

  static func defaultHomeDirectoryPath(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> String {
    environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
  }

  static func isTrustedExecutable(
    atPath path: String,
    homeDirectoryPath: String = defaultHomeDirectoryPath(),
    inheritedPATH: String? = ProcessInfo.processInfo.environment["PATH"],
    fileManager: FileManager = .default
  ) -> Bool {
    let standardizedURL = URL(fileURLWithPath: path).standardizedFileURL
    let parentPath = standardizedURL.deletingLastPathComponent().path
    let trustedDirectories = trustedToolDirectories(
      homeDirectoryPath: homeDirectoryPath,
      inheritedPATH: inheritedPATH,
      fileManager: fileManager
    )
    guard trustedDirectories.contains(parentPath) else { return false }
    let resolvedURL = standardizedURL.resolvingSymlinksInPath().standardizedFileURL
    let homeURL = URL(fileURLWithPath: homeDirectoryPath, isDirectory: true)
      .standardizedFileURL
      .resolvingSymlinksInPath()
    let trustedUserRoots = [
      [".local"],
      [".cargo"],
      [".bun"],
      [".fnm"],
      [".asdf"],
      [".nvm"],
      [".volta"],
      [".rbenv"],
      ["go"],
      ["Library", "Application Support", "fnm"],
      ["Library", "pnpm"],
    ].map { components in
      components.reduce(homeURL) { url, component in
        url.appendingPathComponent(component, isDirectory: true)
      }.path
    }
    let trustedResolvedRoots =
      trustedUserRoots + [
        "/opt/homebrew",
        "/usr/local",
        "/usr",
        "/bin",
        "/sbin",
      ]
    guard
      trustedResolvedRoots.contains(where: { rootPath in
        resolvedURL.path == rootPath || resolvedURL.path.hasPrefix(rootPath + "/")
      })
    else {
      return false
    }
    #if canImport(Darwin)
      var metadata = stat()
      guard resolvedURL.path.withCString({ Darwin.lstat($0, &metadata) }) == 0 else {
        return false
      }
      guard (metadata.st_mode & S_IFMT) == S_IFREG else { return false }
      return fileManager.isExecutableFile(atPath: resolvedURL.path)
    #else
      let values = try? resolvedURL.resourceValues(forKeys: [
        .isRegularFileKey,
        .isSymbolicLinkKey,
      ])
      return values?.isRegularFile == true && values?.isSymbolicLink != true
        && fileManager.isExecutableFile(atPath: resolvedURL.path)
    #endif
  }

  public func stop() {
    let (session, proc) = state.withLock { current in
      let snapshot = (current.quartzSession, current.process)
      clearState(&current)
      return snapshot
    }
    session?.stop()
    proc?.terminate(gracePeriod: 1)
  }

  /// Detach only the session owned at request time. A queued termination must
  /// never reach back into mutable state and stop a subsequently launched server.
  func makeStopTask() -> Task<Void, Never> {
    let (session, process) = state.withLock { current in
      let snapshot = (current.quartzSession, current.process)
      clearState(&current)
      return snapshot
    }
    let executor = stopExecutor
    return Task {
      await executor.stop(session: session, process: process)
    }
  }

  public func stopAsync() async {
    await makeStopTask().value
  }

  private func clearState(_ current: inout RuntimeState) {
    current.quartzSession = nil
    current.process = nil
    current.activePlan = nil
    current.quartzProbeToken = nil
    current.startedAt = nil
  }

  private func capturedLogLines() -> [String] {
    logCollector.lines()
  }

  private func capturedDiagnostics(rootPath: String) -> [LocalSitePreviewRuntimeDiagnostic] {
    LocalSitePreviewDiagnosticParser.diagnostics(
      lines: logCollector.lines(includePendingLine: true),
      rootPath: rootPath
    )
  }
}

/// Runs the blocking process termination path away from the caller's actor.
/// The service remains lock-protected because synchronous start/status/stop
/// calls and the application termination hook still share the same instance.
private actor LocalSitePreviewStopExecutor {
  func stop(session: QuartzStaticPreviewSession?, process: ManagedPOSIXProcessGroup?) {
    session?.stop()
    process?.terminate(gracePeriod: 1)
  }
}
