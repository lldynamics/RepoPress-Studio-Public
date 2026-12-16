import Foundation

/// One sleeper per save stream. More edits can postpone the idle deadline,
/// but never move the deadline established by the first unsaved edit.
@MainActor
final class WorkbenchSaveDebouncer {
  private struct Pending {
    let deadline: ContinuousClock.Instant
    let limit: ContinuousClock.Instant
    let action: @MainActor () async -> Void
  }

  private let idle: Duration
  private let maximumWait: Duration
  private var pending: Pending?
  private var task: Task<Void, Never>?

  init(idle: Duration, maximumWait: Duration) {
    self.idle = idle
    self.maximumWait = maximumWait
  }

  var deadline: ContinuousClock.Instant? { pending?.deadline }

  func schedule(
    at now: ContinuousClock.Instant = .now,
    _ action: @escaping @MainActor () async -> Void
  ) {
    let limit = pending?.limit ?? now.advanced(by: maximumWait)
    pending = Pending(deadline: min(now.advanced(by: idle), limit), limit: limit, action: action)
    guard task == nil else { return }
    task = Task { [weak self] in
      while !Task.isCancelled, let deadline = self?.deadline {
        do {
          try await Task.sleep(until: deadline, clock: .continuous)
        } catch {
          return
        }
        guard !Task.isCancelled else { return }
        // Read the latest closure after waking. Clear it before awaiting I/O
        // so edits accepted during that write form one new, bounded batch.
        guard let next = self?.pending, next.deadline <= .now else { continue }
        self?.pending = nil
        await next.action()
      }
      if !Task.isCancelled { self?.task = nil }
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    pending = nil
  }

  func wait() async {
    await task?.value
  }
}
