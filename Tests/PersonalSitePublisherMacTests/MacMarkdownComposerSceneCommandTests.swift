import AppKit
import PublishingAICore
import PublishingKnowledgeCore
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac
@testable import PublishingWorkbenchCore

/// Menu commands reach the editor only through the window's scene router, so a
/// mounted composer must publish its actions there and withdraw them on unmount.
@MainActor
final class MacMarkdownComposerSceneCommandTests: XCTestCase {
  func testMountedComposerRegistersEditorCommandsAndRemovesThemOnDisappear() async throws {
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MarkdownComposerSceneCommands-\(UUID().uuidString)",
      isDirectory: true
    )
    defer { try? FileManager.default.removeItem(at: rootURL) }
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: rootURL.appendingPathComponent("workbench.json")),
      safeMode: true, keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment()
    )
    let originalDraft = try XCTUnwrap(store.selectedDraft)
    var boundDraft = originalDraft
    let router = WorkspaceSceneCommandRouter()
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: originalDraft.id) ?? boundDraft },
        set: { boundDraft = $0 }
      ),
      store: store
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    window.contentView = NSHostingView(
      rootView: composer.environmentObject(router).frame(width: 900, height: 700)
    )
    window.makeKeyAndOrderFront(nil)
    defer { window.orderOut(nil) }

    let registered = await waitUntil { router.markdownEditorCommandActions != nil }
    XCTAssertTrue(registered, "A mounted composer must register its editor commands.")

    window.contentView = NSHostingView(rootView: EmptyView())

    let removed = await waitUntil { router.markdownEditorCommandActions == nil }
    XCTAssertTrue(removed, "An unmounted composer must remove its editor commands.")
  }

  private func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<100 {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

@MainActor
final class MarkdownEditorLiveEditingTests: MarkdownEditorAppKitInteractionTestCase {
  func testNativeLocalPatchesPreserveFrontMatterCursorAndIndependentUserUndo() throws {
    let prefix = "---\ntitle: Synthetic\n---\n"
    let body = "one wrng two errr end"
    let coordinator = makeCoordinator(
      source: prefix + body, bodyMarkdown: body,
      bodyUTF16Offset: (prefix as NSString).length)
    let view = LiveEditingPrivateUndoTextView()
    view.string = prefix + body
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    let id = UUID()
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: id)
    let manager = try XCTUnwrap(view.undoManager)
    manager.beginUndoGrouping()
    view.insertText(
      " user", replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
    manager.endUndoGrouping()
    view.breakUndoCoalescing()
    if !coordinator.representedText.utf16.elementsEqual(view.string.utf16) {
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }
    view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
    let expected = try XCTUnwrap(target.liveEditingSnapshot(documentID: id, revision: 1))
    let proposals = [
      proposal("a", range: NSRange(location: 4, length: 4), old: "wrng", new: "right"),
      proposal("b", range: NSRange(location: 13, length: 4), old: "errr", new: "error"),
    ]
    var state = AILiveEditingSession()
    state.start(snapshot: expected, maximumRequests: 1)
    let ticket = try XCTUnwrap(state.beginRequest())
    guard
      case .applied(let application) = state.finishResponse(
        ticket, currentSnapshot: expected, proposals: proposals)
    else { return XCTFail("Synthetic patches should be admitted") }
    XCTAssertTrue(target.applyLiveEditing(application, proposals: proposals, expected: expected))
    XCTAssertEqual(view.string, prefix + "one right two error end user")
    XCTAssertEqual(view.selectedRange().location, (view.string as NSString).length)
    manager.undo()
    XCTAssertEqual(view.string, prefix + body + " user")
    manager.undo()
    XCTAssertEqual(view.string, prefix + body)
    manager.redo()
    manager.redo()
    XCTAssertEqual(view.string, prefix + "one right two error end user")
    coordinator.flushPendingBindingWrites()
  }

  func testIMEAndStaleNativeBodyCannotApplyOrModifyHistory() throws {
    let body = "wrng end"
    let coordinator = makeCoordinator(
      source: "wrng end", bodyMarkdown: "wrng end", bodyUTF16Offset: 0)
    let view = LiveEditingPrivateUndoTextView()
    view.string = body
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    view.setSelectedRange(NSRange(location: 8, length: 0))
    let id = UUID()
    let target = MarkdownEditorCommandTarget()
    target.bind(to: coordinator, documentID: id)
    let expected = try XCTUnwrap(target.liveEditingSnapshot(documentID: id, revision: 1))
    let edits = [proposal("x", range: NSRange(location: 0, length: 4), old: "wrng", new: "right")]
    var state = AILiveEditingSession()
    state.start(snapshot: expected, maximumRequests: 1)
    let ticket = try XCTUnwrap(state.beginRequest())
    guard
      case .applied(let application) = state.finishResponse(
        ticket, currentSnapshot: expected, proposals: edits)
    else { return XCTFail("Synthetic edit should be admitted") }
    view.isComposing = true
    XCTAssertFalse(target.applyLiveEditing(application, proposals: edits, expected: expected))
    view.isComposing = false
    view.string = "new user body"
    XCTAssertFalse(target.applyLiveEditing(application, proposals: edits, expected: expected))
    XCTAssertEqual(view.string, "new user body")
    XCTAssertFalse(view.undoManager?.canUndo == true)
    coordinator.flushPendingBindingWrites()
  }

  private func proposal(_ id: String, range: NSRange, old: String, new: String)
    -> AIStructuredEditProposal
  {
    AIStructuredEditProposal(
      id: id, range: AIStructuredEditSourceRange(range),
      originalText: old, replacementText: new, reason: "Synthetic correction", category: .spelling,
      confidence: 1)
  }
}

@MainActor
private final class LiveEditingPrivateUndoTextView: NSTextView {
  private let history: UndoManager = {
    let manager = UndoManager()
    manager.groupsByEvent = false
    return manager
  }()
  var isComposing = false
  override var undoManager: UndoManager? { history }
  override func hasMarkedText() -> Bool { isComposing }
}

@MainActor
final class MacLiveEditingControllerTests: MarkdownEditorAppKitInteractionTestCase {
  func testConfigurationAndUserInputDoNotSendBeforeExplicitStart() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.appendUserText(" user")
    try await assertQuiet { fixture.tickets.isEmpty }
    XCTAssertFalse(fixture.controller.isEnabled)

    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    XCTAssertEqual(fixture.tickets[0].snapshot.text, "wrng end user")
    XCTAssertEqual(fixture.controller.requestsStarted, 1)
  }

  func testInFlightChangesCoalesceIntoLatestSnapshotAfterStaleResponse() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }

    fixture.appendUserText(" first")
    fixture.appendUserText(" latest")
    try await assertQuiet { fixture.tickets.count == 1 }
    XCTAssertTrue(fixture.controller.isRequesting)
    XCTAssertGreaterThan(fixture.cancellations, 0)

    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.tickets.count == 2 }
    XCTAssertEqual(fixture.applications, 0)
    XCTAssertEqual(fixture.view.string, "wrng end first latest")
    XCTAssertEqual(fixture.tickets[1].snapshot.text, "wrng end first latest")
    XCTAssertEqual(fixture.tickets[1].requestIndex, 2)
    XCTAssertEqual(fixture.maximumPendingRequests, 1)
  }

  func testPauseDiscardsLateResponseEvenWhenTransportIgnoresCancellation() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.controller.pause()
    fixture.respond(at: 0, changes: [correction()])

    try await assertQuiet {
      fixture.applications == 0 && fixture.tickets.count == 1
        && fixture.view.string == "wrng end"
    }
    XCTAssertFalse(fixture.controller.isEnabled)
    XCTAssertFalse(fixture.controller.isRequesting)
    XCTAssertNil(fixture.controller.lastOperation)
  }

  func testControllersForSameDraftPauseAndDetachOnlyTheirOwnTickets() async throws {
    let documentID = UUID()
    let first = makeControllerFixture(documentID: documentID)
    let second = makeControllerFixture(documentID: documentID)
    defer {
      first.close()
      second.close()
    }
    first.controller.start()
    try await waitUntil { first.tickets.count == 1 }
    second.controller.pause()
    XCTAssertTrue(second.cancelledOperationIDs.isEmpty)

    second.controller.start()
    try await waitUntil { second.tickets.count == 1 }
    first.controller.pause()
    first.controller.detach()
    XCTAssertEqual(first.cancelledOperationIDs, [first.tickets[0].id])
    XCTAssertTrue(second.cancelledOperationIDs.isEmpty)
    XCTAssertTrue(second.controller.isRequesting)
    second.respond(at: 0, changes: [correction()])
    try await waitUntil { second.view.string == "right end" }
    XCTAssertEqual(first.view.string, "wrng end")
  }

  func testAppliedAIChangeDoesNotLoopAndNativeUndoPausesUntilExplicitRestart() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.applications == 1 && !fixture.controller.isRequesting }
    XCTAssertEqual(fixture.view.string, "right end")
    XCTAssertEqual(fixture.controller.lastOperation?.author, .ai)
    try await assertQuiet { fixture.tickets.count == 1 }

    let history = try XCTUnwrap(fixture.view.undoManager)
    XCTAssertTrue(history.canUndo)
    history.undo()
    fixture.synchronizeNativeText()
    XCTAssertEqual(fixture.view.string, "wrng end")
    XCTAssertFalse(fixture.controller.isEnabled)
    try await assertQuiet { fixture.tickets.count == 1 }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 2 }
    XCTAssertEqual(fixture.tickets[1].snapshot.text, "wrng end")
    XCTAssertGreaterThan(
      fixture.tickets[1].snapshot.revision, fixture.tickets[0].snapshot.revision)
  }

  func testFinalBudgetedResponseAppliesAndFurtherUserChangesNeedRestart() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.requestLimit = 1
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.applications == 1 && !fixture.controller.isEnabled }
    XCTAssertEqual(fixture.view.string, "right end")
    fixture.appendUserText(" user")
    try await assertQuiet { fixture.tickets.count == 1 }
    XCTAssertEqual(fixture.controller.requestsStarted, 1)

    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 2 }
    XCTAssertEqual(fixture.tickets[1].snapshot.text, "right end user")
    XCTAssertEqual(fixture.tickets[1].requestIndex, 1)
    XCTAssertEqual(fixture.controller.requestsStarted, 1)
  }

  func testCanceledSupersededRequestContinuesLatestBodyWithoutOverlap() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.appendUserText(" latest")
    fixture.reject(at: 0, error: CancellationError())
    try await waitUntil { fixture.tickets.count == 2 }
    XCTAssertEqual(fixture.tickets[1].snapshot.text, "wrng end latest")
    XCTAssertTrue(fixture.controller.isEnabled)
    XCTAssertEqual(fixture.maximumPendingRequests, 1)
    XCTAssertEqual(fixture.applications, 0)
  }

  func testNetworkFailureStopsWithoutAutomaticRetry() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.reject(at: 0, error: URLError(.timedOut))
    try await waitUntil { !fixture.controller.isEnabled && !fixture.controller.isRequesting }
    fixture.appendUserText(" latest")
    try await assertQuiet { fixture.tickets.count == 1 }
    XCTAssertEqual(fixture.applications, 0)
  }

  func testNativeRedoPausesRestartedRunAndRejectsItsLateResult() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.applications == 1 && !fixture.controller.isRequesting }
    let history = try XCTUnwrap(fixture.view.undoManager)
    history.undo()
    fixture.synchronizeNativeText()
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 2 }
    history.redo()
    fixture.synchronizeNativeText()
    XCTAssertFalse(fixture.controller.isEnabled)
    fixture.respond(at: 1, changes: [correction()])
    try await assertQuiet { fixture.applications == 1 && fixture.tickets.count == 2 }
    XCTAssertEqual(fixture.view.string, "right end")
  }

  func testSelectiveAIUndoPreservesLaterUserInputAndNativeUndoChain() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.applications == 1 && fixture.controller.historyRows.count == 1 }
    let entry = try XCTUnwrap(fixture.controller.historyRows.first)
    fixture.controller.pause()
    fixture.appendUserText(" preserved")
    try await waitUntil { fixture.controller.historyRows.count == 2 }
    fixture.controller.undoHistoryEntry(entry.id)
    try await waitUntil {
      fixture.controller.historyRows.first(where: { $0.id == entry.id })?.isUndone == true
    }
    XCTAssertEqual(fixture.view.string, "wrng end preserved")
    XCTAssertFalse(fixture.controller.isEnabled)
    XCTAssertEqual(fixture.view.undoManager?.undoActionName, "撤销编辑记录")
    fixture.view.undoManager?.undo()
    fixture.synchronizeNativeText()
    XCTAssertEqual(fixture.view.string, "right end preserved")
    try await assertQuiet { fixture.tickets.count == 1 }
  }

  func testOverlappingWriterEditDisablesSelectiveAIUndoWithoutOverwritingIt() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.controller.historyRows.count == 1 }
    let entry = try XCTUnwrap(fixture.controller.historyRows.first)
    fixture.controller.pause()
    fixture.replaceUserText(range: NSRange(location: 0, length: 5), text: "writer")
    try await waitUntil {
      fixture.controller.historyRows.first(where: { $0.id == entry.id })?.canUndo == false
    }
    fixture.controller.undoHistoryEntry(entry.id)
    try await assertQuiet { fixture.view.string == "writer end" }
    XCTAssertEqual(fixture.applications, 1)
  }

  func testWriterUndoAndDetachPreserveAITextAndRemoveSessionMarkers() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.controller.historyRows.count == 1 }
    fixture.controller.pause()
    fixture.appendUserText(" local")
    try await waitUntil { fixture.controller.historyRows.count == 2 }
    let writer = try XCTUnwrap(fixture.controller.historyRows.first(where: { !$0.isAssistant }))
    fixture.controller.undoHistoryAuthor(writer.authorID)
    try await waitUntil { fixture.view.string == "right end" }
    XCTAssertTrue(fixture.controller.historyRows.contains { $0.id == writer.id && $0.isUndone })
    XCTAssertTrue(fixture.view.subviews.contains { $0 is MarkdownLiveEditingOverlayView })
    fixture.controller.detach()
    XCTAssertTrue(fixture.controller.historyRows.isEmpty)
    XCTAssertNil(fixture.target.liveEditingDidChange)
    XCTAssertFalse(fixture.view.subviews.contains { $0 is MarkdownLiveEditingOverlayView })
  }

  func testAuthorUndoSelectsLatestAIEditAndKeepsEarlierAIAndWriterChanges() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.applications == 1 }
    fixture.appendUserText(" wrng tail")
    try await waitUntil { fixture.tickets.count == 2 }
    let second = AIStructuredEditProposal(
      id: "second", range: AIStructuredEditSourceRange(location: 10, length: 4),
      originalText: "wrng", replacementText: "right", reason: "Synthetic", category: .spelling,
      confidence: 1)
    fixture.respond(at: 1, changes: [second])
    try await waitUntil { fixture.applications == 2 }
    let rows = fixture.controller.historyRows.filter(\.isAssistant)
    XCTAssertEqual(rows.count, 2)
    fixture.controller.undoHistoryAuthor(try XCTUnwrap(rows.last).authorID)
    try await waitUntil { fixture.view.string == "right end wrng tail" }
    XCTAssertTrue(fixture.controller.historyRows.contains { $0.id == rows[1].id && $0.isUndone })
    XCTAssertTrue(fixture.controller.historyRows.contains { $0.id == rows[0].id && !$0.isUndone })
  }

  func testDelayedNativeUndoReconciliationDoesNotInventWriterAttribution() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.controller.historyRows.count == 1 }
    fixture.view.delegate = nil
    fixture.view.undoManager?.undo()
    XCTAssertEqual(fixture.view.string, "wrng end")
    fixture.view.delegate = fixture.coordinator
    fixture.synchronizeNativeText()
    try await waitUntil { fixture.controller.historyRows.first?.canUndo == false }
    XCTAssertEqual(fixture.controller.historyRows.count, 1)
    XCTAssertTrue(fixture.controller.historyRows[0].isAssistant)
    fixture.view.delegate = nil
    fixture.view.undoManager?.redo()
    fixture.view.delegate = fixture.coordinator
    fixture.synchronizeNativeText()
    try await assertQuiet { fixture.controller.historyRows.count == 1 }
    XCTAssertEqual(fixture.view.string, "right end")
    XCTAssertFalse(fixture.controller.isEnabled)
  }

  func testOptionalOffscreenCoeditingHistoryPreview() async throws {
    guard let path = ProcessInfo.processInfo.environment["REPOPRESS_LIVE_HISTORY_PREVIEW_ROOT"]
    else {
      throw XCTSkip("Explicitly select the synthetic history component preview")
    }
    let root = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let time = Date(timeIntervalSince1970: 1_700_000_000)
    let rows = [
      MacLiveEditingHistoryRow(
        id: UUID(), authorID: "assistant", authorName: "AI · Synthetic model",
        isAssistant: true, timestamp: time, insertedCharacters: 10_000, removedCharacters: 9_876,
        canUndo: true, isUndone: false, conflictReason: nil),
      MacLiveEditingHistoryRow(
        id: UUID(), authorID: "writer", authorName: "合成作者·这是用于窄栏检验的较长名称",
        isAssistant: false, timestamp: time.addingTimeInterval(-1), insertedCharacters: 38,
        removedCharacters: 2, canUndo: true, isUndone: false, conflictReason: nil),
      MacLiveEditingHistoryRow(
        id: UUID(), authorID: "assistant", authorName: "AI · Synthetic model",
        isAssistant: true, timestamp: time.addingTimeInterval(-2), insertedCharacters: 2,
        removedCharacters: 1, canUndo: false, isUndone: false,
        conflictReason: "后续编辑与此处重叠，保留记录但不能安全撤销。", canReveal: false),
    ]
    var actionCount = 0
    for dark in [false, true] {
      for width in [320, 460] {
        let view = MacLiveEditingHistoryView(
          rows: rows, onUndo: { _ in actionCount += 1 },
          onUndoAuthor: { _ in actionCount += 1 }, onReveal: { _ in actionCount += 1 }
        )
        .environment(\.colorScheme, dark ? .dark : .light)
        .frame(width: CGFloat(width), height: 560, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: 560)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        XCTAssertNil(host.window)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(
          to: root.appendingPathComponent("history-\(dark ? "dark" : "light")-\(width).png"),
          options: .atomic)
      }
    }
    XCTAssertEqual(actionCount, 0)
  }

  private func makeControllerFixture(
    documentID: UUID = UUID(),
    delay: Duration? = Duration.milliseconds(2),
    waitForDebounce: @escaping @MainActor (Duration) async throws -> Void = {
      try await Task.sleep(for: $0)
    }
  ) -> LiveEditingControllerFixture {
    LiveEditingControllerFixture(
      coordinator: makeCoordinator(
        source: "wrng end", bodyMarkdown: "wrng end", bodyUTF16Offset: 0),
      documentID: documentID, delay: delay, waitForDebounce: waitForDebounce)
  }

  private func correction() -> AIStructuredEditProposal {
    AIStructuredEditProposal(
      id: "synthetic-correction",
      range: AIStructuredEditSourceRange(NSRange(location: 0, length: 4)),
      originalText: "wrng", replacementText: "right", reason: "Synthetic correction",
      category: .spelling, confidence: 1)
  }

  private func waitUntil(
    file: StaticString = #filePath, line: UInt = #line,
    _ predicate: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !predicate(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertTrue(predicate(), "Timed out waiting for controller state", file: file, line: line)
    guard predicate() else { throw LiveEditingControllerTestError.timeout }
  }

  private func assertQuiet(
    file: StaticString = #filePath, line: UInt = #line,
    _ predicate: () -> Bool
  ) async throws {
    // Several debounce intervals also allow deferred AppKit history notifications to run.
    for _ in 0..<12 {
      try await Task.sleep(for: .milliseconds(2))
      XCTAssertTrue(predicate(), file: file, line: line)
    }
  }
}

