import Foundation

extension MarkdownAdvancedEditingService {
  func moveUpEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    guard affectedRange.location > 0 else { return nil }
    let previousRange = source.lineRange(
      for: NSRange(location: affectedRange.location - 1, length: 0)
    )
    let combinedRange = NSRange(
      location: previousRange.location,
      length: NSMaxRange(affectedRange) - previousRange.location
    )
    let parts = lineSegments(in: source.substring(with: combinedRange) as NSString)
    let selectedParts = lineSegments(
      in: source.substring(with: affectedRange) as NSString
    )
    guard parts.count == selectedParts.count + 1 else { return nil }

    let order = Array(1..<parts.count) + [0]
    let reordered = reorderedSegments(parts, order: order)
    let movedParts = Array(reordered.prefix(selectedParts.count))
    let replacement = reordered.map(\.fullText).joined()
    let movedText = movedParts.map(\.fullText).joined()
    let selectedRange = movedSelection(
      originalSelection: selection,
      originalRange: affectedRange,
      originalSegments: selectedParts,
      movedLocation: combinedRange.location,
      movedSegments: movedParts,
      movedTextLength: movedText.utf16.count
    )

    return MarkdownSmartEdit(
      replacedRange: combinedRange,
      replacement: replacement,
      selectedRange: selectedRange
    )
  }

  func moveDownEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    guard NSMaxRange(affectedRange) < source.length else { return nil }
    let nextRange = source.lineRange(
      for: NSRange(location: NSMaxRange(affectedRange), length: 0)
    )
    let combinedRange = NSRange(
      location: affectedRange.location,
      length: NSMaxRange(nextRange) - affectedRange.location
    )
    let parts = lineSegments(in: source.substring(with: combinedRange) as NSString)
    let selectedParts = lineSegments(
      in: source.substring(with: affectedRange) as NSString
    )
    guard parts.count == selectedParts.count + 1 else { return nil }

    let order = [parts.count - 1] + Array(0..<parts.count - 1)
    let reordered = reorderedSegments(parts, order: order)
    let movedParts = Array(reordered.dropFirst())
    let replacement = reordered.map(\.fullText).joined()
    let firstPartLength = reordered[0].fullText.utf16.count
    let movedText = movedParts.map(\.fullText).joined()
    let movedLocation = combinedRange.location + firstPartLength
    let selectedRange = movedSelection(
      originalSelection: selection,
      originalRange: affectedRange,
      originalSegments: selectedParts,
      movedLocation: movedLocation,
      movedSegments: movedParts,
      movedTextLength: movedText.utf16.count
    )

    return MarkdownSmartEdit(
      replacedRange: combinedRange,
      replacement: replacement,
      selectedRange: selectedRange
    )
  }

  func duplicateEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange,
    above: Bool
  ) -> MarkdownSmartEdit? {
    let block = source.substring(with: affectedRange)
    guard !block.isEmpty else { return nil }
    let newline = preferredNewline(in: source as String)
    let hasTrailingNewline = block.last?.isNewline == true

    let insertionLocation: Int
    let insertion: String
    let duplicateLocation: Int
    if above {
      insertionLocation = affectedRange.location
      insertion = hasTrailingNewline ? block : block + newline
      duplicateLocation = insertionLocation
    } else {
      insertionLocation = NSMaxRange(affectedRange)
      insertion = hasTrailingNewline ? block : newline + block
      duplicateLocation = insertionLocation + (hasTrailingNewline ? 0 : newline.utf16.count)
    }

    let selectedRange: NSRange
    if selection.length == 0 {
      let relativeCursor = max(0, selection.location - affectedRange.location)
      selectedRange = NSRange(
        location: duplicateLocation + min(relativeCursor, block.utf16.count),
        length: 0
      )
    } else {
      selectedRange = NSRange(
        location: duplicateLocation,
        length: block.utf16.count
      )
    }

    return MarkdownSmartEdit(
      replacedRange: NSRange(location: insertionLocation, length: 0),
      replacement: insertion,
      selectedRange: selectedRange
    )
  }

  func toggleTaskCompletionEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    let block = source.substring(with: affectedRange) as NSString
    let segments = lineSegments(in: block)
    let taskStates = segments.compactMap { taskState(in: $0.content) }
    guard !taskStates.isEmpty else { return nil }
    let shouldCheck = taskStates.contains(false)

    var didChange = false
    let replacement = segments.map { segment -> String in
      guard let match = taskMatch(in: segment.content) else {
        return segment.fullText
      }
      let sourceLine = segment.content as NSString
      let marker = shouldCheck ? "x" : " "
      let updated = sourceLine.replacingCharacters(
        in: match.range(at: 3),
        with: marker
      )
      didChange = didChange || updated != segment.content
      return updated + segment.ending
    }
    .joined()
    guard didChange else { return nil }

    return MarkdownSmartEdit(
      replacedRange: affectedRange,
      replacement: replacement,
      selectedRange: selection.length == 0
        ? selection
        : NSRange(location: affectedRange.location, length: replacement.utf16.count)
    )
  }

  func toggleCommentEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    MarkdownCalloutAndPairingSupport.proseToggleCommentEdit(
      in: source,
      selection: selection,
      affectedRange: affectedRange,
      parsedIndentationAndContent: { line in
        let parsed = parsedBlockLine(line)
        return (parsed.indentation, parsed.content)
      }
    )
  }

  /// Deletes both characters of an empty delimiter pair when Backspace is pressed between them.

  func reorderedSegments(
    _ segments: [MarkdownAdvancedLineSegment],
    order: [Int]
  ) -> [MarkdownAdvancedLineSegment] {
    order.enumerated().map { destination, sourceIndex in
      MarkdownAdvancedLineSegment(
        content: segments[sourceIndex].content,
        ending: segments[destination].ending
      )
    }
  }

  func movedSelection(
    originalSelection: NSRange,
    originalRange: NSRange,
    originalSegments: [MarkdownAdvancedLineSegment],
    movedLocation: Int,
    movedSegments: [MarkdownAdvancedLineSegment],
    movedTextLength: Int
  ) -> NSRange {
    guard originalSelection.length == 0 else {
      return NSRange(location: movedLocation, length: movedTextLength)
    }

    let relativeLocation = max(0, originalSelection.location - originalRange.location)
    let cursor = lineAndColumn(
      at: relativeLocation,
      in: originalSegments
    )
    let newRelativeLocation = location(
      line: cursor.line,
      column: cursor.column,
      in: movedSegments
    )
    return NSRange(location: movedLocation + newRelativeLocation, length: 0)
  }

  func lineAndColumn(
    at location: Int,
    in segments: [MarkdownAdvancedLineSegment]
  ) -> (line: Int, column: Int) {
    var offset = 0
    for (index, segment) in segments.enumerated() {
      let lineLength = segment.fullText.utf16.count
      if location <= offset + lineLength || index == segments.count - 1 {
        return (
          index,
          min(max(0, location - offset), segment.content.utf16.count)
        )
      }
      offset += lineLength
    }
    return (0, 0)
  }

  func location(
    line: Int,
    column: Int,
    in segments: [MarkdownAdvancedLineSegment]
  ) -> Int {
    let safeLine = min(max(0, line), max(0, segments.count - 1))
    let prefixLength = segments.prefix(safeLine).reduce(0) {
      $0 + $1.fullText.utf16.count
    }
    guard segments.indices.contains(safeLine) else { return prefixLength }
    return prefixLength + min(column, segments[safeLine].content.utf16.count)
  }

  func selectionAfterLineTransformation(
    originalSelection: NSRange,
    affectedRange: NSRange,
    replacement: String,
    firstPrefixChange: MarkdownPrefixChange?
  ) -> NSRange {
    guard originalSelection.length == 0,
      let change = firstPrefixChange
    else {
      return NSRange(
        location: affectedRange.location,
        length: replacement.utf16.count
      )
    }

    let relativeCursor = originalSelection.location - affectedRange.location
    let newRelativeCursor: Int
    if relativeCursor <= change.oldLength {
      newRelativeCursor = change.newLength
    } else {
      newRelativeCursor = relativeCursor + change.newLength - change.oldLength
    }
    return NSRange(
      location: affectedRange.location + max(0, newRelativeCursor),
      length: 0
    )
  }

  func taskState(in line: String) -> Bool? {
    guard let match = taskMatch(in: line) else { return nil }
    let source = line as NSString
    return source.substring(with: match.range(at: 3)).lowercased() == "x"
  }

  func taskMatch(in line: String) -> NSTextCheckingResult? {
    firstMatch(
      pattern: #"^([ \t]*)([-+*])[ \t]+\[([ xX])\]([ \t]*)(.*)$"#,
      in: line
    )
  }

  func lineSegments(in block: NSString) -> [MarkdownAdvancedLineSegment] {
    if block.length == 0 {
      return [MarkdownAdvancedLineSegment(content: "", ending: "")]
    }

    var segments: [MarkdownAdvancedLineSegment] = []
    var location = 0
    while location < block.length {
      var lineEnd = 0
      var contentsEnd = 0
      block.getLineStart(
        nil,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0)
      )
      segments.append(
        MarkdownAdvancedLineSegment(
          content: block.substring(
            with: NSRange(
              location: location,
              length: contentsEnd - location
            )),
          ending: block.substring(
            with: NSRange(
              location: contentsEnd,
              length: lineEnd - contentsEnd
            ))
        )
      )
      location = lineEnd
    }
    return segments
  }

  func affectedLineRange(
    in source: NSString,
    selection: NSRange
  ) -> NSRange? {
    guard selection.location <= source.length else { return nil }
    let startLine = source.lineRange(
      for: NSRange(location: selection.location, length: 0)
    )
    guard selection.length > 0 else { return startLine }
    let lastSelectedLocation = max(selection.location, NSMaxRange(selection) - 1)
    let endLine = source.lineRange(
      for: NSRange(location: lastSelectedLocation, length: 0)
    )
    return NSRange(
      location: startLine.location,
      length: NSMaxRange(endLine) - startLine.location
    )
  }

  func lineContentsRange(
    in source: NSString,
    lineRange: NSRange
  ) -> NSRange {
    var contentsEnd = 0
    source.getLineStart(
      nil,
      end: nil,
      contentsEnd: &contentsEnd,
      for: lineRange
    )
    return NSRange(
      location: lineRange.location,
      length: max(0, contentsEnd - lineRange.location)
    )
  }
}
