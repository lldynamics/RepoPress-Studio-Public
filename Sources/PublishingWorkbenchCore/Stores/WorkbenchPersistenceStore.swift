import Combine
import Foundation
import os

private final class WorkbenchPersistenceRevisionState: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: UInt64.zero)

  @discardableResult
  func advance() -> UInt64 {
    state.withLock {
      $0 &+= 1
      return $0
    }
  }

  func current() -> UInt64 {
    state.withLock { $0 }
  }

  func isCurrent(_ expectedRevision: UInt64) -> Bool {
    state.withLock { $0 == expectedRevision }
  }
}

private struct WorkbenchBackgroundSaveError: LocalizedError, Sendable {
  let message: String

  var errorDescription: String? { message }
}

private enum WorkbenchBackgroundCommitOutcome: Sendable {
  case superseded
  case attempted(
    Result<WorkbenchPersistenceSaveResult, WorkbenchBackgroundSaveError>,
    revisionWasCurrentAfterAttempt: Bool
  )
}

enum WorkbenchAsyncCheckpointResult {
  case saved
  case superseded
  case failed
}

private enum WorkbenchBackgroundSavePayload: Sendable {
  case snapshot(WorkbenchSnapshot)
  case input(WorkbenchPersistenceSnapshotInput)
}

/// A waiter belongs to one revision, even if a newer pending request replaces it.
@MainActor
private final class WorkbenchBackgroundSaveRequest {
  let payload: WorkbenchBackgroundSavePayload
  let revision: UInt64
  private var isFinished = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(payload: WorkbenchBackgroundSavePayload, revision: UInt64) {
    self.payload = payload
    self.revision = revision
  }

