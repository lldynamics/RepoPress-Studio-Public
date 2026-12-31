import Combine
import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingGitCore
import PublishingSyncCore

@MainActor
public final class RepositoryStore: ObservableObject {
  let repositoryService: LocalRepositoryService
  let repositoryTokenStore: KeychainTokenStore
  @Published var remotePublicationEvidence: RepositoryRemotePublicationEvidence?
  let remoteRepositoryPublishService: RemoteRepositoryPublishService
  private let repositorySyncCommandBuilder: RepositorySyncCommandBuilder

  @Published public internal(set) var repositoryReport: RepositoryScanReport?
  @Published public internal(set) var repositoryMergeConflictSession:
    RepositoryMergeConflictSession?
  @Published public internal(set) var repositoryRebaseRecoveryContext:
    RepositoryRebaseRecoveryContext?
  @Published public internal(set) var repositoryRebaseRecoveryDiagnostic: String?
  @Published public internal(set) var repositoryScanState: RepositoryScanState
  @Published public internal(set) var localRepositoryBranches: [RepositoryBranch]
  @Published public internal(set) var localRepositoryRecentCommits: [RepositoryCommitInfo]
  @Published public internal(set) var localRepositoryReleaseHistory:
    RepositoryReleaseHistorySnapshot
  @Published public internal(set) var repositoryTokenAvailability: KeychainTokenAvailability
  @Published public internal(set) var remoteRepositoryAccessCheck: RemoteRepositoryAccessCheck?
  @Published public internal(set) var remoteRepositoryAccessCheckByProfileID:
    [UUID: RemoteRepositoryAccessCheck]
  @Published public internal(set) var remoteRepositoryCreationResult:
    RemoteRepositoryCreationResult?
  @Published public internal(set) var remoteRepositoryPublishResult: RemoteRepositoryPublishResult?
  @Published public internal(set) var remoteRepositoryPublishProgress:
    RemoteRepositoryPublishProgress?
  @Published public internal(set) var remoteRepositoryRollbackResult:
    RemoteRepositoryRollbackResult?
  @Published public internal(set) var remoteRepositoryReviewWithdrawalResult:
    RemoteRepositoryReviewWithdrawalResult?
  @Published public internal(set) var isRemoteRepositoryChecking: Bool
  @Published public internal(set) var isRemoteRepositoryPublishing: Bool
  @Published public internal(set) var isLocalRepositoryBranchOperationRunning: Bool
  @Published public internal(set) var repositoryAutoSyncSettings: RepositoryAutoSyncSettings {
    didSet {
      guard let profileID = boundAutomationProfileID else { return }
      repositoryAutoSyncSettingsByProfileID[profileID] = repositoryAutoSyncSettings
    }
  }
  @Published public internal(set) var repositoryAutoSyncState: RepositoryAutoSyncState {
    didSet {
      guard let profileID = boundAutomationProfileID else { return }
      repositoryAutoSyncStateByProfileID[profileID] = repositoryAutoSyncState
    }
  }
  @Published public internal(set) var repositoryAutoSyncSettingsByProfileID:
    [UUID: RepositoryAutoSyncSettings]
  @Published public internal(set) var repositoryAutoSyncStateByProfileID:
    [UUID: RepositoryAutoSyncState]
  private var repositoryReportProfileID: UUID?
  private var repositoryMergeConflictProfileID: UUID?
  var repositoryRebaseRecoveryProfileID: UUID?
  private var repositoryScanProfileID: UUID?
  private let repositoryScanTasks = RepositoryBackgroundTasks<UUID, RepositoryScanCompletion?>()
  private var repositoryScanRunID: UUID?
  private var repositoryScanWork: (id: UUID, task: Task<RepositoryScanSnapshot?, Never>)?
  let repositoryDifferentialPreview = RepositoryDifferentialPreview()
  var repositoryLineDiffReportRevision: UUID { repositoryDifferentialPreview.revision }
  let repositoryAutoSyncTasks = RepositoryBackgroundTasks<
    RepositoryAutoSyncTaskScope, Bool
  >()
  /// Synchronization owns the local worktree mutation boundary. Public scans
  /// and polling must not observe its temporary stash/rebase/restore state.
  private(set) var isRepositorySafeSyncOperationRunning = false
  private var remoteRepositoryCheckContext: RemoteRepositoryOperationContext?
  private(set) var boundAutomationProfileID: UUID?
  #if DEBUG
    // Test-only barrier for exercising stale-result invalidation without a real Git race.
    var repositoryAutoSyncBeforeRunTestHook: ((UUID) async -> Void)?
    var repositoryScanBeforeApplyingTestHook: (() async -> Void)?
    var repositoryScanBeforeReconcileTestHook: (() async -> Void)?
    // Test-only barrier for proving that remote article imports validate the
    // active profile after detached snapshot work has completed.
    var remoteFileSnapshotTestHook: (@Sendable () async -> Void)?
    var remoteFileSnapshotTestOverride: (@Sendable () async -> RepositoryFileSnapshot?)?
    // Test-only barrier immediately before a foreground auto-sync is allowed
    // to import remote article snapshots into the draft store.
    var repositoryAutoSyncBeforeImportTestHook: (() async -> Void)?
  #endif

