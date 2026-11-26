import Foundation
import PublishingSyncCore

extension WorkbenchStore {
  /// Prepares the first writing session without changing any window's article
  /// selection. The result belongs to this invocation, not the shared banner.
  public func prepareRepositoryForWriting(
    expectedProfile: SiteProfile
  ) async -> LocalContentImportOperationResult {
    guard !Task.isCancelled, activeProfile == expectedProfile else {
      return .empty(outcome: .cancelled)
    }
    let discovery = RepositoryContentChangeMonitorCoordinator.shared(store: self)
    let lease = discovery.pauseAutomaticDiscoveryForWriting()
    defer { discovery.resumeAutomaticDiscoveryAfterWriting(lease) }
    // Freeze the repository identity before waiting for the previous reader.
    let target = SiteOperationConfirmationTarget(profile: expectedProfile)
    await discovery.waitForAutomaticDiscoveryTasks()
    guard !Task.isCancelled, target.matches(activeProfile),
      let completion = await repositoryStore.scanRepositoryForCompletion(store: self),
      completion.target.profile == expectedProfile,
      repositoryStore.isCurrentRepositoryScanCompletion(completion, store: self)
    else { return .empty(outcome: .cancelled) }
    let report = completion.report
    guard !report.rootPath.isEmpty, report.contentRootExists,
      !report.preflightIssues.contains(where: {
        $0.severity == .error && ($0.field == "repository" || $0.field == "contentRoot")
      })
    else { return .empty(outcome: .failed) }

    let result = await publishingStore.importMissingDraftsFromLocalRepositoryOperation(
      store: self,
      focusImportedDraft: false,
      expectedProfile: expectedProfile
    )
    guard !Task.isCancelled, activeProfile == expectedProfile else {
      return .empty(outcome: .cancelled)
    }
    if result.summary.insertedCount > 0 {
      invalidateDraftDerivedCaches()
      recordContentImport(result, profileID: expectedProfile.id, actor: .background)
    }
    return result
  }

  public func scanRepositoryAsync() async {
    if let completion = await repositoryStore.scanRepositoryForCompletion(store: self) {
      await importMissingDraftsAfterRepositoryScan(completion)
    }
  }

  /// Refreshes the status display without importing repository articles into
  /// the writing library. Menu bar inspection must remain read-only.
  public func refreshRepositoryReportAsync() async {
    await repositoryStore.scanRepositoryAsync(store: self)
  }

  public func requestRepositoryScan() {
    Task { [weak self] in
      guard let self else { return }
      await self.scanRepositoryAsync()
    }
  }

  public func cancelRepositoryScan() {
    repositoryStore.cancelRepositoryScan()
  }

  public func rememberRepositoryRootAsync(_ url: URL) async {
    guard !Task.isCancelled else { return }
    let discovery = RepositoryContentChangeMonitorCoordinator.shared(store: self)
    let lease = discovery.pauseAutomaticDiscoveryForWriting()
    defer { discovery.resumeAutomaticDiscoveryAfterWriting(lease) }
    guard
      let completion = await repositoryStore.rememberRepositoryRootForCompletion(
        url, store: self)
    else { return }
    // The scan can finish before the cancelled discovery releases its import context.
    await discovery.waitForAutomaticDiscoveryTasks()
    await importMissingDraftsAfterRepositoryScan(completion)
  }

  private func importMissingDraftsAfterRepositoryScan(_ completion: RepositoryScanCompletion) async
  {
    guard repositoryStore.isCurrentRepositoryScanCompletion(completion, store: self) else { return }
    _ = await importMissingDraftsFromLocalRepository(expectedProfile: completion.target.profile)
  }

  public var repositorySyncCommandPlan: RepositorySyncCommandPlan? {
    repositoryStore.repositorySyncCommandPlan(store: self)
  }

  public var repositoryAutoSyncReviewMarkdown: String {
    repositoryStore.repositoryAutoSyncReviewMarkdown
  }

