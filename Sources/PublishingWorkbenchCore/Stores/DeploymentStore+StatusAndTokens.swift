import Foundation
import PublishingDomainContracts

extension DeploymentStore {
  public func canCheckDeploymentStatus(
    for record: ReleaseRecord,
    store: WorkbenchStore
  ) -> Bool {
    guard releaseCanHaveDeployment(record),
      let profile = deploymentProfile(for: record, store: store)
    else { return false }
    return deploymentStatusReadiness(
      for: profile, tokenAvailability: resolvedDeploymentTokenAvailability(for: profile)
    ).canCheckAnyStatus
  }

  @discardableResult
  public func refreshDeploymentStatus(
    for record: ReleaseRecord,
    store: WorkbenchStore,
    updatesMessage: Bool = true,
    articleDraftID: UUID? = nil
  ) async -> DeploymentStatusSnapshot? {
    guard let profile = deploymentProfile(for: record, store: store) else { return nil }
    let updatesProfileUI = updatesMessage
    guard canCheckDeploymentStatus(for: record, store: store) else {
      if updatesProfileUI {
        setDeploymentStatusMessage(
          deploymentStatusReadiness(for: record, store: store).nextStep,
          for: profile.id
        )
      }
      return nil
    }

    let storedRecord = store.releaseRecords.first(where: { $0.id == record.id })
    let previousSnapshot = deploymentStatusSnapshots[record.id]
    let requestID = UUID()
    latestDeploymentStatusRequestIDByRecord[record.id] = requestID
    if updatesProfileUI {
      activeDeploymentStatusRequestIDsByProfileID[profile.id, default: []].insert(requestID)
      refreshDeploymentStatusChecking(for: profile.id)
      setDeploymentStatusMessage(CoreL10n.text("正在检查部署状态..."), for: profile.id)
    }
    defer {
      if updatesProfileUI {
        activeDeploymentStatusRequestIDsByProfileID[profile.id]?.remove(requestID)
        if activeDeploymentStatusRequestIDsByProfileID[profile.id]?.isEmpty == true {
          activeDeploymentStatusRequestIDsByProfileID.removeValue(forKey: profile.id)
        }
      }
      if latestDeploymentStatusRequestIDByRecord[record.id] == requestID {
        latestDeploymentStatusRequestIDByRecord.removeValue(forKey: record.id)
      }
      if updatesProfileUI {
        refreshDeploymentStatusChecking(for: profile.id)
      }
    }

    let token: String?
    let tokenAccessFailureMessage: String?
    do {
      token = try deploymentAccessToken(for: profile)
      tokenAccessFailureMessage = nil
    } catch {
      token = nil
      tokenAccessFailureMessage = CoreL10n.format(
        "部署 Token 状态读取失败：%@",
        error.localizedDescription
      )
      if profile.id == store.activeProfile.id {
        deploymentTokenAvailability = KeychainTokenAvailability(accessFailure: error)
      }
      if updatesProfileUI {
        setDeploymentStatusMessage(tokenAccessFailureMessage, for: profile.id)
      }
      let fallbackReadiness = deploymentStatusReadiness(
        for: profile,
        hasToken: false
      )
      guard fallbackReadiness.canCheckAnyStatus else {
        return nil
      }
    }
    let snapshot = await deploymentStatusService.check(
      profile: profile,
      releaseRecord: record.deploymentAttributionRecord,
      token: token,
      articleDraftID: articleDraftID,
      previousSnapshot: previousSnapshot, repositoryTokenStore: repositoryTokenStore
    )
    guard latestDeploymentStatusRequestIDByRecord[record.id] == requestID else {
      return nil
    }
    guard store.profiles.first(where: { $0.id == profile.id }) == profile else {
      return nil
    }
    guard store.releaseRecords.first(where: { $0.id == record.id }) == storedRecord,
      storedRecord == nil || storedRecord == record
    else { return nil }
    recordDeploymentStatusSnapshot(snapshot, for: record)
    if storedRecord != nil {
      store.markVerifiedArticlesAsPublished(record: record, snapshot: snapshot, profile: profile)
      completeArticlePublishTracking(record: record, snapshot: snapshot, store: store)
    }
    if updatesProfileUI {
      let statusMessage = CoreL10n.format(
        "%@：%@",
        snapshot.provider.displayName,
        snapshot.level.displayName
      )
      setDeploymentStatusMessage(
        [tokenAccessFailureMessage, statusMessage]
          .compactMap { $0 }
          .joined(separator: "\n"),
        for: profile.id
      )
    }
    store.save()
    return snapshot
  }

