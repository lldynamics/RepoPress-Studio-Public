import Foundation

extension KnowledgeLibraryService {
  public func documentIndexStatus(
    documentID: UUID,
    revisionID: UUID
  ) throws -> KnowledgeDocumentIndexStatus {
    let database = try database()
    let hasStoredText: Bool
    if let revision = try database.currentRevision(documentID: documentID),
      revision.id == revisionID,
      let reference = revision.normalizedStorageReference.nilIfEmpty,
      let url = safeStorageFileURL(for: reference),
      fileManager.fileExists(atPath: url.path)
    {
      let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      hasStoredText =
        attributes.isRegularFile == true && (attributes.fileSize ?? 0) > 0
        && fileManager.isReadableFile(atPath: url.path)
    } else {
      hasStoredText = false
    }
    return try database.documentIndexStatus(
      documentID: documentID,
      revisionID: revisionID,
      hasStoredText: hasStoredText
    )
  }

  public func documentIndexStatusAsync(
    documentID: UUID,
    revisionID: UUID
  ) async throws -> KnowledgeDocumentIndexStatus {
    let service = self
    return try await performKnowledgeLibraryIO {
      try service.documentIndexStatus(documentID: documentID, revisionID: revisionID)
    }
  }
}
