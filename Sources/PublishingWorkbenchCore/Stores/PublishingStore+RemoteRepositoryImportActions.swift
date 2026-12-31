import Foundation

extension PublishingStore {

  private func firstDraftIndicesByPath(for profileID: UUID) -> [String: Int] {
    let current = drafts
    var indices: [String: Int] = [:]
    for index in current.indices where current[index].belongs(toSiteProfileID: profileID) {
      guard let path = current[index].repositoryPath?.normalizedRelativePath(),
        indices[path] == nil
      else { continue }
      indices[path] = index
    }
    return indices
  }

  func importRemoteArticleDraftsFromRepositoryOperation(
    repositoryPaths: [String],
    expectedTarget: SiteOperationConfirmationTarget,
    store: WorkbenchStore
  ) async -> LocalContentImportOperationResult {
    guard !Task.isCancelled, expectedTarget.matches(store.activeProfile) else {
      setPublishActionMessage(CoreL10n.text("站点或仓库配置已变化，请重新预览远端文章导入。"), status: .warning)
      return .empty(outcome: .cancelled)
    }
    store.flushDraftBodyEditorBuffers()
    let profile = expectedTarget.profile
    var seenPaths = Set<String>()
    let paths =
      repositoryPaths
      .map { $0.normalizedRelativePath() }
      .filter { path in
        localContentImportService.isImportableArticleRepositoryPath(path, profile: profile)
      }
      .filter { seenPaths.insert($0).inserted }
    var expectedBaselinesByRepositoryPath: [String: DraftOperationBaseline] = [:]
    let draftIndices = firstDraftIndicesByPath(for: profile.id)
    for path in paths {
      guard let index = draftIndices[path],
        let baseline = store.draftOperationBaseline(for: drafts[index].id)
      else { continue }
      expectedBaselinesByRepositoryPath[path] = baseline
    }
    let snapshots = await store.repositoryStore.remoteFileSnapshotsAsync(
      profile: profile,
      repositoryPaths: paths
    )
    guard !Task.isCancelled else {
      setPublishActionMessage("已取消导入远端文章。", status: .warning)
      return .empty(outcome: .cancelled)
    }
    guard expectedTarget.matches(store.activeProfile) else {
      setPublishActionMessage(CoreL10n.text("站点或仓库配置已变化，请重新预览远端文章导入。"), status: .warning)
      return .empty(outcome: .cancelled)
    }
    guard
      let result = await remoteContentImportResultAsync(
        paths: paths,
        snapshots: snapshots,
        profile: profile
      )
    else {
      setPublishActionMessage("已取消导入远端文章。", status: .warning)
      return .empty(outcome: .cancelled)
    }
    guard expectedTarget.matches(store.activeProfile) else {
      setPublishActionMessage(CoreL10n.text("站点或仓库配置已变化，请重新预览远端文章导入。"), status: .warning)
      return .empty(outcome: .cancelled)
    }
    let mergedOperation = mergeImportedDraftsOperation(
      result,
      expectedBaselinesByRepositoryPath: expectedBaselinesByRepositoryPath,
      store: store
    )
    let mergedSummary = mergedOperation.summary
    let summary = LocalContentImportMergeSummary(
      insertedCount: mergedSummary.insertedCount,
      updatedCount: mergedSummary.updatedCount,
      skippedCount: mergedSummary.skippedCount + result.skippedPaths.count
    )
    selectedSection = .writing
    if let firstPath = paths.first,
      let imported = drafts.first(where: {
        $0.belongs(toSiteProfileID: profile.id)
          && $0.repositoryPath == firstPath.normalizedRelativePath()
      })
    {
      selectedDraftID = imported.id
    }
    if result.skippedPaths.isEmpty, result.issues.isEmpty {
      if mergedSummary.skippedCount == 0 {
        setPublishActionMessage(
          "已从远端文章变更导入 \(summary.insertedCount) 篇、更新 \(summary.updatedCount) 篇。",
          status: .success
        )
      }
    } else {
      let detail = result.issues.first?.message ?? "路径或内容未通过导入校验"
      setPublishActionMessage(
        "远端文章导入未全部完成：新增 \(summary.insertedCount) 篇、更新 \(summary.updatedCount) 篇；跳过 \(result.skippedPaths.count) 个候选文件。\(detail)",
        status: summary.changedCount == 0 ? .failure : .warning
      )
    }
    store.save()
    let outcome: WorkbenchOperationLogOutcome
    if !result.skippedPaths.isEmpty || !result.issues.isEmpty {
      outcome = summary.changedCount == 0 ? .failed : .partial
    } else {
      outcome = mergedOperation.outcome
    }
    return LocalContentImportOperationResult(summary: summary, outcome: outcome)
  }

