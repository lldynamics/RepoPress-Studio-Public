import CloudKit
import Foundation
import RepoPressAppleSupport

/// The app owns its local database; this adapter is the only bridge from the
/// shared CloudKit engine into that database.
public protocol RPNoteCloudSyncLocalAdapter: Sendable {
  func loadPersistentState() async throws -> RPNoteCloudPersistentState
  func savePersistentState(_ state: RPNoteCloudPersistentState) async throws
  func localChanges() async throws -> [RPNoteCloudLocalChange]
  func localChangeIDs() async throws -> [UUID]
  func localChange(id: UUID) async throws -> RPNoteCloudLocalChange?
  func applyRemote(_ change: RPNoteCloudRemoteChange) async throws -> RPNoteCloudApplyResult
  /// Registers the exact change accepted into a send batch, not every scanned candidate.
  func prepareForSend(_ change: RPNoteCloudLocalChange) async
  func abandonPreparedSend(id: UUID, revision: String) async
  func markSent(id: UUID, revision: String, systemFields: Data) async throws
  func clearSystemFields(id: UUID, revision: String?) async throws
  /// Clears account-scoped CloudKit baselines and requeues retained local notes/tombstones.
  /// Called only after an explicit account-change confirmation.
  func prepareAccountChange() async throws
  func prepareZoneRecovery() async throws
  func stageAsset(_ data: Data) async throws -> URL
  func finishAsset(_ url: URL) async
  /// The local bytes of one attachment, or nil when this device does not have it. Used to
  /// rebuild a fetched note whose unchanged attachments were not sent again.
  func attachmentData(noteID: UUID, attachmentID: UUID) async throws -> Data?
}

extension RPNoteCloudSyncLocalAdapter {
  public func localChangeIDs() async throws -> [UUID] {
    try await localChanges().map(\.id)
  }

  public func localChange(id: UUID) async throws -> RPNoteCloudLocalChange? {
    try await localChanges().first { $0.id == id }
  }
}

extension RPNoteCloudSyncEngine {
  struct StagedBatchSave {
    var recordName: String
    var revision: String
    var assetURL: URL?
  }

  struct RecordGroup {
    var records: [CKRecord]
    var deletions: [CKRecord.ID]
    var byteCount: Int
    var assetURLs: [URL]
    var stagedSaves: [StagedBatchSave]
  }

  public func nextRecordZoneChangeBatch(
    _ context: CKSyncEngine.SendChangesContext,
    syncEngine: CKSyncEngine
  ) async -> CKSyncEngine.RecordZoneChangeBatch? {
    guard isEnabled, engine === syncEngine,
      RPNoteCloudBootstrapPolicy.maySeedLocalChanges(persistentState),
      !unsafeStateAfterApplyFailure
    else {
      return nil
    }
    return await makeRecordZoneChangeBatch(
      scope: context.options.scope, pendingChanges: syncEngine.state.pendingRecordZoneChanges,
      state: syncEngine.state)
  }

