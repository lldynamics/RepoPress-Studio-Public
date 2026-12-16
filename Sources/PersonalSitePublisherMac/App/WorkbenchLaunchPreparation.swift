import Foundation
import PublishingBackupCore
import PublishingKnowledgeCore
import PublishingMarkdownCore
import PublishingWorkbenchCore

struct WorkbenchRuntimePaths: Sendable {
  let persistence: WorkbenchPersistence
  let knowledgeLibraryService: KnowledgeLibraryService
  let rssReaderFileURL: URL
  let managedAttachmentFileStore: ManagedAttachmentFileStore
  let workspaceBackupDirectoryURL: URL

  init(
    persistence: WorkbenchPersistence,
    knowledgeLibraryService: KnowledgeLibraryService,
    rssReaderFileURL: URL,
    managedAttachmentFileStore: ManagedAttachmentFileStore,
    workspaceBackupDirectoryURL: URL
  ) {
    self.persistence = persistence
    self.knowledgeLibraryService = knowledgeLibraryService
    self.rssReaderFileURL = rssReaderFileURL
    self.managedAttachmentFileStore = managedAttachmentFileStore
    self.workspaceBackupDirectoryURL = workspaceBackupDirectoryURL
  }

  init(layout: WorkbenchDataRootLayout) {
    self.init(
      persistence: WorkbenchPersistence(fileURL: layout.workbenchFileURL),
      knowledgeLibraryService: KnowledgeLibraryService(rootURL: layout.knowledgeLibraryURL),
      rssReaderFileURL: layout.rssReaderDatabaseURL,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: layout.managedAttachmentsURL
      ),
      workspaceBackupDirectoryURL: layout.rootURL.appendingPathComponent(
        WorkspaceBackupService.automaticBackupDirectoryName,
        isDirectory: true
      )
    )
  }
}

enum WorkbenchLaunchPreparation: Sendable {
  struct Ready: Sendable {
    let workspaceRestoreOutcome: WorkspaceBackupRestoreStartupOutcome
    let restoreOutcome: KnowledgeLibraryRestoreStartupOutcome
    fileprivate let persistence: WorkbenchPersistence

    func loadSnapshotSource() -> WorkbenchInitialSnapshotSource {
      do {
        return .preloaded(try persistence.loadWithRecovery())
      } catch {
        return .loadFailure(error.localizedDescription)
      }
    }
  }

  case ready(Ready)
  case blocked(String)

  static func applyWorkspaceRestore(_ paths: WorkbenchRuntimePaths)
    -> WorkspaceBackupRestoreStartupOutcome
  {
    WorkspaceBackupService.applyPendingRestoreIfNeeded(
      persistenceFileURL: paths.persistence.fileURL,
      knowledgeRootURL: paths.knowledgeLibraryService.rootURL,
      rssDatabaseURL: paths.rssReaderFileURL,
      attachmentRootURL: paths.managedAttachmentFileStore.rootDirectoryURL
    )
  }

  static func prepare(
    paths: WorkbenchRuntimePaths,
    safeMode: Bool,
    applyWorkspaceRestore: @Sendable (WorkbenchRuntimePaths) -> WorkspaceBackupRestoreStartupOutcome
  ) -> Self {
    let workspaceOutcome = safeMode ? .none : applyWorkspaceRestore(paths)
    // Check again after this launch's restore attempt, before any persistence
    // recovery or SQLite bootstrap can write to a partially restored workspace.
    do {
      if try WorkspaceBackupService.hasUnfinishedRestoreTransaction(
        persistenceFileURL: paths.persistence.fileURL
      ) {
        let detail: String
        if case .failed(let message) = workspaceOutcome {
          detail = message
        } else {
          detail = paths.persistence.fileURL.deletingLastPathComponent().path
        }
        return blockedRestore(detail)
      }
    } catch {
      return blockedRestore(error.localizedDescription)
    }

    let knowledgeOutcome: KnowledgeLibraryRestoreStartupOutcome
    if !safeMode, case .none = workspaceOutcome {
      knowledgeOutcome = KnowledgeLibraryService.applyPendingRestoreIfNeeded(
        rootURL: paths.knowledgeLibraryService.rootURL
      )
    } else {
      knowledgeOutcome = .none
    }
    return .ready(
      Ready(
        workspaceRestoreOutcome: workspaceOutcome,
        restoreOutcome: knowledgeOutcome,
        persistence: paths.persistence
      ))
  }

