import Foundation

extension KnowledgeNoteCloudSyncAdapter {
  func invalidateRestoredDeletions(_ ids: Set<UUID>) {
    // Invalidate queued deletions before releasing the gate. The next scan persists
    // the new revision. A restart also reconciles against the live database first.
    for id in ids {
      let key = Self.key(id)
      guard var entry = state?.entries[key], entry.pendingKind == .tombstone else { continue }
      entry.pendingKind = nil
      entry.pendingRevision = nil
      entry.pendingDeletedAt = nil
      entry.cachedLocalFingerprint = nil
      state?.entries[key] = entry
    }
  }

  func computeLocalChangesLocked(includeBodies: Bool) async throws -> (
    ids: [UUID], changes: [RPNoteCloudLocalChange]
  ) {
    try loadIfNeeded()
    lastLocalChangesDiskReadCount = 0
    guard
      RPNoteCloudBootstrapPolicy.maySeedLocalChanges(
        state?.persistentState ?? RPNoteCloudPersistentState())
    else {
      return ([], [])
    }

    let noteIDs = try await service.noteDocumentIDsAsync(includeArchived: true)
    let fingerprints = try await service.noteSyncFingerprintsAsync(includeArchived: true)
    var updated = state ?? SidecarState()
    let currentKeys = Set(noteIDs.map(Self.key))
    var ids: [UUID] = []
    var changes: [RPNoteCloudLocalChange] = []
    let now = Date()

    for id in noteIDs {
      let key = Self.key(id)
      var entry = updated.entries[key] ?? Entry()
      let fingerprint = fingerprints[id]
      if !includeBodies, entry.pendingKind == .note, entry.pendingRevision != nil,
        let fingerprint, entry.cachedLocalFingerprint == fingerprint
      {
        ids.append(id)
        continue
      }
      if entry.baselineKind == .note,
        entry.pendingKind == nil,
        entry.localBaselineRevision != nil,
        let fingerprint,
        entry.cachedLocalFingerprint == fingerprint
      {
        continue
      }

      guard let storedNote = try await service.noteAsync(documentID: id) else { continue }
      lastLocalChangesDiskReadCount += 1
      let note = Self.portableNote(storedNote)
      let revision = Self.revisionForUpload(note)

      // A pre-delete intent whose document still exists means the local delete
      // did not commit or the note was restored. Reconcile it back to an upsert.
      if entry.pendingKind == .tombstone {
        if entry.baselineKind == .note, entry.localBaselineRevision == revision {
          entry.pendingKind = nil
          entry.pendingRevision = nil
          entry.pendingDeletedAt = nil
        } else {
          entry.pendingKind = .note
          entry.pendingRevision = revision
          entry.pendingDeletedAt = nil
        }
      } else if entry.baselineKind != .note || entry.localBaselineRevision != revision {
        entry.pendingKind = .note
        entry.pendingRevision = revision
        entry.pendingDeletedAt = nil
      } else if entry.pendingKind == .note {
        entry.pendingKind = nil
        entry.pendingRevision = nil
      }
      entry.currentRevision = revision
      entry.cachedLocalFingerprint = fingerprint
      updated.entries[key] = entry
      if entry.pendingKind == .note, let pendingRevision = entry.pendingRevision {
        ids.append(id)
        guard includeBodies else { continue }
        changes.append(
          .upsert(note: note, revision: pendingRevision, systemFields: entry.systemFields))
      }
    }

    for (key, var entry) in updated.entries where !currentKeys.contains(key) {
      entry.cachedLocalFingerprint = nil
      if entry.baselineKind == .note, let revision = entry.baselineRevision {
        if entry.pendingKind != .tombstone {
          let deletedAt = now
          entry.pendingKind = .tombstone
          entry.pendingDeletedAt = deletedAt
          guard let id = UUID(uuidString: key) else {
            throw KnowledgeLibraryError.databaseIntegrity("同步墓碑包含无效笔记标识。")
          }
          entry.pendingRevision = Self.tombstoneRevision(id: id, deletedAt: deletedAt)
        } else if entry.pendingRevision == nil {
          entry.pendingRevision = revision
        }
        updated.entries[key] = entry
      } else if entry.baselineKind == nil {
        // A local note created and deleted before reaching CloudKit has no
        // remote identity to tombstone.
        if entry.pendingKind != .tombstone { updated.entries.removeValue(forKey: key) }
      }
    }

    for (key, entry) in updated.entries.sorted(by: { $0.key < $1.key }) {
      guard let pendingKind = entry.pendingKind, let revision = entry.pendingRevision,
        let id = UUID(uuidString: key)
      else { continue }
      switch pendingKind {
      case .note:
        // Live-note upserts were emitted during the one-at-a-time scan above.
        continue
      case .tombstone:
        ids.append(id)
        guard includeBodies else { continue }
        changes.append(
          .tombstone(
            id: id,
            deletedAt: entry.pendingDeletedAt ?? now,
            revision: revision,
            systemFields: entry.systemFields
          ))
      }
    }
    try persist(updated)
    state = updated
    return (ids, changes)
  }

