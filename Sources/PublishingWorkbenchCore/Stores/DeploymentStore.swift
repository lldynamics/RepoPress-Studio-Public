import Combine
import Foundation
import PublishingDomainContracts

@MainActor
public final class DeploymentStore: ObservableObject {
  static let deploymentStatusHistoryLimitPerRecord = 6
  static let reviewStatusPollingLimitPerProfile = 20
  static let reviewFailureSummaryLimit = 20

  let deploymentStatusService: DeploymentStatusService
  let deploymentTokenStore: KeychainTokenStore
  let remoteRepositoryPublishService: RemoteRepositoryPublishService
  let repositoryTokenStore: KeychainTokenStore
  let releaseLedgerService: ReleaseLedgerService
  var latestDeploymentStatusRequestIDByRecord: [UUID: UUID] = [:]
  var latestReviewStatusRequestIDByRecord: [UUID: UUID] = [:]
  var activeDeploymentStatusRequestIDsByProfileID: [UUID: Set<UUID>] = [:]
  var activeReviewStatusRequestIDsByProfileID: [UUID: Set<UUID>] = [:]
  var deploymentPollingGenerationByProfileID: [UUID: UInt64] = [:]
  var activeDeploymentPollingProfileIDs: Set<UUID> = []
  var reviewPollingCursorByProfileID: [UUID: Int] = [:]
  var deploymentStatusMessageByProfileID: [UUID: String] = [:]

  @Published public internal(set) var deploymentStatusSnapshots: [UUID: DeploymentStatusSnapshot]
  @Published public internal(set) var deploymentStatusHistory: [UUID: [DeploymentStatusSnapshot]]
  @Published public internal(set) var isDeploymentStatusChecking: Bool
  @Published public internal(set) var deploymentStatusMessage: String?
  @Published public internal(set) var deploymentPollingSettings: DeploymentPollingSettings {
    didSet {
      guard let profileID = boundAutomationProfileID else { return }
      deploymentPollingSettingsByProfileID[profileID] = deploymentPollingSettings
    }
  }
  @Published public internal(set) var deploymentPollingState: DeploymentPollingState {
    didSet {
      guard let profileID = boundAutomationProfileID else { return }
      deploymentPollingStateByProfileID[profileID] = deploymentPollingState
    }
  }
  @Published public internal(set) var deploymentPollingSettingsByProfileID:
    [UUID: DeploymentPollingSettings]
  @Published public internal(set) var deploymentPollingStateByProfileID:
    [UUID: DeploymentPollingState]
  @Published public internal(set) var deploymentTokenAvailability: KeychainTokenAvailability
  var boundAutomationProfileID: UUID?
  var activeArticleTrackingRecordIDs: Set<UUID> = []
  var articleTrackingLastAttemptAt: [UUID: Date] = [:]
  @Published var articleTrackingClock = Date()

  func isCheckingDeploymentRecord(_ id: UUID) -> Bool {
    latestDeploymentStatusRequestIDByRecord[id] != nil
  }

