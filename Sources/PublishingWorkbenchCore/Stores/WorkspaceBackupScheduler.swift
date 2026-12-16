import Combine
import Darwin
import Foundation
import PublishingBackupCore
import PublishingDomainContracts

@MainActor
public final class WorkspaceBackupScheduler: ObservableObject {
  public static let settingsKey = "workspaceBackupScheduleV1"
  public static let automaticRetentionCount = 12
  public static let automaticRetentionAge: TimeInterval = 90 * 24 * 60 * 60
  public static let automaticRetentionTotalByteCount: Int64 = 4 * 1_024 * 1_024 * 1_024
  nonisolated public static let selectedDiskBackupMaximumByteCount: Int64 =
    20 * 1_024 * 1_024 * 1_024
  nonisolated public static let selectedDiskRecentInventoryLimit = 12

  @Published public private(set) var settings: WorkspaceBackupScheduleSettings
  @Published public private(set) var recentBackups: [WorkspaceBackupPreview] = []
  @Published public private(set) var isRefreshingBackups = false
  @Published public private(set) var invalidRecentBackupCount = 0
  @Published public private(set) var isRunning = false
  @Published public private(set) var statusMessage: String?
  @Published public private(set) var statusLevel: WorkspaceBackupSchedulerStatusLevel?
  @Published public private(set) var cloudUploadStatus: WorkspaceBackupCloudUploadStatus =
    .noBackup

  public struct BackupRecord: Codable, Equatable, Sendable {
    public let createdAt: Date
    public let url: URL
    public let isAutomatic: Bool
  }

  @Published public private(set) var latestBackup: BackupRecord?
  private let latestBackupKey: String

  public func recordCompletedBackup(_ preview: WorkspaceBackupPreview, isAutomatic: Bool) {
    let record = BackupRecord(
      createdAt: preview.createdAt, url: preview.backupURL, isAutomatic: isAutomatic)
    guard latestBackup.map({ $0.createdAt <= record.createdAt }) ?? true else { return }
    latestBackup = record
    do {
      defaults.set(try JSONEncoder().encode(record), forKey: latestBackupKey)
    } catch {
      setStatus(error.localizedDescription, level: .error)
    }
  }

  private let source: any WorkspaceBackupSource
  private let defaults: UserDefaults
  let fileManagerDependency: SendableFileManager
  private var fileManager: FileManager { fileManagerDependency.value }
  private let defaultDestinationFolderURL: URL?
  private var hasStarted = false
  private var backgroundActivity: WorkspaceBackupActivityLease?
  private var inventoryGeneration: UInt64 = 0
  private var inventoryTask: Task<WorkspaceBackupInventoryResult, Never>?
  private var startupTask: Task<Void, Never>?
  // Tests can model delayed or failed uploads without contacting iCloud.
  var cloudUploadStatusReader: ((URL) -> WorkspaceBackupCloudUploadStatus)?

  public init(
    store: WorkbenchStore,
    defaults: UserDefaults = .standard,
    fileManager: FileManager = .default,
    defaultDestinationFolderURL: URL? = nil
  ) {
    self.source = WorkbenchBackupSourceAdapter(store: store)
    self.defaults = defaults
    self.fileManagerDependency = SendableFileManager(fileManager)
    self.defaultDestinationFolderURL = defaultDestinationFolderURL?.standardizedFileURL
    self.settings = Self.loadSettings(from: defaults)
    let root = store.persistenceStore.persistence.fileURL.standardizedFileURL.path
    latestBackupKey = Self.settingsKey + ".latest." + root
    if let data = defaults.data(forKey: latestBackupKey),
      let record = try? JSONDecoder().decode(BackupRecord.self, from: data)
    {
      latestBackup = record
    } else if let path = settings.lastBackupPath, let date = settings.lastBackupAt,
      URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
        == self.defaultDestinationFolderURL?.path
    {
      latestBackup = BackupRecord(
        createdAt: date, url: URL(fileURLWithPath: path), isAutomatic: true)
    }
  }

  public var destinationFolderURL: URL {
    resolvedDestinationFolderURL()
  }

  public var destinationFolderLabel: String {
    destinationFolderURL.path
  }

