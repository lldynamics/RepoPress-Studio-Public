import Foundation

/// Provides structural line editing, indentation bounds, and language-aware comment toggling
/// strictly inside the interior of fenced Markdown code blocks (` ``` ` or `~~~`).
///
/// Edits never cross or mutate opening/closing fence delimiter lines.
public struct MarkdownCodeBlockEditingService: Sendable {
  public struct InteriorContext: Equatable, Sendable {
    public let interiorRange: NSRange
    public let contentRangeWithoutTrailingFenceNewline: NSRange
    public let language: String
    public let preferredNewline: String
  }

  private enum CommentStyle: Equatable {
    case line(prefix: String)
    case wrapped(prefix: String, suffix: String)
  }

  public init() {}

  /// Resolves the enclosing fenced code block's interior range when `targetRange` lies strictly
  /// inside the block body (never overlapping the opening or closing fence lines).
  public static func enclosingInterior(
    in source: NSString,
    for targetRange: NSRange
  ) -> InteriorContext? {
    guard targetRange.location >= 0, targetRange.length >= 0,
      NSMaxRange(targetRange) <= source.length,
      Range(targetRange, in: source as String) != nil
    else { return nil }

    let blocks = scanFencedBlocks(in: source)
    let newline = preferredNewline(in: source as String)
    for block in blocks {
      guard targetRange.location >= block.interiorRange.location,
        NSMaxRange(targetRange) <= NSMaxRange(block.interiorRange)
      else {
        continue
      }
      // If the selection is zero-length right at the closing fence start, only allow it when the
      // cursor is still on an interior line (not on the closing fence line itself).
      if block.hasClosingFence,
        targetRange.length == 0,
        targetRange.location == NSMaxRange(block.interiorRange)
      {
        continue
      }
      return InteriorContext(
        interiorRange: block.interiorRange,
        contentRangeWithoutTrailingFenceNewline: block.contentRange,
        language: block.language,
        preferredNewline: newline
      )
    }
    return nil
  }

  public func lineEdit(
    in source: NSString,
    selection: NSRange,
    affectedRange: NSRange,
    command: MarkdownLineEditingCommand
  ) -> MarkdownSmartEdit? {
    guard selection.location >= 0, selection.length >= 0, NSMaxRange(selection) <= source.length,
      Range(selection, in: source as String) != nil,
      let context = Self.enclosingInterior(in: source, for: affectedRange),
      context.interiorRange.length > 0
    else { return nil }

    // Slice using `contentRangeWithoutTrailingFenceNewline` for move/duplicate so lines cannot move
    // past the closing fence newline, while deleteLine may consume the trailing newline of the
    // sole interior line cleanly.
    switch command {
    case .toggleTaskCompletion:
      return nil
    case .moveUp:
      return moveInteriorEdit(
        in: source,
        context: context,
        selection: selection,
        affectedRange: affectedRange,
        up: true
      )
    case .moveDown:
      return moveInteriorEdit(
        in: source,
        context: context,
        selection: selection,
        affectedRange: affectedRange,
        up: false
      )
    case .duplicateAbove:
      return duplicateInteriorEdit(
        in: source,
        context: context,
        selection: selection,
        affectedRange: affectedRange,
        above: true
      )
    case .duplicateBelow:
      return duplicateInteriorEdit(
        in: source,
        context: context,
        selection: selection,
        affectedRange: affectedRange,
        above: false
      )
    case .deleteLine:
      return deleteInteriorLineEdit(
        in: source,
        context: context,
        affectedRange: affectedRange
      )
    case .toggleComment:
      return toggleInteriorCommentEdit(
        in: source,
        context: context,
        selection: selection,
        affectedRange: affectedRange
      )
    }
  }

  // MARK: - Line Operations

