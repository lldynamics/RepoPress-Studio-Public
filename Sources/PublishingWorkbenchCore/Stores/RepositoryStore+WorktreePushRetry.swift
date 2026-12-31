import Foundation

extension RepositoryStore {
  public func prepareRepositoryWorktreePushRetry(
    store: WorkbenchStore,
    buildConsent: RepositoryPublishBuildConsentHandler? = nil
  ) async -> RepositoryWorktreePushRetryConfirmation? {
    guard !isRemoteRepositoryPublishing,
      !isRemoteRepositoryChecking,
      !isRepositorySafeSyncOperationRunning,
      !isLocalRepositoryBranchOperationRunning,
      !store.isLocalRepositoryMutationRunning,
      store.publishingStore.remoteRepositoryMutationContext == nil,
      store.publishingStore.localRepositoryMutationContext == nil
    else {
      store.setGitActionMessage(
        CoreL10n.text("已有仓库操作正在运行，请等待完成。"),
        status: .warning
      )
      return nil
    }
    let profile = store.activeProfile
    await cancelAndAwaitRepositoryBackgroundWorkForSafeSync(store: store)
    guard !Task.isCancelled, store.activeProfile == profile else { return nil }
    let service = RepositoryWorktreePushRetryService()
    store.setGitActionMessage(
      CoreL10n.text("正在核对本地已提交但尚未推送的内容…"),
      status: .inProgress
    )
    do {
      let resolvedProfileRoot =
        profile.localRepositoryRootURL?.standardizedFileURL.resolvingSymlinksInPath().path
      let receipts = try store.worktreePushRecoveryStore.records(profileID: profile.id)
      for receipt in receipts
      where receipt.repositoryIdentity == DraftRepositoryIdentity(profile: profile)
        && receipt.repositoryRoot == resolvedProfileRoot
      {
        let result = try await Task.detached(priority: .userInitiated) {
          try service.confirmedRecordedPush(receipt, profile: profile)
        }.value
        guard !Task.isCancelled, store.activeProfile == profile else { return nil }
        if let result {
          let saved = store.restoreConfirmedReceipt(receipt, result: result, profile: profile)
          let message =
            result.verifiedInHistory
            ? CoreL10n.text("已核实此提交在远端分支历史中。分支已有更新，网站部署与页面版本仍需单独验证。")
            : CoreL10n.text("已核实此前的 Git 推送成功，并恢复发布记录。当前本地修改已保留；网站部署与页面版本仍需验证。")
          store.setGitActionMessage(
            saved
              ? message
              : CoreL10n.text("Git 推送已确认，但发布记录尚未保存。恢复证据已保留；修复保存问题后可重新核对，无需再次推送。"),
            status: saved ? .information : .warning)
          return nil
        }
      }
      let confirmation = try await RepositoryPublishBuildConsent.perform(
        profile: profile, store: store, handler: buildConsent
      ) { authorization in
        try service.prepare(profile: profile, buildAuthorization: authorization)
      }
      guard !Task.isCancelled, store.activeProfile == profile else {
        store.setGitActionMessage(
          CoreL10n.text("站点已切换，请重新审阅全部文件。"),
          status: .warning
        )
        return nil
      }
      store.setGitActionMessage(
        CoreL10n.format(
          "已找到 %@ 个待重试推送的本地提交，请确认文件清单。",
          String(confirmation.snapshot.commitCount)
        ),
        status: .information
      )
      return confirmation
    } catch RepositoryRemotePublicationEvidenceError.missingObject {
      guard !Task.isCancelled, store.activeProfile == profile else { return nil }
      store.setGitActionMessage(WorkbenchStore.missingPushHistoryMessage, status: .warning)
      return nil
    } catch RepositoryWorktreePublishError.noChanges {
      store.setGitActionMessage(
        CoreL10n.text("当前分支没有待重试推送的本地提交。"),
        status: .information
      )
      return nil
    } catch {
      store.setGitActionFailure(error)
      return nil
    }
  }

