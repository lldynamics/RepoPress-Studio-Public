import Foundation
import PublishingCoreSupport

/// Runs site-generator integrity checks before a Git publication.
/// This is deliberately separate from Git mutation services: a failed result
/// blocks a caller from publishing but never stages, commits, or pushes files.
public struct RepositoryPublishPreflightService: Sendable {
  public static let defaultTimeout: TimeInterval = 120
  public static let defaultMaximumOutputBytes = 64 * 1_024
  public static let defaultJinfangTimeout: TimeInterval = 600
  public static let defaultJinfangMaximumOutputBytes = 512 * 1_024

  let commandRunner: RepositoryPublishPreflightCommandRunner
  private let temporaryDirectory: @Sendable () -> URL
  let fileExists: @Sendable (String) -> Bool
  let createDirectory: @Sendable (URL) throws -> Void
  let removeItem: @Sendable (URL) -> Void
  private let trustedZolaExecutable: @Sendable () -> String?
  let trustedExecutable: @Sendable (String) -> String?
  private let timeout: TimeInterval
  private let maximumOutputBytes: Int
  let jinfangTimeout: TimeInterval
  let jinfangMaximumOutputBytes: Int
  private let authorizationProvider:
    @Sendable (RepositoryPublishBuildAuthorizationRequest) -> RepositoryPublishBuildAuthorization?