  private func moveInteriorEdit(
    in source: NSString,
    context: InteriorContext,
    selection: NSRange,
    affectedRange: NSRange,
    up: Bool
  ) -> MarkdownSmartEdit? {
    let bodyRange = context.contentRangeWithoutTrailingFenceNewline
    guard bodyRange.length > 0 else { return nil }
    let clampedAffectedEnd = min(NSMaxRange(affectedRange), NSMaxRange(bodyRange))
    guard clampedAffectedEnd >= affectedRange.location else { return nil }
    let localAffected = NSRange(
      location: affectedRange.location - bodyRange.location,
      length: clampedAffectedEnd - affectedRange.location
    )
    let body = source.substring(with: bodyRange) as NSString

    let combined: NSRange
    if up {
      guard localAffected.location > 0 else { return nil }
      let prevRange = body.lineRange(for: NSRange(location: localAffected.location - 1, length: 0))
      combined = NSRange(
        location: prevRange.location,
        length: NSMaxRange(localAffected) - prevRange.location
      )
    } else {
      guard NSMaxRange(localAffected) < body.length else { return nil }
      let nextRange = body.lineRange(for: NSRange(location: NSMaxRange(localAffected), length: 0))
      combined = NSRange(
        location: localAffected.location,
        length: NSMaxRange(nextRange) - localAffected.location
      )
    }

    let parts = Self.lineSegments(in: body.substring(with: combined) as NSString)
    let selectedParts = Self.lineSegments(in: body.substring(with: localAffected) as NSString)
    guard parts.count == selectedParts.count + 1 else { return nil }
    let order =
      up ? (Array(1..<parts.count) + [0]) : ([parts.count - 1] + Array(0..<parts.count - 1))
    let reordered = Self.reorderedSegments(parts, order: order)
    let movedParts =
      up ? Array(reordered.prefix(selectedParts.count)) : Array(reordered.dropFirst())
    let replacement = reordered.map(\.fullText).joined()
    let movedText = movedParts.map(\.fullText).joined()
    let globalCombined = NSRange(
      location: bodyRange.location + combined.location,
      length: combined.length
    )
    let movedLocation =
      up ? globalCombined.location : globalCombined.location + reordered[0].fullText.utf16.count
    let updatedSelection = Self.movedSelection(
      originalSelection: selection,
      originalRange: NSRange(
        location: bodyRange.location + localAffected.location,
        length: localAffected.length
      ),
      originalSegments: selectedParts,
      movedLocation: movedLocation,
      movedSegments: movedParts,
      movedTextLength: movedText.utf16.count
    )
    return MarkdownSmartEdit(
      replacedRange: globalCombined,
      replacement: replacement,
      selectedRange: updatedSelection
    )
  }

  private func duplicateInteriorEdit(
    in source: NSString,
    context: InteriorContext,
    selection: NSRange,
    affectedRange: NSRange,
    above: Bool
  ) -> MarkdownSmartEdit? {
    let block = source.substring(with: affectedRange)
    guard !block.isEmpty else { return nil }
    let newline = context.preferredNewline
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

    let updatedSelection: NSRange
    if selection.length == 0 {
      let relativeCursor = max(0, selection.location - affectedRange.location)
      let contentLength =
        hasTrailingNewline
        ? max(0, block.utf16.count - newline.utf16.count)
        : block.utf16.count
      updatedSelection = NSRange(
        location: duplicateLocation + min(relativeCursor, contentLength),
        length: 0
      )
    } else {
      updatedSelection = NSRange(
        location: duplicateLocation,
        length: block.utf16.count
      )
    }

    return MarkdownSmartEdit(
      replacedRange: NSRange(location: insertionLocation, length: 0),
      replacement: insertion,
      selectedRange: updatedSelection
    )
  }

