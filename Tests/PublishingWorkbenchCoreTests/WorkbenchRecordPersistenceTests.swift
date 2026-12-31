import Foundation
import SQLite3
import XCTest

@testable import PublishingWorkbenchCore

final class WorkbenchRecordPersistenceTests: XCTestCase {
  func testLegacyJSONMigratesAndKeepsMigrationSource() throws {
    let (root, persistence, snapshot) = try fixture(
      title: "legacy", body: "正文", withConversation: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let legacyData = try JSONEncoder.workbench.encode(snapshot)
    try legacyData.write(to: persistence.fileURL)
    try legacyData.write(to: persistence.lastKnownGoodURL)

    _ = try persistence.load()
    XCTAssertEqual(try persistence.save(snapshot), .saved)
    XCTAssertEqual(try persistence.load(), try normalized(snapshot))
    let migration = persistence.recordStoreDirectoryURL
      .appendingPathComponent(try manifestStoreID(from: persistence.fileURL))
      .appendingPathComponent("MigrationSource")
    XCTAssertEqual(
      try Data(contentsOf: migration.appendingPathComponent("workbench.json")), legacyData)
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: migration.appendingPathComponent(persistence.lastKnownGoodURL.lastPathComponent)
          .path))
  }

  func testBodyIsMarkdownAndUnchangedRowsAreNotRewritten() throws {
    let (root, persistence, snapshot) = try fixture(title: "body", body: "秘密正文")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(snapshot), .saved)
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let directory = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString)
    let recordsURL = directory.appendingPathComponent("records.sqlite")
    let rows = try WorkbenchRecordDatabase(url: recordsURL).records()
    let draftRow = try XCTUnwrap(rows.first { $0.collection == "drafts" })
    XCTAssertFalse(String(decoding: draftRow.data, as: UTF8.self).contains("秘密正文"))
    let document = directory.appendingPathComponent("Documents").appendingPathComponent(
      WorkbenchRecordPayload.digest(Data("秘密正文".utf8)) + ".md")
    XCTAssertEqual(try Data(contentsOf: document), Data("秘密正文".utf8))
    let database = try WorkbenchRecordDatabase(url: recordsURL)
    let payload = try WorkbenchRecordPayload(snapshot: snapshot)
    XCTAssertEqual(try database.replace(with: payload.records), 0)
  }

  func testEmptyMarkdownCanBeReusedAcrossSavesAndIndependentRecovery() throws {
    let (root, persistence, first) = try fixture(title: "empty", body: "")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(first), .saved)
    XCTAssertEqual(try persistence.save(first), .saved)

    var changedMetadata = first
    changedMetadata.drafts[0].title = "still-empty"
    XCTAssertEqual(try persistence.save(changedMetadata), .saved)
    XCTAssertEqual(try persistence.loadPrimarySnapshot(), try normalized(changedMetadata))

    let generation = persistence.recordStoreDirectoryURL.appendingPathComponent(
      try manifestStoreID(from: persistence.fileURL))
    let emptyObjectName = WorkbenchRecordPayload.digest(Data()) + ".md"
    for directory in ["Documents", "RecoveryDocuments"] {
      let object = generation.appendingPathComponent(directory).appendingPathComponent(
        emptyObjectName)
      XCTAssertEqual(try Data(contentsOf: object), Data())
    }

    // A one-byte replacement must still fail the content-address check.
    let primaryObject = generation.appendingPathComponent("Documents").appendingPathComponent(
      emptyObjectName)
    try Data([0x78]).write(to: primaryObject)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
    let recovery = try persistence.loadWithRecovery()
    XCTAssertEqual(recovery.snapshot, try normalized(first))
    XCTAssertNotNil(recovery.recoveryMessage)
  }

  func testDamagedPrimaryRecoversPreviousGenerationAndDocuments() throws {
    let (root, persistence, first) = try fixture(title: "first", body: "第一代")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(first), .saved)
    var second = first
    second.drafts[0].title = "second"
    second.drafts[0].bodyMarkdown = "第二代"
    XCTAssertEqual(try persistence.save(second), .saved)
    try Data("damaged".utf8).write(to: persistence.fileURL)
    let result = try persistence.loadWithRecovery()
    XCTAssertEqual(result.snapshot, try normalized(first))
    XCTAssertTrue(result.recoveryMessage?.contains("恢复") == true)
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.lastKnownGoodURL))
    XCTAssertTrue(manifest.recovery)
    let recoveryDocument = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString
    ).appendingPathComponent("RecoveryDocuments")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: recoveryDocument.appendingPathComponent(
          WorkbenchRecordPayload.digest(Data("第一代".utf8)) + ".md"
        ).path))
  }

  func testFailureBeforeManifestInstallLeavesLegacyReadable() throws {
    let (root, persistence, snapshot) = try fixture(title: "legacy", body: "old")
    defer { try? FileManager.default.removeItem(at: root) }
    try JSONEncoder.workbench.encode(snapshot).write(to: persistence.fileURL)
    _ = try persistence.load()
    var reachedCheckpoint = false
    XCTAssertThrowsError(
      try persistence.commitRecords(
        try WorkbenchRecordPayload(snapshot: snapshot), retiredArchives: []
      ) { checkpoint in
        if case .beforeManifestInstall = checkpoint {
          reachedCheckpoint = true
          throw TestFailure.injected
        }
      })
    XCTAssertTrue(reachedCheckpoint, "注入点必须实际到达")
    XCTAssertTrue(
      try FileManager.default.contentsOfDirectory(
        atPath: persistence.recordStoreDirectoryURL.path
      ).isEmpty)
    XCTAssertEqual(
      try JSONDecoder.workbench.decode(
        WorkbenchSnapshot.self, from: Data(contentsOf: persistence.fileURL)),
      try normalized(snapshot))
  }

  func testRecoveryCopiesReferencedRecordsRefusesLinksAndRetiresOnlyVerifiedArchive() throws {
    let (root, persistence, snapshot) = try fixture(title: "archive", body: "retained")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(snapshot), .saved)
    let store = persistence.recordStoreDirectoryURL
    let id = try manifestStoreID(from: persistence.fileURL)
    let active = store.appendingPathComponent(id)
    let other = store.appendingPathComponent(UUID().uuidString)
    let manager = FileManager.default
    try manager.createDirectory(at: other, withIntermediateDirectories: false)
    let outside = other.appendingPathComponent("unreferenced")
    try Data("keep".utf8).write(to: outside)
    let link = active.appendingPathComponent("Documents/link")
    try manager.createSymbolicLink(at: link, withDestinationURL: outside)
    let target = root.appendingPathComponent("export")
    XCTAssertThrowsError(try persistence.exportRecoveryFiles(to: target))
    try manager.removeItem(at: link)
    XCTAssertThrowsError(try persistence.exportRecoveryFiles(to: active))
    let result = try persistence.exportRecoveryFiles(to: target)
    let copy = result.appendingPathComponent(store.lastPathComponent)
    XCTAssertEqual(try manager.contentsOfDirectory(atPath: copy.path), [id])
    XCTAssertEqual(
      try persistence.loadStoredSnapshot(at: result.appendingPathComponent("workbench.json")),
      try normalized(snapshot))
    XCTAssertTrue(manager.fileExists(atPath: active.path))

    let replacement = root.appendingPathComponent("replacement.json")
    try JSONEncoder.workbench.encode(snapshot).write(to: replacement)
    let archive = try persistence.installRecoverySnapshot(from: replacement)
    XCTAssertFalse(manager.fileExists(atPath: active.path))
    XCTAssertEqual(
      try persistence.loadStoredSnapshot(at: archive.appendingPathComponent("workbench.json")),
      try normalized(snapshot))
    XCTAssertEqual(try Data(contentsOf: outside), Data("keep".utf8))
  }

  func testSavingAfterPrimaryDocumentDamageUsesFreshGenerationAndKeepsEvidence() throws {
    let (root, persistence, first) = try fixture(title: "first", body: "recovery body")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(first)
    var second = first
    second.drafts[0].bodyMarkdown = "primary body"
    _ = try persistence.save(second)
    let oldStoreID = try manifestStoreID(from: persistence.fileURL)
    let damagedDocument = persistence.recordStoreDirectoryURL.appendingPathComponent(oldStoreID)
      .appendingPathComponent("Documents")
      .appendingPathComponent(WorkbenchRecordPayload.digest(Data("primary body".utf8)) + ".md")
    let evidence = Data("corrupt original bytes".utf8)
    try evidence.write(to: damagedDocument)
    let recovery = try persistence.loadWithRecovery()
    XCTAssertEqual(recovery.snapshot, try normalized(first))
    XCTAssertNotNil(recovery.recoveryMessage)

    var restored = first
    restored.drafts[0].bodyMarkdown = "newly saved body"
    XCTAssertEqual(try persistence.save(restored), .saved)
    XCTAssertNotEqual(try manifestStoreID(from: persistence.fileURL), oldStoreID)
    XCTAssertEqual(try persistence.loadPrimarySnapshot(), try normalized(restored))
    XCTAssertEqual(try Data(contentsOf: damagedDocument), evidence)
    XCTAssertEqual(
      try persistence.loadStoredSnapshot(at: persistence.lastKnownGoodURL), try normalized(first))
  }

  func testDatabaseCommittedFailureStillReopensCompleteNewData() throws {
    let (root, persistence, first) = try fixture(title: "first", body: "one")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(first), .saved)
    var second = first
    second.drafts[0].title = "new"
    let payload = try WorkbenchRecordPayload(snapshot: second)
    _ = try persistence.load()
    XCTAssertThrowsError(
      try persistence.commitRecords(payload, retiredArchives: []) { checkpoint in
        if case .databaseCommitted = checkpoint { throw TestFailure.injected }
      })
    XCTAssertEqual(try persistence.loadPrimarySnapshot(), try normalized(second))
  }

  func testMissingOrCorruptMarkdownIsRejected() throws {
    let (root, persistence, snapshot) = try fixture(title: "body", body: "required")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(snapshot)
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let dir = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString
    ).appendingPathComponent("Documents")
    let doc = dir.appendingPathComponent(
      WorkbenchRecordPayload.digest(Data("required".utf8)) + ".md")
    try Data("wrong".utf8).write(to: doc)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
    try FileManager.default.removeItem(at: doc)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
  }

  func testDifferentFileURLsInSameDirectoryDoNotMixStores() throws {
    let root = try makeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let a = WorkbenchPersistence(fileURL: root.appendingPathComponent("a.json"))
    let b = WorkbenchPersistence(fileURL: root.appendingPathComponent("b.json"))
    let (_, _, first) = try fixture(title: "A", body: "a", root: root)
    var second = first
    second.drafts[0].title = "B"
    _ = try a.save(first)
    _ = try b.save(second)
    XCTAssertEqual(try a.load()?.drafts[0].title, "A")
    XCTAssertEqual(try b.load()?.drafts[0].title, "B")
  }

  func testBadAndSymlinkManifestOrObjectIsRejected() throws {
    let (root, initialPersistence, snapshot) = try fixture(title: "safe", body: "safe")
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("{}".utf8).write(to: initialPersistence.fileURL)
    XCTAssertThrowsError(try initialPersistence.loadPrimarySnapshot())
    try FileManager.default.removeItem(at: initialPersistence.fileURL)
    let persistence = WorkbenchPersistence(fileURL: initialPersistence.fileURL)
    _ = try persistence.save(snapshot)
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let doc = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString
    ).appendingPathComponent("Documents").appendingPathComponent(
      WorkbenchRecordPayload.digest(Data("safe".utf8)) + ".md")
    try FileManager.default.removeItem(at: doc)
    try FileManager.default.createSymbolicLink(at: doc, withDestinationURL: persistence.fileURL)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
  }

  func testThreeGenerationsRetainCurrentAndRecoveryDocumentsAndCollectOrphans() throws {
    let (root, persistence, first) = try fixture(title: "first", body: "第一代")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(first)
    var second = first
    second.drafts[0].bodyMarkdown = "第二代"
    _ = try persistence.save(second)
    var third = second
    third.drafts[0].bodyMarkdown = "第三代"
    _ = try persistence.save(third)

    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let directory = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString)
    let temporaryBackups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasPrefix(".recovery-") && $0.hasSuffix(".sqlite") }
    XCTAssertTrue(temporaryBackups.isEmpty)
    let current = directory.appendingPathComponent("Documents")
    let recovery = directory.appendingPathComponent("RecoveryDocuments")
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: current.appendingPathComponent(
          WorkbenchRecordPayload.digest(Data("第三代".utf8)) + ".md"
        ).path))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: recovery.appendingPathComponent(
          WorkbenchRecordPayload.digest(Data("第二代".utf8)) + ".md"
        ).path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: current.appendingPathComponent(
          WorkbenchRecordPayload.digest(Data("第一代".utf8)) + ".md"
        ).path))
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: recovery.appendingPathComponent(
          WorkbenchRecordPayload.digest(Data("第一代".utf8)) + ".md"
        ).path))
    XCTAssertEqual(try persistence.loadPrimarySnapshot().drafts[0].bodyMarkdown, "第三代")
  }

  func testFutureRecordDatabaseVersionFailsClosedWithoutFallback() throws {
    let (root, persistence, snapshot) = try fixture(title: "future-db", body: "body")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(snapshot)
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let databaseURL = persistence.recordStoreDirectoryURL
      .appendingPathComponent(manifest.storeID.uuidString).appendingPathComponent("records.sqlite")
    let futureVersion = 3
    try executeSQLite("PRAGMA user_version = \(futureVersion);", at: databaseURL)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot()) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("应拒绝未来记录数据库版本，实际为：\(error)")
      }
    }
    XCTAssertThrowsError(try persistence.save(snapshot)) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("保存不得回退到新存储代，实际为：\(error)")
      }
    }
  }

  func testFutureManifestAndLegacySnapshotAreRejectedWithoutFallbackOrSave() throws {
    let (root, persistence, snapshot) = try fixture(title: "future", body: "body")
    defer { try? FileManager.default.removeItem(at: root) }
    let manifestData = try JSONEncoder().encode(
      WorkbenchRecordManifest(
        storeID: UUID(), directoryName: persistence.recordStoreDirectoryURL.lastPathComponent))
    var manifestObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
    manifestObject.removeValue(forKey: "storageVersion")
    try JSONSerialization.data(withJSONObject: manifestObject).write(to: persistence.fileURL)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot()) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("缺少 marker 版本字段时必须拒绝，实际为：\(error)")
      }
    }
    manifestObject["storage"] = "future-repopress"
    manifestObject["storageVersion"] = 1
    try JSONSerialization.data(withJSONObject: manifestObject).write(to: persistence.fileURL)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
    XCTAssertThrowsError(try persistence.save(snapshot)) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("Expected unsupported storage format, got \(error)")
      }
    }

    manifestObject["storage"] = WorkbenchRecordManifest.storageName
    manifestObject["storageVersion"] = 2
    let futureSchema = try JSONSerialization.data(withJSONObject: manifestObject)
    try futureSchema.write(to: persistence.fileURL)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
    XCTAssertThrowsError(try persistence.save(snapshot)) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("Expected unsupported schema version, got \(error)")
      }
    }

    var legacyObject = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder.workbench.encode(snapshot)) as? [String: Any])
    legacyObject["formatVersion"] = WorkbenchSnapshot.currentFormatVersion + 1
    let futureLegacy = try JSONSerialization.data(withJSONObject: legacyObject)
    try futureLegacy.write(to: persistence.fileURL)
    XCTAssertThrowsError(try persistence.loadPrimarySnapshot())
    XCTAssertThrowsError(try persistence.save(snapshot)) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("Expected unsupported legacy version, got \(error)")
      }
    }
    XCTAssertEqual(try Data(contentsOf: persistence.fileURL), futureLegacy)
  }

  func testStaleWriterCannotOverwriteAnotherInstancesCommit() throws {
    let (root, first, snapshot) = try fixture(title: "base", body: "base body")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try first.save(snapshot)
    let second = WorkbenchPersistence(fileURL: first.fileURL)
    var stale = try XCTUnwrap(second.load())
    var latest = snapshot
    latest.drafts[0].title = "first writer"
    _ = try first.save(latest)
    stale.drafts[0].bodyMarkdown = "second writer body"
    XCTAssertThrowsError(try second.save(stale))
    XCTAssertEqual(try first.load()?.drafts[0].title, "first writer")
    XCTAssertEqual(try first.load()?.drafts[0].bodyMarkdown, "base body")
  }

  func testNewInstanceCannotOverwriteWithoutLoadingExistingRecord() throws {
    let (root, persistence, snapshot) = try fixture(title: "loaded", body: "baseline")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(snapshot)
    let fresh = WorkbenchPersistence(fileURL: persistence.fileURL)
    var replacement = snapshot
    replacement.drafts[0].bodyMarkdown = "untrusted replacement"
    XCTAssertThrowsError(try fresh.save(replacement)) { error in
      guard case WorkbenchRecordStorageError.invalidData(let message) = error else {
        return XCTFail("未载入的实例不得覆盖已有记录，实际为：\(error)")
      }
      XCTAssertTrue(message.contains("载入"))
      XCTAssertFalse(message.contains("另一个写入者"))
    }
    XCTAssertEqual(try persistence.loadPrimarySnapshot().drafts[0].bodyMarkdown, "baseline")
  }

  func testSavedPrimaryRemovedRefusesSaveWithoutChangingRemainingState() throws {
    let (root, persistence, first) = try fixture(title: "removed", body: "保留")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(first)
    let stale = WorkbenchPersistence(fileURL: persistence.fileURL)
    _ = try stale.load()
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let recordsURL = persistence.recordStoreDirectoryURL
      .appendingPathComponent(manifest.storeID.uuidString)
      .appendingPathComponent("records.sqlite")
    let backupBefore = try Data(contentsOf: persistence.lastKnownGoodURL)
    let recordsBefore = try Data(contentsOf: recordsURL)
    try FileManager.default.removeItem(at: persistence.fileURL)

    var edit = first
    edit.drafts[0].title = "不应写入"
    XCTAssertThrowsError(try stale.save(edit)) { error in
      guard case WorkbenchRecordStorageError.invalidData(let message) = error else {
        return XCTFail("主文件删除后必须拒绝保存，实际为：\(error)")
      }
      XCTAssertTrue(message.contains("缺失"))
    }
    XCTAssertEqual(try Data(contentsOf: persistence.lastKnownGoodURL), backupBefore)
    XCTAssertEqual(try Data(contentsOf: recordsURL), recordsBefore)
  }

  func testCorruptOrMissingDatabaseRefusesSaveWithNeutralDiagnostic() throws {
    do {
      let (root, persistence, first) = try fixture(title: "corrupt", body: "正文")
      defer { try? FileManager.default.removeItem(at: root) }
      _ = try persistence.save(first)
      _ = try persistence.load()
      try Data("corrupt".utf8).write(to: persistence.fileURL)
      XCTAssertThrowsError(try persistence.save(first)) { error in
        guard case WorkbenchRecordStorageError.invalidData(let message) = error else {
          return XCTFail("损坏主文件后必须拒绝保存，实际为：\(error)")
        }
        XCTAssertFalse(message.contains("另一个写入者"))
        XCTAssertTrue(message.contains("状态") || message.contains("确认"))
      }
    }

    do {
      let (root, persistence, first) = try fixture(title: "missing-db", body: "正文")
      defer { try? FileManager.default.removeItem(at: root) }
      _ = try persistence.save(first)
      _ = try persistence.load()
      let manifest = try JSONDecoder().decode(
        WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
      let databaseURL = persistence.recordStoreDirectoryURL
        .appendingPathComponent(manifest.storeID.uuidString)
        .appendingPathComponent("records.sqlite")
      try FileManager.default.removeItem(at: databaseURL)
      XCTAssertThrowsError(try persistence.save(first)) { error in
        guard case WorkbenchRecordStorageError.invalidData(let message) = error else {
          return XCTFail("数据库缺失后必须拒绝保存，实际为：\(error)")
        }
        XCTAssertFalse(message.contains("另一个写入者"))
        XCTAssertTrue(message.contains("状态") || message.contains("确认"))
      }
    }
  }

  func testObservedMissingBaselineCannotOverwriteCompetingCreation() throws {
    let (root, first, snapshot) = try fixture(title: "created", body: "winner")
    defer { try? FileManager.default.removeItem(at: root) }
    let stale = WorkbenchPersistence(fileURL: first.fileURL)
    XCTAssertNil(try stale.load())
    _ = try first.save(snapshot)
    let before = try Data(contentsOf: first.fileURL)
    var edit = snapshot
    edit.drafts[0].bodyMarkdown = "stale"
    XCTAssertThrowsError(try stale.save(edit))
    XCTAssertEqual(try Data(contentsOf: first.fileURL), before)
    XCTAssertEqual(try first.loadPrimarySnapshot().drafts[0].bodyMarkdown, "winner")
  }

  func testUnreadablePrimaryIsNotReportedAsMissing() throws {
    let (root, persistence, snapshot) = try fixture(title: "permissions", body: "preserved")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(snapshot)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0], ofItemAtPath: persistence.fileURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: persistence.fileURL.path)
    }
    XCTAssertThrowsError(try persistence.save(snapshot)) { error in
      XCTAssertFalse(error.localizedDescription.contains("缺失"))
      XCTAssertFalse(error.localizedDescription.contains("另一个写入者"))
    }
  }

  func testRecoveryLoadBaselineStillRejectsStaleWriterAfterAnotherRecoveryInstall() throws {
    let (root, persistence, first) = try fixture(title: "recovery-cas", body: "第一代")
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try persistence.save(first)
    let stale = WorkbenchPersistence(fileURL: persistence.fileURL)
    _ = try stale.load()
    try Data("damaged-primary".utf8).write(to: persistence.fileURL)
    let recovered = try stale.loadWithRecovery()
    XCTAssertEqual(recovered.snapshot, try normalized(first))

    let repairingWriter = WorkbenchPersistence(fileURL: persistence.fileURL)
    _ = try repairingWriter.loadWithRecovery()
    var repaired = first
    repaired.drafts[0].bodyMarkdown = "修复后的新一代"
    _ = try repairingWriter.save(repaired)

    var staleEdit = first
    staleEdit.drafts[0].bodyMarkdown = "过期写入"
    XCTAssertThrowsError(try stale.save(staleEdit)) { error in
      guard case WorkbenchRecordStorageError.invalidData(let message) = error else {
        return XCTFail("恢复读取后的旧 writer 必须遵守 CAS，实际为：\(error)")
      }
      XCTAssertFalse(message.contains("另一个写入者"))
      XCTAssertTrue(message.contains("状态") || message.contains("确认"))
    }
    XCTAssertEqual(try persistence.loadPrimarySnapshot().drafts[0].bodyMarkdown, "修复后的新一代")
  }

  private func fixture(
    title: String, body: String, withConversation: Bool = false, root: URL? = nil
  ) throws -> (URL, WorkbenchPersistence, WorkbenchSnapshot) {
    let resolvedRoot: URL
    if let root { resolvedRoot = root } else { resolvedRoot = try makeRoot() }
    let root = resolvedRoot
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      id: UUID(), siteProfileID: profile.id, title: title, slug: title, bodyMarkdown: body)
    let message = AIPublishingChatMessage(role: .user, content: "history")
    let conversation = AIConversation(
      scope: .general, title: "chat", messages: withConversation ? [message] : [])
    let release = ReleaseRecord(
      title: "发布历史", summary: "历史记录", siteProfileID: profile.id, draftID: draft.id)
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft], releaseRecords: [release],
      aiConversations: withConversation ? [conversation] : [])
    return (
      root, WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")), snapshot
    )
  }

  private func manifestStoreID(from fileURL: URL) throws -> String {
    try JSONDecoder().decode(WorkbenchRecordManifest.self, from: Data(contentsOf: fileURL)).storeID
      .uuidString
  }

  func testRecordStructureAndIncrementalCommitGuardBranches() throws {
    // 1. WorkbenchRecordPayload.validateRecordStructure: future formatVersion & unknown collection.
    let futureWorkspace = WorkbenchStorageRecord(
      collection: "workspace",
      id: "singleton",
      position: 0,
      data: Data("{\"formatVersion\":\(WorkbenchSnapshot.currentFormatVersion + 1)}".utf8)
    )
    XCTAssertThrowsError(
      try WorkbenchRecordPayload.validateRecordStructure([futureWorkspace])
    ) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("Expected unsupportedVersion, got \(error)")
      }
    }
    let validWorkspace = WorkbenchStorageRecord(
      collection: "workspace",
      id: "singleton",
      position: 0,
      data: Data("{\"formatVersion\":\(WorkbenchSnapshot.currentFormatVersion)}".utf8)
    )
    let unknownCollection = WorkbenchStorageRecord(
      collection: "unexpected_collection",
      id: "1",
      position: 0,
      data: Data("{}".utf8)
    )
    XCTAssertThrowsError(
      try WorkbenchRecordPayload.validateRecordStructure([validWorkspace, unknownCollection])
    ) { error in
      guard case WorkbenchRecordStorageError.invalidData = error else {
        return XCTFail("Expected invalidData, got \(error)")
      }
    }

    // 2. WorkbenchRecordPersistence: writeDocumentObject invalid digest, corrupt existing file,
    //    and installDatabaseBackup revision mismatch.
    let (root, persistence, snapshot) = try fixture(title: "guards", body: "原始正文内容")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(snapshot), .saved)
    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let storeDirectory = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString)
    let documentsURL = storeDirectory.appendingPathComponent("Documents")
    let bodyData = Data("原始正文内容".utf8)
    let validDigest = WorkbenchRecordPayload.digest(bodyData)

    XCTAssertThrowsError(
      try persistence.writeDocumentObject(digest: "bad-digest", data: bodyData, under: documentsURL)
    ) { error in
      guard case WorkbenchRecordStorageError.invalidData = error else {
        return XCTFail("Expected invalidData, got \(error)")
      }
    }
    let corruptDir = root.appendingPathComponent("corrupt-docs", isDirectory: true)
    try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
    try Data("tampered".utf8).write(to: corruptDir.appendingPathComponent(validDigest + ".md"))
    XCTAssertThrowsError(
      try persistence.writeDocumentObject(digest: validDigest, data: bodyData, under: corruptDir)
    ) { error in
      guard case WorkbenchRecordStorageError.invalidData = error else {
        return XCTFail("Expected invalidData, got \(error)")
      }
    }

    let recordsURL = storeDirectory.appendingPathComponent("records.sqlite")
    let database = try WorkbenchRecordDatabase(url: recordsURL)
    XCTAssertThrowsError(
      try persistence.installDatabaseBackup(
        database, expectedRevision: 9_999, expectedRecordCount: 0, in: corruptDir)
    ) { error in
      guard case WorkbenchRecordStorageError.invalidData = error else {
        return XCTFail("Expected invalidData, got \(error)")
      }
    }

    // 3. Incremental commit guards: RecoveryDocuments symlink -> savedWithoutBackup,
    //    missing retired digest -> savedWithoutBackup, stale revision -> invalidData,
    //    corrupt primary DB -> probe returns nil, future formatVersion -> probe rethrows unsupportedVersion.
    let recoveryDocs = storeDirectory.appendingPathComponent("RecoveryDocuments")
    try FileManager.default.createDirectory(at: recoveryDocs, withIntermediateDirectories: true)
    let symlinkURL = recoveryDocs.appendingPathComponent(validDigest + ".md")
    try? FileManager.default.removeItem(at: symlinkURL)
    try FileManager.default.createSymbolicLink(
      at: symlinkURL,
      withDestinationURL: documentsURL.appendingPathComponent(validDigest + ".md")
    )
    var updated = snapshot
    updated.drafts[0].title = "symlink-recovery-check"
    let symlinkResult = try persistence.save(updated)
    if case .savedWithoutBackup(let warning) = symlinkResult {
      XCTAssertTrue(warning.contains("符号链接"))
    } else {
      XCTFail("Expected savedWithoutBackup for symlink in RecoveryDocuments, got \(symlinkResult)")
    }
    try? FileManager.default.removeItem(at: symlinkURL)

    let payload = try WorkbenchRecordPayload(snapshot: updated)
    let reusableBase = try XCTUnwrap(
      try persistence.probeReusablePrimary(manifest: manifest, payload: payload))
    let missingDigestStore = WorkbenchPersistence.ReusablePrimaryStore(
      manifest: reusableBase.manifest, directory: reusableBase.directory,
      database: reusableBase.database, records: reusableBase.records,
      digests: [String(repeating: "a", count: 64)], revision: reusableBase.revision,
      verifiedPrimaryDigests: reusableBase.verifiedPrimaryDigests, retiredDocuments: [:]
    )
    let missingDigestResult = try persistence.commitReusableRecordsUnlocked(
      payload, reusable: missingDigestStore, checkpoint: { _ in })
    if case .savedWithoutBackup(let warning) = missingDigestResult {
      XCTAssertTrue(warning.contains("文章正文缺失"))
    } else {
      XCTFail("Expected savedWithoutBackup for missing digest, got \(missingDigestResult)")
    }

    let staleRevisionStore = WorkbenchPersistence.ReusablePrimaryStore(
      manifest: reusableBase.manifest, directory: reusableBase.directory,
      database: reusableBase.database, records: reusableBase.records,
      digests: reusableBase.digests, revision: reusableBase.revision + 50,
      verifiedPrimaryDigests: reusableBase.verifiedPrimaryDigests,
      retiredDocuments: reusableBase.retiredDocuments
    )
    XCTAssertThrowsError(
      try persistence.commitReusableRecordsUnlocked(
        payload, reusable: staleRevisionStore, checkpoint: { _ in })
    ) { error in
      guard case WorkbenchRecordStorageError.invalidData = error else {
        return XCTFail("Expected invalidData on revision mismatch, got \(error)")
      }
    }

    // Future formatVersion in primary DB causes probeReusablePrimary to rethrow unsupportedVersion.
    let futureDB = try WorkbenchRecordDatabase(url: recordsURL)
    _ = try futureDB.replace(with: [futureWorkspace])
    XCTAssertThrowsError(
      try persistence.probeReusablePrimary(manifest: manifest, payload: payload)
    ) { error in
      guard case WorkbenchRecordStorageError.unsupportedVersion = error else {
        return XCTFail("Expected unsupportedVersion from probeReusablePrimary, got \(error)")
      }
    }

    // Corrupt primary DB causes probeReusablePrimary to return nil so save falls back cleanly.
    try Data("not-sqlite".utf8).write(to: recordsURL)
    XCTAssertNil(try persistence.probeReusablePrimary(manifest: manifest, payload: payload))
  }

  func testReadOnlyProbeAndRecoveryContentVerificationAndSidecarCleanup() throws {
    let (root, persistence, snapshot1) = try fixture(title: "v1", body: "Alpha-Body-1")
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(try persistence.save(snapshot1), .saved)

    let manifest = try JSONDecoder().decode(
      WorkbenchRecordManifest.self, from: Data(contentsOf: persistence.fileURL))
    let storeDirectory = persistence.recordStoreDirectoryURL.appendingPathComponent(
      manifest.storeID.uuidString)
    let primaryDBURL = storeDirectory.appendingPathComponent("records.sqlite")
    let recoveryDocuments = storeDirectory.appendingPathComponent("RecoveryDocuments")

    var snapshot2 = snapshot1
    snapshot2.drafts[0].bodyMarkdown = "Beta-Body-02"
    XCTAssertEqual(try persistence.save(snapshot2), .saved)

    // Pre-seed RecoveryDocuments/<digest2>.md with same byte count (12) but wrong content.
    let digest2 = WorkbenchRecordPayload.digest(Data("Beta-Body-02".utf8))
    let recoveryDoc2 = recoveryDocuments.appendingPathComponent(digest2 + ".md")
    try Data("CorruptSame!".utf8).write(to: recoveryDoc2)

    // Stale SQLite sidecars must be unlinked when installDatabaseBackup swaps recovery.sqlite.
    let staleWAL = storeDirectory.appendingPathComponent("recovery.sqlite-wal")
    let staleSHM = storeDirectory.appendingPathComponent("recovery.sqlite-shm")
    let staleJournal = storeDirectory.appendingPathComponent("recovery.sqlite-journal")
    try Data("stale".utf8).write(to: staleWAL)
    try Data("stale".utf8).write(to: staleSHM)
    try Data("stale".utf8).write(to: staleJournal)

    var snapshot3 = snapshot2
    snapshot3.drafts[0].bodyMarkdown = "Gamma-Body-3"
    XCTAssertEqual(try persistence.save(snapshot3), .saved)
    XCTAssertEqual(try Data(contentsOf: recoveryDoc2), Data("Beta-Body-02".utf8))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staleWAL.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staleSHM.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staleJournal.path))

    // Wrong-sized recovery object is also replaced instead of reused.
    let digest3 = WorkbenchRecordPayload.digest(Data("Gamma-Body-3".utf8))
    let recoveryDoc3 = recoveryDocuments.appendingPathComponent(digest3 + ".md")
    try Data("short".utf8).write(to: recoveryDoc3)
    var snapshot4 = snapshot3
    snapshot4.drafts[0].bodyMarkdown = "Delta-Body-4"
    XCTAssertEqual(try persistence.save(snapshot4), .saved)
    XCTAssertEqual(try Data(contentsOf: recoveryDoc3), Data("Gamma-Body-3".utf8))

    // Corrupt a primary document while DB file is read-only (0444): readOnly probe fails cleanly without RW open.
    let digest4 = WorkbenchRecordPayload.digest(Data("Delta-Body-4".utf8))
    let primaryDoc4 = storeDirectory.appendingPathComponent("Documents/\(digest4).md")
    try Data("CorruptedPrimary!".utf8).write(to: primaryDoc4)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o444], ofItemAtPath: primaryDBURL.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: primaryDBURL.path)
    }
    let payload1 = try WorkbenchRecordPayload(snapshot: snapshot1)
    XCTAssertNil(try persistence.probeReusablePrimary(manifest: manifest, payload: payload1))
  }

  private func normalized(_ snapshot: WorkbenchSnapshot) throws -> WorkbenchSnapshot {
    try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(snapshot))
  }

  private func executeSQLite(_ sql: String, at url: URL) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
      throw NSError(domain: "WorkbenchRecordPersistenceTests", code: 1)
    }
    defer { sqlite3_close(handle) }
    guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "WorkbenchRecordPersistenceTests", code: 2)
    }
  }

  private func makeRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      "record-persistence-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
  }
}

