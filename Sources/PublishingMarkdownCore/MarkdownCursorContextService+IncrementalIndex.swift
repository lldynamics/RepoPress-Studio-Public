import Foundation
import os

extension MarkdownCursorContextService {
  func makeDocumentIndex(in markdown: String) -> MarkdownCursorDocumentIndex {
    let source = markdown as NSString
    let lines = lineLocations(in: markdown)
    return MarkdownCursorDocumentIndex(
      lines: lines,
      fences: fenceMatches(in: source, lines: lines)
    )
  }

  /// Applies a single editor edit to the cached line/fence index without
  /// rescanning the document. The editor supplies the previous and current
  /// selection through successive snapshots, which lets us identify ordinary
  /// insertions/deletions in O(1) UTF-16 metadata rather than diffing the whole
  /// body. Any edit that can change line structure or fence syntax returns nil
  /// and lets the caller perform the conservative full scan.
  func incrementallyUpdatingIndex(
    from previousMarkdown: String,
    previousIndex: MarkdownCursorDocumentIndex,
    previousSelection: NSRange?,
    to markdown: String,
    selectedRange: NSRange
  ) -> MarkdownCursorDocumentIndex? {
    let previousSource = previousMarkdown as NSString
    let source = markdown as NSString
    guard
      let previousSelection,
      let edit = MarkdownCursorEdit(
        previousSource: previousSource,
        previousSelection: previousSelection,
        source: source,
        selectedRange: selectedRange
      )
    else {
      return nil
    }

    guard
      !containsLineBreak(in: previousSource, range: edit.previousRange),
      !containsLineBreak(in: source, range: edit.currentRange),
      !containsFenceMarker(in: previousSource, range: edit.previousRange),
      !containsFenceMarker(in: source, range: edit.currentRange),
      !editTouchesFenceMarkerLine(
        edit.previousRange,
        lines: previousIndex.lines,
        fences: previousIndex.fences
      )
    else {
      return nil
    }

    let delta = edit.currentRange.length - edit.previousRange.length
    let updatedLines = updatingLines(
      previousIndex.lines,
      edit: edit,
      delta: delta
    )
    let updatedFences = updatingFences(
      previousIndex.fences,
      edit: edit,
      previousSourceLength: previousSource.length,
      delta: delta
    )
    return MarkdownCursorDocumentIndex(
      lines: updatedLines,
      fences: updatedFences
    )
  }

  private func updatingLines(
    _ lines: [MarkdownLineLocation],
    edit: MarkdownCursorEdit,
    delta: Int
  ) -> [MarkdownLineLocation] {
    guard !lines.isEmpty else { return lines }
    let lineIndex = lineIndex(
      containing: edit.previousRange.location,
      in: lines
    )
    return lines.enumerated().map { index, line in
      if index < lineIndex {
        return line
      }
      if index == lineIndex {
        return MarkdownLineLocation(
          lineNumber: line.lineNumber,
          fullRange: NSRange(
            location: line.fullRange.location,
            length: max(0, line.fullRange.length + delta)
          ),
          contentRange: NSRange(
            location: line.contentRange.location,
            length: max(0, line.contentRange.length + delta)
          )
        )
      }
      return MarkdownLineLocation(
        lineNumber: line.lineNumber,
        fullRange: NSRange(
          location: line.fullRange.location + delta,
          length: line.fullRange.length
        ),
        contentRange: NSRange(
          location: line.contentRange.location + delta,
          length: line.contentRange.length
        )
      )
    }
  }

  private func updatingFences(
    _ fences: [MarkdownFenceMatch],
    edit: MarkdownCursorEdit,
    previousSourceLength: Int,
    delta: Int
  ) -> [MarkdownFenceMatch] {
    fences.map { fence in
      let fenceStart = fence.fullRange.location
      let fenceEnd = NSMaxRange(fence.fullRange)
      let editStart = edit.previousRange.location
      let editEnd = NSMaxRange(edit.previousRange)
      let isAtEndOfUnclosedFence =
        !fence.isClosed && editStart == previousSourceLength
        && editStart == fenceEnd
      let isInsideFence =
        editStart >= fenceStart
        && (editStart < fenceEnd || isAtEndOfUnclosedFence)

      guard isInsideFence else {
        guard editStart < fenceStart else { return fence }
        return shifting(fence, by: delta)
      }

      var updated = fence
      updated.bodyRange = adjustingRange(
        fence.bodyRange,
        edit: edit,
        delta: delta,
        extendsAtEnd: !fence.isClosed && editStart == fenceEnd
      )
      updated.fullRange = adjustingRange(
        fence.fullRange,
        edit: edit,
        delta: delta,
        extendsAtEnd: !fence.isClosed && editStart == fenceEnd
      )
      if let closingMarkerRange = fence.closingMarkerRange,
        closingMarkerRange.location >= editEnd
      {
        updated.closingMarkerRange = shiftingRange(closingMarkerRange, by: delta)
      }
      return updated
    }
  }