  init(
    deploymentStatusSnapshots: [UUID: DeploymentStatusSnapshot] = [:],
    deploymentStatusHistory: [UUID: [DeploymentStatusSnapshot]] = [:],
    isDeploymentStatusChecking: Bool = false,
    deploymentStatusMessage: String? = nil,
    deploymentPollingSettings: DeploymentPollingSettings = .default,
    deploymentPollingState: DeploymentPollingState = .idle,
    deploymentPollingSettingsByProfileID: [UUID: DeploymentPollingSettings] = [:],
    deploymentPollingStateByProfileID: [UUID: DeploymentPollingState] = [:],
    activeProfileID: UUID? = nil,
    deploymentTokenAvailability: KeychainTokenAvailability = KeychainTokenAvailability(
      hasToken: false),
    deploymentStatusService: DeploymentStatusService = DeploymentStatusService(),
    deploymentTokenStore: KeychainTokenStore = KeychainTokenStore(
      service: KeychainCredentialServices.deployment, accountPrefix: "deployment-provider"),
    remoteRepositoryPublishService: RemoteRepositoryPublishService =
      RemoteRepositoryPublishService(),
    repositoryTokenStore: KeychainTokenStore = KeychainTokenStore(
      service: KeychainCredentialServices.repository, accountPrefix: "repository-provider"),
    releaseLedgerService: ReleaseLedgerService = ReleaseLedgerService()
  ) {
    self.deploymentStatusService = deploymentStatusService
    self.deploymentTokenStore = deploymentTokenStore
    self.remoteRepositoryPublishService = remoteRepositoryPublishService
    self.repositoryTokenStore = repositoryTokenStore
    self.releaseLedgerService = releaseLedgerService
    self.deploymentStatusSnapshots = deploymentStatusSnapshots
    self.deploymentStatusHistory = deploymentStatusHistory
    self.isDeploymentStatusChecking = isDeploymentStatusChecking
    self.deploymentStatusMessage = deploymentStatusMessage
    self.deploymentPollingSettingsByProfileID = deploymentPollingSettingsByProfileID
    self.deploymentPollingStateByProfileID = deploymentPollingStateByProfileID
    self.deploymentPollingSettings =
      activeProfileID.flatMap {
        deploymentPollingSettingsByProfileID[$0]
      } ?? deploymentPollingSettings
    self.deploymentPollingState =
      activeProfileID.flatMap {
        deploymentPollingStateByProfileID[$0]
      } ?? deploymentPollingState
    self.deploymentTokenAvailability = deploymentTokenAvailability
    self.boundAutomationProfileID = activeProfileID
  }

  public func deploymentStatusReadiness(
    for profile: SiteProfile,
    hasToken: Bool
  ) -> DeploymentStatusProviderReadiness {
    deploymentStatusService.readiness(
      profile: profile,
      hasToken: hasToken
    )
  }

  public func deploymentStatusReadiness(
    for record: ReleaseRecord,
    store: WorkbenchStore
  ) -> DeploymentStatusProviderReadiness {
    deploymentStatusReadiness(
      for: store.profile(for: record),
      tokenAvailability: resolvedDeploymentTokenAvailability(
        for: store.profile(for: record)
      )
    )
  }
  public func activeDeploymentStatusReadiness(store: WorkbenchStore)
    -> DeploymentStatusProviderReadiness
  {
    deploymentStatusReadiness(
      for: store.activeProfile,
      tokenAvailability: deploymentTokenAvailability
    )
  }

  public func shouldRefreshDeploymentStatusAfterRemoteOperation(
    _ record: ReleaseRecord,
    store: WorkbenchStore
  ) -> Bool {
    guard releaseCanHaveDeployment(record), deploymentProfile(for: record, store: store) != nil
    else { return false }
    return deploymentStatusReadiness(for: record, store: store).canCheckAnyStatus
  }

  public func deploymentStatusSnapshot(for record: ReleaseRecord) -> DeploymentStatusSnapshot? {
    deploymentStatusSnapshots[record.id]
  }

  public func deploymentStatusHistory(for record: ReleaseRecord, limit: Int = 6)
    -> [DeploymentStatusSnapshot]
  {
    Array((deploymentStatusHistory[record.id] ?? []).prefix(max(limit, 0)))
  }

  public func remoteRollbackDraft(for record: ReleaseRecord) -> RemoteRepositoryRollbackDraft? {
    try? RemoteRepositoryRollbackDraft.make(record: record)
  }

  public func remoteReviewWithdrawalDraft(for record: ReleaseRecord)
    -> RemoteRepositoryReviewWithdrawalDraft?
  {
    guard record.reviewStatus?.state.isTerminal != true else { return nil }
    return try? RemoteRepositoryReviewWithdrawalDraft.make(record: record)
  }

  public func activeProfileReleaseRecords(store: WorkbenchStore) -> [ReleaseRecord] {
    store.releaseRecords
      .filter { $0.siteProfileID == nil || $0.siteProfileID == store.activeProfileID }
      .sorted { $0.createdAt > $1.createdAt }
  }

  public func activeProfileDeploymentStatusSnapshots(store: WorkbenchStore) -> [UUID:
    DeploymentStatusSnapshot]
  {
    let activeRecords = activeProfileReleaseRecords(store: store)
    return activeProfileDeploymentStatusSnapshots(for: activeRecords)
  }