  public init(
    commandRunner: RepositoryPublishPreflightCommandRunner = .production,
    authorizationProvider:
      @escaping @Sendable (RepositoryPublishBuildAuthorizationRequest) ->
      RepositoryPublishBuildAuthorization? = { _ in nil },
    timeout: TimeInterval = RepositoryPublishPreflightService.defaultTimeout,
    maximumOutputBytes: Int = RepositoryPublishPreflightService.defaultMaximumOutputBytes,
    jinfangTimeout: TimeInterval = RepositoryPublishPreflightService.defaultJinfangTimeout,
    jinfangMaximumOutputBytes: Int = RepositoryPublishPreflightService
      .defaultJinfangMaximumOutputBytes,
    temporaryDirectory: @escaping @Sendable () -> URL = {
      FileManager.default.temporaryDirectory
    },
    fileExists: @escaping @Sendable (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    },
    createDirectory: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
      try FileManager.default.setAttributes(
        [.posixPermissions: NSNumber(value: Int16(0o700))],
        ofItemAtPath: $0.path
      )
    },
    removeItem: @escaping @Sendable (URL) -> Void = {
      try? FileManager.default.removeItem(at: $0)
    },
    trustedZolaExecutable: @escaping @Sendable () -> String? = Self.resolveTrustedZolaExecutable,
    trustedExecutable: @escaping @Sendable (String) -> String? = Self.resolveTrustedExecutable
  ) {
    self.commandRunner = commandRunner
    self.authorizationProvider = authorizationProvider
    self.timeout = max(1, timeout)
    self.maximumOutputBytes = max(1_024, maximumOutputBytes)
    self.jinfangTimeout = max(1, jinfangTimeout)
    self.jinfangMaximumOutputBytes = max(1_024, jinfangMaximumOutputBytes)
    self.temporaryDirectory = temporaryDirectory
    self.fileExists = fileExists
    self.createDirectory = createDirectory
    self.removeItem = removeItem
    self.trustedZolaExecutable = trustedZolaExecutable
    self.trustedExecutable = trustedExecutable
  }

  public func run(
    profile: SiteProfile,
    authorization: RepositoryPublishBuildAuthorization? = nil
  ) -> RepositoryPublishPreflightResult {
    run(profile: profile, authorization: authorization, originalRepositoryPath: nil)
  }

  /// Only scoped snapshot assembly may substitute the physical source tree;
  /// public callers cannot choose a different repository identity for a grant.
  func run(
    profile: SiteProfile,
    authorization: RepositoryPublishBuildAuthorization?,
    originalRepositoryPath: String?
  ) -> RepositoryPublishPreflightResult {
    let originalRoot = URL(
      fileURLWithPath: originalRepositoryPath ?? profile.localRepositoryRootPath,
      isDirectory: true
    ).standardizedFileURL.resolvingSymlinksInPath().path
    let configuredRoot = URL(fileURLWithPath: profile.localRepositoryRootPath, isDirectory: true)
    if profile.siteKind == .jinfang
      || (profile.siteKind == .zola && JinfangSiteRepository.matches(rootURL: configuredRoot))
    {
      var detectedProfile = profile
      detectedProfile.siteKind = .jinfang
      return runJinfang(
        profile: detectedProfile, authorization: authorization, originalRoot: originalRoot)
    }
    guard profile.siteKind == .zola else {
      return runAdditionalEngine(
        profile: profile, authorization: authorization, originalRoot: originalRoot)
    }
    let rootURL = URL(fileURLWithPath: profile.localRepositoryRootPath, isDirectory: true)
      .standardizedFileURL.resolvingSymlinksInPath()
    guard fileExists(rootURL.path) else {
      return .init(
        outcome: .failed(.repositoryUnavailable), message: CoreL10n.text("未找到本地站点仓库，无法执行发布前门禁。"))
    }
    guard hasZolaConfiguration(in: rootURL) else {
      return .init(
        outcome: .skipped(.zolaConfigurationNotFound),
        message: CoreL10n.text("仓库中未找到 Zola 配置，未执行 Zola 发布前门禁。"))
    }
    guard let executablePath = trustedZolaExecutable() else {
      return .init(
        outcome: .failed(.zolaUnavailable), message: CoreL10n.text("未找到受信任的 Zola 工具，已阻止发布。"))
    }
    guard
      let outputRoot = temporaryOutputRoot(
        repositoryRoot: rootURL, prefix: "RepoPress-Zola-Preflight")
    else {
      return .init(
        outcome: .failed(.temporaryOutputUnavailable),
        message: CoreL10n.text("无法创建仓库外的临时构建目录，已阻止发布。"))
    }
    let source = outputRoot.appendingPathComponent("source", isDirectory: true)
    let publicOutput = outputRoot.appendingPathComponent("public", isDirectory: true)
    defer { removeItem(outputRoot) }
    do { try createDirectory(outputRoot) } catch {
      return .init(
        outcome: .failed(.temporaryOutputUnavailable),
        message: CoreL10n.text("无法创建仓库外的临时构建目录，已阻止发布。"))
    }
    do {
      let digest = try RepositoryPublishBuildSnapshot.copy(from: rootURL, to: source)
      let commands = [
        RepositoryPublishPreflightCommand(
          stage: .check, executablePath: executablePath,
          arguments: ["check", "--skip-external-links"], workingDirectoryPath: source.path,
          timeout: timeout, maximumOutputBytes: maximumOutputBytes),
        RepositoryPublishPreflightCommand(
          stage: .build, executablePath: executablePath,
          arguments: ["build", "--force", "--minify", "--output-dir", publicOutput.path],
          workingDirectoryPath: source.path, timeout: timeout,
          maximumOutputBytes: maximumOutputBytes),
      ]
      if let blocked = try authorize(
        profile: profile, originalRoot: originalRoot, digest: digest,
        commands: commands, source: source, output: outputRoot, authorization: authorization)
      {
        return blocked
      }
      var diagnostics: [String] = []
      for command in commands {
        try Task.checkCancellation()
        let response = commandRunner.run(command)
        if let failure = failure(for: response, stage: command.stage) {
          return result(for: failure, commandResult: response, stage: command.stage)
        }
        diagnostics += self.diagnostics(for: response)
      }
      return .init(
        outcome: .passed, message: CoreL10n.text("Zola 检查和独立临时目录构建均已通过。"), diagnostics: diagnostics)
    } catch {
      return .init(
        outcome: .failed(
          (error as? RepositoryPublishBuildSnapshotError) == .unsafeInput
            ? .unsafeRepositoryLink : .buildInputsUnavailable),
        message: CoreL10n.text("无法安全冻结发布前构建输入，已阻止执行。"))
    }
  }

  func authorize(
    profile: SiteProfile, originalRoot: String, digest: String,
    commands: [RepositoryPublishPreflightCommand], source: URL, output: URL,
    authorization: RepositoryPublishBuildAuthorization?
  ) throws -> RepositoryPublishPreflightResult? {
    try Task.checkCancellation()
    let request = try RepositoryPublishBuildSnapshot.request(
      profile: profile,
      originalRoot: originalRoot, snapshotDigest: digest, commands: commands,
      stagedRoot: source, outputRoot: output)
    try Task.checkCancellation()
    guard (authorization ?? authorizationProvider(request))?.consume(for: request) == true else {
      return .init(
        outcome: .failed(.buildAuthorizationRequired),
        message: CoreL10n.text("发布前构建需要单独确认执行仓库代码。"), authorizationRequest: request)
    }
    return nil
  }

  /// Resolve the existing temporary parent before appending a new directory.
  /// Resolving a nonexistent child can leave an ancestor's symlink unresolved.
  func temporaryOutputRoot(repositoryRoot: URL, prefix: String) -> URL? {
    let parent = temporaryDirectory().standardizedFileURL.resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { return nil }

    let repositoryPath = repositoryRoot.path
    guard repositoryPath != "/", parent.path != repositoryPath,
      !parent.path.hasPrefix(repositoryPath + "/")
    else { return nil }

    return parent.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
  }

  private func runAdditionalEngine(
    profile: SiteProfile, authorization: RepositoryPublishBuildAuthorization?, originalRoot: String
  ) -> RepositoryPublishPreflightResult {
    let kind = profile.siteKind
    guard [.hugo, .astro, .vitePress, .hexo, .jekyll, .quartz, .docusaurus, .mkDocs].contains(kind)
    else {
      return .init(
        outcome: .skipped(.unsupportedSiteKind),
        message: CoreL10n.text("当前站点类型尚无本地编译门禁。")
      )
    }
    guard let configuredRoot = profile.localRepositoryRootURL else {
      return .init(
        outcome: .failed(.repositoryUnavailable),
        message: CoreL10n.text("未找到本地站点仓库，无法执行发布前门禁。")
      )
    }
    let rootURL = configuredRoot.standardizedFileURL.resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return .init(
        outcome: .failed(.repositoryUnavailable),
        message: CoreL10n.text("未找到本地站点仓库，无法执行发布前门禁。")
      )
    }
    guard hasConfiguration(for: kind, in: rootURL) else {
      return .init(
        outcome: .failed(.configurationUnavailable),
        message: CoreL10n.text("未找到当前站点引擎的配置，已阻止发布。")
      )
    }

    let toolName: String
    switch kind {
    case .hugo: toolName = "hugo"
    case .jekyll: toolName = "bundle"
    case .mkDocs: toolName = "mkdocs"
    default: toolName = "node"
    }
    guard let executablePath = trustedExecutable(toolName) else {
      return .init(
        outcome: .failed(.toolUnavailable),
        message: CoreL10n.format("未找到受信任的 %@ 工具，已阻止发布。", toolName)
      )
    }
    if let cliName = nodeCLIName(for: kind) {
      let cliURL = rootURL.appendingPathComponent("node_modules/.bin/\(cliName)")
      let resolved = cliURL.resolvingSymlinksInPath()
      guard fileExists(cliURL.path),
        resolved.path.hasPrefix(rootURL.path + "/")
      else {
        return .init(
          outcome: .failed(.dependencyUnavailable),
          message: CoreL10n.format("未找到当前仓库安装的 %@ 依赖，已阻止发布。", cliName)
        )
      }
    }
    if kind == .quartz {
      let cliURL = rootURL.appendingPathComponent("quartz/bootstrap-cli.mjs")
      guard fileExists(cliURL.path),
        cliURL.resolvingSymlinksInPath().path.hasPrefix(rootURL.path + "/")
      else {
        return .init(
          outcome: .failed(.dependencyUnavailable),
          message: CoreL10n.text("未找到当前仓库的 Quartz 4 命令入口，已阻止发布。")
        )
      }
    }

    guard
      let outputRoot = temporaryOutputRoot(
        repositoryRoot: rootURL, prefix: "RepoPress-\(kind.rawValue)-Preflight"
      )
    else {
      return .init(
        outcome: .failed(.temporaryOutputUnavailable),
        message: CoreL10n.text("无法创建仓库外的临时构建目录，已阻止发布。")
      )
    }
    let stagedRoot = outputRoot.appendingPathComponent("source", isDirectory: true)
    let publicOutput = outputRoot.appendingPathComponent("public", isDirectory: true)
    do { try createDirectory(outputRoot) } catch {
      return .init(
        outcome: .failed(.temporaryOutputUnavailable),
        message: CoreL10n.text("无法创建仓库外的临时构建目录，已阻止发布。"))
    }
    let snapshotDigest: String
    do {
      snapshotDigest = try RepositoryPublishBuildSnapshot.copy(from: rootURL, to: stagedRoot)
    } catch {
      removeItem(outputRoot)
      return .init(
        outcome: .failed(
          (error as? RepositoryPublishBuildSnapshotError) == .unsafeInput
            ? .unsafeRepositoryLink : .buildInputsUnavailable),
        message: CoreL10n.text("无法安全冻结发布前构建输入，已阻止执行。")
      )
    }
    defer { removeItem(outputRoot) }
    guard !hasEscapingSymbolicLink(in: stagedRoot) else {
      return .init(
        outcome: .failed(.unsafeRepositoryLink),
        message: CoreL10n.text("仓库含指向临时副本外的符号链接，已阻止发布前编译。")
      )
    }

    let environment = [
      "CI": "1",
      "ASTRO_TELEMETRY_DISABLED": "1",
      "XDG_CACHE_HOME": outputRoot.appendingPathComponent("cache").path,
      "TMPDIR": outputRoot.path,
    ]
    let commands = additionalCommands(
      for: kind,
      executablePath: executablePath,
      stagedRoot: stagedRoot,
      outputRoot: outputRoot,
      publicOutput: publicOutput,
      environment: environment
    )
    guard !commands.isEmpty else {
      return .init(
        outcome: .failed(.dependencyUnavailable),
        message: CoreL10n.text("无法制定站点编译命令，已阻止发布。")
      )
    }
    do {
      if let blocked = try authorize(
        profile: profile, originalRoot: originalRoot, digest: snapshotDigest,
        commands: commands, source: stagedRoot, output: outputRoot, authorization: authorization)
      {
        return blocked
      }
    } catch {
      return .init(
        outcome: .failed(.buildInputsUnavailable), message: CoreL10n.text("无法安全冻结发布前构建输入，已阻止执行。"))
    }
    var diagnostics: [String] = []
    for command in commands {
      guard !Task.isCancelled else {
        return .init(outcome: .failed(.buildInputsUnavailable), message: CoreL10n.text("已取消发布前构建。"))
      }
      let commandResult = commandRunner.run(command)
      diagnostics += self.diagnostics(for: commandResult)
      if let failure = failure(for: commandResult, stage: command.stage) {
        return result(
          for: failure,
          commandResult: commandResult,
          stage: command.stage,
          engineName: kind.displayName
        )
      }
    }
    return .init(
      outcome: .passed,
      message: CoreL10n.format("%@ 临时目录编译检查已通过。", kind.displayName),
      diagnostics: diagnostics
    )
  }

  private func hasEscapingSymbolicLink(in stagedRoot: URL) -> Bool {
    var enumerationFailed = false
    guard
      let enumerator = FileManager.default.enumerator(
        at: stagedRoot,
        includingPropertiesForKeys: [.isSymbolicLinkKey],
        options: [],
        errorHandler: { _, _ in
          enumerationFailed = true
          return false
        }
      )
    else { return true }
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]) else {
        return true
      }
      guard values.isSymbolicLink == true else { continue }
      let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
      guard resolved.hasPrefix(stagedRoot.path + "/") else { return true }
    }
    return enumerationFailed
  }

  private func hasConfiguration(for kind: SiteKind, in rootURL: URL) -> Bool {
    let names: [String]
    switch kind {
    case .hugo:
      names = [
        "hugo.toml", "hugo.yaml", "hugo.yml", "hugo.json", "config.toml", "config.yaml",
        "config.yml", "config.json", "config",
      ]
    case .astro:
      names = ["package.json"]
    case .vitePress:
      names = ["package.json"]
    case .hexo:
      names = ["_config.yml", "_config.yaml"]
    case .jekyll:
      names = ["Gemfile"]
    case .quartz:
      names = ["quartz.config.ts"]
    case .docusaurus:
      names = [
        "docusaurus.config.js", "docusaurus.config.ts", "docusaurus.config.mjs",
        "docusaurus.config.cjs",
      ]
    case .mkDocs:
      names = ["mkdocs.yml", "mkdocs.yaml"]
    default:
      return false
    }
    return names.contains { fileExists(rootURL.appendingPathComponent($0).path) }
  }

  private func nodeCLIName(for kind: SiteKind) -> String? {
    switch kind {
    case .astro: "astro"
    case .vitePress: "vitepress"
    case .hexo: "hexo"
    case .docusaurus: "docusaurus"
    default: nil
    }
  }

  private func additionalCommands(
    for kind: SiteKind,
    executablePath: String,
    stagedRoot: URL,
    outputRoot: URL,
    publicOutput: URL,
    environment: [String: String]
  ) -> [RepositoryPublishPreflightCommand] {
    let cli = nodeCLIName(for: kind).map {
      stagedRoot.appendingPathComponent("node_modules/.bin/\($0)").path
    }
    let cachePath = outputRoot.appendingPathComponent("cache").path
    let specs: [(RepositoryPublishPreflightCommand.Stage, [String])]
    switch kind {
    case .hugo:
      specs = [
        (
          .check,
          [
            "--renderToMemory", "--buildDrafts", "--buildFuture", "--buildExpired", "--cacheDir",
            cachePath,
          ]
        ),
        (
          .build, ["-e", "production", "--destination", publicOutput.path, "--cacheDir", cachePath]
        ),
      ]
    case .astro:
      guard let cli else { return [] }
      specs = [
        (.check, [cli, "check"]),
        (.build, [cli, "build", "--outDir", publicOutput.path]),
      ]
    case .vitePress:
      guard let cli else { return [] }
      let docsRoot = fileExists(stagedRoot.appendingPathComponent("docs").path) ? "docs" : "."
      specs = [(.build, [cli, "build", docsRoot, "--outDir", publicOutput.path])]
    case .hexo:
      guard let cli else { return [] }
      specs = [(.build, [cli, "generate", "--bail"])]
    case .jekyll:
      specs = [(.build, ["exec", "jekyll", "build", "--destination", publicOutput.path])]
    case .quartz:
      specs = [(.build, ["quartz/bootstrap-cli.mjs", "build", "--output", publicOutput.path])]
    case .docusaurus:
      guard let cli else { return [] }
      specs = [(.build, [cli, "build", "--out-dir", publicOutput.path])]
    case .mkDocs:
      specs = [(.build, ["build", "--strict", "--site-dir", publicOutput.path])]
    default:
      specs = []
    }
    return specs.map { stage, arguments in
      RepositoryPublishPreflightCommand(
        stage: stage,
        executablePath: executablePath,
        arguments: arguments,
        workingDirectoryPath: stagedRoot.path,
        timeout: timeout,
        maximumOutputBytes: maximumOutputBytes,
        environmentOverrides: environment
      )
    }
  }

  private func hasZolaConfiguration(in rootURL: URL) -> Bool {
    ["config.toml", "config.yaml", "config.yml"].contains {
      fileExists(rootURL.appendingPathComponent($0).path)
    }
  }

  func failure(
    for result: RepositoryPublishPreflightCommandResult,
    stage: RepositoryPublishPreflightCommand.Stage
  ) -> RepositoryPublishPreflightFailure? {
    switch result.termination {
    case .timedOut:
      return .timedOut
    case .outputTruncated:
      return .outputTruncated
    case .launchFailed:
      return .launchFailed
    case .exited:
      guard result.exitStatus == 0 else {
        return stage == .check ? .checkFailed : .buildFailed
      }
      return nil
    }
  }

  func result(
    for failure: RepositoryPublishPreflightFailure,
    commandResult: RepositoryPublishPreflightCommandResult,
    stage: RepositoryPublishPreflightCommand.Stage,
    engineName: String = "Zola"
  ) -> RepositoryPublishPreflightResult {
    let stageName =
      stage == .check
      ? CoreL10n.format("%@ 检查", engineName)
      : CoreL10n.format("%@ 构建", engineName)
    let message: String
    switch failure {
    case .timedOut:
      message = CoreL10n.format("%@超时，已阻止发布。", stageName)
    case .outputTruncated:
      message = CoreL10n.format("%@输出超过安全上限，已阻止发布。", stageName)
    case .launchFailed:
      message = CoreL10n.format("无法启动受信任的 %@ 工具，已阻止发布。", engineName)
    default:
      message = CoreL10n.format("%@失败，已阻止发布。", stageName)
    }
    return .init(
      outcome: .failed(failure),
      message: message,
      diagnostics: diagnostics(for: commandResult)
    )
  }

  func diagnostics(for result: RepositoryPublishPreflightCommandResult) -> [String] {
    let combined = [result.standardOutput, result.standardError]
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
    let safeText = Self.sanitizeDiagnostic(combined)
    return safeText.isEmpty ? [] : [safeText]
  }

  private static func sanitizeDiagnostic(_ text: String) -> String {
    let bounded = HTTPErrorResponseSanitizer.redactingCredentials(
      in: String(decoding: text.utf8.prefix(16_384), as: UTF8.self))
    let withoutControls = bounded.prefix(4_096).unicodeScalars.filter {
      $0.value >= 32 || $0 == "\n" || $0 == "\t"
    }.map(String.init).joined()
    let home =
      ProcessInfo.processInfo.environment["HOME"]
      ?? FileManager.default.homeDirectoryForCurrentUser.path
    return withoutControls.replacingOccurrences(of: home, with: "~")
      .replacingOccurrences(
        of: #"(?i)(token|secret|password|authorization)\s*[:=]\s*[^\s]+"#,
        with: "$1=[已隐藏]",
        options: .regularExpression
      )
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Resolves Zola only from the same trusted executable directories used by
  /// local site preview; repository paths and PATH entries outside that allowlist
  /// are never considered.
  public static func resolveTrustedZolaExecutable() -> String? {
    resolveTrustedExecutable(named: "zola")
  }

  public static func resolveTrustedExecutable(named name: String) -> String? {
    guard ["zola", "hugo", "node", "bundle", "mkdocs", "bash"].contains(name) else { return nil }
    for directory in LocalSitePreviewProcessService.trustedToolDirectories {
      let candidate = URL(fileURLWithPath: directory, isDirectory: true)
        .appendingPathComponent(name)
        .standardizedFileURL
        .path
      guard candidate.hasPrefix("/") else { continue }
      guard LocalSitePreviewProcessService.isTrustedExecutable(atPath: candidate) else { continue }
      return candidate
    }
    return nil
  }
}
