import CryptoKit
import Darwin
import Foundation

struct WorkbenchRecordManifest: Codable, Equatable {
  static let storageName = "repopress-records"
  let storage: String
  let storageVersion: Int
  let storeID: UUID
  let recovery: Bool
  let directoryName: String

  init(storeID: UUID, directoryName: String, recovery: Bool = false) {
    storage = Self.storageName
    storageVersion = 1
    self.storeID = storeID
    self.directoryName = directoryName
    self.recovery = recovery
  }
}

enum WorkbenchRecordCommitCheckpoint: Sendable {
  case documentsWritten
  case beforeDatabaseCommit
  case databaseCommitted
  case beforeManifestInstall
}

extension WorkbenchPersistence {
  public var recordStoreDirectoryURL: URL {
    fileURL.deletingPathExtension().appendingPathExtension("store")
  }

  /// A portable snapshot used by exports and validation. This deliberately does
  /// not fall back to a recovery point: callers checking a completed save must
  /// prove the current primary state, not an older recoverable version.
  public func loadPrimarySnapshot() throws -> WorkbenchSnapshot {
    try withRecordFileLock { try loadStoredSnapshot(at: fileURL) }
  }

  func loadStoredSnapshot(at url: URL) throws -> WorkbenchSnapshot {
    let data = try BoundedFileReader.data(
      at: url, maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
    if let manifest = try recordManifest(from: data) {
      return try loadRecordSnapshot(manifest, parentDirectory: url.deletingLastPathComponent())
    }
    if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let version = object["formatVersion"] as? Int,
      version > WorkbenchSnapshot.currentFormatVersion
    {
      throw WorkbenchRecordStorageError.unsupportedVersion("工作台版本较新，请使用更新版本的应用打开。")
    }
    let snapshot = try JSONDecoder.workbench.decode(WorkbenchSnapshot.self, from: data)
    try WorkbenchSnapshotSemanticValidator.validate(snapshot)
    return snapshot
  }

  func recordManifest(from data: Data) throws -> WorkbenchRecordManifest? {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["storage"] != nil
    else { return nil }
    guard object["storage"] as? String == WorkbenchRecordManifest.storageName,
      object["storageVersion"] as? Int == 1
    else {
      throw WorkbenchRecordStorageError.unsupportedVersion("不支持的工作台存储格式。")
    }
    let manifest = try JSONDecoder().decode(WorkbenchRecordManifest.self, from: data)
    return manifest
  }

  /// Only the data-root migrator calls this on its private staged copy. Each
  /// slot is rewritten independently so its previous recovery version is kept.
  func replaceStagedRecordSnapshot(
    _ snapshot: WorkbenchSnapshot, manifest: WorkbenchRecordManifest, at markerURL: URL
  ) throws {
    _ = try loadStoredSnapshot(at: markerURL)
    let directory = markerURL.deletingLastPathComponent()
      .appendingPathComponent(manifest.directoryName)
      .appendingPathComponent(manifest.storeID.uuidString)
    let payload = try WorkbenchRecordPayload(snapshot: snapshot)
    try writeDocumentObjects(
      payload.documents,
      under: directory.appendingPathComponent(manifest.recovery ? "RecoveryDocuments" : "Documents")
    )
    let database = try WorkbenchRecordDatabase(
      url: directory.appendingPathComponent(
        manifest.recovery ? "recovery.sqlite" : "records.sqlite"))
    try database.replace(with: payload.records)
    _ = try loadStoredSnapshot(at: markerURL)
  }

  private func loadRecordSnapshot(
    _ manifest: WorkbenchRecordManifest, parentDirectory: URL? = nil
  ) throws -> WorkbenchSnapshot {
    guard manifest.directoryName.hasSuffix(".store"),
      manifest.directoryName != ".store",
      !manifest.directoryName.contains("/"), !manifest.directoryName.contains("\\"),
      !manifest.directoryName.contains("\0")
    else {
      throw WorkbenchRecordStorageError.invalidData("文档存储目录引用无效。")
    }
    let root = (parentDirectory ?? fileURL.deletingLastPathComponent())
      .appendingPathComponent(manifest.directoryName, isDirectory: true)
    try rejectStorageSymlink(root)
    let directory = root.appendingPathComponent(manifest.storeID.uuidString, isDirectory: true)
    try rejectStorageSymlink(directory)
    let databaseURL = directory.appendingPathComponent(
      manifest.recovery ? "recovery.sqlite" : "records.sqlite")
    try rejectStorageSymlink(databaseURL)
    let database = try WorkbenchRecordDatabase(url: databaseURL, readOnly: true)
    let documentsURL = directory.appendingPathComponent(
      manifest.recovery ? "RecoveryDocuments" : "Documents")
    try rejectStorageSymlink(documentsURL)
    return try WorkbenchRecordPayload.snapshot(records: database.records()) { digest in
      let url = documentsURL.appendingPathComponent(digest + ".md")
      try rejectStorageSymlink(url)
      return try BoundedFileReader.data(
        at: url, maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
    }
  }

  func commitRecords(
    _ payload: WorkbenchRecordPayload,
    retiredArchives: [WorkbenchRetiredFeatureArchive],
    checkpoint: (WorkbenchRecordCommitCheckpoint) throws -> Void = { _ in }
  ) throws -> WorkbenchPersistenceSaveResult {
    try withRecordFileLock {
      _ = try validatePersistenceBaseline(
        missingMessage: CoreL10n.text("主工作台数据文件已缺失。已停止保存，原始数据未被覆盖。"),
        changedMessage: CoreL10n.text("工作台存储状态已发生变化。已停止保存，请重新载入后合并更改。"),
        requiresBaseline: true
      )
      let result = try commitRecordsUnlocked(
        payload, retiredArchives: retiredArchives, checkpoint: checkpoint)
      baseline.observe(try currentStorageVersion(), for: fileURL.path)
      return result
    }
  }

  private func commitRecordsUnlocked(
    _ payload: WorkbenchRecordPayload,
    retiredArchives: [WorkbenchRetiredFeatureArchive],
    checkpoint: (WorkbenchRecordCommitCheckpoint) throws -> Void
  ) throws -> WorkbenchPersistenceSaveResult {
    try rejectStorageSymlink(fileURL)
    try rejectStorageSymlink(lastKnownGoodURL)
    try persistRetiredFeatureArchives(retiredArchives)

    let existingData = try? BoundedFileReader.data(
      at: fileURL, maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
    let existingManifest = existingData.flatMap { try? recordManifest(from: $0) }
    let reusable = try existingManifest.flatMap {
      try probeReusablePrimary(manifest: $0, payload: payload)
    }
    if let reusable {
      return try commitReusableRecordsUnlocked(
        payload, reusable: reusable, checkpoint: checkpoint)
    }

    let previousResult: WorkbenchSnapshotLoadResult?
    do {
      previousResult = try loadWithRecoveryUnlocked()
    } catch WorkbenchRecordStorageError.unsupportedVersion(let message) {
      throw WorkbenchRecordStorageError.unsupportedVersion(message)
    } catch { previousResult = nil }
    let previous = previousResult?.snapshot
    let manifest = WorkbenchRecordManifest(
      storeID: UUID(), directoryName: recordStoreDirectoryURL.lastPathComponent)
    let directory = try checkedRecordDirectory(for: manifest.storeID, create: true)
    var mayBeReferenced = false
    defer {
      // No other writer can have adopted this exclusive generation while we hold the lock.
      if !mayBeReferenced { removeVerifiedRecordDirectory(directory) }
    }
    try writeDocumentObjects(
      payload.documents, under: directory.appendingPathComponent("Documents"))
    try checkpoint(.documentsWritten)

    let databaseURL = directory.appendingPathComponent("records.sqlite")
    try rejectStorageSymlink(databaseURL)
    let database = try WorkbenchRecordDatabase(url: databaseURL, create: true)
    var backupWarning: String?
    var retainedRecoveryDigests: Set<String> = []
    do {
      if let previous {
        let backupPayload = try WorkbenchRecordPayload(snapshot: previous)
        try writeDocumentObjects(
          backupPayload.documents, under: directory.appendingPathComponent("RecoveryDocuments"))
        let recoveryDB = try WorkbenchRecordDatabase(
          url: directory.appendingPathComponent("recovery.sqlite"), create: true)
        try recoveryDB.replace(with: backupPayload.records)
        retainedRecoveryDigests = Set(backupPayload.documents.keys)
      }
    } catch {
      backupWarning = error.localizedDescription
    }

    try checkpoint(.beforeDatabaseCommit)
    try database.replace(with: payload.records)
    try checkpoint(.databaseCommitted)
    _ = try loadRecordSnapshot(manifest)

    if previous == nil && backupWarning == nil {
      do {
        try writeDocumentObjects(
          payload.documents, under: directory.appendingPathComponent("RecoveryDocuments"))
        try installDatabaseBackup(
          database, expectedRevision: try database.revision,
          expectedRecordCount: payload.records.count, in: directory)
        retainedRecoveryDigests = Set(payload.documents.keys)
      } catch { backupWarning = error.localizedDescription }
    }
    try checkpoint(.beforeManifestInstall)
    try preserveLegacyPersistenceFiles(in: directory)
    try syncStorageFile(databaseURL)
    if backupWarning == nil {
      try syncStorageFile(directory.appendingPathComponent("recovery.sqlite"))
    }
    try syncStorageFile(directory)
    try syncStorageFile(recordStoreDirectoryURL)
    try syncStorageFile(fileURL.deletingLastPathComponent())
    // Either manifest may be durable even if its final synchronization fails.
    mayBeReferenced = true
    if backupWarning == nil {
      do {
        try writeRecoveryManifestIfNeeded(for: manifest)
      } catch { backupWarning = error.localizedDescription }
    }
    try writeStorageData(JSONEncoder().encode(manifest), to: fileURL)
    if backupWarning == nil {
      pruneUnreferencedDocumentObjects(
        in: directory, retainedPrimary: Set(payload.documents.keys),
        retainedRecovery: retainedRecoveryDigests)
    }
    return backupWarning.map { .savedWithoutBackup($0) } ?? .saved
  }

  /// Runs only while holding the writer lock, after both durable database
  /// slots and their manifests are installed. Only app-owned digest filenames
  /// are eligible; migration and forensic archives retain their own lifecycle.
  func pruneUnreferencedDocumentObjects(
    in directory: URL,
    retainedPrimary: Set<String>,
    retainedRecovery: Set<String>
  ) {
    for (folder, retained) in [
      ("Documents", retainedPrimary), ("RecoveryDocuments", retainedRecovery),
    ] {
      do {
        let documents = directory.appendingPathComponent(folder)
        try rejectStorageSymlink(documents)
        for url in try FileManager.default.contentsOfDirectory(
          at: documents, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        {
          let digest = url.deletingPathExtension().lastPathComponent
          guard url.pathExtension == "md", WorkbenchRecordPayload.isValidDigest(digest),
            !retained.contains(digest)
          else { continue }
          let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
          guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
          try FileManager.default.removeItem(at: url)
        }
      } catch {
        continue
      }
    }
  }

  func checkedRecordDirectory(for id: UUID, create: Bool = false) throws -> URL {
    let root = recordStoreDirectoryURL
    try rejectStorageSymlink(root)
    let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
    try rejectStorageSymlink(directory)
    if create {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try rejectStorageSymlink(root)
      guard Darwin.mkdir(directory.path, 0o700) == 0 else { throw storagePOSIXError() }
    }
    return directory
  }

  func writeDocumentObjects(_ objects: [String: Data], under directory: URL) throws {
    try rejectStorageSymlink(directory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for (digest, data) in objects {
      try writeDocumentObject(digest: digest, data: data, under: directory)
    }
  }

  /// The caller prepares and checks the directory before invoking this helper.
  /// Content and destination checks remain mandatory for every object.
  func writeDocumentObject(
    digest: String,
    data: Data,
    under directory: URL,
    overwriteCorrupt: Bool = false
  ) throws {
    guard WorkbenchRecordPayload.isValidDigest(digest),
      WorkbenchRecordPayload.digest(data) == digest
    else {
      throw WorkbenchRecordStorageError.invalidData("文章正文摘要无效。")
    }
    let url = directory.appendingPathComponent(digest + ".md")
    try rejectStorageSymlink(url)
    if !overwriteCorrupt, FileManager.default.fileExists(atPath: url.path) {
      // Empty Markdown is valid. The bounded reader requires a positive
      // ceiling; exact byte equality still rejects a nonempty replacement.
      guard try BoundedFileReader.data(at: url, maximumByteCount: max(1, data.count)) == data
      else {
        throw WorkbenchRecordStorageError.invalidData("已保存的文章正文损坏，原文件已保留。")
      }
    } else {
      try writeStorageData(data, to: url)
    }
  }

  func installDatabaseBackup(
    _ database: WorkbenchRecordDatabase,
    expectedRevision: Int,
    expectedRecordCount: Int,
    in directory: URL
  ) throws {
    let temporary = directory.appendingPathComponent(".recovery-\(UUID().uuidString).sqlite")
    var needsTemporaryCleanup = true
    defer {
      if needsTemporaryCleanup { try? FileManager.default.removeItem(at: temporary) }
    }
    try database.backup(to: temporary)
    let verificationDatabase = try WorkbenchRecordDatabase(url: temporary, readOnly: true)
    guard try verificationDatabase.revision == expectedRevision,
      try verificationDatabase.recordCount() == expectedRecordCount
    else {
      throw WorkbenchRecordStorageError.invalidData("文档恢复数据库校验失败。")
    }
    try syncStorageFile(temporary)
    let destination = directory.appendingPathComponent("recovery.sqlite")
    try rejectStorageSymlink(destination)
    let sidecars = ["-journal", "-wal", "-shm"].map {
      directory.appendingPathComponent("recovery.sqlite\($0)")
    }
    for sidecar in sidecars { try rejectStorageSymlink(sidecar) }
    guard Darwin.rename(temporary.path, destination.path) == 0 else { throw storagePOSIXError() }
    needsTemporaryCleanup = false
    for sidecar in sidecars {
      guard Darwin.unlink(sidecar.path) == 0 || errno == ENOENT else { throw storagePOSIXError() }
    }
    try syncStorageFile(directory)
  }

  private func preserveLegacyPersistenceFiles(in directory: URL) throws {
    let archive = directory.appendingPathComponent("MigrationSource", isDirectory: true)
    try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
    for source in [fileURL, lastKnownGoodURL]
    where FileManager.default.fileExists(atPath: source.path) {
      let destination = archive.appendingPathComponent(source.lastPathComponent)
      try FileManager.default.copyItem(at: source, to: destination)
      let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
      if attributes[.type] as? FileAttributeType == .typeRegular {
        try syncStorageFile(destination)
        guard try streamingStorageDigest(source) == streamingStorageDigest(destination) else {
          throw WorkbenchRecordStorageError.invalidData("旧工作台迁移备份校验失败。")
        }
      }
    }
    try syncStorageFile(archive)
  }

  private func streamingStorageDigest(_ url: URL) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var digest = SHA256()
    while let chunk = try handle.read(upToCount: 64 * 1_024), !chunk.isEmpty {
      digest.update(data: chunk)
    }
    return Data(digest.finalize())
  }

  func rejectStorageSymlink(_ url: URL) throws {
    if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
      throw WorkbenchRecordStorageError.invalidData("工作台存储文件不能是符号链接：\(url.lastPathComponent)")
    }
  }

  func writeStorageData(_ data: Data, to url: URL) throws {
    try rejectStorageSymlink(url)
    try data.write(to: url, options: .atomic)
    try syncStorageFile(url)
    try syncStorageFile(url.deletingLastPathComponent())
  }

  private func syncStorageFile(_ url: URL) throws {
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw storagePOSIXError() }
    defer { Darwin.close(descriptor) }
    guard fsync(descriptor) == 0 else { throw storagePOSIXError() }
  }

  func storagePOSIXError() -> Error {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
  }

  /// Returns whether the path itself exists without following symlinks. A
  /// missing primary is a meaningful CAS state; permission and other lstat
  /// failures must remain errors so callers cannot mistake them for deletion.
  func storagePathExists(_ url: URL) throws -> Bool {
    var information = stat()
    guard Darwin.lstat(url.path, &information) == 0 else {
      guard errno == ENOENT else { throw storagePOSIXError() }
      return false
    }
    guard (information.st_mode & S_IFMT) != S_IFLNK else {
      throw WorkbenchRecordStorageError.invalidData(
        "工作台存储文件不能是符号链接：\(url.lastPathComponent)")
    }
    return true
  }

  /// Shared CAS gate for save and recovery mutations. A missing path after a
  /// previously observed baseline gets a deletion-specific diagnostic; every
  /// other mismatch stays neutral because it may be a rewrite, corruption, or
  /// an unreadable store rather than evidence of another writer.
  func validatePersistenceBaseline(
    missingMessage: String,
    changedMessage: String,
    requiresBaseline: Bool
  ) throws -> String {
    let expected = baseline.version(for: fileURL.path)
    let current: String
    do {
      current = try currentStorageVersion()
    } catch let error as WorkbenchRecordStorageError {
      throw error
    } catch {
      throw WorkbenchRecordStorageError.invalidData(
        CoreL10n.text("无法确认工作台当前状态，已停止操作，请检查文件权限或重新载入。"))
    }
    if requiresBaseline, expected == nil, current != "missing" {
      throw WorkbenchRecordStorageError.invalidData("请先载入已有工作台，再保存更改。原始数据未被覆盖。")
    }
    if let expected {
      if current == "missing", expected != "missing" {
        throw WorkbenchRecordStorageError.invalidData(missingMessage)
      }
      if expected != current {
        throw WorkbenchRecordStorageError.invalidData(changedMessage)
      }
    }
    return current
  }

  func withRecordFileLock<T>(_ operation: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let lockURL = fileURL.deletingPathExtension().appendingPathExtension("store.lock")
    let descriptor = Darwin.open(
      lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { throw storagePOSIXError() }
    defer { Darwin.close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { throw storagePOSIXError() }
    defer { flock(descriptor, LOCK_UN) }
    return try operation()
  }

  func currentStorageVersion() throws -> String {
    guard try storagePathExists(fileURL) else { return "missing" }
    try rejectStorageSymlink(fileURL)
    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    if let size = attributes[.size] as? NSNumber,
      size.int64Value > Int64(WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
    {
      // A corrupt oversized primary must not prevent loading its valid
      // recovery copy. Stream only the revision fingerprint, not the payload.
      return "oversized:"
        + (try streamingStorageDigest(fileURL)).map { String(format: "%02x", $0) }.joined()
    }
    let data = try BoundedFileReader.data(
      at: fileURL,
      maximumByteCount: WorkbenchFileReadLimits.maximumRecoverySnapshotByteCount)
    let digest = WorkbenchRecordPayload.digest(data)
    let manifest: WorkbenchRecordManifest?
    do {
      manifest = try recordManifest(from: data)
    } catch WorkbenchRecordStorageError.unsupportedVersion(let message) {
      throw WorkbenchRecordStorageError.unsupportedVersion(message)
    } catch { manifest = nil }
    guard let manifest else {
      if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let version = object["formatVersion"] as? Int,
        version > WorkbenchSnapshot.currentFormatVersion
      {
        throw WorkbenchRecordStorageError.unsupportedVersion("工作台版本较新，请使用更新版本的应用打开。")
      }
      return "legacy:" + digest
    }
    let directory = fileURL.deletingLastPathComponent().appendingPathComponent(
      manifest.directoryName
    )
    .appendingPathComponent(manifest.storeID.uuidString)
    let databaseURL = directory.appendingPathComponent(
      manifest.recovery ? "recovery.sqlite" : "records.sqlite")
    // Resolve/validate the manifest before opening its database so path or
    // symlink injection cannot turn a version check into an arbitrary read.
    guard manifest.directoryName == recordStoreDirectoryURL.lastPathComponent else {
      return "foreign:" + digest
    }
    try rejectStorageSymlink(recordStoreDirectoryURL)
    try rejectStorageSymlink(directory)
    try rejectStorageSymlink(databaseURL)
    do {
      let database = try WorkbenchRecordDatabase(url: databaseURL, readOnly: true)
      return "records:\(digest):\(try database.revision)"
    } catch WorkbenchRecordStorageError.unsupportedVersion(let message) {
      throw WorkbenchRecordStorageError.unsupportedVersion(message)
    } catch { return "unreadable:" + digest }
  }
}
