import Combine
import Foundation

/// Binds repository content watching to the active workbench profile while
/// keeping profile changes out of the root view's high-frequency observation
/// path. Only low-frequency profile/active-profile publishers are
/// observed here.
@MainActor
public final class RepositoryContentChangeMonitorCoordinator: ObservableObject {
  private final class WeakCoordinatorBox {
    weak var value: RepositoryContentChangeMonitorCoordinator?

    init(_ value: RepositoryContentChangeMonitorCoordinator) {
      self.value = value
    }
  }

  private static var sharedByStore: [ObjectIdentifier: WeakCoordinatorBox] = [:]

  private final class EventSink: @unchecked Sendable {
    weak var owner: RepositoryContentChangeMonitorCoordinator?

    func notify(paths: [String]?) {
      Task { @MainActor [weak owner] in
        owner?.handleFileChange(paths: paths)
      }
    }
  }

  private struct WatchPath: Equatable {
    let repositoryRootPath: String
    let watchedPath: String
    let allowedRelativePrefixes: [String]
  }

  private unowned let store: WorkbenchStore
  private let eventSink: EventSink
  private let monitors: [RepositoryContentChangeMonitor]
  private var cancellables = Set<AnyCancellable>()
  private var isStarted = false
  private var activeClientIDs = Set<UUID>()
  private var needsFullDiscovery = true
  private enum ImportSlot: Hashable { case discovery }
  private let imports = RepositoryBackgroundTasks<ImportSlot, Void>()
  private var writingPreparations: Set<UUID> = []
  private var importPendingPaths = Set<String>()
  private var importPendingFullScan = false
  private var configurationTask: Task<Void, Never>?

  public init(store: WorkbenchStore) {
    self.store = store
    let eventSink = EventSink()
    self.eventSink = eventSink
    self.monitors = [
      RepositoryContentChangeMonitor { paths in eventSink.notify(paths: paths) }
    ]
    eventSink.owner = self
    observeProfileChanges()
  }

  deinit {
    for monitor in monitors {
      monitor.stop()
    }
  }

  public static func shared(store: WorkbenchStore) -> RepositoryContentChangeMonitorCoordinator {
    let key = ObjectIdentifier(store)
    sharedByStore = sharedByStore.filter { $0.value.value != nil }
    if let existing = sharedByStore[key]?.value {
      return existing
    }
    let coordinator = RepositoryContentChangeMonitorCoordinator(store: store)
    sharedByStore[key] = WeakCoordinatorBox(coordinator)
    return coordinator
  }

  public func start(clientID: UUID) {
    activeClientIDs.insert(clientID)
    guard !isStarted else {
      configureMonitorsIfNeeded()
      return
    }
    isStarted = true
    needsFullDiscovery = true
    configureMonitorsIfNeeded()
  }

  public func stop(clientID: UUID) {
    activeClientIDs.remove(clientID)
    guard activeClientIDs.isEmpty else { return }
    isStarted = false
    configurationTask?.cancel()
    configurationTask = nil
    cancelPendingImport()
    needsFullDiscovery = true
    for monitor in monitors {
      monitor.stop()
    }
  }

  /// Prevents automatic scanning and imports from competing with an explicit
  /// writing preparation. The caller registers the pause before its first await.
  func pauseAutomaticDiscoveryForWriting() -> UUID {
    let lease = UUID()
    if writingPreparations.isEmpty {
      if imports.task(for: .discovery) != nil {
        enqueueImport(repositoryPaths: nil)
      }
      imports.cancel(.discovery)
    }
    writingPreparations.insert(lease)
    return lease
  }

  func waitForAutomaticDiscoveryTasks() async {
    for task in imports.pendingTasks() { await task.value }
  }

  func resumeAutomaticDiscoveryAfterWriting(_ lease: UUID) {
    guard writingPreparations.remove(lease) != nil else { return }
    if writingPreparations.isEmpty {
      startPendingImport()
    }
  }

  /// Performs the initial/explicit automatic discovery using the full index
  /// path. File events use `requestImport(repositoryPaths:)` below instead.
  public func requestImport() {
    guard isStarted, !store.isSafeMode,
      needsFullDiscovery
    else { return }
    needsFullDiscovery = false
    requestImport(repositoryPaths: nil)
  }

  private func requestImport(repositoryPaths: [String]?) {
    guard isStarted, !store.isSafeMode else { return }
    // A full discovery subsumes deferred paths, including paths associated
    // with the old profile when the user changes sites while paused.
    enqueueImport(repositoryPaths: writingPreparations.isEmpty ? repositoryPaths : nil)
    startPendingImport()
  }

