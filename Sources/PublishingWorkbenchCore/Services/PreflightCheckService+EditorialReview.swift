import Foundation
import PublishingCoreSupport
import PublishingMarkdownCore

/// Editorial hints are local and advisory. A finding carries only a count and the
/// first UTF-16 location, never a copy of a paragraph in a persisted report.
enum EditorialPreflight {
  private struct Occurrences {
    var count = 0
    var first: (line: Int, range: NSRange)?

    mutating func add(line: Int, range: NSRange) {
      if first == nil { first = (line, range) }
      count += 1
    }
  }

  /// A run of equals signs alone can be a Setext heading. Require an entire
  /// Git block at column zero with matching widths, including wider markers.
  /// An optional diff3 base section does not change the three required lines.
  private struct MergeConflicts {
    private var opening: (line: Int, range: NSRange)?
    private var hasSeparator = false
    private(set) var occurrences = Occurrences()

    mutating func inspect(_ text: String, line: Int, location: Int) {
      guard let symbol = text.first,
        symbol == "<" || (opening != nil && (symbol == "=" || symbol == ">"))
      else { return }
      let run = text.prefix { $0 == symbol }
      let width = run.utf16.count
      guard width >= 7 else { return }
      let suffix = text[run.endIndex...]
      guard suffix.first?.isWhitespace != false else { return }

      if symbol == "<" {
        opening = (line, NSRange(location: location, length: width))
        hasSeparator = false
      } else if let opening, opening.range.length == width {
        if symbol == "=" {
          if suffix.allSatisfy(\.isWhitespace) { hasSeparator = true }
        } else {
          if hasSeparator { occurrences.add(line: opening.line, range: opening.range) }
          self.opening = nil
        }
      }
    }
  }

  // Match instructions and placeholders, not prose discussing a TODO app.
  private static let token = "(?:TODO|FIXME|TBD|待补充|待确认|待补图|待核实)"
  private static let marker = try? NSRegularExpression(
    pattern: #"(?i)(?:^ {0,3}(?:(?:[-*+]|\d{1,6}[.)]|#{1,6})[ \t]+)?"#
      + #"|(?<=[\[【(（{])|(?<![\p{L}\p{N}_/])(?=\#(token)[ \t]*[:：]))"#
      + #"(\#(token))(?=[ \t]*(?:$|[:：\]】)）}]))"#)

  private static let nonProse = try? NSRegularExpression(
    pattern: #"^ {0,3}(?:[>#|*+!{<\[\-~]|\d{1,6}[.)][ \t])"#)

  static func issues(
    in body: String,
    onRepetition: ((_ line: Int, _ previous: NSRange, _ repeated: NSRange) -> Void)? = nil
  ) -> [PreflightIssue] {
    guard !body.isEmpty else { return [] }
    let source = body as NSString
    let code =
      body.utf8.contains(96) || body.utf8.contains(126)
      ? MarkdownCodeRangeScanner.scan(body).allRanges : []
    var codeIndex = 0
    var markers = Occurrences()
    var repetitions = Occurrences()
    var conflicts = MergeConflicts()
    var previous: String?
    var previousRange = NSRange()
    var paragraphStart = 0
    var paragraphLine = 0
    var paragraphEnd = 0
    var isProse = true
    var inComment = false

    func finishParagraph() {
      guard paragraphLine != 0 else { return }
      defer {
        paragraphLine = 0
        isProse = true
      }
      let range = NSRange(location: paragraphStart, length: paragraphEnd - paragraphStart)
      guard isProse, range.length >= 16 else {
        previous = nil
        return
      }
      let paragraph = source.substring(with: range).trimmingCharacters(in: .whitespaces)
      if paragraph.utf16.count >= 16, let previous, previous.utf8.elementsEqual(paragraph.utf8) {
        repetitions.add(line: paragraphLine, range: range)
        onRepetition?(paragraphLine, previousRange, range)
      }
      previous = paragraph
      previousRange = range
    }

    var start = 0
    var line = 0
    while start < source.length {
      var end = 0
      var next = 0
      source.getLineStart(
        nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
      defer { start = next }
      line += 1
      let range = NSRange(location: start, length: end - start)
      let text = source.substring(with: range)
      if text.trimmingCharacters(in: .whitespaces).isEmpty {
        finishParagraph()
        continue
      }
      if paragraphLine == 0 {
        paragraphStart = start
        paragraphLine = line
      }
      paragraphEnd = end
      while codeIndex < code.count && NSMaxRange(code[codeIndex]) <= start { codeIndex += 1 }
      let containsCode = codeIndex < code.count && code[codeIndex].location < end
      if containsCode || text.hasPrefix("    ") || text.hasPrefix("\t")
        || nonProse?.firstMatch(in: body, range: range) != nil
      {
        isProse = false
      }
      if containsCode && code[codeIndex].location <= start && NSMaxRange(code[codeIndex]) >= end {
        continue
      }
      if inComment || text.contains("<!--") {
        inComment = !text.contains("-->")
        isProse = false
        continue
      }
      guard !text.hasPrefix("    "), !text.hasPrefix("\t") else { continue }
      if !containsCode || code[codeIndex].location > start {
        conflicts.inspect(text, line: line, location: start)
      }
      marker?.enumerateMatches(in: body, range: range) { match, _, _ in
        guard let token = match?.range(at: 1) else { return }
        while codeIndex < code.count && NSMaxRange(code[codeIndex]) <= token.location {
          codeIndex += 1
        }
        guard codeIndex == code.count || code[codeIndex].location >= NSMaxRange(token) else {
          return
        }
        markers.add(line: line, range: token)
      }
    }
    finishParagraph()

    var issues: [PreflightIssue] = []
    if let first = conflicts.occurrences.first {
      issues.append(
        PreflightIssue(
          severity: .warning, title: CoreL10n.text("正文残留 Git 冲突标记"),
          message: CoreL10n.format(
            "发现 %lld 处未清理的冲突段，首处在第 %lld 行。请核对两侧内容，保留所需版本并删除冲突标记。",
            Int64(conflicts.occurrences.count), Int64(first.line)),
          field: "body", ruleID: ContentHealthRuleID.mergeConflict.rawValue,
          bodyRange: first.range))
    }
    if let first = markers.first {
      issues.append(
        PreflightIssue(
          severity: .warning, title: CoreL10n.text("正文有待处理标记"),
          message: CoreL10n.format(
            "发现 %lld 处编辑标记，首处在第 %lld 行。请核对是否仍需补充内容。",
            Int64(markers.count), Int64(first.line)),
          field: "body", relatedValue: source.substring(with: first.range),
          ruleID: ContentHealthRuleID.editorialMarker.rawValue, bodyRange: first.range))
    }
    if let first = repetitions.first {
      issues.append(
        PreflightIssue(
          severity: .warning, title: CoreL10n.text("相邻段落重复"),
          message: CoreL10n.format(
            "发现 %lld 处重复，第 %lld 行起的段落与上一段相同。请核对是否重复粘贴。",
            Int64(repetitions.count), Int64(first.line)),
          field: "body", ruleID: ContentHealthRuleID.duplicateParagraph.rawValue,
          bodyRange: first.range))
    }
    return issues
  }
}
