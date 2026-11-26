import Foundation

public struct MarkdownOutlineHeading: Equatable, Identifiable, Sendable {
  public let level: Int
  public let title: String
  public let range: NSRange

  public var id: String {
    "heading-\(level)-\(range.location)"
  }

  public var navigationRange: NSRange {
    NSRange(location: range.location, length: 0)
  }
}

public enum MarkdownOutlineParser {
  /// Checks cancellation at each line start; observed cancellation returns nil, never a partial outline.
  /// Empty input has no line checks and returns an empty outline.
  public static func parse(
    _ markdown: String,
    shouldCancel: @escaping @Sendable () -> Bool = { false }
  ) -> [MarkdownOutlineHeading]? {
    let source = markdown as NSString
    var headings: [MarkdownOutlineHeading] = []
    var lineStart = 0
    var pendingSetextCandidate: SetextCandidate?
    var fence: Fence?

    while lineStart < source.length {
      guard !shouldCancel() else {
        return nil
      }

      let line = nextLine(in: source, startingAt: lineStart)
      let text = source.substring(with: line.contentRange)

      if let openFence = fence {
        if isClosingFence(text, matching: openFence) {
          fence = nil
        }
        pendingSetextCandidate = nil
        lineStart = line.nextLocation
        continue
      }

      if let openedFence = openingFence(in: text) {
        fence = openedFence
        pendingSetextCandidate = nil
        lineStart = line.nextLocation
        continue
      }

      if isIndentedCode(text) {
        pendingSetextCandidate = nil
        lineStart = line.nextLocation
        continue
      }

      if let atx = atxHeading(in: text, lineRange: line.contentRange) {
        headings.append(atx)
        pendingSetextCandidate = nil
        lineStart = line.nextLocation
        continue
      }

      if let level = setextLevel(in: text), let candidate = pendingSetextCandidate {
        headings.append(
          MarkdownOutlineHeading(
            level: level,
            title: candidate.title,
            range: candidate.range
          )
        )
        pendingSetextCandidate = nil
        lineStart = line.nextLocation
        continue
      }

      pendingSetextCandidate = setextCandidate(in: text, lineRange: line.contentRange)
      lineStart = line.nextLocation
    }

    return headings
  }

  /// Requires headings in ascending UTF-16 range.location order, as returned by parse.
  public static func activeHeading(
    in headings: [MarkdownOutlineHeading],
    selectionLocation: Int
  ) -> MarkdownOutlineHeading? {
    var lowerBound = 0
    var upperBound = headings.count

    while lowerBound < upperBound {
      let middle = lowerBound + (upperBound - lowerBound) / 2
      if headings[middle].range.location <= selectionLocation {
        lowerBound = middle + 1
      } else {
        upperBound = middle
      }
    }

    guard lowerBound > 0 else {
      return nil
    }
    return headings[lowerBound - 1]
  }