private enum LiveEditingControllerTestError: Error {
  case timeout
}

@MainActor
private final class LiveEditingControllerFixture {
  let controller: MacLiveEditingController
  let coordinator: MacMarkdownTextView.Coordinator
  let view = LiveEditingControllerUndoTextView()
  let target = MarkdownEditorCommandTarget()
  let documentID: UUID
  var tickets: [AILiveEditingRequestTicket] = []
  var applications = 0
  var cancelledOperationIDs: [UUID] = []
  var cancellations: Int { cancelledOperationIDs.count }
  var maximumPendingRequests = 0
  private var revision: UInt64 = 1
  private var lastText = "wrng end"
  private var pending: [UUID: CheckedContinuation<AILiveEditingResult, Error>] = [:]

  init(
    coordinator: MacMarkdownTextView.Coordinator, documentID: UUID,
    delay: Duration? = Duration.milliseconds(2),
    waitForDebounce: @escaping @MainActor (Duration) async throws -> Void = {
      try await Task.sleep(for: $0)
    }
  ) {
    if let delay {
      controller = MacLiveEditingController(delay: delay, waitForDebounce: waitForDebounce)
    } else {
      controller = MacLiveEditingController(waitForDebounce: waitForDebounce)
    }
    self.coordinator = coordinator
    self.documentID = documentID
    view.string = lastText
    view.allowsUndo = true
    view.delegate = coordinator
    coordinator.textView = view
    view.setSelectedRange(NSRange(location: (lastText as NSString).length, length: 0))
    target.bind(to: coordinator, documentID: documentID)
    controller.configure(
      target: target, providerSummary: "Synthetic provider", readiness: { true },
      snapshot: { [weak self] in self?.snapshot() },
      request: { [weak self] ticket in
        guard let self else { throw CancellationError() }
        return try await withCheckedThrowingContinuation { continuation in
          self.tickets.append(ticket)
          self.pending[ticket.id] = continuation
          self.maximumPendingRequests = max(self.maximumPendingRequests, self.pending.count)
        }
      },
      apply: { [weak self] application, proposals, expected in
        guard let self else { return false }
        let applied = self.target.applyLiveEditing(
          application, proposals: proposals, expected: expected)
        if applied { self.applications += 1 }
        return applied
      },
      cancel: { [weak self] id in self?.cancelledOperationIDs.append(id) })
  }

