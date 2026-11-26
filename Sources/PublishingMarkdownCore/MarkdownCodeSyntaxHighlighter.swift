import Foundation

public enum MarkdownCodeTokenKind: String, CaseIterable, Equatable, Hashable, Sendable {
  case plain
  case keyword
  case type
  case string
  case number
  case comment
  case attribute
}

public struct MarkdownCodeToken: Equatable, Sendable {
  public let text: String
  public let kind: MarkdownCodeTokenKind

  public init(text: String, kind: MarkdownCodeTokenKind) {
    self.text = text
    self.kind = kind
  }
}

public struct MarkdownCodeUTF16TokenRun: Equatable, Sendable {
  public let kind: MarkdownCodeTokenKind
  public let range: NSRange

  public init(kind: MarkdownCodeTokenKind, range: NSRange) {
    self.kind = kind
    self.range = range
  }
}

public struct MarkdownCodeInlinePalette: Equatable, Sendable {
  public var keyword: String
  public var type: String
  public var string: String
  public var number: String
  public var comment: String
  public var attribute: String

  public init(
    keyword: String,
    type: String,
    string: String,
    number: String,
    comment: String,
    attribute: String
  ) {
    self.keyword = keyword
    self.type = type
    self.string = string
    self.number = number
    self.comment = comment
    self.attribute = attribute
  }

  public static let atomOneDark = MarkdownCodeInlinePalette(
    keyword: "#c678dd",
    type: "#e5c07b",
    string: "#98c379",
    number: "#d19a66",
    comment: "#7f848e",
    attribute: "#61afef"
  )
}

public enum MarkdownCodeHTMLMode: Equatable, Sendable {
  case cssClasses
  case inlineStyles(MarkdownCodeInlinePalette)
}

/// Zero-dependency, 100% offline lexical code highlighter shared across the native
/// TextKit 2 editor viewport, the split-pane HTML preview, and WeChat/Zhihu rich-text copy.
public enum MarkdownCodeSyntaxHighlighter {
  private static let maxSingleSliceUTF16Length = 16_384

  enum LanguageFamily {
    case cLike(keywords: Set<String>, caseInsensitiveKeywords: Bool, supportsBacktickStrings: Bool)
    case scriptHash(keywords: Set<String>, supportsTripleQuotes: Bool, supportsShellVars: Bool)
    case sql
    case json
    case yamlOrToml
    case markup
    case stylesheet
  }

  public static func canonicalLanguage(_ raw: String?) -> String {
    guard let raw else { return "" }
    let firstToken =
      raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(whereSeparator: { $0.isWhitespace || $0 == "{" })
      .first
      .map(String.init) ?? ""
    switch firstToken.lowercased() {
    case "js", "jsx", "mjs", "cjs": return "javascript"
    case "ts", "tsx": return "typescript"
    case "py": return "python"
    case "rb": return "ruby"
    case "rs": return "rust"
    case "kt", "kts": return "kotlin"
    case "sh", "zsh", "shell", "console": return "bash"
    case "yml": return "yaml"
    case "c++", "cc", "cxx", "hpp", "hxx": return "cpp"
    case "h": return "c"
    case "cs", "c#": return "csharp"
    case "objective-c", "obj-c", "mm": return "objc"
    case "htm", "xml", "svg", "vue", "svelte": return "html"
    case "scss", "less": return "css"
    case "md": return "markdown"
    default: return firstToken.lowercased()
    }
  }