  public func start() {
    guard !hasStarted else { return }
    hasStarted = true
    scheduleBackgroundActivity()
    // Disabled automation must be inert at launch. The storage-management
    // screen and its explicit refresh action still call refreshRecentBackups.
    guard settings.frequency != .off else { return }
    startupTask?.cancel()
    startupTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.startupTask = nil }
      guard self.hasStarted, self.settings.frequency != .off, !Task.isCancelled else { return }
      await self.refreshRecentBackups()
      guard self.hasStarted, self.settings.frequency != .off, !Task.isCancelled else { return }
      await self.runIfDue()
    }
  }

  public func stop() {
    hasStarted = false
    invalidateInventory()
    startupTask?.cancel()
    startupTask = nil
    backgroundActivity?.invalidate()
    backgroundActivity = nil
  }

  /// Stops future scheduling and waits until the cancelled inventory and startup
  /// workers have left every synchronous FileManager operation. Data-root
  /// relocation uses this stronger boundary before copying the managed root.
  public func stopAndWaitForBackgroundWork() async {
    let pendingStartup = startupTask
    let pendingInventory = inventoryTask
    stop()
    _ = await pendingInventory?.value
    await pendingStartup?.value
  }

  /// The simplified settings switch starts a complete daily schedule only on
  /// explicit opt-in. Loading settings must not broaden an existing cloud
  /// backup's scope or change its retention policy.
  public func setAutomaticBackupEnabled(_ enabled: Bool) {
    guard !isRunning else { return }
    if enabled {
      guard settings.frequency == .off else { return }
      settings.selectedCategoryIDs = nil
      setFrequency(.daily)
    } else {
      setFrequency(.off)
    }
  }

  public func setFrequency(_ frequency: WorkspaceBackupFrequency) {
    guard !isRunning, settings.frequency != frequency else { return }
    settings.frequency = frequency
    persistSettings()
    scheduleBackgroundActivity()
    guard frequency != .off else {
      invalidateInventory()
      return
    }
    Task { @MainActor [weak self] in
      await self?.runIfDue()
    }
  }

  public func setSelectedCategories(_ categories: Set<WorkspaceBackupCategory>) {
    guard !isRunning, !categories.isEmpty else { return }
    settings.selectedCategoryIDs = WorkspaceBackupCategory.allCases
      .filter { categories.contains($0) }.map(\.rawValue)
    _ = persistSettings()
  }

  public var canPreserveAutomaticBackupHistoryOnSelectedDisk: Bool {
    guard let destinationPath = settings.destinationPath,
          !isICloudDestination,
          !isCloudFileProviderDestination else { return false }
    let path = URL(fileURLWithPath: destinationPath).standardizedFileURL.path
    return !path.hasPrefix("/Volumes/") || settings.destinationVolumeUUID != nil
  }

  @discardableResult
  public func setPreserveAutomaticBackupHistoryOnSelectedDisk(_ enabled: Bool) -> Bool {
    guard !isRunning else { return false }
    guard !enabled || canPreserveAutomaticBackupHistoryOnSelectedDisk else { return false }
    guard settings.preserveAutomaticBackupHistoryOnSelectedDisk != enabled else { return true }
    settings.preserveAutomaticBackupHistoryOnSelectedDisk = enabled
    settings.deferAutomaticBackupPruningUntilNextBackup = !enabled
    guard persistSettings() else { return false }
    Task { @MainActor [weak self] in await self?.refreshRecentBackups() }
    return true
  }

  public var selectedCategories: Set<WorkspaceBackupCategory> {
    guard let ids = settings.selectedCategoryIDs else {
      return Set(WorkspaceBackupCategory.allCases)
    }
    return Set(ids.compactMap(WorkspaceBackupCategory.init(rawValue:)))
  }

  public func refreshCloudUploadStatus() {
    guard let path = settings.lastBackupPath else {
      cloudUploadStatus = .noBackup
      return
    }
    cloudUploadStatus = cloudUploadStatus(for: URL(fileURLWithPath: path))
  }

  public func setDestinationFolder(_ url: URL) throws {
    guard !isRunning else { return }
    let folderURL = url.standardizedFileURL
    let destinationIsICloud = Self.isICloudURL(folderURL)
    let destinationIsCloudFileProvider = Self.isCloudFileProviderURL(folderURL)
    let isLocalDestination = !destinationIsICloud && !destinationIsCloudFileProvider
    let selectedVolumeUUID = isLocalDestination
      ? try selectedVolumeUUIDForDestination(folderURL)
      : nil
    var updated = settings
    updated.destinationPath = folderURL.path
    // Selecting a local disk is the explicit opt-in requested for unbounded
    // automatic history. Persist the policy atomically before inventory runs.
    updated.preserveAutomaticBackupHistoryOnSelectedDisk = isLocalDestination
    updated.destinationIsICloud = destinationIsICloud
    updated.destinationVolumeUUID = selectedVolumeUUID
    updated.deferAutomaticBackupPruningUntilNextBackup = !isLocalDestination
    invalidateInventory(clearHistory: true)
    settings = updated
    persistSettings()
    Task { @MainActor [weak self] in
      await self?.refreshRecentBackups()
    }
  }

  public func setICloudDestinationFolder(_ url: URL) {
    guard !isRunning else { return }
    var updated = settings
    updated.destinationPath = url.standardizedFileURL.path
    updated.destinationIsICloud = true
    updated.preserveAutomaticBackupHistoryOnSelectedDisk = false
    updated.destinationVolumeUUID = nil
    updated.deferAutomaticBackupPruningUntilNextBackup = true
    invalidateInventory(clearHistory: true)
    settings = updated
    _ = persistSettings()
    Task { @MainActor [weak self] in await self?.refreshRecentBackups() }
  }

  public func runBackupNow() async {
    await performBackup(isAutomatic: false)
  }

  public func refreshLatestBackupStatus() async {
    let targetPath = settings.lastBackupPath
    let status = await evaluatedCloudUploadStatus(forBackupPath: targetPath)
    if !Task.isCancelled, settings.lastBackupPath == targetPath {
      cloudUploadStatus = status
    }
  }

  private func invalidateInventory(clearHistory: Bool = false) {
    inventoryGeneration &+= 1
    inventoryTask?.cancel()
    inventoryTask = nil
    isRefreshingBackups = false
    if clearHistory {
      recentBackups = []
      invalidRecentBackupCount = 0
      statusMessage = nil
      statusLevel = nil
    }
  }

  public func isCurrentSnapshot(_ preview: WorkspaceBackupPreview) -> Bool {
    !isRunning && !isRefreshingBackups && preview.manifestDigest != nil
      && recentBackups.contains(preview)
      && preview.backupURL.deletingLastPathComponent().standardizedFileURL.path
        == resolvedDestinationFolderURL().standardizedFileURL.path
  }

  public func refreshRecentBackups() async {
    guard !isRunning, !Task.isCancelled else { return }
    invalidateInventory()
    let generation = inventoryGeneration
    isRefreshingBackups = true
    defer {
      if generation == inventoryGeneration {
        inventoryTask = nil
        isRefreshingBackups = false
      }
    }
    await refreshLatestBackupStatus()
    guard generation == inventoryGeneration, !Task.isCancelled else { return }
    let folderURL = resolvedDestinationFolderURL()
    if settings.destinationPath != nil && !isICloudDestination {
      do {
        try await validateSelectedBackupVolumeOffMain(folderURL)
      } catch {
        guard generation == inventoryGeneration, !Task.isCancelled else { return }
        recentBackups = []
        invalidRecentBackupCount = 0
        setStatus(error.localizedDescription, level: .error)
        return
      }
      guard generation == inventoryGeneration, !Task.isCancelled else { return }
    }
    let appVersion = currentApplicationVersion
    let inventoryFileManager = fileManagerDependency
    let task = Task.detached(priority: .utility) {
      WorkspaceBackupInventoryWorker.refresh(
        folderURL: folderURL,
        applicationVersion: appVersion,
        fileManager: inventoryFileManager.value
      )
    }
    inventoryTask = task
    let result = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    guard inventoryGeneration == generation, !Task.isCancelled else { return }

    switch result {
    case .cancelled:
      return
    case .missingFolder:
      recentBackups = []
      invalidRecentBackupCount = 0
      statusMessage = nil
      statusLevel = nil
    case .success(let previews, let invalidCount):
      recentBackups = previews
      invalidRecentBackupCount = invalidCount
      settings.lastValidationAt = Date()
      guard persistSettings() else { return }
      if invalidCount == 0 {
        setStatus(
          CoreL10n.format("已校验 %d 个自动备份", recentBackups.count),
          level: .success
        )
      } else {
        setStatus(
          CoreL10n.format(
            "已校验 %d 个自动备份；%d 个校验失败",
            recentBackups.count,
            invalidCount
          ),
          level: .warning
        )
      }
    case .failure(let message):
      recentBackups = []
      invalidRecentBackupCount = 0
      setStatus(
        CoreL10n.format(
          "自动备份目录校验失败：%@",
          message
        ),
        level: .error
      )
    }
  }

  private func runIfDue() async {
    guard hasStarted,
      settings.frequency != .off,
      !isRunning,
      await shouldRunNow()
    else {
      return
    }
    guard hasStarted, settings.frequency != .off, !isRunning else { return }
    await performBackup(isAutomatic: true)
  }

  private func shouldRunNow() async -> Bool {
    guard let interval = settings.frequency.interval else { return false }
    if let lastBackupPath = settings.lastBackupPath {
      let isMissing = await Task.detached(priority: .utility) {
        WorkspaceBackupScheduler.backupPathState(at: URL(fileURLWithPath: lastBackupPath))
          == .missing
      }.value
      if isMissing { return true }
    }
    guard let lastBackupAt = settings.lastBackupAt else { return true }
    return Date().timeIntervalSince(lastBackupAt) >= interval
  }

  func performBackup(isAutomatic: Bool) async {
    guard !isRunning else { return }
    guard source.isAvailable else {
      setStatus(
        CoreL10n.text("自动备份暂不可用：工作区尚未准备完成"),
        level: .error
      )
      return
    }

    invalidateInventory()
    isRunning = true
    defer { isRunning = false }

    let folderURL = resolvedDestinationFolderURL()
    let dependency = fileManagerDependency
    var transientCandidateURL: URL?
    do {
      let initialRequiresVolume = settings.destinationPath != nil && !isICloudDestination
      let initialVolumeUUID = settings.destinationVolumeUUID
      try await Task.detached(priority: .utility) {
        if initialRequiresVolume {
          try WorkspaceBackupInventoryWorker.validateSelectedBackupVolume(
            folderURL, expectedUUID: initialVolumeUUID, fileManager: dependency.value
          )
        }
        try dependency.value.createDirectory(at: folderURL, withIntermediateDirectories: true)
      }.value
      let preservesHistory =
        settings.preserveAutomaticBackupHistoryOnSelectedDisk
        && isLocalDiskDestination
      if preservesHistory {
        let estimatedCategories = selectedCategories
        let estimate = try await source.estimatedBackupBytes(
          categories: estimatedCategories
        )
        try Task.checkCancellation()
        guard estimatedCategories == selectedCategories,
          folderURL == resolvedDestinationFolderURL(),
          settings.preserveAutomaticBackupHistoryOnSelectedDisk, isLocalDiskDestination
        else { throw CancellationError() }
        // Settings or the mounted volume may have changed while estimation yielded.
        let volumeUUID = settings.destinationVolumeUUID
        try await Task.detached(priority: .utility) {
          try WorkspaceBackupInventoryWorker.validateSelectedBackupVolume(
            folderURL, expectedUUID: volumeUUID, fileManager: dependency.value
          )
          try WorkspaceBackupInventoryWorker.requireSelectedDiskBackupSpace(
            estimatedBytes: estimate, at: folderURL, fileManager: dependency.value
          )
        }.value
      }
      let finalBackupURL = await Task.detached(priority: .utility) {
        WorkspaceBackupScheduler.nextAvailableBackupURL(
          in: folderURL, fileManager: dependency.value
        ) {
          WorkspaceBackupScheduler.makeAutomaticBackupFilename()
        }
      }.value
      let backupURL =
        isAutomatic
        ? folderURL.appendingPathComponent(
          ".candidate-\(UUID().uuidString).psworkspacebackup",
          isDirectory: true
        )
        : finalBackupURL
      // This path is a package created by this operation. If final validation
      // fails (including a changed external-volume identity), clean only this
      // new package and leave all earlier snapshots untouched.
      transientCandidateURL = backupURL
      let schedulerBackupLimits = WorkspaceBackupService.Limits(
        maximumTotalByteCount: !preservesHistory
          ? Self.automaticRetentionTotalByteCount
          : Self.selectedDiskBackupMaximumByteCount
      )
      guard
        let createdPreview = await source.createBackup(
          at: backupURL,
          applicationVersion: currentApplicationVersion,
          limits: schedulerBackupLimits,
          actor: isAutomatic ? .background : .user,
          selectedCategories: selectedCategories
        )
      else {
        throw WorkspaceBackupError.sourceUnavailable(
          CoreL10n.format("%@；备份未创建", source.lastSaveStatus)
        )
      }
      let appVersion = currentApplicationVersion
      let verifyRequiresVolume = settings.destinationPath != nil && !isICloudDestination
      let verifyVolumeUUID = settings.destinationVolumeUUID
      let (verifiedPreview, fingerprint) = try await Task.detached(priority: .utility) {
        let preview = try WorkspaceBackupService(fileManager: dependency.value).inspectBackup(
          at: createdPreview.backupURL,
          currentApplicationVersion: appVersion
        )
        if verifyRequiresVolume {
          try WorkspaceBackupInventoryWorker.validateSelectedBackupVolume(
            folderURL, expectedUUID: verifyVolumeUUID, fileManager: dependency.value
          )
        }
        let digest = WorkspaceBackupService.manifestContentFingerprint(at: preview.backupURL)
        return (preview, digest)
      }.value
      if isAutomatic, let fingerprint,
        let existingURL = await reusableBackupURL(for: fingerprint, in: folderURL)
      {
        try await Task.detached(priority: .utility) {
          try dependency.value.removeItem(at: verifiedPreview.backupURL)
        }.value
        transientCandidateURL = nil
        cloudUploadStatus = await evaluatedCloudUploadStatus(for: existingURL)
        let removed = try await pruneAfterValidatedBackup(
          in: folderURL, keeping: existingURL, preservesHistory: preservesHistory
        )
        let removedPaths = Set(removed.map { $0.standardizedFileURL.path })
        recentBackups.removeAll { removedPaths.contains($0.backupURL.standardizedFileURL.path) }
        settings.lastBackupAt = Date()
        settings.lastError = nil
        _ = persistSettings()
        setStatus(CoreL10n.text("所选数据没有变化，已跳过本次自动备份"), level: .info)
        return
      }
      if isAutomatic {
        let commitRequiresVolume = settings.destinationPath != nil && !isICloudDestination
        let commitVolumeUUID = settings.destinationVolumeUUID
        try await Task.detached(priority: .utility) {
          if commitRequiresVolume {
            try WorkspaceBackupInventoryWorker.validateSelectedBackupVolume(
              folderURL, expectedUUID: commitVolumeUUID, fileManager: dependency.value
            )
          }
          try dependency.value.moveItem(at: verifiedPreview.backupURL, to: finalBackupURL)
        }.value
      }
      transientCandidateURL = nil
      var committedPreview = verifiedPreview
      committedPreview.backupURL = finalBackupURL
      recordCompletedBackup(committedPreview, isAutomatic: isAutomatic)
      cloudUploadStatus = await evaluatedCloudUploadStatus(for: finalBackupURL)

      if settings.destinationPath != nil && !isICloudDestination {
        try await validateSelectedBackupVolumeOffMain(folderURL)
      }
      let removedURLs = try await pruneAfterValidatedBackup(
        in: folderURL, keeping: finalBackupURL, preservesHistory: preservesHistory
      )
      let removedPaths = Set(removedURLs.map { $0.standardizedFileURL.path })
      let candidatePaths =
        recentBackups
        .map { $0.backupURL.standardizedFileURL.path }
        .filter { !removedPaths.contains($0) }
      let existingPaths: Set<String> =
        candidatePaths.isEmpty
        ? []
        : await Task.detached(priority: .utility) {
          Set(candidatePaths.filter { dependency.value.fileExists(atPath: $0) })
        }.value

      var cachedBackups = recentBackups.filter {
        existingPaths.contains($0.backupURL.standardizedFileURL.path)
      }
      cachedBackups.removeAll {
        $0.backupURL.standardizedFileURL.path == committedPreview.backupURL.standardizedFileURL.path
      }
      cachedBackups.append(committedPreview)
      recentBackups = WorkspaceBackupInventoryWorker.sortedHistory(cachedBackups)

      settings.lastBackupAt = Date()
      settings.lastValidationAt = Date()
      settings.lastBackupPath = committedPreview.backupURL.path
      settings.lastContentFingerprint = fingerprint
      settings.lastError = nil
      settings.deferAutomaticBackupPruningUntilNextBackup = false
      guard persistSettings() else { return }
      setStatus(
        isAutomatic
          ? CoreL10n.format(
            "自动备份完成并校验：%@",
            committedPreview.backupURL.lastPathComponent
          )
          : CoreL10n.format(
            "备份完成并校验：%@",
            committedPreview.backupURL.lastPathComponent
          ),
        level: .success
      )
    } catch {
      if let candidateURL = transientCandidateURL {
        transientCandidateURL = nil
        await Task.detached(priority: .utility) {
          do { try dependency.value.removeItem(at: candidateURL) } catch {}
        }.value
      }
      settings.lastError = backupErrorDescription(error)
      guard persistSettings() else { return }
      setStatus(
        isAutomatic
          ? CoreL10n.format("自动备份失败：%@", backupErrorDescription(error))
          : CoreL10n.format("备份失败：%@", backupErrorDescription(error)),
        level: .error
      )
    }
  }

  private func reusableBackupURL(for fingerprint: String, in folderURL: URL) async -> URL? {
    guard settings.lastContentFingerprint == fingerprint,
      let path = settings.lastBackupPath
    else { return nil }
    let existingURL = URL(fileURLWithPath: path).standardizedFileURL
    guard existingURL.deletingLastPathComponent().path == folderURL.standardizedFileURL.path else {
      return nil
    }
    let version = currentApplicationVersion
    let dependency = fileManagerDependency
    let reusable = await Task.detached(priority: .utility) {
      guard WorkspaceBackupScheduler.backupPathState(at: existingURL) == .available else {
        return false
      }
      do {
        _ = try WorkspaceBackupService(fileManager: dependency.value).inspectBackup(
          at: existingURL, currentApplicationVersion: version
        )
      } catch {
        // Missing or corrupt older copies must never suppress a new backup.
        return false
      }
      return WorkspaceBackupService.manifestContentFingerprint(at: existingURL) == fingerprint
    }.value
    return reusable ? existingURL : nil
  }

  private func pruneAfterValidatedBackup(
    in folderURL: URL, keeping backupURL: URL, preservesHistory: Bool
  ) async throws -> [URL] {
    // Inventory is read-only. Destructive retention requires a validated
    // replacement, and iCloud additionally requires confirmed upload.
    guard !preservesHistory else { return [] }
    if isICloudDestination, await evaluatedCloudUploadStatus(for: backupURL) != .uploadConfirmed {
      return []
    }
    let requiresVolumeValidation = settings.destinationPath != nil && !isICloudDestination
    let expectedVolumeUUID = settings.destinationVolumeUUID
    let dependency = fileManagerDependency
    return try await Task.detached(priority: .utility) {
      if requiresVolumeValidation {
        try WorkspaceBackupInventoryWorker.validateSelectedBackupVolume(
          folderURL, expectedUUID: expectedVolumeUUID, fileManager: dependency.value
        )
      }
      return WorkspaceBackupRetentionWorker.pruneAutomaticBackups(
        in: folderURL, keeping: backupURL, now: Date(), fileManager: dependency.value
      )
    }.value
  }

  private func validateSelectedBackupVolumeOffMain(_ folderURL: URL) async throws {
    let expectedUUID = settings.destinationVolumeUUID
    let dependency = fileManagerDependency
    try await Task.detached(priority: .utility) {
      try WorkspaceBackupInventoryWorker.validateSelectedBackupVolume(
        folderURL, expectedUUID: expectedUUID, fileManager: dependency.value
      )
    }.value
  }

  private func selectedVolumeUUIDForDestination(_ folderURL: URL) throws -> String? {
    let path = folderURL.standardizedFileURL.path
    guard path != "/Volumes" else {
      throw WorkspaceBackupError.selectedBackupVolumeUnavailable(path)
    }
    guard path.hasPrefix("/Volumes/") else { return Self.volumeUUID(for: folderURL) }
    let component = path.dropFirst("/Volumes/".count).split(separator: "/").first.map(String.init) ?? ""
    let mountPath = "/Volumes/\(component)"
    let mounted = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
    guard let volume = mounted.first(where: { $0.standardizedFileURL.path == mountPath }) else {
      throw WorkspaceBackupError.selectedBackupVolumeUnavailable(path)
    }
    guard let uuid = Self.volumeUUID(for: volume) else {
      throw WorkspaceBackupError.selectedBackupVolumeIdentityUnavailable(path)
    }
    return uuid
  }

  nonisolated static func volumeUUID(for url: URL) -> String? {
    try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
  }

  private static func isICloudURL(_ url: URL) -> Bool {
    let path = url.standardizedFileURL.path
    let documents = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Mobile Documents", isDirectory: true).standardizedFileURL.path
    if path == documents || path.hasPrefix(documents + "/") { return true }
    return (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
  }

  static func isCloudFileProviderURL(_ url: URL, homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
    let path = url.standardizedFileURL.path
    let cloudStoragePath = homeURL.appendingPathComponent("Library/CloudStorage", isDirectory: true)
      .standardizedFileURL.path
    return path == cloudStoragePath || path.hasPrefix(cloudStoragePath + "/")
  }

  private var isCloudFileProviderDestination: Bool {
    guard let path = settings.destinationPath else { return false }
    return Self.isCloudFileProviderURL(URL(fileURLWithPath: path))
  }

  private var isLocalDiskDestination: Bool {
    settings.destinationPath != nil && !isICloudDestination && !isCloudFileProviderDestination
  }

  var isICloudDestination: Bool {
    if settings.destinationIsICloud { return true }
    guard let path = settings.destinationPath else { return false }
    let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
    let mobileDocumentsPath = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Mobile Documents", isDirectory: true).standardizedFileURL.path
    if standardizedPath == mobileDocumentsPath || standardizedPath.hasPrefix(mobileDocumentsPath + "/") {
      return true
    }
    return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
  }

  private func backupErrorDescription(_ error: Error) -> String {
    let nsError = error as NSError
    let description = error.localizedDescription.lowercased()
    if (nsError.domain == NSPOSIXErrorDomain && nsError.code == 28)
      || description.contains("no space left on device")
      || description.contains("disk full") {
      return CoreL10n.text("目标磁盘空间不足；现有备份已保留，请释放空间或改选容量更大的磁盘后重试。")
    }
    return error.localizedDescription
  }

  private func scheduleBackgroundActivity() {
    backgroundActivity?.invalidate()
    backgroundActivity = nil
    guard hasStarted,
      let interval = settings.frequency.interval
    else {
      return
    }

    let activity = NSBackgroundActivityScheduler(
      identifier: "com.jinfang.PersonalSitePublisherMac.workspace-backup"
    )
    activity.interval = interval
    activity.tolerance = min(interval * 0.2, 6 * 60 * 60)
    activity.qualityOfService = .utility
    activity.repeats = true
    activity.schedule { [weak self] completionHandler in
      Task { @MainActor [weak self] in
        guard let self else {
          completionHandler(.finished)
          return
        }
        await self.runIfDue()
        completionHandler(.finished)
      }
    }
    backgroundActivity = WorkspaceBackupActivityLease(activity)
  }

  func manifestContentFingerprint(at packageURL: URL) -> String? {
    WorkspaceBackupService.manifestContentFingerprint(at: packageURL)
  }

  nonisolated static func evaluateCloudUploadStatus(
    for packageURL: URL,
    isICloudDestination: Bool,
    destinationFolderURL: URL,
    fileManager: FileManager
  ) -> WorkspaceBackupCloudUploadStatus {
    switch backupPathState(at: packageURL) {
    case .missing: return .noBackup
    case .unavailable: return .backupUnavailable
    case .available: break
    }
    let isCurrentICloudTarget =
      isICloudDestination
      && packageURL.deletingLastPathComponent().standardizedFileURL.path
        == destinationFolderURL.standardizedFileURL.path
    let packageValues: URLResourceValues
    do {
      packageValues = try packageURL.resourceValues(forKeys: [
        .isUbiquitousItemKey, .ubiquitousItemUploadingErrorKey,
      ])
    } catch {
      return .backupUnavailable
    }
    let isUbiquitousPackage = packageValues.isUbiquitousItem == true
    if let error = packageValues.ubiquitousItemUploadingError {
      return .uploadFailed(error.localizedDescription)
    }
    let service = WorkspaceBackupService(fileManager: fileManager)
    let manifestURL = packageURL.appendingPathComponent(WorkspaceBackupService.manifestFileName)
    let data: Data
    do {
      data = try service.boundedData(
        at: manifestURL,
        maximumByteCount: service.limits.maximumManifestByteCount,
        relativePath: WorkspaceBackupService.manifestFileName
      )
    } catch WorkspaceBackupError.fileTooLarge {
      return .manifestCorrupt
    } catch {
      var metadata = stat()
      let result = manifestURL.path.withCString { lstat($0, &metadata) }
      if result == 0 {
        guard (metadata.st_mode & S_IFMT) == S_IFREG else { return .manifestCorrupt }
        return isUbiquitousPackage || isCurrentICloudTarget ? .waitingForUpload : .backupUnavailable
      }
      if isUbiquitousPackage || isCurrentICloudTarget { return .waitingForUpload }
      return errno == ENOENT ? .manifestCorrupt : .backupUnavailable
    }
    if !isUbiquitousPackage && !isCurrentICloudTarget {
      do {
        _ = try service.inspectBackup(at: packageURL)
        return .localCopyComplete
      } catch {
        return .manifestCorrupt
      }
    }
    guard data.count <= service.limits.maximumManifestByteCount else { return .manifestCorrupt }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let manifest = try? decoder.decode(WorkspaceBackupManifest.self, from: data) else {
      return .manifestCorrupt
    }
    guard manifest.files.count <= service.limits.maximumFileCount else { return .manifestCorrupt }
    let declaredPaths =
      [WorkspaceBackupService.manifestFileName]
      + manifest.files.map(\.relativePath)
    guard manifest.fileCount == manifest.files.count,
      Set(declaredPaths).count == declaredPaths.count
    else { return .manifestCorrupt }
    do {
      for path in declaredPaths {
        try service.validateRelativePath(path)
      }
    } catch {
      return .manifestCorrupt
    }
    guard isUbiquitousPackage else { return .iCloudFileUnrecognized }
    var uploadErrors: [String] = []
    let uploadStates = declaredPaths.map { relativePath -> Bool? in
      let fileURL = packageURL.appendingPathComponent(relativePath)
      guard
        let values = try? fileURL.resourceValues(forKeys: [
          .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey,
        ]), values.isUbiquitousItem == true
      else { return nil }
      if let error = values.ubiquitousItemUploadingError {
        uploadErrors.append(error.localizedDescription)
      }
      return values.ubiquitousItemIsUploaded
    }
    return Self.confirmedCloudUploadStatus(
      isUbiquitousPackage: true,
      declaredFileUploadStates: uploadStates,
      uploadErrorDescriptions: uploadErrors
    )
  }

  nonisolated static func makeAutomaticBackupFilename() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let suffix = UUID().uuidString.lowercased()
    let timestamp = formatter.string(from: Date())
    return
      "\(WorkspaceBackupService.automaticBackupFilePrefix)\(timestamp)-\(suffix).psworkspacebackup"
  }

  nonisolated static func nextAvailableBackupURL(
    in folderURL: URL,
    fileManager: FileManager,
    makeFilename: () -> String
  ) -> URL {
    // A final package path may be used as the manual backup's creation target.
    // Never arm cleanup for a path that existed before this operation.
    while true {
      let candidate = folderURL.appendingPathComponent(makeFilename(), isDirectory: true)
      guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
    }
  }

}

