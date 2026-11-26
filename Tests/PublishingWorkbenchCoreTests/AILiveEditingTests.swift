import Foundation
import PublishingAICore
import PublishingCoreSupport
import PublishingKnowledgeCore
import XCTest

@testable import PublishingWorkbenchCore

final class AILiveEditingSessionTests: XCTestCase {
  private let documentID = UUID()

  private func snapshot(
    _ text: String = "bad text here", revision: UInt64 = 1,
    selection: NSRange? = nil, composing: Bool = false, documentID: UUID? = nil
  ) -> AILiveEditingSnapshot {
    AILiveEditingSnapshot(
      documentID: documentID ?? self.documentID, revision: revision, text: text,
      selectedRange: selection ?? NSRange(location: text.utf16.count, length: 0),
      isComposing: composing)
  }

  private func proposal(
    id: String = "C1", location: Int = 0, original: String = "bad",
    replacement: String = "good", length: Int? = nil
  ) -> AIStructuredEditProposal {
    AIStructuredEditProposal(
      id: id,
      range: AIStructuredEditSourceRange(
        location: location, length: length ?? original.utf16.count),
      originalText: original, replacementText: replacement,
      reason: "Correct wording", category: .clarity, confidence: 0.95)
  }

  private func running(
    _ source: AILiveEditingSnapshot? = nil, maximumRequests: Int = 5
  ) -> AILiveEditingSession {
    var session = AILiveEditingSession()
    session.start(snapshot: source ?? snapshot(), maximumRequests: maximumRequests)
    return session
  }

  func testAppliesToUnsavedTextAndMapsSelectionAndAttribution() throws {
    let source = snapshot("bad draft unsaved", revision: 42)
    var session = running(source)
    let ticket = try XCTUnwrap(session.beginRequest())
    guard
      case .applied(let application) = session.finishResponse(
        ticket, currentSnapshot: source, proposals: [proposal()])
    else { return XCTFail("Expected a locally admitted edit") }
    XCTAssertEqual(application.text, "good draft unsaved")
    XCTAssertEqual(application.selectedRange, NSRange(location: 18, length: 0))
    XCTAssertEqual(application.operation.requestID, ticket.id)
    XCTAssertEqual(application.operation.documentID, documentID)
    XCTAssertEqual(application.operation.sourceRevision, 42)
    XCTAssertEqual(application.operation.author, .ai)
    XCTAssertEqual(application.operation.proposalIDs, ["C1"])
    XCTAssertNil(session.beginRequest())
  }

  func testIdleCaretContinuationCombinesEarlierCorrectionAndUTF16SelectionMapping() throws {
    let source = snapshot("bad 😀", revision: 7)
    var session = running(source)
    let ticket = try XCTUnwrap(session.beginRequest())
    let continuation = proposal(
      id: "C2", location: source.selectedRange.location, original: "", replacement: "继续😀")
    guard
      case .applied(let result) = session.finishResponse(
        ticket, currentSnapshot: source, proposals: [proposal(), continuation])
    else { return XCTFail("Unchanged idle caret may accept a local continuation") }
    XCTAssertEqual(result.text, "good 😀继续😀")
    XCTAssertEqual(result.selectedRange, NSRange(location: result.text.utf16.count, length: 0))
    let updated = snapshot(result.text, revision: 8, selection: result.selectedRange)
    session.observe(updated, origin: .ai)
    session.observe(updated, origin: .user)
    XCTAssertNil(session.beginRequest())
  }

  func testContinuationRejectsMovedCaretOrNonemptySelection() throws {
    let source = snapshot("bad text")
    let insertion = proposal(
      location: source.selectedRange.location, original: "", replacement: " more")
    for selection in [NSRange(location: 7, length: 0), NSRange(location: 7, length: 1)] {
      var session = running(source)
      let ticket = try XCTUnwrap(session.beginRequest())
      let current = snapshot(source.text, selection: selection)
      XCTAssertEqual(
        session.finishResponse(ticket, currentSnapshot: current, proposals: [insertion]),
        .rejected(.selectionConflict("C1")))
    }
  }

  func testSingleFlightCoalescesLatestUserMutationAfterStaleResponse() throws {
    var session = running()
    let first = try XCTUnwrap(session.beginRequest())
    session.observe(snapshot("bad draft", revision: 2), origin: .user)
    let newest = snapshot("bad newest draft", revision: 3)
    session.observe(newest, origin: .user)
    XCTAssertNil(session.beginRequest())
    XCTAssertEqual(session.requestsStarted, 1)
    XCTAssertEqual(
      session.finishResponse(first, currentSnapshot: newest, proposals: [proposal()]),
      .rejected(.staleSource))
    let next = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(next.snapshot, newest)
    XCTAssertEqual(next.requestIndex, 2)
    XCTAssertNil(session.beginRequest())
  }

  func testRejectsEverySourceIdentityMismatch() throws {
    let mismatches = [
      snapshot(documentID: UUID()),
      snapshot(revision: 2),
      snapshot("bad text changed"),
    ]
    for current in mismatches {
      var session = running()
      let ticket = try XCTUnwrap(session.beginRequest())
      XCTAssertEqual(
        session.finishResponse(ticket, currentSnapshot: current, proposals: [proposal()]),
        .rejected(.staleSource))
      XCTAssertNil(session.beginRequest())
    }
  }

  func testCompositionBlocksRequestsWithoutChargingAndBlocksAdmission() throws {
    let composing = snapshot(composing: true)
    var session = running(composing)
    XCTAssertNil(session.beginRequest())
    XCTAssertEqual(session.requestsStarted, 0)
    XCTAssertTrue(session.hasPendingSnapshot)
    session.observe(snapshot(), origin: .user)
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(
      session.finishResponse(ticket, currentSnapshot: composing, proposals: [proposal()]),
      .rejected(.composing))
    session.observe(snapshot(), origin: .user)
    XCTAssertNil(
      session.beginRequest(), "Ending composition must not retry an unchanged attempted source")
  }

