import Foundation

/// An editor snapshot, including unsaved text. Revision must advance on each text mutation.
public struct AILiveEditingSnapshot: Equatable, Sendable {
  public let documentID: UUID
  public let revision: UInt64
  public let text: String
  public let selectedRange: NSRange
  public let isComposing: Bool

  public init(
    documentID: UUID, revision: UInt64, text: String,
    selectedRange: NSRange, isComposing: Bool
  ) {
    self.documentID = documentID
    self.revision = revision
    self.text = text
    self.selectedRange = selectedRange
    self.isComposing = isComposing
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.hasSameSource(as: rhs) && lhs.selectedRange == rhs.selectedRange
      && lhs.isComposing == rhs.isComposing
  }

  fileprivate func hasSameSource(as other: Self) -> Bool {
    documentID == other.documentID && revision == other.revision
      && text.utf16.elementsEqual(other.text.utf16)
  }
}

public enum AILiveEditingOrigin: String, Sendable {
  case user, ai, system
}

public struct AILiveEditingRequestTicket: Equatable, Sendable {
  public let id: UUID
  public let generation: UInt64
  public let snapshot: AILiveEditingSnapshot
  public let requestIndex: Int
}

/// Local attribution only; this is not an arbitrary-operation undo record.
public struct AILiveEditingOperation: Equatable, Sendable {
  public let id: UUID
  public let requestID: UUID
  public let documentID: UUID
  public let sourceRevision: UInt64
  public let author: AILiveEditingOrigin
  public let proposalIDs: [String]
}

public struct AILiveEditingApplication: Equatable, Sendable {
  public let text: String
  public let selectedRange: NSRange
  public let operation: AILiveEditingOperation
}

public enum AILiveEditingRejection: Equatable, Sendable {
  case staleSource
  case composing
  case invalidSelection
  case textTooLarge
  case tooManyChanges
  case patchTooLarge
  case invalidScalarBoundary(String)
  case selectionConflict(String)
  case invalidProposal(AIStructuredEditValidationError)
}

public enum AILiveEditingIgnoredResponse: Equatable, Sendable {
  case inactiveSession
  case obsoleteTicket
}

public enum AILiveEditingResponseResult: Equatable, Sendable {
  case applied(AILiveEditingApplication)
  case noChanges
  case rejected(AILiveEditingRejection)
  case ignored(AILiveEditingIgnoredResponse)
}

public enum AILiveEditingStatus: Equatable, Sendable {
  case idle, running, paused, cancelled, budgetExhausted, requestFailed, invalidBudget
}

/// Pure, single-flight admission state. The UI owns debounce, networking and the atomic
/// editor transaction. Call `observe` for all editor changes, and apply an admitted result
/// synchronously against the `currentSnapshot` supplied to `finishResponse`.
public struct AILiveEditingSession: Sendable {
  public static let maximumTextUTF16Count = 100_000
  public static let maximumChangeCount = 100
  public static let maximumPatchUTF16Count = 20_000
  public static let maximumSessionRequests = 100

  public private(set) var status: AILiveEditingStatus = .idle
  public private(set) var generation: UInt64 = 0
  public private(set) var requestsStarted = 0
  public private(set) var maximumRequests = 0
  public private(set) var inFlightTicket: AILiveEditingRequestTicket?
  public var isActive: Bool { status == .running }
  public var hasPendingSnapshot: Bool { pendingSnapshot != nil }

  private var latestSnapshot: AILiveEditingSnapshot?
  private var pendingSnapshot: AILiveEditingSnapshot?
  private var lastRequestedSnapshot: AILiveEditingSnapshot?

  public init() {}

  /// Explicit start is the only way to resume a paused, failed or exhausted session.
  /// A new start resets the budget and invalidates every ticket from the previous run.
  public mutating func start(snapshot: AILiveEditingSnapshot, maximumRequests: Int) {
    guard advanceGeneration() else { return }
    self.maximumRequests = max(0, min(maximumRequests, Self.maximumSessionRequests))
    requestsStarted = 0
    inFlightTicket = nil
    lastRequestedSnapshot = nil
    latestSnapshot = snapshot
    pendingSnapshot = nil
    guard maximumRequests > 0 else {
      status = .invalidBudget
      return
    }
    status = .running
    pendingSnapshot = snapshot
  }