  func wait() async {
    guard !isFinished else { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func finish() {
    isFinished = true
    let completed = waiters
    waiters.removeAll()
    for continuation in completed { continuation.resume() }
  }
}

/// Serializes every disk commit, including the synchronous exit flush. A
/// cancelled task cannot interrupt an atomic write, so ordering is enforced by
/// this queue and revision checks instead of task-cancellation assumptions.
private final class WorkbenchPersistenceCommitCoordinator: Sendable {
  typealias CommitBackgroundSave =
    @Sendable (
      WorkbenchPersistence,
      WorkbenchPreparedPersistenceSave
    ) throws -> WorkbenchPersistenceSaveResult

  private let queue = DispatchQueue(
    label: "PersonalSitePublisherMac.WorkbenchPersistenceCommit",
    qos: .utility
  )
  private let commitBackgroundSave: CommitBackgroundSave

  init(commitBackgroundSave: @escaping CommitBackgroundSave) {
    self.commitBackgroundSave = commitBackgroundSave
  }

  func commit(
    _ preparedSave: WorkbenchPreparedPersistenceSave,
    persistence: WorkbenchPersistence,
    expectedRevision: UInt64,
    revisionState: WorkbenchPersistenceRevisionState
  ) -> WorkbenchBackgroundCommitOutcome {
    queue.sync {
      guard revisionState.isCurrent(expectedRevision) else {
        return .superseded
      }

      let result: Result<WorkbenchPersistenceSaveResult, WorkbenchBackgroundSaveError>
      do {
        result = .success(try commitBackgroundSave(persistence, preparedSave))
      } catch {
        result = .failure(WorkbenchBackgroundSaveError(message: error.localizedDescription))
      }
      return .attempted(
        result,
        revisionWasCurrentAfterAttempt: revisionState.isCurrent(expectedRevision)
      )
    }
  }

  func saveSynchronously(
    _ snapshot: WorkbenchSnapshot,
    persistence: WorkbenchPersistence
  ) throws -> WorkbenchPersistenceSaveResult {
    try queue.sync {
      try persistence.save(snapshot)
    }
  }

  func saveSynchronously(
    _ input: WorkbenchPersistenceSnapshotInput,
    persistence: WorkbenchPersistence
  ) throws -> WorkbenchPersistenceSaveResult {
    try queue.sync {
      try persistence.save(persistence.snapshot(from: input))
    }
  }
}

/// Owns persistence lifecycle state and I/O. The root store supplies a frozen
/// cross-domain snapshot, keeping persistence from reaching into feature state.
@MainActor
final class WorkbenchPersistenceStore: ObservableObject {
  typealias PrepareBackgroundSave =
    @Sendable (
      WorkbenchPersistence,
      WorkbenchSnapshot
    ) throws -> WorkbenchPreparedPersistenceSave
  typealias CommitBackgroundSave =
    @Sendable (
      WorkbenchPersistence,
      WorkbenchPreparedPersistenceSave
    ) throws -> WorkbenchPersistenceSaveResult

  let persistence: WorkbenchPersistence
  @Published private(set) var hasUnsavedChanges = false
  @Published private(set) var lastSaveError: String?
  @Published private(set) var recoveryMessage: String?
  @Published private(set) var isRecoveryWriteProtected = false
  private(set) var hasInstalledRecoverySnapshotPendingRelaunch = false
  @Published private(set) var successfulSaveSequence: UInt64 = 0
  @Published var status = "尚未保存"

  private var autosaveTask: Task<Void, Never>?
  private var activeBackgroundSave: WorkbenchBackgroundSaveRequest?
  private var pendingBackgroundSave: WorkbenchBackgroundSaveRequest?
  private let revisionState = WorkbenchPersistenceRevisionState()
  private let prepareBackgroundSave: PrepareBackgroundSave
  private let commitCoordinator: WorkbenchPersistenceCommitCoordinator

  init(
    persistence: WorkbenchPersistence,
    prepareBackgroundSave: @escaping PrepareBackgroundSave = { persistence, snapshot in
      try persistence.prepareSave(snapshot, reclaimUnreferencedAttachments: false)
    },
    commitBackgroundSave: @escaping CommitBackgroundSave = { persistence, preparedSave in
      try persistence.commit(preparedSave)
    }
  ) {
    self.persistence = persistence
    self.prepareBackgroundSave = prepareBackgroundSave
    self.commitCoordinator = WorkbenchPersistenceCommitCoordinator(
      commitBackgroundSave: commitBackgroundSave
    )
  }

  func loadWithRecovery() throws -> WorkbenchSnapshotLoadResult {
    try persistence.loadWithRecovery()
  }

  func setRecoveryMessage(_ message: String?) {
    recoveryMessage = message
  }

  func protectWritesForUnrecoverableSnapshot(message: String) {
    autosaveTask?.cancel()
    autosaveTask = nil
    advanceRevision()
    isRecoveryWriteProtected = true
    recoveryMessage = message
    lastSaveError = "必须先恢复备份或明确重置，当前工作台不会覆盖原始数据。"
    status = "恢复保护中：原始数据尚未被覆盖"
  }

  @discardableResult
  func resetAfterUnrecoverableSnapshot() throws -> URL {
    let archiveURL = try persistence.archiveUnrecoverableSnapshotFiles()
    advanceRevision()
    status = "已归档故障数据，正在保存空白工作台…"
    return archiveURL
  }

  func completeResetAfterUnrecoverableSnapshotWrite() {
    isRecoveryWriteProtected = false
    hasInstalledRecoverySnapshotPendingRelaunch = false
    recoveryMessage = nil
    lastSaveError = nil
  }

  @discardableResult
  func exportRecoveryFiles(to directoryURL: URL) throws -> URL {
    let exportURL = try persistence.exportRecoveryFiles(to: directoryURL)
    status = "恢复保护中：故障文件已导出"
    return exportURL
  }

  @discardableResult
  func installRecoverySnapshot(from sourceURL: URL) throws -> URL {
    let archiveURL = try persistence.installRecoverySnapshot(from: sourceURL)
    advanceRevision()
    hasInstalledRecoverySnapshotPendingRelaunch = true
    recoveryMessage = "恢复文件已安装。应用将重新启动并载入该快照。"
    lastSaveError = nil
    status = "恢复文件已安装，等待重新启动"
    return archiveURL
  }

  private func advanceRevision() {
    revisionState.advance()
    pendingBackgroundSave?.finish()
    pendingBackgroundSave = nil
  }

  func markStatus(_ value: String) {
    if value == "有未保存修改" {
      markUnsavedChanges()
      return
    }
    if status != value {
      status = value
    }
  }

  func markUnsavedChanges() {
    advanceRevision()
    if !hasUnsavedChanges {
      hasUnsavedChanges = true
    }
    if isRecoveryWriteProtected {
      status = "恢复保护中：原始数据尚未被覆盖"
    } else if status != "有未保存修改" {
      status = "有未保存修改"
    }
  }

  func saveImmediately(snapshot: WorkbenchSnapshot) {
    autosaveTask?.cancel()
    autosaveTask = nil
    markUnsavedChanges()
    guard !isRecoveryWriteProtected else { return }
    saveInBackground(snapshot: snapshot)
  }

  func saveImmediately(input: WorkbenchPersistenceSnapshotInput) {
    autosaveTask?.cancel()
    autosaveTask = nil
    markUnsavedChanges()
    guard !isRecoveryWriteProtected else { return }
    saveInBackground(input: input)
  }

  func flush(snapshot: WorkbenchSnapshot) -> Bool {
    autosaveTask?.cancel()
    autosaveTask = nil
    advanceRevision()
    if isRecoveryWriteProtected {
      status = "恢复保护中：原始数据尚未被覆盖"
      return true
    }
    guard hasUnsavedChanges else { return true }
    status = "正在保存…"
    persist(snapshot)
    return !hasUnsavedChanges
  }

  func flush(input: WorkbenchPersistenceSnapshotInput) -> Bool {
    autosaveTask?.cancel()
    autosaveTask = nil
    advanceRevision()
    if isRecoveryWriteProtected {
      status = "恢复保护中：原始数据尚未被覆盖"
      return true
    }
    guard hasUnsavedChanges else { return true }
    status = "正在保存…"
    persist(input)
    return !hasUnsavedChanges
  }

  /// Wait for this frozen revision without blocking the UI. A newer edit,
  /// recovery action, or cancelled caller must never receive a stale success.
  func flushInBackground(input: WorkbenchPersistenceSnapshotInput) async -> Bool {
    await checkpointInBackground(input: input) == .saved
  }

  func checkpointInBackground(input: WorkbenchPersistenceSnapshotInput) async
    -> WorkbenchAsyncCheckpointResult
  {
    guard !isRecoveryWriteProtected, !Task.isCancelled else { return .failed }
    saveImmediately(input: input)
    let expectedRevision = revisionState.current()
    let request = pendingBackgroundSave ?? activeBackgroundSave
    await request?.wait()
    guard !Task.isCancelled, !isRecoveryWriteProtected else { return .failed }
    guard revisionState.isCurrent(expectedRevision) else { return .superseded }
    return hasUnsavedChanges ? .failed : .saved
  }

  func scheduleAutosave(snapshot: @escaping @MainActor () -> WorkbenchSnapshot?) {
    autosaveTask?.cancel()
    markUnsavedChanges()
    guard !isRecoveryWriteProtected else { return }
    autosaveTask = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: 750_000_000)
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      self.autosaveTask = nil
      guard let snapshot = snapshot() else { return }
      self.saveInBackground(snapshot: snapshot)
    }
  }

