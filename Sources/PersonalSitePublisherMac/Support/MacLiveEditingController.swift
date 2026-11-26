import AppKit
import Combine
import Foundation
import PublishingAICore
import PublishingWorkbenchCore

@MainActor
final class MacLiveEditingController: ObservableObject {
  @Published var isSetupPresented = false
  @Published var requestLimit = 10
  @Published private(set) var isEnabled = false
  @Published private(set) var isRequesting = false
  @Published private(set) var statusText = ""
  @Published private(set) var requestsStarted = 0
  @Published private(set) var lastOperation: AILiveEditingOperation?
  @Published var isHistoryPresented = false
  @Published private(set) var historyRows: [MacLiveEditingHistoryRow] = []
  var providerSummary = ""
  var readiness: () -> Bool = { false }
  private var session = AILiveEditingSession()
  private var epoch = UUID()
  private var snapshot: () -> AILiveEditingSnapshot? = { nil }
  private var systemSnapshot: () -> AILiveEditingSnapshot? = { nil }
  private var request: (AILiveEditingRequestTicket) async throws -> AILiveEditingResult = { _ in
    throw AILiveEditingError.unavailable
  }
  private var apply:
    (AILiveEditingApplication, [AIStructuredEditProposal], AILiveEditingSnapshot) -> Bool = {
      _, _, _ in false
    }
  private var cancelRemote: (UUID) -> Void = { _ in }
  private weak var commandTarget: MarkdownEditorCommandTarget?
  private var configuredDocumentID: UUID?
  private var debounceTask: Task<Void, Never>?
  private var requestTask: Task<Void, Never>?
  private var activeRequestID: UUID?
  private var supersededTicketID: UUID?
  private let delay: Duration
  private let waitForDebounce: @MainActor (Duration) async throws -> Void
  private var history = AILiveEditingHistory()
  private var writer = AILiveEditingParticipant(id: "writer", authorName: "", role: .writer)
  private var assistant = AILiveEditingParticipant(
    id: "assistant", authorName: "AI", role: .assistant)
  private var observesHistory = false
  private var pendingSystemHistoryObservation = false
  private var isApplyingHistoryTransaction = false
  private var historyActionTask: Task<Void, Never>?
  private var markerAccentColor: NSColor?

  init(
    delay: Duration = .seconds(3),
    waitForDebounce: @escaping @MainActor (Duration) async throws -> Void = {
      try await Task.sleep(for: $0)
    }
  ) {
    self.delay = delay
    self.waitForDebounce = waitForDebounce
  }

  func configure(
    target: MarkdownEditorCommandTarget, providerSummary: String, writerName: String? = nil,
    readiness: @escaping () -> Bool,
    snapshot: @escaping () -> AILiveEditingSnapshot?,
    systemSnapshot: (() -> AILiveEditingSnapshot?)? = nil,
    request: @escaping (AILiveEditingRequestTicket) async throws -> AILiveEditingResult,
    apply:
      @escaping (AILiveEditingApplication, [AIStructuredEditProposal], AILiveEditingSnapshot) ->
      Bool,
    cancel: @escaping (UUID) -> Void
  ) {
    pause()
    commandTarget?.liveEditingDidChange = nil
    commandTarget?.liveEditingHistoryDidChange = nil
    commandTarget?.liveEditingExternalDocumentDidChange = nil
    commandTarget?.clearLiveEditingMarkers()
    commandTarget = target
    configuredDocumentID = target.documentID
    self.providerSummary = providerSummary
    self.readiness = readiness
    self.snapshot = snapshot
    self.systemSnapshot = systemSnapshot ?? snapshot
    self.request = request
    self.apply = apply
    cancelRemote = cancel
    writer = AILiveEditingParticipant(
      id: "writer", authorName: writerName ?? String(localized: "作者"), role: .writer)
    assistant = AILiveEditingParticipant(
      id: "assistant:" + providerSummary, authorName: providerSummary, role: .assistant)
    if let current = self.systemSnapshot() {
      if history.documentID != current.documentID {
        history.bind(snapshot: current)
        pendingSystemHistoryObservation = false
      } else {
        observeHistory(current)
      }
      refreshHistory(current)
    }
    if observesHistory { installHistoryObservation() }
  }

