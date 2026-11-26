import Foundation

@MainActor
extension KnowledgeStore {
  package func sharedImportReceipt(
    _ identity: KnowledgeSharedImportIdentity
  ) async throws -> KnowledgeSharedImportReceipt? {
    try await service.sharedImportReceipt(identity)
  }

  package func commitSharedImport(
    _ preview: KnowledgeImportPreview,
    destination: KnowledgeImportDestination,
    identity: KnowledgeSharedImportIdentity
  ) async throws -> KnowledgeSharedImportReceipt {
    _ = try await commit(preview, destination: destination, sharedIdentity: identity)
    guard let receipt = try await service.sharedImportReceipt(identity) else {
      throw KnowledgeLibraryError.missingDocument
    }
    return receipt
  }

  package func finishSharedImport(
    _ identity: KnowledgeSharedImportIdentity,
    tags: [String],
    annotation: KnowledgeAnnotation?,
    useDocumentTitle: Bool
  ) async throws {
    do {
      try await performQueuedKnowledgeMutation { [service] in
        try await service.finishSharedImport(
          identity, tags: tags, annotation: annotation, useDocumentTitle: useDocumentTitle)
      }
      await waitAfterAcceptedMutationBeforeProjection()
      await reloadAfterAcceptedMutation()
      lastError = nil
    } catch {
      lastError = error.localizedDescription
      throw error
    }
  }
}