  public mutating func observe(_ snapshot: AILiveEditingSnapshot, origin: AILiveEditingOrigin) {
    guard isActive else { return }
    guard snapshot.documentID == latestSnapshot?.documentID else {
      pause()
      return
    }
    let previous = latestSnapshot
    latestSnapshot = snapshot
    guard origin == .user else {
      // AI-origin notifications never create a follow-up request, including when
      // AppKit reports more than one notification for an admitted transaction.
      pendingSnapshot = nil
      return
    }
    if previous.map({ !snapshot.text.utf16.elementsEqual($0.text.utf16) }) ?? true {
      pendingSnapshot = snapshot
    } else if pendingSnapshot != nil {
      // Composition/selection changes refresh an already pending text mutation.
      pendingSnapshot = snapshot
    }
  }

  /// A blocked or already-attempted snapshot is consumed without spending a request.
  /// A composition in progress remains pending until an observation ends composition.
  public mutating func beginRequest() -> AILiveEditingRequestTicket? {
    guard isActive, inFlightTicket == nil, let snapshot = pendingSnapshot else { return nil }
    guard !snapshot.isComposing else { return nil }
    pendingSnapshot = nil
    guard
      snapshot.text.utf16.count <= Self.maximumTextUTF16Count,
      Self.isValidSelection(snapshot.selectedRange, in: snapshot.text),
      lastRequestedSnapshot?.hasSameSource(as: snapshot) != true
    else { return nil }
    guard requestsStarted < maximumRequests else {
      status = .budgetExhausted
      return nil
    }
    requestsStarted += 1
    let ticket = AILiveEditingRequestTicket(
      id: UUID(), generation: generation, snapshot: snapshot, requestIndex: requestsStarted)
    lastRequestedSnapshot = snapshot
    inFlightTicket = ticket
    return ticket
  }

  public mutating func finishResponse(
    _ ticket: AILiveEditingRequestTicket,
    currentSnapshot: AILiveEditingSnapshot,
    proposals: [AIStructuredEditProposal]
  ) -> AILiveEditingResponseResult {
    guard isActive else { return .ignored(.inactiveSession) }
    guard ticket.generation == generation, inFlightTicket == ticket else {
      return .ignored(.obsoleteTicket)
    }
    inFlightTicket = nil
    // Budget exhaustion never invalidates the final authorized response.
    defer {
      if requestsStarted >= maximumRequests {
        status = .budgetExhausted
        pendingSnapshot = nil
      }
    }
    guard ticket.snapshot.hasSameSource(as: currentSnapshot) else {
      return .rejected(.staleSource)
    }
    guard !currentSnapshot.isComposing else { return .rejected(.composing) }
    guard currentSnapshot.text.utf16.count <= Self.maximumTextUTF16Count else {
      return .rejected(.textTooLarge)
    }
    guard Self.isValidSelection(currentSnapshot.selectedRange, in: currentSnapshot.text) else {
      return .rejected(.invalidSelection)
    }
    guard !proposals.isEmpty else { return .noChanges }
    guard proposals.count <= Self.maximumChangeCount else { return .rejected(.tooManyChanges) }
    var patchCount = 0
    for proposal in proposals {
      // Bound allocations and arithmetic before invoking the shared patch service.
      let removedCount = proposal.originalText.utf16.count
      let addedCount = proposal.replacementText.utf16.count
      guard removedCount <= Self.maximumPatchUTF16Count - patchCount else {
        return .rejected(.patchTooLarge)
      }
      patchCount += removedCount
      guard addedCount <= Self.maximumPatchUTF16Count - patchCount else {
        return .rejected(.patchTooLarge)
      }
      patchCount += addedCount
    }
    let document = AIStructuredEditDocument(changes: proposals)
    do {
      try AIStructuredEditValidator.validate(document, against: currentSnapshot.text)
      for proposal in proposals {
        let range = proposal.range.nsRange
        guard Self.isScalarBoundary(range.location, in: currentSnapshot.text),
          Self.isScalarBoundary(range.location + range.length, in: currentSnapshot.text)
        else { return .rejected(.invalidScalarBoundary(proposal.id)) }
        // Swift String equality permits canonical Unicode equivalence. Executable
        // UTF-16 patches require the exact code-unit sequence, not just equivalent text.
        let original = (currentSnapshot.text as NSString).substring(with: range)
        guard original.utf16.elementsEqual(proposal.originalText.utf16) else {
          return .rejected(.invalidProposal(.originalTextChanged(proposal.id)))
        }
        let isIdleCaretContinuation =
          range.length == 0
          && ticket.snapshot.selectedRange.length == 0
          && currentSnapshot.selectedRange == ticket.snapshot.selectedRange
          && range.location == ticket.snapshot.selectedRange.location
        if range.length == 0
          || Self.touchesSelection(range, selection: currentSnapshot.selectedRange),
          !isIdleCaretContinuation
        {
          return .rejected(.selectionConflict(proposal.id))
        }
      }
      let review = AIStructuredEditReviewService.acceptingAll(
        in: AIStructuredEditReviewService.initialReview(for: document))
      let result = try AIStructuredEditReviewService.apply(review, to: currentSnapshot.text)
      guard result.finalBody.utf16.count <= Self.maximumTextUTF16Count else {
        return .rejected(.textTooLarge)
      }
      guard !result.finalBody.utf16.elementsEqual(currentSnapshot.text.utf16) else {
        return .noChanges
      }
      let selection = Self.mappedSelection(currentSnapshot.selectedRange, proposals: proposals)
      // A response consumes only its own snapshot. A newer observed user mutation
      // remains queued on stale rejection above; an admitted AI edit has no loop.
      pendingSnapshot = nil
      return .applied(
        AILiveEditingApplication(
          text: result.finalBody,
          selectedRange: selection,
          operation: AILiveEditingOperation(
            id: UUID(), requestID: ticket.id, documentID: currentSnapshot.documentID,
            sourceRevision: currentSnapshot.revision, author: .ai, proposalIDs: result.acceptedIDs))
      )
    } catch let error as AIStructuredEditValidationError {
      return .rejected(.invalidProposal(error))
    } catch {
      // All proposal IDs originate from the validated document above.
      return .rejected(.invalidProposal(.invalidJSONContract))
    }
  }

