import Foundation

public struct AILiveEditingParticipant: Equatable, Sendable {
  public enum Role: String, Sendable { case writer, assistant }
  public let id: String
  public let authorName: String
  public let role: Role

  public init(id: String, authorName: String, role: Role) {
    self.id = id
    self.authorName = authorName
    self.role = role
  }
}

public enum AILiveEditingHistoryState: String, Sendable { case available, conflicted, undone }

public struct AILiveEditingHistoryEntry: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let participant: AILiveEditingParticipant
  public fileprivate(set) var timestamp: Date
  /// Counts extended grapheme clusters in the actual inserted/removed fragments.
  public fileprivate(set) var insertedCharacterCount: Int
  public fileprivate(set) var removedCharacterCount: Int
  public fileprivate(set) var projectedRanges: [NSRange]
  public fileprivate(set) var state: AILiveEditingHistoryState
}

public struct AILiveEditingUndoPlan: Sendable {
  public let entryID: UUID
  public let expectedSnapshot: AILiveEditingSnapshot
  public let proposals: [AIStructuredEditProposal]
  public let application: AILiveEditingApplication
  fileprivate let generation: UUID
}

/// In-memory attribution and selective inverse patches for one open document.
/// Native editor transactions own mutation and UndoManager; preparation never commits.
/// Any unknown overlapping or boundary-touching edit permanently conflicts a record.
public struct AILiveEditingHistory: Sendable {
  public static let maximumTextUTF16Count = 16_384
  public static let maximumEntryCount = 100
  public private(set) var entries: [AILiveEditingHistoryEntry] = []
  public let maximumEntries: Int
  public var documentID: UUID? { latest?.documentID }

  private struct Edit: Sendable {
    var range: NSRange
    let removed: String
    let inserted: String
  }
  private var edits: [UUID: [Edit]] = [:]
  private var latest: AILiveEditingSnapshot?
  private var generation = UUID()
  private var coalescibleID: UUID?

  public init(maximumEntries: Int = 100) {
    self.maximumEntries = max(1, min(maximumEntries, Self.maximumEntryCount))
  }

  /// Rebinding always clears text fragments and attribution, including on document switch.
  public mutating func bind(snapshot: AILiveEditingSnapshot) {
    entries.removeAll()
    edits.removeAll()
    latest = Self.valid(snapshot) && !snapshot.isComposing ? snapshot : nil
    generation = UUID()
    coalescibleID = nil
  }

  /// System/native undo changes are observed without inventing a participant attribution.
  @discardableResult
  public mutating func observe(
    _ snapshot: AILiveEditingSnapshot, origin: AILiveEditingOrigin,
    participant: AILiveEditingParticipant? = nil, timestamp: Date = Date()
  ) -> Bool {
    // Keep the last committed baseline through marked text. The final commit
    // becomes one writer operation; cancelled preedit creates no attribution.
    guard !snapshot.isComposing else {
      coalescibleID = nil
      return false
    }
    guard let previous = latest, previous.documentID == snapshot.documentID else {
      bind(snapshot: snapshot)
      return false
    }
    guard Self.valid(snapshot) else {
      conflictAll()
      latest = nil
      return false
    }
    if Self.exact(previous.text, snapshot.text) {
      guard snapshot.revision >= previous.revision else {
        conflictAll()
        latest = snapshot
        return false
      }
      latest = snapshot
      generation = UUID()
      return true
    }
    guard snapshot.revision > previous.revision else {
      conflictAll()
      latest = snapshot
      return false
    }
    let delta = Self.delta(from: previous.text, to: snapshot.text)
    // Coalesce only consecutive contiguous writer changes. Reconstruct a bounded
    // baseline from the last local inverse; no search or guessed attribution.
    var merged: Edit?
    var mergedID: UUID?
    if origin == .user, let participant, let id = coalescibleID,
      let entry = entries.last, entry.id == id, entry.participant == participant,
      entry.state == .available, timestamp.timeIntervalSince(entry.timestamp) >= 0,
      timestamp.timeIntervalSince(entry.timestamp) <= 1,
      let oldEdits = edits[id], oldEdits.count == 1, let old = oldEdits.first,
      Self.touches(old.range, delta.range),
      delta.range.location >= old.range.location,
      delta.range.location + delta.range.length <= old.range.location + old.range.length,
      let baseline = Self.replacing(previous.text, range: old.range, with: old.removed)
    {
      merged = Self.delta(from: baseline, to: snapshot.text)
      mergedID = id
    }
    rebase(through: [delta], excluding: mergedID)
    latest = snapshot
    generation = UUID()
    coalescibleID = nil
    if let merged, let id = mergedID, let index = entries.indices.last {
      if Self.exact(merged.removed, merged.inserted) {
        entries.remove(at: index)
        edits.removeValue(forKey: id)
        return true
      }
      let projected = Edit(
        range: NSRange(location: merged.range.location, length: merged.inserted.utf16.count),
        removed: merged.removed, inserted: merged.inserted)
      edits[id] = [projected]
      entries[index].timestamp = timestamp
      entries[index].insertedCharacterCount = merged.inserted.count
      entries[index].removedCharacterCount = merged.removed.count
      entries[index].projectedRanges = [projected.range]
      coalescibleID = id
    } else if origin == .user, let participant {
      coalescibleID = append([delta], participant: participant, timestamp: timestamp)
    }
    return true
  }

