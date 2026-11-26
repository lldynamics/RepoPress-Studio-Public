import Foundation
import PublishingCoreSupport

#if canImport(Darwin)
  import Darwin
#endif

extension RepositoryPublishPreflightCommandRunner {
  /// Production runner: direct POSIX spawn with bounded output and lifetime.
  /// Repository scripts require the service's separate one-use build consent.
  public static let production = RepositoryPublishPreflightCommandRunner { command in
    RepositoryPublishPreflightProcessRunner.run(command)
  }
}

private enum RepositoryPublishPreflightProcessRunner {
  private static let terminationGrace: TimeInterval = 0.2

  static func run(_ command: RepositoryPublishPreflightCommand)
    -> RepositoryPublishPreflightCommandResult
  {
    guard command.executablePath.hasPrefix("/") else {
      return .init(termination: .launchFailed, standardError: "工具路径不是绝对路径。")
    }
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    defer {
      close(outputPipe.fileHandleForReading)
      close(outputPipe.fileHandleForWriting)
      close(errorPipe.fileHandleForReading)
      close(errorPipe.fileHandleForWriting)
    }
    let outputFD = outputPipe.fileHandleForReading.fileDescriptor
    let errorFD = errorPipe.fileHandleForReading.fileDescriptor
    guard POSIXProcessGroup.makeNonblocking(outputFD), POSIXProcessGroup.makeNonblocking(errorFD)
    else {
      return .init(termination: .launchFailed, standardError: "无法读取站点编译工具输出。")
    }
    let processID: pid_t
    do {
      processID = try launch(command, outputPipe: outputPipe, errorPipe: errorPipe)
    } catch {
      return .init(termination: .launchFailed, standardError: "无法启动站点编译工具。")
    }
    close(outputPipe.fileHandleForWriting)
    close(errorPipe.fileHandleForWriting)

    var output = RepositoryPublishPreflightOutputState()
    let deadline = ProcessInfo.processInfo.systemUptime + command.timeout
    var timedOut = false
    while true {
      collect(outputFD, into: &output, maximumBytes: command.maximumOutputBytes)
      collect(errorFD, into: &output, maximumBytes: command.maximumOutputBytes)
      var information = siginfo_t()
      let result = Darwin.waitid(
        P_PID, id_t(processID), &information, WEXITED | WNOWAIT | WNOHANG)
      if result == 0, information.si_pid == processID { break }
      if result == -1, errno != EINTR {
        // ECHILD means ownership has already gone; never signal a potentially
        // reused PID or process group after losing that ownership.
        return .init(termination: .launchFailed, standardError: "无法确认站点编译工具退出状态。")
      }
      if output.wasTruncated { break }
      if ProcessInfo.processInfo.systemUptime >= deadline {
        timedOut = true
        break
      }
      Thread.sleep(forTimeInterval: 0.01)
    }

    // Keep the leader unreaped until group cleanup ends, pinning its PID so a
    // late signal cannot target an unrelated process. Also clean children when
    // the CLI leader exits before them, rather than waiting forever for EOF.
    _ = Darwin.kill(-processID, SIGTERM)
    let graceDeadline = ProcessInfo.processInfo.systemUptime + terminationGrace
    while ProcessInfo.processInfo.systemUptime < graceDeadline {
      collect(outputFD, into: &output, maximumBytes: command.maximumOutputBytes)
      collect(errorFD, into: &output, maximumBytes: command.maximumOutputBytes)
      Thread.sleep(forTimeInterval: 0.01)
    }
    _ = Darwin.kill(-processID, SIGKILL)
    _ = Darwin.kill(processID, SIGKILL)
    var status: Int32 = 0
    var waitResult: pid_t
    repeat {
      waitResult = Darwin.waitpid(processID, &status, 0)
    } while waitResult == -1 && errno == EINTR
    collect(outputFD, into: &output, maximumBytes: command.maximumOutputBytes)
    collect(errorFD, into: &output, maximumBytes: command.maximumOutputBytes)
    let text = String(decoding: output.data, as: UTF8.self)
    if timedOut { return .init(termination: .timedOut, standardOutput: text) }
    guard waitResult == processID else {
      return .init(termination: .launchFailed, standardOutput: text)
    }
    let exitStatus = status & 0x7f == 0 ? (status >> 8) & 0xff : status & 0x7f
    return .init(
      termination: output.wasTruncated ? .outputTruncated : .exited,
      exitStatus: exitStatus,
      standardOutput: text
    )
  }

  private static func launch(
    _ command: RepositoryPublishPreflightCommand, outputPipe: Pipe, errorPipe: Pipe
  ) throws -> pid_t {
    let environment = LocalSitePreviewProcessService.launchEnvironment()
      .merging(command.environmentOverrides) { _, override in override }
    return try POSIXProcessGroup.spawn(
      executablePath: command.executablePath,
      arguments: command.arguments,
      environment: environment,
      workingDirectoryPath: command.workingDirectoryPath,
      standardOutputFD: outputPipe.fileHandleForWriting.fileDescriptor,
      standardErrorFD: errorPipe.fileHandleForWriting.fileDescriptor
    )
  }

  private static func collect(
    _ descriptor: Int32, into output: inout RepositoryPublishPreflightOutputState,
    maximumBytes: Int
  ) {
    var buffer = [UInt8](repeating: 0, count: 8_192)
    // Bound each drain so a continuously writing CLI cannot starve its timer.
    for _ in 0..<32 {
      let count = buffer.withUnsafeMutableBytes {
        Darwin.read(descriptor, $0.baseAddress, $0.count)
      }
      if count == -1, errno == EINTR { continue }
      guard count > 0 else { return }
      let remaining = max(0, maximumBytes - output.data.count)
      output.data.append(contentsOf: buffer.prefix(min(count, remaining)))
      if count > remaining { output.wasTruncated = true }
    }
  }

  private static func close(_ handle: FileHandle) {
    do {
      try handle.close()
    } catch {
      // Closing an already closed pipe after launch failure is harmless.
    }
  }
}

private struct RepositoryPublishPreflightOutputState {
  var data = Data()
  var wasTruncated = false
}