  public static func tokens(in source: String, language: String? = nil) -> [MarkdownCodeToken] {
    guard !source.isEmpty else { return [] }
    let nsSource = source as NSString
    let fullRange = NSRange(location: 0, length: nsSource.length)
    let runs = scanAllRuns(in: source, nsSource: nsSource, language: canonicalLanguage(language))
    var result: [MarkdownCodeToken] = []
    var cursor = 0
    for run in runs where run.range.length > 0 && NSMaxRange(run.range) <= fullRange.length {
      if run.range.location > cursor {
        let plainText = nsSource.substring(
          with: NSRange(location: cursor, length: run.range.location - cursor)
        )
        appendToken(plainText, kind: .plain, into: &result)
      }
      appendToken(nsSource.substring(with: run.range), kind: run.kind, into: &result)
      cursor = NSMaxRange(run.range)
    }
    if cursor < fullRange.length {
      appendToken(
        nsSource.substring(with: NSRange(location: cursor, length: fullRange.length - cursor)),
        kind: .plain,
        into: &result
      )
    }
    return result
  }

  public static func highlightedHTML(
    for source: String,
    language: String?,
    mode: MarkdownCodeHTMLMode = .cssClasses
  ) -> String {
    guard !source.isEmpty else { return "" }
    let lexed = tokens(in: source, language: language)
    var html = ""
    html.reserveCapacity(source.utf8.count + lexed.count * 24)
    for token in lexed {
      let escaped = MarkupEscaping.html(token.text)
      if token.kind == .plain {
        html += escaped
        continue
      }
      switch mode {
      case .cssClasses:
        html += "<span class=\"\(cssClass(for: token.kind))\">\(escaped)</span>"
      case .inlineStyles(let palette):
        html +=
          "<span style=\"color: \(inlineColor(for: token.kind, palette: palette));\">\(escaped)</span>"
      }
    }
    return html
  }

  /// Computes non-plain UTF-16 token runs for a fenced code block slice inside `viewportRange`.
  public static func utf16TokenRuns(
    in source: NSString,
    fencedBlockRange: NSRange,
    clipTo viewportRange: NSRange
  ) -> [MarkdownCodeUTF16TokenRun] {
    guard fencedBlockRange.location >= 0,
      fencedBlockRange.length > 0,
      NSMaxRange(fencedBlockRange) <= source.length
    else {
      return []
    }
    let intersection = NSIntersectionRange(fencedBlockRange, viewportRange)
    guard intersection.length > 0 else { return [] }

    let openLineRange = source.lineRange(
      for: NSRange(location: fencedBlockRange.location, length: 0)
    )
    let openLine = trimLineEnding(source.substring(with: openLineRange))
    guard let fenceInfo = parseOpeningFence(openLine, lineLocation: openLineRange.location) else {
      return []
    }

    var runs: [MarkdownCodeUTF16TokenRun] = []
    if let infoRange = fenceInfo.infoRange {
      let clippedInfo = NSIntersectionRange(infoRange, viewportRange)
      if clippedInfo.length > 0 {
        runs.append(MarkdownCodeUTF16TokenRun(kind: .attribute, range: clippedInfo))
      }
    }

    let interiorStart = NSMaxRange(openLineRange)
    guard interiorStart < NSMaxRange(fencedBlockRange) else {
      return runs
    }

    var interiorEnd = NSMaxRange(fencedBlockRange)
    let lastCharLocation = max(interiorStart, interiorEnd - 1)
    let lastLineRange = source.lineRange(for: NSRange(location: lastCharLocation, length: 0))
    if lastLineRange.location >= interiorStart {
      let lastLine = trimLineEnding(source.substring(with: lastLineRange))
      if isClosingFence(lastLine, marker: fenceInfo.marker, minCount: fenceInfo.markerCount) {
        interiorEnd = lastLineRange.location
      }
    }

    guard interiorEnd > interiorStart else { return runs }
    let fullInteriorRange = NSRange(location: interiorStart, length: interiorEnd - interiorStart)
    let visibleInterior = NSIntersectionRange(fullInteriorRange, viewportRange)
    guard visibleInterior.length > 0 else { return runs }

    let scanRange: NSRange
    if fullInteriorRange.length <= maxSingleSliceUTF16Length {
      scanRange = fullInteriorRange
    } else {
      let paddedStart = max(fullInteriorRange.location, visibleInterior.location - 2_048)
      let paddedEnd = min(NSMaxRange(fullInteriorRange), NSMaxRange(visibleInterior) + 2_048)
      let aligned = source.lineRange(
        for: NSRange(location: paddedStart, length: max(0, paddedEnd - paddedStart))
      )
      scanRange = NSIntersectionRange(aligned, fullInteriorRange)
    }
    guard scanRange.length > 0 else { return runs }

    let slice = source.substring(with: scanRange)
    let localRuns = scanAllRuns(
      in: slice,
      nsSource: slice as NSString,
      language: canonicalLanguage(fenceInfo.language)
    )
    for local in localRuns {
      let docRange = NSRange(
        location: scanRange.location + local.range.location,
        length: local.range.length
      )
      let clipped = NSIntersectionRange(docRange, viewportRange)
      if clipped.length > 0 {
        runs.append(MarkdownCodeUTF16TokenRun(kind: local.kind, range: clipped))
      }
    }
    return runs
  }

