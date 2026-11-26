import Foundation

@MainActor
extension KnowledgeStore {
  /// Reads only the local database. Retry if a concurrent update changes the
  /// current revision while history is being read; do not mix versions.
  public func citationVersionSnapshot(documentID: UUID, revisionID: UUID?) async throws
    -> KnowledgeCitationVersionSnapshot
  {
    guard
      let snapshot = try await citationVersionSnapshots(
        documentID: documentID, revisionIDs: [revisionID]
      ).first
    else { throw KnowledgeLibraryError.missingRevision }
    return snapshot
  }

  /// Batches all citations for an expanded document into one history read.
  public func citationVersionSnapshots(documentID: UUID, revisionIDs: [UUID?]) async throws
    -> [KnowledgeCitationVersionSnapshot]
  {
    guard !revisionIDs.isEmpty else { return [] }
    let service = self.service
    return try await performKnowledgeLibraryIO {
      for _ in 0..<2 {
        let document = try service.document(id: documentID)
        let revisions = try service.revisions(documentID: documentID)
        let latest = try service.document(id: documentID)
        guard document?.currentRevisionID == latest?.currentRevisionID,
          document?.isArchived == latest?.isArchived
        else { continue }
        var projectedDocument = latest
        if projectedDocument?.kind == .note,
          try service.note(documentID: documentID)?.isArchived == true
        {
          projectedDocument?.isArchived = true
        }
        return revisionIDs.map { revisionID in
          KnowledgeCitationVersionSnapshot(
            documentID: documentID, citedRevisionID: revisionID,
            document: projectedDocument, revisions: revisions)
        }
      }
      throw KnowledgeLibraryError.missingRevision
    }
  }

  /// Uses the same local text and difference service as version history.
  /// Fixed revision IDs prevent a concurrent change-and-restore from pairing
  /// the current-version label with another revision's text. No selection,
  /// article content, or source is changed.
  public func citationRevisionDifference(snapshot: KnowledgeCitationVersionSnapshot) async throws
    -> KnowledgeRevisionDifference
  {
    guard snapshot.state == .different || snapshot.state == .current,
      let citedRevision = snapshot.citedRevision,
      let currentRevision = snapshot.currentRevision
    else { throw KnowledgeLibraryError.missingRevision }
    let service = self.service
    return try await performKnowledgeLibraryIO {
      func validateCurrentRevision() throws {
        guard let document = try service.document(id: snapshot.documentID),
          !document.isArchived,
          document.currentRevisionID == currentRevision.id
        else { throw KnowledgeLibraryError.missingRevision }
        if document.kind == .note,
          try service.note(documentID: document.id)?.isArchived == true
        {
          throw KnowledgeLibraryError.missingDocument
        }
      }
      try validateCurrentRevision()
      let revisions = try service.revisions(documentID: snapshot.documentID)
      guard revisions.contains(where: { $0.id == citedRevision.id }),
        revisions.contains(where: { $0.id == currentRevision.id })
      else { throw KnowledgeLibraryError.missingRevision }
      let previousText = try service.normalizedText(revisionID: citedRevision.id)
      let currentText = try service.normalizedText(revisionID: currentRevision.id)
      try validateCurrentRevision()
      return KnowledgeRevisionDifferenceService().difference(
        previousText: previousText, currentText: currentText)
    }
  }

}