  /// Network/parse failures stop the run; explicit start is required to retry.
  @discardableResult
  public mutating func failRequest(_ ticket: AILiveEditingRequestTicket) -> Bool {
    guard isActive, ticket.generation == generation, inFlightTicket == ticket else { return false }
    invalidate(status: .requestFailed)
    return true
  }

  public mutating func pause() { invalidate(status: .paused) }
  public mutating func cancel() { invalidate(status: .cancelled) }

  private mutating func invalidate(status: AILiveEditingStatus) {
    guard advanceGeneration() else { return }
    inFlightTicket = nil
    pendingSnapshot = nil
    self.status = status
  }

  private mutating func advanceGeneration() -> Bool {
    let (next, overflow) = generation.addingReportingOverflow(1)
    guard !overflow else {
      status = .cancelled
      inFlightTicket = nil
      pendingSnapshot = nil
      return false
    }
    generation = next
    return true
  }

  private static func isValidSelection(_ range: NSRange, in text: String) -> Bool {
    let count = text.utf16.count
    guard range.location >= 0, range.length >= 0, range.location <= count,
      range.length <= count - range.location
    else { return false }
    return isScalarBoundary(range.location, in: text)
      && isScalarBoundary(range.location + range.length, in: text)
  }

  private static func isScalarBoundary(_ offset: Int, in text: String) -> Bool {
    guard offset >= 0, offset <= text.utf16.count else { return false }
    let index = text.utf16.index(text.utf16.startIndex, offsetBy: offset)
    return index.samePosition(in: text.unicodeScalars) != nil
  }

  private static func touchesSelection(_ edit: NSRange, selection: NSRange) -> Bool {
    let end = edit.location + edit.length
    let selectionEnd = selection.location + selection.length
    // Boundaries are intentionally protected: edits beside the caret can disrupt
    // typing, and insertions at either selection edge change what is selected.
    return edit.location <= selectionEnd && end >= selection.location
  }

  private static func mappedSelection(
    _ selection: NSRange, proposals: [AIStructuredEditProposal]
  ) -> NSRange {
    var location = selection.location
    for proposal in proposals {
      let range = proposal.range
      if range.location + range.length < selection.location
        || (range.length == 0 && selection.length == 0 && range.location == selection.location)
      {
        location += proposal.replacementText.utf16.count - range.length
      }
    }
    return NSRange(location: location, length: selection.length)
  }
}