  func testPauseCancelAndRestartInvalidateLateTickets() throws {
    var session = running()
    let original = try XCTUnwrap(session.beginRequest())
    session.pause()
    XCTAssertEqual(session.status, .paused)
    XCTAssertEqual(
      session.finishResponse(original, currentSnapshot: snapshot(), proposals: [proposal()]),
      .ignored(.inactiveSession))
    session.observe(snapshot("updated", revision: 2), origin: .user)
    XCTAssertNil(session.beginRequest())
    session.start(snapshot: snapshot(), maximumRequests: 5)
    let replacement = try XCTUnwrap(session.beginRequest())
    XCTAssertNotEqual(original.generation, replacement.generation)
    XCTAssertEqual(
      session.finishResponse(original, currentSnapshot: snapshot(), proposals: [proposal()]),
      .ignored(.obsoleteTicket))
    XCTAssertEqual(session.inFlightTicket, replacement)
    XCTAssertFalse(session.failRequest(original))
    session.cancel()
    XCTAssertEqual(session.status, .cancelled)
    XCTAssertNil(session.inFlightTicket)
    XCTAssertNil(session.beginRequest())
  }

  func testDocumentSwitchPausesRatherThanRequestsAnotherDocument() {
    var session = running()
    session.observe(snapshot(documentID: UUID()), origin: .user)
    XCTAssertEqual(session.status, .paused)
    XCTAssertNil(session.beginRequest())
  }

  func testAIAndSystemChangesCannotTriggerFollowup() throws {
    for origin in [AILiveEditingOrigin.ai, .system] {
      var session = running()
      let ticket = try XCTUnwrap(session.beginRequest())
      let result = session.finishResponse(
        ticket, currentSnapshot: snapshot(), proposals: [proposal()])
      guard case .applied = result else { return XCTFail("Expected edit") }
      let aiSnapshot = snapshot("good text here", revision: 2)
      session.observe(aiSnapshot, origin: origin)
      session.observe(aiSnapshot, origin: origin)
      XCTAssertNil(session.beginRequest())
      session.observe(snapshot("good text here!", revision: 3), origin: .user)
      XCTAssertNotNil(session.beginRequest())
    }
  }

  func testTicketIsConsumedOnceAndEmptyResultHasNoLoop() throws {
    var session = running()
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(
      session.finishResponse(ticket, currentSnapshot: snapshot(), proposals: []), .noChanges)
    XCTAssertEqual(
      session.finishResponse(ticket, currentSnapshot: snapshot(), proposals: [proposal()]),
      .ignored(.obsoleteTicket))
    session.observe(
      snapshot(revision: 2, selection: NSRange(location: 8, length: 0)), origin: .user)
    XCTAssertNil(session.beginRequest())
    session.observe(snapshot("bad text here!", revision: 3), origin: .user)
    XCTAssertNotNil(session.beginRequest())
  }

  func testRequestFailureIsTerminalAndLateFailureDoesNotStopNextRun() throws {
    var session = running()
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertTrue(session.failRequest(ticket))
    XCTAssertEqual(session.status, .requestFailed)
    session.observe(snapshot("another", revision: 2), origin: .user)
    XCTAssertNil(session.beginRequest())
    session.start(snapshot: snapshot(), maximumRequests: 3)
    let next = try XCTUnwrap(session.beginRequest())
    XCTAssertFalse(session.failRequest(ticket))
    XCTAssertEqual(session.inFlightTicket, next)
  }

  func testNonpositiveBudgetsAndHardCap() throws {
    for budget in [Int.min, -1, 0] {
      var session = running(maximumRequests: budget)
      XCTAssertEqual(session.status, .invalidBudget)
      XCTAssertNil(session.beginRequest())
      XCTAssertEqual(session.requestsStarted, 0)
    }
    let capped = running(maximumRequests: Int.max)
    XCTAssertEqual(capped.maximumRequests, AILiveEditingSession.maximumSessionRequests)
    var session = running(maximumRequests: 1)
    let ticket = try XCTUnwrap(session.beginRequest())
    session.observe(snapshot("new body", revision: 2), origin: .user)
    XCTAssertEqual(
      session.finishResponse(ticket, currentSnapshot: snapshot(), proposals: []), .noChanges)
    XCTAssertEqual(session.status, .budgetExhausted)
    XCTAssertNil(session.beginRequest())
    XCTAssertFalse(session.hasPendingSnapshot)
  }

  func testFinalBudgetedRequestCanStillApply() throws {
    var session = running(maximumRequests: 1)
    let ticket = try XCTUnwrap(session.beginRequest())
    guard
      case .applied = session.finishResponse(
        ticket, currentSnapshot: snapshot(), proposals: [proposal()])
    else { return XCTFail("Last budgeted response must be admitted") }
    XCTAssertEqual(session.status, .budgetExhausted)
  }

  func testSelectionAndCaretConflictsUseCurrentSelectionAndDoNotRetry() throws {
    for selection in [
      NSRange(location: 1, length: 0), NSRange(location: 3, length: 0),
      NSRange(location: 0, length: 5),
    ] {
      var session = running()
      let ticket = try XCTUnwrap(session.beginRequest())
      let moved = snapshot(selection: selection)
      XCTAssertEqual(
        session.finishResponse(ticket, currentSnapshot: moved, proposals: [proposal()]),
        .rejected(.selectionConflict("C1")))
      session.observe(snapshot(), origin: .user)
      XCTAssertNil(session.beginRequest())
    }
  }

  func testPreservesNonemptySelectionAfterEarlierEdit() throws {
    let source = snapshot(selection: NSRange(location: 4, length: 4))
    var session = running(source)
    let ticket = try XCTUnwrap(session.beginRequest())
    guard
      case .applied(let application) = session.finishResponse(
        ticket, currentSnapshot: source, proposals: [proposal()])
    else { return XCTFail("Expected edit before selection") }
    XCTAssertEqual(application.selectedRange, NSRange(location: 5, length: 4))
  }

  func testInvalidAndSurrogateSplittingSelectionsNeverChargeRequests() {
    for selection in [
      NSRange(location: Int.max, length: Int.max), NSRange(location: -1, length: 1),
      NSRange(location: 1, length: 0),
    ] {
      var session = running(snapshot("😀 body", selection: selection))
      XCTAssertNil(session.beginRequest())
      XCTAssertEqual(session.requestsStarted, 0)
      XCTAssertFalse(session.hasPendingSnapshot)
    }
  }

