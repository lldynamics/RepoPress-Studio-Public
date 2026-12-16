import CloudKit
import Foundation
import XCTest
import os

@testable import PublishingKnowledgeCore

final class RPNoteCloudSyncEngineTests: XCTestCase {
  func testAccountSwitchIsDetectedAndDoesNotReuseBoundState() {
    let old = RPNoteCloudPersistentState(
      engineState: Data([1, 2]), boundAccountID: "old-account", initialFetchComplete: true)
    XCTAssertTrue(RPNoteCloudBootstrapPolicy.accountChanged("new-account", saved: old))
    XCTAssertFalse(
      RPNoteCloudBootstrapPolicy.maySeedLocalChanges(
        RPNoteCloudBootstrapPolicy.lockSeedUntilFetch(old)))

    let confirmed = RPNoteCloudBootstrapPolicy.stateForConfirmedAccountChange("new-account")
    XCTAssertEqual(confirmed.boundAccountID, "new-account")
    XCTAssertNil(confirmed.engineState)
    XCTAssertFalse(confirmed.initialFetchComplete)
  }

  func testFirstBindingNeverOpensSeedGate() {
    let empty = RPNoteCloudPersistentState()
    let bound = RPNoteCloudBootstrapPolicy.stateForFirstBinding("account", saved: empty)
    XCTAssertEqual(bound.boundAccountID, "account")
    XCTAssertFalse(RPNoteCloudBootstrapPolicy.maySeedLocalChanges(bound))
  }

  func testInvalidSerializationResetsTokenAndFetchGate() {
    let invalid = RPNoteCloudPersistentState(
      engineState: Data([0xff]), boundAccountID: "account", initialFetchComplete: true)
    let reset = RPNoteCloudBootstrapPolicy.resetAfterInvalidEngineState(invalid)
    XCTAssertNil(reset.engineState)
    XCTAssertFalse(reset.initialFetchComplete)
    XCTAssertEqual(reset.boundAccountID, "account")
  }

  func testPersistentStateDecodesOlderSidecarWithoutRecoveryFlag() throws {
    let oldSidecar = Data(#"{"boundAccountID":"account","initialFetchComplete":true}"#.utf8)
    let state = try JSONDecoder().decode(RPNoteCloudPersistentState.self, from: oldSidecar)
    XCTAssertEqual(state.boundAccountID, "account")
    XCTAssertTrue(state.initialFetchComplete)
    XCTAssertFalse(state.zoneRecoveryRequired)
    XCTAssertFalse(state.zoneEstablished)
  }

  func testDeletedRemoteZoneRequiresExplicitRecoveryBeforeRebinding() {
    let state = RPNoteCloudPersistentState(
      engineState: Data([1]), boundAccountID: "account", initialFetchComplete: true)
    let blocked = RPNoteCloudBootstrapPolicy.requireZoneRecovery(state)
    XCTAssertTrue(blocked.zoneRecoveryRequired)
    XCTAssertFalse(blocked.initialFetchComplete)
    XCTAssertFalse(RPNoteCloudBootstrapPolicy.maySeedLocalChanges(blocked))
    let confirmed = RPNoteCloudBootstrapPolicy.confirmZoneRecovery(blocked)
    XCTAssertFalse(confirmed.zoneRecoveryRequired)
    XCTAssertNil(confirmed.engineState)
    XCTAssertFalse(confirmed.initialFetchComplete)
  }

  func testSeedWaitsForSuccessfulCompleteZoneFetchAndAppliedRecords() {
    let pending = RPNoteCloudBootstrapPolicy.lockSeedUntilFetch(
      RPNoteCloudPersistentState(
        engineState: Data([9]), boundAccountID: "account", initialFetchComplete: true)
    )
    XCTAssertFalse(RPNoteCloudBootstrapPolicy.maySeedLocalChanges(pending))
    XCTAssertFalse(
      RPNoteCloudBootstrapPolicy.mayCommitFetch(
        completed: false, zoneFetchSucceeded: true, allRemoteChangesApplied: true))
    XCTAssertFalse(
      RPNoteCloudBootstrapPolicy.mayCommitFetch(
        completed: true, zoneFetchSucceeded: false, allRemoteChangesApplied: true))
    XCTAssertFalse(
      RPNoteCloudBootstrapPolicy.mayCommitFetch(
        completed: true, zoneFetchSucceeded: true, allRemoteChangesApplied: false))
    XCTAssertTrue(
      RPNoteCloudBootstrapPolicy.mayCommitFetch(
        completed: true, zoneFetchSucceeded: true, allRemoteChangesApplied: true))
    let completed = RPNoteCloudPersistentState(
      engineState: Data([9]), boundAccountID: "account", initialFetchComplete: true)
    XCTAssertTrue(RPNoteCloudBootstrapPolicy.maySeedLocalChanges(completed))
  }

  func testFirstFetchOnlyQueuesLocalEditsAfterCheckpointPersistenceSucceeds() async throws {
    let id = UUID()
    let change = RPNoteCloudLocalChange.tombstone(
      id: id, deletedAt: Date(), revision: "local", systemFields: nil)
    let adapter = RecordingCloudAdapter(localChanges: [change])
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let driver = FakeSyncEngineDriver()
    await engine.configureForTests(driver: driver)
    try await engine.applyBufferedRemoteChanges(syncEngine: driver)

    await adapter.setFailCheckpoint(true)
    await engine.handleDidFetchChanges(syncEngine: driver)
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected a save failure")
    }
    let inMemory = await engine.persistentState
    let onDisk = try await adapter.loadPersistentState()
    XCTAssertFalse(inMemory.initialFetchComplete)
    XCTAssertFalse(onDisk.initialFetchComplete)
    try await engine.enqueueLocalChanges(on: driver)
    XCTAssertTrue(driver.state.addedZoneChanges.isEmpty)

    await adapter.setFailCheckpoint(false)
    await engine.handleDidFetchChanges(syncEngine: driver)
    let saved = try await adapter.loadPersistentState()
    let recovered = await engine.persistentState
    XCTAssertTrue(saved.initialFetchComplete)
    XCTAssertEqual(recovered, saved)
    let recordID = CKRecord.ID(
      recordName: id.uuidString.lowercased(),
      zoneID: CKRecordZone.ID(
        zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName))
    XCTAssertEqual(driver.state.addedZoneChanges, [.saveRecord(recordID)])
  }

  func testZoneNotFoundBeforeZoneWasEstablishedRetriesZoneCreation() {
    XCTAssertFalse(
      RPNoteCloudBootstrapPolicy.missingZoneRequiresRecovery(
        RPNoteCloudPersistentState(boundAccountID: "account")))
    XCTAssertTrue(
      RPNoteCloudBootstrapPolicy.missingZoneRequiresRecovery(
        RPNoteCloudPersistentState(boundAccountID: "account", zoneEstablished: true)))
  }