  private func adjustingRange(
    _ range: NSRange,
    edit: MarkdownCursorEdit,
    delta: Int,
    extendsAtEnd: Bool = false
  ) -> NSRange {
    let editStart = edit.previousRange.location
    let rangeEnd = NSMaxRange(range)
    if editStart >= rangeEnd && !extendsAtEnd {
      return range
    }
    if editStart < range.location {
      return shiftingRange(range, by: delta)
    }
    return NSRange(
      location: range.location,
      length: max(0, range.length + delta)
    )
  }

  private func shifting(_ fence: MarkdownFenceMatch, by delta: Int) -> MarkdownFenceMatch {
    var shifted = fence
    shifted.openingMarkerRange = shiftingRange(fence.openingMarkerRange, by: delta)
    shifted.closingMarkerRange = fence.closingMarkerRange.map {
      shiftingRange($0, by: delta)
    }
    shifted.bodyRange = shiftingRange(fence.bodyRange, by: delta)
    shifted.fullRange = shiftingRange(fence.fullRange, by: delta)
    return shifted
  }

  private func shiftingRange(_ range: NSRange, by delta: Int) -> NSRange {
    NSRange(location: range.location + delta, length: range.length)
  }

  private func lineIndex(
    containing location: Int,
    in lines: [MarkdownLineLocation]
  ) -> Int {
    var lowerBound = 0
    var upperBound = lines.count
    while lowerBound < upperBound {
      let middle = (lowerBound + upperBound) / 2
      if lines[middle].fullRange.location <= location {
        lowerBound = middle + 1
      } else {
        upperBound = middle
      }
    }
    return max(0, lowerBound - 1)
  }

  private func editTouchesFenceMarkerLine(
    _ editRange: NSRange,
    lines: [MarkdownLineLocation],
    fences: [MarkdownFenceMatch]
  ) -> Bool {
    let markerLocations = fences.flatMap { fence in
      var locations = [fence.openingMarkerRange.location]
      if let closingMarkerRange = fence.closingMarkerRange {
        locations.append(closingMarkerRange.location)
      }
      return locations
    }
    return markerLocations.contains { location in
      let markerLineIndex = lineIndex(containing: location, in: lines)
      let markerLine = lines[markerLineIndex]
      if editRange.length == 0 {
        return editRange.location >= markerLine.contentRange.location
          && editRange.location <= NSMaxRange(markerLine.contentRange)
      }
      return NSIntersectionRange(editRange, markerLine.contentRange).length > 0
    }
  }

  private func containsLineBreak(in source: NSString, range: NSRange) -> Bool {
    guard range.length > 0 else { return false }
    for location in range.location..<NSMaxRange(range) {
      let character = source.character(at: location)
      if character == 10 || character == 13 { return true }
    }
    return false
  }

  private func containsFenceMarker(in source: NSString, range: NSRange) -> Bool {
    guard range.length > 0 else { return false }
    for location in range.location..<NSMaxRange(range) {
      let character = source.character(at: location)
      if character == 96 || character == 126 { return true }
    }
    return false
  }

  func fenceMatch(
    in fences: [MarkdownFenceMatch],
    selectedRange: NSRange,
    sourceLength: Int
  ) -> MarkdownFenceMatch? {
    guard !fences.isEmpty else { return nil }

    if selectedRange.length > 0 {
      // Find the first fence whose end is after the selection start. Fences
      // are emitted in source order and never overlap, so only this candidate
      // can intersect the selected range.
      var lowerBound = 0
      var upperBound = fences.count
      while lowerBound < upperBound {
        let middle = (lowerBound + upperBound) / 2
        if NSMaxRange(fences[middle].fullRange) <= selectedRange.location {
          lowerBound = middle + 1
        } else {
          upperBound = middle
        }
      }
      guard lowerBound < fences.count else { return nil }
      let candidate = fences[lowerBound]
      return NSIntersectionRange(selectedRange, candidate.fullRange).length > 0
        ? candidate
        : nil
    }

    // Find the last fence that starts at or before the caret. This keeps the
    // boundary behavior of the previous linear search, including a caret at
    // the end of an unclosed fence.
    var lowerBound = 0
    var upperBound = fences.count
    while lowerBound < upperBound {
      let middle = (lowerBound + upperBound) / 2
      if fences[middle].fullRange.location <= selectedRange.location {
        lowerBound = middle + 1
      } else {
        upperBound = middle
      }
    }
    guard lowerBound > 0 else {
      // A caret at the opening marker is covered by the first fence. The
      // lower-bound result is zero when the first range starts at zero, so
      // handle that boundary explicitly.
      let first = fences[0]
      let end = NSMaxRange(first.fullRange)
      return selectedRange.location >= first.fullRange.location
        && (selectedRange.location < end
          || selectedRange.location == sourceLength && end == sourceLength)
        ? first
        : nil
    }
    let candidate = fences[lowerBound - 1]
    let end = NSMaxRange(candidate.fullRange)
    return selectedRange.location >= candidate.fullRange.location
      && (selectedRange.location < end
        || selectedRange.location == sourceLength && end == sourceLength)
      ? candidate
      : nil
  }

