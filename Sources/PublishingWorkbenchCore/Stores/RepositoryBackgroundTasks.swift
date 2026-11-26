import Foundation

/// The published result and cleanup both belong to the current request. Cancellation
/// removes its ownership immediately, but safe sync still has to await the work.
@MainActor
final class RepositoryBackgroundTasks<Key: Hashable, Value: Sendable> {
  private struct Request {
    let id: UUID
    let key: Key
    let task: Task<Value, Never>
  }

  private var active: [Key: Request] = [:]
  private var retired: [UUID: Request] = [:]

  func task(for key: Key) -> Task<Value, Never>? {
    active[key]?.task
  }

  func hasPendingTask(for key: Key) -> Bool {
    active[key] != nil || retired.values.contains { $0.key == key }
  }

  func ownsSlot(_ id: UUID, for key: Key) -> Bool {
    active[key]?.id == id
  }

  func isCurrent(_ id: UUID, for key: Key) -> Bool {
    ownsSlot(id, for: key) && active[key]?.task.isCancelled == false
  }

  func start(
    for key: Key, id: UUID = UUID(), perform: @escaping @MainActor (UUID) async -> Value
  ) -> Task<Value, Never> {
    precondition(active[key] == nil)
    let task = Task { @MainActor [weak self] in
      defer { self?.finish(id, for: key) }
      return await perform(id)
    }
    active[key] = Request(id: id, key: key, task: task)
    return task
  }

  func cancel(_ key: Key) {
    guard let request = active.removeValue(forKey: key) else { return }
    retired[request.id] = request
    request.task.cancel()
  }

  func cancelAll(where matches: (Key) -> Bool = { _ in true }) {
    for key in active.keys.filter(matches) {
      cancel(key)
    }
  }

  func pendingTasks(where matches: (Key) -> Bool = { _ in true }) -> [Task<Value, Never>] {
    (Array(active.values) + Array(retired.values)).filter { matches($0.key) }.map(\.task)
  }

  private func finish(_ id: UUID, for key: Key) {
    if ownsSlot(id, for: key) {
      active[key] = nil
    }
    retired[id] = nil
  }
}

struct RepositoryScanCompletion: Sendable {
  let id: UUID
  let target: SiteOperationConfirmationTarget
  let report: RepositoryScanReport
}

enum RepositoryAutoSyncTaskScope: Hashable {
  case foreground(UUID)
  case background(UUID)

  var profileID: UUID {
    switch self {
    case .foreground(let id), .background(let id): id
    }
  }
}

/// Cancels a worker without allowing the caller to return before the worker does.
func awaitRepositoryWork<Value: Sendable>(_ task: Task<Value, Never>) async -> Value {
  await withTaskCancellationHandler {
    await task.value
  } onCancel: {
    task.cancel()
  }
}