  init(
    repositoryReport: RepositoryScanReport? = nil,
    repositoryMergeConflictSession: RepositoryMergeConflictSession? = nil,
    repositoryRebaseRecoveryContext: RepositoryRebaseRecoveryContext? = nil,
    repositoryRebaseRecoveryDiagnostic: String? = nil,
    repositoryScanState: RepositoryScanState = .idle,
    localRepositoryBranches: [RepositoryBranch] = [],
    localRepositoryRecentCommits: [RepositoryCommitInfo] = [],
    localRepositoryReleaseHistory: RepositoryReleaseHistorySnapshot = .init(),
    repositoryTokenAvailability: KeychainTokenAvailability = KeychainTokenAvailability(
      hasToken: false),
    remoteRepositoryAccessCheck: RemoteRepositoryAccessCheck? = nil,
    remoteRepositoryAccessCheckByProfileID: [UUID: RemoteRepositoryAccessCheck] = [:],
    remoteRepositoryCreationResult: RemoteRepositoryCreationResult? = nil,
    remoteRepositoryPublishResult: RemoteRepositoryPublishResult? = nil,
    remoteRepositoryPublishProgress: RemoteRepositoryPublishProgress? = nil,
    remoteRepositoryRollbackResult: RemoteRepositoryRollbackResult? = nil,
    remoteRepositoryReviewWithdrawalResult: RemoteRepositoryReviewWithdrawalResult? = nil,
    isRemoteRepositoryChecking: Bool = false,
    isRemoteRepositoryPublishing: Bool = false,
    isLocalRepositoryBranchOperationRunning: Bool = false,
    repositoryAutoSyncSettings: RepositoryAutoSyncSettings = .default,
    repositoryAutoSyncState: RepositoryAutoSyncState = .idle,
    repositoryAutoSyncSettingsByProfileID: [UUID: RepositoryAutoSyncSettings] = [:],
    repositoryAutoSyncStateByProfileID: [UUID: RepositoryAutoSyncState] = [:],
    activeProfileID: UUID? = nil,
    repositoryService: LocalRepositoryService = LocalRepositoryService(),
    repositoryTokenStore: KeychainTokenStore = KeychainTokenStore(
      service: KeychainCredentialServices.repository),
    remoteRepositoryPublishService: RemoteRepositoryPublishService =
      RemoteRepositoryPublishService(),
    repositorySyncCommandBuilder: RepositorySyncCommandBuilder = RepositorySyncCommandBuilder()
  ) {
    self.repositoryService = repositoryService
    self.repositoryTokenStore = repositoryTokenStore
    self.remoteRepositoryPublishService = remoteRepositoryPublishService
    self.repositorySyncCommandBuilder = repositorySyncCommandBuilder
    self.repositoryReport = repositoryReport
    self.repositoryMergeConflictSession = repositoryMergeConflictSession
    self.repositoryRebaseRecoveryContext = repositoryRebaseRecoveryContext
    self.repositoryRebaseRecoveryDiagnostic = repositoryRebaseRecoveryDiagnostic
    self.repositoryScanState = repositoryScanState
    self.localRepositoryBranches = localRepositoryBranches
    self.localRepositoryRecentCommits = localRepositoryRecentCommits
    self.localRepositoryReleaseHistory = localRepositoryReleaseHistory
    self.repositoryTokenAvailability = repositoryTokenAvailability
    self.remoteRepositoryAccessCheckByProfileID = remoteRepositoryAccessCheckByProfileID
    self.remoteRepositoryAccessCheck =
      activeProfileID.flatMap {
        remoteRepositoryAccessCheckByProfileID[$0]
      } ?? remoteRepositoryAccessCheck
    self.remoteRepositoryCreationResult = remoteRepositoryCreationResult
    self.remoteRepositoryPublishResult = remoteRepositoryPublishResult
    self.remoteRepositoryPublishProgress = remoteRepositoryPublishProgress
    self.remoteRepositoryRollbackResult = remoteRepositoryRollbackResult
    self.remoteRepositoryReviewWithdrawalResult = remoteRepositoryReviewWithdrawalResult
    self.isRemoteRepositoryChecking = isRemoteRepositoryChecking
    self.isRemoteRepositoryPublishing = isRemoteRepositoryPublishing
    self.isLocalRepositoryBranchOperationRunning = isLocalRepositoryBranchOperationRunning
    self.repositoryAutoSyncSettingsByProfileID = repositoryAutoSyncSettingsByProfileID
    self.repositoryAutoSyncStateByProfileID = repositoryAutoSyncStateByProfileID
    self.repositoryAutoSyncSettings =
      activeProfileID.flatMap {
        repositoryAutoSyncSettingsByProfileID[$0]
      } ?? repositoryAutoSyncSettings
    self.repositoryAutoSyncState =
      activeProfileID.flatMap {
        repositoryAutoSyncStateByProfileID[$0]
      } ?? repositoryAutoSyncState
    self.boundAutomationProfileID = activeProfileID
    repositoryReportProfileID = nil
    repositoryMergeConflictProfileID = repositoryMergeConflictSession == nil ? nil : activeProfileID
    repositoryRebaseRecoveryProfileID =
      repositoryRebaseRecoveryContext == nil ? nil : activeProfileID
    repositoryScanProfileID = nil
  }