  func appendUserText(_ text: String) {
    replaceUserText(
      range: NSRange(location: (view.string as NSString).length, length: 0), text: text)
  }

  func replaceUserText(range: NSRange, text: String) {
    let history = view.undoManager!
    history.beginUndoGrouping()
    view.insertText(text, replacementRange: range)
    history.endUndoGrouping()
    view.breakUndoCoalescing()
    synchronizeNativeText()
  }

  func synchronizeNativeText() {
    if !coordinator.representedText.utf16.elementsEqual(view.string.utf16) {
      coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: view))
    }
  }

  func respond(at index: Int, changes: [AIStructuredEditProposal]) {
    let ticket = tickets[index]
    pending.removeValue(forKey: ticket.id)?.resume(
      returning: AILiveEditingResult(
        snapshot: ticket.snapshot, document: AIStructuredEditDocument(changes: changes)))
  }

  func reject(at index: Int, error: Error) {
    pending.removeValue(forKey: tickets[index].id)?.resume(throwing: error)
  }

  func close() {
    controller.pause()
    let continuations = Array(pending.values)
    pending.removeAll()
    for continuation in continuations { continuation.resume(throwing: CancellationError()) }
    coordinator.flushPendingBindingWrites()
  }

  private func snapshot() -> AILiveEditingSnapshot? {
    if !lastText.utf16.elementsEqual(view.string.utf16) {
      revision += 1
      lastText = view.string
    }
    return target.liveEditingSnapshot(documentID: documentID, revision: revision)
  }
}

