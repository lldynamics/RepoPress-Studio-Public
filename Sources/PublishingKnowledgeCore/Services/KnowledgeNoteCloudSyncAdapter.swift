import CryptoKit
import Darwin
import Foundation

private actor KnowledgeNoteAdapterMutationGate {
  private var occupied = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func acquire() async {
    if !occupied {
      occupied = true
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }

  func release() {
    if waiters.isEmpty { occupied = false } else { waiters.removeFirst().resume() }
  }
}

/// Bridges the shared CloudKit engine to the Mac note library. Sync metadata
/// lives beside (not inside) the library so existing whole-library backups
/// keep their established content semantics.
public actor KnowledgeNoteCloudSyncAdapter: RPNoteCloudSyncLocalAdapter {
  enum RecordKind: String, Codable {
    case note
    case tombstone
  }

  struct Entry: Codable {
    var baselineKind: RecordKind? = nil
    var baselineRevision: String? = nil
    var normalizedBaselineRevision: String? = nil
    var baselineDeletedAt: Date? = nil
    var pendingKind: RecordKind? = nil
    var pendingRevision: String? = nil
    var pendingDeletedAt: Date? = nil
    var currentRevision: String? = nil
    var systemFields: Data? = nil
    var cachedLocalFingerprint: String? = nil

    var localBaselineRevision: String? { normalizedBaselineRevision ?? baselineRevision }
  }

  struct PendingAcknowledgement {
    var kind: RecordKind
    var revision: String
    var deletedAt: Date?
  }

  struct SidecarState: Codable {
    var engineState: Data?
    var boundAccountID: String?
    var libraryRestoreID: UUID?
    var initialFetchComplete = false
    var zoneRecoveryRequired = false
    var zoneEstablished = false
    var attachmentBaselines: [String: RPNoteCloudAttachmentBaseline] = [:]
    var entries: [String: Entry] = [:]

    private enum CodingKeys: String, CodingKey {
      case engineState, boundAccountID, libraryRestoreID, initialFetchComplete,
        zoneRecoveryRequired,
        zoneEstablished
      case attachmentBaselines, entries
    }

    init() {}

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      engineState = try values.decodeIfPresent(Data.self, forKey: .engineState)
      boundAccountID = try values.decodeIfPresent(String.self, forKey: .boundAccountID)
      libraryRestoreID = try values.decodeIfPresent(UUID.self, forKey: .libraryRestoreID)
      initialFetchComplete =
        try values.decodeIfPresent(Bool.self, forKey: .initialFetchComplete) ?? false
      zoneRecoveryRequired =
        try values.decodeIfPresent(Bool.self, forKey: .zoneRecoveryRequired) ?? false
      zoneEstablished = try values.decodeIfPresent(Bool.self, forKey: .zoneEstablished) ?? false
      attachmentBaselines =
        try values.decodeIfPresent(
          [String: RPNoteCloudAttachmentBaseline].self, forKey: .attachmentBaselines
        ) ?? [:]
      entries = try values.decodeIfPresent([String: Entry].self, forKey: .entries) ?? [:]
    }

    var persistentState: RPNoteCloudPersistentState {
      RPNoteCloudPersistentState(
        engineState: engineState,
        boundAccountID: boundAccountID,
        initialFetchComplete: initialFetchComplete,
        zoneRecoveryRequired: zoneRecoveryRequired,
        zoneEstablished: zoneEstablished,
        attachmentBaselines: attachmentBaselines
      )
    }

    mutating func setPersistentState(_ state: RPNoteCloudPersistentState) {
      engineState = state.engineState
      boundAccountID = state.boundAccountID
      initialFetchComplete = state.initialFetchComplete
      zoneRecoveryRequired = state.zoneRecoveryRequired
      zoneEstablished = state.zoneEstablished
      attachmentBaselines = state.attachmentBaselines
    }
  }

  let service: KnowledgeLibraryService
  private let stateDirectoryURL: URL
  private let stateFileURL: URL
  var state: SidecarState?
  private let mutationGate = KnowledgeNoteAdapterMutationGate()
  var remoteApplyHandler: (@Sendable () async -> Void)?
  var beforeRemoteApplyCommit: (@Sendable () async -> Void)?
  private var stagedAssetsPruned = false
  // Only the engine's accepted send batches register acknowledgements. A
  // local scan can run many times while a single older save is in flight.
  var pendingAcknowledgements: [UUID: PendingAcknowledgement] = [:]
  var lastLocalChangesDiskReadCount = 0

  public init(service: KnowledgeLibraryService, stateDirectoryURL: URL? = nil) {
    self.service = service
    let directory =
      stateDirectoryURL
      ?? service.rootURL.deletingLastPathComponent()
      .appendingPathComponent("KnowledgeNoteCloudSync", isDirectory: true)
    self.stateDirectoryURL = directory
    self.stateFileURL = directory.appendingPathComponent("adapter-state.json")
  }

  public func setRemoteApplyHandler(_ handler: (@Sendable () async -> Void)?) {
    remoteApplyHandler = handler
  }

  func setBeforeRemoteApplyCommit(_ handler: (@Sendable () async -> Void)?) {
    beforeRemoteApplyCommit = handler
  }

  public func loadPersistentState() async throws -> RPNoteCloudPersistentState {
    try await withMutationGate {
      try loadIfNeeded()
      return state?.persistentState ?? RPNoteCloudPersistentState()
    }
  }

  public func savePersistentState(_ persistentState: RPNoteCloudPersistentState) async throws {
    try await withMutationGate {
      try loadIfNeeded()
      var updated = state ?? SidecarState()
      updated.setPersistentState(persistentState)
      try persist(updated)
      state = updated
    }
  }

  public func localChanges() async throws -> [RPNoteCloudLocalChange] {
    try await withMutationGate {
      try await computeLocalChangesLocked(includeBodies: true).changes
    }
  }

  public func localChangeIDs() async throws -> [UUID] {
    try await withMutationGate {
      try await computeLocalChangesLocked(includeBodies: false).ids
    }
  }

  public func localChange(id: UUID) async throws -> RPNoteCloudLocalChange? {
    try await withMutationGate {
      try loadIfNeeded()
      guard let entry = state?.entries[Self.key(id)], let kind = entry.pendingKind,
        let revision = entry.pendingRevision
      else { return nil }
      switch kind {
      case .note:
        guard let stored = try await localNoteForSync(documentID: id) else { return nil }
        let note = Self.portableNote(stored)
        let current = Self.revisionForUpload(note)
        return .upsert(note: note, revision: current, systemFields: entry.systemFields)
      case .tombstone:
        // A restore may have committed since the engine enumerated pending IDs.
        guard try await localNoteForSync(documentID: id) == nil else { return nil }
        return .tombstone(
          id: id, deletedAt: entry.pendingDeletedAt ?? Date(), revision: revision,
          systemFields: entry.systemFields)
      }
    }
  }

  public func applyRemote(_ change: RPNoteCloudRemoteChange) async throws -> RPNoteCloudApplyResult
  {
    let outcome: (result: RPNoteCloudApplyResult, shouldNotify: Bool) =
      try await withMutationGate {
        try await applyRemoteLocked(change)
      }
    if outcome.shouldNotify { await remoteApplyHandler?() }
    return outcome.result
  }

  private func applyRemoteLocked(
    _ change: RPNoteCloudRemoteChange
  ) async throws -> (result: RPNoteCloudApplyResult, shouldNotify: Bool) {
    try loadIfNeeded()
    switch change {
    case .note(let rawNote, let sha256, let systemFields):
      let note = try await prepareRemoteNote(rawNote, sha256: sha256)
      let normalizedRevision = try Self.revision(for: note)
      var updated = state ?? SidecarState()
      let key = Self.key(note.id)
      var entry = updated.entries[key] ?? Entry()
      let local = try await localNoteForSync(documentID: note.id)
      let localNote = local.map(Self.portableNote)
      let localRevision = try localNote.map(Self.revision)

      if entry.pendingKind == .tombstone {
        return try await handleRemoteLiveAgainstPendingTombstone(
          note: note, sha256: sha256, normalizedRevision: normalizedRevision,
          systemFields: systemFields,
          localRevision: localRevision, key: key, entry: &entry, updated: &updated)
      }

      if localRevision == normalizedRevision {
        entry.baselineKind = .note
        entry.baselineRevision = sha256
        entry.normalizedBaselineRevision = normalizedRevision
        entry.baselineDeletedAt = nil
        entry.pendingKind = nil
        entry.pendingRevision = nil
        entry.pendingDeletedAt = nil
        entry.currentRevision = normalizedRevision
        entry.systemFields = systemFields
        entry.cachedLocalFingerprint = nil
        updated.entries[key] = entry
        try persist(updated)
        state = updated
        return (.applied, false)
      }

      if entry.baselineKind == .note, entry.baselineRevision == sha256 {
        entry.systemFields = systemFields
        updated.entries[key] = entry
        try persist(updated)
        state = updated
        return (.ignoredStale, false)
      }

      await beforeRemoteApplyCommit?()
      let baselineRevision = entry.baselineKind == .note ? entry.localBaselineRevision : nil
      let hasPendingLocalChange = entry.pendingKind != nil
      let mutation = try await performKnowledgeLibraryIO { [service] in
        try service.applyCloudNoteMutation(
          id: note.id, replacement: Self.knowledgeNote(note), remoteRevision: sha256,
          normalizedRevision: normalizedRevision,
          baselineRevision: baselineRevision, hasPendingLocalChange: hasPendingLocalChange)
      }
      entry.baselineKind = .note
      entry.baselineRevision = sha256
      entry.normalizedBaselineRevision = normalizedRevision
      entry.baselineDeletedAt = nil
      entry.pendingKind = nil
      entry.pendingRevision = nil
      entry.pendingDeletedAt = nil
      entry.currentRevision = normalizedRevision
      entry.systemFields = systemFields
      entry.cachedLocalFingerprint = nil
      updated.entries[key] = entry
      try persist(updated)
      state = updated
      return (mutation.preservedConflictCopy ? .keptLocalWithConflictCopy : .applied, true)

    case .tombstone(let id, let deletedAt, let systemFields):
      let remoteRevision = Self.tombstoneRevision(id: id, deletedAt: deletedAt)
      var updated = state ?? SidecarState()
      let key = Self.key(id)
      var entry = updated.entries[key] ?? Entry()

      if entry.baselineKind == .tombstone, entry.baselineRevision == remoteRevision {
        entry.systemFields = systemFields
        updated.entries[key] = entry
        try persist(updated)
        state = updated
        return (.ignoredStale, false)
      }

      await beforeRemoteApplyCommit?()
      let baselineRevision = entry.baselineKind == .note ? entry.localBaselineRevision : nil
      let hasPendingLocalChange = entry.pendingKind != nil
      let mutation = try await performKnowledgeLibraryIO { [service] in
        try service.applyCloudNoteMutation(
          id: id, replacement: nil, remoteRevision: remoteRevision, normalizedRevision: nil,
          baselineRevision: baselineRevision, hasPendingLocalChange: hasPendingLocalChange)
      }
      entry.baselineKind = .tombstone
      entry.baselineRevision = remoteRevision
      entry.normalizedBaselineRevision = nil
      entry.baselineDeletedAt = deletedAt
      entry.pendingKind = nil
      entry.pendingRevision = nil
      entry.pendingDeletedAt = nil
      entry.currentRevision = nil
      entry.systemFields = systemFields
      entry.cachedLocalFingerprint = nil
      updated.entries[key] = entry
      try persist(updated)
      state = updated
      return (
        mutation.preservedConflictCopy ? .keptLocalWithConflictCopy : .applied,
        mutation.hadLocalNote
      )
    }
  }

  public func prepareForSend(_ change: RPNoteCloudLocalChange) {
    switch change {
    case .upsert(let note, let revision, _):
      pendingAcknowledgements[note.id] = PendingAcknowledgement(
        kind: .note, revision: revision)
    case .tombstone(let id, let deletedAt, let revision, _):
      pendingAcknowledgements[id] = PendingAcknowledgement(
        kind: .tombstone, revision: revision, deletedAt: deletedAt)
    }
  }

  public func abandonPreparedSend(id: UUID, revision: String) {
    guard pendingAcknowledgements[id]?.revision == revision else { return }
    pendingAcknowledgements.removeValue(forKey: id)
  }

  public func markSent(id: UUID, revision: String, systemFields: Data) async throws {
    try await withMutationGate {
      try loadIfNeeded()
      guard let acknowledgement = pendingAcknowledgements[id],
        acknowledgement.revision == revision
      else { return }

      var updated = state ?? SidecarState()
      let key = Self.key(id)
      var entry = updated.entries[key] ?? Entry()
      let current = try await localNoteForSync(documentID: id)
      entry.baselineKind = acknowledgement.kind
      entry.baselineRevision = revision
      entry.normalizedBaselineRevision = nil
      entry.baselineDeletedAt = acknowledgement.deletedAt
      entry.systemFields = systemFields
      entry.cachedLocalFingerprint = nil

      if let current {
        let currentRevision = try Self.revision(for: Self.portableNote(current))
        entry.currentRevision = currentRevision
        let matchesServer = acknowledgement.kind == .note && currentRevision == revision
        entry.pendingKind = matchesServer ? nil : .note
        entry.pendingRevision = matchesServer ? nil : currentRevision
        entry.pendingDeletedAt = nil
      } else if acknowledgement.kind == .tombstone {
        entry.pendingKind = nil
        entry.pendingRevision = nil
        entry.pendingDeletedAt = nil
        entry.currentRevision = nil
      } else {
        let deletedAt = entry.pendingDeletedAt ?? Date()
        entry.pendingKind = .tombstone
        entry.pendingRevision = Self.tombstoneRevision(id: id, deletedAt: deletedAt)
        entry.pendingDeletedAt = deletedAt
        entry.currentRevision = nil
      }
      updated.entries[key] = entry
      try persist(updated)
      state = updated
      if pendingAcknowledgements[id]?.revision == revision {
        pendingAcknowledgements.removeValue(forKey: id)
      }
    }
  }

  public func clearSystemFields(id: UUID, revision: String?) async throws {
    try await withMutationGate {
      try loadIfNeeded()
      var updated = state ?? SidecarState()
      let key = Self.key(id)
      guard var entry = updated.entries[key] else { return }
      if let revision,
        entry.pendingRevision != revision && entry.baselineRevision != revision
      {
        return
      }
      entry.systemFields = nil
      updated.entries[key] = entry
      try persist(updated)
      state = updated
    }
  }

  public func prepareZoneRecovery() async throws {
    try await withMutationGate {
      try await prepareZoneRecoveryLocked()
    }
  }

  /// Resets all remote identity when the user explicitly binds this local
  /// library to another iCloud account. Known local deletion intents are
  /// retained, but accepted baselines and all old record change tags are reset.
  public func prepareAccountChange() async throws {
    try await withMutationGate {
      try await prepareAccountChangeLocked()
    }
  }

  /// Persists deletion intent before a local hard delete or recycle-bin move.
  /// The full note scan in `localChanges()` reconciles an intent if deletion
  /// later fails, closing the save/delete crash window without editing the
  /// library's own backup schema.
  public func prepareLocalDeletion(ids: Set<UUID>) async throws {
    try await withMutationGate {
      try await recordLocalDeletionIntent(ids: ids)
    }
  }

  /// Holds the sync mutation gate until the library has committed deletion.
  /// Remote records and local scans must not observe the prepared-only state.
  public func performLocalDeletion<Result: Sendable>(
    ids: Set<UUID>,
    expectedRecycledAt: [UUID: Date]? = nil,
    operation: @Sendable () async throws -> Result
  ) async throws -> Result {
    try await withMutationGate {
      let eligibleIDs: Set<UUID>
      if let expectedRecycledAt {
        let recycled = try await service.recycledDocumentsAsync()
        eligibleIDs = Set(
          recycled.compactMap { entry in
            ids.contains(entry.id) && expectedRecycledAt[entry.id] == entry.deletedAt
              ? entry.id : nil
          })
      } else {
        eligibleIDs = ids
      }
      if !eligibleIDs.isEmpty {
        try await recordLocalDeletionIntent(ids: eligibleIDs)
      }
      return try await operation()
    }
  }

  func restoreLocalDocuments(ids: Set<UUID>, deletedAt: [UUID: Date]) async throws {
    try await withMutationGate {
      try await service.restoreFromRecycleBinAsync(documentIDs: ids, deletedAt: deletedAt)
      invalidateRestoredDeletions(ids)
    }
  }

  private func recordLocalDeletionIntent(ids: Set<UUID>) async throws {
    try loadIfNeeded()
    var updated = state ?? SidecarState()
    let deletedAt = Date()
    for id in ids.sorted(by: { Self.key($0) < Self.key($1) }) {
      guard let note = try await service.noteAsync(documentID: id) else { continue }
      let key = Self.key(id)
      var entry = updated.entries[key] ?? Entry()
      let revision = try Self.revision(for: Self.portableNote(note))
      entry.currentRevision = revision
      entry.pendingKind = .tombstone
      entry.pendingDeletedAt = deletedAt
      entry.pendingRevision = Self.tombstoneRevision(id: id, deletedAt: deletedAt)
      updated.entries[key] = entry
    }
    try persist(updated)
    state = updated
  }

  public func stageAsset(_ data: Data) async throws -> URL {
    let directory = stateDirectoryURL.appendingPathComponent("StagedAssets", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("\(UUID().uuidString.lowercased()).asset")
    try data.write(to: url, options: .atomic)
    return url
  }

  public func finishAsset(_ url: URL) async {
    let stagedRoot =
      stateDirectoryURL.appendingPathComponent("StagedAssets", isDirectory: true)
      .standardizedFileURL.path + "/"
    guard url.standardizedFileURL.path.hasPrefix(stagedRoot) else { return }
    try? FileManager.default.removeItem(at: url)
  }

  public func attachmentData(noteID: UUID, attachmentID: UUID) async throws -> Data? {
    try await service.noteAttachmentDataAsync(noteID: noteID, attachmentID: attachmentID)
  }

  func loadIfNeeded() throws {
    guard state == nil else { return }
    try pruneStaleStagedAssets()
    var loaded = SidecarState()
    var metadata = stat()
    let inspectionResult = stateFileURL.path.withCString { lstat($0, &metadata) }
    if inspectionResult == 0 {
      guard (metadata.st_mode & S_IFMT) == S_IFREG else {
        throw KnowledgeLibraryError.databaseIntegrity(
          "笔记 iCloud 同步状态不是普通文件；为避免丢失待同步操作，已暂停同步。")
      }
      let data: Data
      do {
        data = try Data(contentsOf: stateFileURL)
      } catch {
        throw KnowledgeLibraryError.database("笔记 iCloud 同步状态暂不可读取；已暂停同步，请稍后重试。")
      }
      do {
        loaded = try JSONDecoder().decode(SidecarState.self, from: data)
      } catch {
        throw KnowledgeLibraryError.databaseIntegrity("笔记 iCloud 同步状态文件损坏；为避免丢失待同步操作，已暂停同步。")
      }
    } else if errno != ENOENT {
      throw KnowledgeLibraryError.database("笔记 iCloud 同步状态暂不可检查；已暂停同步，请稍后重试。")
    }
    let restoreID = try KnowledgeNoteCloudRestoreBoundary.restoreID(at: service.rootURL)
    guard loaded.libraryRestoreID == nil || restoreID != nil else {
      throw KnowledgeLibraryError.databaseIntegrity(
        "笔记恢复标识缺失；为避免覆盖云端笔记，已暂停同步。")
    }
    if loaded.libraryRestoreID != restoreID {
      // A restored library is a new local snapshot, not a set of user deletions.
      // Keep account and deleted-zone safeguards, but fetch all cloud records
      // before deriving any new local changes from this snapshot.
      loaded.engineState = nil
      loaded.initialFetchComplete = false
      loaded.attachmentBaselines = [:]
      loaded.entries = [:]
      loaded.libraryRestoreID = restoreID
      try persist(loaded)
      pendingAcknowledgements = [:]
    }
    state = loaded
  }

  private func pruneStaleStagedAssets() throws {
    guard !stagedAssetsPruned else { return }
    let directory = stateDirectoryURL.appendingPathComponent("StagedAssets", isDirectory: true)
    guard FileManager.default.fileExists(atPath: directory.path) else {
      stagedAssetsPruned = true
      return
    }
    let assets = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.isRegularFileKey],
      options: [.skipsHiddenFiles]
    )
    for url in assets
    where url.pathExtension == "asset"
      && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    {
      try FileManager.default.removeItem(at: url)
    }
    stagedAssetsPruned = true
  }

  private func withMutationGate<T>(_ operation: () async throws -> T) async rethrows -> T {
    await mutationGate.acquire()
    do {
      let result = try await operation()
      await mutationGate.release()
      return result
    } catch {
      await mutationGate.release()
      throw error
    }
  }

  func persist(_ updated: SidecarState) throws {
    try FileManager.default.createDirectory(
      at: stateDirectoryURL, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(updated)
    try data.write(to: stateFileURL, options: .atomic)
  }

  /// Match the live-note inventory: a recycle-bin row remains readable for
  /// local recovery, but is absent from cloud synchronization. The note's own
  /// metadata archive flag is separate and must still be synchronized.
  private func localNoteForSync(documentID: UUID) async throws -> KnowledgeNote? {
    let service = self.service
    return try await performKnowledgeLibraryIO {
      guard let document = try service.document(id: documentID), !document.isArchived else {
        return nil
      }
      return try service.note(documentID: documentID)
    }
  }

  static func tombstoneRevision(id: UUID, deletedAt: Date) -> String {
    let value = "tombstone|\(key(id))|\(deletedAt.timeIntervalSince1970.bitPattern)"
    return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func key(_ id: UUID) -> String { id.uuidString.lowercased() }
}