  func isConfigured(for target: MarkdownEditorCommandTarget, documentID: UUID) -> Bool {
    commandTarget === target && configuredDocumentID == documentID
  }

  func start() {
    guard readiness(), let current = snapshot(), !current.isComposing else {
      statusText = String(localized: "请先完成输入并检查 AI 连接与发送授权。")
      return
    }
    epoch = UUID()
    session.start(snapshot: current, maximumRequests: min(max(requestLimit, 1), 10))
    isEnabled = session.isActive
    requestsStarted = 0
    lastOperation = nil
    supersededTicketID = nil
    isSetupPresented = false
    statusText =
      activeRequestID == nil
      ? String(localized: "共同编辑已开启，等待正文输入稳定。")
      : String(localized: "等待上一请求结束后再发送。")
    beginHistoryObservation()
    scheduleRequest()
  }

  func pause() {
    epoch = UUID()
    session.pause()
    debounceTask?.cancel()
    debounceTask = nil
    if let requestTask, let activeRequestID {
      requestTask.cancel()
      cancelRemote(activeRequestID)
    }
    requestTask = nil
    isEnabled = false
    isRequesting = false
    statusText = String(localized: "共同编辑已暂停。")
  }

  func beginHistoryObservation() {
    guard let current = systemSnapshot() else { return }
    if history.documentID != current.documentID {
      history.bind(snapshot: current)
    } else {
      observeHistory(current)
    }
    observesHistory = true
    installHistoryObservation()
    refreshHistory(current)
  }

  func updateMarkerAccentColor(_ color: NSColor) {
    markerAccentColor = color
    if observesHistory, let current = snapshot() {
      observeHistory(current)
      refreshHistory(current)
    }
  }

  func detach() {
    pause()
    historyActionTask?.cancel()
    historyActionTask = nil
    commandTarget?.clearLiveEditingMarkers()
    commandTarget?.liveEditingDidChange = nil
    commandTarget?.liveEditingHistoryDidChange = nil
    commandTarget?.liveEditingExternalDocumentDidChange = nil
    commandTarget = nil
    configuredDocumentID = nil
    observesHistory = false
    pendingSystemHistoryObservation = false
    history = AILiveEditingHistory()
    historyRows = []
    isHistoryPresented = false
    snapshot = { nil }
    systemSnapshot = { nil }
    request = { _ in throw AILiveEditingError.unavailable }
    apply = { _, _, _ in false }
    cancelRemote = { _ in }
    readiness = { false }
  }

  func undoHistoryAuthor(_ participantID: String) {
    guard let current = snapshot() else { return }
    observeHistory(current)
    guard let entry = history.latestAvailableEntry(for: participantID) else { return }
    undoHistoryEntry(entry.id)
  }

  func undoHistoryEntry(_ id: UUID) {
    isHistoryPresented = false
    pause()
    historyActionTask?.cancel()
    historyActionTask = Task { @MainActor [weak self] in
      await MainRunLoopUpdateDeferral.waitForNextDefaultModeCycle()
      guard let self, !Task.isCancelled, let current = snapshot() else { return }
      historyActionTask = nil
      observeHistory(current)
      guard let plan = history.prepareUndo(entryID: id, currentSnapshot: current) else {
        refreshHistory(current)
        statusText = String(localized: "后续修改发生冲突，未撤销。")
        return
      }
      isApplyingHistoryTransaction = true
      let didApply = apply(plan.application, plan.proposals, plan.expectedSnapshot)
      isApplyingHistoryTransaction = false
      guard didApply, let updated = snapshot() else {
        if let actual = snapshot() {
          history.observe(actual, origin: .system)
          refreshHistory(actual)
        } else {
          commandTarget?.clearLiveEditingMarkers()
        }
        statusText = String(localized: "当前编辑器暂不能撤销此记录，请检查正文。")
        return
      }
      if history.commitUndo(plan, afterSnapshot: updated) {
        lastOperation = nil
        statusText = String(localized: "已撤销这次编辑，后续不重叠的输入已保留。")
      } else {
        history.observe(updated, origin: .system)
        statusText = String(localized: "编辑已恢复，历史位置已重新校验。")
      }
      refreshHistory(updated)
    }
  }

