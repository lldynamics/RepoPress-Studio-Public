import Foundation
import PublishingBackupCore
import PublishingDomainContracts
import PublishingKnowledgeCore

enum ProjectSaveRecoveryError: LocalizedError {
  case message(String)

  var errorDescription: String? {
    switch self {
    case .message(let message): return message
    }
  }
}

struct WorkbenchSafeTerminationProof {
  let snapshot: WorkbenchSnapshot
  let recoveryRecords: Set<DraftRecoveryRecord>
  let ledger: WorkbenchOperationLedgerDocument
  let requiresPrimarySnapshot: Bool
  var recoveryPackage: WorkbenchRecoveryPackageProof?
  var omittedRSS = false
}

struct WorkbenchRecoveryPackageProof {
  let url: URL
  let manifest: WorkspaceBackupManifest
}

extension WorkbenchStore {
  public var safeTerminationRecoveryOmittedRSS: Bool {
    safeTerminationProof?.omittedRSS == true
  }

  /// Exit has a different contract from publishing: every editor change must
  /// be recoverable locally, while a conflicted checkout is left untouched.
  public func prepareForSafeTermination() async -> WorkbenchTerminationSaveResult {
    if persistenceStore.hasInstalledRecoverySnapshotPendingRelaunch {
      return .saved
    }
    guard !isPreparingSafeTermination, !isRetryingProjectFileWrites else {
      return .failed(CoreL10n.text("正在处理项目文件，请稍候再退出。"))
    }
    isPreparingSafeTermination = true
    safeTerminationProof = nil
    defer { isPreparingSafeTermination = false }
    suspendScheduledSiteDraftFileWrites()
    flushDraftBodyEditorBuffers()
    await waitForPendingSiteDraftFileWrites()
    _ = flushPendingSiteDraftFileWrites(retryKnownFailures: false)
    do {
      try await persistInitialRecoveryCheckpoint()
      flushDraftBodyEditorBuffers()
      await waitForPendingDraftWordCountRefreshes()
      guard let ledger = await operationHistory.flushUntilCurrent() else {
        return .failed(operationLogStatusMessage ?? CoreL10n.text("活动记录尚未安全保存。"))
      }
      // Do not suspend between the current-ledger barrier and the exit proof.
      // Capture editor changes accepted while the ledger was draining as well.
      flushDraftBodyEditorBuffers()
      _ = flushPendingSiteDraftFileWrites(retryKnownFailures: false)
      let savedSnapshot = try persistLocalRecoverySnapshot()
      safeTerminationProof = WorkbenchSafeTerminationProof(
        snapshot: savedSnapshot,
        recoveryRecords: Set(draftRecoveryRecords.values), ledger: ledger,
        requiresPrimarySnapshot: true)
      let count = currentSiteDraftFileSaveFailures.count
      return count == 0 ? .saved : .savedLocally(pendingProjectFileCount: count)
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  /// Keep an initial durable checkpoint while the activity ledger drains.
  /// The final checkpoint and exact disk proof below still run without a
  /// suspension, so edits accepted during this background work cannot escape.
  private func persistInitialRecoveryCheckpoint() async throws {
    guard !persistenceStore.isRecoveryWriteProtected else {
      throw ProjectSaveRecoveryError.message(CoreL10n.text("工作台处于恢复保护状态，请另存恢复包。"))
    }
    let checkpoint = await persistenceStore.checkpointInBackground(
      input: persistenceStore.persistence.snapshotInput(from: self))
    if checkpoint == .failed {
      throw ProjectSaveRecoveryError.message(
        persistenceStore.lastSaveError ?? CoreL10n.text("本地草稿保存失败，请另存恢复包。"))
    }
    // A newer editor/word-count revision is handled by the final checkpoint;
    // it is not a disk failure and must not send the user to emergency export.
    guard flushDraftRecoveryJournal(pruningResolvedRecords: false) else {
      throw ProjectSaveRecoveryError.message(
        draftRecoveryJournalErrorMessage ?? CoreL10n.text("草稿恢复记录未能保存。"))
    }
  }

  /// Force a complete snapshot even if only the pending-project list changed.
  /// Read the primary file directly: falling back to yesterday's good snapshot
  /// cannot establish that the current editor contents were saved.
  @discardableResult
  func persistLocalRecoverySnapshot() throws -> WorkbenchSnapshot {
    guard !persistenceStore.isRecoveryWriteProtected else {
      throw ProjectSaveRecoveryError.message(CoreL10n.text("工作台处于恢复保护状态，请另存恢复包。"))
    }
    let snapshot = persistenceStore.persistence.snapshot(from: self)
    persistenceStore.markUnsavedChanges()
    guard persistenceStore.flush(snapshot: snapshot) else {
      throw ProjectSaveRecoveryError.message(
        persistenceStore.lastSaveError ?? CoreL10n.text("本地草稿保存失败，请另存恢复包。"))
    }
    guard try savedSnapshotMatches(snapshot) else {
      throw ProjectSaveRecoveryError.message(CoreL10n.text("本地草稿保存后的校验失败，应用将保持打开。"))
    }
    guard flushDraftRecoveryJournal(pruningResolvedRecords: false) else {
      throw ProjectSaveRecoveryError.message(
        draftRecoveryJournalErrorMessage ?? CoreL10n.text("草稿恢复记录未能保存。"))
    }
    return snapshot
  }

  /// UUID-keyed dictionaries encode as alternating key/value arrays; rebuilding
  /// a snapshot can change that order without changing any saved state. Compare
  /// decoded values, using the same date precision as the persistence codec.
  private func savedSnapshotMatches(_ snapshot: WorkbenchSnapshot) throws -> Bool {
    let encoder = JSONEncoder.workbench
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let expectedData = try encoder.encode(snapshot)
    let expected = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: expectedData)
    let actual = try persistenceStore.persistence.loadPrimarySnapshot()
    return actual == expected
  }

  /// Emergency export bypasses the broken primary location and never retries
  /// checkout writes. It uses the existing integrity-checked portable format.
  public func exportSafeTerminationRecovery(
    at destinationURL: URL, backupService: WorkspaceBackupService = WorkspaceBackupService()
  ) async throws -> URL {
    guard !isPreparingSafeTermination, !isRetryingProjectFileWrites else {
      throw ProjectSaveRecoveryError.message(CoreL10n.text("正在处理项目文件，请稍候再退出。"))
    }
    isPreparingSafeTermination = true
    safeTerminationProof = nil
    defer { isPreparingSafeTermination = false }
    suspendScheduledSiteDraftFileWrites()
    flushDraftBodyEditorBuffers()
    await waitForPendingSiteDraftFileWrites()
    // Drain the ledger queue even when its original location cannot be written.
    // The recovery package itself becomes the durability barrier for these records.
    _ = await flushOperationLogPersistence()
    let ledger = operationHistory.document
    flushDraftBodyEditorBuffers()
    await waitForPendingDraftWordCountRefreshes()
    let frozen = persistenceStore.persistence.snapshot(from: self)
    let records = Array(draftRecoveryRecords.values)
    var snapshot = frozen
    for record in records
    where !snapshot.drafts.contains(where: {
      $0.id == record.draftID && $0.bodyMarkdown == record.recoveredBodyMarkdown
    }) {
      var recovered = record.makeDraft()
      recovered.assignToGeneralDraft(editingProfileID: snapshot.activeProfileID)
      recovered.title += CoreL10n.text("（恢复副本）")
      snapshot.drafts.append(recovered)
    }
    let exportSnapshot = snapshot
    let retiredFeatureArchiveDirectoryURL =
      persistenceStore.persistence.retiredFeatureArchiveDirectoryURL
    let knowledgeRootURL = knowledge.rootURL
    let rssURL = rssReaderFileURL
    let version =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "development"
    let categories = try ExitRecoveryRSSPolicy.categories(rssDatabaseURL: rssURL)
    let omittedRSS = rssURL != nil && !categories.contains(.rssReader)
    let validated = try await Task.detached(priority: .userInitiated) {
      let created = try backupService.createBackup(
        at: destinationURL, snapshot: exportSnapshot, operationHistoryDocument: ledger,
        retiredFeatureArchiveDirectoryURL: retiredFeatureArchiveDirectoryURL,
        knowledgeRootURL: knowledgeRootURL, rssDatabaseURL: rssURL,
        rssMediaDirectoryURL: rssURL.map { RSSReaderStore.mediaCacheDirectoryURL(for: $0) },
        applicationVersion: version, selectedCategories: categories
      )
      // Check the installed package, not just the temporary package before rename.
      let verified = try backupService.validatedBackup(at: created.backupURL)
      guard try ExitRecoveryRSSPolicy.categories(rssDatabaseURL: rssURL) == categories else {
        throw ProjectSaveRecoveryError.message(CoreL10n.text("RSS 来源在导出期间发生变化，请重新导出恢复包。"))
      }
      return verified
    }.value
    let preview = validated.preview
    guard preview.unresolvedAttachmentCount == 0 else {
      throw ProjectSaveRecoveryError.message(CoreL10n.text("恢复包中仍有无法打包的附件。恢复包已保留，请修复附件后重新导出。"))
    }
    flushDraftBodyEditorBuffers()
    guard persistenceStore.persistence.snapshot(from: self) == frozen,
      Set(draftRecoveryRecords.values) == Set(records), operationHistory.document == ledger
    else {
      throw ProjectSaveRecoveryError.message(CoreL10n.text("导出期间草稿发生变化，恢复包已保留；请重新导出后退出。"))
    }
    safeTerminationProof = WorkbenchSafeTerminationProof(
      snapshot: frozen, recoveryRecords: Set(records), ledger: ledger,
      requiresPrimarySnapshot: false,
      recoveryPackage: WorkbenchRecoveryPackageProof(
        url: preview.backupURL, manifest: validated.manifest),
      omittedRSS: omittedRSS)
    return preview.backupURL
  }

  /// AppKit modal dialogs run a nested event loop. Verify the saved state again
  /// synchronously after the final choice, immediately before replying to quit.
  public func validatePreparedSafeTermination() -> Bool {
    preparedSafeTerminationFailure() == nil
  }

  /// One authority for final exit validation. Callers can retain the returned
  /// reason instead of repeating disk checks just to choose an error message.
  public func preparedSafeTerminationFailure() -> WorkbenchSafeTerminationValidationFailure? {
    if persistenceStore.hasInstalledRecoverySnapshotPendingRelaunch {
      return nil
    }
    flushDraftBodyEditorBuffers()
    guard let proof = safeTerminationProof else { return .notPrepared }
    guard !isPreparingSafeTermination, !isRetryingProjectFileWrites,
      siteDraftFileWritesInProgress.isEmpty, siteDraftFileAutosaveTasks.isEmpty
    else { return .savingInProgress }
    guard persistenceStore.persistence.snapshot(from: self) == proof.snapshot,
      Set(draftRecoveryRecords.values) == proof.recoveryRecords,
      operationHistory.document == proof.ledger
    else { return .contentChanged }
    if proof.requiresPrimarySnapshot {
      guard !persistenceStore.isRecoveryWriteProtected else {
        return .primaryUnavailable(CoreL10n.text("工作台处于恢复保护状态，请另存恢复包。"))
      }
      do {
        guard try savedSnapshotMatches(proof.snapshot) else {
          return .primaryUnavailable(CoreL10n.text("本地草稿保存后的校验失败，应用将保持打开。"))
        }
      } catch {
        return .primaryUnavailable(error.localizedDescription)
      }
    } else {
      guard let package = proof.recoveryPackage else { return .notPrepared }
      do {
        let current = try WorkspaceBackupService().validatedBackup(at: package.url)
        guard current.manifest == package.manifest else { return .recoveryPackageChanged }
        guard current.preview.unresolvedAttachmentCount == 0 else {
          return .recoveryPackageUnavailable(
            CoreL10n.text("恢复包中仍有无法打包的附件。恢复包已保留，请修复附件后重新导出。"))
        }
      } catch {
        return .recoveryPackageUnavailable(error.localizedDescription)
      }
    }
    return nil
  }
}
