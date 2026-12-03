import Foundation

extension KnowledgeNoteCloudSyncAdapter {
  func handleRemoteLiveAgainstPendingTombstone(
    note: RPNote,
    sha256: String,
    normalizedRevision: String,
    systemFields: Data,
    localRevision: String?,
    key: String,
    entry: inout Entry,
    updated: inout SidecarState
  ) async throws -> RPNoteCloudApplyResult {
    // Only ignore an already-seen baseline echo. An unseen remote live edit
    // concurrent with a local tombstone must materialize as a conflict copy.
    if entry.baselineKind == .note, entry.baselineRevision == sha256 {
      entry.systemFields = systemFields
      updated.entries[key] = entry
      try persist(updated)
      state = updated
      return .ignoredStale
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
    await remoteApplyHandler?()
    return .keptLocalWithConflictCopy
  }
}
