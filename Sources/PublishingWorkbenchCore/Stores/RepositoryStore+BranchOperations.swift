import Foundation
import PublishingCoreSupport
import PublishingDomainContracts

extension RepositoryStore {
  public func switchActiveProfileRepositoryBranch(to branchName: String, store: WorkbenchStore)
    async
  {
    guard !isLocalRepositoryBranchOperationRunning else { return }
    let branchName = branchName.trimmedForPublishing
    let profile = store.activeProfile
    guard let operation = store.publishingStore.beginLocalRepositoryMutation(profile: profile)
    else {
      store.setPublishActionMessage(
        CoreL10n.text("已有仓库操作正在运行，请等待完成。"),
        status: .warning
      )
      return
    }
    isLocalRepositoryBranchOperationRunning = true
    defer {
      store.publishingStore.finishLocalRepositoryMutation(operation)
      isLocalRepositoryBranchOperationRunning = false
    }
    store.flushDraftBodyEditorBuffers()
    await store.waitForPendingSiteDraftFileWrites()
    guard operation.stillMatches(store.activeProfile) else {
      store.setPublishActionMessage(
        CoreL10n.text("当前站点或仓库已切换，已取消分支切换。"),
        status: .warning
      )
      return
    }

    let result = await Task.detached(priority: .userInitiated) { [repositoryService] in
      Result<Void, LocalRepositoryServiceError>(catching: {
        () throws(LocalRepositoryServiceError) in
        try repositoryService.switchLocalBranch(profile: profile, to: branchName)
      })
    }.value
    switch result {
    case .success:
      if alignPublishTarget(profileID: profile.id, branchName: branchName, store: store) {
        await scanRepositoryAsync(store: store)
        _ = await store.tickRepositoryAndDeploymentPolling(now: Date())
        store.setPublishActionMessage(
          CoreL10n.format("已切换本地工作分支并将发布目标设为 %@。", branchName),
          status: .success
        )
      } else {
        store.setPublishActionMessage(
          CoreL10n.format("原站点仓库已切换到 %@；当前站点已变化，未覆盖当前界面状态。", branchName),
          status: .warning
        )
      }
    case .failure(let error):
      let prefix = operation.stillMatches(store.activeProfile) ? "切换分支失败" : "原站点切换分支失败"
      store.setPublishActionMessage(
        CoreL10n.format("%@：%@", prefix, error.localizedDescription),
        status: .failure
      )
    }
  }

  public func createAndSwitchActiveProfileRepositoryBranch(
    name branchName: String,
    from sourceBranch: String? = nil,
    store: WorkbenchStore
  ) async {
    guard !isLocalRepositoryBranchOperationRunning else { return }
    let branchName = branchName.trimmedForPublishing
    let profile = store.activeProfile
    guard let operation = store.publishingStore.beginLocalRepositoryMutation(profile: profile)
    else {
      store.setPublishActionMessage(
        CoreL10n.text("已有仓库操作正在运行，请等待完成。"),
        status: .warning
      )
      return
    }
    isLocalRepositoryBranchOperationRunning = true
    defer {
      store.publishingStore.finishLocalRepositoryMutation(operation)
      isLocalRepositoryBranchOperationRunning = false
    }
    store.flushDraftBodyEditorBuffers()
    await store.waitForPendingSiteDraftFileWrites()
    guard operation.stillMatches(store.activeProfile) else {
      store.setPublishActionMessage(
        CoreL10n.text("当前站点或仓库已切换，已取消分支切换。"),
        status: .warning
      )
      return
    }

    let result = await Task.detached(priority: .userInitiated) { [repositoryService] in
      Result<Void, LocalRepositoryServiceError>(catching: {
        () throws(LocalRepositoryServiceError) in
        try repositoryService.createAndSwitchLocalBranch(
          profile: profile,
          branchName: branchName,
          from: sourceBranch
        )
      })
    }.value
    switch result {
    case .success:
      if alignPublishTarget(profileID: profile.id, branchName: branchName, store: store) {
        await scanRepositoryAsync(store: store)
        _ = await store.tickRepositoryAndDeploymentPolling(now: Date())
        store.setPublishActionMessage(
          CoreL10n.format("已创建并切换本地工作分支：%@。", branchName),
          status: .success
        )
      } else {
        store.setPublishActionMessage(
          CoreL10n.format("原站点仓库已创建并切换到 %@；当前站点已变化，未覆盖当前界面状态。", branchName),
          status: .warning
        )
      }
    case .failure(let error):
      let prefix = operation.stillMatches(store.activeProfile) ? "创建分支失败" : "原站点创建分支失败"
      store.setPublishActionMessage(
        CoreL10n.format("%@：%@", prefix, error.localizedDescription),
        status: .failure
      )
    }
  }

  @discardableResult
  private func alignPublishTarget(
    profileID: UUID,
    branchName: String,
    store: WorkbenchStore
  ) -> Bool {
    var profiles = store.profiles
    guard let index = profiles.firstIndex(where: { $0.id == profileID }) else {
      return false
    }
    profiles[index].branch = branchName
    store.setProfiles(profiles)
    store.save()
    return store.activeProfileID == profileID
  }
}
