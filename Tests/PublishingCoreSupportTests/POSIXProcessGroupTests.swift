import Darwin
import Foundation
import XCTest
import os

@testable import PublishingCoreSupport

final class POSIXProcessGroupTests: XCTestCase {
  func testErrorDescriptionsIncludeFailureContext() {
    XCTAssertTrue(
      POSIXProcessGroupError.spawnFailed(ENOENT).localizedDescription.contains("errno \(ENOENT)"))
    XCTAssertTrue(
      POSIXProcessGroupError.pipeFailed(EMFILE).localizedDescription.contains("errno \(EMFILE)"))
    XCTAssertTrue(
      POSIXProcessGroupError.invalidExecutablePath.localizedDescription.contains("absolute path"))
  }

  func testSpawnRejectsRelativeExecutablePath() {
    XCTAssertThrowsError(
      try POSIXProcessGroup.spawn(
        executablePath: "bin/sh",
        arguments: [],
        environment: [:],
        workingDirectoryPath: "/tmp",
        standardOutputFD: STDOUT_FILENO,
        standardErrorFD: STDERR_FILENO
      )
    ) { error in
      guard case POSIXProcessGroupError.invalidExecutablePath = error else {
        return XCTFail("Expected invalidExecutablePath, got \(error)")
      }
    }
  }

  func testCreatePipeAndFDHelpersHandleFailuresWithoutLeaking() {
    XCTAssertFalse(POSIXProcessGroup.setCloseOnExec(-1))
    XCTAssertFalse(POSIXProcessGroup.makeNonblocking(-1))

    XCTAssertThrowsError(
      try POSIXProcessGroup.createPipe(openPipe: { _ in
        errno = EMFILE
        return -1
      })
    ) { error in
      guard case POSIXProcessGroupError.pipeFailed(EMFILE) = error else {
        return XCTFail("Expected pipeFailed(EMFILE), got \(error)")
      }
    }

    XCTAssertThrowsError(
      try POSIXProcessGroup.createPipe(configureCloseOnExec: { _ in
        errno = EBADF
        return false
      })
    ) { error in
      guard case POSIXProcessGroupError.pipeFailed(EBADF) = error else {
        return XCTFail("Expected pipeFailed(EBADF), got \(error)")
      }
    }
  }

  func testManagedLaunchCleansUpPipesOnSecondPipeNonblockingOrSpawnFailure() {
    var pipeCalls = 0
    XCTAssertThrowsError(
      try ManagedPOSIXProcessGroup.launch(
        executablePath: "/bin/sh",
        arguments: ["-c", "exit 0"],
        environment: [:],
        workingDirectoryPath: "/tmp",
        onOutput: { _ in },
        onError: { _ in },
        createPipe: {
          pipeCalls += 1
          if pipeCalls == 2 { throw POSIXProcessGroupError.pipeFailed(EMFILE) }
          return try POSIXProcessGroup.createPipe()
        }
      )
    ) { error in
      guard case POSIXProcessGroupError.pipeFailed(EMFILE) = error else {
        return XCTFail("Expected pipeFailed(EMFILE), got \(error)")
      }
    }

    XCTAssertThrowsError(
      try ManagedPOSIXProcessGroup.launch(
        executablePath: "/bin/sh",
        arguments: ["-c", "exit 0"],
        environment: [:],
        workingDirectoryPath: "/tmp",
        onOutput: { _ in },
        onError: { _ in },
        makeNonblocking: { _ in
          errno = EBADF
          return false
        }
      )
    ) { error in
      guard case POSIXProcessGroupError.pipeFailed(EBADF) = error else {
        return XCTFail("Expected pipeFailed(EBADF), got \(error)")
      }
    }

    XCTAssertThrowsError(
      try ManagedPOSIXProcessGroup.launch(
        executablePath: "relative/sh",
        arguments: [],
        environment: [:],
        workingDirectoryPath: "/tmp",
        onOutput: { _ in },
        onError: { _ in }
      )
    ) { error in
      guard case POSIXProcessGroupError.invalidExecutablePath = error else {
        return XCTFail("Expected invalidExecutablePath, got \(error)")
      }
    }
  }

