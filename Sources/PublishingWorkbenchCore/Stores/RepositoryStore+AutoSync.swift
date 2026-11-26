import Foundation
import PublishingCoreSupport
import PublishingGitCore

extension RepositoryStore {
  public var repositoryAutoSyncReviewMarkdown: String {
    var lines = [
      """
      # 仓库远端自动检查审阅

      - 状态：\(repositoryAutoSyncState.status.displayName)
      - 启用：\(repositoryAutoSyncSettings.isEnabled ? "是" : "否")
      - 间隔：\(repositoryAutoSyncSettings.normalizedIntervalMinutes) 分钟
      - 自动导入远端文章：\(repositoryAutoSyncSettings.autoImportRemoteArticles ? "是" : "否")
      - 远端变更：\(repositoryAutoSyncState.remoteChangedFileCount)
      - 消息：\(repositoryAutoSyncState.message)
      """
    ]
    if let lastAutoImportAt = repositoryAutoSyncState.lastAutoImportAt {
      lines.append("\n## 最近自动导入\n")
      lines.append("- 时间：\(lastAutoImportAt)")
      lines.append("- 导入文章：\(repositoryAutoSyncState.lastAutoImportedArticleCount)")
      lines.append("- 本地冲突：\(repositoryAutoSyncState.lastAutoImportConflictCount)")
      lines.append("- 远端删除待确认：\(repositoryAutoSyncState.lastAutoImportDeletionCount)")
    }
    if let provider = repositoryAutoSyncState.lastRemotePublishProvider,
      let mode = repositoryAutoSyncState.lastRemotePublishMode
    {
      lines.append("\n## 最近线上写入\n")
      lines.append("- 平台：\(provider.displayName)")
      lines.append("- 模式：\(mode.displayName)")
      lines.append(contentsOf: repositoryAutoSyncState.lastRemotePublishPaths.map { "- \($0)" })
    }
    return lines.joined(separator: "\n")
  }

  public func updateRepositoryAutoSyncSettings(
    _ settings: RepositoryAutoSyncSettings, store: WorkbenchStore
  ) {
    updateRepositoryAutoSyncSettings(settings, for: store.activeProfileID, store: store)
  }

  public func updateRepositoryAutoSyncSettings(
    _ settings: RepositoryAutoSyncSettings,
    for profileID: UUID,
    store: WorkbenchStore
  ) {
    guard store.profiles.contains(where: { $0.id == profileID }) else { return }
    repositoryAutoSyncTasks.cancel(.foreground(profileID))
    repositoryAutoSyncTasks.cancel(.background(profileID))
    let normalized = RepositoryAutoSyncSettings(
      isEnabled: settings.isEnabled,
      intervalMinutes: settings.normalizedIntervalMinutes,
      fetchBeforeScan: settings.fetchBeforeScan,
      autoImportRemoteArticles: settings.autoImportRemoteArticles
    )
    repositoryAutoSyncSettingsByProfileID[profileID] = normalized
    var state = repositoryAutoSyncStateByProfileID[profileID] ?? .idle
    state.nextRunAt = normalized.isEnabled ? normalized.nextRunDate(after: Date()) : nil
    if !normalized.isEnabled {
      state.status = .disabled
      state.message = CoreL10n.text("自动检查远端未启用。")
    }
    repositoryAutoSyncStateByProfileID[profileID] = state
    if profileID == boundAutomationProfileID {
      repositoryAutoSyncSettings = normalized
      repositoryAutoSyncState = state
    }
    store.save()
  }

  public func repositoryAutoSyncSettings(for profileID: UUID) -> RepositoryAutoSyncSettings {
    repositoryAutoSyncSettingsByProfileID[profileID] ?? .default
  }

  public func repositoryAutoSyncState(for profileID: UUID) -> RepositoryAutoSyncState {
    repositoryAutoSyncStateByProfileID[profileID] ?? .idle
  }

  public func recordRemoteRepositoryPublishInAutoSync(_ result: RemoteRepositoryPublishResult) {
    guard let profileID = boundAutomationProfileID else { return }
    recordRemoteRepositoryPublishInAutoSync(result, for: profileID)
  }