  public func releaseLedgerEntry(for record: ReleaseRecord) -> ReleaseLedgerEntry {
    releaseLedgerService.ledger(
      releaseRecords: [record],
      deploymentStatusSnapshots: deploymentStatusSnapshots
    ).entries.first
      ?? ReleaseLedgerEntry(
        id: record.id,
        record: record,
        status: .unknown,
        statusMessage: CoreL10n.text("未找到发布账本记录。"),
        deploymentStatus: deploymentStatusSnapshots[record.id],
        rollbackDraft: nil
      )
  }

  public func deploymentPollingEligibleRecords(store: WorkbenchStore) -> [ReleaseRecord] {
    deploymentPollingEligibleRecords(
      for: store.activeProfileID, store: store, includeLegacyRecords: true)
  }

  /// Returns records explicitly bound to one site. Legacy records without a
  /// profile ID remain visible only for the active-site compatibility path;
  /// background polling never guesses their owner.
  public func deploymentPollingEligibleRecords(
    for profileID: UUID,
    store: WorkbenchStore,
    includeLegacyRecords: Bool = false
  ) -> [ReleaseRecord] {
    let allowLegacyRecords = includeLegacyRecords && profileID == store.activeProfileID
    let records = store.releaseRecords.filter { record in
      record.siteProfileID == profileID || (allowLegacyRecords && record.siteProfileID == nil)
    }
    let ledger = releaseLedgerService.ledger(
      releaseRecords: records,
      deploymentStatusSnapshots: activeProfileDeploymentStatusSnapshots(for: records)
    )
    let entriesByID = Dictionary(uniqueKeysWithValues: ledger.entries.map { ($0.id, $0) })
    return records.compactMap { record in
      guard let entry = entriesByID[record.id],
        canPollDeploymentStatus(for: entry.status),
        canCheckDeploymentStatus(for: record, store: store)
      else {
        return nil
      }
      return record
    }
  }

  public func updateDeploymentPollingSettings(
    _ settings: DeploymentPollingSettings,
    store: WorkbenchStore
  ) {
    updateDeploymentPollingSettings(settings, for: store.activeProfileID, store: store)
  }

  public func updateDeploymentPollingSettings(
    _ settings: DeploymentPollingSettings,
    for profileID: UUID,
    store: WorkbenchStore
  ) {
    guard store.profiles.contains(where: { $0.id == profileID }) else { return }
    deploymentPollingGenerationByProfileID[profileID, default: 0] &+= 1
    let normalized = DeploymentPollingSettings(
      isEnabled: settings.isEnabled,
      intervalMinutes: settings.normalizedIntervalMinutes
    )
    var state = deploymentPollingStateByProfileID[profileID] ?? .idle
    if normalized.isEnabled {
      let now = Date()
      state.nextRunAt = normalized.nextRunDate(after: now)
      if state.lastRunAt == nil {
        state.message = CoreL10n.format(
          "远端发布状态自动检查已开启；将持续检查 PR/MR 合并与部署结果，最短间隔 %@ 分钟。",
          String(normalized.normalizedIntervalMinutes)
        )
      }
    } else {
      state = DeploymentPollingState(
        status: .disabled,
        message: CoreL10n.text("远端发布状态自动检查已关闭。")
      )
    }
    deploymentPollingSettingsByProfileID[profileID] = normalized
    deploymentPollingStateByProfileID[profileID] = state
    if profileID == boundAutomationProfileID {
      deploymentPollingSettings = normalized
      deploymentPollingState = state
    }
    store.save()
  }

  public func deploymentPollingSettings(for profileID: UUID) -> DeploymentPollingSettings {
    deploymentPollingSettingsByProfileID[profileID] ?? .default
  }

  public func deploymentPollingState(for profileID: UUID) -> DeploymentPollingState {
    deploymentPollingStateByProfileID[profileID] ?? .idle
  }

