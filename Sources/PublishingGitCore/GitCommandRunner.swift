import Foundation
import PublishingCoreSupport
import os

#if canImport(Darwin)
  import Darwin
#endif

public struct GitCommandResult: Sendable, Hashable {
  public var terminationStatus: Int32
  /// Standard output preserved separately for callers that parse Git's
  /// machine-readable output. Use `output` for diagnostics and logs because
  /// this field intentionally retains the raw command output.
  public var standardOutput: String
  /// Standard error preserved separately for diagnostics after sensitive
  /// values have been redacted.
  public var standardError: String
  /// Combined, reader-facing diagnostic output retained for source
  /// compatibility with existing callers.
  public var output: String
  public var didTimeOut: Bool
  public var wasOutputTruncated: Bool

  /// Source-compatible initializer for callers that previously supplied one
  /// combined output string. The value is treated as standard output.
  public init(
    terminationStatus: Int32,
    output: String,
    didTimeOut: Bool = false,
    wasOutputTruncated: Bool = false
  ) {
    self.terminationStatus = terminationStatus
    self.standardOutput = output
    self.standardError = ""
    self.output = GitCommandLogRedactor.redactedDiagnosticText(output)
    self.didTimeOut = didTimeOut
    self.wasOutputTruncated = wasOutputTruncated
  }

  public init(
    terminationStatus: Int32,
    standardOutput: String,
    standardError: String,
    didTimeOut: Bool = false,
    wasOutputTruncated: Bool = false
  ) {
    self.terminationStatus = terminationStatus
    self.standardOutput = standardOutput
    self.standardError = GitCommandLogRedactor.redactedDiagnosticText(standardError)
    self.output = GitCommandLogRedactor.redactedDiagnosticText(
      Self.combinedDiagnosticOutput(
        standardOutput: standardOutput,
        standardError: self.standardError
      )
    )
    self.didTimeOut = didTimeOut
    self.wasOutputTruncated = wasOutputTruncated
  }

  init(
    terminationStatus: Int32,
    standardOutput: String,
    standardError: String,
    diagnosticOutput: String,
    didTimeOut: Bool,
    wasOutputTruncated: Bool
  ) {
    self.terminationStatus = terminationStatus
    self.standardOutput = standardOutput
    self.standardError = GitCommandLogRedactor.redactedDiagnosticText(standardError)
    self.output = GitCommandLogRedactor.redactedDiagnosticText(diagnosticOutput)
    self.didTimeOut = didTimeOut
    self.wasOutputTruncated = wasOutputTruncated
  }

  private static func combinedDiagnosticOutput(
    standardOutput: String,
    standardError: String
  ) -> String {
    [standardOutput, standardError]
      .map(\.trimmedForPublishing)
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
  }
}

public enum GitCommandInputDelimiter: String, Sendable {
  case newline = "\n"
  case nul = "\0"
}

public struct GitCommandRunner: Sendable {
  public var executableURL: URL
  public var timeout: TimeInterval
  /// Total stdout + stderr retained for diagnostics. Streams are still drained
  /// after this cap so a noisy child process cannot block on full pipes.
  public var maximumOutputBytes: Int
  private let testingBeforeProcessRun: (@Sendable () -> Void)?

  public init(
    executableURL: URL = URL(fileURLWithPath: "/usr/bin/git"),
    timeout: TimeInterval = 15,
    maximumOutputBytes: Int = 1_048_576
  ) {
    self.executableURL = executableURL
    self.timeout = timeout
    self.maximumOutputBytes = max(0, maximumOutputBytes)
    testingBeforeProcessRun = nil
  }

  init(
    executableURL: URL,
    timeout: TimeInterval = 15,
    maximumOutputBytes: Int = 1_048_576,
    testingBeforeProcessRun: @escaping @Sendable () -> Void
  ) {
    self.executableURL = executableURL
    self.timeout = timeout
    self.maximumOutputBytes = max(0, maximumOutputBytes)
    self.testingBeforeProcessRun = testingBeforeProcessRun
  }

  /// Returns a copyable Git command description with URLs, user info, token
  /// flags, authorization headers, and local home-directory usernames removed.
  /// The description is for diagnostics only and must not be used to execute
  /// the command.
  public static func redactedCommandDescription(_ arguments: [String]) -> String {
    GitCommandLogRedactor.redactedCommandDescription(arguments)
  }

