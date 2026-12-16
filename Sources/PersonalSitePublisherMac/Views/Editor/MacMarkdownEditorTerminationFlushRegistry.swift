import AppKit

/// Holds weak references to native editors and delayed session saves so the
/// AppKit termination delegate can drain both before WorkbenchStore establishes
/// its safe-exit snapshot.
@MainActor
enum MacMarkdownEditorTerminationFlushRegistry {
  private final class WeakCoordinator {
    weak var value: MacMarkdownTextView.Coordinator?
    let registrationOrder: UInt64

    init(_ value: MacMarkdownTextView.Coordinator, registrationOrder: UInt64) {
      self.value = value
      self.registrationOrder = registrationOrder
    }
  }

  private final class WeakSessionSave {
    weak var value: MacMarkdownEditorSessionSaveCoordinator?

    init(_ value: MacMarkdownEditorSessionSaveCoordinator) {
      self.value = value
    }
  }

  private static var sessionSaves: [ObjectIdentifier: WeakSessionSave] = [:]
  private static var coordinators: [ObjectIdentifier: WeakCoordinator] = [:]
  private static var nextRegistrationOrder: UInt64 = 0

  static func register(_ coordinator: MacMarkdownTextView.Coordinator) {
    coordinators = coordinators.filter { $0.value.value != nil }
    let id = ObjectIdentifier(coordinator)
    guard coordinators[id] == nil else { return }
    nextRegistrationOrder &+= 1
    coordinators[id] = WeakCoordinator(coordinator, registrationOrder: nextRegistrationOrder)
  }

  static func unregister(_ coordinator: MacMarkdownTextView.Coordinator) {
    coordinators.removeValue(forKey: ObjectIdentifier(coordinator))
  }

  static func register(_ sessionSave: MacMarkdownEditorSessionSaveCoordinator) {
    sessionSaves = sessionSaves.filter { $0.value.value != nil }
    sessionSaves[ObjectIdentifier(sessionSave)] = WeakSessionSave(sessionSave)
  }

  static func unregister(_ sessionSave: MacMarkdownEditorSessionSaveCoordinator) {
    sessionSaves.removeValue(forKey: ObjectIdentifier(sessionSave))
  }

  /// A restore may originate in a different window. Never discard a
  /// native edit that has not yet reached the shared draft buffer.
  static func hasUncommittedInput(for draftID: UUID) -> Bool {
    coordinators.values.contains { entry in
      guard let editor = entry.value, editor.currentDocumentID == draftID else { return false }
      return editor.pendingTextBindingValue != nil || editor.textView?.hasMarkedText() == true
        || editor.isAwaitingDocumentValidation || !editor.hasValidDocumentBodyMapping
        || editor.isWritingToolsSessionActive
    }
  }

  static func flushPendingWritesForTermination() {
    coordinators = coordinators.filter { $0.value.value != nil }
    // Repeated validation must visit windows in the same order. Multiple
    // windows can persist different session preferences for one draft.
    let activeCoordinators = coordinators.values
      .sorted { $0.registrationOrder < $1.registrationOrder }
      .compactMap(\.value)

    for coordinator in activeCoordinators {
      coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
      coordinator.onTerminationSessionFlush?()
    }
    // An ordinary binding flush may already have drained the native editor.
    // Session persistence has its own debounce and must be drained even when
    // there is no pending native text, or the editor has been dismantled.
    let activeSessionSaves = sessionSaves.values.compactMap(\.value)
    for sessionSave in activeSessionSaves {
      sessionSave.flush()
    }
    sessionSaves = sessionSaves.filter { $0.value.value != nil }
  }

  static func validate(_ savedState: () -> Bool) -> Bool {
    flushPendingWritesForTermination()
    return savedState()
  }
}

/// Owns one composer's delayed session snapshot. The commit closes over values
/// captured together with their draft ID, never a SwiftUI view whose binding can
/// already point at a different article when the delayed task resumes.
@MainActor
final class MacMarkdownEditorSessionSaveCoordinator {
  private(set) var draftID: UUID
  private(set) var isActive = true
  private var pendingCommit: (() -> Void)?
  private var task: Task<Void, Never>?
  private var generation: UInt64 = 0
  private let clock: any Clock<Duration>
  private var explicitSaveTask: Task<Void, Never>?
  private var explicitSaveID: UUID?

  init(draftID: UUID, clock: any Clock<Duration> = ContinuousClock()) {
    self.draftID = draftID
    self.clock = clock
  }

  func activate(for draftID: UUID) {
    if self.draftID != draftID {
      flush()
      cancelExplicitSave()
      self.draftID = draftID
    }
    isActive = true
  }

  func schedule(for draftID: UUID, commit: @escaping () -> Void) {
    guard isActive, self.draftID == draftID else { return }
    cancelPendingSave()
    pendingCommit = commit
    MacMarkdownEditorTerminationFlushRegistry.register(self)
    let expectedGeneration = generation
    let clock = clock
    task = Task { @MainActor [weak self] in
      do {
        try await clock.sleep(for: .milliseconds(220))
      } catch {
        return
      }
      guard !Task.isCancelled, let self,
        self.generation == expectedGeneration, self.draftID == draftID,
        self.isActive
      else { return }
      self.flush()
    }
  }

  func cancelPendingSave() {
    generation &+= 1
    task?.cancel()
    task = nil
    pendingCommit = nil
    MacMarkdownEditorTerminationFlushRegistry.unregister(self)
  }

  func flush() {
    let commit = pendingCommit
    // Clear and unregister before invoking client code: it may enqueue the
    // next snapshot, which must retain its own task and registry entry.
    cancelPendingSave()
    commit?()
  }

  func flush(
    for draftID: UUID,
    visibleDraftID: UUID,
    makeCurrentCommit: () -> (() -> Void)
  ) {
    guard self.draftID == draftID else { return }
    guard visibleDraftID == draftID else {
      // A draft Binding changes before SwiftUI delivers its onChange callback.
      // Only the outgoing snapshot is safe to use during that interval.
      flush()
      return
    }
    cancelPendingSave()
    makeCurrentCommit()()
  }

  func deactivate() {
    flush()
    cancelExplicitSave()
    isActive = false
  }

  func saveExplicitly(
    for draftID: UUID,
    save: @escaping @MainActor () async -> Bool,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    guard isActive, self.draftID == draftID else { return }
    cancelExplicitSave()
    let requestID = UUID()
    explicitSaveID = requestID
    explicitSaveTask = Task { [weak self] in
      let succeeded = await save()
      guard let self, !Task.isCancelled, self.isActive,
        self.draftID == draftID, self.explicitSaveID == requestID
      else { return }
      self.explicitSaveID = nil
      self.explicitSaveTask = nil
      completion(succeeded)
    }
  }

  func cancelExplicitSave() {
    explicitSaveID = nil
    explicitSaveTask?.cancel()
    explicitSaveTask = nil
  }

  func waitForExplicitSave() async {
    await explicitSaveTask?.value
  }

  func waitForPendingSave() async {
    await task?.value
  }
}
