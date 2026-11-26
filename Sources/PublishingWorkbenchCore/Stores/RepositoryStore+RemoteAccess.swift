import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import PublishingGitCore

extension RepositoryStore {
  /// Refreshes the remote-tracking reference used by publish previews without
  /// touching the current branch, index, or working tree. This intentionally
  /// ignores the optional auto-sync setting: entering a publish confirmation
  /// must not rely on a possibly stale `origin/*` snapshot.
  @discardableResult
  public func refreshRepositoryStateForPublishing(
    store: WorkbenchStore
  ) async -> RepositoryFetchResult? {
    let profile = store.activeProfile
    return await withRepositorySafeSyncOperation(
      store: store,
      unavailable: { nil },
      perform: { operation in
        await cancelAndAwaitRepositoryBackgroundWorkForSafeSync(store: store)
        let repositoryService = repositoryService
        let fetch = await Task.detached(priority: .utility) {
          repositoryService.fetchUpstream(profile: profile)
        }.value

        guard !Task.isCancelled,
          repositorySafeSyncOperationIsCurrent(operation, store: store)
        else {
          return nil
        }

        // A failed fetch must not install a newly scanned report whose recent
        // timestamp could be mistaken for fresh upstream evidence. The exact
        // provider API preflight may still continue and remains authoritative.
        guard fetch.status != .failed else {
          return fetch
        }

        await scanRepositoryAsync(store: store, autoSyncRunID: nil)
        guard !Task.isCancelled,
          repositorySafeSyncOperationIsCurrent(operation, store: store)
        else {
          return nil
        }
        return fetch
      }
    )
  }

  public func applyDetectedRepositoryRemote(store: WorkbenchStore) {
    guard
      let currentReport = repositoryReport(for: store.activeProfile, store: store),
      let remote = currentReport.originRemote
    else {
      store.setPublishActionMessage(
        CoreL10n.text("没有检测到 origin 远端。"),
        status: .warning
      )
      return
    }
    var profile = store.activeProfile
    profile.repositoryProvider = remote.provider
    profile.repositoryBaseURL = remote.repositoryBaseURL
    profile.repoOwner = remote.owner
    profile.repoName = remote.name
    if let detectedBranch = currentReport.branchStatus?.branchName?.nilIfEmpty {
      profile.branch = detectedBranch
    }
    store.updateActiveProfile(profile)
    store.setPublishActionMessage(
      CoreL10n.format("已使用 %@ 更新 PR/MR 配置。", remote.displayName),
      status: .success
    )
    store.save()
  }

  /// Fills only the missing repository identity fields from the active
  /// profile's validated scan report. An explicit, complete configuration is
  /// never replaced implicitly by a local Git origin.
  @discardableResult
  private func applyDetectedRepositoryRemoteIfNeeded(store: WorkbenchStore) -> SiteProfile {
    let profile = store.activeProfile
    let owner = profile.repoOwner.trimmedForPublishing
    let name = profile.repoName.trimmedForPublishing
    guard owner.isEmpty || name.isEmpty else { return profile }
    guard
      let report = repositoryReport(for: profile, store: store),
      let remote = report.originRemote
    else {
      return profile
    }
    guard
      owner.isEmpty || owner == remote.owner.trimmedForPublishing,
      name.isEmpty || name == remote.name.trimmedForPublishing
    else {
      // A partially entered target that disagrees with origin is ambiguous;
      // leave it untouched and let the remote service return its structured
      // configuration result rather than probing a guessed repository.
      return profile
    }

    var updated = profile
    // A missing owner/name means the configured remote is incomplete. Use the
    // detected provider and endpoint as a pair so a GitLab origin cannot be
    // checked via the default GitHub client. Preserve any matching identity
    // component to avoid silently changing a user's partially entered target.
    updated.repositoryProvider = remote.provider
    updated.repositoryBaseURL = remote.repositoryBaseURL
    if owner.isEmpty {
      updated.repoOwner = remote.owner
    }
    if name.isEmpty {
      updated.repoName = remote.name
    }
    if let branch = report.branchStatus?.branchName?.nilIfEmpty {
      updated.branch = branch
    }

    guard updated != profile else { return profile }
    store.updateActiveProfile(updated)
    store.save()
    return updated
  }

  public func setRepositoryProvider(_ provider: RepositoryProvider, store: WorkbenchStore) {
    var profile = store.activeProfile
    let currentDefault = profile.repositoryProvider.defaultBaseURL
    let shouldUseProviderDefault =
      profile.repositoryBaseURL.trimmedForPublishing.isEmpty
      || profile.repositoryBaseURL == currentDefault
    profile.repositoryProvider = provider
    if shouldUseProviderDefault {
      profile.repositoryBaseURL = provider.defaultBaseURL
    }
    store.updateActiveProfile(profile)
    store.save()
  }