  public func recordRemoteRepositoryPublishInAutoSync(
    _ result: RemoteRepositoryPublishResult,
    for profileID: UUID
  ) {
    var state = repositoryAutoSyncState(for: profileID)
    let publishedPaths = Set(result.changedPaths.map { $0.normalizedRelativePath() })
    state.remoteChangedPaths.removeAll {
      publishedPaths.contains($0.normalizedRelativePath())
    }
    state.remoteChangedFileCount = state.remoteChangedPaths.count
    state.importableRemoteArticleCount =
      state.remoteChangedPaths.filter {
        ["md", "markdown", "mdx"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased())
      }.count
    state.nonArticleRemoteChangedFileCount = max(
      0,
      state.remoteChangedFileCount - state.importableRemoteArticleCount
    )
    state.lastRemotePublishAt = Date()
    state.lastRemotePublishProvider = result.provider
    state.lastRemotePublishMode = result.mode
    state.lastRemotePublishPaths = result.changedPaths
    let removedCount = publishedPaths.count
    state.message = "最近线上发布：\(result.changedPaths.count) 个文件；已从远端同步队列移除 \(removedCount) 个同路径项。"
    setRepositoryAutoSyncState(state, for: profileID)
  }

  @discardableResult
  public func tickRepositoryAutoSync(store: WorkbenchStore, now: Date = Date()) async -> Bool {
    await tickRepositoryAutoSync(for: store.activeProfileID, store: store, now: now)
  }

  @discardableResult
  public func tickRepositoryAutoSync(
    for profileID: UUID,
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    guard !isRepositorySafeSyncOperationRunning,
      !isLocalRepositoryBranchOperationRunning,
      !store.isLocalRepositoryMutationRunning,
      !store.isRemoteConflictResolutionRunning,
      repositoryAutoSyncTasks.task(for: autoSyncScope(for: profileID, store: store)) == nil
    else {
      return false
    }
    let settings = repositoryAutoSyncSettings(for: profileID)
    let state = repositoryAutoSyncState(for: profileID)
    guard settings.isDue(lastRunAt: state.lastRunAt, now: now) else {
      return false
    }
    return await runRepositoryAutoSync(for: profileID, store: store, now: now)
  }

  @discardableResult
  public func runRepositoryAutoSync(store: WorkbenchStore, now: Date = Date()) async -> Bool {
    await runRepositoryAutoSync(for: store.activeProfileID, store: store, now: now)
  }

  @discardableResult
  public func runRepositoryAutoSync(
    for profileID: UUID,
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    guard !isRepositorySafeSyncOperationRunning,
      !isLocalRepositoryBranchOperationRunning,
      !store.isLocalRepositoryMutationRunning,
      !store.isRemoteConflictResolutionRunning
    else {
      return false
    }
    guard let profile = store.profiles.first(where: { $0.id == profileID }) else {
      return false
    }
    let scope = autoSyncScope(for: profileID, store: store)
    if let existing = repositoryAutoSyncTasks.task(for: scope) {
      return await existing.value
    }
    // A site can become active while a background check is still running.
    // Replace its result ownership, but let its prior Git work actually exit
    // before doing another fetch for that site.
    repositoryAutoSyncTasks.cancelAll { $0.profileID == profileID }
    let previousTasks = repositoryAutoSyncTasks.pendingTasks { $0.profileID == profileID }
    let target = SiteOperationConfirmationTarget(profile: profile)
    let settings = repositoryAutoSyncSettings(for: profileID)
    let task = repositoryAutoSyncTasks.start(for: scope) { [weak self] runID in
      guard let self else { return false }
      #if DEBUG
        if let hook = repositoryAutoSyncBeforeRunTestHook { await hook(profileID) }
      #endif
      for previous in previousTasks { _ = await previous.value }
      guard repositoryAutoSyncTasks.isCurrent(runID, for: scope) else { return false }
      switch scope {
      case .foreground:
        return await performRepositoryAutoSync(
          runID: runID, target: target, settings: settings, store: store, now: now)
      case .background:
        return await runBackgroundRepositoryAutoSync(
          runID: runID, target: target, settings: settings, store: store, now: now)
      }
    }
    return await task.value
  }

  private func autoSyncScope(for profileID: UUID, store: WorkbenchStore)
    -> RepositoryAutoSyncTaskScope
  {
    profileID == store.activeProfileID ? .foreground(profileID) : .background(profileID)
  }