  /// Rebinds the compatibility scalar view without selecting a profile in the
  /// publishing store. This is also the bounded map cleanup point for deleted
  /// profiles.
  func setActiveProfile(_ profileID: UUID, validProfileIDs: Set<UUID>) {
    if let boundAutomationProfileID {
      deploymentPollingSettingsByProfileID[boundAutomationProfileID] = deploymentPollingSettings
      deploymentPollingStateByProfileID[boundAutomationProfileID] = deploymentPollingState
      if let deploymentStatusMessage {
        deploymentStatusMessageByProfileID[boundAutomationProfileID] = deploymentStatusMessage
      } else {
        deploymentStatusMessageByProfileID.removeValue(forKey: boundAutomationProfileID)
      }
    }
    deploymentPollingSettingsByProfileID = deploymentPollingSettingsByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    deploymentPollingStateByProfileID = deploymentPollingStateByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    deploymentPollingGenerationByProfileID = deploymentPollingGenerationByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    activeDeploymentStatusRequestIDsByProfileID = activeDeploymentStatusRequestIDsByProfileID.filter
    {
      validProfileIDs.contains($0.key)
    }
    activeReviewStatusRequestIDsByProfileID = activeReviewStatusRequestIDsByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    activeDeploymentPollingProfileIDs.formIntersection(validProfileIDs)
    deploymentStatusMessageByProfileID = deploymentStatusMessageByProfileID.filter {
      validProfileIDs.contains($0.key)
    }
    for profileID in validProfileIDs {
      deploymentPollingSettingsByProfileID[profileID] =
        deploymentPollingSettingsByProfileID[profileID] ?? .default
      deploymentPollingStateByProfileID[profileID] =
        deploymentPollingStateByProfileID[profileID] ?? .idle
    }
    boundAutomationProfileID = profileID
    deploymentPollingSettings = deploymentPollingSettingsByProfileID[profileID] ?? .default
    deploymentPollingState = deploymentPollingStateByProfileID[profileID] ?? .idle
    deploymentStatusMessage = deploymentStatusMessageByProfileID[profileID]
    refreshDeploymentStatusChecking(for: profileID)
  }

  func setPollingState(_ state: DeploymentPollingState, for profileID: UUID) {
    deploymentPollingStateByProfileID[profileID] = state
    if profileID == boundAutomationProfileID {
      deploymentPollingState = state
    }
  }

  /// Runtime activity is intentionally profile-scoped. A request started for
  /// a background site must neither keep the selected site's progress control
  /// spinning nor clear it when that selected site has its own work.
  func refreshDeploymentStatusChecking(for profileID: UUID) {
    guard profileID == boundAutomationProfileID else { return }
    isDeploymentStatusChecking =
      !(activeDeploymentStatusRequestIDsByProfileID[profileID] ?? []).isEmpty
      || !(activeReviewStatusRequestIDsByProfileID[profileID] ?? []).isEmpty
      || activeDeploymentPollingProfileIDs.contains(profileID)
  }

  func setDeploymentStatusMessage(_ message: String?, for profileID: UUID) {
    if let message {
      deploymentStatusMessageByProfileID[profileID] = message
    } else {
      deploymentStatusMessageByProfileID.removeValue(forKey: profileID)
    }
    if profileID == boundAutomationProfileID {
      deploymentStatusMessage = message
    }
  }

  func beginDeploymentPollingRun(for profileID: UUID) -> UInt64 {
    deploymentPollingGenerationByProfileID[profileID, default: 0] &+= 1
    return deploymentPollingGenerationByProfileID[profileID] ?? 0
  }

  func isCurrentDeploymentPollingRun(
    profileID: UUID,
    generation: UInt64,
    settings: DeploymentPollingSettings,
    frozenProfile: SiteProfile,
    store: WorkbenchStore
  ) -> Bool {
    deploymentPollingGenerationByProfileID[profileID] == generation
      && deploymentPollingSettings(for: profileID) == settings
      && store.profiles.first(where: { $0.id == profileID }) == frozenProfile
  }

  func canPollDeploymentStatus(for status: ReleaseLedgerStatus) -> Bool {
    switch status {
    case .pendingDeployment, .pendingRemoteRecovery, .pendingRetry, .deploying, .unknown:
      return true
    case .localOnly, .previewOnly, .pendingReview, .reviewWithdrawn, .succeeded, .failed:
      return false
    }
  }
}