  /// Record only after a successful native application of known validated proposals.
  @discardableResult
  public mutating func record(
    proposals: [AIStructuredEditProposal], participant: AILiveEditingParticipant,
    before: AILiveEditingSnapshot, after: AILiveEditingSnapshot, timestamp: Date = Date()
  ) -> Bool {
    guard let latest, latest == before, Self.valid(before), Self.valid(after),
      before.documentID == after.documentID, after.revision > before.revision,
      !before.isComposing, !after.isComposing,
      !proposals.isEmpty, proposals.count <= AILiveEditingService.maximumChanges
    else { return false }
    do {
      try AIStructuredEditValidator.validate(
        AIStructuredEditDocument(changes: proposals), against: before.text)
    } catch {
      return false
    }
    let sorted = proposals.sorted { $0.range.location < $1.range.location }
    var changes: [Edit] = []
    var priorEnd: Int?
    var priorStart: Int?
    for proposal in sorted {
      let range = proposal.range.nsRange
      guard Self.valid(range, in: before.text),
        priorEnd.map({ range.location >= $0 }) ?? true,
        priorStart != range.location,
        proposal.replacementText.utf16.count <= Self.maximumTextUTF16Count,
        Self.exact((before.text as NSString).substring(with: range), proposal.originalText)
      else { return false }
      priorEnd = range.location + range.length
      priorStart = range.location
      if let last = changes.last, last.range.location + last.range.length == range.location {
        // Adjacent admitted edits share one inverse hunk. Adjacent deletions
        // would otherwise produce ambiguous duplicate insertion anchors.
        changes[changes.count - 1] = Edit(
          range: NSRange(location: last.range.location, length: last.range.length + range.length),
          removed: last.removed + proposal.originalText,
          inserted: last.inserted + proposal.replacementText)
      } else {
        changes.append(
          Edit(range: range, removed: proposal.originalText, inserted: proposal.replacementText))
      }
    }
    guard let final = Self.applying(changes, to: before.text), Self.exact(final, after.text),
      !Self.exact(before.text, after.text)
    else { return false }
    rebase(through: changes)
    self.latest = after
    generation = UUID()
    coalescibleID = nil
    append(changes, participant: participant, timestamp: timestamp)
    return true
  }

  public func latestAvailableEntry(for participantID: String) -> AILiveEditingHistoryEntry? {
    entries.last { $0.participant.id == participantID && $0.state == .available }
  }