  /// Redacts sensitive values from Git output before it is shown or persisted
  /// as a diagnostic. Machine-readable stdout remains available separately.
  public static func redactedDiagnosticText(_ text: String) -> String {
    GitCommandLogRedactor.redactedDiagnosticText(text)
  }

  /// Runs Git without occupying the caller's executor while the child process
  /// is active. Cancelling the awaiting task terminates the child process.
  public func runAsync(
    _ arguments: [String],
    rootURL: URL,
    inputLines: [String]? = nil,
    inputDelimiter: GitCommandInputDelimiter = .newline
  ) async -> GitCommandResult {
    GitPipeSignalPolicy.install()
    if let reason = Self.repositoryConfigurationBlockReason(rootURL: rootURL, arguments: arguments)
    {
      return Self.blockedConfigurationResult(reason)
    }
    let operation = GitCommandAsyncOperation(
      executableURL: executableURL,
      timeout: timeout,
      maximumOutputBytes: maximumOutputBytes,
      arguments: arguments,
      rootURL: rootURL,
      beforeProcessRun: testingBeforeProcessRun,
      inputData: standardInputData(
        lines: inputLines,
        delimiter: inputDelimiter
      )
    )
    return await withTaskCancellationHandler(
      operation: {
        await operation.run()
      },
      onCancel: {
        operation.cancel()
      })
  }

  func standardInputData(
    lines: [String]?,
    delimiter: GitCommandInputDelimiter
  ) -> Data? {
    guard let lines, !lines.isEmpty else {
      return nil
    }
    return Data(
      (lines.joined(separator: delimiter.rawValue) + delimiter.rawValue).utf8
    )
  }

}

enum GitPipeSignalPolicy {
  private static let installed: Void = {
    #if canImport(Darwin)
      _ = Darwin.signal(SIGPIPE, SIG_IGN)
    #endif
  }()

  static func install() {
    _ = installed
  }
}

final class GitInputWriteOutcome: Sendable {
  private let recordedError = OSAllocatedUnfairLock<String?>(initialState: nil)

  func record(_ errorMessage: String?) {
    recordedError.withLock { recorded in
      if let errorMessage { recorded = errorMessage }
    }
  }

  var errorMessage: String? {
    recordedError.withLock { $0 }
  }
}

final class GitStandardInputWriter: @unchecked Sendable {
  private let data: Data
  private let handle: FileHandle

  init(data: Data, fileDescriptor: Int32) {
    self.data = data
    self.handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: false)
  }

  func start(completion: @escaping @Sendable (String?) -> Void) {
    DispatchQueue.global(qos: .utility).async { [self] in
      var errorMessage: String?
      do {
        try handle.write(contentsOf: data)
      } catch {
        errorMessage = error.localizedDescription
      }
      do {
        try handle.close()
      } catch {
        if errorMessage == nil { errorMessage = error.localizedDescription }
      }
      completion(errorMessage)
    }
  }
}

private final class GitCommandAsyncOperation: @unchecked Sendable {
  private let executableURL: URL
  private let timeout: TimeInterval
  private let maximumOutputBytes: Int
  private let arguments: [String]
  private let rootURL: URL
  private let inputData: Data?
  private let lifecycleQueue = DispatchQueue(
    label: "com.jinfang.publishing-git-core.command-operation"
  )
  private let drainQueue = DispatchQueue(
    label: "com.jinfang.publishing-git-core.async-drain",
    qos: .utility
  )
  private let drainGroup = DispatchGroup()
  private let beforeProcessRun: (@Sendable () -> Void)?
  private let outputCollector: BoundedOutputCollector
  private var processID: pid_t?
  private var exitSource: DispatchSourceProcess?
  private var drainSources: [DispatchSourceRead] = []
  private var timeoutTask: Task<Void, Never>?
  private var continuation: CheckedContinuation<GitCommandResult, Never>?
  private var inputWriteCompleted: Bool
  private var inputWriteError: String?
  private var leaderHasExited = false
  private var didFinish = false
  private var didTimeOut = false
  private var wasCancelled = false