  func testMissingCloudKitEntitlementFailsStartWithoutConstructingContainer() async {
    let adapter = EmptyCloudAdapter()
    let engine = RPNoteCloudSyncEngine(
      adapter: adapter,
      isEnabled: true,
      entitlementCheck: { false }
    )
    do {
      try await engine.start()
      XCTFail("Expected missing CloudKit entitlement to fail before container creation.")
    } catch {
      guard case .failed(let message) = await engine.currentStatus() else {
        return XCTFail("Expected a visible failed status.")
      }
      XCTAssertTrue(message.contains("签名未包含"))
    }

    var constructed = false
    XCTAssertThrowsError(
      try RPNoteCloudSyncEngine.makeCloudContainerIfAuthorized(
        false,
        create: {
          constructed = true
          return 1
        }))
    XCTAssertFalse(constructed)
  }

  func testCloudKitEntitlementPreflightRequiresContainerAndCloudKitService() {
    XCTAssertTrue(
      RPNoteCloudSyncEngine.hasRequiredCloudKitEntitlements(
        containerIdentifiers: [RPNoteCloudSyncEngine.containerIdentifier],
        services: ["CloudKit"]
      ))
    XCTAssertFalse(
      RPNoteCloudSyncEngine.hasRequiredCloudKitEntitlements(
        containerIdentifiers: ["iCloud.example.other"],
        services: ["CloudKit"]
      ))
    XCTAssertFalse(
      RPNoteCloudSyncEngine.hasRequiredCloudKitEntitlements(
        containerIdentifiers: [RPNoteCloudSyncEngine.containerIdentifier],
        services: ["CloudDocuments"]
      ))
  }

  func testFailedRecordSaveReleasesAssetsAcrossAllPathsAndDisable() async throws {
    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let driver = FakeSyncEngineDriver()
    await engine.configureForTests(driver: driver)
    let zoneID = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)

