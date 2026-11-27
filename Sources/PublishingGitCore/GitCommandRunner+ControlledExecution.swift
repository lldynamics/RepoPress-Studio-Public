import Foundation
import PublishingCoreSupport
import os

#if canImport(Darwin)
  import Darwin
#endif

extension GitCommandRunner {
  @available(
    *, noasync,
    message: "Use runAsync instead in async contexts to avoid blocking cooperative thread pool"
  )
  public func run(
    _ arguments: [String],
    rootURL: URL,
    inputLines: [String]? = nil,
    inputDelimiter: GitCommandInputDelimiter = .newline,
    preserveStandardOutputWhitespace: Bool = false,
    acceptExistingCommitMessage: Bool = false,
    environmentOverrides: [String: String] = [:]
  ) -> GitCommandResult {
    runControlled(
      arguments, rootURL: rootURL, inputLines: inputLines, inputDelimiter: inputDelimiter,
      preserveStandardOutputWhitespace: preserveStandardOutputWhitespace,
      acceptExistingCommitMessage: acceptExistingCommitMessage,
      environmentOverrides: environmentOverrides, configurationOverrides: []
    )
  }

  /// Only explicit commit and hook entrypoints may supply these additional
  /// highest-precedence settings. Ordinary reads retain full isolation.
  func runControlled(
    _ arguments: [String],
    rootURL: URL,
    inputLines: [String]? = nil,
    inputDelimiter: GitCommandInputDelimiter = .newline,
    preserveStandardOutputWhitespace: Bool = false,
    acceptExistingCommitMessage: Bool = false,
    environmentOverrides: [String: String] = [:],
    configurationOverrides: [(String, String)],
    searchPath: String? = nil
  ) -> GitCommandResult {
    // Bind a selected symlink once so inspection and Git use the same root.
    let rootURL = rootURL.standardizedFileURL.resolvingSymlinksInPath()
    GitPipeSignalPolicy.install()
    if let reason = Self.repositoryConfigurationBlockReason(rootURL: rootURL, arguments: arguments)
    {
      return Self.blockedConfigurationResult(reason)
    }
    let environment = GitCommandExecution.buildControlledEnvironment(
      rootURL: rootURL,
      acceptExistingCommitMessage: acceptExistingCommitMessage,
      environmentOverrides: environmentOverrides,
      configurationOverrides: configurationOverrides,
      searchPath: searchPath
    )
    let inputData = standardInputData(lines: inputLines, delimiter: inputDelimiter)
    let outputCollector = BoundedOutputCollector(limit: maximumOutputBytes)
    let drainQueue = DispatchQueue(
      label: "com.jinfang.publishing-git-core.sync-drain",
      qos: .utility
    )
    let drainGroup = DispatchGroup()

    let launched: GitLaunchedProcess
    do {
      launched = try GitCommandExecution.launchProcess(
        executableURL: executableURL,
        rootURL: rootURL,
        arguments: arguments,
        environment: environment,
        inputData: inputData,
        collector: outputCollector,
        drainQueue: drainQueue,
        drainGroup: drainGroup
      )
    } catch {
      return GitCommandResult(
        terminationStatus: 127,
        standardOutput: "",
        standardError: error.localizedDescription
      )
    }

    let deadline = DispatchTime.now() + timeout
    let inputWriteCompleted = DispatchSemaphore(value: 0)
    let inputWriteOutcome = GitInputWriteOutcome()
    if let inputData, let inputWriteFD = launched.inputWriteFD {
      GitStandardInputWriter(data: inputData, fileDescriptor: inputWriteFD).start { errorMessage in
        inputWriteOutcome.record(errorMessage)
        inputWriteCompleted.signal()
      }
    }

    let completed = DispatchSemaphore(value: 0)
    let exitSignaled = OSAllocatedUnfairLock(initialState: false)
    let exitSource = GitCommandExecution.startExitMonitor(
      processID: launched.processID,
      queue: drainQueue
    ) {
      let alreadySignaled = exitSignaled.withLock { current in
        let previous = current
        current = true
        return previous
      }
      if !alreadySignaled { completed.signal() }
    }
    let processFinished = completed.wait(timeout: deadline) == .success
    exitSource?.cancel()

    var inputFinished = true
    let rawStatus: Int32
    if processFinished {
      if inputData != nil {
        inputFinished = inputWriteCompleted.wait(timeout: deadline) == .success
      }
      (_, rawStatus) = POSIXProcessGroup.terminateAndReap(
        processID: launched.processID,
        leaderAlreadyExited: true,
        gracePeriod: 0
      )
      if !inputFinished {
        inputWriteOutcome.record("stdin writer did not finish before the command timeout")
        _ = inputWriteCompleted.wait(timeout: .now() + 1)
      }
    } else {
      (_, rawStatus) = POSIXProcessGroup.terminateAndReap(
        processID: launched.processID,
        leaderAlreadyExited: false,
        gracePeriod: 0.25
      )
      if inputData != nil {
        inputFinished = false
        _ = inputWriteCompleted.wait(timeout: .now() + 1)
      }
    }

    if drainGroup.wait(timeout: .now() + .seconds(1)) != .success {
      for source in launched.drainSources {
        source.cancel()
      }
    }
    return GitCommandExecution.buildResult(
      collected: outputCollector.result(),
      arguments: arguments,
      timeout: timeout,
      maximumOutputBytes: maximumOutputBytes,
      terminationStatus: GitCommandExecution.decodeWaitStatus(rawStatus),
      preserveStandardOutputWhitespace: preserveStandardOutputWhitespace,
      didTimeOut: !(processFinished && inputFinished),
      wasCancelled: false,
      inputWriteError: inputWriteOutcome.errorMessage
    )
  }
}

