import Combine
import Foundation

/// Process-local document editing state.
///
/// This keeps high-frequency body-buffer and caret updates out of the broad
/// publishing observation graph while retaining per-document conflict tokens.
@MainActor
public final class DocumentSessionStore {
  public internal(set) var markdownEditorSessionStates: [UUID: MarkdownEditorSessionState]
  public internal(set) var draftBodyEditorBuffers: [UUID: DraftBodyEditorBuffer] = [:]
  let draftBodyEditorBufferWillChange = PassthroughSubject<UUID, Never>()
  let bodyBufferUpdates = PassthroughSubject<(draftID: UUID, isLiveEdit: Bool), Never>()
  private(set) var lastLiveBodyEdit: (draftID: UUID, time: ContinuousClock.Instant)?
  var draftBodyEditorBufferDidChange: AnyPublisher<UUID, Never> {
    bodyBufferUpdates.map(\.draftID).eraseToAnyPublisher()
  }
  public internal(set) var activeEditorSelection: ActiveEditorSelection?
  let activeEditorSelectionDidChange = PassthroughSubject<UUID, Never>()

  init(
    markdownEditorSessionStates: [UUID: MarkdownEditorSessionState],
    activeEditorSelection: ActiveEditorSelection?
  ) {
    self.markdownEditorSessionStates = markdownEditorSessionStates
    self.activeEditorSelection = activeEditorSelection
  }

  func setDraftBodyEditorBuffer(
    _ buffer: DraftBodyEditorBuffer,
    for draftID: UUID,
    notifyObservers: Bool = true
  ) {
    guard draftBodyEditorBuffers[draftID] != buffer else { return }
    if notifyObservers {
      draftBodyEditorBufferWillChange.send(draftID)
    }
    draftBodyEditorBuffers[draftID] = buffer
    let isLiveEdit = !notifyObservers && buffer.isDirty
    if isLiveEdit {
      lastLiveBodyEdit = (draftID, .now)
    } else if buffer.isDirty && lastLiveBodyEdit?.draftID == draftID {
      lastLiveBodyEdit = nil
    }
    bodyBufferUpdates.send((draftID, isLiveEdit))
  }

  func removeDraftBodyEditorBuffer(for draftID: UUID) {
    guard draftBodyEditorBuffers[draftID] != nil else { return }
    draftBodyEditorBufferWillChange.send(draftID)
    draftBodyEditorBuffers.removeValue(forKey: draftID)
    if lastLiveBodyEdit?.draftID == draftID { lastLiveBodyEdit = nil }
    bodyBufferUpdates.send((draftID, false))
  }
}