    func ckError(_ code: CKError.Code, serverRecord: CKRecord? = nil) throws -> CKError {
      var info: [String: Any] = [:]
      if let serverRecord { info[CKRecordChangedErrorServerRecordKey] = serverRecord }
      return try XCTUnwrap(
        NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: info) as? CKError)
    }

    // 1. Non-UUID record name
    let nonUUIDRecord = CKRecord(
      recordType: RPNoteCloudRecordCodec.recordType,
      recordID: CKRecord.ID(recordName: "not-a-uuid", zoneID: zoneID)
    )
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(record: nonUUIDRecord, error: try ckError(.internalError)),
      syncEngine: driver
    )
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected failed status")
    }

    // 2. All UUID paths release in-flight assets
    let codes: [CKError.Code] = [
      .serverRecordChanged, .zoneNotFound, .unknownItem,
      .batchRequestFailed, .networkFailure, .internalError,
    ]
    for code in codes {
      let noteID = UUID()
      let recordID = CKRecord.ID(recordName: noteID.uuidString.lowercased(), zoneID: zoneID)
      let record = CKRecord(recordType: RPNoteCloudRecordCodec.recordType, recordID: recordID)
      let url = URL(fileURLWithPath: "/tmp/asset-\(code.rawValue)-\(noteID.uuidString)")
      await engine.trackInFlightForTests(
        recordName: recordID.recordName, revision: "rev-\(code.rawValue)", assetURLs: [url])
      await engine.handleFailedRecordSave(
        FakeFailedSaveEvent(record: record, error: try ckError(code)), syncEngine: driver
      )
      let finished = await adapter.finishedAssetURLs
      XCTAssertTrue(finished.contains(url), "Asset leaked on \(code)")
    }

    // 3. Catch path when clearSystemFields throws
    await adapter.setThrowOnClearSystemFields(true)
    let catchID = UUID()
    let catchRecordID = CKRecord.ID(recordName: catchID.uuidString.lowercased(), zoneID: zoneID)
    let catchURL = URL(fileURLWithPath: "/tmp/asset-catch-\(catchID.uuidString)")
    await engine.trackInFlightForTests(
      recordName: catchRecordID.recordName, revision: "rev-catch", assetURLs: [catchURL])
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: CKRecord(recordType: RPNoteCloudRecordCodec.recordType, recordID: catchRecordID),
        error: try ckError(.unknownItem)
      ),
      syncEngine: driver
    )
    let finishedAfterCatch = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedAfterCatch.contains(catchURL))
    await adapter.setThrowOnClearSystemFields(false)

    // 4. Established zone deleted on .zoneNotFound triggers requireZoneRecovery & releases all in-flight assets
    await engine.configureForTests(driver: driver, zoneEstablished: true)
    let leftoverURL = URL(fileURLWithPath: "/tmp/asset-leftover-\(UUID().uuidString)")
    let triggerID = UUID()
    let triggerURL = URL(fileURLWithPath: "/tmp/asset-trigger-\(UUID().uuidString)")
    await engine.trackInFlightForTests(
      recordName: UUID().uuidString.lowercased(), revision: "r1", assetURLs: [leftoverURL])
    await engine.trackInFlightForTests(
      recordName: triggerID.uuidString.lowercased(), revision: "r2", assetURLs: [triggerURL])
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: CKRecord(
          recordType: RPNoteCloudRecordCodec.recordType,
          recordID: CKRecord.ID(recordName: triggerID.uuidString.lowercased(), zoneID: zoneID)
        ),
        error: try ckError(.zoneNotFound)
      ),
      syncEngine: driver
    )
    let statusAfterRecovery = await engine.currentStatus()
    XCTAssertEqual(statusAfterRecovery, .remoteZoneDeletedNeedsRecovery)
    let inFlightAfterRecovery = await engine.inFlightCountForTests()
    XCTAssertEqual(inFlightAfterRecovery, 0)
    let finishedAfterRecovery = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedAfterRecovery.contains(leftoverURL))
    XCTAssertTrue(finishedAfterRecovery.contains(triggerURL))

    // 5. setEnabled(false) releases all remaining in-flight assets
    let disableURL = URL(fileURLWithPath: "/tmp/asset-disable-\(UUID().uuidString)")
    await engine.trackInFlightForTests(
      recordName: UUID().uuidString.lowercased(), revision: "r3", assetURLs: [disableURL])
    try await engine.setEnabled(false)
    let finishedAfterDisable = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedAfterDisable.contains(disableURL))
    let inFlightAfterDisable = await engine.inFlightCountForTests()
    XCTAssertEqual(inFlightAfterDisable, 0)
  }

  func testConflictServerRecordPathsAndMissingRemoteAttachmentPreventsRetryStorm() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("rpnote-conflict-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let copyID = UUID()
    let adapter = RecordingCloudAdapter(localChanges: [
      .tombstone(id: copyID, deletedAt: .now, revision: "other", systemFields: nil)
    ])
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let driver = FakeSyncEngineDriver()
    await engine.configureForTests(driver: driver)
    let zoneID = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)

    func conflictError(serverRecord: CKRecord) throws -> CKError {
      try XCTUnwrap(
        NSError(
          domain: CKErrorDomain,
          code: CKError.Code.serverRecordChanged.rawValue,
          userInfo: [CKRecordChangedErrorServerRecordKey: serverRecord]
        ) as? CKError
      )
    }

    // 1. Conflict with note referencing a missing remote attachment: triggers fetchChanges, NO .saveRecord retry
    let noteMissingID = UUID()
    let attID = UUID()
    let attData = Data("missing-bytes".utf8)
    let noteWithMissingAtt = RPNote(
      id: noteMissingID, title: "Conflict", tags: [],
      createdAt: Date(), updatedAt: Date(), markdown: "Body",
      attachments: [
        RPNoteAttachment(
          id: attID, fileName: "a.bin", mimeType: "application/octet-stream", data: attData)
      ]
    )
    let uploadWithMissingAtt = try RPNoteCloudRecordCodec.upload(
      .upsert(note: noteWithMissingAtt, revision: "r-missing", systemFields: nil),
      baselines: [:],
      zoneID: zoneID
    )
    let noteSaveMissing = try XCTUnwrap(
      uploadWithMissingAtt.saves.first {
        $0.record.recordType == RPNoteCloudRecordCodec.recordType
      })
    let payloadMissingURL = tempDir.appendingPathComponent("payload-missing.bin")
    try XCTUnwrap(noteSaveMissing.assetData).write(to: payloadMissingURL)
    noteSaveMissing.record["payload"] = CKAsset(fileURL: payloadMissingURL)

    let missingConflictURL = tempDir.appendingPathComponent("inflight-missing")
    await engine.trackInFlightForTests(
      recordName: noteMissingID.uuidString.lowercased(),
      revision: "local-1",
      assetURLs: [missingConflictURL]
    )
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: noteSaveMissing.record,
        error: try conflictError(serverRecord: noteSaveMissing.record)
      ),
      syncEngine: driver
    )
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(driver.fetchCallCount, 1)
    XCTAssertFalse(
      driver.state.addedZoneChanges.contains(.saveRecord(noteSaveMissing.record.recordID)),
      "Must not re-enqueue saveRecord when attachment is missing"
    )
    let statusAfterMissing = await engine.currentStatus()
    XCTAssertEqual(statusAfterMissing, .syncing)

    driver.setThrowOnFetch(true)
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: noteSaveMissing.record,
        error: try conflictError(serverRecord: noteSaveMissing.record)
      ),
      syncEngine: driver
    )
    XCTAssertEqual(driver.fetchCallCount, 2)
    XCTAssertEqual(driver.fetchFailureCount, 1)
    XCTAssertFalse(
      driver.state.addedZoneChanges.contains(.saveRecord(noteSaveMissing.record.recordID)),
      "Must not re-enqueue saveRecord when missing-attachment fetch fails"
    )
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected .failed status when missing-attachment fetch fails")
    }
    driver.setThrowOnFetch(false)

    // 2. Conflict when attachment IS locally present: applies note, enters .conflict, re-enqueues saveRecord
    await adapter.setAttachmentData(attData, noteID: noteMissingID, attachmentID: attID)
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: noteSaveMissing.record,
        error: try conflictError(serverRecord: noteSaveMissing.record)
      ),
      syncEngine: driver
    )
    let statusAfterResolved = await engine.currentStatus()
    XCTAssertEqual(statusAfterResolved, .conflict)
    XCTAssertTrue(
      driver.state.addedZoneChanges.contains(.saveRecord(noteSaveMissing.record.recordID)))

    await adapter.setPreserveConflictCopy(true)
    // 3. Conflict with server tombstone record
    let tombID = UUID()
    let tombGroup = try RPNoteCloudRecordCodec.upload(
      .tombstone(id: tombID, deletedAt: Date(), revision: "r-tomb", systemFields: nil),
      baselines: [:],
      zoneID: zoneID
    )
    let tombRecord = try XCTUnwrap(tombGroup.saves.first?.record)
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(record: tombRecord, error: try conflictError(serverRecord: tombRecord)),
      syncEngine: driver
    )
    let copyRecord = CKRecord.ID(recordName: copyID.uuidString.lowercased(), zoneID: zoneID)
    XCTAssertTrue(driver.state.addedZoneChanges.contains(.saveRecord(copyRecord)))
    await adapter.setPreserveConflictCopy(false)
    let statusAfterTomb = await engine.currentStatus()
    XCTAssertEqual(statusAfterTomb, .conflict)

    // 4. Conflict with invalid attachment record in note slot
    let invalidGroup = try RPNoteCloudRecordCodec.upload(
      .upsert(note: noteWithMissingAtt, revision: "r-invalid", systemFields: nil),
      baselines: [:],
      zoneID: zoneID
    )
    let attSave = try XCTUnwrap(
      invalidGroup.saves.first {
        $0.record.recordType == RPNoteCloudRecordCodec.attachmentRecordType
      })
    let attFileURL = tempDir.appendingPathComponent("att-invalid.bin")
    try attData.write(to: attFileURL)
    attSave.record["data"] = CKAsset(fileURL: attFileURL)
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: tombRecord, error: try conflictError(serverRecord: attSave.record)),
      syncEngine: driver
    )
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected .failed when serverRecord is an attachment record")
    }
  }

  func testFetchedAttachmentBaselinesStayIsolatedUntilZoneApplySucceeds() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("rpnote-fetch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let driver = FakeSyncEngineDriver()
    let zoneID = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)

    let noteID = UUID()
    let newAttID = UUID()
    let oldAttID = UUID()
    let oldAttRecordName = RPNoteCloudAttachmentPlan.recordName(
      noteID: noteID, attachmentID: oldAttID)
    let newAttRecordName = RPNoteCloudAttachmentPlan.recordName(
      noteID: noteID, attachmentID: newAttID)
    let initialBaseline = RPNoteCloudAttachmentBaseline(
      noteID: noteID.uuidString.lowercased(),
      sha256: "old-digest",
      systemFields: Data([1, 2, 3])
    )
    await engine.configureForTests(driver: driver, baselines: [oldAttRecordName: initialBaseline])

    let attData = Data("fetched-att".utf8)
    let remoteNote = RPNote(
      id: noteID, title: "Fetched", tags: [], createdAt: Date(), updatedAt: Date(), markdown: "Hi",
      attachments: [
        RPNoteAttachment(id: newAttID, fileName: "pic.png", mimeType: "image/png", data: attData)
      ]
    )
    let upload = try RPNoteCloudRecordCodec.upload(
      .upsert(note: remoteNote, revision: "r-fetch", systemFields: nil),
      baselines: [:],
      zoneID: zoneID
    )
    let attSave = try XCTUnwrap(
      upload.saves.first { $0.record.recordType == RPNoteCloudRecordCodec.attachmentRecordType })
    let attFile = tempDir.appendingPathComponent("fetched-att.bin")
    try attData.write(to: attFile)
    attSave.record["data"] = CKAsset(fileURL: attFile)

    let noteSave = try XCTUnwrap(
      upload.saves.first { $0.record.recordType == RPNoteCloudRecordCodec.recordType })
    let noteFile = tempDir.appendingPathComponent("fetched-note.bin")
    try XCTUnwrap(noteSave.assetData).write(to: noteFile)
    noteSave.record["payload"] = CKAsset(fileURL: noteFile)

    let tombID = UUID()
    let tombUpload = try RPNoteCloudRecordCodec.upload(
      .tombstone(id: tombID, deletedAt: Date(), revision: "r-tomb", systemFields: nil),
      baselines: [:],
      zoneID: zoneID
    )
    let tombRecord = try XCTUnwrap(tombUpload.saves.first?.record)

    let fetchedChanges = FakeFetchedZoneChangesEvent(
      modifications: [
        FakeFetchedZoneChangesEvent.Modification(record: attSave.record),
        FakeFetchedZoneChangesEvent.Modification(record: noteSave.record),
        FakeFetchedZoneChangesEvent.Modification(record: tombRecord),
      ],
      deletions: [
        FakeFetchedZoneChangesEvent.Deletion(
          recordID: CKRecord.ID(recordName: oldAttRecordName, zoneID: zoneID))
      ]
    )

    // 1. Fetching changes and discarding them must NOT mutate committed attachmentBaselines
    await engine.handleFetchedRecordZoneChanges(fetchedChanges, syncEngine: driver)
    let baselinesAfterFetchOnly = await engine.attachmentBaselinesForTests()
    XCTAssertEqual(baselinesAfterFetchOnly, [oldAttRecordName: initialBaseline])

    await engine.discardBufferedRemoteChanges()
    let baselinesAfterDiscard = await engine.attachmentBaselinesForTests()
    XCTAssertEqual(baselinesAfterDiscard, [oldAttRecordName: initialBaseline])

    // 2. Fetch followed by failing applyRemote must NOT commit attachmentBaselines
    await engine.handleFetchedRecordZoneChanges(fetchedChanges, syncEngine: driver)
    await adapter.setThrowOnApplyRemote(true)
    do {
      try await engine.applyBufferedRemoteChanges(syncEngine: driver)
      XCTFail("Expected applyBufferedRemoteChanges to throw")
    } catch {}
    let baselinesAfterFailedApply = await engine.attachmentBaselinesForTests()
    XCTAssertEqual(baselinesAfterFailedApply, [oldAttRecordName: initialBaseline])
    let zoneReadyAfterFailedApply = await engine.zoneReady
    let zoneEstablishedAfterFailedApply = await engine.persistentState.zoneEstablished
    XCTAssertFalse(zoneReadyAfterFailedApply)
    XCTAssertFalse(zoneEstablishedAfterFailedApply)

    // 3. Successful fetch + applyBufferedRemoteChanges commits both addition and deletion
    await adapter.setThrowOnApplyRemote(false)
    await engine.handleFetchedRecordZoneChanges(fetchedChanges, syncEngine: driver)
    try await engine.applyBufferedRemoteChanges(syncEngine: driver)
    let baselinesAfterSuccess = await engine.attachmentBaselinesForTests()
    let zoneReadyAfterSuccess = await engine.zoneReady
    let zoneEstablishedAfterSuccess = await engine.persistentState.zoneEstablished
    XCTAssertTrue(zoneReadyAfterSuccess)
    XCTAssertTrue(zoneEstablishedAfterSuccess)
    XCTAssertNil(baselinesAfterSuccess[oldAttRecordName])
    XCTAssertEqual(
      baselinesAfterSuccess[newAttRecordName]?.sha256,
      RPNoteCloudPayload.attachmentDigest(attData)
    )

    // 4. Unexpected physical note deletion triggers error status
    let badDeletion = FakeFetchedZoneChangesEvent(
      modifications: [],
      deletions: [
        FakeFetchedZoneChangesEvent.Deletion(
          recordID: CKRecord.ID(recordName: UUID().uuidString.lowercased(), zoneID: zoneID)
        )
      ]
    )
    await engine.handleFetchedRecordZoneChanges(badDeletion, syncEngine: driver)
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected .failed status on physical note deletion")
    }
  }

  func testRawWireSHA256VerificationIgnoresPostDecodeDateFractionalDifferences() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("rpnote-wire-sha-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: tempDir)
      } catch {}
    }

    let noteID = UUID()
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
    let note = RPNote(
      id: noteID,
      title: "Fractional Wire SHA",
      tags: ["sync"],
      createdAt: timestamp,
      updatedAt: timestamp,
      markdown: "Wire digest body"
    )
    var wire = try RPNoteCloudPayload.encode(note)
    let zeroNanos = Data("2023-11-14T22:13:20.000000000Z".utf8)
    let subMicroNanos = Data("2023-11-14T22:13:20.000000001Z".utf8)
    let range = try XCTUnwrap(wire.range(of: zeroNanos))
    wire.replaceSubrange(range, with: subMicroNanos)

    let rawSHA256 = RPNoteCloudPayload.attachmentDigest(wire)
    let decoded = try RPNoteCloudPayload.decode(wire)
    let reencodedSHA256 = RPNoteCloudPayload.attachmentDigest(
      try RPNoteCloudPayload.encode(decoded.note)
    )
    XCTAssertNotEqual(reencodedSHA256, rawSHA256)

    let envelopeURL = tempDir.appendingPathComponent("envelope.bin")
    try wire.write(to: envelopeURL)

    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let result = try await engine.applyRemoteNote(
      id: noteID,
      envelopeURL: envelopeURL,
      sha256: rawSHA256,
      systemFields: Data([7])
    )
    XCTAssertEqual(result, .applied)
    let appliedDigests = await adapter.appliedNoteSHA256s
    XCTAssertEqual(appliedDigests, [rawSHA256])
  }

  func testUserDeletedZoneTriggersRecoveryWhenEstablishedAndRequeuesBeforeEstablishment()
    async throws
  {
    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let driver = FakeSyncEngineDriver()
    let zoneID = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName,
      ownerName: CKCurrentUserDefaultName
    )
    let userDeletedError = try XCTUnwrap(
      NSError(
        domain: CKErrorDomain,
        code: CKError.Code.userDeletedZone.rawValue,
        userInfo: nil
      ) as? CKError
    )

    // 1. Before zoneEstablished: clears fields and queues zone creation + retry.
    await engine.configureForTests(driver: driver, zoneEstablished: false)
    let preID = UUID()
    let preRecordID = CKRecord.ID(recordName: preID.uuidString.lowercased(), zoneID: zoneID)
    let preURL = URL(fileURLWithPath: "/tmp/asset-pre-\(preID.uuidString)")
    await engine.trackInFlightForTests(
      recordName: preRecordID.recordName,
      revision: "rev-pre",
      assetURLs: [preURL]
    )
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: CKRecord(recordType: RPNoteCloudRecordCodec.recordType, recordID: preRecordID),
        error: userDeletedError
      ),
      syncEngine: driver
    )
    let preStatus = await engine.currentStatus()
    XCTAssertEqual(preStatus, .syncing)
    let clearedIDs = await adapter.clearedSystemFieldIDs
    XCTAssertEqual(clearedIDs, [preID])
    XCTAssertTrue(driver.state.addedZoneChanges.contains(.saveRecord(preRecordID)))
    XCTAssertFalse(driver.state.addedDatabaseChanges.isEmpty)
    let finishedPre = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedPre.contains(preURL))

    // 2. After zoneEstablished: enters recovery and drops in-flight work.
    await engine.configureForTests(driver: driver, zoneEstablished: true)
    let postID = UUID()
    let postRecordID = CKRecord.ID(recordName: postID.uuidString.lowercased(), zoneID: zoneID)
    let postURL = URL(fileURLWithPath: "/tmp/asset-post-\(postID.uuidString)")
    await engine.trackInFlightForTests(
      recordName: postRecordID.recordName,
      revision: "rev-post",
      assetURLs: [postURL]
    )
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: CKRecord(recordType: RPNoteCloudRecordCodec.recordType, recordID: postRecordID),
        error: userDeletedError
      ),
      syncEngine: driver
    )
    let recoveryStatus = await engine.currentStatus()
    XCTAssertEqual(recoveryStatus, .remoteZoneDeletedNeedsRecovery)
    let inFlightAfterRecovery = await engine.inFlightCountForTests()
    XCTAssertEqual(inFlightAfterRecovery, 0)
    let finishedPost = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedPost.contains(postURL))
  }

  func testQuotaExceededAndLimitExceededRetainPendingChangesAndDeduplicateInFlight() async throws {
    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let driver = FakeSyncEngineDriver()
    await engine.configureForTests(driver: driver)
    let zoneID = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName,
      ownerName: CKCurrentUserDefaultName
    )

    func ckError(_ code: CKError.Code) throws -> CKError {
      try XCTUnwrap(
        NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: nil) as? CKError
      )
    }

    // Duplicate trackInFlight updates the same entry rather than duplicating in-flight keys.
    let quotaID = UUID()
    let quotaName = quotaID.uuidString.lowercased()
    let url1 = URL(fileURLWithPath: "/tmp/asset-q1-\(quotaName)")
    let url2 = URL(fileURLWithPath: "/tmp/asset-q2-\(quotaName)")
    await engine.trackInFlight(quotaName, revision: "rev-1", assetURL: url1)
    await engine.trackInFlight(quotaName, revision: "rev-2", assetURL: url2)
    let trackedCount = await engine.inFlightCountForTests()
    XCTAssertEqual(trackedCount, 1)

    let quotaRecordID = CKRecord.ID(recordName: quotaName, zoneID: zoneID)
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: CKRecord(recordType: RPNoteCloudRecordCodec.recordType, recordID: quotaRecordID),
        error: try ckError(.quotaExceeded)
      ),
      syncEngine: driver
    )
    XCTAssertTrue(driver.state.removedZoneChanges.isEmpty)
    let errorsAfterQuota = await engine.noteErrors()
    XCTAssertTrue(errorsAfterQuota.isEmpty)
    let finishedAfterQuota = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedAfterQuota.contains(url1))
    XCTAssertTrue(finishedAfterQuota.contains(url2))
    let abandonedAfterQuota = await adapter.abandonedSendRevisions
    XCTAssertEqual(abandonedAfterQuota[quotaID], "rev-2")
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected .failed status on quotaExceeded")
    }

    let limitID = UUID()
    let limitRecordID = CKRecord.ID(
      recordName: limitID.uuidString.lowercased(),
      zoneID: zoneID
    )
    let limitURL = URL(fileURLWithPath: "/tmp/asset-limit-\(limitID.uuidString)")
    await engine.trackInFlight(limitRecordID.recordName, revision: "rev-limit", assetURL: limitURL)
    let maxRecordsBefore = await engine.currentMaxRecordsPerBatch
    let maxBytesBefore = await engine.currentMaxBytesPerBatch
    await engine.handleFailedRecordSave(
      FakeFailedSaveEvent(
        record: CKRecord(recordType: RPNoteCloudRecordCodec.recordType, recordID: limitRecordID),
        error: try ckError(.limitExceeded)
      ),
      syncEngine: driver
    )
    XCTAssertTrue(driver.state.removedZoneChanges.isEmpty)
    let errorsAfterLimit = await engine.noteErrors()
    XCTAssertTrue(errorsAfterLimit.isEmpty)
    let didSplit = await engine.didSplitBatchInCurrentSend
    XCTAssertTrue(didSplit)
    let maxRecordsAfter = await engine.currentMaxRecordsPerBatch
    let maxBytesAfter = await engine.currentMaxBytesPerBatch
    XCTAssertEqual(maxRecordsAfter, maxRecordsBefore / 2)
    XCTAssertEqual(maxBytesAfter, maxBytesBefore / 2)
    let finishedAfterLimit = await adapter.finishedAssetURLs
    XCTAssertTrue(finishedAfterLimit.contains(limitURL))
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("Expected .failed status on limitExceeded")
    }
  }

  func testRetryAndStartReleaseInFlightRecords() async {
    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(
      adapter: adapter,
      isEnabled: true,
      entitlementCheck: { false }
    )

    let retryNoteID = UUID()
    let retryAsset = URL(fileURLWithPath: "/tmp/asset-retry-\(retryNoteID.uuidString)")
    await engine.trackInFlight(
      retryNoteID.uuidString.lowercased(), revision: "rev-retry", assetURL: retryAsset)
    do {
      try await engine.retryAfterFailure()
      XCTFail("Expected missing CloudKit entitlement error")
    } catch {}
    let abandonedAfterRetry = await adapter.abandonedSendRevisions
    let finishedAfterRetry = await adapter.finishedAssetURLs
    XCTAssertEqual(abandonedAfterRetry[retryNoteID], "rev-retry")
    XCTAssertTrue(finishedAfterRetry.contains(retryAsset))

    let startNoteID = UUID()
    let startAsset = URL(fileURLWithPath: "/tmp/asset-start-\(startNoteID.uuidString)")
    await engine.trackInFlight(
      startNoteID.uuidString.lowercased(), revision: "rev-start", assetURL: startAsset)
    do {
      try await engine.start()
      XCTFail("Expected missing CloudKit entitlement error")
    } catch {}
    let abandonedAfterStart = await adapter.abandonedSendRevisions
    let finishedAfterStart = await adapter.finishedAssetURLs
    XCTAssertEqual(abandonedAfterStart[startNoteID], "rev-start")
    XCTAssertTrue(finishedAfterStart.contains(startAsset))
  }

  func testOversizedSingleNoteGroupDetectionPreventsInfiniteLimitExceededLoop() async {
    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let zoneID = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)

    let normalRecord = CKRecord(
      recordType: RPNoteCloudRecordCodec.recordType,
      recordID: CKRecord.ID(recordName: UUID().uuidString.lowercased(), zoneID: zoneID)
    )
    let normalGroup = RPNoteCloudSyncEngine.RecordGroup(
      records: [normalRecord], deletions: [], byteCount: 1_024, assetURLs: [], stagedSaves: []
    )
    let tooManyRecordsGroup = RPNoteCloudSyncEngine.RecordGroup(
      records: Array(
        repeating: normalRecord, count: RPNoteCloudSyncEngine.maximumRecordsPerBatch + 1),
      deletions: [], byteCount: 1_024, assetURLs: [], stagedSaves: []
    )
    let tooManyBytesGroup = RPNoteCloudSyncEngine.RecordGroup(
      records: [normalRecord], deletions: [],
      byteCount: RPNoteCloudSyncEngine.maximumBytesPerBatch + 1,
      assetURLs: [], stagedSaves: []
    )

    let normalResult = await engine.isOversizedSingleNoteGroup(normalGroup)
    let tooManyRecordsResult = await engine.isOversizedSingleNoteGroup(tooManyRecordsGroup)
    let tooManyBytesResult = await engine.isOversizedSingleNoteGroup(tooManyBytesGroup)
    XCTAssertFalse(normalResult)
    XCTAssertTrue(tooManyRecordsResult)
    XCTAssertTrue(tooManyBytesResult)
  }

  func testBatchLimitsRecoverAfterConsecutiveCleanSendsAndResetOnRetry() async {
    let adapter = RecordingCloudAdapter()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)

    await engine.splitBatchLimitsIfNeeded()
    let afterFirstSplit = await engine.currentMaxRecordsPerBatch
    let bytesAfterFirstSplit = await engine.currentMaxBytesPerBatch
    XCTAssertEqual(afterFirstSplit, RPNoteCloudSyncEngine.maximumRecordsPerBatch / 2)
    XCTAssertEqual(bytesAfterFirstSplit, RPNoteCloudSyncEngine.maximumBytesPerBatch / 2)

    // Simulate a second send cycle hitting .limitExceeded.
    await engine.recordCompletedBatchSend(hadLimitExceeded: true, succeededCount: 0)
    // Two clean sends are not yet enough to double back.
    await engine.recordCompletedBatchSend(hadLimitExceeded: false, succeededCount: 2)
    await engine.recordCompletedBatchSend(hadLimitExceeded: false, succeededCount: 2)
    let beforeThreshold = await engine.currentMaxRecordsPerBatch
    XCTAssertEqual(beforeThreshold, RPNoteCloudSyncEngine.maximumRecordsPerBatch / 2)

    // Third consecutive clean send doubles batch limits back toward defaults.
    await engine.recordCompletedBatchSend(hadLimitExceeded: false, succeededCount: 1)
    let afterRecovery = await engine.currentMaxRecordsPerBatch
    let bytesAfterRecovery = await engine.currentMaxBytesPerBatch
    XCTAssertEqual(afterRecovery, RPNoteCloudSyncEngine.maximumRecordsPerBatch)
    XCTAssertEqual(bytesAfterRecovery, RPNoteCloudSyncEngine.maximumBytesPerBatch)

    // Explicit reset restores defaults immediately.
    await engine.resetBatchLimitsToDefaults()
    await engine.splitBatchLimitsIfNeeded()
    await engine.resetBatchLimitsToDefaults()
    let afterReset = await engine.currentMaxRecordsPerBatch
    XCTAssertEqual(afterReset, RPNoteCloudSyncEngine.maximumRecordsPerBatch)
  }
}