  // MARK: - Core Scanners

  private static func scanAllRuns(
    in source: String,
    nsSource: NSString,
    language: String
  ) -> [MarkdownCodeUTF16TokenRun] {
    switch family(for: language) {
    case .markup:
      return scanMarkup(nsSource)
    case .json:
      return scanJSON(nsSource)
    case .yamlOrToml:
      return scanYAMLOrTOML(nsSource)
    case .stylesheet:
      return scanStylesheet(nsSource)
    case .sql:
      return scanCode(
        source: source,
        nsSource: nsSource,
        keywords: sqlKeywords,
        caseInsensitiveKeywords: true,
        slashComments: true,
        hashComments: false,
        dashComments: true,
        tripleQuotes: false,
        backtickStrings: true,
        shellVariables: false
      )
    case .scriptHash(let keywords, let tripleQuotes, let shellVars):
      return scanCode(
        source: source,
        nsSource: nsSource,
        keywords: keywords,
        caseInsensitiveKeywords: false,
        slashComments: false,
        hashComments: true,
        dashComments: false,
        tripleQuotes: tripleQuotes,
        backtickStrings: shellVars,
        shellVariables: shellVars
      )
    case .cLike(let keywords, let caseInsensitive, let backtickStrings):
      return scanCode(
        source: source,
        nsSource: nsSource,
        keywords: keywords,
        caseInsensitiveKeywords: caseInsensitive,
        slashComments: true,
        hashComments: false,
        dashComments: false,
        tripleQuotes: true,
        backtickStrings: backtickStrings,
        shellVariables: false
      )
    }
  }

