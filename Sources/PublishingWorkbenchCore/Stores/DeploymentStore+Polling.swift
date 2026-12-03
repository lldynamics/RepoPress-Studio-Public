import Foundation
import PublishingDomainContracts

extension DeploymentStore {
  @discardableResult
  public func tickDeploymentPolling(
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    await tickDeploymentPolling(for: store.activeProfileID, store: store, now: now)
  }

  @discardableResult
  public func tickDeploymentPolling(
    for profileID: UUID,
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    let settings = deploymentPollingSettings(for: profileID)
    let state = deploymentPollingState(for: profileID)
    guard settings.isDue(lastRunAt: state.lastRunAt, now: now) else {
      return false
    }
    return await runDeploymentPolling(for: profileID, store: store, now: now)
  }

  @discardableResult
  public func runDeploymentPolling(
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    await runDeploymentPolling(for: store.activeProfileID, store: store, now: now)
  }

  @discardableResult
  public func runDeploymentPolling(
    for profileID: UUID,
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    await runDeploymentPolling(
      for: profileID,
      store: store,
      now: now,
      allowsDisabledAutomation: false
    )
  }

  /// An explicit user request may check pending records even when scheduled
  /// polling is off. The scheduled tick continues to honor the setting.
  @discardableResult
  public func runDeploymentPollingManually(
    store: WorkbenchStore,
    now: Date = Date()
  ) async -> Bool {
    await runDeploymentPolling(
      for: store.activeProfileID,
      store: store,
      now: now,
      allowsDisabledAutomation: true
    )
  }

  private func runDeploymentPolling(
    for profileID: UUID,
    store: WorkbenchStore,
    now: Date,
    allowsDisabledAutomation: Bool
  ) async -> Bool {
    guard !activeDeploymentPollingProfileIDs.contains(profileID),
      let frozenProfile = store.profiles.first(where: { $0.id == profileID })
    else {
      return false
    }
    activeDeploymentPollingProfileIDs.insert(profileID)
    refreshDeploymentStatusChecking(for: profileID)
    defer {
      activeDeploymentPollingProfileIDs.remove(profileID)
      refreshDeploymentStatusChecking(for: profileID)
    }
    let settings = deploymentPollingSettings(for: profileID)
    guard settings.isEnabled || allowsDisabledAutomation else {
      setPollingState(
        DeploymentPollingState(
          status: .disabled,
          message: CoreL10n.text("远端发布状态自动检查已关闭。")
        ),
        for: profileID
      )
      store.save()
      return false
    }
    let runGeneration = beginDeploymentPollingRun(for: profileID)

    // A nil siteProfileID is a legacy record whose owner can only be inferred
    // from the active compatibility view. Background profiles must never
    // claim such records for themselves.
    let reviewRecords = reviewPollingEligibleRecords(
      for: profileID,
      store: store,
      includeLegacyRecords: profileID == store.activeProfileID
    )
    let reviewRecordCount = reviewPollingEligibleRecordsUnbounded(
      for: profileID, store: store, includeLegacyRecords: profileID == store.activeProfileID
    ).count
    let initialDeploymentRecords = deploymentPollingEligibleRecords(
      for: profileID,
      store: store,
      includeLegacyRecords: profileID == store.activeProfileID
    )
    guard !reviewRecords.isEmpty || !initialDeploymentRecords.isEmpty else {
      setPollingState(
        DeploymentPollingState(
          status: .noEligibleRecords,
          lastRunAt: now,
          nextRunAt: settings.isEnabled ? settings.nextRunDate(after: now) : nil,
          checkedRecordCount: 0,
          checkedRecords: [],
          message: CoreL10n.text("当前没有需要轮询的 PR/MR 或部署记录。")
        ),
        for: profileID
      )
      store.save()
      return true
    }

    var reviewCheckedCount = 0
    var reviewMergedCount = 0
    var reviewClosedCount = 0
    var reviewFailureCount = 0
    var reviewFailures: [DeploymentPollingReviewFailureSummary] = []
    for record in reviewRecords {
      do {
        let snapshot = try await refreshRemoteReviewStatus(
          for: record,
          store: store,
          updatesMessage: false,
          checkedAt: now
        )
        reviewCheckedCount += 1
        switch snapshot.state {
        case .merged:
          reviewMergedCount += 1
        case .closedWithoutMerge:
          reviewClosedCount += 1
        case .open, .locked:
          break
        }
      } catch is CancellationError {
        return false
      } catch {
        guard !Task.isCancelled else { return false }
        reviewFailureCount += 1
        if reviewFailures.count < Self.reviewFailureSummaryLimit {
          reviewFailures.append(
            DeploymentPollingReviewFailureSummary(
              recordID: record.id,
              title: record.draftTitle ?? record.title,
              reviewURL: record.reviewURL,
              message: error.localizedDescription,
              checkedAt: now
            )
          )
        }
      }

      guard
        isCurrentDeploymentPollingRun(
          profileID: profileID,
          generation: runGeneration,
          settings: settings,
          frozenProfile: frozenProfile,
          store: store
        )
      else {
        return false
      }
    }
    if reviewRecordCount > 0 {
      reviewPollingCursorByProfileID[profileID] =
        (reviewPollingCursorByProfileID[profileID, default: 0] + reviewRecords.count)
        % reviewRecordCount
    }

    // Re-evaluate after Review checks. A record becomes deployment-eligible
    // only after a verified merged state supplied a target-branch commit.
    let deploymentRecords = deploymentPollingEligibleRecords(
      for: profileID,
      store: store,
      includeLegacyRecords: profileID == store.activeProfileID
    )
    var deploymentCheckedCount = 0
    var checkedRecords: [DeploymentPollingRecordSummary] = []
    for record in deploymentRecords {
      // The short-lived article task owns its own cadence. Do not duplicate
      // it through the optional site-wide polling schedule.
      guard articlePublishProgress(for: record, store: store, now: now)?.isPending != true,
        !isCheckingDeploymentRecord(record.id)
      else { continue }
      if let snapshot = await refreshDeploymentStatus(
        for: record, store: store, updatesMessage: false)
      {
        guard
          isCurrentDeploymentPollingRun(
            profileID: profileID,
            generation: runGeneration,
            settings: settings,
            frozenProfile: frozenProfile,
            store: store
          )
        else {
          return false
        }
        let releaseStatus = releaseLedgerService.ledger(
          releaseRecords: [record],
          deploymentStatusSnapshots: activeProfileDeploymentStatusSnapshots(for: [record])
        ).entries.first { $0.id == record.id }?.status
        deploymentCheckedCount += 1
        checkedRecords.append(
          DeploymentPollingRecordSummary(
            recordID: record.id,
            title: record.draftTitle ?? record.title,
            releaseStatus: releaseStatus,
            provider: snapshot.provider,
            level: snapshot.level,
            message: snapshot.message,
            checkedAt: snapshot.checkedAt
          )
        )
      }
    }

    guard
      isCurrentDeploymentPollingRun(
        profileID: profileID,
        generation: runGeneration,
        settings: settings,
        frozenProfile: frozenProfile,
        store: store
      )
    else {
      return false
    }

    let state = DeploymentPollingState(
      status: pollingStatus(
        reviewCheckedCount: reviewCheckedCount,
        deploymentCheckedCount: deploymentCheckedCount,
        reviewFailureCount: reviewFailureCount
      ),
      lastRunAt: now,
      nextRunAt: settings.isEnabled ? settings.nextRunDate(after: now) : nil,
      checkedRecordCount: reviewCheckedCount + deploymentCheckedCount,
      checkedRecords: checkedRecords,
      reviewCheckedRecordCount: reviewCheckedCount,
      reviewMergedCount: reviewMergedCount,
      reviewClosedCount: reviewClosedCount,
      reviewFailureCount: reviewFailureCount,
      reviewFailureRecords: reviewFailures,
      message: deploymentPollingMessage(
        checkedCount: deploymentCheckedCount,
        checkedRecords: checkedRecords,
        reviewCheckedCount: reviewCheckedCount,
        reviewMergedCount: reviewMergedCount,
        reviewClosedCount: reviewClosedCount,
        reviewFailureCount: reviewFailureCount
      )
    )
    setPollingState(state, for: profileID)
    setDeploymentStatusMessage(state.message, for: profileID)
    store.save()
    return true
  }