private final class FakeSyncEngineState: RPNoteCloudSyncEngineState {
  private struct Storage: Sendable {
    var addedZoneChanges: [CKSyncEngine.PendingRecordZoneChange] = []
    var removedZoneChanges: [CKSyncEngine.PendingRecordZoneChange] = []
    var addedDatabaseChanges: [CKSyncEngine.PendingDatabaseChange] = []
  }

  private let storage = OSAllocatedUnfairLock(initialState: Storage())
  var addedZoneChanges: [CKSyncEngine.PendingRecordZoneChange] {
    storage.withLock { $0.addedZoneChanges }
  }
  var removedZoneChanges: [CKSyncEngine.PendingRecordZoneChange] {
    storage.withLock { $0.removedZoneChanges }
  }
  var addedDatabaseChanges: [CKSyncEngine.PendingDatabaseChange] {
    storage.withLock { $0.addedDatabaseChanges }
  }

  func add(pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange]) {
    storage.withLock { $0.addedZoneChanges.append(contentsOf: pendingRecordZoneChanges) }
  }

  func remove(pendingRecordZoneChanges: [CKSyncEngine.PendingRecordZoneChange]) {
    storage.withLock { $0.removedZoneChanges.append(contentsOf: pendingRecordZoneChanges) }
  }

  func add(pendingDatabaseChanges: [CKSyncEngine.PendingDatabaseChange]) {
    storage.withLock { $0.addedDatabaseChanges.append(contentsOf: pendingDatabaseChanges) }
  }
}