  private static func blockedRestore(_ detail: String) -> Self {
    .blocked(
      String(
        format: String(localized: "工作区恢复尚未完成，已暂停打开。请保留数据文件夹，并在修复磁盘权限或空间问题后重新打开。详情：%@"),
        detail
      ))
  }
}

/// Choosing which data folder the app opens: the fresh-install default, an
/// existing folder picked in Settings, and resolving a user's folder choice.
extension WorkbenchLaunchCoordinator {

  /// A setup preview owns no workspace. Publish a new sibling only after its
  /// selected restore package is staged, then remember it for the next launch.
  func prepareNewWorkspaceRestore(
    _ preview: StorageRestorePreview, categories: Set<WorkspaceBackupCategory>
  ) async throws {
    guard phase == .needsDataRoot, let pathStore else { throw CocoaError(.userCancelled) }
    let version = Self.currentApplicationVersion
    let target = preview.target
    let manifest = try await Task.detached(priority: .utility) {
      let fm = FileManager.default
      let staging = target.deletingLastPathComponent()
        .appendingPathComponent(".RepoPress-Restore-\(UUID().uuidString)", isDirectory: true)
      let layout = WorkbenchDataRootLayout(rootURL: staging)
      defer { StorageRestoreCommit.discardStagedPackage(at: staging) }
      let manifest = try WorkbenchDataRootManifestStore().initializeNewRoot(
        at: staging, appVersion: version)
      switch preview.content {
      case .workspace(let workspace):
        _ = try WorkspaceBackupService().stageSelectiveRestore(
          from: workspace.backupPreview.backupURL, categories: categories,
          to: WorkspaceBackupService.pendingRestoreURL(for: layout.workbenchFileURL),
          currentApplicationVersion: version, expectedManifest: workspace.manifest)
      case .library(let library):
        _ = try await KnowledgeLibraryService(rootURL: layout.knowledgeLibraryURL)
          .stageRestore(from: library.backupURL, expectedPreview: library)
      }
      try fm.moveItem(at: staging, to: target)
      return manifest
    }.value
    try pathStore.rememberRoot(target, dataID: manifest.dataID)
  }

  nonisolated static func availableDataRootURL(
    in parentURL: URL,
    reuseEmptyExistingRoot: Bool
  ) -> URL {
    let fileManager = FileManager.default
    let inspector = WorkbenchDataRootInspector()
    for index in 1...999 {
      let name = index == 1 ? "RepoPress Data" : "RepoPress Data \(index)"
      let candidate = parentURL.appendingPathComponent(name, isDirectory: true)
      if !fileManager.fileExists(atPath: candidate.path) {
        return candidate
      }
      if reuseEmptyExistingRoot && inspector.probe(at: candidate) == .new {
        return candidate
      }
    }
    return parentURL.appendingPathComponent(
      "RepoPress Data \(UUID().uuidString.prefix(8))",
      isDirectory: true
    )
  }

  func startBackgroundRefreshIfNeeded(
    for rssStore: RSSReaderStore,
    defaults: UserDefaults = .standard
  ) {
    // Restore the full-text policy before any refresh/retry timer can run.
    // Opening the RSS reader or its settings must not be required after launch.
    rssStore.isOfflineCacheFullTextEnabled =
      RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabled(defaults: defaults)
    configureRSSEcosystem(for: rssStore)
    guard CandidateWorkspaceIsolation.allowsBackgroundServices(isSafeMode: isSafeMode) else {
      // Safe mode must not start background work, even when the persisted
      // preference is enabled. Explicit manual refresh remains available.
      rssStore.stopBackgroundRefresh()
      return
    }
    rssStore.configureBackgroundRefresh(
      enabled: WorkspaceModuleVisibility.load(defaults: defaults).rssEnabled
        && RSSReaderUserPreferences.backgroundRefreshEnabled(defaults: defaults),
      interval: RSSReaderUserPreferences.backgroundRefreshIntervalSeconds(
        RSSReaderUserPreferences.backgroundRefreshIntervalMinutes(defaults: defaults)
      )
    )
  }