  public func prepareUndo(
    entryID: UUID, currentSnapshot: AILiveEditingSnapshot
  ) -> AILiveEditingUndoPlan? {
    guard let latest, latest == currentSnapshot, Self.valid(currentSnapshot),
      !currentSnapshot.isComposing,
      entries.contains(where: { $0.id == entryID && $0.state == .available }),
      let recorded = edits[entryID], !recorded.isEmpty
    else { return nil }
    var inverse: [Edit] = []
    var proposals: [AIStructuredEditProposal] = []
    for (index, edit) in recorded.enumerated() {
      guard Self.valid(edit.range, in: currentSnapshot.text),
        Self.exact((currentSnapshot.text as NSString).substring(with: edit.range), edit.inserted)
      else { return nil }
      inverse.append(Edit(range: edit.range, removed: edit.inserted, inserted: edit.removed))
      proposals.append(
        AIStructuredEditProposal(
          id: "history-\(entryID.uuidString)-\(index)",
          range: AIStructuredEditSourceRange(edit.range),
          originalText: edit.inserted, replacementText: edit.removed,
          reason: "Undo local operation", category: .clarity, confidence: 1))
    }
    guard let final = Self.applying(inverse, to: currentSnapshot.text),
      final.utf16.count <= Self.maximumTextUTF16Count,
      !Self.exact(final, currentSnapshot.text)
    else { return nil }
    let selection = Self.mapSelection(currentSnapshot.selectedRange, through: inverse)
    guard Self.valid(selection, in: final) else { return nil }
    return AILiveEditingUndoPlan(
      entryID: entryID, expectedSnapshot: currentSnapshot, proposals: proposals,
      application: AILiveEditingApplication(
        text: final, selectedRange: selection,
        operation: AILiveEditingOperation(
          id: UUID(), requestID: UUID(), documentID: currentSnapshot.documentID,
          sourceRevision: currentSnapshot.revision, author: .user,
          proposalIDs: proposals.map(\.id))), generation: generation)
  }

  /// A failed native apply leaves this ledger untouched. Never call observe first.
  @discardableResult
  public mutating func commitUndo(
    _ plan: AILiveEditingUndoPlan, afterSnapshot: AILiveEditingSnapshot
  ) -> Bool {
    guard generation == plan.generation, latest == plan.expectedSnapshot,
      let verified = prepareUndo(entryID: plan.entryID, currentSnapshot: plan.expectedSnapshot),
      Self.exact(verified.application.text, plan.application.text),
      Self.valid(afterSnapshot), !afterSnapshot.isComposing,
      afterSnapshot.documentID == plan.expectedSnapshot.documentID,
      afterSnapshot.revision > plan.expectedSnapshot.revision,
      Self.exact(afterSnapshot.text, plan.application.text),
      afterSnapshot.selectedRange == plan.application.selectedRange,
      let index = entries.firstIndex(where: { $0.id == plan.entryID })
    else { return false }
    let inverse = plan.proposals.map {
      Edit(range: $0.range.nsRange, removed: $0.originalText, inserted: $0.replacementText)
    }
    rebase(through: inverse, excluding: plan.entryID)
    entries[index].state = .undone
    entries[index].projectedRanges = []
    edits.removeValue(forKey: plan.entryID)
    latest = afterSnapshot
    generation = UUID()
    coalescibleID = nil
    return true
  }

  @discardableResult
  private mutating func append(
    _ changes: [Edit], participant: AILiveEditingParticipant, timestamp: Date
  ) -> UUID {
    let id = UUID()
    var shift = 0
    let projected = changes.map { change -> Edit in
      defer { shift += change.inserted.utf16.count - change.range.length }
      return Edit(
        range: NSRange(
          location: change.range.location + shift, length: change.inserted.utf16.count),
        removed: change.removed, inserted: change.inserted)
    }
    entries.append(
      AILiveEditingHistoryEntry(
        id: id, participant: participant, timestamp: timestamp,
        insertedCharacterCount: changes.reduce(0) { $0 + $1.inserted.count },
        removedCharacterCount: changes.reduce(0) { $0 + $1.removed.count },
        projectedRanges: projected.map(\.range), state: .available))
    edits[id] = projected
    while entries.count > maximumEntries {
      edits.removeValue(forKey: entries.removeFirst().id)
    }
    return id
  }

  private mutating func conflictAll() {
    for index in entries.indices where entries[index].state == .available {
      entries[index].state = .conflicted
      entries[index].projectedRanges = []
    }
    edits.removeAll()
    coalescibleID = nil
    generation = UUID()
  }