  /// Performs the non-importing portion of a repository check for a site that
  /// is not currently selected. It freezes the profile before leaving the
  /// actor and only writes the explicit profile's map entry. Remote article
  /// import intentionally remains a foreground operation because its draft
  /// mutation pipeline is active-profile bound.
  private func runBackgroundRepositoryAutoSync(
    runID: UUID,
    target: SiteOperationConfirmationTarget,
    settings: RepositoryAutoSyncSettings,
    store: WorkbenchStore,
    now: Date
  ) async -> Bool {
    let profile = target.profile
    let profileID = profile.id
    func isCurrent() -> Bool {
      repositoryAutoSyncTasks.isCurrent(runID, for: .background(profileID))
        && repositoryAutoSyncSettings(for: profileID) == settings
        && (store.profiles.first(where: { $0.id == profileID }).map(target.matches) ?? false)
    }
    guard isCurrent() else { return false }
    guard settings.isEnabled else {
      setRepositoryAutoSyncState(
        RepositoryAutoSyncState(
          status: .disabled,
          message: CoreL10n.text("自动检查远端未启用。")
        ),
        for: profileID
      )
      return false
    }
    guard !profile.localRepositoryRootPath.trimmedForPublishing.isEmpty else {
      var state = repositoryAutoSyncState(for: profileID)
      state.status = .waitingForRepository
      state.lastRunAt = now
      state.nextRunAt = settings.nextRunDate(after: now)
      state.message = backgroundRepositoryAutoSyncMessage(
        CoreL10n.text("自动检查远端等待本地仓库路径。"),
        settings: settings
      )
      setRepositoryAutoSyncState(state, for: profileID)
      store.save()
      return true
    }

    if settings.fetchBeforeScan {
      let repositoryService = repositoryService
      let fetch = await awaitRepositoryWork(
        Task.detached(priority: .utility) {
          repositoryService.fetchUpstream(profile: profile)
        })
      guard isCurrent() else { return false }
      var state = repositoryAutoSyncState(for: profileID)
      state.lastFetchAt = now
      state.fetchSucceeded = fetch.status == .succeeded
      state.fetchMessage = fetch.message
      if fetch.status == .failed {
        state.status = .fetchFailed
        state.lastRunAt = now
        state.nextRunAt = settings.nextRunDate(after: now)
        state.message = backgroundRepositoryAutoSyncMessage(
          CoreL10n.format(
            "自动检查远端 Fetch 失败，已保留上次检查结果：%@",
            fetch.message
          ),
          settings: settings
        )
        setRepositoryAutoSyncState(state, for: profileID)
        store.save()
        return true
      }
      setRepositoryAutoSyncState(state, for: profileID)
    }

    let repositoryService = repositoryService
    let report = await awaitRepositoryWork(
      Task.detached(priority: .utility) {
        repositoryService.scan(profile: profile, cancellationCheck: { Task.isCancelled })
      })
    guard isCurrent() else { return false }
    var state = repositoryAutoSyncState(for: profileID)
    let detectedRemoteFiles = report.remoteChangedFiles
    let detectedRemoteCount = detectedRemoteFiles.count
    let articleFiles = report.remoteChangedFilesForRole(
      role: .article,
      contentRoot: profile.contentRoot,
      assetRoot: profile.assetRoot
    )
    let importablePaths =
      articleFiles
      .filter { $0.kind != .deleted }
      .map { $0.displayPath.normalizedRelativePath() }
    state.status = .scanned
    state.lastRunAt = now
    state.nextRunAt = settings.nextRunDate(after: now)
    state.remoteChangedFileCount = detectedRemoteCount
    state.remoteChangedPaths = detectedRemoteFiles.map(\.displayPath)
    state.importableRemoteArticleCount = importablePaths.count
    state.nonArticleRemoteChangedFileCount = max(
      0,
      detectedRemoteCount - importablePaths.count
    )
    state.lastAutoImportedArticleCount = 0
    state.lastAutoImportConflictCount = 0
    state.lastAutoImportDeletionCount = 0
    state.message = backgroundRepositoryAutoSyncMessage(
      CoreL10n.format(
        "自动检查远端完成：发现 %d 个远端变更，其中 %d 个文章候选路径可手动尝试导入（导入时会校验内容和 slug）。",
        detectedRemoteCount,
        importablePaths.count
      ),
      settings: settings
    )
    setRepositoryAutoSyncState(state, for: profileID)
    store.save()
    return true
  }

  /// A non-active profile cannot safely enter the foreground draft importer:
  /// that pipeline intentionally guards against mutating the active editor.
  /// Make that deferred/manual path explicit whenever the profile requested
  /// automatic article import.
  private func backgroundRepositoryAutoSyncMessage(
    _ scanMessage: String,
    settings: RepositoryAutoSyncSettings
  ) -> String {
    guard settings.autoImportRemoteArticles else {
      return scanMessage
    }
    return [
      scanMessage,
      CoreL10n.text("该站点未处于前台，已跳过自动导入；切换到该站点后可手动处理。"),
    ].joined(separator: " ")
  }

