import Foundation
import PublishingGitCore

private struct RepositoryLineDiffKey: Hashable {
  let reportRevision: UUID
  let isRemote: Bool
  let fileID: String
}

private enum RepositoryLineDiffCacheValue {
  case resolved(String?)

  var value: String? {
    switch self {
    case .resolved(let value): value
    }
  }
}

/// Owns the on-demand patches associated with the latest repository report.
@MainActor
final class RepositoryDifferentialPreview {
  fileprivate static let cacheLimit = 48
  // The same path can refer to different staged, working-tree, or upstream
  // content after a refresh.
  private(set) var revision = UUID()
  fileprivate var cache: [RepositoryLineDiffKey: RepositoryLineDiffCacheValue] = [:]
  fileprivate let tasks = RepositoryBackgroundTasks<RepositoryLineDiffKey, String?>()

  func invalidate() {
    revision = UUID()
    tasks.cancelAll()
    cache.removeAll(keepingCapacity: true)
  }

  func pendingTasks() -> [Task<String?, Never>] {
    tasks.pendingTasks()
  }
}

extension RepositoryStore {
  /// Loads a single file patch on demand.  Equal requests for the current
  /// report share one detached Git process, and both successful and empty
  /// results are cached until the next scan/report replacement.
  func loadLineDiff(
    for file: RepositoryChangedFile,
    isRemote: Bool,
    profile: SiteProfile,
    store: WorkbenchStore
  ) async -> String? {
    guard !isRepositorySafeSyncOperationRunning, !store.isRemoteConflictResolutionRunning,
      let report = repositoryReport(for: profile, store: store)
    else { return nil }
    let files = isRemote ? report.remoteChangedFiles : report.changedFiles
    // A completed request republishes the report with `lineDiff` filled in.
    // Callers may still hold the earlier summary value, so match Git's stable
    // file identity rather than value equality (which includes `lineDiff`).
    guard let currentFile = files.first(where: { $0.id == file.id }) else { return nil }
    if let lineDiff = currentFile.lineDiff {
      return lineDiff
    }

    let key = RepositoryLineDiffKey(
      reportRevision: repositoryLineDiffReportRevision,
      isRemote: isRemote,
      fileID: currentFile.id
    )
    if let cached = repositoryDifferentialPreview.cache[key] {
      return cached.value
    }

    if let inFlight = repositoryDifferentialPreview.tasks.task(for: key) {
      return await inFlight.value
    }
    let service = repositoryService
    let upstreamName = report.branchStatus?.upstreamName
    let target = SiteOperationConfirmationTarget(profile: profile)
    let task = repositoryDifferentialPreview.tasks.start(for: key) { [weak self] runID -> String? in
      let lineDiff = await awaitRepositoryWork(
        Task.detached(priority: .utility) { () -> String? in
          guard !Task.isCancelled else { return nil }
          return profile.withLocalRepositoryRootAccess { rootURL in
            if isRemote {
              guard let upstreamName else { return nil }
              return service.diffForRemoteChangedFile(
                currentFile,
                upstreamName: upstreamName,
                rootURL: rootURL
              )
            }
            return service.diffForChangedFile(currentFile, rootURL: rootURL)
          } ?? nil
        })
      guard let self, repositoryDifferentialPreview.tasks.isCurrent(runID, for: key),
        target.matches(store.activeProfile)
      else { return nil }
      if repositoryDifferentialPreview.cache.count >= RepositoryDifferentialPreview.cacheLimit {
        repositoryDifferentialPreview.cache.removeAll(keepingCapacity: true)
      }
      repositoryDifferentialPreview.cache[key] = .resolved(lineDiff)
      applyLineDiff(lineDiff, to: currentFile, isRemote: isRemote)
      return lineDiff
    }
    return await task.value
  }

  /// Updates the matching file in the current report. A file from a superseded
  /// report may be absent and must leave the current report untouched.
  func applyLineDiff(
    _ lineDiff: String?,
    to file: RepositoryChangedFile,
    isRemote: Bool
  ) {
    guard var report = repositoryReport else { return }
    if isRemote {
      guard let index = report.remoteChangedFiles.firstIndex(where: { $0.id == file.id }) else {
        return
      }
      report.remoteChangedFiles[index].lineDiff = lineDiff
    } else {
      guard let index = report.changedFiles.firstIndex(where: { $0.id == file.id }) else { return }
      report.changedFiles[index].lineDiff = lineDiff
    }
    repositoryReport = report
  }
}
