import Foundation
import PublishingDomainContracts

extension DeploymentStore {
  public func reviewPollingEligibleRecords(
    for profileID: UUID,
    store: WorkbenchStore,
    includeLegacyRecords: Bool = false
  ) -> [ReleaseRecord] {
    let allowLegacyRecords = includeLegacyRecords && profileID == store.activeProfileID
    let records = store.releaseRecords.filter { record in
      guard record.kind == .remoteReviewRequest,
        record.reviewStatus?.state != .merged,
        record.reviewURL?.trimmedForPublishing.nilIfEmpty != nil,
        record.branchName?.trimmedForPublishing.nilIfEmpty != nil,
        record.targetBranch?.trimmedForPublishing.nilIfEmpty != nil,
        record.commitSHA?.trimmedForPublishing.nilIfEmpty != nil,
        record.siteProfileID == profileID || (allowLegacyRecords && record.siteProfileID == nil)
      else {
        return false
      }
      return true
    }
    .sorted { lhs, rhs in
      lhs.createdAt == rhs.createdAt
        ? lhs.id.uuidString < rhs.id.uuidString : lhs.createdAt < rhs.createdAt
    }
    guard records.count > Self.reviewStatusPollingLimitPerProfile else { return records }
    let cursor = reviewPollingCursorByProfileID[profileID, default: 0] % records.count
    let rotated = Array(records[cursor...]) + Array(records[..<cursor])
    return Array(rotated.prefix(Self.reviewStatusPollingLimitPerProfile))
  }

  public func reviewPollingEligibleRecordCount(
    for profileID: UUID,
    store: WorkbenchStore,
    includeLegacyRecords: Bool = false
  ) -> Int {
    reviewPollingEligibleRecordsUnbounded(
      for: profileID,
      store: store,
      includeLegacyRecords: includeLegacyRecords
    ).count
  }

  @discardableResult
  public func refreshRemoteReviewStatus(
    for record: ReleaseRecord,
    store: WorkbenchStore,
    updatesMessage: Bool = true,
    checkedAt: Date = Date()
  ) async throws -> RemoteRepositoryReviewStatusSnapshot {
    let profile = store.profile(for: record)
    let updatesProfileUI = updatesMessage
    let requestID = UUID()
    latestReviewStatusRequestIDByRecord[record.id] = requestID
    if updatesProfileUI {
      activeReviewStatusRequestIDsByProfileID[profile.id, default: []].insert(requestID)
      refreshDeploymentStatusChecking(for: profile.id)
      setDeploymentStatusMessage(
        CoreL10n.text("正在检查 PR/MR 合并状态..."),
        for: profile.id
      )
    }
    defer {
      if updatesProfileUI {
        activeReviewStatusRequestIDsByProfileID[profile.id]?.remove(requestID)
        if activeReviewStatusRequestIDsByProfileID[profile.id]?.isEmpty == true {
          activeReviewStatusRequestIDsByProfileID.removeValue(forKey: profile.id)
        }
      }
      if latestReviewStatusRequestIDByRecord[record.id] == requestID {
        latestReviewStatusRequestIDByRecord.removeValue(forKey: record.id)
      }
      if updatesProfileUI {
        refreshDeploymentStatusChecking(for: profile.id)
      }
    }

    do {
      guard let token = try repositoryTokenStore.repositoryToken(for: profile) else {
        throw RemoteRepositoryPublishError.missingToken
      }
      let snapshot = try await remoteRepositoryPublishService.reviewStatus(
        for: record,
        profile: profile,
        token: token,
        checkedAt: checkedAt
      )
      guard latestReviewStatusRequestIDByRecord[record.id] == requestID,
        store.profiles.first(where: { $0.id == profile.id }) == profile,
        store.releaseRecords.contains(where: { $0.id == record.id })
      else {
        throw CancellationError()
      }
      try applyRemoteReviewStatus(snapshot, matching: record, store: store)
      if updatesProfileUI {
        setDeploymentStatusMessage(reviewStatusMessage(snapshot, record: record), for: profile.id)
      }
      store.save()
      return snapshot
    } catch {
      if updatesProfileUI,
        !Task.isCancelled,
        !(error is CancellationError)
      {
        setDeploymentStatusMessage(
          CoreL10n.format("PR/MR 状态检查失败：%@", error.localizedDescription),
          for: profile.id
        )
      }
      throw error
    }
  }

  private func reviewStatusMessage(
    _ snapshot: RemoteRepositoryReviewStatusSnapshot,
    record: ReleaseRecord
  ) -> String {
    guard snapshot.state == .merged,
      let observedHead = snapshot.headCommitSHA?.trimmedForPublishing.nilIfEmpty,
      let originalHead = record.commitSHA?.trimmedForPublishing.nilIfEmpty,
      observedHead.caseInsensitiveCompare(originalHead) != .orderedSame,
      observedHead.caseInsensitiveCompare(
        record.acceptedReviewHeadCommitSHA?.trimmedForPublishing ?? "")
        != .orderedSame
    else { return snapshot.message }
    return CoreL10n.text("PR/MR 已合并，但 head commit 已漂移；请先确认新的 Review Commit，才会开始部署归因。")
  }