  private func enqueueImport(repositoryPaths: [String]?) {
    if let repositoryPaths {
      guard !importPendingFullScan else { return }
      importPendingPaths.formUnion(repositoryPaths)
    } else {
      importPendingFullScan = true
      importPendingPaths.removeAll()
    }
  }

  private func startPendingImport() {
    // Cancellation releases ownership immediately, but the former task can
    // still hold the publishing store's import context while it exits.
    guard isStarted, !store.isSafeMode, writingPreparations.isEmpty, configurationTask == nil,
      !imports.hasPendingTask(for: .discovery)
    else { return }

    let repositoryPaths: [String]?
    if importPendingFullScan {
      repositoryPaths = nil
    } else if !importPendingPaths.isEmpty {
      repositoryPaths = importPendingPaths.sorted()
    } else {
      return
    }
    importPendingFullScan = false
    importPendingPaths.removeAll()
    let profile = store.activeProfile
    _ = imports.start(for: .discovery) { [weak self] requestID in
      guard let self else { return }
      // The task registry releases this slot after the closure returns.
      defer { Task { @MainActor [weak self] in self?.startPendingImport() } }
      await performImport(requestID: requestID, profile: profile, repositoryPaths: repositoryPaths)
    }
  }

  private func performImport(requestID: UUID, profile: SiteProfile, repositoryPaths: [String]?)
    async
  {
    guard isCurrentImport(requestID, profile: profile),
      let completion = await store.repositoryStore.scanRepositoryForCompletion(store: store),
      isCurrentImport(requestID, profile: profile),
      completion.target.profile == profile,
      store.repositoryStore.isCurrentRepositoryScanCompletion(completion, store: store)
    else { return }

    if profile.resolvedAutomaticallyImportsNewRepositoryArticles {
      if let repositoryPaths {
        _ = await store.importMissingDraftsFromLocalRepository(
          repositoryPaths: repositoryPaths, expectedProfile: profile
        )
      } else {
        _ = await store.importMissingDraftsFromLocalRepository(expectedProfile: profile)
      }
    }
    guard isCurrentImport(requestID, profile: profile) else { return }
    store.invalidateBatchPublishPlanForRepositoryChange()
  }

  private func isCurrentImport(_ requestID: UUID, profile: SiteProfile) -> Bool {
    isStarted && !store.isSafeMode && writingPreparations.isEmpty && configurationTask == nil
      && imports.isCurrent(requestID, for: .discovery) && store.activeProfile == profile
  }

  func handleFileChange(paths: [String]?) {
    requestImport(repositoryPaths: paths)
  }

  private func observeProfileChanges() {
    store.publishingStore.$profiles
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in self?.scheduleConfiguration() }
      .store(in: &cancellables)
    store.publishingStore.$activeProfileID
      .removeDuplicates()
      .dropFirst()
      .sink { [weak self] _ in self?.scheduleConfiguration() }
      .store(in: &cancellables)
  }

  private func scheduleConfiguration() {
    guard isStarted, configurationTask == nil else { return }
    configurationTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await Task.yield()
      guard !Task.isCancelled else { return }
      self.configurationTask = nil
      self.cancelPendingImport()
      self.needsFullDiscovery = true
      self.configureMonitorsIfNeeded()
      self.requestImport()
    }
  }

  private func configureMonitorsIfNeeded() {
    let paths: [WatchPath]
    if isStarted,
      !store.isSafeMode
    {
      paths = repositoryContentWatchPaths(for: store.activeProfile)
    } else {
      paths = []
    }
    if paths.isEmpty {
      cancelPendingImport()
    }
    for (index, monitor) in monitors.enumerated() {
      guard paths.indices.contains(index) else {
        monitor.stop()
        continue
      }
      let path = paths[index]
      monitor.reconfigure(
        repositoryRootPath: path.repositoryRootPath,
        watchedPath: path.watchedPath,
        allowedRelativePrefixes: path.allowedRelativePrefixes
      )
    }
  }

  private func repositoryContentWatchPaths(for profile: SiteProfile) -> [WatchPath] {
    guard let rootURL = profile.localRepositoryRootURL else { return [] }
    let rootPath = rootURL.standardizedFileURL.path
    return [
      WatchPath(
        repositoryRootPath: rootPath,
        watchedPath: rootPath,
        // Repository-level watching is required for static/configuration and
        // Git metadata changes. Import still filters candidates to Markdown.
        allowedRelativePrefixes: []
      )
    ]
  }

  private func cancelPendingImport() {
    importPendingPaths.removeAll()
    importPendingFullScan = false
    imports.cancel(.discovery)
  }
}
