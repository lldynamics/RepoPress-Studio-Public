import Foundation
import PublishingCoreSupport

extension MarkdownSplitPreviewDocumentService {
  package static func localAttachmentPath(_ reference: String) -> String? {
    let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
    let encodedPath = String(trimmed.prefix { $0 != "?" && $0 != "#" })
    let path = encodedPath.removingPercentEncoding ?? encodedPath
    guard !path.hasPrefix("//"), !path.contains("\\"),
      !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      !path.prefix(while: { $0 != "/" }).contains(":")
    else { return nil }
    let normalized = path.normalizedRelativePath()
    guard !normalized.isEmpty else { return nil }
    return path.hasPrefix("/") ? "/" + normalized : normalized
  }

  package static func localAttachmentMap<Value: Equatable>(
    _ entries: [(String, Value)]
  ) -> [String: Value] {
    var result: [String: Value] = [:]
    var ambiguous: Set<String> = []
    for (reference, value) in entries {
      guard let path = localAttachmentPath(reference), !ambiguous.contains(path) else { continue }
      if let existing = result[path], existing != value {
        result.removeValue(forKey: path)
        ambiguous.insert(path)
      } else {
        result[path] = value
      }
    }
    return result
  }

  static func rewriteLocalAttachmentSources(
    in html: String, resolve: (String) -> String?
  ) -> String {
    guard html.contains("<img") else { return html }
    var output = ""
    var offset = html.startIndex
    for match in html.matches(of: #/<img\b[^>]*?\ssrc="([^"]+)"/#) {
      let value = String(match.1)
      let reference = value.contains("&") ? MarkdownImageSource.unescapeHTML(value) : value
      guard let path = localAttachmentPath(reference), let dataURL = resolve(path) else { continue }
      output += html[offset..<match.1.startIndex]
      output += MarkupEscaping.htmlDoubleQuotedAttribute(dataURL)
      offset = match.1.endIndex
    }
    return offset == html.startIndex ? html : output + html[offset...]
  }

  static func splitLines(_ markdown: String) -> [IndexedLine] {
    let ns = markdown as NSString
    guard ns.length > 0 else { return [] }
    var lines: [IndexedLine] = []
    var location = 0
    var number = 1
    while location < ns.length {
      let full = ns.lineRange(for: NSRange(location: location, length: 0))
      var contentEnd = NSMaxRange(full)
      while contentEnd > full.location {
        let ch = ns.character(at: contentEnd - 1)
        if ch == 10 || ch == 13 {
          contentEnd -= 1
        } else {
          break
        }
      }
      let contentRange = NSRange(location: full.location, length: contentEnd - full.location)
      lines.append(
        IndexedLine(
          number: number,
          text: ns.substring(with: contentRange),
          utf16Range: full
        )
      )
      location = NSMaxRange(full)
      number += 1
    }
    return lines
  }

  static func wholeLineShortcodesByStartLine(
    in markdown: String,
    lines: [IndexedLine]
  ) -> [Int: (occurrence: MarkdownSSGComponentOccurrence, endIndex: Int)] {
    guard !lines.isEmpty else { return [:] }
    let protected = MarkdownCodeRangeScanner.scan(markdown).blockRanges
    var result: [Int: (occurrence: MarkdownSSGComponentOccurrence, endIndex: Int)] = [:]
    for occurrence in MarkdownSSGComponentLibraryService.occurrences(in: markdown) {
      guard
        !protected.contains(where: { NSIntersectionRange($0, occurrence.sourceRange).length > 0 })
      else {
        continue
      }
      guard
        let startIdx = lines.firstIndex(where: {
          NSLocationInRange(occurrence.sourceRange.location, $0.utf16Range)
        })
      else { continue }
      let rangeEnd = max(occurrence.sourceRange.location, NSMaxRange(occurrence.sourceRange) - 1)
      let endIdx =
        lines.firstIndex(where: { NSLocationInRange(rangeEnd, $0.utf16Range) }) ?? startIdx
      let startLinePrefixRange = NSRange(
        location: lines[startIdx].utf16Range.location,
        length: max(0, occurrence.sourceRange.location - lines[startIdx].utf16Range.location)
      )
      let prefix = (markdown as NSString).substring(with: startLinePrefixRange)
      guard prefix.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
      let lineNumber = lines[startIdx].number
      if result[lineNumber] == nil {
        result[lineNumber] = (occurrence, endIdx)
      }
    }
    return result
  }

