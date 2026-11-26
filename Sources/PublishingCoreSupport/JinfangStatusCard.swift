import Foundation
import RepoPressCore

public struct JinfangStatusRow: Equatable, Sendable {
  public var label: String
  public var value: String

  public init(label: String, value: String) {
    self.label = label
    self.value = value
  }
}

public enum JinfangStatusCardError: Error, LocalizedError, Sendable {
  case unsupportedSyntax

  public var errorDescription: String? {
    "此状态卡的 Front Matter 语法无法安全地结构化编辑，请在源码中修改。"
  }
}

/// Edits only extra.status_rows. The source envelope and body remain authoritative.
public enum JinfangStatusCard {
  public static func rows(in source: String) throws -> [JinfangStatusRow] {
    try Scan(source).rows.map(\.row)
  }

  public static func replacingRows(in source: String, with rows: [JinfangStatusRow]) throws
    -> String
  {
    let scan = try Scan(source)
    guard scan.rows.map(\.row) != rows else { return source }
    if let valueRange = scan.valueRange {
      // Editing existing slots preserves formatting and every embedded comment.
      if scan.rows.count == rows.count {
        var edits: [(Range<String.Index>, String)] = []
        for (old, new) in zip(scan.rows, rows) {
          if old.row.label != new.label { edits.append((old.label, quoted(new.label))) }
          if old.row.value != new.value { edits.append((old.value, quoted(new.value))) }
        }
        return applying(edits, to: source)
      }
      let comments = scan.valueComments.map { String(source[$0]) }
      let rendered = render(rows, newline: scan.newline, comments: comments)
      return applying([(valueRange, rendered)], to: source)
    }
    let field = "status_rows = " + render(rows, newline: scan.newline) + scan.newline
    let addition = (scan.extraInsertion == nil ? "[extra]" + scan.newline : "") + field
    return applying([(scan.insertion..<scan.insertion, addition)], to: source)
  }

  private static func render(
    _ rows: [JinfangStatusRow], newline: String, comments: [String] = []
  ) -> String {
    guard !rows.isEmpty || !comments.isEmpty else { return "[]" }
    let lines =
      comments.map { "  " + $0 }
      + rows.map {
        "  { label = \(quoted($0.label)), value = \(quoted($0.value)) },"
      }
    return "[" + newline + lines.joined(separator: newline) + newline + "]"
  }

  private static func quoted(_ value: String) -> String {
    ImportedFrontMatter.quoted(value).replacingOccurrences(of: "\u{7F}", with: "\\u007F")
  }

  private static func applying(_ edits: [(Range<String.Index>, String)], to source: String)
    -> String
  {
    var result = source
    for (range, replacement) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
      result.replaceSubrange(range, with: replacement)
    }
    return result
  }
}

extension JinfangStatusCard {
  fileprivate struct RowSource {
    var row: JinfangStatusRow
    var label: Range<String.Index>
    var value: Range<String.Index>
  }

  fileprivate struct Token {
    enum Kind: Equatable {
      case word(String)
      case string(String?)
      case symbol(Character)
      case newline, comment
    }
    var kind: Kind
    var range: Range<String.Index>
  }