  public func updateRepositoryAutoSyncSettings(_ settings: RepositoryAutoSyncSettings) {
    repositoryStore.updateRepositoryAutoSyncSettings(settings, store: self)
  }

  @discardableResult
  public func importDraftsFromLocalRepositoryAsync() async -> LocalContentImportMergeSummary {
    let profileID = activeProfileID
    let operationResult = await publishingStore.importDraftsFromLocalRepositoryAsyncOperation(
      store: self
    )
    invalidateDraftDerivedCaches()
    recordContentImport(operationResult, profileID: profileID)
    return operationResult.summary
  }

  @discardableResult
  public func importMissingDraftsFromLocalRepository() async -> Int {
    await importMissingDraftsFromLocalRepository(expectedProfile: activeProfile)
  }

  func importMissingDraftsFromLocalRepository(expectedProfile: SiteProfile) async -> Int {
    let result = await publishingStore.importMissingDraftsFromLocalRepositoryOperation(
      store: self, expectedProfile: expectedProfile
    )
    let insertedCount = result.summary.insertedCount
    if insertedCount > 0 {
      invalidateDraftDerivedCaches()
      recordContentImport(
        LocalContentImportOperationResult(
          summary: LocalContentImportMergeSummary(
            insertedCount: insertedCount,
            updatedCount: 0,
            skippedCount: 0
          ),
          outcome: .succeeded
        ),
        profileID: expectedProfile.id,
        actor: .background
      )
    }
    return insertedCount
  }

  /// Imports only external Markdown paths reported by the repository content
  /// monitor. Known draft paths are filtered in the publishing store before
  /// parsing, preserving the full-scan method for explicit/manual discovery.
  @discardableResult
  public func importMissingDraftsFromLocalRepository(repositoryPaths: [String]) async -> Int {
    await importMissingDraftsFromLocalRepository(
      repositoryPaths: repositoryPaths, expectedProfile: activeProfile
    )
  }

  func importMissingDraftsFromLocalRepository(
    repositoryPaths: [String], expectedProfile: SiteProfile
  ) async -> Int {
    let insertedCount = await publishingStore.importMissingDraftsFromLocalRepository(
      repositoryPaths: repositoryPaths,
      store: self,
      expectedProfile: expectedProfile
    )
    if insertedCount > 0 {
      invalidateDraftDerivedCaches()
      recordContentImport(
        LocalContentImportOperationResult(
          summary: LocalContentImportMergeSummary(
            insertedCount: insertedCount,
            updatedCount: 0,
            skippedCount: 0
          ),
          outcome: .succeeded
        ),
        profileID: expectedProfile.id,
        actor: .background
      )
    }
    return insertedCount
  }

  public func makeContentMigrationPlan(sourceURL: URL) async throws -> ContentMigrationPlan {
    try await publishingStore.makeContentMigrationPlan(sourceURL: sourceURL, store: self)
  }

  public func refreshContentMigrationPlanReviewAsync(
    _ plan: ContentMigrationPlan
  ) async throws -> ContentMigrationPlan {
    try await publishingStore.refreshContentMigrationPlanReviewAsync(plan, store: self)
  }

  @discardableResult
  public func applyContentMigrationAsync(
    _ plan: ContentMigrationPlan,
    selectedDraftIDs: Set<UUID>
  ) async throws -> LocalContentImportMergeSummary {
    let profileID = activeProfileID
    do {
      let summary = try await publishingStore.applyContentMigrationAsync(
        plan,
        selectedDraftIDs: selectedDraftIDs,
        store: self
      )
      invalidateDraftDerivedCaches()
      recordContentImport(
        completedContentImportResult(summary),
        profileID: profileID,
        kind: .contentMigration
      )
      return summary
    } catch {
      recordContentImportFailure(error, profileID: profileID, kind: .contentMigration)
      throw error
    }
  }