  public func repositoryReport(for profile: SiteProfile, store: WorkbenchStore)
    -> RepositoryScanReport?
  {
    guard let repositoryReport else { return nil }
    if let repositoryReportProfileID, repositoryReportProfileID != profile.id {
      return nil
    }
    guard let configuredIdentity = LocalRepositoryIdentity(profile: profile) else {
      return repositoryReportProfileID == profile.id ? repositoryReport : nil
    }
    return LocalRepositoryIdentity(rootPath: repositoryReport.rootPath) == configuredIdentity
      ? repositoryReport
      : nil
  }

  public func repositoryMergeConflictSession(
    for profile: SiteProfile,
    store: WorkbenchStore
  ) -> RepositoryMergeConflictSession? {
    guard let repositoryMergeConflictSession,
      let repositoryMergeConflictProfileID,
      repositoryMergeConflictProfileID == profile.id
    else {
      return nil
    }
    guard let configuredIdentity = LocalRepositoryIdentity(profile: profile) else {
      return nil
    }
    return LocalRepositoryIdentity(rootPath: repositoryMergeConflictSession.rootPath)
      == configuredIdentity
      ? repositoryMergeConflictSession
      : nil
  }

  public func repositoryRebaseRecoveryContext(
    for profile: SiteProfile
  ) -> RepositoryRebaseRecoveryContext? {
    guard let repositoryRebaseRecoveryContext,
      repositoryRebaseRecoveryProfileID == profile.id,
      let rootURL = profile.localRepositoryRootURL,
      repositoryRebaseRecoveryContext.repositoryRoot
        == rootURL.standardizedFileURL.resolvingSymlinksInPath().path,
      repositoryRebaseRecoveryContext.branch == profile.branch.trimmedForPublishing
    else {
      return nil
    }
    return repositoryRebaseRecoveryContext
  }

