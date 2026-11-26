import Foundation
import PublishingDomainContracts

extension WorkbenchStore {
  public func generateInlineImageAlt(draftID: UUID, attachment: DraftAttachment) async throws
    -> String
  {
    try await aiStore.generateInlineImageAlt(draftID: draftID, attachment: attachment)
  }

  /// A clicked image belongs to a document, independently of the selected window.
  @discardableResult
  public func processInlineImage(
    _ operation: ImageBatchOperation, draftID: UUID, attachment: DraftAttachment
  ) -> Bool {
    guard !imageStore.isImageBatchProcessing,
      let current = draft(for: draftID),
      current.attachments.contains(attachment), attachment.mediaKind == .image,
      operation != .cropCover16By9
    else { return false }
    imageStore.startImageBatch(
      operation, drafts: [current], includedAttachmentIDsByDraftID: [draftID: [attachment.id]])
    return true
  }

  /// Updates only metadata. The editor commits source edits in its own undo stack.
  @discardableResult
  public func updateInlineImageMetadata(
    draftID: UUID, attachment: DraftAttachment, altText: String? = nil, setCover: Bool = false
  ) -> Bool {
    flushDraftBodyEditorBuffer(for: draftID)
    guard var current = draft(for: draftID),
      let index = current.attachments.firstIndex(of: attachment),
      attachment.mediaKind == .image
    else { return false }
    if let altText { current.attachments[index].altText = altText }
    if setCover { current.coverAttachmentID = attachment.id }
    return updateDraftFromEditor(current)
  }
}