  /// Cooperatively forwards caller cancellation to the detached parser without changing polling semantics.
  public static func parseInBackground(
    _ markdown: String,
    priority: TaskPriority = .utility,
    shouldCancel: @escaping @Sendable () -> Bool = { false }
  ) async -> [MarkdownOutlineHeading]? {
    let task = Task.detached(priority: priority) {
      parse(
        markdown,
        shouldCancel: {
          Task.isCancelled || shouldCancel()
        }
      )
    }

    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private struct SourceLine {
    let contentRange: NSRange
    let nextLocation: Int
  }

  private struct SetextCandidate {
    let title: String
    let range: NSRange
  }

  private struct Fence {
    let marker: unichar
    let length: Int
  }

  private static func nextLine(in source: NSString, startingAt location: Int) -> SourceLine {
    var contentEnd = location
    while contentEnd < source.length {
      let character = source.character(at: contentEnd)
      if character == 0x0A || character == 0x0D {
        break
      }
      contentEnd += 1
    }

    var nextLocation = contentEnd
    if nextLocation < source.length {
      let firstNewlineCharacter = source.character(at: nextLocation)
      nextLocation += 1
      if firstNewlineCharacter == 0x0D,
        nextLocation < source.length,
        source.character(at: nextLocation) == 0x0A {
        nextLocation += 1
      }
    }

    return SourceLine(
      contentRange: NSRange(location: location, length: contentEnd - location),
      nextLocation: nextLocation
    )
  }

  private static func indentation(in line: NSString) -> (width: Int, contentStart: Int) {
    var index = 0
    var width = 0
    while index < line.length {
      switch line.character(at: index) {
      case 0x20:
        width += 1
        index += 1
      case 0x09:
        width += 4
        index += 1
      default:
        return (width, index)
      }
    }
    return (width, index)
  }

  private static func isIndentedCode(_ line: String) -> Bool {
    let source = line as NSString
    let indent = indentation(in: source)
    return indent.width >= 4 && indent.contentStart < source.length
  }

  private static func openingFence(in line: String) -> Fence? {
    let source = line as NSString
    let indent = indentation(in: source)
    guard indent.width <= 3, indent.contentStart < source.length else {
      return nil
    }

    let marker = source.character(at: indent.contentStart)
    guard marker == 0x60 || marker == 0x7E else {
      return nil
    }
    let markerCount = repeatedMarkerCount(in: source, from: indent.contentStart, marker: marker)
    guard markerCount >= 3 else {
      return nil
    }

    if marker == 0x60 {
      let suffixRange = NSRange(
        location: indent.contentStart + markerCount,
        length: source.length - indent.contentStart - markerCount
      )
      guard source.range(of: "`", range: suffixRange).location == NSNotFound else {
        return nil
      }
    }
    return Fence(marker: marker, length: markerCount)
  }

  private static func isClosingFence(_ line: String, matching fence: Fence) -> Bool {
    let source = line as NSString
    let indent = indentation(in: source)
    guard indent.width <= 3,
      indent.contentStart < source.length,
      source.character(at: indent.contentStart) == fence.marker
    else {
      return false
    }

    let markerCount = repeatedMarkerCount(
      in: source,
      from: indent.contentStart,
      marker: fence.marker
    )
    guard markerCount >= fence.length else {
      return false
    }
    return containsOnlyWhitespace(
      source,
      from: indent.contentStart + markerCount
    )
  }

  private static func repeatedMarkerCount(
    in source: NSString,
    from location: Int,
    marker: unichar
  ) -> Int {
    var index = location
    while index < source.length, source.character(at: index) == marker {
      index += 1
    }
    return index - location
  }

  private static func containsOnlyWhitespace(_ source: NSString, from location: Int) -> Bool {
    guard location < source.length else {
      return true
    }
    for index in location ..< source.length {
      let character = source.character(at: index)
      if character != 0x20 && character != 0x09 {
        return false
      }
    }
    return true
  }

  private static func atxHeading(
    in line: String,
    lineRange: NSRange
  ) -> MarkdownOutlineHeading? {
    let source = line as NSString
    let indent = indentation(in: source)
    guard indent.width <= 3, indent.contentStart < source.length else {
      return nil
    }

    let level = repeatedMarkerCount(in: source, from: indent.contentStart, marker: 0x23)
    guard (1 ... 6).contains(level) else {
      return nil
    }
    let contentStart = indent.contentStart + level
    if contentStart < source.length {
      let separator = source.character(at: contentStart)
      guard separator == 0x20 || separator == 0x09 else {
        return nil
      }
    }

    var title = source.substring(from: contentStart)
      .trimmingCharacters(in: .whitespaces)
    title = removingOptionalATXClosingSequence(from: title)
    guard !title.isEmpty else {
      return nil
    }
    return MarkdownOutlineHeading(level: level, title: title, range: lineRange)
  }

  private static func removingOptionalATXClosingSequence(from title: String) -> String {
    let source = title as NSString
    var markerStart = source.length
    while markerStart > 0, source.character(at: markerStart - 1) == 0x23 {
      markerStart -= 1
    }
    guard markerStart < source.length else {
      return title
    }
    guard markerStart > 0 else {
      return ""
    }
    let precedingCharacter = source.character(at: markerStart - 1)
    guard precedingCharacter == 0x20 || precedingCharacter == 0x09 else {
      return title
    }

    return source.substring(to: markerStart)
      .trimmingCharacters(in: .whitespaces)
  }

  private static func setextLevel(in line: String) -> Int? {
    let source = line as NSString
    let indent = indentation(in: source)
    guard indent.width <= 3, indent.contentStart < source.length else {
      return nil
    }

    let marker = source.character(at: indent.contentStart)
    guard marker == 0x3D || marker == 0x2D else {
      return nil
    }
    let markerCount = repeatedMarkerCount(in: source, from: indent.contentStart, marker: marker)
    guard markerCount > 0,
      containsOnlyWhitespace(source, from: indent.contentStart + markerCount)
    else {
      return nil
    }
    return marker == 0x3D ? 1 : 2
  }

  private static func setextCandidate(
    in line: String,
    lineRange: NSRange
  ) -> SetextCandidate? {
    let source = line as NSString
    let indent = indentation(in: source)
    guard indent.width <= 3 else {
      return nil
    }
    let title = line.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else {
      return nil
    }
    return SetextCandidate(title: title, range: lineRange)
  }
}