private final class FakeSyncEngineDriver: RPNoteCloudSyncEngineDriver {
  private struct Storage: Sendable {
    var fetchCallCount = 0
    var fetchFailureCount = 0
    var throwOnFetch = false
  }

  let state = FakeSyncEngineState()
  private let storage = OSAllocatedUnfairLock(initialState: Storage())
  var fetchCallCount: Int { storage.withLock { $0.fetchCallCount } }
  var fetchFailureCount: Int { storage.withLock { $0.fetchFailureCount } }

  func setThrowOnFetch(_ value: Bool) {
    storage.withLock { $0.throwOnFetch = value }
  }

  func fetchChanges(_ options: CKSyncEngine.FetchChangesOptions) async throws {
    let shouldThrow = storage.withLock { state -> Bool in
      state.fetchCallCount += 1
      guard state.throwOnFetch else { return false }
      state.fetchFailureCount += 1
      return true
    }
    if shouldThrow {
      throw NSError(domain: "FakeSyncEngineDriver", code: 1)
    }
  }
}

private struct FakeFailedSaveEvent: RPNoteCloudFailedSaveEvent {
  let record: CKRecord
  let error: CKError
}

private struct FakeFetchedZoneChangesEvent: RPNoteCloudFetchedZoneChangesEvent {
  struct Modification: RPNoteCloudFetchedZoneModification {
    let record: CKRecord
  }
  struct Deletion: RPNoteCloudFetchedZoneDeletion {
    let recordID: CKRecord.ID
  }
  let modifications: [Modification]
  let deletions: [Deletion]
}

