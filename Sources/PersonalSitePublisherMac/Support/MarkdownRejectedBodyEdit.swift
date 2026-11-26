import Foundation

/// A local copy for manual comparison or copying, never a body-write request.
struct MarkdownRejectedBodyEdit: Equatable {
  let draftID: UUID
  let windowID: UUID
  let baseRevision: UInt64
  let currentRevision: UInt64
  let bodyMarkdown: String
  var recoveryDraftID: UUID? = nil
  var isPersisted = false
}

extension MarkdownComposerEditorSessionState {
  enum RejectedBodyCaptureResult: Equatable {
    case retained
    case replacedPrevious
  }

  @discardableResult
  func retainRejectedBodyEdit(
    _ bodyMarkdown: String,
    draftID: UUID,
    windowID: UUID,
    baseRevision: UInt64,
    currentRevision: UInt64,
    recoveryDraftID: UUID? = nil,
    isPersisted: Bool = false
  ) -> RejectedBodyCaptureResult {
    let replacedPrevious = rejectedBodyEdit != nil
    rejectedBodyEdit = MarkdownRejectedBodyEdit(
      draftID: draftID, windowID: windowID,
      baseRevision: baseRevision, currentRevision: currentRevision,
      bodyMarkdown: bodyMarkdown,
      recoveryDraftID: recoveryDraftID,
      isPersisted: isPersisted
    )
    return replacedPrevious ? .replacedPrevious : .retained
  }
}