  func revealHistoryEntry(_ id: UUID) {
    isHistoryPresented = false
    guard let current = snapshot() else { return }
    observeHistory(current)
    guard let entry = history.entries.first(where: { $0.id == id && $0.state == .available }),
      let range = entry.projectedRanges.first
    else { return }
    _ = commandTarget?.revealLiveEditingMarker(
      range: range, expectedBody: current.text, documentID: current.documentID)
  }

  private func installHistoryObservation() {
    commandTarget?.liveEditingDidChange = { [weak self] in self?.editorChanged() }
    commandTarget?.liveEditingExternalDocumentDidChange = { [weak self] in
      self?.observeExternalDocumentChange()
    }
    commandTarget?.liveEditingHistoryDidChange = { [weak self] in
      guard let self else { return }
      pendingSystemHistoryObservation = true
      if let current = snapshot() {
        observeHistory(current)
        refreshHistory(current)
      }
      pause()
    }
  }

  private func observeExternalDocumentChange() {
    guard let current = systemSnapshot(), !current.isComposing else {
      pendingSystemHistoryObservation = true
      return
    }
    // Capture the external revision before the next local edit. Marker and
    // status publication waits for the normal deferred AppKit refresh.
    history.observe(current, origin: .system)
    session.observe(current, origin: .system)
    pendingSystemHistoryObservation = false
  }

  private func observeHistory(_ current: AILiveEditingSnapshot) {
    history.observe(
      current,
      origin: pendingSystemHistoryObservation ? .system : .user, participant: writer)
    if !current.isComposing { pendingSystemHistoryObservation = false }
  }

  private func refreshHistory(_ current: AILiveEditingSnapshot) {
    historyRows = history.entries.map { entry in
      MacLiveEditingHistoryRow(
        id: entry.id, authorID: entry.participant.id, authorName: entry.participant.authorName,
        isAssistant: entry.participant.role == .assistant, timestamp: entry.timestamp,
        insertedCharacters: entry.insertedCharacterCount,
        removedCharacters: entry.removedCharacterCount,
        canUndo: entry.state == .available && !current.isComposing,
        isUndone: entry.state == .undone,
        conflictReason: entry.state == .conflicted
          ? String(localized: "后续编辑与此处重叠，保留记录但不能安全撤销。") : nil,
        canReveal: entry.state == .available && !entry.projectedRanges.isEmpty)
    }
    let markers = history.entries.reversed().filter { $0.state == .available }.flatMap { entry in
      entry.projectedRanges.map { range in
        MarkdownLiveEditingMarker(
          id: entry.id, range: range, authorName: entry.participant.authorName,
          isAssistant: entry.participant.role == .assistant,
          authorColor: entry.participant.role == .assistant ? markerAccentColor : nil)
      }
    }
    commandTarget?.updateLiveEditingMarkers(
      Array(markers.prefix(50)), expectedBody: current.text, documentID: current.documentID)
  }