@MainActor
private final class LiveEditingControllerUndoTextView: NSTextView {
  var isComposing = false
  override func hasMarkedText() -> Bool { isComposing }
  private let history: UndoManager = {
    let history = UndoManager()
    history.groupsByEvent = false
    return history
  }()
  override var undoManager: UndoManager? { history }
}

// Staged only: append to MacMarkdownComposerSceneCommandTests.swift in the same file.
// Fixture requirements: makeControllerFixture(delay: Duration = .milliseconds(2));
// LiveEditingControllerUndoTextView.isComposing + hasMarkedText override.
// All provider replies are synthetic continuations; this is not a real GUI/IME/provider test.
extension MacLiveEditingControllerTests {
  func testPauseRestartWaitsForCancellationIgnoringRequestBeforeSendingLatest() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.controller.pause()
    fixture.appendUserText(" restarted")
    fixture.controller.start()
    try await assertQuiet { fixture.tickets.count == 1 }
    XCTAssertTrue(fixture.controller.isEnabled)
    XCTAssertEqual(fixture.controller.requestsStarted, 0)
    // The fixture intentionally keeps the canceled request suspended until this reply.
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { fixture.tickets.count == 2 }
    XCTAssertEqual(fixture.applications, 0)
    XCTAssertEqual(fixture.view.string, "wrng end restarted")
    XCTAssertEqual(fixture.tickets[1].snapshot.text, "wrng end restarted")
    XCTAssertEqual(fixture.tickets[1].requestIndex, 1)
    XCTAssertEqual(fixture.maximumPendingRequests, 1)
    fixture.respond(at: 1, changes: [])
    try await waitUntil { !fixture.controller.isRequesting }
    try await assertQuiet { fixture.tickets.count == 2 && fixture.applications == 0 }
  }

  func testTypingBurstRestartsDebounceAndSendsOnlyStableLatestBody() async throws {
    let clock = ManualClock()
    var sleeps: [Duration] = []
    let fixture = makeControllerFixture(
      delay: nil,
      waitForDebounce: { duration in
        sleeps.append(duration)
        try await clock.sleep(for: duration)
      })
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { !sleeps.isEmpty }
    try await assertQuiet { fixture.tickets.isEmpty }
    let initialSleepCount = sleeps.count
    clock.advance(by: .seconds(1))
    fixture.appendUserText(" first")
    try await waitUntil { sleeps.count > initialSleepCount }
    try await assertQuiet { fixture.tickets.isEmpty }
    let firstEditSleepCount = sleeps.count
    clock.advance(by: .seconds(1))
    fixture.appendUserText(" latest")
    try await waitUntil { sleeps.count > firstEditSleepCount }
    // The original 3s deadline has passed, but the latest edit is not stable for 3s.
    clock.advance(by: .milliseconds(1500))
    try await assertQuiet { fixture.tickets.isEmpty }
    XCTAssertEqual(fixture.controller.requestsStarted, 0)
    clock.advance(by: .milliseconds(1500))
    try await waitUntil { fixture.tickets.count == 1 }
    XCTAssertTrue(sleeps.allSatisfy { $0 == .seconds(3) })
    XCTAssertEqual(fixture.tickets[0].snapshot.text, "wrng end first latest")
    fixture.respond(at: 0, changes: [])
    try await waitUntil { !fixture.controller.isRequesting }
    try await assertQuiet { fixture.tickets.count == 1 }
  }

  func testCompositionDefersPendingDispatchUntilCommittedTextArrives() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    fixture.view.isComposing = true
    fixture.target.liveEditingDidChange?()
    try await assertQuiet { fixture.tickets.isEmpty }
    XCTAssertEqual(fixture.controller.requestsStarted, 0)
    XCTAssertTrue(fixture.controller.isEnabled)
    fixture.view.isComposing = false
    fixture.appendUserText(" committed")
    try await waitUntil { fixture.tickets.count == 1 }
    XCTAssertFalse(fixture.tickets[0].snapshot.isComposing)
    XCTAssertEqual(fixture.tickets[0].snapshot.text, "wrng end committed")
    XCTAssertEqual(fixture.tickets[0].requestIndex, 1)
  }

  func testDetachDiscardsInflightReplyAndRemovesCallbacksBeforeLaterTyping() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.controller.detach()
    XCTAssertNil(fixture.target.liveEditingDidChange)
    XCTAssertNil(fixture.target.liveEditingHistoryDidChange)
    fixture.respond(at: 0, changes: [correction()])
    fixture.appendUserText(" after detach")
    try await assertQuiet {
      fixture.applications == 0 && fixture.tickets.count == 1
        && fixture.view.string == "wrng end after detach"
    }
    XCTAssertFalse(fixture.controller.isEnabled)
    XCTAssertFalse(fixture.controller.isRequesting)
    XCTAssertTrue(fixture.controller.historyRows.isEmpty)
    XCTAssertNil(fixture.controller.lastOperation)
  }

  func testReadinessRevokedDuringDebouncePreventsDispatch() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    fixture.controller.readiness = { false }
    try await waitUntil { !fixture.controller.isEnabled }
    XCTAssertTrue(fixture.tickets.isEmpty)
    XCTAssertEqual(fixture.controller.requestsStarted, 0)
    fixture.appendUserText(" pending")
    try await assertQuiet { fixture.tickets.isEmpty }
  }

  func testReadinessRevokedWhileWaitingPreventsNativeApply() async throws {
    let fixture = makeControllerFixture()
    defer { fixture.close() }
    fixture.controller.start()
    try await waitUntil { fixture.tickets.count == 1 }
    fixture.controller.readiness = { false }
    fixture.respond(at: 0, changes: [correction()])
    try await waitUntil { !fixture.controller.isEnabled && !fixture.controller.isRequesting }
    XCTAssertEqual(fixture.view.string, "wrng end")
    XCTAssertEqual(fixture.applications, 0)
    XCTAssertNil(fixture.controller.lastOperation)
    XCTAssertFalse(fixture.controller.historyRows.contains { $0.isAssistant })
    try await assertQuiet { fixture.tickets.count == 1 }
  }

  func testControllerClampsSessionBudgetToOneThroughTenRequests() async throws {
    for (configured, allowed) in [(0, 1), (Int.max, 10)] {
      let fixture = makeControllerFixture()
      defer { fixture.close() }
      fixture.controller.requestLimit = configured
      fixture.controller.start()
      for index in 0..<allowed {
        try await waitUntil { fixture.tickets.count == index + 1 }
        XCTAssertEqual(fixture.tickets[index].requestIndex, index + 1)
        fixture.respond(at: index, changes: [])
        try await waitUntil { !fixture.controller.isRequesting }
        if index + 1 < allowed { fixture.appendUserText(" next") }
      }
      XCTAssertFalse(fixture.controller.isEnabled)
      XCTAssertEqual(fixture.controller.requestsStarted, allowed)
      fixture.appendUserText(" over budget")
      try await assertQuiet { fixture.tickets.count == allowed }
      XCTAssertEqual(fixture.maximumPendingRequests, 1)
    }
  }
}