  @discardableResult
  public func importChangedArticleDraftsFromLocalRepository() async
    -> LocalContentImportMergeSummary
  {
    let profileID = activeProfileID
    let operationResult =
      await publishingStore.importChangedArticleDraftsFromLocalRepositoryOperation(store: self)
    invalidateDraftDerivedCaches()
    recordContentImport(operationResult, profileID: profileID)
    return operationResult.summary
  }

  @discardableResult
  public func importRemoteArticleDraftsFromRepository(
    repositoryPaths: [String],
    expectedTarget: SiteOperationConfirmationTarget? = nil
  ) async -> LocalContentImportMergeSummary {
    let target = expectedTarget ?? SiteOperationConfirmationTarget(profile: activeProfile)
    let operationResult = await publishingStore.importRemoteArticleDraftsFromRepositoryOperation(
      repositoryPaths: repositoryPaths,
      expectedTarget: target,
      store: self
    )
    invalidateDraftDerivedCaches()
    recordContentImport(operationResult, profileID: target.profile.id, kind: .remoteContentImport)
    return operationResult.summary
  }

  @discardableResult
  func autoImportRemoteArticleDrafts(
    remoteFiles: [RepositoryChangedFile],
    snapshots: [RepositoryFileSnapshot],
    locallyChangedPaths: Set<String>,
    profileID: UUID
  ) -> RemoteArticleAutoImportSummary {
    let summary = publishingStore.autoImportRemoteArticleDrafts(
      remoteFiles: remoteFiles,
      snapshots: snapshots,
      locallyChangedPaths: locallyChangedPaths,
      profileID: profileID,
      store: self
    )
    if summary.importedCount > 0 || summary.unchangedCount > 0 {
      invalidateDraftDerivedCaches()
    }
    recordRemoteAutoImport(summary, profileID: profileID)
    return summary
  }

  private func recordContentImport(
    _ result: LocalContentImportOperationResult,
    profileID: UUID,
    actor: WorkbenchOperationLogActor = .user,
    kind: WorkbenchOperationEventKind = .localContentImport
  ) {
    _ = recordOperationEvent(
      WorkbenchOperationEventRecord(
        kind: kind,
        outcome: result.outcome,
        actor: actor,
        profileID: profileID,
        createdItemCount: result.summary.insertedCount,
        updatedItemCount: result.summary.updatedCount,
        skippedItemCount: result.summary.skippedCount
      )
    )
  }

  private func completedContentImportResult(
    _ summary: LocalContentImportMergeSummary
  ) -> LocalContentImportOperationResult {
    LocalContentImportOperationResult(
      summary: summary,
      outcome: summary.changedCount > 0 ? .succeeded : .recorded
    )
  }

  private func recordContentImportFailure(
    _ error: Error,
    profileID: UUID,
    kind: WorkbenchOperationEventKind
  ) {
    _ = recordOperationEvent(
      WorkbenchOperationEventRecord(
        kind: kind,
        outcome: error is CancellationError ? .cancelled : .failed,
        profileID: profileID
      )
    )
  }

  private func recordRemoteAutoImport(
    _ summary: RemoteArticleAutoImportSummary,
    profileID: UUID
  ) {
    let skippedCount = summary.unchangedCount + summary.pendingReviewCount
    guard summary.importedCount > 0 || skippedCount > 0 || !summary.failedPaths.isEmpty else {
      return
    }
    let outcome: WorkbenchOperationLogOutcome
    if summary.importedCount > 0, summary.pendingReviewCount > 0 {
      outcome = .partial
    } else if summary.importedCount > 0 {
      outcome = .succeeded
    } else if !summary.failedPaths.isEmpty {
      outcome = .failed
    } else {
      outcome = .recorded
    }
    _ = recordOperationEvent(
      WorkbenchOperationEventRecord(
        kind: .remoteContentImport,
        outcome: outcome,
        actor: .background,
        profileID: profileID,
        createdItemCount: summary.insertedCount,
        updatedItemCount: summary.updatedCount,
        skippedItemCount: skippedCount
      )
    )
  }
}
