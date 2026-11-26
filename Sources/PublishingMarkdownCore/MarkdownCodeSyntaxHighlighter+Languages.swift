import Foundation

extension MarkdownCodeSyntaxHighlighter {
  struct OpeningFenceInfo {
    let marker: unichar
    let markerCount: Int
    let language: String
    let infoRange: NSRange?
  }

  static func family(for language: String) -> LanguageFamily {
    switch language {
    case "html", "markdown":
      return .markup
    case "json", "jsonc":
      return .json
    case "yaml", "toml", "ini", "conf":
      return .yamlOrToml
    case "css":
      return .stylesheet
    case "sql":
      return .sql
    case "python":
      return .scriptHash(
        keywords: pythonKeywords, supportsTripleQuotes: true, supportsShellVars: false)
    case "ruby":
      return .scriptHash(
        keywords: rubyKeywords, supportsTripleQuotes: false, supportsShellVars: false)
    case "bash", "dockerfile", "makefile":
      return .scriptHash(
        keywords: shellKeywords, supportsTripleQuotes: false, supportsShellVars: true)
    case "javascript", "typescript", "go":
      return .cLike(
        keywords: commonCLikeKeywords,
        caseInsensitiveKeywords: false,
        supportsBacktickStrings: true
      )
    default:
      return .cLike(
        keywords: commonCLikeKeywords,
        caseInsensitiveKeywords: false,
        supportsBacktickStrings: false
      )
    }
  }

  static func parseOpeningFence(_ line: String, lineLocation: Int) -> OpeningFenceInfo? {
    let ns = line as NSString
    var cursor = 0
    while cursor < ns.length, cursor < 3, ns.character(at: cursor) == 32 {
      cursor += 1
    }
    guard cursor < ns.length else { return nil }
    let marker = ns.character(at: cursor)
    guard marker == 96 || marker == 126 else { return nil }
    let markerStart = cursor
    while cursor < ns.length, ns.character(at: cursor) == marker {
      cursor += 1
    }
    let markerCount = cursor - markerStart
    guard markerCount >= 3 else { return nil }
    while cursor < ns.length {
      let ws = ns.character(at: cursor)
      if ws == 32 || ws == 9 { cursor += 1 } else { break }
    }
    let restRange = NSRange(location: cursor, length: ns.length - cursor)
    let rest = ns.substring(with: restRange).trimmingCharacters(in: .whitespaces)
    if marker == 96, rest.contains("`") {
      return nil
    }
    let infoRange: NSRange? =
      rest.isEmpty
      ? nil
      : NSRange(location: lineLocation + cursor, length: (rest as NSString).length)
    return OpeningFenceInfo(
      marker: marker,
      markerCount: markerCount,
      language: rest,
      infoRange: infoRange
    )
  }

  static func isClosingFence(_ line: String, marker: unichar, minCount: Int) -> Bool {
    let ns = line as NSString
    var cursor = 0
    while cursor < ns.length, cursor < 3, ns.character(at: cursor) == 32 {
      cursor += 1
    }
    let start = cursor
    while cursor < ns.length, ns.character(at: cursor) == marker {
      cursor += 1
    }
    guard cursor - start >= minCount else { return false }
    while cursor < ns.length {
      let ws = ns.character(at: cursor)
      guard ws == 32 || ws == 9 else { return false }
      cursor += 1
    }
    return true
  }

  static func trimLineEnding(_ text: String) -> String {
    var result = text
    while result.last == "\n" || result.last == "\r" {
      result.removeLast()
    }
    return result
  }

  static func appendToken(
    _ text: String,
    kind: MarkdownCodeTokenKind,
    into tokens: inout [MarkdownCodeToken]
  ) {
    guard !text.isEmpty else { return }
    if let last = tokens.last, last.kind == kind {
      tokens[tokens.count - 1] = MarkdownCodeToken(text: last.text + text, kind: kind)
    } else {
      tokens.append(MarkdownCodeToken(text: text, kind: kind))
    }
  }

  static func cssClass(for kind: MarkdownCodeTokenKind) -> String {
    switch kind {
    case .plain: "tok-plain"
    case .keyword: "tok-kw"
    case .type: "tok-ty"
    case .string: "tok-str"
    case .number: "tok-num"
    case .comment: "tok-com"
    case .attribute: "tok-attr"
    }
  }

  static func inlineColor(
    for kind: MarkdownCodeTokenKind,
    palette: MarkdownCodeInlinePalette
  ) -> String {
    switch kind {
    case .plain: "#abb2bf"
    case .keyword: palette.keyword
    case .type: palette.type
    case .string: palette.string
    case .number: palette.number
    case .comment: palette.comment
    case .attribute: palette.attribute
    }
  }