  func makeRecordZoneChangeBatch(
    scope: CKSyncEngine.SendChangesOptions.Scope,
    pendingChanges: [CKSyncEngine.PendingRecordZoneChange],
    state: some RPNoteCloudSyncEngineState
  ) async -> CKSyncEngine.RecordZoneChangeBatch? {
    guard isEnabled else { return nil }
    let generation = lifecycleGeneration
    let pendingSaves = pendingChanges.compactMap {
      change -> CKRecord.ID? in
      guard scope.contains(change), case .saveRecord(let recordID) = change,
        recordID.zoneID == zoneID
      else { return nil }
      return recordID
    }
    guard !pendingSaves.isEmpty else { return nil }
    do {
      let ids = try await adapter.localChangeIDs()
      guard generation == lifecycleGeneration else { return nil }
      let changedNames = Set(ids.map(Self.key))
      // Pending saves without a local change were already sent, or name records this
      // engine no longer produces. Groups are rebuilt from local changes on every batch.
      let stale = pendingSaves.filter { !changedNames.contains($0.recordName) }
      if !stale.isEmpty {
        state.remove(pendingRecordZoneChanges: stale.map { .saveRecord($0) })
      }
      let pendingNames = Set(pendingSaves.map(\.recordName))

      var recordsToSave: [CKRecord] = []
      var recordIDsToDelete: [CKRecord.ID] = []
      var batchBytes = 0
      for id in ids.sorted(by: { Self.key($0) < Self.key($1) }) {
        let name = Self.key(id)
        guard pendingNames.contains(name), !attemptedInCurrentSend.contains(name),
          inFlight[name] == nil
        else { continue }
        let change: RPNoteCloudLocalChange
        do {
          let candidate = try await adapter.localChange(id: id)
          guard generation == lifecycleGeneration else { return nil }
          guard let candidate else { continue }
          change = candidate
        } catch {
          // Keep the failing save pending. Earlier prepared groups must still be returned.
          guard generation == lifecycleGeneration else { return nil }
          setNoteFailure(id: id, error: error)
          attemptedInCurrentSend.insert(name)
          status = .failed(error.localizedDescription)
          continue
        }
        let group: RecordGroup
        do {
          group = try await makeRecordGroup(for: change)
        } catch {
          guard generation == lifecycleGeneration else { return nil }
          setNoteFailure(id: change.id, error: error)
          attemptedInCurrentSend.insert(name)
          state.remove(pendingRecordZoneChanges: [
            .saveRecord(Self.recordID(change.id, zoneID: zoneID))
          ])
          continue
        }
        guard generation == lifecycleGeneration else {
          await finishAssets(group.assetURLs)
          return nil
        }
        let nextOperationCount =
          recordsToSave.count + recordIDsToDelete.count + group.records.count
          + group.deletions.count
        let wouldOverflow =
          nextOperationCount > currentMaxRecordsPerBatch
          || batchBytes + group.byteCount > currentMaxBytesPerBatch
        if recordsToSave.isEmpty, recordIDsToDelete.isEmpty, isOversizedSingleNoteGroup(group) {
          await finishAssets(group.assetURLs)
          guard generation == lifecycleGeneration else { return nil }
          setNoteFailure(id: change.id, error: SyncError.noteExceedsAutomaticLimit)
          attemptedInCurrentSend.insert(name)
          state.remove(pendingRecordZoneChanges: [
            .saveRecord(Self.recordID(change.id, zoneID: zoneID))
          ])
          status = .failed(SyncError.noteExceedsAutomaticLimit.localizedDescription)
          continue
        }
        if !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty, wouldOverflow {
          await finishAssets(group.assetURLs)
          break
        }
        for staged in group.stagedSaves {
          trackInFlight(staged.recordName, revision: staged.revision, assetURL: staged.assetURL)
        }
        perNoteErrors.removeValue(forKey: change.id)
        await adapter.prepareForSend(change)
        guard generation == lifecycleGeneration else { return nil }
        attemptedInCurrentSend.insert(name)
        recordsToSave += group.records
        recordIDsToDelete += group.deletions
        batchBytes += group.byteCount
      }
      guard generation == lifecycleGeneration else { return nil }
      guard !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty else { return nil }
      // A note and the attachment records it references commit together or not at all,
      // so no other device can fetch a note whose attachments are missing.
      return CKSyncEngine.RecordZoneChangeBatch(
        recordsToSave: recordsToSave,
        recordIDsToDelete: recordIDsToDelete,
        atomicByZone: true
      )
    } catch {
      guard generation == lifecycleGeneration else { return nil }
      status = .failed(error.localizedDescription)
      return nil
    }
  }

  /// The note record plus the attachment records it adds, replaces, or no longer uses.
  func makeRecordGroup(for change: RPNoteCloudLocalChange) async throws -> RecordGroup {
    let plan = try withRecordCodec {
      try RPNoteCloudRecordCodec.upload(
        change, baselines: persistentState.attachmentBaselines, zoneID: zoneID)
    }
    var group = RecordGroup(
      records: [],
      deletions: plan.deletions,
      byteCount: plan.byteCount,
      assetURLs: [],
      stagedSaves: []
    )
    do {
      for save in plan.saves {
        var stagedURL: URL?
        if let bytes = save.assetData, let field = save.assetField {
          let staged = try await adapter.stageAsset(bytes)
          stagedURL = staged
          group.assetURLs.append(staged)
          save.record[field] = CKAsset(fileURL: staged)
        }
        group.records.append(save.record)
        group.stagedSaves.append(
          StagedBatchSave(
            recordName: save.record.recordID.recordName,
            revision: save.revision,
            assetURL: stagedURL
          )
        )
      }
    } catch {
      await finishAssets(group.assetURLs)
      throw error
    }
    return group
  }

  func trackInFlight(_ recordName: String, revision: String, assetURL: URL?) {
    var entry = inFlight[recordName] ?? InFlightSave(revision: revision, assetURLs: [])
    entry.revision = revision
    if let assetURL { entry.assetURLs.append(assetURL) }
    inFlight[recordName] = entry
  }

  func isOversizedSingleNoteGroup(_ group: RecordGroup) -> Bool {
    group.records.count + group.deletions.count > Self.maximumRecordsPerBatch
      || group.byteCount > Self.maximumBytesPerBatch
  }