  private func applyRemoteReviewStatus(
    _ snapshot: RemoteRepositoryReviewStatusSnapshot,
    matching record: ReleaseRecord,
    store: WorkbenchStore
  ) throws {
    guard snapshot.provider == record.repositoryProvider,
      record.reviewNumber == nil || snapshot.reviewNumber == record.reviewNumber,
      snapshot.reviewURL == record.reviewURL,
      snapshot.sourceBranch == record.branchName,
      snapshot.targetBranch == record.targetBranch
    else { throw RemoteRepositoryPublishError.invalidResponse }
    var didApply = false
    for index in store.publishingStore.releaseRecords.indices {
      let candidate = store.publishingStore.releaseRecords[index]
      guard candidate.id == record.id,
        candidate.kind == .remoteReviewRequest,
        candidate.siteProfileID == record.siteProfileID,
        candidate.repositoryProvider == record.repositoryProvider,
        candidate.repositoryBaseURL == record.repositoryBaseURL,
        candidate.repoOwner == record.repoOwner,
        candidate.repoName == record.repoName,
        candidate.reviewNumber == record.reviewNumber,
        candidate.reviewURL == record.reviewURL,
        candidate.branchName == record.branchName,
        candidate.targetBranch == record.targetBranch,
        candidate.commitSHA == record.commitSHA
      else {
        continue
      }

      var updated = candidate
      updated.reviewNumber = snapshot.reviewNumber
      updated.reviewURL = snapshot.reviewURL
      updated.reviewStatus = snapshot
      if deploymentStatusSnapshots[updated.id]?.expectedCommitSHA != snapshot.mergeCommitSHA {
        deploymentStatusSnapshots.removeValue(forKey: updated.id)
        deploymentStatusHistory.removeValue(forKey: updated.id)
      }
      store.publishingStore.releaseRecords[index] = updated
      didApply = true
      break
    }
    guard didApply else { throw RemoteRepositoryPublishError.invalidResponse }
  }

  public func acceptObservedReviewHead(
    for record: ReleaseRecord,
    store: WorkbenchStore,
    acceptedAt: Date = Date()
  ) throws {
    guard let observedHead = record.reviewStatus?.headCommitSHA?.trimmedForPublishing.nilIfEmpty,
      record.hasUnconfirmedReviewHeadDrift,
      let index = store.publishingStore.releaseRecords.firstIndex(where: {
        $0.id == record.id && $0.commitSHA == record.commitSHA
          && $0.reviewStatus == record.reviewStatus
      })
    else { throw RemoteRepositoryPublishError.invalidResponse }
    store.publishingStore.releaseRecords[index].acceptedReviewHeadCommitSHA = observedHead
    store.publishingStore.releaseRecords[index].acceptedReviewHeadAt = acceptedAt
    deploymentStatusSnapshots.removeValue(forKey: record.id)
    deploymentStatusHistory.removeValue(forKey: record.id)
    store.save()
    setDeploymentStatusMessage(
      CoreL10n.text("已确认新的 Review Commit，可继续检查部署状态。"),
      for: record.siteProfileID ?? store.activeProfileID
    )
  }

  func reportReviewHeadAcceptanceFailure(
    for record: ReleaseRecord,
    store: WorkbenchStore
  ) {
    setDeploymentStatusMessage(
      CoreL10n.text("发布记录已变化，未确认 Review Commit；请重新检查 PR/MR 后再试。"),
      for: record.siteProfileID ?? store.activeProfileID
    )
  }

  func reviewPollingEligibleRecordsUnbounded(
    for profileID: UUID,
    store: WorkbenchStore,
    includeLegacyRecords: Bool
  ) -> [ReleaseRecord] {
    let allowLegacyRecords = includeLegacyRecords && profileID == store.activeProfileID
    return store.releaseRecords.filter { record in
      record.kind == .remoteReviewRequest
        && record.reviewStatus?.state != .merged
        && record.reviewURL?.trimmedForPublishing.nilIfEmpty != nil
        && record.branchName?.trimmedForPublishing.nilIfEmpty != nil
        && record.targetBranch?.trimmedForPublishing.nilIfEmpty != nil
        && record.commitSHA?.trimmedForPublishing.nilIfEmpty != nil
        && (record.siteProfileID == profileID
          || (allowLegacyRecords && record.siteProfileID == nil))
    }.sorted { lhs, rhs in
      lhs.createdAt == rhs.createdAt
        ? lhs.id.uuidString < rhs.id.uuidString : lhs.createdAt < rhs.createdAt
    }
  }
}