  init(
    executableURL: URL,
    timeout: TimeInterval,
    maximumOutputBytes: Int,
    arguments: [String],
    rootURL: URL,
    beforeProcessRun: (@Sendable () -> Void)?,
    inputData: Data?
  ) {
    self.executableURL = executableURL
    self.timeout = timeout
    self.maximumOutputBytes = maximumOutputBytes
    self.arguments = arguments
    self.rootURL = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    self.beforeProcessRun = beforeProcessRun
    self.inputData = inputData
    inputWriteCompleted = inputData == nil
    outputCollector = BoundedOutputCollector(limit: maximumOutputBytes)
  }

  func run() async -> GitCommandResult {
    await withCheckedContinuation { continuation in
      lifecycleQueue.async { [self] in
        start(continuation)
      }
    }
  }

  func cancel() {
    lifecycleQueue.async { [self] in
      guard !didFinish else { return }
      wasCancelled = true
      finishIfReady()
    }
  }

  private func start(_ continuation: CheckedContinuation<GitCommandResult, Never>) {
    self.continuation = continuation
    if wasCancelled {
      finish(terminationStatus: 130)
      return
    }

    // This hook is only used by tests to hold the operation immediately
    // before launch. The lifecycle queue remains occupied, so cancellation
    // is ordered after launchProcess() and cannot reopen the startup gap.
    beforeProcessRun?()
    if let reason = GitCommandRunner.repositoryConfigurationBlockReason(
      rootURL: rootURL, arguments: arguments, checkGrafts: false
    ) {
      // A newly created graft is already neutralized by GIT_GRAFT_FILE.
      finish(terminationStatus: 126, launchError: "Git command blocked: \(reason)")
      return
    }

    let launched: GitLaunchedProcess
    do {
      launched = try GitCommandExecution.launchProcess(
        executableURL: executableURL,
        rootURL: rootURL,
        arguments: arguments,
        environment: GitCommandRunner.isolatedGitEnvironment(rootURL: rootURL),
        inputData: inputData,
        collector: outputCollector,
        drainQueue: drainQueue,
        drainGroup: drainGroup
      )
    } catch {
      finish(terminationStatus: 127, launchError: error.localizedDescription)
      return
    }

    processID = launched.processID
    drainSources = launched.drainSources
    exitSource = GitCommandExecution.startExitMonitor(
      processID: launched.processID,
      queue: lifecycleQueue
    ) { [weak self] in
      self?.handleLeaderExited()
    }

    let timeoutTask = Task.detached { [weak self] in
      let nanoseconds = UInt64(max(0, self?.timeout ?? 0) * 1_000_000_000)
      try? await Task.sleep(nanoseconds: nanoseconds)
      guard !Task.isCancelled else { return }
      self?.timeOut()
    }
    self.timeoutTask = timeoutTask

    if let inputData, let inputWriteFD = launched.inputWriteFD {
      GitStandardInputWriter(data: inputData, fileDescriptor: inputWriteFD)
        .start { [self] errorMessage in
          lifecycleQueue.async { [self] in
            inputWriteError = errorMessage
            inputWriteCompleted = true
            finishIfReady()
          }
        }
    }
  }

  private func handleLeaderExited() {
    guard !didFinish, !leaderHasExited else { return }
    leaderHasExited = true
    exitSource?.cancel()
    exitSource = nil
    finishIfReady()
  }

  private func finishIfReady() {
    guard !didFinish, continuation != nil else { return }
    if didTimeOut || wasCancelled || (leaderHasExited && inputWriteCompleted) {
      let reapStatus = reapProcessGroupIfNeeded()
      finish(terminationStatus: reapStatus)
    }
  }

  private func timeOut() {
    lifecycleQueue.async { [self] in
      guard !didFinish else { return }
      didTimeOut = true
      finishIfReady()
    }
  }

  private func reapProcessGroupIfNeeded() -> Int32 {
    guard let pid = processID else { return 0 }
    processID = nil
    exitSource?.cancel()
    exitSource = nil
    let gracePeriod: TimeInterval = (didTimeOut || wasCancelled) && !leaderHasExited ? 0.25 : 0
    let (_, rawStatus) = POSIXProcessGroup.terminateAndReap(
      processID: pid,
      leaderAlreadyExited: leaderHasExited,
      gracePeriod: gracePeriod
    )
    return GitCommandExecution.decodeWaitStatus(rawStatus)
  }