  static func scanQuotedString(
    in nsSource: NSString,
    from start: Int,
    quote: unichar,
    allowMultiline: Bool
  ) -> Int {
    let length = nsSource.length
    var cursor = start + 1
    var escaped = false
    while cursor < length {
      let ch = nsSource.character(at: cursor)
      if !allowMultiline, ch == 10 || ch == 13 {
        return cursor
      }
      cursor += 1
      if escaped {
        escaped = false
      } else if ch == 92 {
        escaped = true
      } else if ch == quote {
        return cursor
      }
    }
    return cursor
  }

  static func lineContentEnd(in nsSource: NSString, from location: Int) -> Int {
    var cursor = location
    let length = nsSource.length
    while cursor < length {
      let ch = nsSource.character(at: cursor)
      if ch == 10 || ch == 13 { break }
      cursor += 1
    }
    return cursor
  }

  static func isASCIIDigit(_ ch: unichar) -> Bool {
    ch >= 48 && ch <= 57
  }

  static func isHexDigit(_ ch: unichar) -> Bool {
    isASCIIDigit(ch) || (ch >= 65 && ch <= 70) || (ch >= 97 && ch <= 102)
  }

  static func isNumberContinuation(_ ch: unichar) -> Bool {
    isHexDigit(ch) || ch == 46 || ch == 95 || ch == 120 || ch == 88 || ch == 111 || ch == 79
  }

  static func isASCIIIdentifierStart(_ ch: unichar) -> Bool {
    (ch >= 65 && ch <= 90) || (ch >= 97 && ch <= 122) || ch == 95
  }

  static func isASCIIIdentifierPart(_ ch: unichar) -> Bool {
    isASCIIIdentifierStart(ch) || isASCIIDigit(ch)
  }

  static func isIdentifierStart(in nsSource: NSString, at index: Int) -> Bool {
    let ch = nsSource.character(at: index)
    if isASCIIIdentifierStart(ch) { return true }
    guard let scalar = UnicodeScalar(ch) else { return false }
    return CharacterSet.letters.contains(scalar)
  }

  static func isIdentifierPart(in nsSource: NSString, at index: Int) -> Bool {
    let ch = nsSource.character(at: index)
    if isASCIIIdentifierPart(ch) { return true }
    guard let scalar = UnicodeScalar(ch) else { return false }
    return CharacterSet.alphanumerics.contains(scalar)
  }

  static let commonCLikeKeywords: Set<String> = [
    "actor", "any", "as", "async", "await", "break", "case", "catch", "class", "const",
    "continue", "default", "defer", "deinit", "do", "else", "enum", "export", "extends",
    "extension", "fallthrough", "false", "fileprivate", "final", "fn", "for", "from", "func",
    "function", "go", "guard", "if", "impl", "implements", "import", "in", "init", "inout",
    "interface", "internal", "is", "let", "loop", "match", "mod", "mut", "mutating", "namespace",
    "new", "nil", "nonisolated", "null", "open", "operator", "override", "package", "private",
    "protocol", "pub", "public", "repeat", "rethrows", "return", "select", "self", "Self",
    "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "trait",
    "true", "try", "type", "typealias", "typeof", "undefined", "unsafe", "use", "var", "void",
    "where", "while", "yield",
  ]

  static let pythonKeywords: Set<String> = [
    "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
    "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
    "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise", "return",
    "self", "try", "while", "with", "yield",
  ]

  static let rubyKeywords: Set<String> = [
    "alias", "and", "begin", "break", "case", "class", "def", "defined", "do", "else", "elsif",
    "end", "ensure", "false", "for", "if", "in", "module", "next", "nil", "not", "or", "redo",
    "rescue", "retry", "return", "self", "super", "then", "true", "undef", "unless", "until",
    "when", "while", "yield",
  ]

  static let shellKeywords: Set<String> = [
    "case", "cd", "do", "done", "echo", "elif", "else", "esac", "eval", "exec", "exit",
    "export", "false", "fi", "for", "function", "if", "in", "local", "printf", "read",
    "readonly", "return", "select", "set", "shift", "source", "then", "trap", "true", "unset",
    "until", "while",
  ]

  static let sqlKeywords: Set<String> = [
    "add", "all", "alter", "and", "as", "asc", "between", "by", "case", "check", "column",
    "constraint", "count", "create", "cross", "database", "default", "delete", "desc",
    "distinct", "drop", "else", "end", "exists", "false", "foreign", "from", "full", "group",
    "having", "if", "in", "index", "inner", "insert", "into", "is", "join", "key", "left",
    "like", "limit", "not", "null", "offset", "on", "or", "order", "outer", "primary",
    "references", "replace", "returning", "right", "select", "set", "table", "then", "true",
    "union", "unique", "update", "values", "view", "when", "where", "with",
  ]
}
