import Foundation
import PublishingGitCore

extension RepositoryStore {
  /// Reads one upstream article snapshot away from the main actor. The
  /// profile and repository service are value/sendable captures; only the
  /// result is returned to the actor for parsing and draft mutation.
  func remoteFileSnapshotAsync(
    profile: SiteProfile,
    repositoryPath: String
  ) async -> RepositoryFileSnapshot? {
    let repositoryService = repositoryService
    #if DEBUG
      let testHook = remoteFileSnapshotTestHook
      let testOverride = remoteFileSnapshotTestOverride
    #endif
    let work: Task<RepositoryFileSnapshot?, Never> = Task.detached(priority: .utility) {
      #if DEBUG
        guard !Task.isCancelled else { return nil }
        if let testHook {
          await testHook()
        }
        if let testOverride {
          return await testOverride()
        }
      #endif
      guard !Task.isCancelled else { return nil }
      return repositoryService.remoteFileSnapshot(
        profile: profile,
        repositoryPath: repositoryPath
      )
    }
    return await withTaskCancellationHandler(
      operation: {
        await work.value
      },
      onCancel: {
        work.cancel()
      })
  }

  /// Reads a frozen, already-normalized set of upstream article snapshots
  /// away from the main actor. The caller owns path filtering and ordering so
  /// the returned snapshots can be merged against the exact operation input.
  func remoteFileSnapshotsAsync(
    profile: SiteProfile,
    repositoryPaths: [String],
    upstream: LocalRepositoryUpstreamSnapshot? = nil
  ) async -> [RepositoryFileSnapshot] {
    let repositoryService = repositoryService
    #if DEBUG
      let testHook = remoteFileSnapshotTestHook
    #endif
    let work: Task<[RepositoryFileSnapshot], Never> = Task.detached(priority: .utility) {
      #if DEBUG
        guard !Task.isCancelled else { return [] }
        if let testHook {
          await testHook()
        }
      #endif
      guard !Task.isCancelled else { return [] }
      if let upstream {
        return repositoryService.authorizedRemoteFileSnapshots(
          profile: profile, repositoryPaths: repositoryPaths, upstream: upstream,
          cancellationCheck: { Task.isCancelled })
      }
      return repositoryService.remoteFileSnapshots(
        profile: profile,
        repositoryPaths: repositoryPaths,
        cancellationCheck: { Task.isCancelled }
      )
    }
    return await withTaskCancellationHandler(
      operation: {
        await work.value
      },
      onCancel: {
        work.cancel()
      })
  }

}