  func testUTF16EmojiReplacementAndScalarBoundaryValidation() throws {
    let source = snapshot("😀 bad text")
    var session = running(source)
    let ticket = try XCTUnwrap(session.beginRequest())
    guard
      case .applied(let application) = session.finishResponse(
        ticket, currentSnapshot: source,
        proposals: [proposal(location: 0, original: "😀", replacement: "🙂🙂")])
    else { return XCTFail("Whole emoji must be editable") }
    XCTAssertEqual(application.text, "🙂🙂 bad text")
    XCTAssertEqual(application.selectedRange.location, source.selectedRange.location + 2)

    // NSString can bridge an isolated UTF-16 surrogate as a replacement character.
    // Even if its extracted text satisfies the shared validator, our boundary check
    // must reject the edit. Some Foundation versions reject the source match first.
    let partial = (source.text as NSString).substring(with: NSRange(location: 0, length: 1))
    var split = running(source)
    let splitTicket = try XCTUnwrap(split.beginRequest())
    let outcome = split.finishResponse(
      splitTicket, currentSnapshot: source,
      proposals: [proposal(original: partial, replacement: "X", length: 1)])
    switch outcome {
    case .rejected(.invalidScalarBoundary), .rejected(.invalidProposal): break
    default: XCTFail("Surrogate-splitting edit must be rejected: \(outcome)")
    }
  }

  func testSharedValidationRejectsOverlapMismatchAndOverflowingRanges() throws {
    let cases: [([AIStructuredEditProposal], AIStructuredEditValidationError)] = [
      (
        [proposal(), proposal(id: "C2", location: 1, original: "ad")],
        .overlappingChanges("C1", "C2")
      ),
      ([proposal(original: "old")], .originalTextChanged("C1")),
      ([proposal(location: Int.max, length: Int.max)], .invalidRange("C1")),
      ([proposal(length: -1)], .invalidRange("C1")),
    ]
    for (proposals, expected) in cases {
      var session = running()
      let ticket = try XCTUnwrap(session.beginRequest())
      XCTAssertEqual(
        session.finishResponse(ticket, currentSnapshot: snapshot(), proposals: proposals),
        .rejected(.invalidProposal(expected)))
      XCTAssertNil(session.beginRequest())
    }
  }

  func testTextPatchAndProposalLimits() throws {
    var oversized = running(snapshot(String(repeating: "x", count: 100_001)))
    XCTAssertNil(oversized.beginRequest())
    XCTAssertEqual(oversized.requestsStarted, 0)
    var session = running()
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(
      session.finishResponse(
        ticket, currentSnapshot: snapshot(),
        proposals: [proposal(replacement: String(repeating: "x", count: 20_001))]),
      .rejected(.patchTooLarge))
    var many = running()
    let manyTicket = try XCTUnwrap(many.beginRequest())
    XCTAssertEqual(
      many.finishResponse(
        manyTicket, currentSnapshot: snapshot(),
        proposals: Array(repeating: proposal(), count: 101)), .rejected(.tooManyChanges))
  }

  func testCanonicalUnicodeEquivalenceIsNotExactSnapshotEquality() throws {
    let composed = snapshot("é body")
    let decomposed = snapshot("e\u{301} body")
    XCTAssertNotEqual(composed, decomposed)
    var session = running(composed)
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(
      session.finishResponse(ticket, currentSnapshot: decomposed, proposals: []),
      .rejected(.staleSource))
  }

  func testCanonicalEquivalentProposalMustMatchExactUTF16Source() throws {
    // Reordering combining marks produces canonically equivalent strings with
    // identical UTF-16 lengths, but the executable source sequence is different.
    let source = snapshot("a\u{301}\u{323} body")
    var session = running(source)
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(
      session.finishResponse(
        ticket, currentSnapshot: source,
        proposals: [proposal(original: "a\u{323}\u{301}", replacement: "A")]),
      .rejected(.invalidProposal(.originalTextChanged("C1"))))
  }

  func testIdenticalReplacementIsNoChangeAndCannotLoop() throws {
    var session = running()
    let ticket = try XCTUnwrap(session.beginRequest())
    XCTAssertEqual(
      session.finishResponse(
        ticket, currentSnapshot: snapshot(),
        proposals: [proposal(replacement: "bad")]), .noChanges)
    session.observe(snapshot(), origin: .user)
    XCTAssertNil(session.beginRequest())
  }
}

@MainActor
final class AILiveEditingServiceTests: XCTestCase {
  @MainActor private final class State {
    var snapshot: AILiveEditingSnapshot
    var authorized = true

    init(_ snapshot: AILiveEditingSnapshot) { self.snapshot = snapshot }

    func authorize() throws {
      guard authorized else { throw CancellationError() }
    }
  }

  private actor Probe {
    var requests: [AIChatCompletionRequest] = []
    func record(_ request: AIChatCompletionRequest) { requests.append(request) }
    func captured() -> [AIChatCompletionRequest] { requests }
  }

  func testSendsLatestUnsavedBodyOnlyWithExactBoundAndNoTools() async throws {
    let snapshot = snapshot(text: "Latest unsaved body")
    let state = State(snapshot)
    let probe = Probe()
    let service = AILiveEditingService { request in
      await probe.record(request)
      return AIChatCompletionResult(content: #"{"schemaVersion":1,"changes":[]}"#)
    }
    let result = try await service.request(
      snapshot: snapshot, model: "test-model", authorize: { try state.authorize() },
      currentSnapshot: { state.snapshot })
    let requests = await probe.captured()
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.messages.last?.content, .text("Latest unsaved body"))
    XCTAssertEqual(requests.first?.messages.count, 2)
    XCTAssertEqual(requests.first?.maximumOutputTokens, 1_024)
    XCTAssertEqual(requests.first?.outputTokenParameter, .maxCompletionTokens)
    XCTAssertNil(requests.first?.tools)
    XCTAssertEqual(result.snapshot.revision, snapshot.revision)
    XCTAssertEqual(result.snapshot.text, snapshot.text)
    XCTAssertTrue(result.document.changes.isEmpty)
  }

  func testRevocationBeforeDispatchSendsNothing() async {
    let state = State(snapshot())
    state.authorized = false
    let probe = Probe()
    let service = AILiveEditingService { request in
      await probe.record(request)
      return AIChatCompletionResult(content: "{}")
    }
    do {
      _ = try await service.request(
        snapshot: state.snapshot, model: "mock", authorize: { try state.authorize() },
        currentSnapshot: { state.snapshot })
      XCTFail("Expected revoked authorization")
    } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    let requests = await probe.captured()
    XCTAssertTrue(requests.isEmpty)
  }