  public func retryRepositoryWorktreePush(
    _ confirmation: RepositoryWorktreePushRetryConfirmation,
    store: WorkbenchStore,
    buildConsent: RepositoryPublishBuildConsentHandler? = nil
  ) async -> RepositoryWorktreePublishResult? {
    guard !isRemoteRepositoryPublishing,
      !isRemoteRepositoryChecking,
      !isRepositorySafeSyncOperationRunning,
      !isLocalRepositoryBranchOperationRunning,
      !store.isLocalRepositoryMutationRunning,
      store.publishingStore.remoteRepositoryMutationContext == nil,
      store.publishingStore.localRepositoryMutationContext == nil
    else {
      store.setGitActionMessage(
        CoreL10n.text("已有仓库操作正在运行，请等待完成。"),
        status: .warning
      )
      return nil
    }
    let profile = store.activeProfile
    guard
      let operation = store.publishingStore.beginRemoteRepositoryMutation(
        profile: profile, store: store)
    else { return nil }
    defer { store.publishingStore.finishRemoteRepositoryMutation(operation, store: store) }
    await cancelAndAwaitRepositoryBackgroundWorkForSafeSync(store: store)
    guard !Task.isCancelled, store.activeProfile == profile else { return nil }
    let service = RepositoryWorktreePushRetryService()
    store.setGitActionMessage(
      CoreL10n.format(
        "正在以非强制方式重试推送 %@ 个本地提交…",
        String(confirmation.snapshot.commitCount)
      ),
      status: .inProgress
    )

    do {
      let pushedSHAs = Set(
        confirmation.snapshot.commitReviews.map(\.commitSHA) + [confirmation.snapshot.localHeadSHA]
      )
      let resolvedRoot =
        profile.localRepositoryRootURL?.standardizedFileURL.resolvingSymlinksInPath().path
      let receipts = try store.worktreePushRecoveryStore.records(profileID: profile.id).filter {
        pushedSHAs.contains($0.commitSHA) && $0.repositoryRoot == resolvedRoot
          && $0.repositoryIdentity == DraftRepositoryIdentity(profile: profile)
          && $0.branch == confirmation.snapshot.branch
          && $0.gitCommonDirectory == confirmation.snapshot.gitCommonDirectory
          && $0.pushOriginDigest
            == ArticleDraft.repositoryDocumentDigest(confirmation.snapshot.pushOriginURL)
      }
      let result = try await RepositoryPublishBuildConsent.perform(
        profile: profile, store: store, handler: buildConsent, checksResultContext: false
      ) { authorization in
        try service.push(
          profile: profile, confirmation: confirmation, buildAuthorization: authorization)
      }
      var recoverySaved = true
      if receipts.isEmpty {
        store.recordConfirmedWorktreePush(result, profile: profile, article: nil)
      } else {
        for receipt in receipts {
          // The retry service verified the complete reviewed outgoing
          // history and the exact pushed tip, not every old commit as HEAD.
          let receiptResult = RepositoryWorktreePublishResult(
            confirmedReceipt: receipt, observedTip: result.commitSHA)
          recoverySaved =
            store.restoreConfirmedReceipt(receipt, result: receiptResult, profile: profile)
            && recoverySaved
        }
      }
      store.setGitActionMessage(
        CoreL10n.format(
          "Git 推送已确认：本地提交 %@ 已到达 %@。网站部署与线上页面仍需另行验证。",
          String(result.commitSHA.prefix(8)),
          result.branch
        ),
        status: .information
      )
      if !recoverySaved {
        store.setGitActionMessage(
          CoreL10n.text("Git 推送已确认，但发布记录尚未保存。恢复证据已保留；修复保存问题后可重新核对，无需再次推送。"),
          status: .warning)
      }
      if store.activeProfileID == profile.id {
        await scanRepositoryAsync(store: store)
      }
      return result
    } catch let error as RepositoryWorktreePublishError {
      let status: PublishActionMessageStatus
      if case .commitSucceededButPushFailed = error {
        status = .warning
      } else {
        status = .failure
      }
      store.setGitActionFailure(error, status: status)
      if store.activeProfileID == profile.id {
        await scanRepositoryAsync(store: store)
      }
      return nil
    } catch {
      store.setGitActionFailure(error)
      return nil
    }
  }
}

extension WorkbenchStore {
  public func prepareRepositoryWorktreePushRetry(
    buildConsent: RepositoryPublishBuildConsentHandler? = nil
  )
    async -> RepositoryWorktreePushRetryConfirmation?
  {
    await repositoryStore.prepareRepositoryWorktreePushRetry(
      store: self, buildConsent: buildConsent)
  }

  public func retryRepositoryWorktreePush(
    _ confirmation: RepositoryWorktreePushRetryConfirmation,
    buildConsent: RepositoryPublishBuildConsentHandler? = nil
  ) async -> RepositoryWorktreePublishResult? {
    await repositoryStore.retryRepositoryWorktreePush(
      confirmation, store: self, buildConsent: buildConsent)
  }
}