  static let batchRecoverySuccessThreshold = 3

  func splitBatchLimitsIfNeeded() {
    consecutiveCleanBatchSends = 0
    guard !didSplitBatchInCurrentSend else { return }
    didSplitBatchInCurrentSend = true
    currentMaxRecordsPerBatch = max(1, currentMaxRecordsPerBatch / 2)
    currentMaxBytesPerBatch = max(1, currentMaxBytesPerBatch / 2)
  }

  /// Gradually restores batch size toward default maximums after consecutive
  /// clean sends so a transient `.limitExceeded` never pins batching permanently.
  func recordCompletedBatchSend(hadLimitExceeded: Bool, succeededCount: Int) {
    guard !hadLimitExceeded else {
      consecutiveCleanBatchSends = 0
      return
    }
    guard succeededCount > 0 else { return }
    let isReduced =
      currentMaxRecordsPerBatch < Self.maximumRecordsPerBatch
      || currentMaxBytesPerBatch < Self.maximumBytesPerBatch
    guard isReduced else {
      consecutiveCleanBatchSends = 0
      return
    }
    consecutiveCleanBatchSends += 1
    guard consecutiveCleanBatchSends >= Self.batchRecoverySuccessThreshold else { return }
    consecutiveCleanBatchSends = 0
    currentMaxRecordsPerBatch = min(
      Self.maximumRecordsPerBatch, max(currentMaxRecordsPerBatch + 1, currentMaxRecordsPerBatch * 2)
    )
    currentMaxBytesPerBatch = min(
      Self.maximumBytesPerBatch,
      max(currentMaxBytesPerBatch + 1_048_576, currentMaxBytesPerBatch * 2)
    )
  }

  func resetBatchLimitsToDefaults() {
    currentMaxRecordsPerBatch = Self.maximumRecordsPerBatch
    currentMaxBytesPerBatch = Self.maximumBytesPerBatch
    didSplitBatchInCurrentSend = false
    consecutiveCleanBatchSends = 0
  }

  func handleSentRecordZoneChanges(
    _ result: CKSyncEngine.Event.SentRecordZoneChanges,
    syncEngine: CKSyncEngine
  ) async {
    // A cleared engine (disabled, account change, zone recovery) must not record further results.
    func isCurrent() -> Bool { isEnabled && engine === syncEngine }
    var attachmentStateChanged = false
    let zoneSaved = result.savedRecords.filter { $0.recordID.zoneID == zoneID }
    let zoneDeleted = result.deletedRecordIDs.filter { $0.zoneID == zoneID }
    let zoneFailed = result.failedRecordSaves.filter { $0.record.recordID.zoneID == zoneID }
    for record in zoneSaved {
      guard isCurrent() else { return }
      attachmentStateChanged =
        await recordSavedRecord(record, syncEngine: syncEngine) || attachmentStateChanged
    }
    for recordID in zoneDeleted {
      attachmentStateChanged =
        persistentState.attachmentBaselines.removeValue(forKey: recordID.recordName) != nil
        || attachmentStateChanged
    }
    for failed in zoneFailed {
      guard isCurrent() else { return }
      if failed.record.recordType == Self.attachmentRecordType {
        await handleFailedAttachmentSave(failed, syncEngine: syncEngine)
        attachmentStateChanged = true
      } else {
        await handleFailedRecordSave(failed, syncEngine: syncEngine)
      }
    }
    guard isCurrent() else { return }
    recordCompletedBatchSend(
      hadLimitExceeded: zoneFailed.contains { $0.error.code == .limitExceeded },
      succeededCount: zoneSaved.count + zoneDeleted.count
    )
    attachmentStateChanged =
      recordFailedDeletes(result.failedRecordDeletes) || attachmentStateChanged
    guard attachmentStateChanged else { return }
    do {
      try await adapter.savePersistentState(persistentState)
    } catch {
      guard isCurrent() else { return }
      status = .failed("Could not persist iCloud attachment state: \(error.localizedDescription)")
    }
  }

  /// Only attachment records are deleted. Returns whether engine-owned attachment state changed.
  private func recordFailedDeletes(_ failures: [CKRecord.ID: CKError]) -> Bool {
    var changed = false
    for (recordID, error) in failures where recordID.zoneID == zoneID {
      if error.code == .unknownItem {
        // Already gone on the server: that is the state the delete asked for.
        persistentState.attachmentBaselines.removeValue(forKey: recordID.recordName)
        changed = true
      } else if error.code != .batchRequestFailed {
        status = .failed(error.localizedDescription)
      }
    }
    return changed
  }
}