  public func recordDeploymentStatusSnapshot(
    _ snapshot: DeploymentStatusSnapshot, for record: ReleaseRecord
  ) {
    deploymentStatusSnapshots[record.id] = snapshot
    deploymentStatusHistory[record.id] = Array(
      ([snapshot] + (deploymentStatusHistory[record.id] ?? []))
        .sorted { $0.checkedAt > $1.checkedAt }
        .prefix(Self.deploymentStatusHistoryLimitPerRecord)
    )
  }

  @discardableResult
  public func saveDeploymentAccessToken(_ token: String, store: WorkbenchStore) -> Bool {
    do {
      try deploymentTokenStore.saveToken(
        token.trimmedForPublishing,
        for: store.activeProfile,
        scope: deploymentTokenScope(for: store.activeProfile),
        originURLText: deploymentCredentialOriginURLText(for: store.activeProfile)
      )
      refreshDeploymentTokenAvailability(store: store)
      setDeploymentStatusMessage(
        CoreL10n.format(
          "%@ 部署 Token 已保存。",
          deploymentProvider(for: store.activeProfile).displayName
        ),
        for: store.activeProfileID
      )
      return true
    } catch {
      setDeploymentStatusMessage(
        CoreL10n.format("部署 Token 保存失败：%@", error.localizedDescription),
        for: store.activeProfileID
      )
      return false
    }
  }

  public func deleteDeploymentAccessToken(store: WorkbenchStore) {
    do {
      try deploymentTokenStore.deleteToken(
        for: store.activeProfile,
        scope: deploymentTokenScope(for: store.activeProfile),
        originURLText: deploymentCredentialOriginURLText(for: store.activeProfile)
      )
      refreshDeploymentTokenAvailability(store: store)
      setDeploymentStatusMessage(
        CoreL10n.format(
          "%@ 部署 Token 已删除。",
          deploymentProvider(for: store.activeProfile).displayName
        ),
        for: store.activeProfileID
      )
    } catch {
      setDeploymentStatusMessage(
        CoreL10n.format("部署 Token 删除失败：%@", error.localizedDescription),
        for: store.activeProfileID
      )
    }
  }

  public func refreshDeploymentTokenAvailability(store: WorkbenchStore) {
    let profile = store.activeProfile
    deploymentTokenAvailability = resolvedDeploymentTokenAvailability(for: profile)
    if let accessFailureMessage = deploymentTokenAvailability.accessFailureMessage {
      setDeploymentStatusMessage(
        CoreL10n.format("部署 Token 状态读取失败：%@", accessFailureMessage),
        for: profile.id
      )
    }
  }

  func resolvedDeploymentTokenAvailability(
    for profile: SiteProfile
  ) -> KeychainTokenAvailability {
    do {
      return try deploymentTokenStore.availability(
        for: profile,
        scope: deploymentTokenScope(for: profile),
        originURLText: deploymentCredentialOriginURLText(for: profile)
      )
    } catch {
      return KeychainTokenAvailability(accessFailure: error)
    }
  }

  private func deploymentAccessToken(for profile: SiteProfile) throws -> String? {
    try deploymentTokenStore.token(
      for: profile,
      scope: deploymentTokenScope(for: profile),
      originURLText: deploymentCredentialOriginURLText(for: profile)
    )
  }

  private func deploymentTokenScope(for profile: SiteProfile) -> KeychainTokenScope {
    .deployment(deploymentProvider(for: profile))
  }

  private func deploymentProvider(for profile: SiteProfile) -> DeploymentProvider {
    if let provider = profile.deploymentProvider {
      return provider
    }
    return profile.repositoryProvider == .github ? .githubPages : .gitlabPages
  }

  private func deploymentCredentialOriginURLText(for profile: SiteProfile) -> String {
    switch deploymentProvider(for: profile) {
    case .githubPages:
      return profile.repositoryBaseURL.nilIfEmpty ?? RepositoryProvider.github.defaultBaseURL
    case .gitlabPages:
      return profile.repositoryBaseURL.nilIfEmpty ?? RepositoryProvider.gitlab.defaultBaseURL
    case .netlify:
      return "https://api.netlify.com"
    case .vercel:
      return "https://api.vercel.com"
    case .cloudflarePages:
      return "https://api.cloudflare.com"
    case .custom:
      return profile.deploymentStatusEndpointURL?.nilIfEmpty ?? ""
    }
  }
}