extension WorkspaceBackupScheduler {
  private var currentApplicationVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "development"
  }

  func resolvedDestinationFolderURL() -> URL {
    if let destinationPath = settings.destinationPath?.nilIfEmpty {
      let destinationURL = URL(fileURLWithPath: destinationPath).standardizedFileURL
      return injectedDestinationReplacingLegacyDefault(destinationURL) ?? destinationURL
    }
    return defaultDestinationFolderURL
      ?? WorkspaceBackupService.defaultAutomaticBackupDirectoryURL(fileManager: fileManager)
  }

  private func injectedDestinationReplacingLegacyDefault(_ candidateURL: URL) -> URL? {
    guard let defaultDestinationFolderURL else { return nil }
    let legacyDefaultURL =
      WorkspaceBackupService
      .defaultAutomaticBackupDirectoryURL(fileManager: fileManager)
      .standardizedFileURL
    guard candidateURL.standardizedFileURL.path == legacyDefaultURL.path else { return nil }
    return defaultDestinationFolderURL
  }

  @discardableResult
  private func persistSettings() -> Bool {
    do {
      let data = try JSONEncoder().encode(settings)
      defaults.set(data, forKey: Self.settingsKey)
      return true
    } catch {
      setStatus(
        CoreL10n.format("自动备份设置保存失败：%@", error.localizedDescription),
        level: .error
      )
      return false
    }
  }

  private func setStatus(
    _ message: String,
    level: WorkspaceBackupSchedulerStatusLevel
  ) {
    statusMessage = message
    statusLevel = level
  }

  private static func loadSettings(from defaults: UserDefaults) -> WorkspaceBackupScheduleSettings {
    guard let data = defaults.data(forKey: settingsKey),
      let settings = try? JSONDecoder().decode(WorkspaceBackupScheduleSettings.self, from: data)
    else {
      return WorkspaceBackupScheduleSettings()
    }
    return settings
  }
}