  func testLateCompletionAfterEditRevertIsRejectedByRevision() async {
    let source = snapshot()
    let state = State(source)
    let service = AILiveEditingService { _ in
      await MainActor.run {
        state.snapshot = AILiveEditingSnapshot(
          documentID: source.documentID, revision: source.revision + 2, text: source.text,
          selectedRange: source.selectedRange, isComposing: false)
      }
      return AIChatCompletionResult(content: #"{"schemaVersion":1,"changes":[]}"#)
    }
    await assertFailure(.staleSnapshot, service: service, state: state, requested: source)
  }

  func testRevokedWhileWaitingRejectsLateCompletion() async {
    let source = snapshot()
    let state = State(source)
    let service = AILiveEditingService { _ in
      await MainActor.run { state.authorized = false }
      return AIChatCompletionResult(content: #"{"schemaVersion":1,"changes":[]}"#)
    }
    do {
      _ = try await service.request(
        snapshot: source, model: "mock", authorize: { try state.authorize() },
        currentSnapshot: { state.snapshot })
      XCTFail("Expected revoked authorization")
    } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
  }

  func testOversizedAndComposingInputNeverDispatch() async {
    let probe = Probe()
    let service = AILiveEditingService { request in
      await probe.record(request)
      return AIChatCompletionResult(content: "{}")
    }
    let long = State(snapshot(text: String(repeating: "a", count: 16_385)))
    await assertFailure(.inputLimitExceeded, service: service, state: long)
    let composing = State(
      AILiveEditingSnapshot(
        documentID: UUID(), revision: 1, text: "a", selectedRange: NSRange(location: 1, length: 0),
        isComposing: true))
    await assertFailure(.composing, service: service, state: composing)
    let requests = await probe.captured()
    XCTAssertTrue(requests.isEmpty)
  }

  func testTransportFailureIsNotRetried() async {
    let probe = Probe()
    let state = State(snapshot())
    let service = AILiveEditingService { request in
      await probe.record(request)
      throw URLError(.timedOut)
    }
    do {
      _ = try await service.request(
        snapshot: state.snapshot, model: "mock", authorize: { try state.authorize() },
        currentSnapshot: { state.snapshot })
      XCTFail("Expected timeout")
    } catch let error as URLError { XCTAssertEqual(error.code, .timedOut) } catch {
      XCTFail("Unexpected error: \(error)")
    }
    let requests = await probe.captured()
    XCTAssertEqual(requests.count, 1)
  }

  func testMalformedAndStaleOriginalProposalsAreRejected() async throws {
    let source = snapshot(text: "draft")
    for response in [
      "Here is the correction: {}",
      try response(
        original: "wrong", replacement: "right", length: 5),
    ] {
      let state = State(source)
      let service = AILiveEditingService { _ in AIChatCompletionResult(content: response) }
      do {
        _ = try await service.request(
          snapshot: source, model: "mock", authorize: {}, currentSnapshot: { state.snapshot })
        XCTFail("Expected structured validation to fail")
      } catch is AIStructuredEditValidationError {} catch { XCTFail("Unexpected error: \(error)") }
    }
  }

  func testRejectsWholeArticleReplacementAndOversizedResponse() async throws {
    let source = snapshot(text: String(repeating: "a", count: 257))
    let state = State(source)
    let wholeArticle = try response(original: source.text, replacement: "b", length: 257)
    let service = AILiveEditingService { _ in AIChatCompletionResult(content: wholeArticle) }
    await assertFailure(.nonLocalProposal, service: service, state: state)
    let oversized = AILiveEditingService { _ in
      AIChatCompletionResult(content: String(repeating: " ", count: 32_769))
    }
    await assertFailure(.responseLimitExceeded, service: oversized, state: state)
  }

  private func snapshot(text: String = "draft") -> AILiveEditingSnapshot {
    AILiveEditingSnapshot(
      documentID: UUID(), revision: 7, text: text,
      selectedRange: NSRange(location: text.utf16.count, length: 0), isComposing: false)
  }

  private func response(original: String, replacement: String, length: Int) throws -> String {
    let proposal = AIStructuredEditProposal(
      id: "c1", range: AIStructuredEditSourceRange(location: 0, length: length),
      originalText: original, replacementText: replacement, reason: "Correction",
      category: .grammar, confidence: 0.9)
    return String(
      decoding: try JSONEncoder().encode(
        AIStructuredEditDocument(changes: [proposal])), as: UTF8.self)
  }

  private func assertFailure(
    _ expected: AILiveEditingError, service: AILiveEditingService, state: State,
    requested: AILiveEditingSnapshot? = nil
  ) async {
    do {
      _ = try await service.request(
        snapshot: requested ?? state.snapshot, model: "mock",
        authorize: { try state.authorize() }, currentSnapshot: { state.snapshot })
      XCTFail("Expected \(expected)")
    } catch let error as AILiveEditingError { XCTAssertEqual(error, expected) } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }
}

@MainActor
final class AILiveEditingStoreTests: XCTestCase {
  func testStoreSendsLatestUnflushedBodyWithoutPersistingOrReplacingDraft() async throws {
    let fixture = try fixture()
    defer { fixture.cleanup() }
    let source = fixture.installBuffer("latest unsaved synthetic body", revision: 42)
    XCTAssertEqual(
      fixture.store.draft(for: source.documentID)?.bodyMarkdown, "persisted fixture body")

    let result = try await fixture.store.aiStore.requestLiveEditing(
      snapshot: source, operationID: UUID())

    let requests = await fixture.transport.capturedRequests()
    XCTAssertEqual(requests.count, 1)
    let request = try XCTUnwrap(requests.first)
    let data = try XCTUnwrap(request.httpBody)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let messages = try XCTUnwrap(object["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 2)
    XCTAssertEqual(messages.last?["role"] as? String, "user")
    XCTAssertEqual(messages.last?["content"] as? String, source.text)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("persisted fixture body"))
    XCTAssertEqual((object["max_completion_tokens"] ?? object["max_tokens"]) as? Int, 1_024)
    XCTAssertNil(object["tools"])
    XCTAssertEqual(result.snapshot, source)
    XCTAssertTrue(result.document.changes.isEmpty)
    XCTAssertEqual(
      fixture.store.draft(for: source.documentID)?.bodyMarkdown, "persisted fixture body")
    XCTAssertTrue(fixture.store.draftBodyEditorBuffer(for: source.documentID).isDirty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.persistenceURL.path))
  }

  func testPrivateRemoteAndMissingConsentFailBeforeMissingCredentialAndTransport() async throws {
    // A required but absent synthetic token makes a misplaced credential lookup
    // observable as missingAPIKey. No credential-read counter hook exists.
    for privateDraft in [true, false] {
      let fixture = try fixture(
        remote: true, privateDraft: privateDraft, requiresAPIKey: true, grantConsent: privateDraft)
      defer { fixture.cleanup() }
      let source = fixture.snapshot()
      do {
        _ = try await fixture.store.aiStore.requestLiveEditing(
          snapshot: source, operationID: UUID())
        XCTFail("Expected privacy or consent refusal")
      } catch let error as AILiveEditingError {
        XCTAssertTrue(privateDraft)
        XCTAssertEqual(error, .privateRemoteContent)
      } catch let error as AIPublishingAssistantError {
        XCTAssertFalse(privateDraft)
        guard case .dataSharingConsentRequired = error else {
          XCTFail("Consent must fail before missingAPIKey: \(error)")
          continue
        }
      } catch { XCTFail("Unexpected error: \(error)") }
      let requests = await fixture.transport.capturedRequests()
      XCTAssertTrue(requests.isEmpty)
    }
  }

  func testStaleBufferSnapshotIsRejectedBeforeMissingCredentialAndTransport() async throws {
    let fixture = try fixture(remote: true, requiresAPIKey: true)
    defer { fixture.cleanup() }
    let stale = fixture.snapshot()
    _ = fixture.installBuffer("newer unflushed synthetic body", revision: stale.revision + 1)
    do {
      _ = try await fixture.store.aiStore.requestLiveEditing(snapshot: stale, operationID: UUID())
      XCTFail("Expected stale snapshot cancellation before credential lookup")
    } catch is CancellationError {} catch { XCTFail("Unexpected error: \(error)") }
    let requests = await fixture.transport.capturedRequests()
    XCTAssertTrue(requests.isEmpty)
  }

  func testStoreRejectsLateResponseAfterCancellationBufferDriftAndConsentRevocation() async throws {
    for change in ["cancel", "buffer", "consent"] {
      let gate = AIChatRequestBoundaryGate()
      let fixture = try fixture(remote: true, responseGate: gate)
      defer { fixture.cleanup() }
      let source = fixture.installBuffer("pending synthetic body", revision: 9)
      let operationID = UUID()
      let operation = Task {
        try await fixture.store.aiStore.requestLiveEditing(
          snapshot: source, operationID: operationID)
      }
      do { try await gate.waitUntilEntered() } catch {
        await gate.release()
        operation.cancel()
        _ = await operation.result
        throw error
      }
      switch change {
      case "cancel":
        fixture.store.aiStore.cancelLiveEditing(
          documentID: source.documentID, operationID: operationID)
      case "buffer":
        _ = fixture.installBuffer("changed synthetic body", revision: source.revision + 1)
      default: fixture.store.aiStore.revokeAIDataSharingConsent()
      }
      // The transport deliberately returns valid JSON even when cancelled.
      // The host must invalidate its late success rather than return a proposal.
      await gate.release()
      do {
        _ = try await operation.value
        XCTFail("Late response must fail closed after \(change)")
      } catch is CancellationError {} catch {
        XCTFail("Unexpected error after \(change): \(error)")
      }
      let requests = await fixture.transport.capturedRequests()
      XCTAssertEqual(requests.count, 1)
      XCTAssertNil(
        fixture.store.aiStore.currentAIRequestGeneration(.liveEditing(source.documentID)))
      XCTAssertEqual(
        fixture.store.draft(for: source.documentID)?.bodyMarkdown, "persisted fixture body")
    }
  }

  func testCancelFromPreviousOperationDoesNotStopNewRequestForSameDraft() async throws {
    let firstGate = AIChatRequestBoundaryGate()
    let nextGate = AIChatRequestBoundaryGate()
    let fixture = try fixture(responseGate: firstGate, nextResponseGate: nextGate)
    defer { fixture.cleanup() }
    let source = fixture.snapshot()
    let previousID = UUID()
    let previous = Task {
      try await fixture.store.ai.requestLiveEditing(snapshot: source, operationID: previousID)
    }
    defer { previous.cancel() }
    try await firstGate.waitUntilEntered()

    let next = Task {
      try await fixture.store.ai.requestLiveEditing(snapshot: source, operationID: UUID())
    }
    defer { next.cancel() }
    try await nextGate.waitUntilEntered()
    fixture.store.ai.cancelLiveEditing(documentID: source.documentID, operationID: previousID)
    await nextGate.release()

    do {
      _ = try await previous.value
      XCTFail("A new request on the same draft replaces the previous operation.")
    } catch is CancellationError {}
    let result = try await next.value
    XCTAssertEqual(result.snapshot, source)
  }

  private func fixture(
    remote: Bool = false, privateDraft: Bool = false, requiresAPIKey: Bool = false,
    grantConsent: Bool = true, responseGate: AIChatRequestBoundaryGate? = nil,
    nextResponseGate: AIChatRequestBoundaryGate? = nil
  ) throws -> LiveStoreFixture {
    let root = try TestWorkbenchFactory.temporaryDirectoryURL(prefix: "AILiveEditingStoreTests")
    let suite = "AILiveEditingStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let consent = AIDataSharingConsentStore(defaults: defaults)
    let config = AIProviderConfig(
      preset: remote ? .openAICompatible : .local,
      baseURL: remote ? "https://live-editing-fixture.example/v1" : "http://127.0.0.1:11434/v1",
      model: "live-editing-fixture", requiresAPIKey: requiresAPIKey)
    let connection = AIConnectionProfile(name: "Synthetic live editing", config: config)
    var profile = SiteProfile.defaultProfile
    profile.aiConnectionProfileID = connection.id
    profile.aiProviderConfig = config
    let draft = ArticleDraft(
      siteProfileID: profile.id, title: "Synthetic fixture", slug: "synthetic-fixture",
      visibility: privateDraft ? .private : .public, bodyMarkdown: "persisted fixture body")
    let snapshot = WorkbenchSnapshot(
      profiles: [profile], aiConnectionProfiles: [connection], activeProfileID: profile.id,
      drafts: [draft],
      softwareGuideSeedVersion: ArticleDraft.currentSoftwareGuideSeedVersion,
      releaseRecords: [])
    let transport = LiveStoreTransport(
      responseGate: responseGate, nextResponseGate: nextResponseGate)
    let keychain = KeychainTokenStore.inMemoryAI()
    let credentials = AICredentialStore(
      keychainTokenStore: keychain,
      localFileURL: root.appendingPathComponent("unused-credentials.json"),
      userDefaults: nil, defaultMode: .session)
    let persistenceURL = root.appendingPathComponent("workbench.json")
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(fileURL: persistenceURL),
      initialSnapshotSource: .preloaded(WorkbenchSnapshotLoadResult(snapshot: snapshot)),
      safeMode: true,
      knowledgeLibraryService: KnowledgeLibraryService(
        rootURL: root.appendingPathComponent("knowledge")),
      knowledgeStartsAutomaticServices: false,
      keychainTokenStore: keychain, aiCredentialStore: credentials,
      repositoryTokenStore: .inMemoryRepository(), deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)),
      aiDataSharingConsentStore: consent)
    if grantConsent {
      store.aiStore.grantAIDataSharingConsent(for: config, enablingRemoteAI: remote)
    }
    return LiveStoreFixture(
      store: store, draftID: draft.id, transport: transport, root: root,
      persistenceURL: persistenceURL, defaults: defaults, suite: suite)
  }

  @MainActor
  private struct LiveStoreFixture {
    let store: WorkbenchStore
    let draftID: UUID
    let transport: LiveStoreTransport
    let root: URL
    let persistenceURL: URL
    let defaults: UserDefaults
    let suite: String

    func snapshot() -> AILiveEditingSnapshot {
      let buffer = store.draftBodyEditorBuffer(for: draftID)
      return AILiveEditingSnapshot(
        documentID: draftID, revision: buffer.revision, text: buffer.bodyMarkdown,
        selectedRange: NSRange(location: buffer.bodyMarkdown.utf16.count, length: 0),
        isComposing: false)
    }

    func installBuffer(_ body: String, revision: UInt64) -> AILiveEditingSnapshot {
      // Isolate this request contract from debounce/recovery journal tests. This
      // is the same transient buffer read by the mounted editor, never a draft update.
      store.publishingStore.setDraftBodyEditorBuffer(
        DraftBodyEditorBuffer(
          draftID: draftID, bodyMarkdown: body, revision: revision, isDirty: true),
        for: draftID, notifyObservers: false)
      return snapshot()
    }

    func cleanup() {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }
  }
}