  func prepareLaunchFiles(
    _ paths: WorkbenchRuntimePaths, seed: (@Sendable (WorkbenchRuntimePaths) throws -> Void)?
  ) async throws {
    let root = paths.persistence.fileURL.deletingLastPathComponent().standardizedFileURL
    let existingLease = externalAccessLeases[root]
    let createDirectory = pathStore == nil
    // Even a nonblocking lease can involve slow filesystem access. Keep
    // the lease alive while seeding and through the subsequent restore.
    let lease = try await Task.detached(priority: .utility) {
      if createDirectory {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      }
      let lease = try existingLease ?? WorkbenchDataAccessLease(rootURL: root, access: .application)
      try seed?(paths)
      return lease
    }.value
    externalAccessLeases[root] = externalAccessLeases[root] ?? lease
  }

  func retainExternalAccessLease(for persistenceURL: URL) throws {
    let root = persistenceURL.deletingLastPathComponent().standardizedFileURL
    guard externalAccessLeases[root] == nil else { return }
    externalAccessLeases[root] = try WorkbenchDataAccessLease(rootURL: root, access: .application)
  }
  /// The app's coordinator: a fresh install uses the recommended data folder.
  static func production() -> WorkbenchLaunchCoordinator {
    WorkbenchLaunchCoordinator(firstLaunchDataRootParentURL: recommendedDataRootParentURL)
  }

  /// Reopen a healthy existing default. With no workspace, offer recovery before creation.
  func prepareFirstLaunchDataRoot() async {
    guard pathStore != nil, let parentURL = firstLaunchDataRootParentURL, !legacyDataAvailability()
    else {
      showDataRootSetup(
        message: String(localized: "打开以前的工作区、从备份恢复，或新建工作区。")
      )
      return
    }
    let defaultRootURL = parentURL.appendingPathComponent("RepoPress Data", isDirectory: true)
    let (probe, multipleRoots) = await Task.detached(priority: .utility) {
      Self.probeFirstLaunchRoots(defaultRootURL, in: parentURL)
    }.value
    guard !Task.isCancelled else { return }
    if multipleRoots {
      showDataRootSetup(message: String(localized: "所选位置包含多个数据文件夹，请打开其中一个并直接选择它。"))
      return
    }
    switch probe {
    case .existing, .incompatible(.declaredComponentMissing):
      await restoreExistingDataRoot(at: defaultRootURL)
    case .incompatible(let reason):
      showDataRootSetup(message: friendlyMessage(for: reason), severity: .error)
    case .new:
      showDataRootSetup(message: String(localized: "打开以前的工作区、从备份恢复，或新建工作区。"))
    }
  }

  /// Remembers another existing data folder chosen in Settings. The current
  /// workspace is saved first and stays unchanged; the chosen folder opens on
  /// the next launch, so nothing is copied or merged.
  func switchToExistingDataRoot(at selectedURL: URL) async -> URL? {
    guard let pathStore, let store, let rssStore else {
      dataRootMessage = String(localized: "当前数据文件夹尚未准备完成，无法更改位置。")
      return nil
    }
    guard !store.knowledge.isBusy,
      !rssStore.isRefreshing,
      !store.workspaceBackupScheduler.isRunning
    else {
      dataRootMessage = String(localized: "资料库、RSS 刷新或备份仍在运行，请完成后再更改存储位置。")
      return nil
    }
    guard let rootURL = await resolveSwitchDestination(at: selectedURL) else { return nil }
    let probe: WorkbenchDataRootProbeResult
    do {
      probe = try await Self.probeSelectedDataRoot(at: rootURL)
    } catch {
      dataRootMessage = friendlyMessage(for: error)
      return nil
    }
    guard case .existing(let manifest) = probe else {
      if case .incompatible(let reason) = probe {
        dataRootMessage = friendlyMessage(for: reason)
      } else {
        dataRootMessage = String(localized: "所选位置不是 RepoPress 数据文件夹，请直接选择数据文件夹。")
      }
      return nil
    }
    guard store.flushPendingChanges() else {
      dataRootMessage = String(localized: "仍有修改未能保存，未更改存储位置。请先解决保存错误。")
      return nil
    }
    do {
      try retainExternalAccessLease(for: WorkbenchDataRootLayout(rootURL: rootURL).workbenchFileURL)
      try pathStore.rememberRoot(rootURL, dataID: manifest.dataID)
      dataRootMessage = nil
      return rootURL
    } catch {
      dataRootMessage = friendlyMessage(for: error)
      return nil
    }
  }

