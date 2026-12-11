import CloudKit
import Foundation
import RepoPressAppleSupport

typealias RPNoteCloudRecordCodec = RepoPressAppleSupport.RPNoteCloudRecordCodec

protocol RPNoteCloudFailedSaveEvent: Sendable {
  var record: CKRecord { get }
  var error: CKError { get }
}

extension CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave:
  RPNoteCloudFailedSaveEvent
{}

protocol RPNoteCloudFetchedZoneModification: Sendable {
  var record: CKRecord { get }
}

extension CKDatabase.RecordZoneChange.Modification: RPNoteCloudFetchedZoneModification {}

protocol RPNoteCloudFetchedZoneDeletion: Sendable {
  var recordID: CKRecord.ID { get }
}

extension CKDatabase.RecordZoneChange.Deletion: RPNoteCloudFetchedZoneDeletion {}

protocol RPNoteCloudFetchedZoneChangesEvent: Sendable {
  associatedtype Modification: RPNoteCloudFetchedZoneModification
  associatedtype Deletion: RPNoteCloudFetchedZoneDeletion
  var modifications: [Modification] { get }
  var deletions: [Deletion] { get }
}

extension CKSyncEngine.Event.FetchedRecordZoneChanges:
  RPNoteCloudFetchedZoneChangesEvent
{}

protocol RPNoteCloudSyncEngineState: AnyObject, Sendable {
  func add(pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange])
  func remove(pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange])
  func add(pendingDatabaseChanges: [CKSyncEngine.PendingDatabaseChange])
}

extension CKSyncEngine.State: RPNoteCloudSyncEngineState {}

protocol RPNoteCloudSyncEngineDriver: AnyObject, Sendable {
  associatedtype EngineState: RPNoteCloudSyncEngineState
  var state: EngineState { get }
  func fetchChanges(_ options: CKSyncEngine.FetchChangesOptions) async throws
}

extension CKSyncEngine: RPNoteCloudSyncEngineDriver {}

extension RPNoteCloudSyncEngine {
  func isCurrentSyncEngine(_ candidate: AnyObject) -> Bool {
    engine === candidate || testingEngine === candidate
  }

  func finishAssets(_ urls: [URL]) async {
    for url in urls { await adapter.finishAsset(url) }
  }

  func releaseAllInFlight() async {
    let entries = Array(inFlight)
    inFlight.removeAll()
    for (recordName, entry) in entries {
      if let id = UUID(uuidString: recordName) {
        await adapter.abandonPreparedSend(id: id, revision: entry.revision)
      }
      await finishAssets(entry.assetURLs)
    }
  }

  func resetEngineStateForRetry() async {
    lifecycleGeneration &+= 1
    engine = nil
    resetBatchLimitsToDefaults()
    discardBufferedRemoteChanges()
    await releaseAllInFlight()
  }

  func handleFetchedRecordZoneChanges<
    Changes: RPNoteCloudFetchedZoneChangesEvent,
    Engine: RPNoteCloudSyncEngineDriver
  >(
    _ changes: Changes,
    syncEngine: Engine
  ) async {
    do {
      for modification in changes.modifications where modification.record.recordID.zoneID == zoneID
      {
        try bufferRemoteRecord(modification.record)
      }
      for deletion in changes.deletions where deletion.recordID.zoneID == zoneID {
        let name = deletion.recordID.recordName
        // Notes are deleted with tombstone records; only attachment records are removed physically.
        guard Self.isAttachmentRecordName(name) else {
          throw SyncError.unexpectedCloudDeletion(name)
        }
        removeStagedAttachment(name)
        bufferedAttachmentBaselineUpdates[name] = .remove
      }
    } catch {
      guard isEnabled, isCurrentSyncEngine(syncEngine) else { return }
      unsafeStateAfterApplyFailure = true
      status = .failed(
        "Remote note was not applied; restart sync to retry safely: \(error.localizedDescription)")
    }
  }

  func applyBufferedRemoteChanges<Engine: RPNoteCloudSyncEngineDriver>(
    syncEngine: Engine
  ) async throws {
    let buffered = bufferedRemoteChanges
    let baselineUpdates = bufferedAttachmentBaselineUpdates
    bufferedRemoteChanges = []
    bufferedAttachmentBaselineUpdates = [:]
    defer {
      for change in buffered {
        if case .note(_, let url, _, _) = change { Self.removeStagedFile(url) }
      }
      discardStagedAttachments()
    }
    for change in buffered {
      switch change {
      case .tombstone(let id, let deletedAt, let fields):
        _ = try await adapter.applyRemote(
          .tombstone(id: id, deletedAt: deletedAt, systemFields: fields))
      case .note(let id, let url, let sha256, let fields):
        try await applyRemoteNote(id: id, envelopeURL: url, sha256: sha256, systemFields: fields)
      }
      guard isEnabled, isCurrentSyncEngine(syncEngine) else { return }
    }
    for (name, update) in baselineUpdates {
      switch update {
      case .set(let baseline): persistentState.attachmentBaselines[name] = baseline
      case .remove: persistentState.attachmentBaselines.removeValue(forKey: name)
      }
    }
    guard isEnabled, isCurrentSyncEngine(syncEngine) else { return }
    zoneReady = true
    persistentState.zoneEstablished = true
  }