  static func renderShortcode(
    _ occurrence: MarkdownSSGComponentOccurrence,
    sourceLine: Int
  ) -> String {
    let kindBadge = MarkupEscaping.html(CoreL10n.text(occurrence.kind.displayName))
    let title = MarkupEscaping.html(occurrence.title)
    let preview = occurrence.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
    let previewHTML =
      preview.isEmpty ? "" : "<p>\(MarkupEscaping.html(preview))</p>\n"
    let note = MarkupEscaping.html(CoreL10n.text("短代码摘要；最终效果请查看站点预览。"))
    return """
      <section class="preview-block preview-shortcode-card" data-source-line="\(sourceLine)">
        <div class="preview-badge-row"><span class="preview-badge">\(kindBadge)</span><span>\(title)</span></div>
        \(previewHTML)<pre><code>\(MarkupEscaping.html(occurrence.source))</code></pre>
        <div class="preview-shortcode-note">\(note)</div>
      </section>\n
      """
  }

  static func renderCodeFence(
    source: String,
    language: String,
    sourceLine: Int,
    copyLabel: String = "复制代码",
    copiedLabel: String = "已复制"
  ) -> String {
    let rawToken =
      language
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(whereSeparator: \.isWhitespace)
      .first
      .map(String.init) ?? ""
    let safeLang = rawToken.unicodeScalars.filter {
      CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" || $0 == "+" || $0 == "#"
    }
    let langString = String(String.UnicodeScalarView(safeLang))
    let classSafe = langString.replacingOccurrences(of: "+", with: "p")
      .replacingOccurrences(of: "#", with: "sharp")
    let langClass = classSafe.isEmpty ? "" : " class=\"language-\(classSafe)\""
    let fenceTitle = parseCodeFenceTitle(in: language)
    let rawHeaderLabel: String
    if let fenceTitle, !fenceTitle.isEmpty {
      rawHeaderLabel = langString.isEmpty ? fenceTitle : "\(langString) · \(fenceTitle)"
    } else {
      rawHeaderLabel = langString.isEmpty ? "code" : langString
    }
    let badgeLabel = MarkupEscaping.html(rawHeaderLabel)
    let escapedCopy = MarkupEscaping.htmlDoubleQuotedAttribute(copyLabel)
    let escapedCopied = MarkupEscaping.htmlDoubleQuotedAttribute(copiedLabel)
    let escapedCopyText = MarkupEscaping.html(copyLabel)
    let highlighted = MarkdownCodeSyntaxHighlighter.highlightedHTML(
      for: source,
      language: langString,
      mode: .cssClasses
    )
    return """
      <section class="preview-block preview-code-card" data-source-line="\(sourceLine)">
        <div class="preview-code-header"><span class="preview-code-lang">\(badgeLabel)</span><button type="button" class="preview-code-copy" data-copy-label="\(escapedCopy)" data-copied-label="\(escapedCopied)">\(escapedCopyText)</button></div>
        <pre><code\(langClass)>\(highlighted)</code></pre>
      </section>\n
      """
  }