  private func editorChanged() {
    guard !isApplyingHistoryTransaction else { return }
    guard let current = snapshot() else {
      pause()
      if observesHistory, let current = systemSnapshot() {
        observeHistory(current)
        refreshHistory(current)
      } else {
        commandTarget?.clearLiveEditingMarkers()
      }
      return
    }
    let origin: AILiveEditingOrigin = pendingSystemHistoryObservation ? .system : .user
    if observesHistory {
      observeHistory(current)
      refreshHistory(current)
    }
    guard isEnabled else { return }
    session.observe(current, origin: origin)
    if let ticket = session.inFlightTicket,
      supersededTicketID != ticket.id,
      ticket.snapshot.revision != current.revision
        || !ticket.snapshot.text.utf16.elementsEqual(current.text.utf16)
    {
      supersededTicketID = ticket.id
      cancelRemote(ticket.id)
    }
    scheduleRequest()
  }

  private func scheduleRequest() {
    guard isEnabled, activeRequestID == nil, session.inFlightTicket == nil,
      session.hasPendingSnapshot
    else { return }
    debounceTask?.cancel()
    let generation = epoch
    debounceTask = Task { @MainActor [weak self] in
      guard let self else { return }
      guard generation == epoch, !Task.isCancelled else { return }
      do { try await waitForDebounce(delay) } catch { return }
      guard generation == epoch, !Task.isCancelled else { return }
      debounceTask = nil
      guard readiness(), commandTarget?.isLiveEditingWindowActive == true,
        let current = snapshot()
      else {
        pause()
        return
      }
      session.observe(current, origin: .user)
      guard !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let ticket = session.beginRequest()
      else { return }
      requestsStarted = session.requestsStarted
      isRequesting = true
      statusText = String(localized: "AI 正在准备局部修改…")
      activeRequestID = ticket.id
      requestTask = Task { @MainActor [weak self] in
        guard let self else { return }
        defer {
          if activeRequestID == ticket.id {
            activeRequestID = nil
            if isEnabled, generation != epoch {
              statusText = String(localized: "共同编辑已开启，等待正文输入稳定。")
            }
            scheduleRequest()
          }
        }
        guard generation == epoch, !Task.isCancelled else { return }
        do {
          let response = try await request(ticket)
          guard generation == epoch, !Task.isCancelled else { return }
          isRequesting = false
          guard let current = snapshot(), commandTarget?.isLiveEditingWindowActive == true else {
            pause()
            return
          }
          let admission = session.finishResponse(
            ticket, currentSnapshot: current, proposals: response.document.changes)
          switch admission {
          case .applied(let application):
            guard readiness() else {
              pause()
              return
            }
            observeHistory(current)
            guard apply(application, response.document.changes, current) else {
              pause()
              return
            }
            lastOperation = application.operation
            if let updated = snapshot() {
              if !history.record(
                proposals: response.document.changes, participant: assistant,
                before: current, after: updated)
              {
                history.observe(updated, origin: .ai)
              }
              session.observe(updated, origin: .ai)
              refreshHistory(updated)
            }
            statusText = String(localized: "AI 已应用局部修改，可使用撤销。")
          case .noChanges:
            statusText = String(localized: "无需修改，等待新的正文输入。")
          case .rejected:
            statusText = String(localized: "正文或选区已变化，本轮修改未应用。")
          case .ignored: break
          }
          requestTask = nil
          isEnabled = session.isActive
          if !isEnabled { statusText = String(localized: "本轮请求次数已用完，请重新开启。") }
          scheduleRequest()
        } catch {
          guard generation == epoch else { return }
          isRequesting = false
          requestTask = nil
          if supersededTicketID == ticket.id, readiness(), let current = snapshot() {
            supersededTicketID = nil
            session.observe(current, origin: .user)
            _ = session.finishResponse(ticket, currentSnapshot: current, proposals: [])
            isEnabled = session.isActive
            statusText = String(localized: "旧请求已取消，等待最新正文输入稳定。")
            scheduleRequest()
          } else {
            session.failRequest(ticket)
            isEnabled = false
            statusText = String(localized: "共同编辑已暂停，请检查连接后重新开启。")
          }
        }
      }
    }
  }
}
