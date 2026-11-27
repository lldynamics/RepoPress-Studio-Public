import Foundation
import os

#if canImport(Darwin)
  import Darwin
#endif

package enum POSIXProcessGroupError: LocalizedError, Sendable {
  case spawnFailed(Int32)
  case pipeFailed(Int32)
  case invalidExecutablePath

  package var errorDescription: String? {
    switch self {
    case .spawnFailed(let code):
      return "Failed to launch process group (errno \(code): \(String(cString: strerror(code))))."
    case .pipeFailed(let code):
      return "Failed to create process pipe (errno \(code): \(String(cString: strerror(code))))."
    case .invalidExecutablePath:
      return "Executable path must be an absolute path."
    }
  }
}

/// Shared POSIX process-group launcher (`POSIX_SPAWN_SETPGROUP`) so build tools
/// and local preview servers always start in their own process group before
/// `exec`, eliminating the post-launch `setpgid` `EACCES` race.
package enum POSIXProcessGroup {
  package static func spawn(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    workingDirectoryPath: String,
    standardOutputFD: Int32,
    standardErrorFD: Int32,
    standardInputFD: Int32? = nil
  ) throws -> pid_t {
    #if canImport(Darwin)
      guard executablePath.hasPrefix("/") else {
        throw POSIXProcessGroupError.invalidExecutablePath
      }
      let argv = POSIXCStringArray([executablePath] + arguments)
      let envp = POSIXCStringArray(
        environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
      )
      var actions: posix_spawn_file_actions_t?
      let initActions = posix_spawn_file_actions_init(&actions)
      guard initActions == 0 else { throw POSIXProcessGroupError.spawnFailed(initActions) }
      defer { posix_spawn_file_actions_destroy(&actions) }

      let stdinActionCode =
        if let standardInputFD {
          posix_spawn_file_actions_adddup2(&actions, standardInputFD, STDIN_FILENO)
        } else {
          posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
      for code in [
        posix_spawn_file_actions_addchdir_np(&actions, workingDirectoryPath),
        stdinActionCode,
        posix_spawn_file_actions_adddup2(&actions, standardOutputFD, STDOUT_FILENO),
        posix_spawn_file_actions_adddup2(&actions, standardErrorFD, STDERR_FILENO),
      ] {
        guard code == 0 else { throw POSIXProcessGroupError.spawnFailed(code) }
      }

      var attributes: posix_spawnattr_t?
      let initAttrs = posix_spawnattr_init(&attributes)
      guard initAttrs == 0 else { throw POSIXProcessGroupError.spawnFailed(initAttrs) }
      defer { posix_spawnattr_destroy(&attributes) }

      let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
      for code in [
        posix_spawnattr_setflags(&attributes, flags),
        posix_spawnattr_setpgroup(&attributes, 0),
      ] {
        guard code == 0 else { throw POSIXProcessGroupError.spawnFailed(code) }
      }

      var processID: pid_t = 0
      let result = executablePath.withCString {
        posix_spawn(&processID, $0, &actions, &attributes, argv.pointer, envp.pointer)
      }
      guard result == 0, processID > 0 else {
        throw POSIXProcessGroupError.spawnFailed(result != 0 ? result : ECHILD)
      }
      return processID
    #else
      throw POSIXProcessGroupError.spawnFailed(ENOTSUP)
    #endif
  }

  /// Sends SIGTERM to the entire process group while keeping the leader pinned
  /// (unreaped) until group cleanup completes, then escalates to SIGKILL and
  /// reaps the leader via `waitpid`.
  @discardableResult
  package static func terminateAndReap(
    processID: pid_t,
    leaderAlreadyExited: Bool,
    gracePeriod: TimeInterval,
    onPoll: () -> Void = {}
  ) -> (waitResult: pid_t, status: Int32) {
    #if canImport(Darwin)
      _ = Darwin.kill(-processID, SIGTERM)
      if !leaderAlreadyExited, gracePeriod > 0 {
        let deadline = ProcessInfo.processInfo.systemUptime + gracePeriod
        while ProcessInfo.processInfo.systemUptime < deadline {
          onPoll()
          var info = siginfo_t()
          let result = Darwin.waitid(
            P_PID, id_t(processID), &info, WEXITED | WNOWAIT | WNOHANG
          )
          if result == 0, info.si_pid == processID { break }
          if result == -1, errno != EINTR { break }
          Thread.sleep(forTimeInterval: 0.01)
        }
      }
      _ = Darwin.kill(-processID, SIGKILL)
      _ = Darwin.kill(processID, SIGKILL)
      var status: Int32 = 0
      var waitResult: pid_t
      repeat {
        waitResult = Darwin.waitpid(processID, &status, 0)
      } while waitResult == -1 && errno == EINTR
      return (waitResult, status)
    #else
      return (-1, 0)
    #endif
  }

  package static func makeNonblocking(_ descriptor: Int32) -> Bool {
    #if canImport(Darwin)
      let flags = fcntl(descriptor, F_GETFL)
      return flags != -1 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1
    #else
      return false
    #endif
  }

  package static func setCloseOnExec(_ descriptor: Int32) -> Bool {
    #if canImport(Darwin)
      let flags = fcntl(descriptor, F_GETFD)
      return flags != -1 && fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) != -1
    #else
      return false
    #endif
  }

  package static func createPipe(
    openPipe: (UnsafeMutablePointer<Int32>) -> Int32 = Darwin.pipe,
    configureCloseOnExec: (Int32) -> Bool = Self.setCloseOnExec
  ) throws -> (readFD: Int32, writeFD: Int32) {
    #if canImport(Darwin)
      var fds: [Int32] = [-1, -1]
      guard openPipe(&fds) == 0 else {
        throw POSIXProcessGroupError.pipeFailed(errno)
      }
      var safeFDs: [Int32] = []
      safeFDs.reserveCapacity(fds.count)
      for rawFD in fds {
        if rawFD >= 3 {
          safeFDs.append(rawFD)
        } else {
          let dupFD = Darwin.fcntl(rawFD, F_DUPFD_CLOEXEC, 3)
          let savedErrno = errno
          Darwin.close(rawFD)
          guard dupFD >= 3 else {
            for fd in safeFDs { Darwin.close(fd) }
            for remainingFD in fds where remainingFD != rawFD && !safeFDs.contains(remainingFD) {
              Darwin.close(remainingFD)
            }
            throw POSIXProcessGroupError.pipeFailed(savedErrno)
          }
          safeFDs.append(dupFD)
        }
      }
      for fd in safeFDs where !configureCloseOnExec(fd) {
        let code = errno
        Darwin.close(safeFDs[0])
        Darwin.close(safeFDs[1])
        throw POSIXProcessGroupError.pipeFailed(code)
      }
      return (safeFDs[0], safeFDs[1])
    #else
      throw POSIXProcessGroupError.pipeFailed(ENOTSUP)
    #endif
  }
}