@MainActor
final class MacMarkdownComposerLiveDocumentTests: XCTestCase {
  func testMountedLiveDocumentEditorsKeepTheirOwnAuthorHistoryAfterSharedDraftUpdates() async throws
  {
    let fixture = try LiveDocumentFixture()
    defer { fixture.cleanUp() }
    let first = try await fixture.mount()
    defer { first.window.orderOut(nil) }
    let second = try await fixture.mount()
    defer { second.window.orderOut(nil) }
    fixture.observeHistory(in: first)
    fixture.observeHistory(in: second)

    let original = fixture.draft.bodyMarkdown
    let firstBody = original + " local suffix"
    fixture.focus(first, deactivating: second)
    first.view.insertText(" local suffix", replacementRange: first.endOfDocument)
    try await waitForLiveDocument { first.session.liveEditingController.historyRows.count == 1 }
    let firstRow = try XCTUnwrap(first.session.liveEditingController.historyRows.first)
    fixture.publishBody(from: first)
    try await waitForLiveDocument { second.view.string.hasSuffix(firstBody) }
    XCTAssertTrue(second.session.liveEditingController.historyRows.isEmpty)

    let prefix = "Remote prefix "
    let bodyOffset = second.endOfDocument.location - firstBody.utf16.count
    fixture.focus(second, deactivating: first)
    second.view.insertText(prefix, replacementRange: NSRange(location: bodyOffset, length: 0))
    try await waitForLiveDocument { second.session.liveEditingController.historyRows.count == 1 }
    fixture.publishBody(from: second)
    try await waitForLiveDocument { first.view.string.hasSuffix(prefix + firstBody) }
    fixture.focus(first, deactivating: second)

    let firstController = first.session.liveEditingController
    XCTAssertEqual(firstController.historyRows.map(\.id), [firstRow.id])
    XCTAssertTrue(firstController.historyRows[0].canUndo)
    firstController.undoHistoryAuthor(firstRow.authorID)
    try await waitForLiveDocument { first.view.string.hasSuffix(prefix + original) }
    XCTAssertTrue(firstController.historyRows.first?.isUndone == true)
    XCTAssertEqual(
      fixture.store.draftBodyEditorBuffer(for: fixture.draft.id).bodyMarkdown,
      prefix + original)
  }