  fileprivate struct Scan {
    var rows: [RowSource] = []
    var valueRange: Range<String.Index>?
    var valueComments: [Range<String.Index>] = []
    var extraInsertion: String.Index?
    var insertion: String.Index
    var newline: String

    init(_ source: String) throws {
      let split = ImportedFrontMatter.split(source)
      guard var envelope = split.frontMatter, envelope.syntax == .toml else {
        throw JinfangStatusCardError.unsupportedSyntax
      }
      // The shared LF splitter leaves the closing line's CR in a CRLF envelope.
      // Trim only that scanner copy; every edit still targets the original source.
      if envelope.rawBlock.hasSuffix("+++\r") { envelope.rawBlock.removeLast() }
      guard source.hasPrefix(envelope.rawBlock),
        let openingBreak = source.firstIndex(where: \.isNewline),
        let closingBreak = envelope.rawBlock.lastIndex(where: \.isNewline)
      else { throw JinfangStatusCardError.unsupportedSyntax }
      let firstEnd = source.index(after: openingBreak)
      let closingStart = envelope.rawBlock.index(after: closingBreak)
      guard envelope.rawBlock[closingStart...] == "+++" else {
        throw JinfangStatusCardError.unsupportedSyntax
      }
      // The shared scanner catches ambiguous mappings, duplicate keys/tables, and
      // unterminated multiline syntax before this narrower editor touches source.
      do { _ = try envelope.replacing([:]) } catch {
        throw JinfangStatusCardError.unsupportedSyntax
      }
      let closingOffset = envelope.rawBlock.distance(
        from: envelope.rawBlock.startIndex, to: closingStart)
      let closing = source.index(source.startIndex, offsetBy: closingOffset)
      insertion = closing
      newline = source.contains("\r\n") ? "\r\n" : "\n"
      let tokens = try tokenize(source, in: firstEnd..<closing)
      var position = 0
      var section: [String] = []
      var sawExtra = false
      while position < tokens.count {
        if tokens[position].kind == .newline || tokens[position].kind == .comment {
          position += 1
          continue
        }
        if tokens[position].kind == .symbol("[") {
          let start = position
          while position < tokens.count, tokens[position].kind != .newline { position += 1 }
          let header = Array(tokens[start..<position].filter { $0.kind != .comment })
          let isArray = header.count > 1 && header[1].kind == .symbol("[")
          let padding = isArray ? 2 : 1
          guard header.count >= padding * 2 + 1,
            header.prefix(padding).allSatisfy({ $0.kind == .symbol("[") }),
            header.suffix(padding).allSatisfy({ $0.kind == .symbol("]") })
          else { throw JinfangStatusCardError.unsupportedSyntax }
          section = try keyPath(Array(header.dropFirst(padding).dropLast(padding)))
          if section == ["extra"] {
            guard !isArray, !sawExtra else { throw JinfangStatusCardError.unsupportedSyntax }
            sawExtra = true
            extraInsertion = position < tokens.count ? tokens[position].range.upperBound : closing
          }
          if section.starts(with: ["extra", "status_rows"]) {
            throw JinfangStatusCardError.unsupportedSyntax
          }
          continue
        }
        let keyStart = position
        while position < tokens.count, tokens[position].kind != .symbol("="),
          tokens[position].kind != .newline
        { position += 1 }
        guard position < tokens.count, tokens[position].kind == .symbol("=") else {
          throw JinfangStatusCardError.unsupportedSyntax
        }
        let key = try keyPath(Array(tokens[keyStart..<position]))
        // Inline/dotted extra mappings can seal tables or collide with additions.
        if section.isEmpty, key.first == "extra" { throw JinfangStatusCardError.unsupportedSyntax }
        let path = section + key
        position += 1
        let valueStart = position
        var depth = 0
        while position < tokens.count {
          let kind = tokens[position].kind
          if kind == .newline, depth == 0 { break }
          if kind == .symbol("[") || kind == .symbol("{") { depth += 1 }
          if kind == .symbol("]") || kind == .symbol("}") { depth -= 1 }
          guard depth >= 0 else { throw JinfangStatusCardError.unsupportedSyntax }
          position += 1
        }
        guard depth == 0 else { throw JinfangStatusCardError.unsupportedSyntax }
        if path.starts(with: ["extra", "status_rows"]) {
          guard path.count == 2, valueRange == nil else {
            throw JinfangStatusCardError.unsupportedSyntax
          }
          let raw = Array(tokens[valueStart..<position])
          let meaningful = raw.filter { $0.kind != .newline && $0.kind != .comment }
          guard let first = meaningful.first, let last = meaningful.last else {
            throw JinfangStatusCardError.unsupportedSyntax
          }
          valueRange = first.range.lowerBound..<last.range.upperBound
          valueComments = raw.filter {
            $0.kind == .comment && $0.range.lowerBound < last.range.upperBound
          }.map(\.range)
          rows = try parseRows(meaningful)
        }
      }
      insertion = extraInsertion ?? closing
    }
  }