  public func scanRepositoryAsync(store: WorkbenchStore) async {
    _ = await scanRepositoryForCompletion(store: store)
  }

  func scanRepositoryForCompletion(store: WorkbenchStore) async -> RepositoryScanCompletion? {
    guard !isRepositorySafeSyncOperationRunning, !store.isRemoteConflictResolutionRunning else {
      return nil
    }
    return await scanRepositoryAsync(store: store, autoSyncRunID: nil)
  }

  func isCurrentRepositoryScanCompletion(
    _ completion: RepositoryScanCompletion, store: WorkbenchStore
  ) -> Bool {
    !Task.isCancelled && repositoryScanRunID == completion.id
      && completion.target.matches(store.activeProfile)
  }

  @discardableResult
  func scanRepositoryAsync(
    store: WorkbenchStore,
    autoSyncRunID: UUID?
  ) async -> RepositoryScanCompletion? {
    guard !Task.isCancelled else { return nil }
    let profile = store.activeProfile
    let profileID = profile.id
    let autoSyncScope = RepositoryAutoSyncTaskScope.foreground(profileID)
    let verifyRemote = autoSyncRunID == nil || repositoryAutoSyncSettings.fetchBeforeScan
    if let autoSyncRunID {
      guard repositoryAutoSyncTasks.isCurrent(autoSyncRunID, for: autoSyncScope) else { return nil }
    } else {
      repositoryAutoSyncTasks.cancel(autoSyncScope)
    }
    remotePublicationEvidence = nil
    repositoryScanTasks.cancelAll()
    repositoryScanWork?.task.cancel()
    let target = SiteOperationConfirmationTarget(profile: profile)
    let repositoryService = repositoryService
    let recoveryArchiveDirectoryURL =
      store.persistenceStore.persistence.recoveryArchiveDirectoryURL
    let previousScanWork = repositoryScanWork?.task
    let workID = UUID()
    repositoryScanRunID = workID
    let scanWork: Task<RepositoryScanSnapshot?, Never> = Task.detached(priority: .utility) {
      if let previousScanWork {
        _ = await previousScanWork.value
      }
      return RepositoryScanSnapshot.scan(
        profile: profile, repositoryService: repositoryService,
        recoveryArchiveDirectoryURL: recoveryArchiveDirectoryURL
      )
    }
    repositoryScanWork = (workID, scanWork)
    let scanTask = repositoryScanTasks.start(for: profileID, id: workID) { [weak self] runID in
      let snapshot = await awaitRepositoryWork(scanWork)
      guard let self else { return nil }
      if repositoryScanWork?.id == workID { repositoryScanWork = nil }
      defer {
        if repositoryScanTasks.ownsSlot(runID, for: profileID), repositoryScanState.isScanning {
          repositoryScanState = .idle
        }
      }
      @MainActor func isCurrent() -> Bool {
        repositoryScanTasks.isCurrent(runID, for: profileID)
          && target.matches(store.activeProfile)
          && (autoSyncRunID.map { repositoryAutoSyncTasks.isCurrent($0, for: autoSyncScope) }
            ?? true)
      }
      #if DEBUG
        if let hook = repositoryScanBeforeApplyingTestHook { await hook() }
      #endif
      guard let snapshot, isCurrent() else { return nil }
      replaceRepositoryReport(snapshot.report, profileID: profileID)
      repositoryMergeConflictSession = snapshot.mergeConflictSession
      repositoryMergeConflictProfileID = profileID
      repositoryRebaseRecoveryContext = snapshot.rebaseRecoveryContext
      repositoryRebaseRecoveryDiagnostic = snapshot.rebaseRecoveryDiagnostic
      repositoryRebaseRecoveryProfileID = profileID
      localRepositoryBranches = snapshot.branches
      localRepositoryRecentCommits = snapshot.recentCommits
      localRepositoryReleaseHistory = snapshot.releaseHistory
      repositoryScanState = .finished(report: snapshot.report)
      store.publishingStore.removeDraftPublishPreviewSnapshots(forProfileID: profileID)
      store.publishingStore.refreshLocalSitePreviewPlan(
        for: store.activeProfile,
        repositoryReport: snapshot.report
      )
      store.runPreflight()
      store.refreshPublishPreviewInBackground(for: store.selectedDraft)
      await store.publishingStore.waitForPublishPreviewRefresh()
      #if DEBUG
        if let hook = repositoryScanBeforeReconcileTestHook { await hook() }
      #endif
      guard isCurrent() else { return nil }
      if verifyRemote {
        await reconcileExternalPublications(store: store, profile: profile)
      }
      guard isCurrent() else { return nil }
      return RepositoryScanCompletion(id: runID, target: target, report: snapshot.report)
    }
    repositoryScanProfileID = profileID
    repositoryScanState = .scanning()
    return await awaitRepositoryWork(scanTask)
  }