  func testMountedCopyCommandDrainsBodyAndPreservesPasteboardWhenInputIsInvalid() async throws {
    let fixture = try LiveDocumentFixture()
    defer { fixture.cleanUp() }
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let editor = try await fixture.mount(bindingClock: ManualClock(), pasteboard: pasteboard)
    defer { editor.window.orderOut(nil) }

    let copy = try XCTUnwrap(editor.router.markdownEditorCommandActions?.copyForWeChatAndZhihu)
    let original = fixture.draft.bodyMarkdown
    let newText = "\n\n**Latest native text**"
    editor.view.insertText(newText, replacementRange: editor.endOfDocument)
    XCTAssertEqual(editor.session.editorBody, original)
    copy()
    XCTAssertEqual(pasteboard.string(forType: .string), original + newText)
    let html = try XCTUnwrap(pasteboard.string(forType: .html))
    XCTAssertTrue(html.contains("Latest native text"))
    XCTAssertTrue(html.contains("<strong"))

    let changeCount = pasteboard.changeCount
    editor.view.setMarkedText(
      "ni",
      selectedRange: NSRange(location: 2, length: 0),
      replacementRange: editor.endOfDocument)
    XCTAssertTrue(editor.view.hasMarkedText())
    copy()
    XCTAssertEqual(pasteboard.changeCount, changeCount)
    editor.view.unmarkText()

    let coordinator = try XCTUnwrap(editor.session.commandTarget.coordinator)
    let delimiter =
      fixture.store.profile(for: fixture.draft).frontMatterStyle == .yaml
      ? "---" : "+++"
    editor.view.string = "\(delimiter)\ninvalid front matter\n\(delimiter)\n\nNot valid"
    coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: editor.view))
    XCTAssertNil(editor.session.frontMatterIssue)
    copy()
    XCTAssertNotNil(editor.session.frontMatterIssue)
    XCTAssertEqual(pasteboard.changeCount, changeCount)
    XCTAssertEqual(pasteboard.string(forType: .string), original + newText)
    XCTAssertEqual(pasteboard.string(forType: .html), html)
  }
}