  func resolveSwitchDestination(at selectedURL: URL) async -> URL? {
    let selection = await Task.detached(priority: .utility) {
      Self.resolveDataRootSelection(selectedURL)
    }.value
    let rootURL: URL
    switch selection {
    case .root(let url):
      rootURL = url
    case .multipleRoots:
      dataRootMessage = String(localized: "所选位置包含多个数据文件夹，请打开其中一个并直接选择它。")
      return nil
    case .notFound(.incompatible(let reason)):
      dataRootMessage = friendlyMessage(for: reason)
      return nil
    case .notFound:
      dataRootMessage = String(localized: "所选位置不是 RepoPress 数据文件夹，请直接选择数据文件夹。")
      return nil
    }
    guard rootURL.path != dataRootPath else {
      dataRootMessage = String(localized: "已在使用这个数据文件夹。")
      return nil
    }
    return rootURL
  }

  enum DataRootSelectionResolution: Sendable {
    case root(URL)
    case multipleRoots
    case notFound(WorkbenchDataRootProbeResult)
  }

  nonisolated static func probeSelectedDataRoot(at root: URL) async throws
    -> WorkbenchDataRootProbeResult
  {
    _ = try await recoverInterruptedDataRoot(at: WorkbenchDataRootLayout(rootURL: root))
    return await Task.detached(priority: .utility) { WorkbenchDataRootInspector().probe(at: root) }
      .value
  }

  nonisolated static func recoverInterruptedDataRoot(at layout: WorkbenchDataRootLayout)
    async throws -> Bool
  {
    try await Task.detached(priority: .utility) {
      guard
        try WorkspaceBackupService.hasUnfinishedRestoreTransaction(
          persistenceFileURL: layout.workbenchFileURL)
      else { return false }
      let lease = try WorkbenchDataAccessLease(rootURL: layout.rootURL, access: .externalWrite)
      let outcome = withExtendedLifetime(lease) {
        WorkspaceBackupService.recoverInterruptedRestoreIfNeeded(
          persistenceFileURL: layout.workbenchFileURL, knowledgeRootURL: layout.knowledgeLibraryURL,
          rssDatabaseURL: layout.rssReaderDatabaseURL,
          attachmentRootURL: layout.managedAttachmentsURL)
      }
      switch outcome {
      case .none: return false
      case .rolledBack: return true
      case .failed(let detail): throw WorkspaceBackupError.restoreFailed(detail)
      }
    }.value
  }

  /// First launch only needs to know whether the parent is ambiguous. A lone
  /// sibling must neither be opened nor have its manifest and components read.
  nonisolated static func probeFirstLaunchRoots(
    _ defaultRootURL: URL, in parentURL: URL,
    inspect: (URL) -> WorkbenchDataRootProbeResult = WorkbenchDataRootInspector().probe(at:)
  ) -> (probe: WorkbenchDataRootProbeResult, multipleRoots: Bool) {
    let probe = inspect(defaultRootURL)
    if case .multipleRoots = dataRootCandidates(at: parentURL, inspect: inspect) {
      return (probe, true)
    }
    return (probe, false)
  }

  enum DataRootCandidates {
    case direct(WorkbenchDataRootLayout, WorkbenchDataRootProbeResult)
    case child(WorkbenchDataRootLayout)
    case multipleRoots
    case notFound(WorkbenchDataRootProbeResult)
  }

