import Foundation

/// Owns a background scheduler independently of the main-actor scheduler.
///
/// Explicit invalidation and replacement are serialized by the owning
/// `@MainActor` scheduler. The lease's deinitializer is a final fallback for
/// the case where the owner is released without an explicit stop.
final class WorkspaceBackupActivityLease {
  // Explicit invalidation/replacement is serialized on the main actor. During
  // deinit the lease has no concurrent owner references, so this final cleanup
  // cannot race an owner operation.
  private var scheduler: NSBackgroundActivityScheduler?

  init(_ scheduler: NSBackgroundActivityScheduler) {
    self.scheduler = scheduler
  }

  func invalidate() {
    scheduler?.invalidate()
    scheduler = nil
  }

  deinit {
    invalidate()
  }
}