  func handleRemoteLiveAgainstPendingTombstone(
    note: RPNote,
    sha256: String,
    normalizedRevision: String,
    systemFields: Data,
    localRevision: String?,
    key: String,
    entry: inout Entry,
    updated: inout SidecarState
  ) async throws -> (result: RPNoteCloudApplyResult, shouldNotify: Bool) {
    // Only ignore an already-seen baseline echo. An unseen remote live edit
    // concurrent with a local tombstone must materialize as a conflict copy.
    if entry.baselineKind == .note, entry.baselineRevision == sha256 {
      entry.systemFields = systemFields
      updated.entries[key] = entry
      try persist(updated)
      state = updated
      return (.ignoredStale, false)
    }

    await beforeRemoteApplyCommit?()
    let remoteKnowledge = Self.knowledgeNote(note)
    _ = try await performKnowledgeLibraryIO { [service] in
      try service.saveUnseenRemoteNoteConflictCopy(remoteKnowledge, remoteRevision: sha256)
    }
    entry.baselineKind = .note
    entry.baselineRevision = sha256
    entry.normalizedBaselineRevision = normalizedRevision
    entry.baselineDeletedAt = nil
    entry.currentRevision = localRevision
    entry.systemFields = systemFields
    updated.entries[key] = entry
    try persist(updated)
    state = updated
    return (.keptLocalWithConflictCopy, true)
  }

  func prepareZoneRecoveryLocked() async throws {
    try loadIfNeeded()
    pendingAcknowledgements = [:]
    let noteIDs = try await service.noteDocumentIDsAsync(includeArchived: true)
    var updated = state ?? SidecarState()
    let oldEntries = updated.entries
    updated.engineState = nil
    updated.initialFetchComplete = false
    updated.zoneRecoveryRequired = false
    updated.zoneEstablished = false
    updated.attachmentBaselines = [:]
    for key in updated.entries.keys {
      updated.entries[key]?.baselineKind = nil
      updated.entries[key]?.baselineRevision = nil
      updated.entries[key]?.normalizedBaselineRevision = nil
      updated.entries[key]?.baselineDeletedAt = nil
      updated.entries[key]?.systemFields = nil
      updated.entries[key]?.cachedLocalFingerprint = nil
    }
    for id in noteIDs {
      guard let storedNote = try await service.noteAsync(documentID: id) else { continue }
      let note = Self.portableNote(storedNote)
      let key = Self.key(id)
      var entry = updated.entries[key] ?? Entry()
      let revision: String
      do {
        revision = try Self.revision(for: note)
      } catch {
        revision = Self.fallbackRevision(for: note)
      }
      entry.pendingKind = .note
      entry.pendingRevision = revision
      entry.pendingDeletedAt = nil
      entry.currentRevision = revision
      entry.systemFields = nil
      updated.entries[key] = entry
    }
    let liveKeys = Set(noteIDs.map(Self.key))
    for (key, oldEntry) in oldEntries where !liveKeys.contains(key) {
      if oldEntry.pendingKind == .tombstone || oldEntry.baselineKind == .tombstone,
        let id = UUID(uuidString: key)
      {
        let deletedAt = oldEntry.pendingDeletedAt ?? oldEntry.baselineDeletedAt ?? Date()
        updated.entries[key] = Entry(
          pendingKind: .tombstone,
          pendingRevision: Self.tombstoneRevision(id: id, deletedAt: deletedAt),
          pendingDeletedAt: deletedAt
        )
      } else {
        updated.entries.removeValue(forKey: key)
      }
    }
    try persist(updated)
    state = updated
  }

  func prepareAccountChangeLocked() async throws {
    try loadIfNeeded()
    pendingAcknowledgements = [:]
    let noteIDs = try await service.noteDocumentIDsAsync(includeArchived: true)
    var updated = state ?? SidecarState()
    let oldEntries = updated.entries
    updated.engineState = nil
    updated.initialFetchComplete = false
    updated.zoneRecoveryRequired = false
    updated.zoneEstablished = false
    updated.attachmentBaselines = [:]
    updated.entries = [:]
    for id in noteIDs {
      guard let storedNote = try await service.noteAsync(documentID: id) else { continue }
      let note = Self.portableNote(storedNote)
      let revision: String
      do {
        revision = try Self.revision(for: note)
      } catch {
        revision = Self.fallbackRevision(for: note)
      }
      updated.entries[Self.key(id)] = Entry(
        pendingKind: .note,
        pendingRevision: revision,
        currentRevision: revision
      )
    }
    for (key, oldEntry) in oldEntries
    where oldEntry.pendingKind == .tombstone || oldEntry.baselineKind == .tombstone {
      guard let id = UUID(uuidString: key), updated.entries[key] == nil else { continue }
      let deletedAt = oldEntry.pendingDeletedAt ?? oldEntry.baselineDeletedAt ?? Date()
      updated.entries[key] = Entry(
        pendingKind: .tombstone,
        pendingRevision: Self.tombstoneRevision(id: id, deletedAt: deletedAt),
        pendingDeletedAt: deletedAt
      )
    }
    try persist(updated)
    state = updated
  }
}