struct GitLaunchedProcess: Sendable {
  let processID: pid_t
  let inputWriteFD: Int32?
  let drainSources: [DispatchSourceRead]
}

enum GitCommandExecution {
  static func buildControlledEnvironment(
    rootURL: URL,
    acceptExistingCommitMessage: Bool,
    environmentOverrides: [String: String],
    configurationOverrides: [(String, String)],
    searchPath: String?
  ) -> [String: String] {
    var environment = GitCommandRunner.isolatedGitEnvironment(rootURL: rootURL)
    let initialConfigurationCount = Int(environment["GIT_CONFIG_COUNT"] ?? "0") ?? 0
    for (offset, setting) in configurationOverrides.enumerated() {
      let index = initialConfigurationCount + offset
      environment["GIT_CONFIG_KEY_\(index)"] = setting.0
      environment["GIT_CONFIG_VALUE_\(index)"] = setting.1
    }
    environment["GIT_CONFIG_COUNT"] = String(
      initialConfigurationCount + configurationOverrides.count
    )
    if acceptExistingCommitMessage {
      // `git rebase --continue` may open the existing commit message even
      // though the user already reviewed it. `/usr/bin/true` accepts that
      // frozen message without enabling an arbitrary configured editor.
      environment["GIT_EDITOR"] = "/usr/bin/true"
    }
    // A narrow caller-owned overlay supports isolated Git state such as a
    // temporary index without exposing the host process environment.
    for (key, value) in environmentOverrides where key == "GIT_INDEX_FILE" {
      environment[key] = value
    }
    // Only trusted hook runs pass a search path; Git itself is still launched
    // from `executableURL`, so this affects the programs a hook starts.
    if let searchPath { environment["PATH"] = searchPath }
    return environment
  }

  static func launchProcess(
    executableURL: URL,
    rootURL: URL,
    arguments: [String],
    environment: [String: String],
    inputData: Data?,
    collector: BoundedOutputCollector,
    drainQueue: DispatchQueue,
    drainGroup: DispatchGroup
  ) throws -> GitLaunchedProcess {
    let outputPipe = try POSIXProcessGroup.createPipe()
    var unhandedFDs: [Int32] = [outputPipe.readFD, outputPipe.writeFD]
    var handoffCompleted = false
    defer {
      if !handoffCompleted {
        for fd in unhandedFDs { Darwin.close(fd) }
      }
    }
    let errorPipe = try POSIXProcessGroup.createPipe()
    unhandedFDs.append(contentsOf: [errorPipe.readFD, errorPipe.writeFD])
    let inputPipe = inputData != nil ? try POSIXProcessGroup.createPipe() : nil
    if let inputPipe { unhandedFDs.append(contentsOf: [inputPipe.readFD, inputPipe.writeFD]) }

    guard POSIXProcessGroup.makeNonblocking(outputPipe.readFD),
      POSIXProcessGroup.makeNonblocking(errorPipe.readFD)
    else { throw POSIXProcessGroupError.pipeFailed(errno) }

    let processID = try POSIXProcessGroup.spawn(
      executablePath: executableURL.path,
      arguments: ["-C", rootURL.path] + arguments,
      environment: environment,
      workingDirectoryPath: rootURL.path,
      standardOutputFD: outputPipe.writeFD,
      standardErrorFD: errorPipe.writeFD,
      standardInputFD: inputPipe?.readFD
    )
    handoffCompleted = true
    Darwin.close(outputPipe.writeFD)
    Darwin.close(errorPipe.writeFD)
    if let inputPipe { Darwin.close(inputPipe.readFD) }

    let outputSource = startStreamDrain(
      fd: outputPipe.readFD,
      stream: .standardOutput,
      collector: collector,
      queue: drainQueue,
      group: drainGroup
    )
    let errorSource = startStreamDrain(
      fd: errorPipe.readFD,
      stream: .standardError,
      collector: collector,
      queue: drainQueue,
      group: drainGroup
    )
    return GitLaunchedProcess(
      processID: processID,
      inputWriteFD: inputPipe?.writeFD,
      drainSources: [outputSource, errorSource].compactMap { $0 }
    )
  }

