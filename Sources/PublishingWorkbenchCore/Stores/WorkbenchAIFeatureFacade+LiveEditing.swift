import Foundation

extension WorkbenchAIFeatureFacade {
  public func requestLiveEditing(
    snapshot: AILiveEditingSnapshot, operationID: UUID
  ) async throws -> AILiveEditingResult {
    try await store.aiStore.requestLiveEditing(snapshot: snapshot, operationID: operationID)
  }

  public func cancelLiveEditing(documentID: UUID, operationID: UUID) {
    store.aiStore.cancelLiveEditing(documentID: documentID, operationID: operationID)
  }
}