  @discardableResult
  public func saveRepositoryAccessToken(_ token: String, store: WorkbenchStore) -> Bool {
    do {
      try persistRepositoryToken(
        token.trimmedForPublishing,
        for: store.activeProfile
      )
      setRemoteRepositoryAccessCheck(nil, for: store.activeProfileID)
      repositoryTokenAvailability = try repositoryTokenAvailability(for: store.activeProfile)
      store.publishingStore.removeDraftPublishPreviewSnapshots(
        forProfileID: store.activeProfileID
      )
      store.setPublishActionMessage(
        CoreL10n.text("仓库访问 Token 已保存到 Keychain。"),
        status: .success
      )
      store.save()
      return true
    } catch {
      store.setPublishActionMessage(
        CoreL10n.format("仓库 Token 保存失败：%@", error.localizedDescription),
        status: .failure
      )
      return false
    }
  }

  public func refreshRepositoryTokenAvailability(store: WorkbenchStore) {
    do {
      repositoryTokenAvailability = try repositoryTokenAvailability(for: store.activeProfile)
    } catch {
      repositoryTokenAvailability = KeychainTokenAvailability(accessFailure: error)
    }
    store.publishingStore.removeDraftPublishPreviewSnapshots(
      forProfileID: store.activeProfileID
    )
  }

  public func refreshRepositoryTokenAvailability(updatesMessage: Bool, store: WorkbenchStore) {
    refreshRepositoryTokenAvailability(store: store)
    if updatesMessage {
      switch repositoryTokenAvailability.accessState {
      case .available:
        store.setPublishActionMessage(
          CoreL10n.text("仓库 Token 已配置。"),
          status: .success
        )
      case .missing:
        store.setPublishActionMessage(
          CoreL10n.text("仓库 Token 未配置。"),
          status: .warning
        )
      case .accessFailed:
        store.setPublishActionMessage(
          CoreL10n.format(
            "仓库 Token 状态读取失败：%@",
            repositoryTokenAvailability.accessFailureMessage ?? CoreL10n.text("未知错误")
          ),
          status: .failure
        )
      }
    }
  }

  public func deleteRepositoryAccessToken(store: WorkbenchStore) {
    do {
      try removeRepositoryToken(for: store.activeProfile)
      setRemoteRepositoryAccessCheck(nil, for: store.activeProfileID)
      refreshRepositoryTokenAvailability(store: store)
      store.setPublishActionMessage(
        CoreL10n.text("仓库 Token 已删除。"),
        status: .success
      )
      store.save()
    } catch {
      store.setPublishActionMessage(
        CoreL10n.format("仓库 Token 删除失败：%@", error.localizedDescription),
        status: .failure
      )
    }
  }

  @discardableResult
  public func checkRepositoryTokenAccess(store: WorkbenchStore) async
    -> RemoteRepositoryAccessCheck?
  {
    guard !store.isRemoteRepositoryPublishing else {
      store.setPublishActionMessage(
        CoreL10n.text("已有远端仓库操作正在运行，请等待完成。"),
        status: .warning
      )
      return nil
    }
    let profile = applyDetectedRepositoryRemoteIfNeeded(store: store)
    guard let operation = beginRemoteRepositoryCheck(profile: profile, store: store) else {
      store.setPublishActionMessage(
        CoreL10n.text("已有仓库权限检查或建仓任务正在运行，请等待完成。"),
        status: .warning
      )
      return nil
    }
    clearRemoteRepositoryAccessCheck(for: profile, store: store)
    defer { finishRemoteRepositoryCheck(operation) }
    do {
      let token = try repositoryAccessToken(for: profile)
      let check = try await remoteRepositoryPublishService.checkAccess(
        profile: profile, token: token)
      guard remoteRepositoryCheckIsCurrent(operation, store: store) else { return nil }
      setRemoteRepositoryAccessCheck(check, for: profile.id)
      repositoryTokenAvailability = try repositoryTokenAvailability(for: profile)
      store.publishingStore.removeDraftPublishPreviewSnapshots(forProfileID: profile.id)
      store.setPublishActionMessage(
        check.message,
        status: check.canWrite ? .success : .warning
      )
      store.save()
      store.refreshPublishPreviewInBackground(for: store.selectedDraft)
      await store.publishingStore.waitForPublishPreviewRefresh()
      await store.refreshBatchPublishPlanAsync()
      guard remoteRepositoryCheckIsCurrent(operation, store: store) else { return nil }
      return check
    } catch {
      guard remoteRepositoryCheckIsCurrent(operation, store: store) else { return nil }
      if RemoteRepositoryOperationContext.wasCancelled(error) {
        clearRemoteRepositoryAccessCheck(for: profile, store: store)
        store.setPublishActionMessage(
          CoreL10n.text("仓库连接检查已中断。"),
          status: .warning
        )
        return nil
      }
      await invalidateRemoteRepositoryAccessCheck(for: profile, store: store)
      store.setGitActionMessage(
        CoreL10n.format("仓库权限检查失败：%@", error.localizedDescription),
        status: .failure
      )
      return nil
    }
  }