  nonisolated static func resolveDataRootSelection(
    _ selectedURL: URL
  ) -> DataRootSelectionResolution {
    let inspector = WorkbenchDataRootInspector()
    switch dataRootCandidates(at: selectedURL, inspect: inspector.probe(at:)) {
    case .direct(let layout, let probe): return directRootSelection(layout, probe: probe)
    case .child(let layout):
      return directRootSelection(layout, probe: inspector.probe(at: layout.rootURL))
    case .multipleRoots: return .multipleRoots
    case .notFound(let probe): return .notFound(probe)
    }
  }

  private nonisolated static func dataRootCandidates(
    at selectedURL: URL, inspect: (URL) -> WorkbenchDataRootProbeResult
  ) -> DataRootCandidates {
    let standardizedURL = selectedURL.standardizedFileURL
    let selectedProbe = inspect(standardizedURL)
    let layout = WorkbenchDataRootLayout(rootURL: standardizedURL)
    guard case .incompatible(.missingManifestForNonEmptyRoot) = selectedProbe else {
      return .direct(layout, selectedProbe)
    }
    // A missing marker on a workspace must not redirect the user into a nested workspace.
    let payloads = [
      layout.workbenchFileURL, layout.workbenchRecordStoreURL, layout.knowledgeDatabaseURL,
      layout.rssReaderDatabaseURL,
    ]
    if payloads.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
      return .notFound(selectedProbe)
    }

    let childURLs: [URL]
    do {
      childURLs = try FileManager.default.contentsOfDirectory(
        at: standardizedURL,
        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      )
    } catch {
      return .notFound(selectedProbe)
    }

    return resolveChildRoots(childURLs, parentProbe: selectedProbe) { url in
      guard
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        values.isDirectory == true, values.isSymbolicLink != true
      else { return false }
      return FileManager.default.fileExists(
        atPath: WorkbenchDataRootLayout(rootURL: url).manifestURL.path)
    }
  }

  /// The second candidate makes selection ambiguous regardless of any later entries.
  nonisolated static func resolveChildRoots(
    _ children: [URL], parentProbe: WorkbenchDataRootProbeResult,
    isCandidate: (URL) -> Bool
  ) -> DataRootCandidates {
    var candidate: URL?
    for child in children where isCandidate(child) {
      guard candidate == nil else { return .multipleRoots }
      candidate = child
    }
    guard let candidate else { return .notFound(parentProbe) }
    return .child(WorkbenchDataRootLayout(rootURL: candidate))
  }

  private nonisolated static func directRootSelection(
    _ layout: WorkbenchDataRootLayout, probe: WorkbenchDataRootProbeResult
  ) -> DataRootSelectionResolution {
    switch probe {
    case .existing:
      return .root(layout.rootURL)
    case .incompatible(.declaredComponentMissing):
      // A restore transaction may have moved a live component into recovery.
      do {
        if try WorkspaceBackupService.hasUnfinishedRestoreTransaction(
          persistenceFileURL: layout.workbenchFileURL)
        {
          return .root(layout.rootURL)
        }
      } catch {
        return .notFound(probe)
      }
      return .notFound(probe)
    default:
      return .notFound(probe)
    }
  }
}

extension CandidateWorkspaceIsolation {
  static func makePastedImageStore() -> PastedImageFileStore {
    PastedImageFileStore(rootDirectoryURL: runtimeRoot?.appendingPathComponent("PastedImages"))
  }

  @MainActor
  static func coordinator() throws -> WorkbenchLaunchCoordinator? {
    guard
      let root = try validatedRoot(
        bundleID: Bundle.main.bundleIdentifier, info: Bundle.main.infoDictionary ?? [:])
    else { return nil }
    #if DEBUG
      disableBackgroundTransfers(defaults: .standard)
      let layout = WorkbenchDataRootLayout(rootURL: root)
      return WorkbenchLaunchCoordinator(
        persistence: WorkbenchPersistence(fileURL: layout.workbenchFileURL),
        knowledgeLibraryService: KnowledgeLibraryService(
          rootURL: layout.knowledgeLibraryURL, allowsCloudTransfers: false),
        rssReaderFileURL: layout.rssReaderDatabaseURL,
        managedAttachmentFileStore: ManagedAttachmentFileStore(
          rootDirectoryURL: layout.managedAttachmentsURL),
        workspaceBackupDirectoryURL: root.appendingPathComponent(
          WorkspaceBackupService.automaticBackupDirectoryName, isDirectory: true))
    #else
      throw IsolationError.invalidConfiguration
    #endif
  }

}