  /// Imports only remote article changes that can be proven safe. New paths are
  /// accepted, while an existing draft is replaced only when its repository
  /// content still matches the fingerprint recorded by the last import.
  @discardableResult
  public func autoImportRemoteArticleDrafts(
    remoteFiles: [RepositoryChangedFile],
    snapshots: [RepositoryFileSnapshot],
    locallyChangedPaths: Set<String>,
    store: WorkbenchStore
  ) -> RemoteArticleAutoImportSummary {
    let profile = store.activeProfile
    let snapshotsByPath = Dictionary(
      snapshots.map { ($0.repositoryPath.normalizedRelativePath(), $0) },
      uniquingKeysWith: { _, latest in latest }
    )
    var summary = RemoteArticleAutoImportSummary()
    var seenPaths = Set<String>()
    var didResolveDeletion = false
    var didMutateDrafts = false
    var updatedDrafts = drafts
    var replacementIndices: [Int] = []
    // Each normalized path is handled once. Newly inserted rows cannot
    // become candidates for another remote file in this batch.
    lazy var draftIndices = firstDraftIndicesByPath(for: profile.id)

    for file in remoteFiles {
      let path = file.displayPath.normalizedRelativePath()
      guard seenPaths.insert(path).inserted,
        localContentImportService.isImportableArticleRepositoryPath(path, profile: profile)
      else {
        continue
      }

      if file.kind == .deleted {
        if confirmExpectedRemoteRepositoryDeletion(
          profileID: profile.id,
          repositoryPath: path
        ) {
          summary.resolvedPaths.append(path)
          didResolveDeletion = true
        } else {
          summary.deletionPaths.append(path)
        }
        continue
      }
      guard file.kind == .added || file.kind == .modified else {
        summary.conflictPaths.append(path)
        continue
      }
      guard !locallyChangedPaths.contains(path) else {
        summary.conflictPaths.append(path)
        continue
      }
      guard let snapshot = snapshotsByPath[path] else {
        summary.failedPaths.append(path)
        continue
      }

      let importResult = localContentImportService.importDraft(
        document: snapshot.content,
        repositoryPath: path,
        profile: profile,
        repositorySHA: snapshot.repositorySHA
      )
      guard var remoteDraft = importResult.importedDrafts.first else {
        summary.failedPaths.append(path)
        continue
      }
      guard let existingIndex = draftIndices[path] else {
        if remoteDraft.repositoryImportFingerprint == nil {
          remoteDraft.repositoryImportFingerprint = remoteDraft.repositoryContentFingerprint
        }
        updatedDrafts.append(remoteDraft)
        summary.insertedCount += 1
        summary.resolvedPaths.append(path)
        didMutateDrafts = true
        continue
      }

      let existing = drafts[existingIndex]
      let editorBuffer = store.draftBodyEditorBuffer(for: existing.id)
      guard !editorBuffer.isDirty else {
        summary.conflictPaths.append(path)
        continue
      }

      // A site-draft autosave is the first durable signal that the app owns
      // this path locally. Until that write succeeds (or if it failed), the
      // repository scan cannot safely use Git's working-tree status or the
      // content fingerprint to prove that replacing the draft is harmless.
      // Fail closed and leave the path queued for manual review.
      if let saveState = store.siteDraftFileSaveStates[existing.id] {
        switch saveState {
        case .pending, .failed:
          summary.conflictPaths.append(path)
          continue
        case .saved:
          break
        }
      }

      let normalizedRemoteSHA = snapshot.repositorySHA?.trimmedForPublishing.nilIfEmpty
      if let normalizedRemoteSHA,
        existing.repositorySHA?.trimmedForPublishing == normalizedRemoteSHA
      {
        summary.unchangedCount += 1
        summary.resolvedPaths.append(path)
        continue
      }

      // The importer has already rendered this exact snapshot for its binding.
      let remoteRenderedDigest =
        remoteDraft.repositoryBinding?.renderedContentDigest
        ?? remoteDraft.renderedRepositoryContentDigest(profile: profile)
      let existingRenderedDigest = existing.renderedRepositoryContentDigest(profile: profile)
      if existingRenderedDigest == remoteRenderedDigest {
        var confirmed = existing
        if let normalizedRemoteSHA {
          confirmed.confirmRepositoryBinding(
            profile: profile,
            repositoryPath: path,
            remoteRevision: normalizedRemoteSHA,
            renderedContentDigest: existingRenderedDigest
          )
        } else {
          confirmed.repositoryImportFingerprint =
            remoteDraft.repositoryImportFingerprint
            ?? remoteDraft.repositoryContentFingerprint
        }
        confirmed.markUpdated(at: existing.updatedAt, replacing: existing)
        updatedDrafts[existingIndex] = confirmed
        summary.unchangedCount += 1
        summary.resolvedPaths.append(path)
        didMutateDrafts = didMutateDrafts || confirmed != existing
        continue
      }

      let localStillMatchesBaseline =
        existing.repositoryBinding?.renderedContentDigest == existingRenderedDigest
        || existing.repositoryImportFingerprint == existing.repositoryContentFingerprint
      guard localStillMatchesBaseline else {
        var diverged = existing
        diverged.markRepositorySyncState(.diverged)
        diverged.markUpdated(at: existing.updatedAt, replacing: existing)
        updatedDrafts[existingIndex] = diverged
        didMutateDrafts = didMutateDrafts || diverged != existing
        summary.conflictPaths.append(path)
        continue
      }

      if remoteDraft.repositoryImportFingerprint == nil {
        remoteDraft.repositoryImportFingerprint = remoteDraft.repositoryContentFingerprint
      }
      remoteDraft.id = existing.id
      remoteDraft.createdAt = existing.createdAt
      remoteDraft.writingActivity = existing.writingActivity
      remoteDraft.translationLink = existing.translationLink
      replacementIndices.append(existingIndex)
      // Remote imports replace front matter and body together. Advance the
      // list/editor metadata clocks rather than only the content timestamp.
      remoteDraft.markUpdated(replacing: existing)
      updatedDrafts[existingIndex] = remoteDraft
      summary.updatedCount += 1
      summary.resolvedPaths.append(path)
      didMutateDrafts = true
    }

    if didMutateDrafts {
      recordAutomaticVersionsIfNeeded(for: replacementIndices.map { drafts[$0] })
      drafts = updatedDrafts
      for index in replacementIndices {
        store.synchronizeDraftBodyEditorBuffer(with: updatedDrafts[index])
      }
    }
    if didMutateDrafts || didResolveDeletion {
      if automaticallyRefreshPreflightOnEdit {
        store.schedulePreflightRefresh()
      }
      store.save()
    }
    return summary
  }