  /// Ensures a fresh, write-capable proof exists immediately before a remote
  /// mutation. The check itself is read-only; callers must still perform their
  /// normal local and remote publish preflights after this returns.
  public func ensureRemoteRepositoryWriteAccess(
    for profile: SiteProfile,
    store: WorkbenchStore
  ) async -> Bool {
    guard profile.id == store.activeProfileID else {
      store.setPublishActionMessage(
        CoreL10n.text("当前站点已变化，请重新发起线上发布。"),
        status: .warning
      )
      return false
    }

    guard !isRemoteRepositoryChecking else {
      store.setPublishActionMessage(
        CoreL10n.text("仓库连接正在重新验证，请等待完成后再发布。"),
        status: .warning
      )
      return false
    }

    if let check = activeRemoteRepositoryAccessCheck(store: store) {
      guard check.canWrite else {
        store.setPublishActionMessage(
          CoreL10n.text("Token 无写入权限，无法线上发布。"),
          status: .failure
        )
        return false
      }
      return true
    }

    guard let check = await checkRepositoryTokenAccess(store: store) else {
      // checkRepositoryTokenAccess has already preserved the specific
      // configuration, in-progress, or transport failure for the user.
      return false
    }
    guard check.canWrite,
      activeRemoteRepositoryAccessCheck(store: store)?.canWrite == true
    else {
      store.setPublishActionMessage(
        CoreL10n.text("Token 无写入权限，无法线上发布。"),
        status: .failure
      )
      return false
    }
    return true
  }

  private func invalidateRemoteRepositoryAccessCheck(
    for profile: SiteProfile,
    store: WorkbenchStore
  ) async {
    clearRemoteRepositoryAccessCheck(for: profile, store: store)
    store.refreshPublishPreviewInBackground(for: store.selectedDraft)
    await store.publishingStore.waitForPublishPreviewRefresh()
    await store.refreshBatchPublishPlanAsync()
  }

  private func clearRemoteRepositoryAccessCheck(
    for profile: SiteProfile,
    store: WorkbenchStore
  ) {
    setRemoteRepositoryAccessCheck(nil, for: profile.id)
    store.publishingStore.removeDraftPublishPreviewSnapshots(forProfileID: profile.id)
    store.publishingStore.removeBatchRemotePublishPreviewSnapshot()
    store.save()
  }

  func setRemoteRepositoryAccessCheck(
    _ check: RemoteRepositoryAccessCheck?,
    for profileID: UUID
  ) {
    if let check {
      remoteRepositoryAccessCheckByProfileID[profileID] = check
    } else {
      remoteRepositoryAccessCheckByProfileID.removeValue(forKey: profileID)
    }
    if profileID == boundAutomationProfileID {
      remoteRepositoryAccessCheck = check
    }
  }

  public func activeRemoteRepositoryAccessCheck(store: WorkbenchStore)
    -> RemoteRepositoryAccessCheck?
  {
    guard let check = remoteRepositoryAccessCheck,
      remoteRepositoryAccessCheck(check, matches: store.activeProfile),
      check.isFresh()
    else {
      return nil
    }
    return check
  }

  public func hasStaleRemoteRepositoryAccessCheckForActiveProfile(store: WorkbenchStore) -> Bool {
    guard let check = remoteRepositoryAccessCheck else { return false }
    return !remoteRepositoryAccessCheck(check, matches: store.activeProfile) || !check.isFresh()
  }

  private func remoteRepositoryAccessCheck(
    _ check: RemoteRepositoryAccessCheck,
    matches profile: SiteProfile
  ) -> Bool {
    guard check.provider == profile.repositoryProvider,
      check.repositoryName == profile.repositoryDisplayName
    else {
      return false
    }
    if let targetBranch = check.targetBranch?.nilIfEmpty,
      targetBranch != (profile.branch.nilIfEmpty ?? "main")
    {
      return false
    }
    if let publishStrategy = check.publishStrategy,
      publishStrategy != profile.repositoryPublishStrategy
    {
      return false
    }
    guard let checkedAPIBaseURL = check.apiBaseURL?.nilIfEmpty else {
      return true
    }
    guard let profileAPIBaseURL = try? remoteRepositoryPublishService.apiBaseURL(for: profile)
    else {
      return false
    }
    return checkedAPIBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      == remoteRepositoryPublishService.normalizedAPIBaseURLString(profileAPIBaseURL)
  }
}