  func handleFailedRecordSave<
    Failure: RPNoteCloudFailedSaveEvent,
    Engine: RPNoteCloudSyncEngineDriver
  >(
    _ failure: Failure,
    syncEngine: Engine
  ) async {
    let recordID = failure.record.recordID
    guard let id = UUID(uuidString: recordID.recordName) else {
      status = .failed(failure.error.localizedDescription)
      return
    }
    let sent = inFlight.removeValue(forKey: recordID.recordName)
    if let sent {
      await adapter.abandonPreparedSend(id: id, revision: sent.revision)
    }
    let code = failure.error.code
    do {
      switch code {
      case .serverRecordChanged:
        guard let serverRecord = failure.error.serverRecord else {
          unsafeStateAfterApplyFailure = true
          status = .failed("CloudKit reported a conflict without returning the server record.")
          break
        }
        if let applyResult = try await applyServerRecord(serverRecord, syncEngine: syncEngine) {
          var pending: [CKSyncEngine.PendingRecordZoneChange] = [.saveRecord(recordID)]
          if applyResult == .keptLocalWithConflictCopy {
            let ids = try await adapter.localChangeIDs()
            for changeID in ids where changeID != id {
              pending.append(.saveRecord(Self.recordID(changeID, zoneID: zoneID)))
            }
          }
          syncEngine.state.add(pendingRecordZoneChanges: pending)
          status = .conflict
        } else if case .failed = status {
          break
        } else {
          status = .syncing
        }
      case .zoneNotFound, .userDeletedZone:
        zoneReady = false
        if RPNoteCloudBootstrapPolicy.missingZoneRequiresRecovery(persistentState) {
          // A previously established zone disappearing is a destructive remote event.
          // Stop before CloudKit can recreate it and replay local records.
          await requireZoneRecovery(message: "Could not persist the missing iCloud zone state")
          break
        }
        try await adapter.clearSystemFields(id: id, revision: sent?.revision)
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        status = .syncing
      case .unknownItem:
        try await adapter.clearSystemFields(id: id, revision: sent?.revision)
        syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        status = .syncing
      case .batchRequestFailed:
        // Another record in the atomic batch failed; keep the change pending for the next send.
        break
      case .limitExceeded:
        splitBatchLimitsIfNeeded()
        status = .failed(failure.error.localizedDescription)
      case .quotaExceeded, .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
        .notAuthenticated, .operationCancelled, .requestRateLimited, .accountTemporarilyUnavailable:
        // The next send rebuilds this note's group; keep the pending change.
        status = .failed(failure.error.localizedDescription)
      default:
        syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
        perNoteErrors[id] = failure.error.localizedDescription
        status = .failed(failure.error.localizedDescription)
      }
    } catch {
      unsafeStateAfterApplyFailure = true
      status = .failed(
        "The failed iCloud save could not be reconciled safely: \(error.localizedDescription)")
    }
    await finishAssets(sent?.assetURLs ?? [])
  }

  /// Applies the server's version of a conflicting note. If it references attachment
  /// bytes this device has not fetched yet, a fetch delivers them together with the note.
  func applyServerRecord<Engine: RPNoteCloudSyncEngineDriver>(
    _ record: CKRecord,
    syncEngine: Engine
  ) async throws -> RPNoteCloudApplyResult? {
    let incoming = try withRecordCodec {
      try RPNoteCloudRecordCodec.incoming(record, zoneID: zoneID)
    }
    if case .tombstone(let id, let deletedAt, let fields) = incoming {
      return try await adapter.applyRemote(
        .tombstone(id: id, deletedAt: deletedAt, systemFields: fields))
    }
    guard case .note(let id, let sourceURL, let sha256, let fields) = incoming else {
      throw SyncError.invalidRemoteRecord
    }
    let stagedURL = try Self.copyAssetToStaging(sourceURL)
    defer { Self.removeStagedFile(stagedURL) }
    do {
      return try await applyRemoteNote(
        id: id, envelopeURL: stagedURL, sha256: sha256, systemFields: fields)
    } catch SyncError.missingRemoteAttachment {
      do {
        try await syncEngine.fetchChanges(CKSyncEngine.FetchChangesOptions(scope: .all))
      } catch {
        if isEnabled, isCurrentSyncEngine(syncEngine) {
          status = .failed(
            "Could not fetch missing iCloud note attachments: \(error.localizedDescription)")
        }
      }
      return nil
    }
  }

  func configureForTests(
    driver: (any AnyObject & Sendable)?,
    zoneEstablished: Bool = false,
    baselines: [String: RPNoteCloudAttachmentBaseline] = [:]
  ) {
    testingEngine = driver
    persistentState.zoneEstablished = zoneEstablished
    persistentState.attachmentBaselines = baselines
  }

  func trackInFlightForTests(recordName: String, revision: String, assetURLs: [URL]) {
    inFlight[recordName] = InFlightSave(revision: revision, assetURLs: assetURLs)
  }

  func attachmentBaselinesForTests() -> [String: RPNoteCloudAttachmentBaseline] {
    persistentState.attachmentBaselines
  }

  func inFlightCountForTests() -> Int { inFlight.count }
}