private actor LiveStoreTransport: AIChatTransport {
  let responseGate: AIChatRequestBoundaryGate?
  let nextResponseGate: AIChatRequestBoundaryGate?
  private var requests: [URLRequest] = []

  init(responseGate: AIChatRequestBoundaryGate?, nextResponseGate: AIChatRequestBoundaryGate?) {
    self.responseGate = responseGate
    self.nextResponseGate = nextResponseGate
  }

  func capturedRequests() -> [URLRequest] { requests }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    // Intentionally ignore cancellation and produce a late successful response.
    let gate = requests.count == 1 ? responseGate : nextResponseGate
    try? await gate?.suspend()
    let content = #"{"schemaVersion":1,"changes":[]}"#
    let data = try JSONSerialization.data(withJSONObject: [
      "model": "live-editing-fixture",
      "choices": [["message": ["role": "assistant", "content": content]]],
    ])
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    return (data, response)
  }
}

final class AILiveEditingHistoryTests: XCTestCase {
  private let documentID = UUID()
  private let writer = AILiveEditingParticipant(id: "writer", authorName: "Writer", role: .writer)
  private let assistant = AILiveEditingParticipant(
    id: "assistant", authorName: "Assistant", role: .assistant)
  private let secondAssistant = AILiveEditingParticipant(
    id: "other", authorName: "Other", role: .assistant)

