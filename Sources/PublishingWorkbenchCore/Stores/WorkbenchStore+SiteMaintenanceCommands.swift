import Foundation

extension WorkbenchStore {
  func isSiteMaintenanceSnapshotStaleState() -> Bool {
    siteMaintenanceStore.isStale()
  }

  func replaceSiteMaintenanceSnapshot(
    report: SiteMaintenanceReport,
    inputSignature: SiteMaintenanceReportInputSignature
  ) {
    siteMaintenanceStore.replaceSnapshot(
      report: report,
      profileID: activeProfileID,
      profileName: activeProfile.name,
      draftCount: visibleDrafts.count,
      inputSignature: inputSignature
    )
  }

  public var isSiteMaintenanceSnapshotStale: Bool {
    isSiteMaintenanceSnapshotStaleState()
  }

  public var isSiteMaintenanceSnapshotRefreshing: Bool {
    siteMaintenanceStore.isRefreshing
  }

  public var siteMaintenanceSnapshotErrorMessage: String? {
    siteMaintenanceStore.refreshErrorMessage
  }

  public func refreshSiteMaintenanceSnapshot(force: Bool = false) async {
    siteMaintenanceRefreshScheduleTask?.cancel()
    siteMaintenanceRefreshScheduleTask = nil

    // A startup word-count migration changes the maintenance input only after
    // its async calculation completes. Establish that derived-state baseline
    // before capturing the report signature.
    await waitForPendingDraftWordCountRefreshes()

    let input = publishingStore.siteMaintenanceReportInput(store: self)
    let signature = input.signature
    if !force, siteMaintenanceStore.hasCurrentSnapshot(for: signature) {
      return
    }

    siteMaintenanceRefreshTask?.cancel()
    siteMaintenanceRefreshGeneration &+= 1
    let generation = siteMaintenanceRefreshGeneration
    siteMaintenanceStore.setRefreshing(true)
    siteMaintenanceStore.setRefreshErrorMessage(nil)

    let service = publishingStore.siteMaintenanceService
    let localLinkAuditReport: SiteLinkAuditReport?
    if force {
      localLinkAuditReport = nil
    } else {
      do {
        localLinkAuditReport = try await localSiteLinkAuditReportAsync(
          drafts: input.drafts,
          profile: input.profile
        )
      } catch {
        siteMaintenanceRefreshTask = nil
        siteMaintenanceStore.setRefreshing(false)
        guard !(error is CancellationError) else { return }
        siteMaintenanceStore.setRefreshErrorMessage(error.localizedDescription)
        return
      }
    }
    let task = Task {
      try await service.reportAsync(
        drafts: input.drafts,
        profile: input.profile,
        releaseRecords: input.releaseRecords,
        maintenanceOperationRecords: input.maintenanceOperationRecords,
        now: input.now,
        linkAuditReport: localLinkAuditReport,
        validatesExternalLinks: force
      )
    }
    siteMaintenanceRefreshTask = task
    let result = await withTaskCancellationHandler {
      await task.result
    } onCancel: {
      task.cancel()
    }

    guard generation == siteMaintenanceRefreshGeneration else { return }
    siteMaintenanceRefreshTask = nil
    siteMaintenanceStore.setRefreshing(false)

    let currentInput = publishingStore.siteMaintenanceReportInput(store: self)
    guard currentInput.signature == signature else {
      scheduleSiteMaintenanceSnapshotRefresh()
      return
    }
    switch result {
    case .success(let report):
      replaceSiteMaintenanceSnapshot(report: report, inputSignature: signature)
    case .failure(let error):
      guard !(error is CancellationError) else { return }
      siteMaintenanceStore.setRefreshErrorMessage(error.localizedDescription)
    }
  }

  func scheduleSiteMaintenanceSnapshotRefresh() {
    siteMaintenanceRefreshScheduleTask?.cancel()
    siteMaintenanceRefreshScheduleTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(250))
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }
      self.siteMaintenanceRefreshScheduleTask = nil
      await self.refreshSiteMaintenanceSnapshot()
    }
  }

  @discardableResult
  public func recordMaintenanceOperation(
    for item: MaintenanceActionItem,
    summary: String? = nil
  ) -> MaintenanceOperationRecord {
    let record = publishingStore.recordMaintenanceOperation(
      for: item, summary: summary, store: self)
    invalidateSiteMaintenanceSnapshot()
    return record
  }

  public func relatedArticleSuggestions(for draft: ArticleDraft, limit: Int = 5)
    -> [SiteRelationSuggestion]
  {
    siteMaintenanceStore.relatedArticleSuggestions(
      for: draft.id,
      profileID: profile(for: draft).id,
      limit: limit
    )
  }
}