  static func startStreamDrain(
    fd: Int32,
    stream: GitOutputStream,
    collector: BoundedOutputCollector,
    queue: DispatchQueue,
    group: DispatchGroup
  ) -> DispatchSourceRead? {
    #if canImport(Darwin)
      group.enter()
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler {
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
          let count = Darwin.read(fd, &buffer, buffer.count)
          if count == -1, errno == EINTR { continue }
          if count == -1, errno == EAGAIN || errno == EWOULDBLOCK { break }
          guard count > 0 else {
            source.cancel()
            break
          }
          collector.append(Data(buffer.prefix(count)), to: stream)
        }
      }
      source.setCancelHandler {
        Darwin.close(fd)
        group.leave()
      }
      source.resume()
      return source
    #else
      return nil
    #endif
  }

  static func startExitMonitor(
    processID: pid_t,
    queue: DispatchQueue,
    onExit: @escaping @Sendable () -> Void
  ) -> DispatchSourceProcess? {
    #if canImport(Darwin)
      let source = DispatchSource.makeProcessSource(
        identifier: processID,
        eventMask: .exit,
        queue: queue
      )
      source.setEventHandler {
        onExit()
        source.cancel()
      }
      source.resume()
      queue.async {
        var info = siginfo_t()
        let peek = Darwin.waitid(
          P_PID, id_t(processID), &info, WEXITED | WNOWAIT | WNOHANG
        )
        if peek == 0, info.si_pid == processID { onExit() }
      }
      return source
    #else
      return nil
    #endif
  }

  static func decodeWaitStatus(_ rawStatus: Int32) -> Int32 {
    let signal = rawStatus & 0x7F
    return signal == 0 ? ((rawStatus >> 8) & 0xFF) : (128 + signal)
  }

  static func buildResult(
    collected: (standardOutput: String, standardError: String, didTruncate: Bool),
    arguments: [String],
    timeout: TimeInterval,
    maximumOutputBytes: Int,
    terminationStatus: Int32,
    preserveStandardOutputWhitespace: Bool,
    didTimeOut: Bool,
    wasCancelled: Bool,
    launchError: String? = nil,
    inputWriteError: String?
  ) -> GitCommandResult {
    let standardOutput =
      preserveStandardOutputWhitespace
      ? collected.standardOutput
      : collected.standardOutput.trimmedForPublishing
    let standardError = GitCommandRunner.redactedDiagnosticText(
      collected.standardError.trimmedForPublishing
    )
    let statusMessage: String?
    if let launchError {
      statusMessage = launchError
    } else if didTimeOut {
      statusMessage =
        "Git command timed out after \(Int(timeout))s: \(GitCommandRunner.redactedCommandDescription(arguments))"
    } else if wasCancelled {
      statusMessage =
        "Git command canceled: \(GitCommandRunner.redactedCommandDescription(arguments))"
    } else if let inputWriteError {
      statusMessage = "Git stdin write failed: \(inputWriteError)"
    } else {
      statusMessage = nil
    }
    let resolvedStatus =
      didTimeOut
      ? 124
      : (wasCancelled
        ? 130
        : (inputWriteError != nil && terminationStatus == 0 ? 74 : terminationStatus))
    var chunks = [statusMessage, standardOutput.nilIfEmpty, standardError.nilIfEmpty]
      .compactMap { $0 }
    if collected.didTruncate {
      chunks.append("[Git output truncated after \(maximumOutputBytes) bytes]")
    }
    return GitCommandResult(
      terminationStatus: resolvedStatus,
      standardOutput: standardOutput,
      standardError: standardError,
      diagnosticOutput: chunks.joined(separator: "\n"),
      didTimeOut: didTimeOut,
      wasOutputTruncated: collected.didTruncate
    )
  }
}
