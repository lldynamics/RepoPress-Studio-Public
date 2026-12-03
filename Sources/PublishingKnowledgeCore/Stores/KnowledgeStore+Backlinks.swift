import Foundation
import PublishingCoreSupport

extension KnowledgeStore {
  public func backlinks(for documentID: UUID) async throws -> [KnowledgeBacklink] {
    try await service.backlinksAsync(documentID: documentID)
  }

  @discardableResult
  public func recordBacklinks(
    citations: [KnowledgeCitation], target: KnowledgeBacklinkTarget
  ) async -> KnowledgeBacklinkRecordingResult {
    guard !citations.isEmpty else { return .recorded }
    let documentIDs = Set(citations.map(\.documentID))
    return await recordBacklinkMutation(documentIDs: documentIDs, target: target) { [service] in
      try await service.recordBacklinksAsync(citations: citations, target: target)
    }
  }

  @discardableResult
  public func recordDocumentBacklink(
    documentID: UUID, revisionID: UUID, quotedExcerpt: String?, target: KnowledgeBacklinkTarget
  ) async -> KnowledgeBacklinkRecordingResult {
    await recordBacklinkMutation(documentIDs: [documentID], target: target) { [service] in
      try await service.recordDocumentBacklinkAsync(
        documentID: documentID, revisionID: revisionID, quotedExcerpt: quotedExcerpt, target: target
      )
    }
  }

  private func recordBacklinkMutation(
    documentIDs: Set<UUID>, target: KnowledgeBacklinkTarget,
    operation: @escaping @Sendable () async throws -> Void
  ) async -> KnowledgeBacklinkRecordingResult {
    let busyOperationID = beginBusyOperation()
    defer { finishBusyOperation(busyOperationID) }
    do {
      try await performQueuedKnowledgeMutation(operation)
      if let selectedDocumentID, documentIDs.contains(selectedDocumentID) {
        backlinksProjectionGeneration &+= 1
        let generation = backlinksProjectionGeneration
        let loadedBacklinks = try await service.backlinksAsync(documentID: selectedDocumentID)
        // Another write or selection can supersede this read before it returns.
        await beforeBacklinksProjectionPublication?()
        if self.selectedDocumentID == selectedDocumentID,
          backlinksProjectionGeneration == generation
        {
          backlinks = loadedBacklinks
        }
      }
      if target.kind == .articleDraft, articleBacklinksTargetID == target.id {
        loadArticleBacklinks(for: UUID(uuidString: target.id))
      }
      return .recorded
    } catch {
      let message = error.localizedDescription
      lastError = message
      statusMessage = CoreL10n.format("资料引用记录未保存：%@", message)
      return .failed(message: message)
    }
  }
}