  private func deleteInteriorLineEdit(
    in source: NSString,
    context: InteriorContext,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit {
    var rangeToDelete = affectedRange
    // When deleting the last interior line of an unclosed block without a trailing newline,
    // consume the preceding interior newline if one exists inside the interior range.
    if NSMaxRange(rangeToDelete) == NSMaxRange(context.interiorRange),
      NSMaxRange(context.interiorRange) == source.length,
      rangeToDelete.location > context.interiorRange.location,
      source.character(at: source.length - 1) != 0x0A,
      source.character(at: source.length - 1) != 0x0D
    {
      let prevChar = source.character(at: rangeToDelete.location - 1)
      if prevChar == 0x0A {
        let step =
          rangeToDelete.location - 2 >= context.interiorRange.location
            && source.character(at: rangeToDelete.location - 2) == 0x0D
          ? 2 : 1
        rangeToDelete = NSRange(
          location: rangeToDelete.location - step,
          length: rangeToDelete.length + step
        )
      } else if prevChar == 0x0D {
        rangeToDelete = NSRange(
          location: rangeToDelete.location - 1,
          length: rangeToDelete.length + 1
        )
      }
    }
    let remainingInteriorEnd = max(
      context.interiorRange.location,
      NSMaxRange(context.interiorRange) - rangeToDelete.length
    )
    let cursorLocation = min(rangeToDelete.location, remainingInteriorEnd)
    return MarkdownSmartEdit(
      replacedRange: rangeToDelete,
      replacement: "",
      selectedRange: NSRange(location: cursorLocation, length: 0)
    )
  }

  private func toggleInteriorCommentEdit(
    in source: NSString,
    context: InteriorContext,
    selection: NSRange,
    affectedRange: NSRange
  ) -> MarkdownSmartEdit? {
    let block = source.substring(with: affectedRange) as NSString
    let segments = Self.lineSegments(in: block)
    let nonEmpty = segments.filter { !$0.content.trimmingCharacters(in: .whitespaces).isEmpty }
    guard !nonEmpty.isEmpty else { return nil }

    let style = Self.commentStyle(forLanguage: context.language)
    let replacement: String
    var firstLineDelta = 0

    switch style {
    case .line(let marker):
      let spacedMarker = marker + " "
      let allCommented = nonEmpty.allSatisfy { segment in
        segment.content.trimmingCharacters(in: .whitespaces).hasPrefix(marker)
      }
      replacement = segments.enumerated().map { index, segment -> String in
        let trimmed = segment.content.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return segment.fullText }
        let indent = String(segment.content.prefix { $0 == " " || $0 == "\t" })
        let body = String(segment.content.dropFirst(indent.count))
        let updatedContent: String
        if allCommented {
          if body.hasPrefix(spacedMarker) {
            updatedContent = indent + String(body.dropFirst(spacedMarker.count))
          } else {
            updatedContent = indent + String(body.dropFirst(marker.count))
          }
        } else {
          updatedContent = indent + spacedMarker + body
        }
        if index == 0 {
          firstLineDelta = updatedContent.utf16.count - segment.content.utf16.count
        }
        return updatedContent + segment.ending
      }.joined()

    case .wrapped(let open, let close):
      let spacedOpen = open + " "
      let spacedClose = " " + close
      let allCommented = nonEmpty.allSatisfy { segment in
        let trimmed = segment.content.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix(open) && trimmed.hasSuffix(close)
      }
      replacement = segments.enumerated().map { index, segment -> String in
        let trimmed = segment.content.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return segment.fullText }
        let indent = String(segment.content.prefix { $0 == " " || $0 == "\t" })
        let updatedContent: String
        if allCommented {
          var unwrapped = trimmed
          if unwrapped.hasPrefix(spacedOpen) {
            unwrapped = String(unwrapped.dropFirst(spacedOpen.count))
          } else {
            unwrapped = String(unwrapped.dropFirst(open.count))
          }
          if unwrapped.hasSuffix(spacedClose) {
            unwrapped = String(unwrapped.dropLast(spacedClose.count))
          } else {
            unwrapped = String(unwrapped.dropLast(close.count))
          }
          updatedContent = indent + unwrapped
        } else {
          let body = String(segment.content.dropFirst(indent.count))
          updatedContent = indent + spacedOpen + body + spacedClose
        }
        if index == 0 {
          firstLineDelta = updatedContent.utf16.count - segment.content.utf16.count
        }
        return updatedContent + segment.ending
      }.joined()
    }

    let updatedSelection: NSRange
    if selection.length == 0 {
      let shifted = max(affectedRange.location, selection.location + firstLineDelta)
      updatedSelection = NSRange(
        location: min(shifted, affectedRange.location + replacement.utf16.count),
        length: 0
      )
    } else {
      updatedSelection = NSRange(
        location: affectedRange.location,
        length: replacement.utf16.count
      )
    }

