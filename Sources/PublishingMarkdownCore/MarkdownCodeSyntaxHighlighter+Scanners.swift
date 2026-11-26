import Foundation

extension MarkdownCodeSyntaxHighlighter {
  static func scanJSON(_ nsSource: NSString) -> [MarkdownCodeUTF16TokenRun] {
    var runs: [MarkdownCodeUTF16TokenRun] = []
    let length = nsSource.length
    var cursor = 0
    while cursor < length {
      let ch = nsSource.character(at: cursor)
      if ch == 34 {
        let end = scanQuotedString(in: nsSource, from: cursor, quote: 34, allowMultiline: false)
        var lookahead = end
        while lookahead < length {
          let ws = nsSource.character(at: lookahead)
          if ws == 32 || ws == 9 || ws == 10 || ws == 13 {
            lookahead += 1
          } else {
            break
          }
        }
        let kind: MarkdownCodeTokenKind =
          (lookahead < length && nsSource.character(at: lookahead) == 58) ? .attribute : .string
        runs.append(.init(kind: kind, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if ch == 45 || isASCIIDigit(ch) {
        if ch == 45, cursor + 1 >= length || !isASCIIDigit(nsSource.character(at: cursor + 1)) {
          cursor += 1
          continue
        }
        var end = cursor + 1
        while end < length,
          isNumberContinuation(nsSource.character(at: end)) || nsSource.character(at: end) == 43
            || nsSource.character(at: end) == 45
        {
          end += 1
        }
        runs.append(.init(kind: .number, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if isASCIIIdentifierStart(ch) {
        var end = cursor + 1
        while end < length, isASCIIIdentifierPart(nsSource.character(at: end)) {
          end += 1
        }
        let word = nsSource.substring(with: NSRange(location: cursor, length: end - cursor))
        if word == "true" || word == "false" || word == "null" {
          runs.append(.init(kind: .keyword, range: NSRange(location: cursor, length: end - cursor)))
        }
        cursor = end
        continue
      }
      cursor += 1
    }
    return runs
  }

  static func scanYAMLOrTOML(_ nsSource: NSString) -> [MarkdownCodeUTF16TokenRun] {
    var runs: [MarkdownCodeUTF16TokenRun] = []
    let length = nsSource.length
    var lineStart = 0
    while lineStart < length {
      let lineRange = nsSource.lineRange(for: NSRange(location: lineStart, length: 0))
      let lineEnd = lineContentEnd(in: nsSource, from: lineRange.location)
      var cursor = lineRange.location
      while cursor < lineEnd {
        let ch = nsSource.character(at: cursor)
        if ch == 32 || ch == 9 || ch == 45 { cursor += 1 } else { break }
      }
      if cursor < lineEnd, nsSource.character(at: cursor) == 91 {
        runs.append(.init(kind: .type, range: NSRange(location: cursor, length: lineEnd - cursor)))
        lineStart = NSMaxRange(lineRange)
        continue
      }
      var keyEnd = cursor
      while keyEnd < lineEnd {
        let ch = nsSource.character(at: keyEnd)
        if ch == 58 || ch == 61 || ch == 35 { break }
        keyEnd += 1
      }
      if keyEnd > cursor, keyEnd < lineEnd {
        let sep = nsSource.character(at: keyEnd)
        if sep == 58 || sep == 61 {
          runs.append(
            .init(kind: .attribute, range: NSRange(location: cursor, length: keyEnd - cursor))
          )
          cursor = keyEnd + 1
        }
      }
      while cursor < lineEnd {
        let ch = nsSource.character(at: cursor)
        if ch == 35 {
          runs.append(
            .init(kind: .comment, range: NSRange(location: cursor, length: lineEnd - cursor))
          )
          break
        }
        if ch == 34 || ch == 39 {
          let end = min(
            lineEnd, scanQuotedString(in: nsSource, from: cursor, quote: ch, allowMultiline: false))
          runs.append(.init(kind: .string, range: NSRange(location: cursor, length: end - cursor)))
          cursor = end
          continue
        }
        if isASCIIDigit(ch) {
          var end = cursor + 1
          while end < lineEnd,
            isNumberContinuation(nsSource.character(at: end)) || nsSource.character(at: end) == 45
          {
            end += 1
          }
          runs.append(.init(kind: .number, range: NSRange(location: cursor, length: end - cursor)))
          cursor = end
          continue
        }
        if isASCIIIdentifierStart(ch) {
          var end = cursor + 1
          while end < lineEnd, isASCIIIdentifierPart(nsSource.character(at: end)) {
            end += 1
          }
          let word = nsSource.substring(with: NSRange(location: cursor, length: end - cursor))
            .lowercased()
          if ["true", "false", "null", "yes", "no"].contains(word) {
            runs.append(
              .init(kind: .keyword, range: NSRange(location: cursor, length: end - cursor)))
          }
          cursor = end
          continue
        }
        cursor += 1
      }
      lineStart = max(NSMaxRange(lineRange), lineStart + 1)
    }
    return runs
  }

  static func scanMarkup(_ nsSource: NSString) -> [MarkdownCodeUTF16TokenRun] {
    var runs: [MarkdownCodeUTF16TokenRun] = []
    let length = nsSource.length
    var cursor = 0
    while cursor < length {
      if nsSource.character(at: cursor) == 60 {
        if cursor + 3 < length,
          nsSource.substring(with: NSRange(location: cursor, length: 4)) == "<!--"
        {
          let close = nsSource.range(
            of: "-->",
            options: [],
            range: NSRange(location: cursor + 4, length: length - (cursor + 4))
          )
          let end = close.location == NSNotFound ? length : NSMaxRange(close)
          runs.append(.init(kind: .comment, range: NSRange(location: cursor, length: end - cursor)))
          cursor = end
          continue
        }
        var tagCursor = cursor + 1
        if tagCursor < length,
          nsSource.character(at: tagCursor) == 47 || nsSource.character(at: tagCursor) == 33
            || nsSource.character(at: tagCursor) == 63
        {
          tagCursor += 1
        }
        let nameStart = cursor
        while tagCursor < length {
          let c = nsSource.character(at: tagCursor)
          if isASCIIIdentifierPart(c) || c == 45 || c == 58 { tagCursor += 1 } else { break }
        }
        if tagCursor > nameStart + 1 {
          runs.append(
            .init(
              kind: .keyword, range: NSRange(location: nameStart, length: tagCursor - nameStart)))
          while tagCursor < length {
            let c = nsSource.character(at: tagCursor)
            if c == 62 {
              runs.append(.init(kind: .keyword, range: NSRange(location: tagCursor, length: 1)))
              tagCursor += 1
              break
            }
            if c == 34 || c == 39 {
              let end = scanQuotedString(
                in: nsSource, from: tagCursor, quote: c, allowMultiline: true)
              runs.append(
                .init(kind: .string, range: NSRange(location: tagCursor, length: end - tagCursor)))
              tagCursor = end
              continue
            }
            if isASCIIIdentifierStart(c) {
              var attrEnd = tagCursor + 1
              while attrEnd < length {
                let ac = nsSource.character(at: attrEnd)
                if isASCIIIdentifierPart(ac) || ac == 45 || ac == 58 { attrEnd += 1 } else { break }
              }
              runs.append(
                .init(
                  kind: .attribute, range: NSRange(location: tagCursor, length: attrEnd - tagCursor)
                ))
              tagCursor = attrEnd
              continue
            }
            tagCursor += 1
          }
          cursor = tagCursor
          continue
        }
      }
      cursor += 1
    }
    return runs
  }

  static func scanStylesheet(_ nsSource: NSString) -> [MarkdownCodeUTF16TokenRun] {
    var runs: [MarkdownCodeUTF16TokenRun] = []
    let length = nsSource.length
    var cursor = 0
    while cursor < length {
      let ch = nsSource.character(at: cursor)
      let next: unichar = cursor + 1 < length ? nsSource.character(at: cursor + 1) : 0
      if ch == 47, next == 42 {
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
      if ch == 34 || ch == 39 {
        let end = scanQuotedString(in: nsSource, from: cursor, quote: ch, allowMultiline: false)
        runs.append(.init(kind: .string, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if ch == 64, isASCIIIdentifierStart(next) {
        var end = cursor + 2
        while end < length,
          isASCIIIdentifierPart(nsSource.character(at: end)) || nsSource.character(at: end) == 45
        {
          end += 1
        }
        runs.append(.init(kind: .keyword, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if ch == 35, isHexDigit(next) {
        var end = cursor + 2
        while end < length, isHexDigit(nsSource.character(at: end)) { end += 1 }
        runs.append(.init(kind: .number, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if isASCIIDigit(ch) {
        var end = cursor + 1
        while end < length {
          let c = nsSource.character(at: end)
          if isASCIIDigit(c) || c == 46 || c == 37 || isASCIIIdentifierStart(c) {
            end += 1
          } else {
            break
          }
        }
        runs.append(.init(kind: .number, range: NSRange(location: cursor, length: end - cursor)))
        cursor = end
        continue
      }
      if isASCIIIdentifierStart(ch) || ch == 45 {
        var end = cursor + 1
        while end < length {
          let c = nsSource.character(at: end)
          if isASCIIIdentifierPart(c) || c == 45 { end += 1 } else { break }
        }
        var look = end
        while look < length, nsSource.character(at: look) == 32 || nsSource.character(at: look) == 9
        {
          look += 1
        }
        if look < length, nsSource.character(at: look) == 58 {
          runs.append(
            .init(kind: .attribute, range: NSRange(location: cursor, length: end - cursor)))
        }
        cursor = end
        continue
      }
      cursor += 1
    }
    return runs
  }
}
