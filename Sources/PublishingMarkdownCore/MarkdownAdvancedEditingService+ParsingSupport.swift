import Foundation

extension MarkdownAdvancedEditingService {
  func unwrappedInlineText(
    _ text: String,
    style: MarkdownInlineStyle
  ) -> String? {
    let source = text as NSString
    switch style {
    case .bold:
      return unwrapped(source, markerLength: 2, character: "*")
        ?? unwrapped(source, markerLength: 2, character: "_")
    case .italic:
      if let value = unwrappedOddMarker(source, character: "*") {
        return value
      }
      return unwrappedOddMarker(source, character: "_")
    case .strikethrough:
      return unwrapped(source, markerLength: 2, character: "~")
    case .inlineCode:
      let leading = repeatedCharacterCount("`", fromStartOf: source)
      let trailing = repeatedCharacterCount("`", fromEndOf: source)
      guard leading > 0,
        leading == trailing,
        source.length >= leading * 2
      else {
        return nil
      }
      return source.substring(
        with: NSRange(
          location: leading,
          length: source.length - leading * 2
        ))
    }
  }

  func unwrapped(
    _ source: NSString,
    markerLength: Int,
    character: String
  ) -> String? {
    guard source.length >= markerLength * 2,
      repeatedCharacterCount(character, fromStartOf: source) >= markerLength,
      repeatedCharacterCount(character, fromEndOf: source) >= markerLength
    else {
      return nil
    }
    return source.substring(
      with: NSRange(
        location: markerLength,
        length: source.length - markerLength * 2
      ))
  }

  func unwrappedOddMarker(
    _ source: NSString,
    character: String
  ) -> String? {
    let leading = repeatedCharacterCount(character, fromStartOf: source)
    let trailing = repeatedCharacterCount(character, fromEndOf: source)
    guard leading % 2 == 1,
      trailing % 2 == 1,
      source.length >= 2
    else {
      return nil
    }
    return source.substring(with: NSRange(location: 1, length: source.length - 2))
  }

  func surroundingMarker(
    _ selection: NSRange,
    in source: NSString,
    style: MarkdownInlineStyle
  ) -> String? {
    let character: String
    let requiredCount: Int
    switch style {
    case .bold:
      character = "*"
      requiredCount = 2
    case .italic:
      character = "*"
      requiredCount = 1
    case .strikethrough:
      character = "~"
      requiredCount = 2
    case .inlineCode:
      character = "`"
      requiredCount = 1
    }

    let leading = repeatedCharacterCount(
      character,
      before: selection.location,
      in: source
    )
    let trailing = repeatedCharacterCount(
      character,
      after: NSMaxRange(selection),
      in: source
    )

    let markerCount: Int
    switch style {
    case .italic:
      guard leading % 2 == 1, trailing % 2 == 1 else { return nil }
      markerCount = 1
    case .inlineCode:
      guard leading > 0, leading == trailing else { return nil }
      markerCount = leading
    case .bold, .strikethrough:
      guard leading >= requiredCount, trailing >= requiredCount else { return nil }
      markerCount = requiredCount
    }
    return String(repeating: character, count: markerCount)
  }

  func wrappingMarker(
    for text: String,
    style: MarkdownInlineStyle
  ) -> String {
    guard style == .inlineCode else { return style.defaultMarker }
    let source = text as NSString
    var longestRun = 0
    var currentRun = 0
    for index in 0..<source.length {
      if source.character(at: index) == 0x60 {
        currentRun += 1
        longestRun = max(longestRun, currentRun)
      } else {
        currentRun = 0
      }
    }
    return String(repeating: "`", count: max(1, longestRun + 1))
  }