  private func finish(terminationStatus: Int32, launchError: String? = nil) {
    guard !didFinish else { return }
    didFinish = true
    timeoutTask?.cancel()
    timeoutTask = nil
    exitSource?.cancel()
    exitSource = nil
    let continuation = self.continuation
    self.continuation = nil

    if drainGroup.wait(timeout: .now() + .seconds(1)) != .success {
      for source in drainSources {
        source.cancel()
      }
    }
    drainSources.removeAll()
    continuation?.resume(
      returning: GitCommandExecution.buildResult(
        collected: outputCollector.result(),
        arguments: arguments,
        timeout: timeout,
        maximumOutputBytes: maximumOutputBytes,
        terminationStatus: terminationStatus,
        preserveStandardOutputWhitespace: false,
        didTimeOut: didTimeOut,
        wasCancelled: wasCancelled,
        launchError: launchError,
        inputWriteError: inputWriteError
      )
    )
  }
}

enum GitOutputStream: Sendable {
  case standardOutput
  case standardError
}

private enum GitCommandLogRedactor {
  private static let urlPattern = #"(?i)\b(?:https?|ssh|git\+https?|git)://[^\s"'<>]+"#
  private static let scpRemotePattern =
    #"(?i)(?<![\w./])(?:[^@\s/:]+(?::[^@\s/:]+)?@)?(?:github\.com|gitlab\.com|bitbucket\.org|[a-z0-9.-]+\.[a-z]{2,}):[^\s"'<>]+"#
  private static let authorizationHeaderPattern =
    #"((?i:authorization|proxy-authorization)\s*:\s*(?:(?:bearer|basic|token)\s+))[^\s,;&]+"#
  private static let bearerPattern = #"(?i)\b(bearer|basic)(\s+)[A-Za-z0-9._~+/=-]+"#
  private static let optionValuePattern =
    #"(?i)(--?(?:access[-_]?token|auth[-_]?token|api[-_]?(?:key|token)|private[-_]?token|refresh[-_]?token|client[-_]?secret|password|passwd|secret|authorization|username|user|header|extra[-_]?header))(\s+)[^\s,;&]+"#
  private static let tokenAssignmentPattern = #"(?i)(token)(\s*=\s*)[^\s,;&]+"#
  private static let keyValuePattern =
    #"(?i)(\b(?:access[-_]?token|auth[-_]?token|api[-_]?(?:key|token)|private[-_]?token|refresh[-_]?token|client[-_]?secret|password|passwd|secret|authorization|proxy-authorization|username|user)\b\s*[:=]\s*)[^\s,;&]+"#
  private static let homeDirectoryPattern = #"((?:/Users|/home)/)[^/\s"'<>]+"#

  static func redactedCommandDescription(_ arguments: [String]) -> String {
    var redactedArguments: [String] = []
    var redactsNextArgument = false

    for argument in arguments {
      if redactsNextArgument {
        redactedArguments.append(posixShellQuote("[REDACTED]"))
        redactsNextArgument = false
        continue
      }

      if let equalsIndex = argument.firstIndex(of: "=") {
        let option = String(argument[..<equalsIndex])
        if isSensitiveOption(option) {
          redactedArguments.append(
            posixShellQuote("\(option)=[REDACTED]")
          )
          continue
        }
      }

      if isSensitiveOption(argument) {
        redactedArguments.append(posixShellQuote(argument))
        redactsNextArgument = true
        continue
      }

      redactedArguments.append(
        posixShellQuote(redactedDiagnosticText(argument))
      )
    }

    return (["git"] + redactedArguments).joined(separator: " ")
  }

  static func redactedDiagnosticText(_ text: String) -> String {
    var redacted = text
    redacted = replacingMatches(in: redacted, pattern: urlPattern) { raw, _ in
      redactedURLToken(raw)
    }
    redacted = replacingMatches(in: redacted, pattern: scpRemotePattern) { raw, _ in
      redactedSCPRemoteToken(raw)
    }
    redacted = replacingMatches(
      in: redacted,
      pattern: authorizationHeaderPattern
    ) { raw, match in
      "\(capture(raw, match: match, group: 1))[REDACTED]"
    }
    redacted = replacingMatches(in: redacted, pattern: bearerPattern) { raw, match in
      "\(capture(raw, match: match, group: 1))\(capture(raw, match: match, group: 2))[REDACTED]"
    }
    redacted = replacingMatches(in: redacted, pattern: optionValuePattern) { raw, match in
      "\(capture(raw, match: match, group: 1))\(capture(raw, match: match, group: 2))[REDACTED]"
    }
    redacted = replacingMatches(in: redacted, pattern: tokenAssignmentPattern) { raw, match in
      "\(capture(raw, match: match, group: 1))\(capture(raw, match: match, group: 2))[REDACTED]"
    }
    redacted = replacingMatches(in: redacted, pattern: keyValuePattern) { raw, match in
      "\(capture(raw, match: match, group: 1))[REDACTED]"
    }
    redacted = replacingMatches(in: redacted, pattern: homeDirectoryPattern) { raw, match in
      "\(capture(raw, match: match, group: 1))[REDACTED]"
    }
    return redacted
  }

