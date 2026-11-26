import Foundation

extension WorkbenchAIFeatureFacade {
  public func inlineContinuation(
    for draftID: UUID,
    body: String,
    bufferRevision: UInt64,
    cursorUTF16Location: Int
  ) async -> AIPublishingActionResult? {
    await store.aiStore.inlineContinuation(
      for: draftID, body: body, bufferRevision: bufferRevision,
      cursorUTF16Location: cursorUTF16Location
    )
  }
}