  private static func scanCode(
    source: String,
    nsSource: NSString,
    keywords: Set<String>,
    caseInsensitiveKeywords: Bool,
    slashComments: Bool,
    hashComments: Bool,
    dashComments: Bool,
    tripleQuotes: Bool,
    backtickStrings: Bool,
    shellVariables: Bool
  ) -> [MarkdownCodeUTF16TokenRun] {
    var runs: [MarkdownCodeUTF16TokenRun] = []
    let length = nsSource.length
    var cursor = 0

    while cursor < length {
      let ch = nsSource.character(at: cursor)
      let next: unichar = cursor + 1 < length ? nsSource.character(at: cursor + 1) : 0

      if slashComments, ch == 47, next == 47 {  // //
        let end = lineContentEnd(in: nsSource, from: cursor + 2)
        runs.append(.init(kind: .comment, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if slashComments, ch == 47, next == 42 {  // /* */
        let close = nsSource.range(
          of: "*/",
          options: [],
          range: NSRange(location: cursor + 2, length: length - (cursor + 2))
        )
        let end = close.location == NSNotFound ? length : NSMaxRange(close)
        runs.append(.init(kind: .comment, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if hashComments, ch == 35 {  // #
        if next == 91 {  // #[attr] in Rust, not hash comment unless hashComments
          // In hash-comment languages, # is always a comment.
        }
        let end = lineContentEnd(in: nsSource, from: cursor + 1)
        runs.append(.init(kind: .comment, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if !hashComments, ch == 35, next == 91 {  // #[derive(...)] Rust attribute
        let close = nsSource.range(
          of: "]",
          options: [],
          range: NSRange(location: cursor + 2, length: length - (cursor + 2))
        )
        let end =
          close.location == NSNotFound
          ? lineContentEnd(in: nsSource, from: cursor) : NSMaxRange(close)
        runs.append(.init(kind: .attribute, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if dashComments, ch == 45, next == 45 {  // --
        let end = lineContentEnd(in: nsSource, from: cursor + 2)
        runs.append(.init(kind: .comment, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }

      // Triple quotes """ or '''
      if tripleQuotes, ch == 34 || ch == 39, cursor + 2 < length,
        nsSource.character(at: cursor + 1) == ch,
        nsSource.character(at: cursor + 2) == ch
      {
        let delimiter = ch == 34 ? "\"\"\"" : "'''"
        let close = nsSource.range(
          of: delimiter,
          options: [],
          range: NSRange(location: cursor + 3, length: length - (cursor + 3))
        )
        let end = close.location == NSNotFound ? length : NSMaxRange(close)
        runs.append(.init(kind: .string, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }

      // Standard strings "...", '...', `...`
      if ch == 34 || ch == 39 || (backtickStrings && ch == 96) {
        let end = scanQuotedString(in: nsSource, from: cursor, quote: ch, allowMultiline: ch == 96)
        runs.append(.init(kind: .string, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }

      // @attribute / @decorator
      if ch == 64, cursor + 1 < length, isASCIIIdentifierStart(nsSource.character(at: cursor + 1)) {
        var end = cursor + 2
        while end < length, isASCIIIdentifierPart(nsSource.character(at: end)) {
          end += 1
        }
        runs.append(.init(kind: .attribute, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }

      // $VAR / ${VAR} in shell
      if shellVariables, ch == 36, cursor + 1 < length {
        if next == 123 {
          let close = nsSource.range(
            of: "}",
            options: [],
            range: NSRange(location: cursor + 2, length: length - (cursor + 2))
          )
          if close.location != NSNotFound {
            let end = NSMaxRange(close)
            runs.append(
              .init(kind: .attribute, range: NSRange(location: cursor, length: end - cursor)))
            cursor = end
            continue
          }
        } else if isASCIIIdentifierStart(next) || isASCIIDigit(next) {
          var end = cursor + 2
          while end < length, isASCIIIdentifierPart(nsSource.character(at: end)) {
            end += 1
          }
          runs.append(
            .init(kind: .attribute, range: NSRange(location: cursor, length: end - cursor)))
          cursor = end
          continue
        }
      }

      // Numbers
      if isASCIIDigit(ch) {
        var end = cursor + 1
        while end < length, isNumberContinuation(nsSource.character(at: end)) {
          end += 1
        }
        runs.append(.init(kind: .number, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }

      // Identifiers & Keywords
      if isIdentifierStart(in: nsSource, at: cursor) {
        var end = cursor + 1
        while end < length, isIdentifierPart(in: nsSource, at: end) {
          end += 1
        }
        let tokenRange = NSRange(location: cursor, length: end - cursor)
        let word = nsSource.substring(with: tokenRange)
        let lookup = caseInsensitiveKeywords ? word.lowercased() : word
        if keywords.contains(lookup) {
          runs.append(.init(kind: .keyword, range: tokenRange))
        } else if let first = word.unicodeScalars.first,
          CharacterSet.uppercaseLetters.contains(first)
        {
          runs.append(.init(kind: .type, range: tokenRange))
        }
        cursor = end
        continue
      }

      cursor += 1
    }
    _ = source
    return runs
  }
}