  private static func isSensitiveOption(_ argument: String) -> Bool {
    if argument == "-H" {
      return true
    }
    let normalized =
      argument
      .lowercased()
      .replacingOccurrences(of: "_", with: "-")
    let exactOptions: Set<String> = [
      "--token", "--access-token", "--auth-token", "--api-key", "--api-token",
      "--private-token", "--refresh-token", "--client-secret", "--password", "--passwd",
      "--secret", "--authorization", "--username", "--user", "--header", "--extra-header",
    ]
    return exactOptions.contains(normalized)
  }

  private static func redactedURLToken(_ raw: String) -> String {
    let (core, trailing) = splitTrailingPunctuation(raw)
    guard let components = URLComponents(string: core),
      components.host != nil
    else {
      return "[REDACTED_URL]\(trailing)"
    }
    var sanitized = components
    sanitized.user = nil
    sanitized.password = nil
    sanitized.query = nil
    sanitized.fragment = nil
    return "\(sanitized.string ?? "[REDACTED_URL]")\(trailing)"
  }

  private static func redactedSCPRemoteToken(_ raw: String) -> String {
    let (core, trailing) = splitTrailingPunctuation(raw)
    let sanitized =
      core.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
      .last
      .map(String.init) ?? core
    return "\(sanitized)\(trailing)"
  }

  private static func splitTrailingPunctuation(_ raw: String) -> (String, String) {
    var core = raw
    var trailing = ""
    while let last = core.last,
      ",.;:!?)]}".contains(last)
    {
      trailing.insert(last, at: trailing.startIndex)
      core.removeLast()
    }
    return (core, trailing)
  }

  private static func replacingMatches(
    in text: String,
    pattern: String,
    transform: (String, NSTextCheckingResult) -> String
  ) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
      return text
    }
    let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
    let matches = regex.matches(in: text, range: fullRange)
    guard !matches.isEmpty else { return text }

    var result = text
    let source = text as NSString
    for match in matches.reversed() {
      let raw = source.substring(with: match.range)
      result = (result as NSString).replacingCharacters(
        in: match.range,
        with: transform(raw, match)
      )
    }
    return result
  }

  private static func capture(
    _ raw: String,
    match: NSTextCheckingResult,
    group: Int
  ) -> String {
    let absoluteRange = match.range(at: group)
    guard absoluteRange.location != NSNotFound else { return "" }
    let relativeRange = NSRange(
      location: absoluteRange.location - match.range.location,
      length: absoluteRange.length
    )
    guard relativeRange.location >= 0,
      NSMaxRange(relativeRange) <= (raw as NSString).length
    else {
      return ""
    }
    return (raw as NSString).substring(with: relativeRange)
  }
}

final class BoundedOutputCollector: Sendable {
  private struct State: Sendable {
    var standardOutput = Data()
    var standardError = Data()
    var didTruncate = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let limit: Int

  init(limit: Int) {
    self.limit = limit
  }

  func append(_ data: Data, to stream: GitOutputStream) {
    state.withLock { state in
      let retainedByteCount = state.standardOutput.count + state.standardError.count
      let remaining = max(0, limit - retainedByteCount)
      if remaining > 0 {
        switch stream {
        case .standardOutput:
          state.standardOutput.append(data.prefix(remaining))
        case .standardError:
          state.standardError.append(data.prefix(remaining))
        }
      }
      if data.count > remaining {
        state.didTruncate = true
      }
    }
  }

  func result() -> (standardOutput: String, standardError: String, didTruncate: Bool) {
    state.withLock { state in
      (
        String(data: state.standardOutput, encoding: .utf8) ?? "",
        String(data: state.standardError, encoding: .utf8) ?? "",
        state.didTruncate
      )
    }
  }
}