  private func pollingStatus(
    reviewCheckedCount: Int,
    deploymentCheckedCount: Int,
    reviewFailureCount: Int
  ) -> DeploymentPollingStatus {
    if reviewFailureCount == 0 { return .checked }
    return reviewCheckedCount + deploymentCheckedCount > 0 ? .partial : .failed
  }

  private func deploymentPollingMessage(
    checkedCount: Int,
    checkedRecords: [DeploymentPollingRecordSummary],
    reviewCheckedCount: Int,
    reviewMergedCount: Int,
    reviewClosedCount: Int,
    reviewFailureCount: Int
  ) -> String {
    guard checkedCount > 0 || reviewCheckedCount > 0 || reviewFailureCount > 0 else {
      return CoreL10n.text("远端发布状态检查已运行，但没有成功取得可用结果。")
    }

    var sections: [String] = []
    if reviewCheckedCount > 0 {
      var reviewParts = [
        CoreL10n.format("已合并 %@", String(reviewMergedCount)),
        CoreL10n.format("未合并关闭 %@", String(reviewClosedCount)),
      ]
      let pendingCount = max(0, reviewCheckedCount - reviewMergedCount - reviewClosedCount)
      reviewParts.append(CoreL10n.format("等待中 %@", String(pendingCount)))
      sections.append(
        CoreL10n.format(
          "Review %@ 条（%@）",
          String(reviewCheckedCount),
          reviewParts.joined(separator: CoreL10n.text("，"))
        )
      )
    }
    if reviewFailureCount > 0 {
      sections.append(CoreL10n.format("Review 检查失败 %@ 条", String(reviewFailureCount)))
    }

    guard checkedCount > 0 else {
      return CoreL10n.format(
        "远端发布状态检查完成：%@。",
        sections.joined(separator: CoreL10n.text("；"))
      )
    }

    let successCount = checkedRecords.filter(\.isResolvedSuccess).count
    let runningCount = checkedRecords.filter { $0.level == .running }.count
    let failedCount = checkedRecords.filter { $0.level == .failed }.count
    let unknownCount = checkedRecords.filter { $0.level == .unknown }.count
    let remoteRecoveryCount = checkedRecords.filter(\.isPendingRemoteRecovery).count
    var parts = [
      CoreL10n.format("正常 %@", String(successCount)),
      CoreL10n.format("部署中 %@", String(runningCount)),
    ]
    if remoteRecoveryCount > 0 {
      parts.append(CoreL10n.format("远端恢复待确认 %@", String(remoteRecoveryCount)))
    }
    if failedCount > 0 {
      parts.append(CoreL10n.format("失败 %@", String(failedCount)))
    }
    if unknownCount > 0 {
      parts.append(CoreL10n.format("未知 %@", String(unknownCount)))
    }
    sections.append(
      CoreL10n.format(
        "部署 %@ 条（%@）",
        String(checkedCount),
        parts.joined(separator: CoreL10n.text("，"))
      )
    )
    return CoreL10n.format(
      "远端发布状态检查完成：%@。",
      sections.joined(separator: CoreL10n.text("；"))
    )
  }
}