  private func setRepositoryAutoSyncState(
    _ state: RepositoryAutoSyncState,
    for profileID: UUID
  ) {
    repositoryAutoSyncStateByProfileID[profileID] = state
    if profileID == boundAutomationProfileID {
      repositoryAutoSyncState = state
    }
  }

  private func performRepositoryAutoSync(
    runID: UUID,
    target: SiteOperationConfirmationTarget,
    settings: RepositoryAutoSyncSettings,
    store: WorkbenchStore,
    now: Date
  ) async -> Bool {
    let profileID = target.profile.id
    func isCurrent() -> Bool {
      repositoryAutoSyncTasks.isCurrent(runID, for: .foreground(profileID))
        && repositoryAutoSyncSettings(for: profileID) == settings
        && target.matches(store.activeProfile)
    }
    guard isCurrent() else { return false }
    guard settings.isEnabled else {
      repositoryAutoSyncState.status = .disabled
      repositoryAutoSyncState.message = CoreL10n.text("自动检查远端未启用。")
      return false
    }
    guard !target.profile.localRepositoryRootPath.trimmedForPublishing.isEmpty else {
      repositoryAutoSyncState.status = .waitingForRepository
      repositoryAutoSyncState.lastRunAt = now
      repositoryAutoSyncState.nextRunAt = settings.nextRunDate(after: now)
      repositoryAutoSyncState.message = CoreL10n.text("自动检查远端等待本地仓库路径。")
      store.save()
      return true
    }
    var authorizedUpstream: LocalRepositoryUpstreamSnapshot?
    if settings.fetchBeforeScan
      || settings.autoImportRemoteArticles
    {
      let profile = target.profile
      let repositoryService = repositoryService
      let shouldFetch = settings.fetchBeforeScan
      let preparation = await awaitRepositoryWork(
        Task.detached(priority: .utility) {
          repositoryService.prepareAuthorizedUpstream(profile: profile, fetch: shouldFetch)
        })
      guard isCurrent()
      else { return false }
      authorizedUpstream = preparation.snapshot
      let fetch = preparation.fetch
      if shouldFetch {
        repositoryAutoSyncState.lastFetchAt = now
        repositoryAutoSyncState.fetchSucceeded = fetch.status == .succeeded
        repositoryAutoSyncState.fetchMessage = fetch.message
      }
      if fetch.status == .failed {
        repositoryAutoSyncState.status = .fetchFailed
        repositoryAutoSyncState.lastRunAt = now
        repositoryAutoSyncState.nextRunAt = settings.nextRunDate(after: now)
        repositoryAutoSyncState.message = CoreL10n.format(
          "自动检查远端 Fetch 失败，已保留上次检查结果：%@", fetch.message)
        store.save()
        return true
      }
    }
    guard let completion = await scanRepositoryAsync(store: store, autoSyncRunID: runID),
      isCurrent(), isCurrentRepositoryScanCompletion(completion, store: store)
    else { return false }
    repositoryAutoSyncState.status = .scanned
    repositoryAutoSyncState.lastRunAt = now
    repositoryAutoSyncState.nextRunAt = settings.nextRunDate(after: now)
    var currentReport = completion.report
    if settings.autoImportRemoteArticles, let upstream = authorizedUpstream {
      let profile = target.profile
      let repositoryService = repositoryService
      let frozenChanges = await awaitRepositoryWork(
        Task.detached(priority: .utility) {
          repositoryService.authorizedRemoteChangedFiles(profile: profile, upstream: upstream)
        })
      guard isCurrent()
      else { return false }
      guard let frozenChanges else {
        repositoryAutoSyncState.status = .fetchFailed
        repositoryAutoSyncState.message = CoreL10n.text("远端来源已变化，已停止自动导入。")
        store.save()
        return true
      }
      currentReport.remoteChangedFiles = frozenChanges
    }
    let detectedRemoteFiles = currentReport.remoteChangedFiles
    let detectedRemoteCount = detectedRemoteFiles.count
    repositoryAutoSyncState.remoteChangedFileCount = detectedRemoteCount
    repositoryAutoSyncState.remoteChangedPaths = detectedRemoteFiles.map(\.displayPath)
    let articleFiles =
      currentReport.remoteChangedFilesForRole(
        role: .article,
        contentRoot: target.profile.contentRoot,
        assetRoot: target.profile.assetRoot
      )
    let importablePaths =
      articleFiles
      .filter { $0.kind != .deleted }
      .map { $0.displayPath.normalizedRelativePath() }
    repositoryAutoSyncState.importableRemoteArticleCount = importablePaths.count
    repositoryAutoSyncState.nonArticleRemoteChangedFileCount = max(
      0,
      detectedRemoteCount - importablePaths.count
    )

    if settings.autoImportRemoteArticles, let upstream = authorizedUpstream {
      let locallyChangedPaths = Set(
        currentReport.changedFiles.map { $0.displayPath.normalizedRelativePath() }
      )
      let candidatePaths =
        articleFiles
        .filter { ($0.kind == .added || $0.kind == .modified) }
        .map { $0.displayPath.normalizedRelativePath() }
        .filter { !locallyChangedPaths.contains($0) }
      let profile = target.profile
      let snapshots = await remoteFileSnapshotsAsync(
        profile: profile,
        repositoryPaths: candidatePaths,
        upstream: upstream
      )
      #if DEBUG
        if let testHook = repositoryAutoSyncBeforeImportTestHook {
          await testHook()
        }
      #endif
      guard isCurrent()
      else {
        return false
      }

      let repositoryService = repositoryService
      let sourceStillMatches = await awaitRepositoryWork(
        Task.detached(priority: .utility) {
          repositoryService.validateAuthorizedUpstream(upstream, profile: profile)
        })
      guard isCurrent()
      else { return false }
      guard sourceStillMatches else {
        repositoryAutoSyncState.status = .fetchFailed
        repositoryAutoSyncState.message = CoreL10n.text("远端来源已变化，已停止自动导入。")
        store.save()
        return true
      }

      let autoImport = store.autoImportRemoteArticleDrafts(
        remoteFiles: articleFiles,
        snapshots: snapshots,
        locallyChangedPaths: locallyChangedPaths,
        profileID: profileID
      )
      let resolvedPaths = Set(autoImport.resolvedPaths.map { $0.normalizedRelativePath() })
      repositoryAutoSyncState.remoteChangedPaths.removeAll {
        resolvedPaths.contains($0.normalizedRelativePath())
      }
      repositoryAutoSyncState.remoteChangedFileCount =
        repositoryAutoSyncState.remoteChangedPaths.count
      let pendingPaths = Set(
        repositoryAutoSyncState.remoteChangedPaths.map { $0.normalizedRelativePath() })
      repositoryAutoSyncState.importableRemoteArticleCount =
        articleFiles.filter {
          $0.kind != .deleted && pendingPaths.contains($0.displayPath.normalizedRelativePath())
        }.count
      repositoryAutoSyncState.nonArticleRemoteChangedFileCount = max(
        0,
        repositoryAutoSyncState.remoteChangedFileCount
          - repositoryAutoSyncState.importableRemoteArticleCount
      )
      repositoryAutoSyncState.lastAutoImportAt = now
      repositoryAutoSyncState.lastAutoImportedArticleCount = autoImport.importedCount
      repositoryAutoSyncState.lastAutoImportConflictCount =
        autoImport.conflictPaths.count + autoImport.failedPaths.count
      repositoryAutoSyncState.lastAutoImportDeletionCount = autoImport.deletionPaths.count

      if autoImport.pendingReviewCount > 0 {
        repositoryAutoSyncState.message = CoreL10n.format(
          "自动检查远端完成：发现 %d 个变更，已自动导入 %d 篇文章；%d 项保留手动审阅。",
          detectedRemoteCount,
          autoImport.importedCount,
          autoImport.pendingReviewCount
        )
      } else {
        repositoryAutoSyncState.message = CoreL10n.format(
          "自动检查远端完成：发现 %d 个变更，已自动导入 %d 篇文章。",
          detectedRemoteCount,
          autoImport.importedCount
        )
      }
    } else {
      repositoryAutoSyncState.lastAutoImportedArticleCount = 0
      repositoryAutoSyncState.lastAutoImportConflictCount = 0
      repositoryAutoSyncState.lastAutoImportDeletionCount = 0
      repositoryAutoSyncState.message = CoreL10n.format(
        "自动检查远端完成：发现 %d 个远端变更，其中 %d 个文章候选路径可手动尝试导入（导入时会校验内容和 slug）。",
        detectedRemoteCount,
        importablePaths.count
      )
    }
    store.save()
    return true
  }
}