private actor RecordingCloudAdapter: RPNoteCloudSyncLocalAdapter {
  private var state = RPNoteCloudPersistentState()
  private let changes: [RPNoteCloudLocalChange]
  private var preserveConflictCopy = false
  func setPreserveConflictCopy(_ value: Bool) { preserveConflictCopy = value }
  private var unreadable: UUID?
  func failReadOnce(_ id: UUID) { unreadable = id }
  func localChange(id: UUID) async throws -> RPNoteCloudLocalChange? {
    if unreadable == id {
      unreadable = nil
      throw CocoaError(.fileReadUnknown)
    }
    return changes.first { $0.id == id }
  }

  private var failCheckpoint = false

  private var onStage: (@Sendable () async -> Void)?
  func beforeNextStage(_ action: @escaping @Sendable () async -> Void) { onStage = action }
  private let assetDirectory: URL?

  init(localChanges: [RPNoteCloudLocalChange] = [], assetDirectory: URL? = nil) {
    self.changes = localChanges
    self.assetDirectory = assetDirectory
  }
  func setFailCheckpoint(_ fail: Bool) { failCheckpoint = fail }
  private(set) var finishedAssetURLs: [URL] = []
  private(set) var appliedNoteSHA256s: [String] = []
  private(set) var clearedSystemFieldIDs: [UUID] = []
  private(set) var abandonedSendRevisions: [UUID: String] = [:]
  private var throwOnClearSystemFields = false
  private var throwOnApplyRemote = false
  private var attachments: [String: Data] = [:]

  func setThrowOnClearSystemFields(_ value: Bool) { throwOnClearSystemFields = value }
  func setThrowOnApplyRemote(_ value: Bool) { throwOnApplyRemote = value }
  func setAttachmentData(_ data: Data, noteID: UUID, attachmentID: UUID) {
    attachments["\(noteID.uuidString):\(attachmentID.uuidString)"] = data
  }

  func loadPersistentState() async throws -> RPNoteCloudPersistentState { state }
  func savePersistentState(_ state: RPNoteCloudPersistentState) async throws {
    if failCheckpoint { throw CocoaError(.fileWriteOutOfSpace) }
    self.state = state
  }
  private var failListing = false
  func failListingOnce() { failListing = true }

  func localChanges() async throws -> [RPNoteCloudLocalChange] {
    if failListing {
      failListing = false
      throw CocoaError(.fileReadUnknown)
    }
    return changes
  }

  func applyRemote(_ change: RPNoteCloudRemoteChange) async throws -> RPNoteCloudApplyResult {
    if throwOnApplyRemote { throw NSError(domain: "RecordingCloudAdapter", code: 1) }
    if case .note(_, let sha256, _) = change {
      appliedNoteSHA256s.append(sha256)
    }
    return preserveConflictCopy ? .keptLocalWithConflictCopy : .applied
  }
  func prepareForSend(_ change: RPNoteCloudLocalChange) async {}
  func abandonPreparedSend(id: UUID, revision: String) async {
    abandonedSendRevisions[id] = revision
  }
  func markSent(id: UUID, revision: String, systemFields: Data) async throws {}
  func clearSystemFields(id: UUID, revision: String?) async throws {
    clearedSystemFieldIDs.append(id)
    if throwOnClearSystemFields { throw NSError(domain: "RecordingCloudAdapter", code: 2) }
  }
  func prepareAccountChange() async throws {}
  func prepareZoneRecovery() async throws {}
  func stageAsset(_ data: Data) async throws -> URL {
    if let action = onStage {
      onStage = nil
      await action()
    }
    guard let assetDirectory else { return FileManager.default.temporaryDirectory }
    let url = assetDirectory.appendingPathComponent(UUID().uuidString)
    try data.write(to: url)
    return url
  }
  func finishAsset(_ url: URL) async {
    finishedAssetURLs.append(url)
    if url.deletingLastPathComponent().standardizedFileURL.path
      == assetDirectory?.standardizedFileURL.path
    {
      try? FileManager.default.removeItem(at: url)
    }
  }
  func attachmentData(noteID: UUID, attachmentID: UUID) async throws -> Data? {
    attachments["\(noteID.uuidString):\(attachmentID.uuidString)"]
  }
}