  private func snapshot(
    _ text: String, _ revision: UInt64, selection: NSRange? = nil,
    composing: Bool = false, documentID: UUID? = nil
  ) -> AILiveEditingSnapshot {
    AILiveEditingSnapshot(
      documentID: documentID ?? self.documentID, revision: revision, text: text,
      selectedRange: selection ?? NSRange(location: text.utf16.count, length: 0),
      isComposing: composing)
  }

  private func proposal(_ location: Int, _ original: String, _ replacement: String)
    -> AIStructuredEditProposal
  {
    AIStructuredEditProposal(
      id: UUID().uuidString,
      range: AIStructuredEditSourceRange(location: location, length: original.utf16.count),
      originalText: original, replacementText: replacement, reason: "Synthetic correction",
      category: .clarity, confidence: 1)
  }

  private func recorded() -> AILiveEditingHistory {
    var history = AILiveEditingHistory()
    history.bind(snapshot: snapshot("bad middle tail", 1))
    XCTAssertTrue(
      history.record(
        proposals: [proposal(0, "bad", "good")], participant: assistant,
        before: snapshot("bad middle tail", 1), after: snapshot("good middle tail", 2)))
    return history
  }

  func testMarkedTextIsNotAttributedAndOnlyFinalCommitConflictsTheAffectedRecord() throws {
    var history = recorded()
    XCTAssertFalse(
      history.observe(
        snapshot("pinyin middle tail", 3, composing: true),
        origin: .user, participant: writer))
    XCTAssertEqual(history.entries.count, 1)
    XCTAssertEqual(history.entries[0].state, .available)
    XCTAssertTrue(
      history.observe(snapshot("good middle tail", 4), origin: .user, participant: writer))
    XCTAssertEqual(history.entries.count, 1)
    XCTAssertFalse(
      history.observe(
        snapshot("zhongwen middle tail", 5, composing: true),
        origin: .user, participant: writer))
    XCTAssertTrue(
      history.observe(snapshot("中文 middle tail", 6), origin: .user, participant: writer))
    XCTAssertEqual(history.entries.count, 2)
    XCTAssertEqual(history.entries[0].state, .conflicted)
    XCTAssertEqual(history.entries[1].insertedCharacterCount, 2)
    XCTAssertEqual(history.entries[1].removedCharacterCount, 4)
  }

