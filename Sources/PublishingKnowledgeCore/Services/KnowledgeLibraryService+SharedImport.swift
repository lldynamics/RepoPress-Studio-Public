import Foundation
import PublishingCoreSupport

/// A stable inbox identity and a digest of the original staged payload. Receipts
/// live in the library database so moving/reopening the workspace preserves them.
package struct KnowledgeSharedImportIdentity: Codable, Equatable, Sendable {
  package let inboxID: UUID
  package let payloadHash: String

  package init(inboxID: UUID, payloadHash: String) {
    self.inboxID = inboxID
    self.payloadHash = payloadHash
  }
}

package struct KnowledgeSharedImportReceipt: Codable, Sendable {
  package struct Target: Codable, Sendable {
    package let documentID: UUID
    package let revisionID: UUID
  }

  package let identity: KnowledgeSharedImportIdentity
  package let targets: [Target]
  let insertedCount: Int
  let updatedCount: Int
  let skippedCount: Int

  package var result: KnowledgeImportResult {
    KnowledgeImportResult(
      insertedCount: insertedCount, updatedCount: updatedCount,
      skippedCount: skippedCount, documentIDs: targets.map(\.documentID))
  }
}

extension KnowledgeLibraryService {
  func validatedSharedImportReceipt(
    _ identity: KnowledgeSharedImportIdentity,
    database: KnowledgeDatabase
  ) throws -> KnowledgeSharedImportReceipt? {
    guard let receipt = try database.sharedImportReceipt(inboxID: identity.inboxID) else {
      return nil
    }
    guard receipt.identity == identity, !receipt.targets.isEmpty else {
      throw KnowledgeLibraryError.invalidMetadata(
        CoreL10n.text("共享暂存项与已保存的导入记录不匹配。"))
    }
    for target in receipt.targets {
      guard let document = try database.document(id: target.documentID), !document.isArchived,
        let revision = try database.revisions(documentID: target.documentID).first(where: {
          $0.id == target.revisionID
        })
      else { throw KnowledgeLibraryError.missingDocument }
      let artifacts: [(String?, String?)] = [
        (revision.originalStorageReference, revision.originalContentHash),
        (revision.normalizedStorageReference, revision.normalizedContentHash),
        (revision.capturedTextStorageReference, nil),
      ]
      for (reference, expectedHash) in artifacts {
        guard let reference else { continue }
        guard let url = safeStorageFileURL(for: reference),
          (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
          fileManager.isReadableFile(atPath: url.path)
        else { throw KnowledgeLibraryError.unreadableSource(reference) }
        if let expectedHash {
          let digest = try BoundedFileReader.sha256(
            at: url, maximumByteCount: KnowledgeLibraryFileReadLimits.binaryDocumentByteCount)
          guard digest.map({ String(format: "%02x", $0) }).joined() == expectedHash else {
            throw KnowledgeLibraryError.unreadableSource(reference)
          }
        }
      }
    }
    return receipt
  }

  func sharedImportReceipt(
    _ identity: KnowledgeSharedImportIdentity
  ) async throws -> KnowledgeSharedImportReceipt? {
    try await performKnowledgeLibraryIO { [self] in
      try storageMutationLock.withLock {
        try validatedSharedImportReceipt(identity, database: database())
      }
    }
  }

  func finishSharedImport(
    _ identity: KnowledgeSharedImportIdentity,
    tags: [String],
    annotation: KnowledgeAnnotation?,
    useDocumentTitle: Bool
  ) async throws {
    try await performKnowledgeLibraryIO(priority: .userInitiated) { [self] in
      try storageMutationLock.withLock {
        let database = try database()
        guard let receipt = try validatedSharedImportReceipt(identity, database: database),
          let primary = receipt.targets.first
        else { throw KnowledgeLibraryError.missingDocument }
        if let annotation {
          guard annotation.id == identity.inboxID,
            annotation.documentID == primary.documentID,
            annotation.revisionID == primary.revisionID
          else { throw KnowledgeLibraryError.missingRevision }
          // A replay must preserve later edits to this annotation as well as the
          // body. An ID belonging to another document fails in saveAnnotation.
          if try database.annotations(documentID: primary.documentID).contains(where: {
            $0.id == annotation.id
          }) {
            return
          }
        }
        if !tags.isEmpty {
          try addTags(tags, documentIDs: Set(receipt.targets.map(\.documentID)))
        }
        if var annotation {
          if useDocumentTitle,
            let title = try database.document(id: primary.documentID)?.title.nilIfEmpty
          {
            annotation.highlightedText = String(title.prefix(400))
          }
          try saveAnnotation(annotation)
        }
      }
    }
  }
}