  public func cancelRepositoryScan() {
    repositoryScanRunID = nil
    if let boundAutomationProfileID {
      repositoryAutoSyncTasks.cancel(.foreground(boundAutomationProfileID))
    }
    repositoryScanTasks.cancelAll()
    repositoryScanWork?.task.cancel()
    repositoryScanState = .cancelled()
  }

  func replaceRepositoryReport(_ report: RepositoryScanReport?, profileID: UUID?) {
    repositoryDifferentialPreview.invalidate()
    repositoryReportProfileID = report == nil ? nil : profileID
    if report == nil {
      repositoryMergeConflictSession = nil
      repositoryMergeConflictProfileID = nil
      repositoryRebaseRecoveryContext = nil
      repositoryRebaseRecoveryDiagnostic = nil
      repositoryRebaseRecoveryProfileID = nil
    }
    repositoryReport = report
  }

  func repositoryScanState(for profileID: UUID) -> RepositoryScanState {
    guard let repositoryScanProfileID else { return repositoryScanState }
    return repositoryScanProfileID == profileID ? repositoryScanState : .idle
  }

  /// Owns both repository mutation locks for the entire async operation, including
  /// errors, cancellation, and early returns. Callers retain their existing stale
  /// profile checks before applying results.
  func withRepositorySafeSyncOperation<Result>(
    store: WorkbenchStore,
    unavailable: () throws -> Result,
    perform: @MainActor (LocalRepositoryOperationContext) async throws -> Result
  ) async rethrows -> Result {
    guard let context = beginRepositorySafeSyncOperation(store: store) else {
      return try unavailable()
    }
    defer { finishRepositorySafeSyncOperation(context, store: store) }
    return try await perform(context)
  }

  private func beginRepositorySafeSyncOperation(store: WorkbenchStore)
    -> LocalRepositoryOperationContext?
  {
    guard !isRepositorySafeSyncOperationRunning,
      !isRemoteRepositoryPublishing,
      !isRemoteRepositoryChecking,
      !isLocalRepositoryBranchOperationRunning,
      !store.isLocalRepositoryMutationRunning
    else {
      store.setPublishActionMessage(
        CoreL10n.text("已有仓库操作正在运行，请等待完成。"),
        status: .warning
      )
      return nil
    }

    let profile = store.activeProfile
    guard let operation = store.publishingStore.beginLocalRepositoryMutation(profile: profile)
    else {
      store.setPublishActionMessage(
        CoreL10n.text("已有本地仓库写入或提交任务正在运行，请等待完成。"),
        status: .warning
      )
      return nil
    }
    isRepositorySafeSyncOperationRunning = true
    isLocalRepositoryBranchOperationRunning = true
    return operation
  }