  fileprivate static func keyPath(_ tokens: [Token]) throws -> [String] {
    var result: [String] = []
    for (index, token) in tokens.enumerated() {
      if index.isMultiple(of: 2) {
        switch token.kind {
        case .word(let key)
        where !key.isEmpty
          && key.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
          }):
          result.append(key)
        case .string(let key?): result.append(key)
        default: throw JinfangStatusCardError.unsupportedSyntax
        }
      } else if token.kind != .symbol(".") {
        throw JinfangStatusCardError.unsupportedSyntax
      }
    }
    guard !tokens.isEmpty, !tokens.count.isMultiple(of: 2) else {
      throw JinfangStatusCardError.unsupportedSyntax
    }
    return result
  }

  fileprivate static func parseRows(_ tokens: [Token]) throws -> [RowSource] {
    var position = 0
    func consume(_ kind: Token.Kind) throws {
      guard position < tokens.count, tokens[position].kind == kind else {
        throw JinfangStatusCardError.unsupportedSyntax
      }
      position += 1
    }
    try consume(.symbol("["))
    var rows: [RowSource] = []
    while position < tokens.count, tokens[position].kind != .symbol("]") {
      try consume(.symbol("{"))
      var fields: [String: (String, Range<String.Index>)] = [:]
      while position < tokens.count, tokens[position].kind != .symbol("}") {
        let keyStart = position
        while position < tokens.count, tokens[position].kind != .symbol("=") { position += 1 }
        let key = try keyPath(Array(tokens[keyStart..<position]))
        guard key.count == 1, ["label", "value"].contains(key[0]), fields[key[0]] == nil else {
          throw JinfangStatusCardError.unsupportedSyntax
        }
        try consume(.symbol("="))
        guard position < tokens.count, case .string(let value?) = tokens[position].kind else {
          throw JinfangStatusCardError.unsupportedSyntax
        }
        fields[key[0]] = (value, tokens[position].range)
        position += 1
        if position < tokens.count, tokens[position].kind == .symbol(",") {
          position += 1
          guard position < tokens.count, tokens[position].kind != .symbol("}") else {
            throw JinfangStatusCardError.unsupportedSyntax
          }
        } else {
          break
        }
      }
      try consume(.symbol("}"))
      guard let label = fields["label"], let value = fields["value"] else {
        throw JinfangStatusCardError.unsupportedSyntax
      }
      rows.append(
        RowSource(row: .init(label: label.0, value: value.0), label: label.1, value: value.1))
      if position < tokens.count, tokens[position].kind == .symbol(",") {
        position += 1
      } else {
        break
      }
    }
    try consume(.symbol("]"))
    guard position == tokens.count else { throw JinfangStatusCardError.unsupportedSyntax }
    return rows
  }

  fileprivate static func tokenize(_ source: String, in range: Range<String.Index>) throws
    -> [Token]
  {
    var position = range.lowerBound
    var tokens: [Token] = []
    while position < range.upperBound {
      let start = position
      let character = source[position]
      position = source.index(after: position)
      if character == "\n" || character == "\r\n" || character == "\r" {
        tokens.append(Token(kind: .newline, range: start..<position))
      } else if character.isWhitespace {
        continue
      } else if character == "#" {
        while position < range.upperBound, !source[position].isNewline {
          position = source.index(after: position)
        }
        tokens.append(Token(kind: .comment, range: start..<position))
      } else if character == "\"" || character == "'" {
        let triple = String(repeating: String(character), count: 3)
        let isMultiline = source[start..<range.upperBound].hasPrefix(triple)
        if isMultiline { position = source.index(start, offsetBy: 3) }
        var closed = false
        while position < range.upperBound {
          if isMultiline, source[position..<range.upperBound].hasPrefix(triple) {
            position = source.index(position, offsetBy: 3)
            closed = true
            break
          }
          let next = source[position]
          position = source.index(after: position)
          if !isMultiline, next == character {
            closed = true
            break
          }
          if !isMultiline, next == "\n" || next == "\r" || next == "\r\n" {
            throw JinfangStatusCardError.unsupportedSyntax
          }
          if character == "\"", next == "\\" {
            guard position < range.upperBound else {
              throw JinfangStatusCardError.unsupportedSyntax
            }
            position = source.index(after: position)
          }
        }
        guard closed else { throw JinfangStatusCardError.unsupportedSyntax }
        let value = isMultiline ? nil : try decode(String(source[start..<position]))
        tokens.append(Token(kind: .string(value), range: start..<position))
      } else if "[]=,{}.".contains(character) {
        tokens.append(Token(kind: .symbol(character), range: start..<position))
      } else {
        while position < range.upperBound, !source[position].isWhitespace,
          !"[]=,{}.#\"'".contains(source[position])
        { position = source.index(after: position) }
        tokens.append(Token(kind: .word(String(source[start..<position])), range: start..<position))
      }
    }
    return tokens
  }

  fileprivate static func decode(_ raw: String) throws -> String {
    let content = Array(raw.dropFirst().dropLast())
    guard
      !content.contains(where: {
        $0.unicodeScalars.contains { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7F }
      })
    else {
      throw JinfangStatusCardError.unsupportedSyntax
    }
    if raw.first == "'" { return String(content) }
    var result = ""
    var position = 0
    let escapes: [Character: Character] = [
      "b": "\u{08}", "t": "\t", "n": "\n", "f": "\u{0C}", "r": "\r", "\"": "\"", "\\": "\\",
    ]
    while position < content.count {
      let character = content[position]
      position += 1
      guard character == "\\" else {
        result.append(character)
        continue
      }
      guard position < content.count else { throw JinfangStatusCardError.unsupportedSyntax }
      let escape = content[position]
      position += 1
      if let decoded = escapes[escape] {
        result.append(decoded)
      } else if escape == "u" || escape == "U" {
        let count = escape == "u" ? 4 : 8
        guard position + count <= content.count,
          content[position..<(position + count)].allSatisfy({ $0.isASCII && $0.isHexDigit }),
          let value = UInt32(String(content[position..<(position + count)]), radix: 16),
          let scalar = UnicodeScalar(value)
        else { throw JinfangStatusCardError.unsupportedSyntax }
        result.unicodeScalars.append(scalar)
        position += count
      } else {
        throw JinfangStatusCardError.unsupportedSyntax
      }
    }
    return result
  }
}