  func scheduleAutosave(input: @escaping @MainActor () -> WorkbenchPersistenceSnapshotInput?) {
    markUnsavedChanges()
    enqueueAutosave(input: input)
  }

  /// A rejected staged write superseded any pending snapshot. Requeue the live
  /// state without replacing the failure feedback from that write.
  func resumeAutosaveAfterFailedCommit(
    input: @escaping @MainActor () -> WorkbenchPersistenceSnapshotInput?
  ) {
    guard hasUnsavedChanges else { return }
    enqueueAutosave(input: input)
  }

  private func enqueueAutosave(input: @escaping @MainActor () -> WorkbenchPersistenceSnapshotInput?)
  {
    autosaveTask?.cancel()
    guard !isRecoveryWriteProtected else { return }
    autosaveTask = Task { [weak self] in
      do {
        try await Task.sleep(nanoseconds: 750_000_000)
      } catch {
        return
      }
      guard !Task.isCancelled, let self else { return }
      self.autosaveTask = nil
      guard let input = input() else { return }
      self.saveInBackground(input: input)
    }
  }

  func recordFailure(_ error: Error) {
    hasUnsavedChanges = true
    lastSaveError = error.localizedDescription
    status = "保存失败：\(error.localizedDescription)"
  }

  func recordRecoveryFailure(_ error: Error) {
    lastSaveError = error.localizedDescription
    recoveryMessage = "恢复操作失败：\(error.localizedDescription)"
    status = "恢复保护中：请重新选择恢复操作"
  }