  private func finishRepositorySafeSyncOperation(
    _ operation: LocalRepositoryOperationContext,
    store: WorkbenchStore
  ) {
    guard isRepositorySafeSyncOperationRunning else { return }
    store.publishingStore.finishLocalRepositoryMutation(operation)
    isLocalRepositoryBranchOperationRunning = false
    isRepositorySafeSyncOperationRunning = false
  }

  func repositorySafeSyncOperationIsCurrent(
    _ operation: LocalRepositoryOperationContext,
    store: WorkbenchStore
  ) -> Bool {
    isRepositorySafeSyncOperationRunning && operation.stillMatches(store.activeProfile)
  }

  /// Invalidate publication first, then wait for repository work to leave Git.
  func cancelAndAwaitRepositoryBackgroundWorkForSafeSync(store: WorkbenchStore) async {
    repositoryScanRunID = nil
    let scanWork = repositoryScanWork?.task
    repositoryScanTasks.cancelAll()
    scanWork?.cancel()
    repositoryAutoSyncTasks.cancelAll()
    repositoryDifferentialPreview.invalidate()
    if repositoryScanState.isScanning {
      repositoryScanState = .cancelled()
    }
    for task in repositoryScanTasks.pendingTasks() { _ = await task.value }
    _ = await scanWork?.value
    for task in repositoryAutoSyncTasks.pendingTasks() { _ = await task.value }
    for task in repositoryDifferentialPreview.pendingTasks() { _ = await task.value }
    await store.waitForPendingSiteDraftFileWrites()
  }

  public func rememberRepositoryRootAsync(_ url: URL, store: WorkbenchStore) async {
    _ = await rememberRepositoryRootForCompletion(url, store: store)
  }

  func rememberRepositoryRootForCompletion(
    _ url: URL, store: WorkbenchStore
  ) async -> RepositoryScanCompletion? {
    var profile = store.activeProfile
    _ = profile.rememberLocalRepositoryRoot(url)
    store.updateActiveProfile(profile)
    let completion = await scanRepositoryForCompletion(store: store)
    store.save()
    return completion
  }

  public func repositorySyncCommandPlan(store: WorkbenchStore) -> RepositorySyncCommandPlan? {
    repositorySyncCommandBuilder.plan(
      report: repositoryReport(for: store.activeProfile, store: store),
      profile: store.activeProfile
    )
  }

  /// Rebinds the compatibility scalar view when the publishing UI changes
  /// sites. The previous scalar values are flushed before loading the target
  /// site's map entries, so a profile switch cannot move runtime state across
  /// sites.
  func setActiveProfile(_ profileID: UUID, validProfileIDs: Set<UUID>) {
    if let previous = boundAutomationProfileID, previous != profileID {
      repositoryScanRunID = nil
      repositoryAutoSyncTasks.cancel(.foreground(previous))
      repositoryScanTasks.cancel(previous)
      repositoryScanWork?.task.cancel()
      if repositoryScanState.isScanning { repositoryScanState = .idle }
      repositoryDifferentialPreview.invalidate()
    }
    repositoryAutoSyncTasks.cancelAll { !validProfileIDs.contains($0.profileID) }
    if let boundAutomationProfileID {
      repositoryAutoSyncSettingsByProfileID[boundAutomationProfileID] = repositoryAutoSyncSettings
      repositoryAutoSyncStateByProfileID[boundAutomationProfileID] = repositoryAutoSyncState
      if let remoteRepositoryAccessCheck {
        remoteRepositoryAccessCheckByProfileID[boundAutomationProfileID] =
          remoteRepositoryAccessCheck
      } else {
        remoteRepositoryAccessCheckByProfileID.removeValue(forKey: boundAutomationProfileID)
      }
    }
    repositoryAutoSyncSettingsByProfileID = repositoryAutoSyncSettingsByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    repositoryAutoSyncStateByProfileID = repositoryAutoSyncStateByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    remoteRepositoryAccessCheckByProfileID = remoteRepositoryAccessCheckByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    for profileID in validProfileIDs {
      repositoryAutoSyncSettingsByProfileID[profileID] =
        repositoryAutoSyncSettingsByProfileID[profileID] ?? .default
      repositoryAutoSyncStateByProfileID[profileID] =
        repositoryAutoSyncStateByProfileID[profileID] ?? .idle
    }
    boundAutomationProfileID = profileID
    repositoryAutoSyncSettings = repositoryAutoSyncSettingsByProfileID[profileID] ?? .default
    repositoryAutoSyncState = repositoryAutoSyncStateByProfileID[profileID] ?? .idle
    remoteRepositoryAccessCheck = remoteRepositoryAccessCheckByProfileID[profileID]
  }

