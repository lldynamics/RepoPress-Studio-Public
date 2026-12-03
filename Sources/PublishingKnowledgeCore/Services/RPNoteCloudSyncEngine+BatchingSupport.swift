import CloudKit
import Foundation
import RepoPressAppleSupport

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
    let scope = context.options.scope
    let pendingSaves = syncEngine.state.pendingRecordZoneChanges.compactMap {
      change -> CKRecord.ID? in
      guard scope.contains(change), case .saveRecord(let recordID) = change,
        recordID.zoneID == zoneID
      else { return nil }
      return recordID
    }
    guard !pendingSaves.isEmpty else { return nil }
    do {
      let changes = try await adapter.localChanges()
      let changedNames = Set(changes.map { Self.key($0.id) })
      // Pending saves without a local change were already sent, or name records this
      // engine no longer produces. Groups are rebuilt from local changes on every batch.
      let stale = pendingSaves.filter { !changedNames.contains($0.recordName) }
      if !stale.isEmpty {
        syncEngine.state.remove(pendingRecordZoneChanges: stale.map { .saveRecord($0) })
      }
      let pendingNames = Set(pendingSaves.map(\.recordName))

      var recordsToSave: [CKRecord] = []
      var recordIDsToDelete: [CKRecord.ID] = []
      var batchBytes = 0
      for change in changes.sorted(by: { Self.key($0.id) < Self.key($1.id) }) {
        let name = Self.key(change.id)
        guard pendingNames.contains(name), !attemptedInCurrentSend.contains(name),
          inFlight[name] == nil
        else { continue }
        let group: RecordGroup
        do {
          group = try await makeRecordGroup(for: change)
        } catch {
          setNoteFailure(id: change.id, error: error)
          attemptedInCurrentSend.insert(name)
          syncEngine.state.remove(pendingRecordZoneChanges: [
            .saveRecord(Self.recordID(change.id, zoneID: zoneID))
          ])
          continue
        }
        let nextOperationCount =
          recordsToSave.count + recordIDsToDelete.count + group.records.count
          + group.deletions.count
        let wouldOverflow =
          nextOperationCount > currentMaxRecordsPerBatch
          || batchBytes + group.byteCount > currentMaxBytesPerBatch
        if !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty, wouldOverflow {
          await finishAssets(group.assetURLs)
          break
        }
        for staged in group.stagedSaves {
          trackInFlight(staged.recordName, revision: staged.revision, assetURL: staged.assetURL)
        }
        perNoteErrors.removeValue(forKey: change.id)
        await adapter.prepareForSend(change)
        attemptedInCurrentSend.insert(name)
        recordsToSave += group.records
        recordIDsToDelete += group.deletions
        batchBytes += group.byteCount
      }
      guard !recordsToSave.isEmpty || !recordIDsToDelete.isEmpty else { return nil }
      // A note and the attachment records it references commit together or not at all,
      // so no other device can fetch a note whose attachments are missing.
      return CKSyncEngine.RecordZoneChangeBatch(
        recordsToSave: recordsToSave,
        recordIDsToDelete: recordIDsToDelete,
        atomicByZone: true
      )
    } catch {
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

  func splitBatchLimitsIfNeeded() {
    guard !didSplitBatchInCurrentSend else { return }
    didSplitBatchInCurrentSend = true
    currentMaxRecordsPerBatch = max(1, currentMaxRecordsPerBatch / 2)
    currentMaxBytesPerBatch = max(1, currentMaxBytesPerBatch / 2)
  }
}