  /// Explicitly binds an automatic import to the frozen operation profile.
  /// The importer still requires that profile to be active because its draft
  /// mutation and editor-buffer safeguards are intentionally foreground-only.
  /// A background caller for another site therefore fails closed instead of
  /// importing into whichever site the user currently sees.
  @discardableResult
  public func autoImportRemoteArticleDrafts(
    remoteFiles: [RepositoryChangedFile],
    snapshots: [RepositoryFileSnapshot],
    locallyChangedPaths: Set<String>,
    profileID: UUID,
    store: WorkbenchStore
  ) -> RemoteArticleAutoImportSummary {
    guard profileID == store.activeProfileID else {
      return RemoteArticleAutoImportSummary()
    }
    return autoImportRemoteArticleDrafts(
      remoteFiles: remoteFiles,
      snapshots: snapshots,
      locallyChangedPaths: locallyChangedPaths,
      store: store
    )
  }

  private func remoteContentImportResultAsync(
    paths: [String],
    snapshots: [RepositoryFileSnapshot],
    profile: SiteProfile
  ) async -> LocalContentImportResult? {
    guard !Task.isCancelled else { return nil }
    let importService = localContentImportService
    let work = Task.detached(priority: .utility) {
      LocalRepositoryImportBackgroundWork.makeRemoteContentImportResult(
        paths: paths,
        snapshots: snapshots,
        profile: profile,
        importService: importService
      )
    }
    let result = await withTaskCancellationHandler(
      operation: {
        await work.value
      },
      onCancel: {
        work.cancel()
      })
    guard !Task.isCancelled else { return nil }
    return result
  }
}
