import Foundation

public struct LocalKaTeXPreviewReplacement: Hashable, Sendable {
  public var token: String
  public var html: String
  public var isBlock: Bool
  public var source: String

  public init(token: String, html: String, isBlock: Bool, source: String = "") {
    self.token = token
    self.html = html
    self.isBlock = isBlock
    self.source = source
  }
}

public struct LocalKaTeXPreviewPreparation: Hashable, Sendable {
  public var markdown: String
  public var replacements: [LocalKaTeXPreviewReplacement]

  public init(
    markdown: String,
    replacements: [LocalKaTeXPreviewReplacement]
  ) {
    self.markdown = markdown
    self.replacements = replacements
  }
}

/// A bundled, offline KaTeX-compatible subset for common article formulas.
/// It intentionally does not claim to implement the full KaTeX grammar.
public enum LocalKaTeXPreviewService {
  private static let patterns: [(NSRegularExpression, Bool)] = [
    (#"(?s)(?<!\\)\$\$(.+?)(?<!\\)\$\$"#, true),
    (#"(?s)(?<!\\)\\\[(.+?)(?<!\\)\\\]"#, true),
    (#"(?<!\\)\$(?!\$)([^$\n]+?)(?<!\\)\$(?!\$)"#, false),
    (#"(?<!\\)\\\(([^\n]+?)(?<!\\)\\\)"#, false),
  ].compactMap { pattern, isBlock in
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
    return (regex, isBlock)
  }

  public static func prepare(markdown: String) -> LocalKaTeXPreviewPreparation {
    guard
      MarkdownEmbeddedHTMLService.containsASCII(UInt8(ascii: "$"), in: markdown)
        || MarkdownEmbeddedHTMLService.containsASCII(UInt8(ascii: "\\"), in: markdown)
    else {
      return LocalKaTeXPreviewPreparation(markdown: markdown, replacements: [])
    }
    let source = markdown as NSString
    let protectedRanges = combinedProtectedRanges(in: markdown, source: source)
    var candidates: [(range: NSRange, source: String, isBlock: Bool)] = []
    for (regex, isBlock) in patterns {
      var protectedIndex = 0
      for match in regex.matches(
        in: markdown,
        range: NSRange(location: 0, length: source.length)
      ) {
        while protectedIndex < protectedRanges.count,
          NSMaxRange(protectedRanges[protectedIndex]) <= match.range.location
        {
          protectedIndex += 1
        }
        if protectedIndex < protectedRanges.count,
          protectedRanges[protectedIndex].location < NSMaxRange(match.range)
        {
          continue
        }
        let formula = source.substring(with: match.range(at: 1))
        guard !formula.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
        candidates.append((match.range, formula, isBlock))
      }
    }

    var selected: [(range: NSRange, source: String, isBlock: Bool)] = []
    for candidate in candidates.sorted(by: { lhs, rhs in
      if lhs.range.location == rhs.range.location {
        return lhs.range.length > rhs.range.length
      }
      return lhs.range.location < rhs.range.location
    }) {
      if let last = selected.last, NSMaxRange(last.range) > candidate.range.location { continue }
      selected.append(candidate)
    }
    guard !selected.isEmpty else {
      return LocalKaTeXPreviewPreparation(markdown: markdown, replacements: [])
    }

    let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    var prepared = ""
    prepared.reserveCapacity(markdown.utf8.count)
    var cursor = 0
    var replacements: [LocalKaTeXPreviewReplacement] = []
    for (offset, candidate) in selected.enumerated() {
      let index = selected.count - offset - 1
      let token = "REPOPRESSLOCALMATH\(nonce)\(index)TOKEN"
      let html = render(candidate.source, displayMode: candidate.isBlock)
      replacements.append(
        LocalKaTeXPreviewReplacement(
          token: token,
          html: html,
          isBlock: candidate.isBlock,
          source: candidate.source
        ))
      let gap = NSRange(location: cursor, length: candidate.range.location - cursor)
      prepared += source.substring(with: gap)
      prepared += candidate.isBlock ? "\n\n\(token)\n\n" : token
      cursor = NSMaxRange(candidate.range)
    }
    prepared += source.substring(from: cursor)
    return LocalKaTeXPreviewPreparation(markdown: prepared, replacements: replacements.reversed())
  }

  public static func restore(
    renderedHTML: String,
    replacements: [LocalKaTeXPreviewReplacement]
  ) -> String {
    let blockMap = Dictionary(
      replacements.filter(\.isBlock).map { ($0.token, $0.html) },
      uniquingKeysWith: { first, _ in first }
    )
    let restored = MarkdownEmbeddedHTMLService.restoringBlockTokens(
      blockMap,
      prefix: "REPOPRESSLOCALMATH",
      suffix: "TOKEN",
      in: renderedHTML
    )
    let inline = replacements.filter { !$0.isBlock }.map {
      (token: $0.token, html: $0.html, source: $0.source)
    }
    return restoreInlineTokens(in: restored, replacements: inline)
  }

  public static func restoreInlineTokens(
    in renderedHTML: String,
    replacements: [(token: String, html: String, source: String)]
  ) -> String {
    guard !replacements.isEmpty else { return renderedHTML }
    let replacementMap = Dictionary(
      replacements.map { ($0.token, $0) },
      uniquingKeysWith: { first, _ in first }
    )
    return MarkdownEmbeddedHTMLService.mapRenderedHTMLSegments(in: renderedHTML) {
      segment, insideTag in
      replaceMathTokens(in: segment, replacementMap: replacementMap, insideTag: insideTag)
    }
  }

  private static func replaceMathTokens(
    in text: String,
    replacementMap: [String: (token: String, html: String, source: String)],
    insideTag: Bool
  ) -> String {
    MarkdownEmbeddedHTMLService.replacingTokensByPrefix(
      "REPOPRESSLOCALMATH",
      suffix: "TOKEN",
      in: text
    ) { token in
      guard let item = replacementMap[token] else { return nil }
      if insideTag {
        let rawAttribute = item.source.isEmpty ? item.html : "$\(item.source)$"
        return MarkupEscaping.htmlDoubleQuotedAttribute(rawAttribute)
      }
      return item.html
    }
  }

  public static func render(_ formula: String, displayMode: Bool = false) -> String {
    let characters = Array(formula)
    var startIndex = 0
    let content = renderExpression(
      characters,
      index: &startIndex,
      limit: characters.count,
      stopAtClosingBrace: false
    )
    let safeContent = content.nilIfEmpty ?? MarkupEscaping.html(formula)
    let className = displayMode ? "local-katex-display" : "local-katex-inline"
    let label = MarkupEscaping.html(
      "本地 KaTeX 公式预览：\(formula.trimmingCharacters(in: .whitespacesAndNewlines))"
    )
    if displayMode {
      return "<div class=\"local-katex \(className)\" role=\"img\" aria-label=\"\(label)\">\(safeContent)</div>"
    }
    return "<span class=\"local-katex \(className)\" role=\"img\" aria-label=\"\(label)\">\(safeContent)</span>"
  }
}

private extension LocalKaTeXPreviewService {
  static let commandMap: [String: String] = [
    "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ",
    "epsilon": "ϵ", "theta": "θ", "lambda": "λ", "mu": "μ",
    "pi": "π", "sigma": "σ", "phi": "φ", "omega": "ω",
    "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ",
    "Pi": "Π", "Sigma": "Σ", "Phi": "Φ", "Omega": "Ω",
    "times": "×", "cdot": "·", "pm": "±", "leq": "≤",
    "geq": "≥", "neq": "≠", "infty": "∞", "sum": "∑",
    "prod": "∏", "int": "∫", "to": "→", "rightarrow": "→",
    "leftarrow": "←", "approx": "≈", "in": "∈",
  ]

  static func combinedProtectedRanges(in markdown: String, source: NSString) -> [NSRange] {
    var ranges = MarkdownCodeRangeScanner.scan(source).allRanges
    ranges.append(contentsOf: MarkdownEmbeddedHTMLService.htmlTagRanges(in: markdown))
    if MarkdownEmbeddedHTMLService.containsASCII(UInt8(ascii: "]"), in: markdown) {
      ranges.append(contentsOf: markdownLinkDestinationRanges(in: source))
    }
    guard ranges.count > 1 else { return ranges }
    ranges.sort {
      if $0.location == $1.location { return $0.length > $1.length }
      return $0.location < $1.location
    }
    var merged: [NSRange] = []
    merged.reserveCapacity(ranges.count)
    for range in ranges where range.length > 0 {
      if let last = merged.last, NSMaxRange(last) >= range.location {
        let unionEnd = max(NSMaxRange(last), NSMaxRange(range))
        merged[merged.count - 1] = NSRange(
          location: last.location,
          length: unionEnd - last.location
        )
      } else {
        merged.append(range)
      }
    }
    return merged
  }

  static func markdownLinkDestinationRanges(in source: NSString) -> [NSRange] {
    var ranges: [NSRange] = []
    var cursor = 0
    while cursor < source.length {
      let hit = source.range(
        of: "](",
        options: [],
        range: NSRange(location: cursor, length: source.length - cursor)
      )
      guard hit.location != NSNotFound else { break }
      var scan = NSMaxRange(hit)
      while scan < source.length {
        let unit = source.character(at: scan)
        if unit == 32 || unit == 9 {
          scan += 1
        } else {
          break
        }
      }
      guard scan < source.length else { break }
      let destStart = scan
      if source.character(at: scan) == 60 {  // <...>
        scan += 1
        while scan < source.length {
          let unit = source.character(at: scan)
          if unit == 92 {  // backslash
            scan += 2
            continue
          }
          if unit == 62 {  // >
            scan += 1
            break
          }
          if unit == 10 || unit == 13 { break }
          scan += 1
        }
      } else {
        var parenDepth = 0
        while scan < source.length {
          let unit = source.character(at: scan)
          if unit == 92 {  // backslash
            scan += 2
            continue
          }
          if unit == 40 {  // (
            parenDepth += 1
          } else if unit == 41 {  // )
            if parenDepth == 0 { break }
            parenDepth -= 1
          } else if unit == 32 || unit == 9 || unit == 10 || unit == 13 {
            break
          }
          scan += 1
        }
      }
      if scan > destStart {
        ranges.append(NSRange(location: destStart, length: scan - destStart))
      }
      cursor = max(NSMaxRange(hit), scan)
    }

    // Reference-style link definitions: [label]: destination
    cursor = 0
    while cursor < source.length {
      let refHit = source.range(
        of: "]:",
        options: [],
        range: NSRange(location: cursor, length: source.length - cursor)
      )
      guard refHit.location != NSNotFound else { break }
      let lineRange = source.lineRange(for: NSRange(location: refHit.location, length: 0))
      var scan = NSMaxRange(refHit)
      let lineEnd = NSMaxRange(lineRange)
      while scan < lineEnd {
        let unit = source.character(at: scan)
        if unit == 32 || unit == 9 {
          scan += 1
        } else {
          break
        }
      }
      let destStart = scan
      while scan < lineEnd {
        let unit = source.character(at: scan)
        if unit == 32 || unit == 9 || unit == 10 || unit == 13 { break }
        scan += 1
      }
      if scan > destStart {
        ranges.append(NSRange(location: destStart, length: scan - destStart))
      }
      cursor = lineEnd
    }
    return ranges
  }

  static func renderExpression(
    _ characters: [Character],
    index: inout Int,
    limit: Int,
    stopAtClosingBrace: Bool,
    depth: Int = 0
  ) -> String {
    var output = ""
    while index < limit {
      let character = characters[index]
      if character == "}" {
        if stopAtClosingBrace { index += 1; break }
        index += 1
        continue
      }
      if character == "{" {
        index += 1
        if depth < 64 {
          output += renderExpression(
            characters,
            index: &index,
            limit: limit,
            stopAtClosingBrace: true,
            depth: depth + 1
          )
        }
        continue
      }
      if character == "\\" {
        index += 1
        let commandStart = index
        while index < limit, characters[index].isLetter { index += 1 }
        if commandStart == index {
          if index < limit {
            appendEscapedCharacter(characters[index], to: &output)
            index += 1
          }
          continue
        }
        let command = String(characters[commandStart ..< index])
        switch command {
        case "frac":
          let numerator = consumeGroup(characters, index: &index, limit: limit, depth: depth)
          let denominator = consumeGroup(characters, index: &index, limit: limit, depth: depth)
          if let numerator, let denominator {
            output += "<span class=\"math-fraction\"><span class=\"math-numerator\">\(numerator)</span><span class=\"math-denominator\">\(denominator)</span></span>"
          }
        case "sqrt":
          let body = consumeGroup(characters, index: &index, limit: limit, depth: depth) ?? ""
          output += "<span class=\"math-root\"><span class=\"math-root-sign\">√</span><span>\(body)</span></span>"
        case "text", "mathrm", "mathbf", "mathit", "operatorname":
          let body = consumeGroup(characters, index: &index, limit: limit, depth: depth) ?? ""
          output += "<span class=\"math-\(command.lowercased())\">\(body)</span>"
        case "left", "right":
          continue
        default:
          output += escape(commandMap[command] ?? "\\\(command)")
        }
        continue
      }
      if character == "^" || character == "_" {
        index += 1
        let body =
          consumeAtom(characters, index: &index, limit: limit, depth: depth)
          ?? ""
        let tag = character == "^" ? "sup" : "sub"
        output += "<\(tag)>\(body)</\(tag)>"
        continue
      }
      if character.isWhitespace {
        output += " "
      } else {
        appendEscapedCharacter(character, to: &output)
      }
      index += 1
    }
    return output
  }

  static func consumeGroup(
    _ characters: [Character], index: inout Int, limit: Int, depth: Int
  ) -> String? {
    while index < limit, characters[index].isWhitespace { index += 1 }
    guard index < limit, characters[index] == "{" else {
      return consumeAtom(characters, index: &index, limit: limit, depth: depth)
    }
    index += 1
    let start = index
    var openBraces = 1
    while index < limit, openBraces > 0 {
      if characters[index] == "{" { openBraces += 1 }
      if characters[index] == "}" { openBraces -= 1 }
      index += 1
    }
    guard openBraces == 0 else { return nil }
    let end = index - 1
    guard depth < 64 else { return escape(String(characters[start..<end])) }
    var nestedIndex = start
    return renderExpression(
      characters,
      index: &nestedIndex,
      limit: end,
      stopAtClosingBrace: false,
      depth: depth + 1
    )
  }

  static func consumeAtom(
    _ characters: [Character], index: inout Int, limit: Int, depth: Int
  ) -> String? {
    while index < limit, characters[index].isWhitespace { index += 1 }
    guard index < limit else { return nil }
    if characters[index] == "{" {
      return consumeGroup(characters, index: &index, limit: limit, depth: depth)
    }
    if characters[index] == "\\" {
      index += 1
      let start = index
      while index < limit, characters[index].isLetter { index += 1 }
      let command = String(characters[start ..< index])
      return escape(commandMap[command] ?? "\\\(command)")
    }
    var escaped = ""
    appendEscapedCharacter(characters[index], to: &escaped)
    index += 1
    return escaped
  }

  static func appendEscapedCharacter(_ character: Character, to output: inout String) {
    switch character {
    case "&": output += "&amp;"
    case "<": output += "&lt;"
    case ">": output += "&gt;"
    case "\"": output += "&quot;"
    case "'": output += "&#39;"
    default: output.append(character)
    }
  }

  static func escape(_ value: String) -> String {
    MarkupEscaping.html(value)
  }
}