/// Long-running child process group with non-blocking live stdout/stderr
/// streaming and race-free group termination.
package final class ManagedPOSIXProcessGroup: Sendable {
  private struct State: Sendable {
    var hasExited = false
    var hasClaimedReap = false
    var drainSources: [DispatchSourceRead] = []
  }

  private static let queueSpecificKey = DispatchSpecificKey<UInt8>()

  package let processIdentifier: pid_t
  private let queue: DispatchQueue
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let outputDrainGroup = DispatchGroup()
  private let reapGroup = DispatchGroup()

  private init(
    processIdentifier: pid_t,
    queue: DispatchQueue,
    outputReadFD: Int32,
    errorReadFD: Int32,
    onOutput: @escaping @Sendable (Data) -> Void,
    onError: @escaping @Sendable (Data) -> Void
  ) {
    self.processIdentifier = processIdentifier
    self.queue = queue
    queue.setSpecific(key: Self.queueSpecificKey, value: 1)
    reapGroup.enter()
    let outputSource = startStreamDrain(fd: outputReadFD, handler: onOutput)
    let errorSource = startStreamDrain(fd: errorReadFD, handler: onError)
    state.withLock { current in
      current.drainSources = [outputSource, errorSource].compactMap { $0 }
    }
    startExitMonitor()
  }

  deinit {
    terminate(gracePeriod: 0.2)
  }

  package static func launch(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    workingDirectoryPath: String,
    onOutput: @escaping @Sendable (Data) -> Void,
    onError: @escaping @Sendable (Data) -> Void,
    createPipe: () throws -> (readFD: Int32, writeFD: Int32) = {
      try POSIXProcessGroup.createPipe()
    },
    makeNonblocking: (Int32) -> Bool = POSIXProcessGroup.makeNonblocking
  ) throws -> ManagedPOSIXProcessGroup {
    let outPipe = try createPipe()
    let errPipe: (readFD: Int32, writeFD: Int32)
    do {
      errPipe = try createPipe()
    } catch {
      Darwin.close(outPipe.readFD)
      Darwin.close(outPipe.writeFD)
      throw error
    }
    guard makeNonblocking(outPipe.readFD), makeNonblocking(errPipe.readFD) else {
      let code = errno
      Darwin.close(outPipe.readFD)
      Darwin.close(outPipe.writeFD)
      Darwin.close(errPipe.readFD)
      Darwin.close(errPipe.writeFD)
      throw POSIXProcessGroupError.pipeFailed(code)
    }

    let pid: pid_t
    do {
      pid = try POSIXProcessGroup.spawn(
        executablePath: executablePath,
        arguments: arguments,
        environment: environment,
        workingDirectoryPath: workingDirectoryPath,
        standardOutputFD: outPipe.writeFD,
        standardErrorFD: errPipe.writeFD
      )
    } catch {
      Darwin.close(outPipe.readFD)
      Darwin.close(outPipe.writeFD)
      Darwin.close(errPipe.readFD)
      Darwin.close(errPipe.writeFD)
      throw error
    }
    Darwin.close(outPipe.writeFD)
    Darwin.close(errPipe.writeFD)

    return ManagedPOSIXProcessGroup(
      processIdentifier: pid,
      queue: DispatchQueue(
        label: "PersonalSitePublisherMac.ManagedPOSIXProcessGroup.\(pid)",
        qos: .utility
      ),
      outputReadFD: outPipe.readFD,
      errorReadFD: errPipe.readFD,
      onOutput: onOutput,
      onError: onError
    )
  }

  package var isRunning: Bool {
    if state.withLock({ $0.hasExited }) { return false }
    reapIfAlreadyExited()
    return !state.withLock({ $0.hasExited })
  }

  package func terminate(gracePeriod: TimeInterval = 1.0) {
    let onDrainQueue = DispatchQueue.getSpecific(key: Self.queueSpecificKey) != nil
    let shouldReap = state.withLock { current -> Bool in
      guard !current.hasClaimedReap else { return false }
      current.hasClaimedReap = true
      return true
    }
    guard shouldReap else {
      if !onDrainQueue {
        _ = reapGroup.wait(timeout: .now() + max(0.5, gracePeriod + 0.5))
      }
      state.withLock { $0.hasExited = true }
      awaitOrCancelDrainSources(onDrainQueue: onDrainQueue)
      return
    }
    _ = POSIXProcessGroup.terminateAndReap(
      processID: processIdentifier,
      leaderAlreadyExited: false,
      gracePeriod: gracePeriod
    )
    markReaped()
    awaitOrCancelDrainSources(onDrainQueue: onDrainQueue)
  }

  private func awaitOrCancelDrainSources(onDrainQueue: Bool) {
    if !onDrainQueue {
      if outputDrainGroup.wait(timeout: .now() + .milliseconds(200)) == .success {
        return
      }
    }
    let sources = state.withLock { current -> [DispatchSourceRead] in
      let active = current.drainSources
      current.drainSources.removeAll()
      return active
    }
    for source in sources {
      source.cancel()
    }
  }

  private func reapIfAlreadyExited() {
    #if canImport(Darwin)
      var info = siginfo_t()
      let peek = Darwin.waitid(
        P_PID, id_t(processIdentifier), &info, WEXITED | WNOWAIT | WNOHANG
      )
      guard peek == 0, info.si_pid == processIdentifier else { return }
      let shouldReap = state.withLock { current -> Bool in
        guard !current.hasClaimedReap else { return false }
        current.hasClaimedReap = true
        return true
      }
      guard shouldReap else { return }
      _ = POSIXProcessGroup.terminateAndReap(
        processID: processIdentifier,
        leaderAlreadyExited: true,
        gracePeriod: 0
      )
      markReaped()
    #endif
  }

  private func markReaped() {
    state.withLock { $0.hasExited = true }
    reapGroup.leave()
  }

  private func startStreamDrain(
    fd: Int32, handler: @escaping @Sendable (Data) -> Void
  ) -> DispatchSourceRead? {
    #if canImport(Darwin)
      let group = outputDrainGroup
      group.enter()
      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      source.setEventHandler {
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
          let count = Darwin.read(fd, &buffer, buffer.count)
          if count == -1, errno == EINTR { continue }
          if count > 0 {
            handler(Data(buffer.prefix(count)))
          } else if count == -1, errno == EAGAIN || errno == EWOULDBLOCK {
            return
          } else {
            source.cancel()
            return
          }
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

  private func startExitMonitor() {
    #if canImport(Darwin)
      let source = DispatchSource.makeProcessSource(
        identifier: processIdentifier,
        eventMask: .exit,
        queue: queue
      )
      source.setEventHandler { [weak self] in
        self?.reapIfAlreadyExited()
        source.cancel()
      }
      source.resume()
      reapGroup.notify(queue: queue) {
        source.cancel()
      }
      queue.async { [weak self] in
        self?.reapIfAlreadyExited()
      }
    #endif
  }
}

private final class POSIXCStringArray {
  let pointer: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
  private let strings: [UnsafeMutablePointer<CChar>]

  init(_ values: [String]) {
    var allocated: [UnsafeMutablePointer<CChar>] = []
    allocated.reserveCapacity(values.count)
    for value in values {
      let utf8 = Array(value.utf8CString)
      let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: utf8.count)
      buffer.initialize(from: utf8, count: utf8.count)
      allocated.append(buffer)
    }
    pointer = .allocate(capacity: allocated.count + 1)
    pointer.initialize(repeating: nil, count: allocated.count + 1)
    for (index, item) in allocated.enumerated() { pointer[index] = item }
    strings = allocated
  }

  deinit {
    for item in strings { item.deallocate() }
    pointer.deinitialize(count: strings.count + 1)
    pointer.deallocate()
  }
}
