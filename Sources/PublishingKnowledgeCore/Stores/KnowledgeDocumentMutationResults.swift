public enum KnowledgeBacklinkRecordingResult: Equatable, Sendable {
  case recorded
  case failed(message: String)

  public var isRecorded: Bool {
    if case .recorded = self { return true }
    return false
  }
}

/// The note editor uses this result to distinguish a stale revision from an
/// ordinary save failure without inspecting localized error text.
public enum KnowledgeNoteEditorSaveResult: Sendable {
  case saved(KnowledgeNote)
  case staleRevision
  case failure(String)
}