  func testAttachingDuringCompositionWaitsForACommittedBaseline() {
    var history = AILiveEditingHistory()
    history.bind(snapshot: snapshot("preedit", 1, composing: true))
    XCTAssertNil(history.documentID)
    XCTAssertFalse(history.observe(snapshot("提交", 2), origin: .user, participant: writer))
    XCTAssertEqual(history.documentID, documentID)
    XCTAssertTrue(history.entries.isEmpty)
  }

  func testSelectiveUndoPreservesLaterNonoverlappingWriterChangeAndNativeCommit() throws {
    var history = recorded()
    let id = try XCTUnwrap(history.entries.first?.id)
    let current = snapshot("good middle TAIL", 3)
    XCTAssertTrue(history.observe(current, origin: .user, participant: writer))
    let plan = try XCTUnwrap(history.prepareUndo(entryID: id, currentSnapshot: current))
    XCTAssertEqual(plan.application.text, "bad middle TAIL")
    XCTAssertEqual(plan.proposals.count, 1)
    XCTAssertEqual(plan.proposals[0].originalText, "good")
    XCTAssertEqual(history.entries.first?.state, .available)
    XCTAssertFalse(history.commitUndo(plan, afterSnapshot: current))
    XCTAssertEqual(history.entries.first?.state, .available)
    XCTAssertTrue(history.commitUndo(plan, afterSnapshot: snapshot("bad middle TAIL", 4)))
    XCTAssertEqual(history.entries.first?.state, .undone)
    XCTAssertEqual(history.latestAvailableEntry(for: writer.id)?.state, .available)
    XCTAssertFalse(history.commitUndo(plan, afterSnapshot: snapshot("bad middle TAIL", 5)))
  }

  func testTouchingInsertionAndOverlapDisableUndo() throws {
    for text in ["good! middle tail", "gooD middle tail", "!good middle tail"] {
      var history = recorded()
      let id = try XCTUnwrap(history.entries.first?.id)
      let current = snapshot(text, 3)
      history.observe(current, origin: .user, participant: writer)
      XCTAssertEqual(history.entries.first?.state, .conflicted)
      XCTAssertNil(history.prepareUndo(entryID: id, currentSnapshot: current))
    }
  }

  func testEditsBeforeOperationRebaseAndFilterByParticipant() throws {
    var history = AILiveEditingHistory()
    let initial = snapshot("prefix bad tail", 1)
    history.bind(snapshot: initial)
    XCTAssertTrue(
      history.record(
        proposals: [proposal(7, "bad", "good")], participant: assistant,
        before: initial, after: snapshot("prefix good tail", 2)))
    let id = try XCTUnwrap(history.entries.first?.id)
    history.observe(snapshot("new prefix good tail", 3), origin: .user, participant: writer)
    XCTAssertEqual(history.entries.first?.projectedRanges, [NSRange(location: 11, length: 4)])
    XCTAssertTrue(
      history.record(
        proposals: [proposal(16, "tail", "TAIL")], participant: secondAssistant,
        before: snapshot("new prefix good tail", 3), after: snapshot("new prefix good TAIL", 4)))
    XCTAssertEqual(history.latestAvailableEntry(for: assistant.id)?.id, id)
    XCTAssertEqual(
      history.latestAvailableEntry(for: secondAssistant.id)?.participant, secondAssistant)
    XCTAssertEqual(
      history.prepareUndo(entryID: id, currentSnapshot: snapshot("new prefix good TAIL", 4))?
        .application.text,
      "new prefix bad TAIL")
  }

  func testDeletionInverseAndCaretInsideReplacementMapSafely() throws {
    var history = AILiveEditingHistory()
    history.bind(snapshot: snapshot("😀 bad end", 1))
    XCTAssertTrue(
      history.record(
        proposals: [proposal(3, "bad", "")], participant: assistant,
        before: snapshot("😀 bad end", 1), after: snapshot("😀  end", 2)))
    let id = try XCTUnwrap(history.entries.first?.id)
    let current = snapshot("😀  end", 2, selection: NSRange(location: 3, length: 0))
    history.observe(current, origin: .user, participant: writer)
    let plan = try XCTUnwrap(history.prepareUndo(entryID: id, currentSnapshot: current))
    XCTAssertEqual(plan.application.text, "😀 bad end")
    XCTAssertEqual(plan.application.selectedRange, NSRange(location: 6, length: 0))
    XCTAssertEqual(history.entries.first?.insertedCharacterCount, 0)
    XCTAssertEqual(history.entries.first?.removedCharacterCount, 3)
  }

  func testEmojiAndDecomposedUnicodeCountsAndExactSource() throws {
    var history = AILiveEditingHistory()
    let before = snapshot("e\u{301} text", 1)
    let after = snapshot("👨‍👩‍👧‍👦 text", 2)
    history.bind(snapshot: before)
    XCTAssertFalse(
      history.record(
        proposals: [proposal(0, "é", "😀")], participant: assistant,
        before: before, after: snapshot("😀 text", 2)))
    XCTAssertTrue(
      history.record(
        proposals: [proposal(0, "e\u{301}", "👨‍👩‍👧‍👦")], participant: assistant,
        before: before, after: after))
    XCTAssertEqual(history.entries.first?.insertedCharacterCount, 1)
    XCTAssertEqual(history.entries.first?.removedCharacterCount, 1)
    let id = try XCTUnwrap(history.entries.first?.id)
    XCTAssertEqual(
      history.prepareUndo(entryID: id, currentSnapshot: after)?.application.text.utf16.map { $0 },
      before.text.utf16.map { $0 })
  }