private actor EmptyCloudAdapter: RPNoteCloudSyncLocalAdapter {
  private var state = RPNoteCloudPersistentState()

  func loadPersistentState() async throws -> RPNoteCloudPersistentState { state }
  func savePersistentState(_ state: RPNoteCloudPersistentState) async throws { self.state = state }
  func localChanges() async throws -> [RPNoteCloudLocalChange] { [] }
  func applyRemote(_ change: RPNoteCloudRemoteChange) async throws -> RPNoteCloudApplyResult {
    .applied
  }
  func prepareForSend(_ change: RPNoteCloudLocalChange) async {}
  func abandonPreparedSend(id: UUID, revision: String) async {}
  func markSent(id: UUID, revision: String, systemFields: Data) async throws {}
  func clearSystemFields(id: UUID, revision: String?) async throws {}
  func prepareAccountChange() async throws {}
  func prepareZoneRecovery() async throws {}
  func stageAsset(_ data: Data) async throws -> URL { FileManager.default.temporaryDirectory }
  func finishAsset(_ url: URL) async {}
  func attachmentData(noteID: UUID, attachmentID: UUID) async throws -> Data? { nil }
}

extension RPNoteCloudSyncEngine {
  fileprivate func simulateNextSendCycle() {
    // Mirror the willSendChanges event without starting an iCloud account session.
    attemptedInCurrentSend.removeAll()
  }
}

extension RPNoteCloudSyncEngineTests {
  func testOversizedDeletionGroupDoesNotLeakOrSplitAttachmentOperations() async throws {
    let id = UUID()
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let record = CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: zone)
    let candidate = RPNoteCloudLocalChange.tombstone(
      id: id, deletedAt: .distantPast, revision: "remove", systemFields: nil)
    let adapter = RecordingCloudAdapter(localChanges: [candidate])
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    var baselines: [String: RPNoteCloudAttachmentBaseline] = [:]
    for _ in 0..<RPNoteCloudSyncEngine.maximumRecordsPerBatch {
      let key = RPNoteCloudAttachmentPlan.recordName(noteID: id, attachmentID: UUID())
      baselines[key] = RPNoteCloudAttachmentBaseline(
        noteID: record.recordName, sha256: "old", systemFields: Data())
    }
    await engine.configureForTests(driver: nil, baselines: baselines)
    let state = FakeSyncEngineState()
    let batch = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record)], state: state)
    XCTAssertNil(batch)
    XCTAssertEqual(state.removedZoneChanges, [.saveRecord(record)])
    let errors = await engine.noteErrors()
    XCTAssertNotNil(errors[id])
    let outstanding = await engine.inFlight.count
    XCTAssertEqual(outstanding, 0)
  }

  func testEmptyAdapterDropsAStaleQueuedRecordWithoutPreparingASave() async throws {
    let id = UUID()
    let adapter = EmptyCloudAdapter()
    let missing = try await adapter.localChange(id: id)
    XCTAssertNil(missing)
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let record = CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: zone)
    let state = FakeSyncEngineState()
    let batch = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record)], state: state)
    XCTAssertNil(batch)
    XCTAssertEqual(state.removedZoneChanges, [.saveRecord(record)])
  }

  func testChangeListingFailurePreservesPendingSaveForRetry() async throws {
    let id = UUID()
    let adapter = RecordingCloudAdapter(localChanges: [
      .tombstone(id: id, deletedAt: .distantPast, revision: "r", systemFields: nil)
    ])
    await adapter.failListingOnce()
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let record = CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: zone)
    let state = FakeSyncEngineState()
    let batch = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record)], state: state)
    XCTAssertNil(batch)
    XCTAssertTrue(state.removedZoneChanges.isEmpty)
    guard case .failed = await engine.currentStatus() else {
      return XCTFail("A read failure must not be treated as an empty change list.")
    }
    let retry = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record)], state: state)
    XCTAssertEqual(retry?.recordsToSave.map(\.recordID), [record])
    try await engine.setEnabled(false)
  }

  func testReadFailureDoesNotStrandEarlierPreparedSave() async throws {
    let ids = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
    let adapter = RecordingCloudAdapter(
      localChanges: ids.map {
        .tombstone(id: $0, deletedAt: .distantPast, revision: "r", systemFields: nil)
      })
    await adapter.failReadOnce(ids[1])
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let records = ids.map { CKRecord.ID(recordName: $0.uuidString.lowercased(), zoneID: zone) }
    let state = FakeSyncEngineState()
    let pending = records.map { CKSyncEngine.PendingRecordZoneChange.saveRecord($0) }
    let batch = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: pending, state: state)
    XCTAssertEqual(batch?.recordsToSave.map(\.recordID), [records[0]])
    XCTAssertTrue(state.removedZoneChanges.isEmpty)
    let errors = await engine.noteErrors()
    XCTAssertNotNil(errors[ids[1]])
    let duplicate = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: pending, state: state)
    XCTAssertNil(duplicate)
    await engine.simulateNextSendCycle()
    let retry = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: pending, state: state)
    XCTAssertEqual(retry?.recordsToSave.map(\.recordID), [records[1]])
    let remainingErrors = await engine.noteErrors()
    XCTAssertTrue(remainingErrors.isEmpty)
    try await engine.setEnabled(false)
    let outstanding = await engine.inFlight.count
    XCTAssertEqual(outstanding, 0)
  }

  func testBatchesOnlyPendingSavesInScopeAndNeverResendsInflightRecords() async throws {
    let id = UUID()
    let otherID = UUID()
    let staleID = UUID()
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let foreign = CKRecordZone.ID(zoneName: "other", ownerName: CKCurrentUserDefaultName)
    let record = CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: zone)
    let other = CKRecord.ID(recordName: otherID.uuidString.lowercased(), zoneID: zone)
    let stale = CKRecord.ID(recordName: staleID.uuidString.lowercased(), zoneID: zone)
    let foreignRecord = CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: foreign)
    let changes: [RPNoteCloudLocalChange] = [id, otherID].map {
      .tombstone(id: $0, deletedAt: .distantPast, revision: "revision", systemFields: nil)
    }
    let engine = RPNoteCloudSyncEngine(
      adapter: RecordingCloudAdapter(localChanges: changes), isEnabled: true)
    let state = FakeSyncEngineState()
    let pending: [CKSyncEngine.PendingRecordZoneChange] = [
      .saveRecord(record), .saveRecord(stale), .saveRecord(other), .deleteRecord(record),
      .saveRecord(foreignRecord),
    ]
    let scope = CKSyncEngine.SendChangesOptions.Scope.recordIDs([record, stale])
    let first = await engine.makeRecordZoneChangeBatch(
      scope: scope, pendingChanges: pending, state: state)
    let batch = try XCTUnwrap(first)
    XCTAssertTrue(batch.atomicByZone)
    XCTAssertEqual(batch.recordsToSave.map(\.recordID), [record])
    XCTAssertTrue(batch.recordIDsToDelete.isEmpty)
    XCTAssertEqual(state.removedZoneChanges, [.saveRecord(stale)])
    let second = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record), .saveRecord(other)], state: state)
    XCTAssertEqual(second?.recordsToSave.map(\.recordID), [other])
    let final = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record), .saveRecord(other), .deleteRecord(stale)],
      state: state)
    XCTAssertNil(final)
    let foreignOnly = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(foreignRecord)], state: state)
    XCTAssertNil(foreignOnly)
  }
}