  static func parseCodeFenceTitle(in info: String) -> String? {
    if let match = info.firstMatch(of: #/\btitle="([^"]+)"/#) {
      return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let match = info.firstMatch(of: #/\btitle='([^']+)'/#) {
      return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return nil
  }

  static func parseFenceOpening(_ line: String) -> FenceOpening? {
    let leadingSpaces = line.prefix { $0 == " " }.count
    guard leadingSpaces <= 3 else { return nil }
    let rest = line.dropFirst(leadingSpaces)
    guard let first = rest.first, first == "`" || first == "~" else { return nil }
    let fenceRun = rest.prefix { $0 == first }
    guard fenceRun.count >= 3 else { return nil }
    let info = rest.dropFirst(fenceRun.count).trimmingCharacters(in: .whitespaces)
    if first == "`", info.contains("`") { return nil }
    return FenceOpening(marker: first, length: fenceRun.count, info: info)
  }

  static func isClosingFence(_ line: String, opening: FenceOpening) -> Bool {
    let leadingSpaces = line.prefix { $0 == " " }.count
    guard leadingSpaces <= 3 else { return false }
    let rest = line.dropFirst(leadingSpaces).trimmingCharacters(in: .whitespaces)
    guard rest.count >= opening.length else { return false }
    return rest.allSatisfy { $0 == opening.marker }
  }

  static func parseDisplayMathBlock(
    lines: [IndexedLine],
    startIndex: Int
  ) -> (formula: String, nextIndex: Int)? {
    let trimmed = lines[startIndex].text.trimmingCharacters(in: .whitespaces)
    let delimiters: [(open: String, close: String)] = [("$$", "$$"), ("\\[", "\\]")]
    for delimiter in delimiters where trimmed.hasPrefix(delimiter.open) {
      let afterOpen = String(trimmed.dropFirst(delimiter.open.count))
      if afterOpen.hasSuffix(delimiter.close),
        trimmed.count > delimiter.open.count + delimiter.close.count
      {
        let single = String(afterOpen.dropLast(delimiter.close.count))
          .trimmingCharacters(in: .whitespacesAndNewlines)
        if !single.isEmpty {
          return (single, startIndex + 1)
        }
      }
      var collected: [String] = []
      if !afterOpen.trimmingCharacters(in: .whitespaces).isEmpty {
        collected.append(afterOpen)
      }
      var cursor = startIndex + 1
      while cursor < lines.count {
        let candidate = lines[cursor].text
        let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
        if candidateTrimmed.hasSuffix(delimiter.close) {
          let beforeClose = String(candidateTrimmed.dropLast(delimiter.close.count))
          if !beforeClose.trimmingCharacters(in: .whitespaces).isEmpty {
            collected.append(beforeClose)
          }
          let formula = collected.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
          return formula.isEmpty ? nil : (formula, cursor + 1)
        }
        collected.append(candidate)
        cursor += 1
      }
    }
    return nil
  }

  static func parseTableBlock(
    lines: [IndexedLine],
    startIndex: Int
  ) -> TableBlock? {
    guard startIndex + 1 < lines.count,
      let headers = splitTableRow(lines[startIndex].text),
      let separatorCells = splitTableRow(lines[startIndex + 1].text),
      headers.count == separatorCells.count,
      !headers.isEmpty
    else { return nil }

    var alignments: [TableAlignment] = []
    for cell in separatorCells {
      guard let alignment = parseTableSeparatorCell(cell) else { return nil }
      alignments.append(alignment)
    }

    var rows: [[String]] = []
    var cursor = startIndex + 2
    while cursor < lines.count {
      let text = lines[cursor].text
      guard !text.trimmingCharacters(in: .whitespaces).isEmpty,
        let rowCells = splitTableRow(text)
      else { break }
      rows.append(rowCells)
      cursor += 1
    }
    return TableBlock(headers: headers, alignments: alignments, rows: rows, nextIndex: cursor)
  }

  private static func splitTableRow(_ line: String) -> [String]? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard trimmed.contains("|"), !trimmed.hasPrefix(">") else { return nil }
    var cells: [String] = []
    var current = ""
    var inCode = false
    let chars = Array(trimmed)
    var idx = 0
    while idx < chars.count {
      let ch = chars[idx]
      if ch == "\\", idx + 1 < chars.count {
        current.append(ch)
        current.append(chars[idx + 1])
        idx += 2
        continue
      }
      if ch == "`" {
        inCode.toggle()
        current.append(ch)
        idx += 1
        continue
      }
      if ch == "|", !inCode {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      } else {
        current.append(ch)
      }
      idx += 1
    }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    if trimmed.hasPrefix("|"), !cells.isEmpty { cells.removeFirst() }
    if trimmed.hasSuffix("|"), !cells.isEmpty { cells.removeLast() }
    return cells.isEmpty ? nil : cells
  }

  private static func parseTableSeparatorCell(_ cell: String) -> TableAlignment? {
    var trimmed = cell.trimmingCharacters(in: .whitespaces)
    let leftColon = trimmed.hasPrefix(":")
    let rightColon = trimmed.hasSuffix(":")
    if leftColon { trimmed.removeFirst() }
    if rightColon, !trimmed.isEmpty { trimmed.removeLast() }
    guard trimmed.count >= 3, trimmed.allSatisfy({ $0 == "-" }) else { return nil }
    switch (leftColon, rightColon) {
    case (true, true): return .center
    case (true, false): return .left
    case (false, true): return .right
    case (false, false): return .unspecified
    }
  }

  static func parseCalloutBlock(
    lines: [IndexedLine],
    startIndex: Int
  ) -> CalloutBlock? {
    let firstTrimmed = lines[startIndex].text.trimmingCharacters(in: .whitespaces)
    guard firstTrimmed.hasPrefix(">") else { return nil }
    let firstInner = firstTrimmed.dropFirst().trimmingCharacters(in: .whitespaces)
    guard firstInner.hasPrefix("[!"),
      let closeBracket = firstInner.firstIndex(of: "]")
    else { return nil }
    let rawKind = firstInner[firstInner.index(firstInner.startIndex, offsetBy: 2)..<closeBracket]
      .uppercased()
    guard !rawKind.isEmpty, rawKind.allSatisfy({ $0.isLetter || $0 == "-" }) else { return nil }
    var afterMarker = String(firstInner[firstInner.index(after: closeBracket)...])
    if afterMarker.hasPrefix("+") || afterMarker.hasPrefix("-") {
      afterMarker.removeFirst()
    }
    let customTitle = afterMarker.trimmingCharacters(in: .whitespaces)
    var bodyLines: [String] = []
    var cursor = startIndex + 1
    while cursor < lines.count {
      let candidate = lines[cursor].text.trimmingCharacters(in: .whitespaces)
      guard candidate.hasPrefix(">") else { break }
      let stripped = candidate.dropFirst()
      bodyLines.append(stripped.hasPrefix(" ") ? String(stripped.dropFirst()) : String(stripped))
      cursor += 1
    }
    return CalloutBlock(
      kind: rawKind,
      title: customTitle,
      bodyMarkdown: bodyLines.joined(separator: "\n"),
      nextIndex: cursor
    )
  }

  static func consumeStandardMarkdownChunk(
    lines: [IndexedLine],
    startIndex: Int,
    shortcodeStartLines: Set<Int>
  ) -> (markdown: String, nextIndex: Int) {
    var collected = [lines[startIndex].text]
    var cursor = startIndex + 1
    let firstTrimmed = lines[startIndex].text.trimmingCharacters(in: .whitespaces)
    if firstTrimmed.hasPrefix("#") {
      return (lines[startIndex].text, cursor)
    }
    while cursor < lines.count {
      let current = lines[cursor]
      let trimmed = current.text.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty {
        break
      }
      if shortcodeStartLines.contains(current.number)
        || parseFenceOpening(current.text) != nil
        || parseDisplayMathBlock(lines: lines, startIndex: cursor) != nil
        || parseTableBlock(lines: lines, startIndex: cursor) != nil
        || parseCalloutBlock(lines: lines, startIndex: cursor) != nil
        || trimmed.hasPrefix("#")
      {
        break
      }
      collected.append(current.text)
      cursor += 1
    }
    return (collected.joined(separator: "\n"), cursor)
  }

  static func replaceTaskListPrefixes(in markdown: String) -> String {
    markdown
      .components(separatedBy: "\n")
      .map { line in
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(indent.count)
        for bullet in ["- ", "* ", "+ "] where rest.hasPrefix(bullet) {
          let afterBullet = rest.dropFirst(bullet.count)
          if afterBullet.hasPrefix("[x] ") || afterBullet.hasPrefix("[X] ") {
            return "\(indent)\(bullet)REPOPRESSTASKCHECKED \(afterBullet.dropFirst(4))"
          }
          if afterBullet.hasPrefix("[ ] ") {
            return "\(indent)\(bullet)REPOPRESSTASKUNCHECKED \(afterBullet.dropFirst(4))"
          }
        }
        return line
      }
      .joined(separator: "\n")
  }

  static func restoreTaskListMarkers(in html: String) -> String {
    html
      .replacingOccurrences(
        of: "<li><p>REPOPRESSTASKCHECKED ",
        with: "<li class=\"task-list-item\"><p><input type=\"checkbox\" disabled checked>"
      )
      .replacingOccurrences(
        of: "<li><p>REPOPRESSTASKUNCHECKED ",
        with: "<li class=\"task-list-item\"><p><input type=\"checkbox\" disabled>"
      )
      .replacingOccurrences(
        of: "<li>REPOPRESSTASKCHECKED ",
        with: "<li class=\"task-list-item\"><input type=\"checkbox\" disabled checked>"
      )
      .replacingOccurrences(
        of: "<li>REPOPRESSTASKUNCHECKED ",
        with: "<li class=\"task-list-item\"><input type=\"checkbox\" disabled>"
      )
  }

  static func extractMathSources(in markdown: String) -> [(source: String, isBlock: Bool)] {
    let ns = markdown as NSString
    guard ns.length > 0 else { return [] }
    let protected = MarkdownCodeRangeScanner.scan(markdown).allRanges
    let patterns: [(NSRegularExpression, Bool)]
    do {
      patterns = try [
        (NSRegularExpression(pattern: #"(?s)(?<!\\)\$\$(.+?)(?<!\\)\$\$"#), true),
        (NSRegularExpression(pattern: #"(?s)(?<!\\)\\\[(.+?)(?<!\\)\\\]"#), true),
        (NSRegularExpression(pattern: #"(?<!\\)\$(?!\$)([^$\n]+?)(?<!\\)\$(?!\$)"#), false),
        (NSRegularExpression(pattern: #"(?<!\\)\\\(([^\n]+?)(?<!\\)\\\)"#), false),
      ]
    } catch {
      return []
    }
    var candidates: [(range: NSRange, source: String, isBlock: Bool)] = []
    for (regex, isBlock) in patterns {
      for match in regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
      where !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
        guard match.numberOfRanges > 1 else { continue }
        let formula = ns.substring(with: match.range(at: 1))
        guard !formula.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
        candidates.append((match.range, formula, isBlock))
      }
    }
    var selected: [(range: NSRange, source: String, isBlock: Bool)] = []
    for candidate in candidates.sorted(by: {
      $0.range.location == $1.range.location
        ? $0.range.length > $1.range.length
        : $0.range.location < $1.range.location
    }) {
      guard !selected.contains(where: { NSIntersectionRange($0.range, candidate.range).length > 0 })
      else { continue }
      selected.append(candidate)
    }
    return selected.sorted { $0.range.location > $1.range.location }.map { ($0.source, $0.isBlock) }
  }
}