  func testSourceDocumentRevisionCompositionAndStalePlanAreRejected() throws {
    var history = recorded()
    let id = try XCTUnwrap(history.entries.first?.id)
    let current = snapshot("good middle tail", 2)
    let plan = try XCTUnwrap(history.prepareUndo(entryID: id, currentSnapshot: current))
    XCTAssertNil(history.prepareUndo(entryID: id, currentSnapshot: snapshot(current.text, 3)))
    XCTAssertNil(
      history.prepareUndo(
        entryID: id, currentSnapshot: snapshot(current.text, 2, documentID: UUID())))
    XCTAssertNil(
      history.prepareUndo(entryID: id, currentSnapshot: snapshot(current.text, 2, composing: true)))
    XCTAssertNil(history.prepareUndo(entryID: id, currentSnapshot: snapshot("wrong", 2)))
    history.observe(snapshot("good middle TAIL", 3), origin: .user, participant: writer)
    XCTAssertFalse(history.commitUndo(plan, afterSnapshot: snapshot(plan.application.text, 4)))
    XCTAssertEqual(history.entries.first?.state, .available)
  }

  func testCoalescesContiguousWriterTypingAndBoundsRecords() throws {
    var history = AILiveEditingHistory(maximumEntries: 2)
    history.bind(snapshot: snapshot("", 1))
    let time = Date(timeIntervalSince1970: 1_000)
    history.observe(snapshot("a", 2), origin: .user, participant: writer, timestamp: time)
    history.observe(
      snapshot("ab", 3), origin: .user, participant: writer, timestamp: time.addingTimeInterval(0.1)
    )
    XCTAssertEqual(history.entries.count, 1)
    XCTAssertEqual(history.entries[0].insertedCharacterCount, 2)
    let id = history.entries[0].id
    XCTAssertEqual(
      history.prepareUndo(entryID: id, currentSnapshot: snapshot("ab", 3))?.application.text, "")
    history.observe(
      snapshot("ab x", 4), origin: .user, participant: writer, timestamp: time.addingTimeInterval(3)
    )
    history.observe(
      snapshot("ab x y", 5), origin: .user, participant: writer,
      timestamp: time.addingTimeInterval(6))
    XCTAssertEqual(history.entries.count, 2)
    XCTAssertFalse(history.entries.contains { $0.id == id })
  }

  func testSystemUndoHasNoInventedAttributionAndDocumentSwitchClearsHistory() throws {
    var history = recorded()
    history.observe(snapshot("bad middle tail", 3), origin: .system, participant: writer)
    XCTAssertEqual(history.entries.count, 1)
    XCTAssertEqual(history.entries[0].state, .conflicted)
    XCTAssertFalse(
      history.observe(snapshot("fresh", 1, documentID: UUID()), origin: .user, participant: writer))
    XCTAssertTrue(history.entries.isEmpty)
  }

  func testMultipleInverseRangesAccountForCumulativeDeltas() throws {
    var history = AILiveEditingHistory()
    let before = snapshot("bad gap wrong end", 1)
    let after = snapshot("excellent gap ok end", 2)
    history.bind(snapshot: before)
    XCTAssertTrue(
      history.record(
        proposals: [proposal(8, "wrong", "ok"), proposal(0, "bad", "excellent")],
        participant: assistant,
        before: before, after: after))
    XCTAssertEqual(
      history.entries[0].projectedRanges,
      [NSRange(location: 0, length: 9), NSRange(location: 14, length: 2)])
    let plan = try XCTUnwrap(
      history.prepareUndo(entryID: history.entries[0].id, currentSnapshot: after))
    XCTAssertEqual(plan.application.text, before.text)
  }

  func testAdjacentAdmittedChangesMergeIntoOneUnambiguousInverse() throws {
    var history = AILiveEditingHistory()
    let before = snapshot("badwrong end", 1)
    let after = snapshot(" end", 2)
    history.bind(snapshot: before)
    XCTAssertTrue(
      history.record(
        proposals: [proposal(0, "bad", ""), proposal(3, "wrong", "")], participant: assistant,
        before: before, after: after))
    let id = try XCTUnwrap(history.entries.first?.id)
    let plan = try XCTUnwrap(history.prepareUndo(entryID: id, currentSnapshot: after))
    XCTAssertEqual(plan.proposals.count, 1)
    XCTAssertEqual(plan.proposals[0].replacementText, "badwrong")
    XCTAssertEqual(plan.application.text, before.text)
  }

  func testOversizeAndInvalidScalarObservationsFailClosed() throws {
    var history = recorded()
    XCTAssertFalse(
      history.observe(
        snapshot(String(repeating: "a", count: 16_385), 3), origin: .user, participant: writer))
    XCTAssertEqual(history.entries[0].state, .conflicted)
    history.bind(snapshot: snapshot("😀", 1, selection: NSRange(location: 1, length: 0)))
    XCTAssertNil(history.documentID)
    XCTAssertTrue(history.entries.isEmpty)
  }
}

final class AILiveEditingHistoryNoOpTests: XCTestCase {
  func testCoalescedInsertThenDeleteRemovesNetNoChangeOperation() throws {
    let documentID = UUID()
    let writer = AILiveEditingParticipant(id: "writer", authorName: "Writer", role: .writer)
    func snapshot(_ text: String, _ revision: UInt64) -> AILiveEditingSnapshot {
      AILiveEditingSnapshot(
        documentID: documentID, revision: revision, text: text,
        selectedRange: NSRange(location: text.utf16.count, length: 0), isComposing: false)
    }
    let baseline = snapshot("draft ", 1)
    var history = AILiveEditingHistory()
    history.bind(snapshot: baseline)
    let time = Date(timeIntervalSince1970: 1_000)
    XCTAssertTrue(
      history.observe(
        snapshot("draft 😀", 2), origin: .user, participant: writer, timestamp: time))
    let entryID = try XCTUnwrap(history.entries.first?.id)
    let restored = snapshot("draft ", 3)
    XCTAssertTrue(
      history.observe(
        restored, origin: .user, participant: writer, timestamp: time.addingTimeInterval(0.1)))
    XCTAssertTrue(history.entries.isEmpty)
    XCTAssertNil(history.latestAvailableEntry(for: writer.id))
    XCTAssertNil(history.prepareUndo(entryID: entryID, currentSnapshot: restored))
    XCTAssertTrue(
      history.observe(
        snapshot("draft next", 4), origin: .user, participant: writer,
        timestamp: time.addingTimeInterval(0.2)))
    XCTAssertEqual(history.entries.count, 1)
    XCTAssertEqual(history.entries[0].insertedCharacterCount, 4)
    XCTAssertEqual(history.entries[0].removedCharacterCount, 0)
  }
}