extension WorkbenchRuntimePaths {
  @MainActor
  func makeWorkbenchStore(
    snapshotSource: WorkbenchInitialSnapshotSource, safeMode: Bool
  ) -> WorkbenchStore {
    let credentials = WorkbenchLaunchDemoSupport.credentialStores()
    return WorkbenchStore(
      persistence: self.persistence,
      initialSnapshotSource: snapshotSource,
      safeMode: safeMode,
      freshWorkspaceSeedPolicy: (safeMode || CandidateWorkspaceIsolation.isActive)
        ? .blank : .softwareGuides,
      knowledgeLibraryService: self.knowledgeLibraryService,
      managedAttachmentFileStore: self.managedAttachmentFileStore,
      rssReaderFileURL: self.rssReaderFileURL,
      workspaceBackupDirectoryURL: self.workspaceBackupDirectoryURL,
      keychainTokenStore: credentials.ai,
      aiCredentialStore: CandidateWorkspaceIsolation.isActive
        ? AICredentialStore(
          keychainTokenStore: credentials.ai,
          localFileURL: self.persistence.fileURL.deletingLastPathComponent()
            .appendingPathComponent("synthetic-ai-credentials.json")) : nil,
      repositoryTokenStore: credentials.repository,
      deploymentTokenStore: credentials.deployment
    )
  }
}

extension WorkbenchLaunchCoordinator {
  @MainActor
  static func forCurrentLaunch() -> WorkbenchLaunchCoordinator {
    if CandidateWorkspaceIsolation.isActive {
      do {
        guard let coordinator = try CandidateWorkspaceIsolation.coordinator() else {
          fatalError("Synthetic workspace configuration is required")
        }
        return coordinator
      } catch {
        fatalError("Refusing candidate launch: synthetic workspace configuration is invalid")
      }
    }
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      if ScreenshotDemoDataService.isEnabledFromEnvironment {
        let surface = ScreenshotDemoDataService.requestedSurfaceFromEnvironment
        let environment = ProcessInfo.processInfo.environment
        return demo(
          fileURL: ScreenshotDemoDataService.defaultPersistenceURL,
          knowledgeRoot: surface == .knowledgeLibrary
            ? ScreenshotDemoDataService.configuredKnowledgeLibraryRootURL : nil,
          isUITest: environment[ScreenshotDemoDataService.uiTestEnvironmentKey] == "1"
        )
      } else {
        return WorkbenchLaunchCoordinator.production()
      }
    #else
      return WorkbenchLaunchCoordinator.production()
    #endif
  }

  #if DEBUG || SCREENSHOT_CAPTURE_BUILD
    // App.init resolves paths only. Build the isolated fixture after the
    // launch view appears, under the same lease as the rest of startup.
    static func demo(
      fileURL: URL, knowledgeRoot: URL?, isUITest: Bool,
      sessionRecovery: WorkbenchSessionRecovery? = nil
    ) -> WorkbenchLaunchCoordinator {
      let root = fileURL.deletingLastPathComponent()
      let library =
        knowledgeRoot ?? root.appendingPathComponent("KnowledgeLibrary", isDirectory: true)
      return WorkbenchLaunchCoordinator(
        persistence: WorkbenchPersistence(fileURL: fileURL),
        knowledgeLibraryService: KnowledgeLibraryService(rootURL: library),
        rssReaderFileURL: root.appendingPathComponent("RSSReader/reader.sqlite"),
        managedAttachmentFileStore: ManagedAttachmentFileStore(
          rootDirectoryURL: root.appendingPathComponent("ManagedAttachments", isDirectory: true)
        ),
        workspaceBackupDirectoryURL: root.appendingPathComponent(
          WorkspaceBackupService.automaticBackupDirectoryName, isDirectory: true),
        sessionRecovery: sessionRecovery,
        prepareExplicitFiles: { paths in
          try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
          try ScreenshotDemoDataService.preparePersistence(
            paths.persistence, resetsDraftRecovery: isUITest, discardsUnreadableFixture: isUITest)
        }
      )
    }
  #endif
}