  func recordSuccess(backupWarning: String? = nil) {
    hasUnsavedChanges = false
    lastSaveError = backupWarning
    status = backupWarning == nil ? "已保存" : "已保存（备份失败）"
    if backupWarning == nil {
      successfulSaveSequence &+= 1
    }
  }

  func waitForCurrentBackgroundSave() async {
    let request = pendingBackgroundSave ?? activeBackgroundSave
    await request?.wait()
  }

  func waitForPendingSave() async {
    let pendingAutosave = autosaveTask
    await pendingAutosave?.value
    await waitForCurrentBackgroundSave()
  }

  private func saveInBackground(snapshot: WorkbenchSnapshot) {
    enqueueBackgroundSave(.snapshot(snapshot))
  }

  private func saveInBackground(input: WorkbenchPersistenceSnapshotInput) {
    enqueueBackgroundSave(.input(input))
  }

  private func enqueueBackgroundSave(_ payload: WorkbenchBackgroundSavePayload) {
    guard hasUnsavedChanges, !isRecoveryWriteProtected else { return }
    let request = WorkbenchBackgroundSaveRequest(
      payload: payload, revision: revisionState.current())
    status = "正在后台保存…"
    if activeBackgroundSave != nil {
      pendingBackgroundSave?.finish()
      pendingBackgroundSave = request
    } else {
      startBackgroundSave(request)
    }
  }

  private func startBackgroundSave(_ request: WorkbenchBackgroundSaveRequest) {
    guard revisionState.isCurrent(request.revision), !isRecoveryWriteProtected else {
      request.finish()
      return
    }
    activeBackgroundSave = request
    let payload = request.payload
    let expectedRevision = request.revision
    let persistence = persistence
    let prepareBackgroundSave = prepareBackgroundSave
    let commitCoordinator = commitCoordinator
    let revisionState = revisionState
    Task.detached { [weak self] in
      let outcome: WorkbenchBackgroundCommitOutcome
      do {
        if !revisionState.isCurrent(expectedRevision) {
          outcome = .superseded
        } else {
          let snapshot: WorkbenchSnapshot
          switch payload {
          case .snapshot(let frozen): snapshot = frozen
          case .input(let frozen): snapshot = persistence.snapshot(from: frozen)
          }
          // Only one request prepares/commits at a time. New requests replace
          // the pending value before its normalization or encoding begins.
          let prepared = try prepareBackgroundSave(persistence, snapshot)
          outcome = commitCoordinator.commit(
            prepared, persistence: persistence, expectedRevision: expectedRevision,
            revisionState: revisionState)
        }
      } catch {
        outcome = .attempted(
          .failure(WorkbenchBackgroundSaveError(message: error.localizedDescription)),
          revisionWasCurrentAfterAttempt: revisionState.isCurrent(expectedRevision)
        )
      }
      if let self {
        await self.finishBackgroundSave(outcome, request: request)
      } else {
        await request.finish()
      }
    }
  }

  private func finishBackgroundSave(
    _ outcome: WorkbenchBackgroundCommitOutcome,
    request: WorkbenchBackgroundSaveRequest
  ) {
    guard activeBackgroundSave === request else { return }
    if revisionState.isCurrent(request.revision),
      case .attempted(let result, let revisionWasCurrentAfterAttempt) = outcome,
      revisionWasCurrentAfterAttempt
    {
      do {
        finish(try result.get())
      } catch {
        recordFailure(error)
      }
    }
    activeBackgroundSave = nil
    request.finish()
    if let next = pendingBackgroundSave {
      pendingBackgroundSave = nil
      startBackgroundSave(next)
    }
  }

  private func persist(_ snapshot: WorkbenchSnapshot) {
    do {
      finish(
        try commitCoordinator.saveSynchronously(
          snapshot,
          persistence: persistence
        )
      )
    } catch {
      recordFailure(error)
    }
  }

  private func persist(_ input: WorkbenchPersistenceSnapshotInput) {
    do {
      finish(
        try commitCoordinator.saveSynchronously(
          input,
          persistence: persistence
        )
      )
    } catch {
      recordFailure(error)
    }
  }

  private func finish(_ result: WorkbenchPersistenceSaveResult) {
    switch result {
    case .saved:
      recordSuccess()
    case .savedWithoutBackup(let message):
      recordSuccess(backupWarning: message)
    }
  }
}
