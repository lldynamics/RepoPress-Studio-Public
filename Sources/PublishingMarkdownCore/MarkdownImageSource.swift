import Foundation
import PublishingCoreSupport

/// The small, deliberately supported image dialect used by the editor's image layout.
public struct MarkdownImageSource: Equatable, Sendable {
  public enum Alignment: String, Equatable, Sendable {
    case left
    case center
    case right
  }

  public let reference: String
  public let altText: String
  public let title: String?
  public let widthPercent: Int?
  public let alignment: Alignment?

  public init(
    reference: String,
    altText: String,
    title: String? = nil,
    widthPercent: Int? = nil,
    alignment: Alignment? = nil
  ) {
    self.reference = reference
    self.altText = altText
    self.title = title
    self.widthPercent = widthPercent.map { min(100, max(25, $0)) }
    self.alignment = alignment
  }

  /// Parses one complete Markdown image or one supported editor-owned HTML image.
  public static func parse(_ source: String) -> Self? {
    guard source.utf16.count <= 65_536 else { return nil }
    let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.contains(where: \.isNewline) else { return nil }
    if let html = parseHTML(trimmed) { return html }
    return parseMarkdown(trimmed)
  }

  public func rendered() -> String {
    if alignment != nil || widthPercent != nil {
      let renderedAlignment = (alignment ?? .center).rawValue
      let renderedWidth = widthPercent ?? 100
      return
        "<p align=\"\(renderedAlignment)\"><img src=\"\(MarkupEscaping.htmlDoubleQuotedAttribute(reference))\" alt=\"\(MarkupEscaping.htmlDoubleQuotedAttribute(altText))\"\(title.map { " title=\"\(MarkupEscaping.htmlDoubleQuotedAttribute($0))\"" } ?? "") width=\"\(renderedWidth)%\"></p>"
    }
    let destination =
      reference.contains(where: { $0 == " " || $0 == "\t" || $0 == "(" || $0 == ")" })
      ? "<\(reference)>" : reference
    let titlePart = title.map { " \"\(Self.escapeMarkdownTitle($0))\"" } ?? ""
    return "![\(Self.escapeMarkdownAlt(altText))](\(destination)\(titlePart))"
  }

  /// Finds only complete, line-contained images outside fenced and inline code.
  public static func occurrences(in markdown: String) -> [(range: NSRange, image: Self)] {
    let source = markdown as NSString
    let codeRanges = MarkdownCodeRangeScanner.scan(markdown).allRanges
    var result: [(range: NSRange, image: Self)] = []
    var location = 0
    while location < source.length {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      source.getLineStart(
        &lineStart, end: &lineEnd, contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0))
      let lineRange = NSRange(location: lineStart, length: max(0, contentsEnd - lineStart))
      guard lineRange.length <= 65_536 else {
        location = max(lineEnd, location + 1)
        continue
      }
      let line = source.substring(with: lineRange)
      let leading = line.prefix { $0 == " " || $0 == "\t" }
      let trailing = line.reversed().prefix { $0 == " " || $0 == "\t" }
      let start = lineRange.location + leading.utf16.count
      let length = max(0, lineRange.length - leading.utf16.count - trailing.count)
      let candidateRange = NSRange(location: start, length: length)
      if length > 0
        && !codeRanges.contains(where: { NSIntersectionRange($0, candidateRange).length > 0 }),
        let image = parse(source.substring(with: candidateRange))
      {
        result.append((candidateRange, image))
      }
      location = max(lineEnd, location + 1)
    }
    return result
  }

  private static func parseMarkdown(_ source: String) -> Self? {
    guard source.hasPrefix("!["), let closeAlt = closing(source, from: 2, open: "[", close: "]"),
      closeAlt + 1 < source.count,
      source[source.index(source.startIndex, offsetBy: closeAlt + 1)] == "("
    else { return nil }
    let openIndex = source.index(source.startIndex, offsetBy: closeAlt + 2)
    guard
      let close = closingParen(
        source, from: source.distance(from: source.startIndex, to: openIndex)),
      source.index(source.startIndex, offsetBy: close + 1) == source.endIndex
    else { return nil }
    let inside = String(source[openIndex..<source.index(source.startIndex, offsetBy: close)])
    guard let parsed = parseDestinationAndTitle(inside) else { return nil }
    return Self(
      reference: parsed.reference,
      altText: unescapeMarkdown(
        String(
          source[
            source.index(
              source.startIndex, offsetBy: 2)..<source.index(source.startIndex, offsetBy: closeAlt)]
        )), title: parsed.title)
  }

  private static func parseHTML(_ source: String) -> Self? {
    var cursor = source.startIndex
    guard consume("<p align=\"", from: source, cursor: &cursor),
      let alignmentEnd = source[cursor...].firstIndex(of: "\"")
    else { return nil }
    guard let alignment = Alignment(rawValue: String(source[cursor..<alignmentEnd])) else {
      return nil
    }
    cursor = source.index(after: alignmentEnd)
    guard consume("><img src=\"", from: source, cursor: &cursor),
      let reference = quotedValue(from: source, cursor: &cursor),
      consume(" alt=\"", from: source, cursor: &cursor),
      let altText = quotedValue(from: source, cursor: &cursor)
    else { return nil }
    var title: String?
    if source[cursor...].hasPrefix(" title=\"") {
      guard consume(" title=\"", from: source, cursor: &cursor),
        let value = quotedValue(from: source, cursor: &cursor)
      else { return nil }
      title = value
    }
    guard consume(" width=\"", from: source, cursor: &cursor),
      let widthString = quotedValue(from: source, cursor: &cursor),
      widthString.hasSuffix("%"), let width = Int(widthString.dropLast()),
      (25...100).contains(width), consume("></p>", from: source, cursor: &cursor),
      cursor == source.endIndex
    else { return nil }
    let decodedReference = unescapeHTML(reference)
    guard isSafeReference(decodedReference) else { return nil }
    return Self(
      reference: decodedReference, altText: unescapeHTML(altText), title: title.map(unescapeHTML),
      widthPercent: width, alignment: alignment)
  }

  private static func closing(_ value: String, from: Int, open: Character, close: Character) -> Int?
  {
    var escaped = false
    for (index, character) in value.enumerated() where index >= from {
      if escaped {
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == close {
        return index
      }
    }
    return nil
  }
  private static func closingParen(_ value: String, from: Int) -> Int? {
    var depth = 0
    var quote: Character?
    var escaped = false
    var inAngle = false
    var previous: Character?
    for (index, c) in value.enumerated() where index >= from {
      defer { previous = c }
      if escaped {
        escaped = false
        continue
      }
      if c == "\\" {
        escaped = true
        continue
      }
      if let activeQuote = quote {
        if c == activeQuote { quote = nil }
        continue
      }
      if c == "<" {
        inAngle = true
        continue
      }
      if c == ">" {
        inAngle = false
        continue
      }
      if inAngle { continue }
      if c == "\"" || c == "'", previous?.isWhitespace == true {
        quote = c
      } else if c == "(" {
        depth += 1
      } else if c == ")" {
        if depth == 0 { return index }
        depth -= 1
      }
    }
    return nil
  }
  private static func consume(_ value: String, from source: String, cursor: inout String.Index)
    -> Bool
  {
    guard source[cursor...].hasPrefix(value) else { return false }
    cursor = source.index(cursor, offsetBy: value.count)
    return true
  }
  private static func quotedValue(from source: String, cursor: inout String.Index) -> String? {
    var result = ""
    while cursor < source.endIndex {
      let c = source[cursor]
      cursor = source.index(after: cursor)
      if c == "\"" {
        return result
      } else {
        result.append(c)
      }
    }
    return nil
  }
  private static func parseDestinationAndTitle(_ value: String) -> (
    reference: String, title: String?
  )? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var destination = trimmed
    var title: String?
    let remainder: Substring
    if trimmed.hasPrefix("<") {
      guard let end = trimmed.firstIndex(of: ">") else { return nil }
      destination = String(trimmed[...end])
      remainder = Substring(
        String(trimmed[trimmed.index(after: end)...]).trimmingCharacters(in: .whitespaces))
    } else if let firstSpace = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) {
      destination = String(trimmed[..<firstSpace])
      remainder = Substring(
        String(trimmed[trimmed.index(after: firstSpace)...]).trimmingCharacters(in: .whitespaces))
    } else {
      remainder = ""
    }
    if !remainder.isEmpty {
      guard remainder.count >= 2,
        (remainder.first == "\"" && remainder.last == "\"")
          || (remainder.first == "'" && remainder.last == "'")
      else { return nil }
      title = unescapeMarkdown(String(remainder.dropFirst().dropLast()))
    }
    if destination.hasPrefix("<") {
      guard let end = destination.firstIndex(of: ">"), end != destination.startIndex else {
        return nil
      }
      destination = String(destination[destination.index(after: destination.startIndex)..<end])
    }
    guard !destination.isEmpty,
      !destination.contains(where: \.isNewline),
      isSafeReference(destination)
    else {
      return nil
    }
    return (unescapeMarkdown(destination), title)
  }
  private static func isSafeReference(_ value: String) -> Bool {
    let lowercased = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return !lowercased.hasPrefix("javascript:") && !lowercased.hasPrefix("vbscript:")
      && !lowercased.hasPrefix("data:")
      && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
  }
  private static func unescapeMarkdown(_ value: String) -> String {
    value.replacingOccurrences(of: "\\]", with: "]").replacingOccurrences(of: "\\[", with: "[")
      .replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
  }
  private static func escapeMarkdownAlt(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "[", with: "\\[")
      .replacingOccurrences(of: "]", with: "\\]")
  }
  private static func escapeMarkdownTitle(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
  }
  public static func unescapeHTML(_ value: String) -> String {
    var result = ""
    var index = value.startIndex
    while index < value.endIndex {
      if value[index] == "&", let end = value[index...].firstIndex(of: ";") {
        let entity = value[index...end]
        let replacement = [
          "&amp;": "&", "&quot;": "\"", "&lt;": "<", "&gt;": ">", "&#39;": "'", "&apos;": "'",
        ][String(entity)]
        if let replacement {
          result += replacement
          index = value.index(after: end)
          continue
        }
      }
      result.append(value[index])
      index = value.index(after: index)
    }
    return result
  }
}