extension RPNoteCloudSyncEngineTests {
  func testBatchKeepsInvalidSystemFieldsLocalAndDefersRecordsOverBudget() async throws {
    let limit = RPNoteCloudSyncEngine.maximumRecordsPerBatch / 2
    let ids = (0..<(limit + 2)).map { _ in UUID() }.sorted { $0.uuidString < $1.uuidString }
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let records = ids.map { CKRecord.ID(recordName: $0.uuidString.lowercased(), zoneID: zone) }
    let pending = records.map { CKSyncEngine.PendingRecordZoneChange.saveRecord($0) }
    let changes: [RPNoteCloudLocalChange] = ids.map {
      .tombstone(
        id: $0, deletedAt: .distantPast, revision: "local",
        systemFields: $0 == ids[0] ? Data([0xff]) : nil)
    }
    let engine = RPNoteCloudSyncEngine(
      adapter: RecordingCloudAdapter(localChanges: changes), isEnabled: true)
    await engine.splitBatchLimitsIfNeeded()
    let state = FakeSyncEngineState()
    let first = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: pending, state: state)
    XCTAssertEqual(first?.recordsToSave.map(\.recordID), Array(records[1...limit]))
    let errors = await engine.noteErrors()
    XCTAssertEqual(Set(errors.keys), [ids[0]])
    XCTAssertEqual(state.removedZoneChanges, [.saveRecord(records[0])])
    let second = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: pending, state: state)
    XCTAssertEqual(second?.recordsToSave.map(\.recordID), Array(records.suffix(1)))
    XCTAssertEqual(state.removedZoneChanges.count, 1)
  }
}

extension RPNoteCloudSyncEngineTests {
  func testDisablingDuringAssetPreparationDiscardsBatchAndRemovesStagedFiles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let note = RPNote(
      id: UUID(), title: "Paused", tags: [], createdAt: .now, updatedAt: .now,
      markdown: "Body", attachments: [])
    let adapter = RecordingCloudAdapter(
      localChanges: [.upsert(note: note, revision: "rev", systemFields: nil)], assetDirectory: root)
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    await adapter.beforeNextStage { try? await engine.setEnabled(false) }
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let record = CKRecord.ID(recordName: note.id.uuidString.lowercased(), zoneID: zone)
    let batch = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record)], state: FakeSyncEngineState())
    XCTAssertNil(batch)
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
  }

  func testBatchStagesNoteAndAttachmentTogetherAndDisableReleasesBothAssets() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let attachment = RPNoteAttachment(
      id: UUID(), fileName: "note.txt", mimeType: "text/plain", data: Data("fixture".utf8))
    let note = RPNote(
      id: UUID(), title: "Field notes", tags: [], createdAt: .now, updatedAt: .now,
      markdown: "Body", attachments: [attachment])
    let adapter = RecordingCloudAdapter(
      localChanges: [.upsert(note: note, revision: "rev", systemFields: nil)], assetDirectory: root)
    let engine = RPNoteCloudSyncEngine(adapter: adapter, isEnabled: true)
    let zone = CKRecordZone.ID(
      zoneName: RPNoteCloudSyncEngine.zoneName, ownerName: CKCurrentUserDefaultName)
    let record = CKRecord.ID(recordName: note.id.uuidString.lowercased(), zoneID: zone)
    let first = await engine.makeRecordZoneChangeBatch(
      scope: .all, pendingChanges: [.saveRecord(record)], state: FakeSyncEngineState())
    let errors = await engine.noteErrors()
    let batch = try XCTUnwrap(first, String(describing: errors))
    XCTAssertTrue(batch.atomicByZone)
    XCTAssertEqual(batch.recordsToSave.count, 2)
    let body = try XCTUnwrap(batch.recordsToSave.first { $0.recordID == record })
    let payload = try XCTUnwrap((body["payload"] as? CKAsset)?.fileURL)
    let attachmentRecord = try XCTUnwrap(
      batch.recordsToSave.first { $0.recordType == RPNoteCloudRecordCodec.attachmentRecordType })
    let file = try XCTUnwrap((attachmentRecord["data"] as? CKAsset)?.fileURL)
    XCTAssertEqual(try Data(contentsOf: file), attachment.data)
    XCTAssertEqual(
      try RPNoteCloudPayload.decode(Data(contentsOf: payload)).note.markdown, note.markdown)
    try await engine.setEnabled(false)
    let cleaned = await adapter.finishedAssetURLs
    XCTAssertEqual(Set(cleaned), [file, payload])
  }
}
