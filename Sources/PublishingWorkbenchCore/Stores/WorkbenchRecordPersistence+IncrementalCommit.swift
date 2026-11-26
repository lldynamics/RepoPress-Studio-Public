import Darwin
import Foundation

extension WorkbenchPersistence {
  struct ReusablePrimaryStore {
    let manifest: WorkbenchRecordManifest
    let directory: URL
    let database: WorkbenchRecordDatabase
    let records: [WorkbenchStorageRecord]
    let digests: Set<String>
    let revision: Int
    let verifiedPrimaryDigests: Set<String>
    let retiredDocuments: [String: Data]
  }

  func probeReusablePrimary(
    manifest: WorkbenchRecordManifest,
    payload: WorkbenchRecordPayload
  ) throws -> ReusablePrimaryStore? {
    guard !manifest.recovery,
      manifest.directoryName == recordStoreDirectoryURL.lastPathComponent
    else { return nil }
    do {
      let directory = try checkedRecordDirectory(for: manifest.storeID, create: false)
      let databaseURL = directory.appendingPathComponent("records.sqlite")
      let documentsURL = directory.appendingPathComponent("Documents")
      try rejectStorageSymlink(databaseURL)
      try rejectStorageSymlink(documentsURL)
      guard try storagePathExists(databaseURL) else { return nil }
      let readOnlyDatabase = try WorkbenchRecordDatabase(url: databaseURL, readOnly: true)
      let records = try readOnlyDatabase.records()
      try WorkbenchRecordPayload.validateRecordStructure(records)
      let revision = try readOnlyDatabase.revision
      let digests = try WorkbenchRecordPayload.documentDigests(in: records)
      var verifiedPrimaryDigests = Set<String>()
      var retiredDocuments: [String: Data] = [:]
      for digest in digests {
        let url = documentsURL.appendingPathComponent(digest + ".md")
        try rejectStorageSymlink(url)
        if let payloadData = payload.documents[digest] {
          let existing = try BoundedFileReader.data(
            at: url, maximumByteCount: max(1, payloadData.count))
          guard existing == payloadData else { return nil }
          verifiedPrimaryDigests.insert(digest)
        } else {
          let existing = try BoundedFileReader.data(
            at: url, maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
          guard WorkbenchRecordPayload.digest(existing) == digest else { return nil }
          retiredDocuments[digest] = existing
        }
      }
      let database = try WorkbenchRecordDatabase(url: databaseURL, create: false)
      return ReusablePrimaryStore(
        manifest: manifest, directory: directory, database: database, records: records,
        digests: digests, revision: revision, verifiedPrimaryDigests: verifiedPrimaryDigests,
        retiredDocuments: retiredDocuments)
    } catch WorkbenchRecordStorageError.unsupportedVersion(let message) {
      throw WorkbenchRecordStorageError.unsupportedVersion(message)
    } catch {
      return nil
    }
  }

  func commitReusableRecordsUnlocked(
    _ payload: WorkbenchRecordPayload,
    reusable: ReusablePrimaryStore,
    checkpoint: (WorkbenchRecordCommitCheckpoint) throws -> Void
  ) throws -> WorkbenchPersistenceSaveResult {
    let directory = reusable.directory
    let documentsDirectory = directory.appendingPathComponent("Documents")
    let unverifiedDocuments = payload.documents.filter {
      !reusable.verifiedPrimaryDigests.contains($0.key)
    }
    if !unverifiedDocuments.isEmpty {
      try writeDocumentObjects(unverifiedDocuments, under: documentsDirectory)
    }
    try checkpoint(.documentsWritten)

    var backupWarning: String?
    do {
      let recoveryDocuments = directory.appendingPathComponent("RecoveryDocuments")
      try rejectStorageSymlink(recoveryDocuments)
      if !FileManager.default.fileExists(atPath: recoveryDocuments.path) {
        try FileManager.default.createDirectory(
          at: recoveryDocuments, withIntermediateDirectories: true)
      }
      for digest in reusable.digests {
        guard let data = reusable.retiredDocuments[digest] ?? payload.documents[digest] else {
          throw WorkbenchRecordStorageError.invalidData("文章正文缺失：\(digest)")
        }
        let targetURL = recoveryDocuments.appendingPathComponent(digest + ".md")
        if try hasMatchingRegularFile(at: targetURL, expectedData: data) { continue }
        try writeDocumentObject(
          digest: digest, data: data, under: recoveryDocuments, overwriteCorrupt: true)
      }
      try installDatabaseBackup(
        reusable.database, expectedRevision: reusable.revision,
        expectedRecordCount: reusable.records.count, in: directory)
    } catch {
      backupWarning = error.localizedDescription
    }

    try checkpoint(.beforeDatabaseCommit)
    let changed = try reusable.database.replace(
      with: payload.records, existingRecords: reusable.records)
    try checkpoint(.databaseCommitted)
    let expectedRevision = reusable.revision + (changed > 0 ? 1 : 0)
    guard try reusable.database.revision == expectedRevision else {
      throw WorkbenchRecordStorageError.invalidData("文档数据库提交校验失败。")
    }
    try checkpoint(.beforeManifestInstall)
    if backupWarning == nil {
      do {
        try writeRecoveryManifestIfNeeded(for: reusable.manifest)
      } catch { backupWarning = error.localizedDescription }
    }
    if backupWarning == nil {
      pruneUnreferencedDocumentObjects(
        in: directory, retainedPrimary: Set(payload.documents.keys),
        retainedRecovery: reusable.digests)
    }
    return backupWarning.map { .savedWithoutBackup($0) } ?? .saved
  }

  func writeRecoveryManifestIfNeeded(for manifest: WorkbenchRecordManifest) throws {
    let recoveryManifest = WorkbenchRecordManifest(
      storeID: manifest.storeID, directoryName: manifest.directoryName, recovery: true)
    let encoded = try JSONEncoder().encode(recoveryManifest)
    if try storagePathExists(lastKnownGoodURL) {
      do {
        let current = try BoundedFileReader.data(
          at: lastKnownGoodURL, maximumByteCount: max(1, encoded.count))
        if current == encoded { return }
      } catch {
        // Re-write a damaged or oversized recovery manifest below.
      }
    }
    try writeStorageData(encoded, to: lastKnownGoodURL)
  }

  private func hasMatchingRegularFile(at url: URL, expectedData: Data) throws -> Bool {
    var info = stat()
    guard Darwin.lstat(url.path, &info) == 0 else {
      guard errno == ENOENT else { throw storagePOSIXError() }
      return false
    }
    guard (info.st_mode & S_IFMT) != S_IFLNK else {
      throw WorkbenchRecordStorageError.invalidData("工作台存储文件不能是符号链接：\(url.lastPathComponent)")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size == Int64(expectedData.count) else {
      return false
    }
    let existing = try BoundedFileReader.data(at: url, maximumByteCount: max(1, expectedData.count))
    return existing == expectedData
  }
}
