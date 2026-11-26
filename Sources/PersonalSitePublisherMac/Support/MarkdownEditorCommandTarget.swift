import AppKit
import Combine

/// One mounted editor, retained by its composer session. Menu commands must
/// drain this editor's coalesced input, not every window's native editor.
@MainActor
final class MarkdownEditorCommandTarget: NSObject, ObservableObject {
  struct HistoryAvailability: Equatable {
    var documentID: UUID?
    var canUndo = false
    var canRedo = false
  }

  struct SaveCheckpoint: Equatable {
    let documentID: UUID
    let coordinatorID: ObjectIdentifier
    let textViewID: ObjectIdentifier
    let revision: UInt64
  }

  var liveEditingDidChange: (() -> Void)?
  var liveEditingHistoryDidChange: (() -> Void)?
  var liveEditingExternalDocumentDidChange: (() -> Void)?
  @Published private(set) var historyAvailability = HistoryAvailability()
  /// Weakly tracks bound editors so window-local surfaces (the AI inspector
  /// and its sheets) can reach the editor that owns a document's Undo stack.
  private static let mountedTargets = NSHashTable<MarkdownEditorCommandTarget>.weakObjects()
  private(set) weak var coordinator: MacMarkdownTextView.Coordinator?
  private(set) var documentID: UUID?
  private weak var mountedTextView: NSTextView?
  private weak var observedUndoManager: UndoManager?
  private var observationGeneration: UInt64 = 0
  private var refreshTask: Task<Void, Never>?
  private var isReadingAvailability = false

  /// Bind only after the coordinator has its native text view. A former
  /// mount's later dismantle must not disconnect the replacement mount.
  func bind(to coordinator: MacMarkdownTextView.Coordinator, documentID: UUID?) {
    let textView = coordinator.textView
    if self.coordinator === coordinator, mountedTextView === textView,
      self.documentID == documentID
    {
      scheduleHistoryAvailabilityRefresh()
      return
    }
    if let previous = coordinator.commandTarget, previous !== self {
      let changesDocument = previous.documentID != documentID
      previous.unbind(from: coordinator)
      if changesDocument { textView?.undoManager?.removeAllActions() }
    }
    // A reused native undo manager cannot retain range-based operations for
    // another document. Different editors with different managers keep theirs.
    if self.documentID != documentID,
      let previousManager = mountedTextView?.undoManager,
      let nextManager = textView?.undoManager, previousManager === nextManager
    {
      nextManager.removeAllActions()
    }
    disconnect()
    self.coordinator = coordinator
    self.documentID = documentID
    mountedTextView = textView
    coordinator.commandTarget = self
    Self.mountedTargets.add(self)
    installObservers()
    scheduleHistoryAvailabilityRefresh()
  }

  /// The bound editor for `documentID` hosted by `window`, or by the window
  /// that presents it as a sheet. Editors in other windows are never chosen:
  /// their Undo stacks belong to a different window session.
  static func mountedTarget(
    for documentID: UUID, in window: NSWindow?
  ) -> MarkdownEditorCommandTarget? {
    var hostWindow = window
    while let parent = hostWindow?.sheetParent { hostWindow = parent }
    guard let hostWindow else { return nil }
    return mountedTargets.allObjects.first { target in
      target.documentID == documentID && target.mountedTextView?.window === hostWindow
    }
  }

  func unbind(from coordinator: MacMarkdownTextView.Coordinator) {
    guard self.coordinator === coordinator else { return }
    disconnect()
    scheduleHistoryAvailabilityRefresh()
  }

  func canUndo(for expectedDocumentID: UUID) -> Bool {
    historyAvailability(for: expectedDocumentID).canUndo
  }

  func canRedo(for expectedDocumentID: UUID) -> Bool {
    historyAvailability(for: expectedDocumentID).canRedo
  }

  @discardableResult
  func undo(for expectedDocumentID: UUID) -> Bool {
    performHistoryChange(for: expectedDocumentID, isRedo: false)
  }

  @discardableResult
  func redo(for expectedDocumentID: UUID) -> Bool {
    performHistoryChange(for: expectedDocumentID, isRedo: true)
  }

  func flushPendingWrites(for expectedDocumentID: UUID? = nil) -> Bool {
    guard expectedDocumentID == nil || documentID == expectedDocumentID else { return false }
    guard let coordinator, let textView = mountedTextView,
      coordinator.textView === textView, coordinator.commandTarget === self,
      !textView.hasMarkedText()
    else { return false }
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    return true
  }

  func saveCheckpoint(for expectedDocumentID: UUID) -> SaveCheckpoint? {
    guard documentID == expectedDocumentID,
      let coordinator, let textView = mountedTextView,
      coordinator.textView === textView, coordinator.commandTarget === self,
      !textView.hasMarkedText()
    else { return nil }
    return SaveCheckpoint(
      documentID: expectedDocumentID, coordinatorID: ObjectIdentifier(coordinator),
      textViewID: ObjectIdentifier(textView), revision: coordinator.syntaxDocumentRevision)
  }

  func applySynchronizedScroll(
    _ update: MarkdownScrollSyncUpdate, for expectedDocumentID: UUID? = nil
  ) {
    guard expectedDocumentID == nil || documentID == expectedDocumentID else { return }
    guard let coordinator,
      let textView = mountedTextView,
      coordinator.textView === textView,
      let scrollView = textView.enclosingScrollView
    else { return }
    coordinator.applySynchronizedScroll(update, in: scrollView)
  }

