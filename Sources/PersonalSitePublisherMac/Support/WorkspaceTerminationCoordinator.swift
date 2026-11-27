import AppKit
import Foundation

/// Tracks active publishing sessions and secondary editors across windows so
/// app termination can prevent mid-flight Git push termination, restore temporary
/// publish draft flags, and flush/guard secondary editor changes.
@MainActor
final class WorkspaceTerminationCoordinator {
  static let shared = WorkspaceTerminationCoordinator()

  struct PublishHook {
    let isPublishing: @MainActor () -> Bool
    let cancelUnconfirmed: @MainActor () -> Void
  }

  struct SecondaryEditorHook {
    let hasUnsavedChanges: @MainActor () -> Bool
    let saveAllIfPossible: @MainActor () -> Bool
    let discardAndCleanup: @MainActor () -> Void
  }

  private var publishHooks: [UUID: PublishHook] = [:]
  private var secondaryEditorHooks: [UUID: SecondaryEditorHook] = [:]

  func registerPublishSession(
    id: UUID,
    isPublishing: @escaping @MainActor () -> Bool,
    cancelUnconfirmed: @escaping @MainActor () -> Void
  ) {
    publishHooks[id] = PublishHook(
      isPublishing: isPublishing,
      cancelUnconfirmed: cancelUnconfirmed
    )
  }

  func unregisterPublishSession(id: UUID) {
    publishHooks.removeValue(forKey: id)
  }

  func registerSecondaryEditor(
    id: UUID,
    hasUnsavedChanges: @escaping @MainActor () -> Bool,
    saveAllIfPossible: @escaping @MainActor () -> Bool = { false },
    discardAndCleanup: @escaping @MainActor () -> Void = {}
  ) {
    secondaryEditorHooks[id] = SecondaryEditorHook(
      hasUnsavedChanges: hasUnsavedChanges,
      saveAllIfPossible: saveAllIfPossible,
      discardAndCleanup: discardAndCleanup
    )
  }

  func unregisterSecondaryEditor(id: UUID) {
    secondaryEditorHooks.removeValue(forKey: id)
  }

  var hasActivePublish: Bool {
    publishHooks.values.contains { $0.isPublishing() }
  }

  func cancelUnconfirmedPublishWork() {
    for hook in Array(publishHooks.values) {
      if !hook.isPublishing() {
        hook.cancelUnconfirmed()
      }
    }
  }

  /// Attempts to save any auto-saveable secondary editors and reports whether
  /// any unsaved changes remain that require user confirmation before exit.
  func prepareSecondaryEditorsForTermination() -> Bool {
    var hasRemainingUnsavedWork = false
    for hook in Array(secondaryEditorHooks.values) where hook.hasUnsavedChanges() {
      if !hook.saveAllIfPossible() || hook.hasUnsavedChanges() {
        hasRemainingUnsavedWork = true
      }
    }
    return !hasRemainingUnsavedWork
  }

  func discardSecondaryEditorsOnConfirmedQuit() {
    for hook in Array(secondaryEditorHooks.values) {
      hook.discardAndCleanup()
    }
  }
}
