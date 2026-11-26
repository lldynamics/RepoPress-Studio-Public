import Foundation

/// Tracks live composer windows only for recovery ownership arbitration. It is
/// intentionally process-local: a fresh launch has no active owners, allowing
/// a restored window to claim a persisted orphan without deleting it.
@MainActor
final class MarkdownFrontMatterRecoveryWindowRegistry {
  static let shared = MarkdownFrontMatterRecoveryWindowRegistry()

  private var composersByWindow: [UUID: Set<UUID>] = [:]

  func register(_ windowID: UUID, composerID: UUID) {
    composersByWindow[windowID, default: []].insert(composerID)
  }

  func unregister(_ windowID: UUID, composerID: UUID) {
    composersByWindow[windowID]?.remove(composerID)
    if composersByWindow[windowID]?.isEmpty == true {
      composersByWindow.removeValue(forKey: windowID)
    }
  }

  var activeOwners: Set<UUID> { Set(composersByWindow.keys) }
}