@MainActor
private struct MountedLiveDocumentEditor {
  let window: LiveDocumentTestWindow
  let router: WorkspaceSceneCommandRouter
  let session: MarkdownComposerEditorSessionState
  let view: NSTextView

  var endOfDocument: NSRange {
    NSRange(location: view.string.utf16.count, length: 0)
  }
}

private final class LiveDocumentTestWindow: NSWindow {
  var isTestKeyWindow = false

  // The XCTest host is not an active AppKit application. The fixture switches
  // key-window admission explicitly while still using AppKit first responders.
  override var isKeyWindow: Bool { isTestKeyWindow }
}

@MainActor
private struct LiveDocumentFixture {
  let root: URL
  let suite = "MacMarkdownComposerLiveDocumentTests.\(UUID().uuidString)"
  let defaults: UserDefaults
  let store: WorkbenchStore
  let draft: ArticleDraft

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let profile = SiteProfile.defaultProfile
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Synthetic live editor", slug: "synthetic-editor",
      bodyMarkdown: "Initial body")
    self.draft = draft
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], activeProfileID: profile.id, drafts: [draft],
      softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion, releaseRecords: [])
    store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: root.appendingPathComponent("workbench.json")),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      managedAttachmentFileStore: ManagedAttachmentFileStore(
        rootDirectoryURL: root.appendingPathComponent("attachments")),
      rssReaderFileURL: root.appendingPathComponent("rss.json"),
      workspaceBackupDirectoryURL: root.appendingPathComponent("backups"),
      keychainTokenStore: .inMemoryAI(),
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
  }

  func mount(
    bindingClock: any Clock<Duration> = ContinuousClock(),
    pasteboard: NSPasteboard = .general
  ) async throws -> MountedLiveDocumentEditor {
    let router = WorkspaceSceneCommandRouter()
    let session = MacMarkdownComposerView.makeInitialEditorSessionState(draft: draft, store: store)
    let composer = MacMarkdownComposerView(
      draft: Binding(
        get: { store.draft(for: draft.id) ?? draft },
        set: { XCTAssertTrue(store.updateDraftFromEditor($0)) }
      ),
      store: store, bindingFlushClock: bindingClock, editorSessionState: session,
      richTextCopyPasteboard: pasteboard)
    let window = LiveDocumentTestWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: .titled, backing: .buffered, defer: false)
    window.contentView = NSHostingView(
      rootView: composer.environmentObject(router).frame(width: 900, height: 700))
    window.orderFront(nil)
    do {
      try await waitForLiveDocument {
        session.commandTarget.coordinator?.textView != nil
          && router.markdownEditorCommandActions?.copyForWeChatAndZhihu != nil
      }
      let view = try XCTUnwrap(session.commandTarget.coordinator?.textView)
      view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
      return MountedLiveDocumentEditor(window: window, router: router, session: session, view: view)
    } catch {
      window.orderOut(nil)
      throw error
    }
  }

  func focus(_ editor: MountedLiveDocumentEditor, deactivating other: MountedLiveDocumentEditor) {
    other.window.isTestKeyWindow = false
    editor.window.isTestKeyWindow = true
    editor.window.orderFront(nil)
    XCTAssertTrue(editor.window.makeFirstResponder(editor.view))
    XCTAssertTrue(editor.window.firstResponder === editor.view)
    XCTAssertTrue(editor.window.isKeyWindow)
    XCTAssertFalse(other.window.isKeyWindow)
  }

  func observeHistory(in editor: MountedLiveDocumentEditor) {
    let target = editor.session.commandTarget
    let controller = editor.session.liveEditingController
    controller.configure(
      target: target, providerSummary: "Synthetic", readiness: { false },
      snapshot: {
        let buffer = store.draftBodyEditorBuffer(for: draft.id)
        guard
          let snapshot = target.liveEditingSnapshot(
            documentID: draft.id, revision: buffer.revision),
          snapshot.text == buffer.bodyMarkdown
        else { return nil }
        return snapshot
      },
      request: { _ in throw AILiveEditingError.unavailable },
      apply: { target.applyLiveEditing($0, proposals: $1, expected: $2) },
      cancel: { _ in })
    controller.beginHistoryObservation()
  }

  func publishBody(from editor: MountedLiveDocumentEditor) {
    XCTAssertTrue(editor.session.commandTarget.flushPendingWrites(for: draft.id))
    store.flushDraftBodyEditorBuffer(for: draft.id)
  }

  func cleanUp() {
    defaults.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(at: root)
  }
}

@MainActor
private func waitForLiveDocument(
  file: StaticString = #filePath, line: UInt = #line,
  _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + .seconds(3)
  while !condition(), ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  guard condition() else {
    XCTFail("Timed out waiting for the mounted editor.", file: file, line: line)
    throw CocoaError(.coderReadCorrupt)
  }
}