  func remoteFileSnapshot(profile: SiteProfile, repositoryPath: String) -> RepositoryFileSnapshot? {
    repositoryService.remoteFileSnapshot(profile: profile, repositoryPath: repositoryPath)
  }

  public func resolveRepositoryMergeConflict(
    request: RepositoryMergeConflictResolutionRequest,
    store: WorkbenchStore
  ) async throws {
    let profile = store.activeProfile
    try await withRepositorySafeSyncOperation(
      store: store, unavailable: { throw RepositoryMergeConflictError.operationInProgress }
    ) { operation in

      await cancelAndAwaitRepositoryBackgroundWorkForSafeSync(store: store)
      let repositoryService = repositoryService
      let outcome = await Task.detached(priority: .userInitiated) {
        do {
          try repositoryService.resolveMergeConflict(
            profile: profile,
            request: request
          )
          return Result<Void, RepositoryMergeConflictError>.success(())
        } catch let error as RepositoryMergeConflictError {
          return Result<Void, RepositoryMergeConflictError>.failure(error)
        } catch {
          return Result<Void, RepositoryMergeConflictError>.failure(
            .writeFailed(error.localizedDescription)
          )
        }
      }.value

      guard repositorySafeSyncOperationIsCurrent(operation, store: store) else {
        throw RepositoryMergeConflictError.repositoryChanged
      }

      if case .failure(let error) = outcome {
        await scanRepositoryAsync(store: store, autoSyncRunID: nil)
        throw error
      }
      await scanRepositoryAsync(store: store, autoSyncRunID: nil)
    }
  }

  func persistRepositoryToken(_ token: String, for profile: SiteProfile) throws {
    try repositoryTokenStore.saveRepositoryToken(token, for: profile)
  }

  func removeRepositoryToken(for profile: SiteProfile) throws {
    try repositoryTokenStore.deleteRepositoryToken(for: profile)
  }

  func repositoryAccessToken(for profile: SiteProfile) throws -> String? {
    try repositoryTokenStore.repositoryToken(for: profile)
  }

  func repositoryTokenAvailability(for profile: SiteProfile) throws
    -> KeychainTokenAvailability
  {
    try repositoryTokenStore.repositoryTokenAvailability(for: profile)
  }

  func beginRemoteRepositoryCheck(
    profile: SiteProfile,
    store: WorkbenchStore
  ) -> RemoteRepositoryOperationContext? {
    guard remoteRepositoryCheckContext == nil,
      !store.isRemoteRepositoryPublishing,
      !isRepositorySafeSyncOperationRunning,
      !isLocalRepositoryBranchOperationRunning,
      !store.isLocalRepositoryMutationRunning
    else { return nil }
    let operation = RemoteRepositoryOperationContext(profile: profile)
    remoteRepositoryCheckContext = operation
    isRemoteRepositoryChecking = true
    return operation
  }

  func remoteRepositoryCheckIsCurrent(
    _ operation: RemoteRepositoryOperationContext,
    store: WorkbenchStore
  ) -> Bool {
    remoteRepositoryCheckContext == operation && operation.stillMatches(store.activeProfile)
  }

  func finishRemoteRepositoryCheck(_ operation: RemoteRepositoryOperationContext) {
    guard remoteRepositoryCheckContext == operation else { return }
    remoteRepositoryCheckContext = nil
    isRemoteRepositoryChecking = false
  }
}
