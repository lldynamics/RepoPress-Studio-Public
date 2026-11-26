import Foundation
import RepoPressCore
import XCTest

@MainActor
final class MarkdownOutlineCancellationTests: XCTestCase {
  func testBackgroundParseMatchesSynchronousUTF16OutlineAndEmptyInput() async throws {
    let markdown = "引言😀\r\n===\r\n\r\n## 重复\r\n正文\r\n" +
      "```markdown\r\n# hidden\r\n```\r\n### 子章节 ###\r\n## 重复\r\n结尾"
    let expected = try XCTUnwrap(MarkdownOutlineParser.parse(markdown))
    let result = await MarkdownOutlineParser.parseInBackground(markdown)
    XCTAssertEqual(result, expected)

    let probe = BackgroundCancellationCounter(cancelAt: 1)
    let empty = await MarkdownOutlineParser.parseInBackground("") { probe.shouldCancel() }
    XCTAssertEqual(empty, [])
    XCTAssertEqual(probe.count, 0)
  }

  func testBackgroundPredicateCancellationReturnsNoPartialOutline() async {
    let probe = BackgroundCancellationCounter(cancelAt: 3)
    let result = await MarkdownOutlineParser.parseInBackground("# First\n## Second\n### Third\n") {
      probe.shouldCancel()
    }
    XCTAssertNil(result)
    XCTAssertEqual(probe.count, 3)
  }

  func testCallerCancellationReachesDetachedParserBeforeGateIsReleased() async {
    let gate = DetachedParserCancellationGate()
    let caller = Task {
      await MarkdownOutlineParser.parseInBackground("# First\n## Second\n### Third\n# Fourth\n") {
        gate.shouldCancel()
      }
    }
    defer {
      caller.cancel()
      gate.abort()
    }

    let entered = await XCTWaiter.fulfillment(of: [gate.entered], timeout: 5)
    guard entered == .completed else {
      caller.cancel()
      gate.abort()
      _ = await caller.value
      XCTFail("Detached parser did not enter the second line gate")
      return
    }

    caller.cancel()
    // The detached task may reach the gate before the caller registers its
    // cancellation handler. Wait for actual child cancellation before release.
    let observed = await XCTWaiter.fulfillment(of: [gate.observedCancellation], timeout: 5)
    if observed == .completed { gate.release() } else { gate.abort() }
    let result = await caller.value
    let state = gate.snapshot

    XCTAssertEqual(observed, .completed)
    XCTAssertNil(result)
    XCTAssertTrue(state.cancelledInDetachedTask)
    XCTAssertTrue(state.leftGate)
    XCTAssertFalse(state.watchdogExpired)
    XCTAssertEqual(state.checks, 2)
  }
}

private final class BackgroundCancellationCounter: @unchecked Sendable {
  private let lock = NSLock()
  private let cancelAt: Int
  private var checks = 0

  init(cancelAt: Int) { self.cancelAt = cancelAt }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return checks
  }

  func shouldCancel() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    checks += 1
    return checks >= cancelAt
  }
}

private final class DetachedParserCancellationGate: @unchecked Sendable {
  let entered = XCTestExpectation(description: "detached parser reached its second line")
  let observedCancellation = XCTestExpectation(description: "detached task observed caller cancellation")
  private let condition = NSCondition()
  private var checks = 0
  private var released = false
  private var aborted = false
  private var cancelledInDetachedTask = false
  private var leftGate = false
  private var watchdogExpired = false

  struct Snapshot {
    var checks: Int
    var cancelledInDetachedTask: Bool
    var leftGate: Bool
    var watchdogExpired: Bool
  }

  var snapshot: Snapshot {
    condition.lock()
    defer { condition.unlock() }
    return Snapshot(checks: checks, cancelledInDetachedTask: cancelledInDetachedTask,
                    leftGate: leftGate, watchdogExpired: watchdogExpired)
  }

  func release() {
    condition.lock()
    released = true
    condition.broadcast()
    condition.unlock()
  }

  func abort() {
    condition.lock()
    aborted = true
    released = true
    condition.broadcast()
    condition.unlock()
  }

  func shouldCancel() -> Bool {
    condition.lock()
    checks += 1
    guard checks == 2 else {
      condition.unlock()
      return false
    }
    condition.unlock()
    entered.fulfill()

    let deadline = ProcessInfo.processInfo.systemUptime + 10
    condition.lock()
    // No fixed delay determines ordering. Bounded condition waits only sample
    // the task flag, which has no synchronous public notification hook here.
    while !Task.isCancelled && !aborted && ProcessInfo.processInfo.systemUptime < deadline {
      _ = condition.wait(until: Date().addingTimeInterval(0.01))
    }
    cancelledInDetachedTask = Task.isCancelled
    if !cancelledInDetachedTask && !aborted { watchdogExpired = true }
    let observed = cancelledInDetachedTask
    condition.unlock()
    if observed { observedCancellation.fulfill() }

    condition.lock()
    while !released && !aborted && ProcessInfo.processInfo.systemUptime < deadline {
      _ = condition.wait(until: Date().addingTimeInterval(0.05))
    }
    if !released && !aborted { watchdogExpired = true }
    leftGate = true
    condition.unlock()
    // Always false: only the parser's own Task.isCancelled can cause the nil.
    return false
  }
}