  struct OpeningFence {
    var marker: unichar
    var length: Int
    var languageHint: String?
    var markerRange: NSRange
    var line: MarkdownLineLocation

    var markerString: String {
      marker == 96 ? "`" : "~"
    }
  }

  struct ClosingFence {
    var markerRange: NSRange
  }
}

struct MarkdownCursorEdit {
  let previousRange: NSRange
  let currentRange: NSRange

  init?(
    previousSource: NSString,
    previousSelection: NSRange,
    source: NSString,
    selectedRange: NSRange
  ) {
    guard
      previousSelection.location != NSNotFound,
      selectedRange.location != NSNotFound,
      previousSelection.length >= 0,
      selectedRange.length >= 0
    else {
      return nil
    }

    let previousLocation = min(
      max(0, previousSelection.location),
      previousSource.length
    )
    let currentLocation = min(
      max(0, selectedRange.location),
      source.length
    )
    let delta = source.length - previousSource.length

    if previousSelection.length > 0 {
      guard
        previousSelection.location <= previousSource.length,
        NSMaxRange(previousSelection) <= previousSource.length,
        selectedRange.length == 0
      else {
        return nil
      }
      let replacementLength = previousSelection.length + delta
      guard
        replacementLength >= 0,
        currentLocation == previousLocation + replacementLength
      else {
        return nil
      }
      previousRange = NSRange(
        location: previousLocation,
        length: previousSelection.length
      )
      currentRange = NSRange(
        location: previousLocation,
        length: replacementLength
      )
      return
    }

    guard selectedRange.length == 0 else { return nil }
    if delta > 0 {
      guard currentLocation == previousLocation + delta else { return nil }
      previousRange = NSRange(location: previousLocation, length: 0)
      currentRange = NSRange(location: previousLocation, length: delta)
    } else if delta < 0 {
      let deletionLength = -delta
      let deletionStart: Int
      if currentLocation == previousLocation {
        // Delete-forward keeps the caret in place.
        deletionStart = previousLocation
      } else {
        // Backspace moves the caret to the beginning of the removed range.
        guard previousLocation == currentLocation + deletionLength else {
          return nil
        }
        deletionStart = currentLocation
      }
      guard deletionStart + deletionLength <= previousSource.length else {
        return nil
      }
      previousRange = NSRange(location: deletionStart, length: deletionLength)
      currentRange = NSRange(location: deletionStart, length: 0)
    } else {
      // A same-length replacement at a zero-length selection carries no
      // reliable edit location. Let the conservative full scanner handle it.
      return nil
    }
  }
}

struct MarkdownCursorDocumentIndex: Sendable {
  let lines: [MarkdownLineLocation]
  let fences: [MarkdownFenceMatch]
}

final class MarkdownCursorDocumentIndexCache: Sendable {
  private struct State: Sendable {
    var cachedRevision: UInt64?
    var cachedBaseRevision: UInt64?
    var cachedSource: String?
    var cachedSelection: NSRange?
    var cachedIndex: MarkdownCursorDocumentIndex?
    var buildCount = 0
    var incrementalUpdateCount = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var currentBuildCount: Int {
    state.withLock { $0.buildCount }
  }

  var currentIncrementalUpdateCount: Int {
    state.withLock { $0.incrementalUpdateCount }
  }

  func index(
    for revision: UInt64,
    markdown: String,
    selectedRange: NSRange,
    build: @Sendable () -> MarkdownCursorDocumentIndex,
    incremental:
      @Sendable (
        _ previousSource: String,
        _ previousIndex: MarkdownCursorDocumentIndex,
        _ previousRevision: UInt64?,
        _ previousSelection: NSRange?
      ) -> MarkdownCursorDocumentIndex?
  ) -> MarkdownCursorDocumentIndex {
    state.withLock { state in
      if state.cachedRevision == revision, let cachedIndex = state.cachedIndex {
        state.cachedSelection = selectedRange
        return cachedIndex
      }

      let index: MarkdownCursorDocumentIndex
      if let cachedSource = state.cachedSource,
        let cachedIndex = state.cachedIndex,
        let incrementalIndex = incremental(
          cachedSource,
          cachedIndex,
          state.cachedBaseRevision,
          state.cachedSelection
        )
      {
        index = incrementalIndex
        state.incrementalUpdateCount += 1
      } else {
        index = build()
        state.buildCount += 1
      }
      state.cachedRevision = revision
      state.cachedBaseRevision = revision
      state.cachedSource = markdown
      state.cachedSelection = selectedRange
      state.cachedIndex = index
      return index
    }
  }

  func invalidate() {
    state.withLock { state in
      state.cachedRevision = nil
      state.cachedBaseRevision = nil
      state.cachedSource = nil
      state.cachedSelection = nil
      state.cachedIndex = nil
    }
  }

  func prepareForBodyChange() {
    state.withLock { $0.cachedRevision = nil }
  }
}