  func testManagedProcessGroupStreamsOutputAndReapsNaturalExit() async throws {
    let stdoutBuffer = OSAllocatedUnfairLock(initialState: Data())
    let stderrBuffer = OSAllocatedUnfairLock(initialState: Data())
    let group = try ManagedPOSIXProcessGroup.launch(
      executablePath: "/bin/sh",
      arguments: ["-c", "printf 'hello-out'; sleep 0.05; printf 'hello-err' >&2"],
      environment: ["PATH": "/usr/bin:/bin"],
      workingDirectoryPath: "/tmp",
      onOutput: { data in stdoutBuffer.withLock { $0.append(data) } },
      onError: { data in stderrBuffer.withLock { $0.append(data) } }
    )
    defer { group.terminate(gracePeriod: 0.2) }

    let deadline = ContinuousClock.now + .seconds(3)
    while group.isRunning && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(group.isRunning)

    let drainDeadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < drainDeadline {
      let out = String(decoding: stdoutBuffer.withLock { $0 }, as: UTF8.self)
      let err = String(decoding: stderrBuffer.withLock { $0 }, as: UTF8.self)
      if out == "hello-out" && err == "hello-err" { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(String(decoding: stdoutBuffer.withLock { $0 }, as: UTF8.self), "hello-out")
    XCTAssertEqual(String(decoding: stderrBuffer.withLock { $0 }, as: UTF8.self), "hello-err")
  }

  func testReapIfAlreadyExitedTerminatesOrphanedProcessGroupChildren() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "posix-group-orphan-\(UUID().uuidString)", isDirectory: true
    )
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }

    let pidFile = base.appendingPathComponent("child.pid")
    let group = try ManagedPOSIXProcessGroup.launch(
      executablePath: "/bin/sh",
      arguments: [
        "-c",
        "/bin/sleep 30 >/dev/null 2>&1 & printf '%s' \"$!\" > \"$1\"; exit 0",
        "sh",
        pidFile.path,
      ],
      environment: ["PATH": "/usr/bin:/bin"],
      workingDirectoryPath: base.path,
      onOutput: { _ in },
      onError: { _ in }
    )
    defer { group.terminate(gracePeriod: 0.2) }

    let pidDeadline = ContinuousClock.now + .seconds(3)
    while !FileManager.default.fileExists(atPath: pidFile.path),
      ContinuousClock.now < pidDeadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    let childPID = try XCTUnwrap(
      Int32(
        String(contentsOf: pidFile, encoding: .utf8)
          .trimmingCharacters(in: .whitespacesAndNewlines)
      )
    )
    defer { _ = Darwin.kill(childPID, SIGKILL) }

    let exitDeadline = ContinuousClock.now + .seconds(3)
    while group.isRunning && ContinuousClock.now < exitDeadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(group.isRunning)

    let killDeadline = ContinuousClock.now + .seconds(3)
    var childAlive = true
    while ContinuousClock.now < killDeadline {
      if Darwin.kill(childPID, 0) == -1 && errno == ESRCH {
        childAlive = false
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(childAlive, "Orphaned child in process group must be terminated on reap")
    group.terminate(gracePeriod: 0.2)
  }

  func testSpawnWithStandardInputReadsPipedData() throws {
    let inPipe = try POSIXProcessGroup.createPipe()
    let outPipe = try POSIXProcessGroup.createPipe()
    let errPipe = try POSIXProcessGroup.createPipe()
    var closedInRead = false
    var closedInWrite = false
    let closedOutRead = false
    var closedOutWrite = false
    let closedErrRead = false
    var closedErrWrite = false
    defer {
      if !closedInRead { Darwin.close(inPipe.readFD) }
      if !closedInWrite { Darwin.close(inPipe.writeFD) }
      if !closedOutRead { Darwin.close(outPipe.readFD) }
      if !closedOutWrite { Darwin.close(outPipe.writeFD) }
      if !closedErrRead { Darwin.close(errPipe.readFD) }
      if !closedErrWrite { Darwin.close(errPipe.writeFD) }
    }

    let pid = try POSIXProcessGroup.spawn(
      executablePath: "/bin/cat",
      arguments: [],
      environment: ["PATH": "/usr/bin:/bin"],
      workingDirectoryPath: "/tmp",
      standardOutputFD: outPipe.writeFD,
      standardErrorFD: errPipe.writeFD,
      standardInputFD: inPipe.readFD
    )
    Darwin.close(inPipe.readFD)
    closedInRead = true
    Darwin.close(outPipe.writeFD)
    closedOutWrite = true
    Darwin.close(errPipe.writeFD)
    closedErrWrite = true

    let payload = Array("piped-stdin-payload".utf8)
    _ = payload.withUnsafeBytes { raw in
      Darwin.write(inPipe.writeFD, raw.baseAddress, raw.count)
    }
    Darwin.close(inPipe.writeFD)
    closedInWrite = true

    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 256)
    while true {
      let count = Darwin.read(outPipe.readFD, &buffer, buffer.count)
      if count == -1, errno == EINTR { continue }
      if count <= 0 { break }
      output.append(buffer, count: count)
    }
    let (_, status) = POSIXProcessGroup.terminateAndReap(
      processID: pid, leaderAlreadyExited: false, gracePeriod: 1.0
    )
    XCTAssertEqual((status >> 8) & 0xff, 0)
    XCTAssertEqual(String(decoding: output, as: UTF8.self), "piped-stdin-payload")
  }
}