  private mutating func rebase(through changes: [Edit], excluding: UUID? = nil) {
    for index in entries.indices {
      let id = entries[index].id
      guard id != excluding, entries[index].state == .available, var ranges = edits[id] else {
        continue
      }
      if ranges.contains(where: { old in changes.contains { Self.touches(old.range, $0.range) } }) {
        entries[index].state = .conflicted
        entries[index].projectedRanges = []
        edits.removeValue(forKey: id)
        continue
      }
      for offset in ranges.indices {
        let location = ranges[offset].range.location
        let shift = changes.reduce(0) { total, change in
          total
            + (change.range.location + change.range.length < location
              ? change.inserted.utf16.count - change.range.length : 0)
        }
        ranges[offset].range.location += shift
      }
      edits[id] = ranges
      entries[index].projectedRanges = ranges.map(\.range)
    }
  }

  private static func exact(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf16.elementsEqual(rhs.utf16)
  }

  private static func valid(_ snapshot: AILiveEditingSnapshot) -> Bool {
    snapshot.text.utf16.count <= maximumTextUTF16Count
      && valid(snapshot.selectedRange, in: snapshot.text)
  }

  private static func valid(_ range: NSRange, in text: String) -> Bool {
    let count = text.utf16.count
    guard range.location >= 0, range.length >= 0, range.location <= count,
      range.length <= count - range.location
    else { return false }
    return scalarBoundary(range.location, in: text)
      && scalarBoundary(range.location + range.length, in: text)
  }

  private static func scalarBoundary(_ offset: Int, in text: String) -> Bool {
    let index = text.utf16.index(text.utf16.startIndex, offsetBy: offset)
    return index.samePosition(in: text.unicodeScalars) != nil
  }

  private static func touches(_ lhs: NSRange, _ rhs: NSRange) -> Bool {
    lhs.location <= rhs.location + rhs.length && rhs.location <= lhs.location + lhs.length
  }

  private static func replacing(_ text: String, range: NSRange, with replacement: String) -> String?
  {
    guard valid(range, in: text) else { return nil }
    return (text as NSString).replacingCharacters(in: range, with: replacement)
  }

  private static func applying(_ changes: [Edit], to text: String) -> String? {
    var result = text
    for edit in changes.reversed() {
      guard let next = replacing(result, range: edit.range, with: edit.inserted) else { return nil }
      result = next
    }
    return result
  }

  /// One conservative contiguous delta, aligned to Unicode scalar boundaries.
  private static func delta(from before: String, to after: String) -> Edit {
    let left = Array(before.utf16)
    let right = Array(after.utf16)
    var prefix = 0
    while prefix < min(left.count, right.count), left[prefix] == right[prefix] { prefix += 1 }
    while !scalarBoundary(prefix, in: before) || !scalarBoundary(prefix, in: after) { prefix -= 1 }
    var suffix = 0
    while suffix < min(left.count, right.count) - prefix,
      left[left.count - suffix - 1] == right[right.count - suffix - 1]
    { suffix += 1 }
    while !scalarBoundary(left.count - suffix, in: before)
      || !scalarBoundary(right.count - suffix, in: after)
    { suffix -= 1 }
    let range = NSRange(location: prefix, length: left.count - prefix - suffix)
    return Edit(
      range: range, removed: (before as NSString).substring(with: range),
      inserted: (after as NSString).substring(
        with: NSRange(location: prefix, length: right.count - prefix - suffix)))
  }

  private static func mapSelection(_ selection: NSRange, through changes: [Edit]) -> NSRange {
    func map(_ position: Int) -> Int {
      var shift = 0
      for change in changes {
        let end = change.range.location + change.range.length
        if position < change.range.location { break }
        if position <= end { return change.range.location + shift + change.inserted.utf16.count }
        shift += change.inserted.utf16.count - change.range.length
      }
      return position + shift
    }
    let start = map(selection.location)
    let end = map(selection.location + selection.length)
    return NSRange(location: start, length: max(0, end - start))
  }
}