private enum TestFailure: Error { case injected }

final class WorkbenchCheckpointRebuildTests: XCTestCase {
  func testRepeatedDocumentCheckpointRebuildChargesEveryReference() throws {
    let measure = ProcessInfo.processInfo.environment["REPOPRESS_MEASURE_CHECKPOINT_REBUILD"] == "1"
    let body = String(repeating: "## 🌲/example/path\r\nabc\n", count: measure ? 1024 : 3)
    let profile = SiteProfile.defaultProfile
    let drafts = (0..<(measure ? 128 : 6)).map { index in
      ArticleDraft(
        id: UUID(), siteProfileID: profile.id, title: "Doc \(index)", slug: "doc-\(index)",
        bodyMarkdown: body)
    }
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: drafts, releaseRecords: [])
    let payload = try WorkbenchRecordPayload(snapshot: snapshot)
    XCTAssertEqual(payload.documents.count, 1)
    let budget = payload.records.reduce(0) { $0 + $1.data.count } + drafts.count * body.utf8.count
    let rows = Array(payload.records.reversed())
    var reads = 0
    let started = ContinuousClock.now
    let restored = try WorkbenchRecordPayload.snapshot(records: rows, maximumByteCount: budget) {
      digest in
      reads += 1
      return try XCTUnwrap(payload.documents[digest])
    }
    let elapsed = started.duration(to: .now)
    if measure {
      print(
        "Checkpoint rebuild drafts=\(drafts.count) bytes=\(budget) reads=\(reads) elapsed=\(elapsed)"
      )
    }
    XCTAssertEqual(reads, 1)
    let expected = try JSONDecoder.workbench.decode(
      WorkbenchSnapshot.self, from: JSONEncoder.workbench.encode(snapshot))
    XCTAssertEqual(restored, expected)
    XCTAssertThrowsError(
      try WorkbenchRecordPayload.snapshot(records: rows, maximumByteCount: budget - 1) {
        try XCTUnwrap(payload.documents[$0])
      }
    )
    XCTAssertThrowsError(
      try WorkbenchRecordPayload.snapshot(records: rows) { _ in Data("damaged".utf8) }
    )

    // A second reference to a validated digest must still reject a conflicting inline body.
    var invalid = rows
    let index = try XCTUnwrap(rows.firstIndex { $0.collection == "drafts" && $0.position == 1 })
    let row = rows[index]
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: row.data) as? [String: Any])
    object["bodyMarkdown"] = "conflicting"
    invalid[index] = WorkbenchStorageRecord(
      collection: row.collection, id: row.id, position: row.position,
      data: try JSONSerialization.data(withJSONObject: object))
    XCTAssertThrowsError(
      try WorkbenchRecordPayload.snapshot(records: invalid) { try XCTUnwrap(payload.documents[$0]) }
    )
  }
}
