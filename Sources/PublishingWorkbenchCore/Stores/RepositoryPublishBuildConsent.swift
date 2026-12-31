import Foundation

/// The asynchronous consent boundary stays on MainActor; only snapshot/build work
/// is detached. A declined or stale request cannot restart an operation.
@MainActor
enum RepositoryPublishBuildConsent {
  static func runDetached<Value: Sendable>(
    _ operation: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try Task.checkCancellation()
    let task = Task.detached(priority: .userInitiated, operation: operation)
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  static func perform<Value: Sendable>(
    profile: SiteProfile, store: WorkbenchStore,
    handler: RepositoryPublishBuildConsentHandler?,
    checksResultContext: Bool = true,
    operation: @escaping @Sendable (RepositoryPublishBuildAuthorization?) throws -> Value
  ) async throws -> Value {
    func execute(_ authorization: RepositoryPublishBuildAuthorization?) async throws -> Value {
      try Task.checkCancellation()
      guard store.activeProfile == profile else {
        throw RepositoryPublishBuildAuthorizationError.cancelled
      }
      let value = try await runDetached { try operation(authorization) }
      if checksResultContext {
        try Task.checkCancellation()
        guard store.activeProfile == profile else {
          throw RepositoryPublishBuildAuthorizationError.cancelled
        }
      }
      return value
    }
    do {
      return try await execute(nil)
    } catch RepositoryPublishBuildAuthorizationError.required(let request) {
      try Task.checkCancellation()
      guard store.activeProfile == profile, let handler else {
        throw RepositoryPublishBuildAuthorizationError.required(request)
      }
      guard let authorization = await handler(request) else {
        throw RepositoryPublishBuildAuthorizationError.cancelled
      }
      try Task.checkCancellation()
      guard store.activeProfile == profile else {
        throw RepositoryPublishBuildAuthorizationError.cancelled
      }
      // Exactly one retry. Changed inputs need a fresh user-initiated review;
      // they cannot silently obtain a different grant from the same callback.
      return try await execute(authorization)
    }
  }
}