  /// Text/selection callbacks also cover marked-input transitions and undo
  /// stacks cleared by represented-document replacement. Publish after AppKit
  /// and SwiftUI finish the current update, never from make/updateNSView.
  func scheduleHistoryAvailabilityRefresh() {
    guard !isReadingAvailability, refreshTask == nil else { return }
    let generation = observationGeneration
    refreshTask = Task { @MainActor [weak self] in
      guard let self, self.observationGeneration == generation else { return }
      self.refreshTask = nil
      if self.observedUndoManager !== self.mountedTextView?.undoManager {
        self.installObservers()
      }
      let value = self.historyAvailability(for: self.documentID)
      if self.historyAvailability != value { self.historyAvailability = value }
      self.liveEditingDidChange?()
    }
  }

  private func historyAvailability(for expectedDocumentID: UUID?) -> HistoryAvailability {
    var value = HistoryAvailability(documentID: documentID)
    guard let expectedDocumentID, documentID == expectedDocumentID,
      let coordinator, let textView = mountedTextView,
      coordinator.commandTarget === self, coordinator.textView === textView,
      !textView.hasMarkedText(),
      textView.isEditable || coordinator.isShowingReadOnlyPresentation,
      textView.window == nil || textView.window?.isKeyWindow == true,
      let manager = textView.undoManager
    else { return value }
    // canRedo itself posts a checkpoint; do not schedule an endless refresh
    // chain in response to our own availability queries.
    isReadingAvailability = true
    defer { isReadingAvailability = false }
    value.canUndo = manager.canUndo && !manager.isUndoing && !manager.isRedoing
    value.canRedo = manager.canRedo && !manager.isUndoing && !manager.isRedoing
    return value
  }

  private func performHistoryChange(for expectedDocumentID: UUID, isRedo: Bool) -> Bool {
    let availability = historyAvailability(for: expectedDocumentID)
    guard isRedo ? availability.canRedo : availability.canUndo,
      let coordinator, let textView = mountedTextView, let manager = textView.undoManager
    else { return false }
    if coordinator.isShowingReadOnlyPresentation {
      coordinator.restoreEditableMarkdown(in: textView)
    }
    if let window = textView.window {
      guard window.isKeyWindow, window.makeFirstResponder(textView) else { return false }
    }
    // Restoring presentation/focus can invoke callbacks. Revalidate the exact
    // document and editor before touching its native stack.
    guard self.coordinator === coordinator, documentID == expectedDocumentID,
      coordinator.commandTarget === self, coordinator.textView === textView,
      mountedTextView === textView, !textView.hasMarkedText(), textView.isEditable,
      textView.undoManager === manager,
      isRedo ? manager.canRedo : manager.canUndo
    else { return false }
    textView.breakUndoCoalescing()
    if isRedo { manager.redo() } else { manager.undo() }
    guard self.coordinator === coordinator, documentID == expectedDocumentID,
      coordinator.commandTarget === self, coordinator.textView === textView,
      mountedTextView === textView
    else {
      scheduleHistoryAvailabilityRefresh()
      return true
    }
    // Native history can change text storage without delivering the delegate
    // callback synchronously. Reconcile only a missing change so a pending
    // pre-undo value cannot overwrite the restored text during the flush.
    if coordinator.representedText != textView.string {
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
    }
    coordinator.flushPendingBindingWrites(notifyingDocumentCommit: true)
    scheduleHistoryAvailabilityRefresh()
    return true
  }

  private func disconnect() {
    Self.mountedTargets.remove(self)
    clearLiveEditingMarkers()
    observationGeneration &+= 1
    refreshTask?.cancel()
    refreshTask = nil
    NotificationCenter.default.removeObserver(self)
    if coordinator?.commandTarget === self { coordinator?.commandTarget = nil }
    coordinator = nil
    mountedTextView = nil
    observedUndoManager = nil
    documentID = nil
  }

  private func installObservers() {
    NotificationCenter.default.removeObserver(self)
    observedUndoManager = mountedTextView?.undoManager
    let center = NotificationCenter.default
    for name in [NSText.didChangeNotification, NSTextView.didChangeSelectionNotification] {
      if let mountedTextView {
        center.addObserver(
          self, selector: #selector(historyDidChange(_:)), name: name,
          object: mountedTextView)
      }
    }
    if let observedUndoManager {
      for name in [
        Notification.Name.NSUndoManagerCheckpoint, .NSUndoManagerDidOpenUndoGroup,
        .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
        .NSUndoManagerDidRedoChange,
      ] {
        center.addObserver(
          self, selector: #selector(historyDidChange(_:)), name: name,
          object: observedUndoManager)
      }
    }
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      center.addObserver(self, selector: #selector(historyDidChange(_:)), name: name, object: nil)
    }
  }

  @objc private func historyDidChange(_ notification: Notification) {
    if let window = notification.object as? NSWindow, mountedTextView?.window !== window { return }
    if notification.name == .NSUndoManagerDidUndoChange
      || notification.name == .NSUndoManagerDidRedoChange
    {
      liveEditingHistoryDidChange?()
    }
    scheduleHistoryAvailabilityRefresh()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }
}