    return MarkdownSmartEdit(
      replacedRange: affectedRange,
      replacement: replacement,
      selectedRange: updatedSelection
    )
  }

  // MARK: - Language & Fence Scanning

  private static func commentStyle(forLanguage rawLanguage: String) -> CommentStyle {
    switch rawLanguage.lowercased() {
    case "py", "python", "sh", "bash", "zsh", "shell", "fish", "yaml", "yml",
      "toml", "rb", "ruby", "r", "perl", "pl", "dockerfile", "makefile",
      "conf", "ini", "nix", "ps1", "powershell", "elixir", "ex", "exs":
      return .line(prefix: "#")
    case "sql", "lua", "haskell", "hs":
      return .line(prefix: "--")
    case "html", "xml", "svg", "vue", "markdown", "md":
      return .wrapped(prefix: "<!--", suffix: "-->")
    case "css", "scss", "less":
      return .wrapped(prefix: "/*", suffix: "*/")
    default:
      return .line(prefix: "//")
    }
  }

  private struct FencedBlockRecord {
    let interiorRange: NSRange
    let contentRange: NSRange
    let language: String
    let hasClosingFence: Bool
  }

  private static func scanFencedBlocks(in source: NSString) -> [FencedBlockRecord] {
    guard source.length > 0 else { return [] }
    var records: [FencedBlockRecord] = []
    var location = 0
    var activeOpening: (interiorStart: Int, marker: unichar, count: Int, language: String)?

    while location < source.length {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      source.getLineStart(
        &lineStart,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0)
      )
      let lineContent = source.substring(
        with: NSRange(location: lineStart, length: contentsEnd - lineStart)
      )

      if let fence = parseFenceLine(lineContent) {
        if let opening = activeOpening {
          if fence.marker == opening.marker,
            fence.count >= opening.count,
            fence.info.isEmpty
          {
            let interiorLength = max(0, lineStart - opening.interiorStart)
            let interiorRange = NSRange(location: opening.interiorStart, length: interiorLength)
            let contentRange = trimSingleTrailingNewline(in: source, range: interiorRange)
            records.append(
              FencedBlockRecord(
                interiorRange: interiorRange,
                contentRange: contentRange,
                language: opening.language,
                hasClosingFence: true
              )
            )
            activeOpening = nil
          }
        } else if fence.marker != 0x60 || !fence.info.contains("`") {
          let langToken =
            fence.info.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
          activeOpening = (
            interiorStart: lineEnd,
            marker: fence.marker,
            count: fence.count,
            language: langToken
          )
        }
      }
      location = max(lineEnd, location + 1)
    }

    if let unclosed = activeOpening, unclosed.interiorStart <= source.length {
      let interiorRange = NSRange(
        location: unclosed.interiorStart,
        length: source.length - unclosed.interiorStart
      )
      records.append(
        FencedBlockRecord(
          interiorRange: interiorRange,
          contentRange: interiorRange,
          language: unclosed.language,
          hasClosingFence: false
        )
      )
    }

    return records
  }

  private static func parseFenceLine(_ line: String) -> (marker: unichar, count: Int, info: String)?
  {
    let ns = line as NSString
    var cursor = 0
    while cursor < ns.length, ns.character(at: cursor) == 0x20, cursor < 4 {
      cursor += 1
    }
    guard cursor <= 3, cursor < ns.length else { return nil }
    let marker = ns.character(at: cursor)
    guard marker == 0x60 || marker == 0x7E else { return nil }
    var count = 0
    while cursor + count < ns.length, ns.character(at: cursor + count) == marker {
      count += 1
    }
    guard count >= 3 else { return nil }
    let remainder = ns.substring(from: cursor + count).trimmingCharacters(in: .whitespaces)
    return (marker, count, remainder)
  }

  private static func trimSingleTrailingNewline(in source: NSString, range: NSRange) -> NSRange {
    guard range.length > 0 else { return range }
    var end = NSMaxRange(range)
    if source.character(at: end - 1) == 0x0A {
      end -= 1
      if end > range.location, source.character(at: end - 1) == 0x0D {
        end -= 1
      }
    } else if source.character(at: end - 1) == 0x0D {
      end -= 1
    }
    return NSRange(location: range.location, length: max(0, end - range.location))
  }

  private static func preferredNewline(in text: String) -> String {
    if text.contains("\r\n") { return "\r\n" }
    if text.contains("\r") { return "\r" }
    return "\n"
  }

  // MARK: - Segment Helpers

  private struct Segment {
    let content: String
    let ending: String
    var fullText: String { content + ending }
  }

  private static func lineSegments(in block: NSString) -> [Segment] {
    if block.length == 0 {
      return [Segment(content: "", ending: "")]
    }
    var segments: [Segment] = []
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
        Segment(
          content: block.substring(
            with: NSRange(location: location, length: contentsEnd - location)),
          ending: block.substring(
            with: NSRange(location: contentsEnd, length: lineEnd - contentsEnd))
        )
      )
      location = lineEnd
    }
    return segments
  }

  private static func reorderedSegments(_ segments: [Segment], order: [Int]) -> [Segment] {
    order.enumerated().map { destination, sourceIndex in
      Segment(content: segments[sourceIndex].content, ending: segments[destination].ending)
    }
  }

  private static func movedSelection(
    originalSelection: NSRange,
    originalRange: NSRange,
    originalSegments: [Segment],
    movedLocation: Int,
    movedSegments: [Segment],
    movedTextLength: Int
  ) -> NSRange {
    guard originalSelection.length == 0 else {
      return NSRange(location: movedLocation, length: movedTextLength)
    }
    let relativeLocation = max(0, originalSelection.location - originalRange.location)
    var offset = 0
    var cursorLine = 0
    var cursorCol = 0
    for (index, segment) in originalSegments.enumerated() {
      let lineLen = segment.fullText.utf16.count
      if relativeLocation <= offset + lineLen || index == originalSegments.count - 1 {
        cursorLine = index
        cursorCol = min(max(0, relativeLocation - offset), segment.content.utf16.count)
        break
      }
      offset += lineLen
    }
    let safeLine = min(max(0, cursorLine), max(0, movedSegments.count - 1))
    let prefixLength = movedSegments.prefix(safeLine).reduce(0) { $0 + $1.fullText.utf16.count }
    let columnOffset =
      movedSegments.indices.contains(safeLine)
      ? min(cursorCol, movedSegments[safeLine].content.utf16.count)
      : 0
    return NSRange(location: movedLocation + prefixLength + columnOffset, length: 0)
  }
}