  func parsedBlockLine(_ line: String) -> MarkdownParsedBlockLine {
    let patterns: [(MarkdownBlockStyle, String, Int, Int)] = [
      (.taskList, #"^([ \t]*)([-+*][ \t]+\[[ xX]\][ \t]*)(.*)$"#, 1, 3),
      (.blockquote, #"^([ \t]*)(>+[ \t]+)(.*)$"#, 1, 3),
      (.orderedList, #"^([ \t]*)([0-9]+[.)][ \t]+)(.*)$"#, 1, 3),
      (.orderedList, #"^([ \t]*)([0-9]+、[ \t]*)(.*)$"#, 1, 3),
      (.unorderedList, #"^([ \t]*)([-+*][ \t]+)(.*)$"#, 1, 3),
    ]

    for (style, pattern, indentationIndex, contentIndex) in patterns {
      guard let match = firstMatch(pattern: pattern, in: line) else { continue }
      let source = line as NSString
      let indentation = source.substring(with: match.range(at: indentationIndex))
      let prefixRange = match.range(at: 2)
      return MarkdownParsedBlockLine(
        indentation: indentation,
        prefix: source.substring(with: prefixRange),
        content: source.substring(with: match.range(at: contentIndex)),
        style: style
      )
    }

    let source = line as NSString
    let indentationMatch = firstMatch(pattern: #"^([ \t]*)(.*)$"#, in: line)
    let indentation =
      indentationMatch.map {
        source.substring(with: $0.range(at: 1))
      } ?? ""
    return MarkdownParsedBlockLine(
      indentation: indentation,
      prefix: "",
      content: source.substring(from: indentation.utf16.count),
      style: nil
    )
  }

  func removingInlineFormatting(from text: String) -> String {
    var result = text
    let replacements: [(String, String)] = [
      (#"(`+)([^\n]*?)\1"#, "$2"),
      (#"\*\*([^\n]+?)\*\*"#, "$1"),
      (#"__([^\n]+?)__"#, "$1"),
      (#"~~([^\n]+?)~~"#, "$1"),
      (#"(?<!\*)\*([^*\n]+?)\*(?!\*)"#, "$1"),
      (#"(?<![[:alnum:]])_([^_\n]+?)_(?![[:alnum:]])"#, "$1"),
    ]
    for (pattern, template) in replacements {
      guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
      let source = result as NSString
      result = regex.stringByReplacingMatches(
        in: result,
        range: NSRange(location: 0, length: source.length),
        withTemplate: template
      )
    }
    return result
  }

  func firstMatch(
    pattern: String,
    in text: String
  ) -> NSTextCheckingResult? {
    let source = text as NSString
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(
        in: text,
        range: NSRange(location: 0, length: source.length)
      ),
      match.range == NSRange(location: 0, length: source.length)
    else {
      return nil
    }
    return match
  }

  func repeatedCharacterCount(
    _ character: String,
    fromStartOf source: NSString
  ) -> Int {
    guard let unit = character.utf16.first, character.utf16.count == 1 else { return 0 }
    var count = 0
    while count < source.length, source.character(at: count) == unit {
      count += 1
    }
    return count
  }

  func repeatedCharacterCount(
    _ character: String,
    fromEndOf source: NSString
  ) -> Int {
    guard let unit = character.utf16.first, character.utf16.count == 1 else { return 0 }
    var count = 0
    while count < source.length, source.character(at: source.length - count - 1) == unit {
      count += 1
    }
    return count
  }

  func repeatedCharacterCount(
    _ character: String,
    before location: Int,
    in source: NSString
  ) -> Int {
    guard let unit = character.utf16.first, character.utf16.count == 1 else { return 0 }
    var count = 0
    while location - count - 1 >= 0, source.character(at: location - count - 1) == unit {
      count += 1
    }
    return count
  }

  func repeatedCharacterCount(
    _ character: String,
    after location: Int,
    in source: NSString
  ) -> Int {
    guard let unit = character.utf16.first, character.utf16.count == 1 else { return 0 }
    var count = 0
    while location + count < source.length, source.character(at: location + count) == unit {
      count += 1
    }
    return count
  }

  func intersectsFencedCode(
    in source: NSString,
    range: NSRange
  ) -> Bool {
    let lineRange = source.lineRange(
      for: NSRange(location: min(range.location, source.length), length: 0)
    )
    if isInsideFencedCodeBlock(source, before: lineRange.location) {
      return true
    }

    guard range.length > 0 else { return false }
    let text = source.substring(with: range) as NSString
    return lineSegments(in: text).contains { segment in
      MarkdownCodeRangeScanner.isOpeningFenceLine(segment.content)
    }
  }

  func isInsideFencedCodeBlock(
    _ source: NSString,
    before location: Int
  ) -> Bool {
    MarkdownCodeRangeScanner.isInsideFencedCodeBlock(source, before: location)
  }

  func preferredNewline(in text: String) -> String {
    if text.contains("\r\n") {
      return "\r\n"
    }
    if text.contains("\r") {
      return "\r"
    }
    return "\n"
  }

  func text(
    at location: Int,
    length: Int,
    in source: NSString
  ) -> String? {
    guard location >= 0,
      length >= 0,
      location <= source.length,
      length <= source.length - location
    else {
      return nil
    }
    let subrange = NSRange(location: location, length: length)
    guard Range(subrange, in: source as String) != nil else { return nil }
    return source.substring(with: subrange)
  }

  func clamped(
    _ range: NSRange,
    in text: String
  ) -> NSRange? {
    guard range.location >= 0, range.length >= 0 else { return nil }
    let length = (text as NSString).length
    let location = min(range.location, length)
    let candidate = NSRange(
      location: location,
      length: min(range.length, max(0, length - location))
    )
    guard Range(candidate, in: text) != nil else { return nil }
    return candidate
  }
}

enum MarkdownInlineStyle: Equatable {
  case bold
  case italic
  case strikethrough
  case inlineCode

  var defaultMarker: String {
    switch self {
    case .bold:
      return "**"
    case .italic:
      return "*"
    case .strikethrough:
      return "~~"
    case .inlineCode:
      return "`"
    }
  }
}

enum MarkdownBlockStyle: Equatable {
  case blockquote
  case unorderedList
  case orderedList
  case taskList
}

struct MarkdownParsedBlockLine {
  var indentation: String
  var prefix: String
  var content: String
  var style: MarkdownBlockStyle?
}

struct MarkdownAdvancedLineSegment {
  var content: String
  var ending: String

  var fullText: String {
    content + ending
  }
}

struct MarkdownPrefixChange {
  var oldLength: Int
  var newLength: Int
}
