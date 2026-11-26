import Foundation

/// Converts multi-row TSV (spreadsheet paste) or strict RFC-4180 CSV plain text
/// into an aligned GFM Markdown table when pasted into normal prose.
public struct MarkdownDelimitedTablePasteService: Sendable {
  public init() {}

  public func tableEdit(
    in markdown: String,
    selectedRange: NSRange,
    pastedText: String,
    bodyUTF16Offset: Int = 0
  ) -> MarkdownSmartEdit? {
    let source = markdown as NSString
    let safeOffset = max(0, bodyUTF16Offset)
    guard selectedRange.location >= safeOffset,
      selectedRange.length >= 0,
      NSMaxRange(selectedRange) <= source.length
    else {
      return nil
    }

    let body = source.substring(from: safeOffset)
    let bodyRange = NSRange(
      location: selectedRange.location - safeOffset,
      length: selectedRange.length
    )

    // Never convert to a table inside fenced/inline code or inside an existing table.
    let codeScan = MarkdownCodeRangeScanner.scan(body)
    let touchesCode = codeScan.allRanges.contains { codeRange in
      if bodyRange.length == 0 {
        return bodyRange.location > codeRange.location && bodyRange.location < NSMaxRange(codeRange)
      }
      return NSIntersectionRange(codeRange, bodyRange).length > 0
    }
    guard !touchesCode else { return nil }
    guard MarkdownTableEditingService().context(in: body, selectedRange: bodyRange) == nil else {
      return nil
    }

    guard let parsedRows = Self.parseTabularRows(from: pastedText) else {
      return nil
    }

    let newline = body.contains("\r\n") ? "\r\n" : "\n"
    let renderedTable = Self.formatGFMTable(rows: parsedRows, lineEnding: newline)
    guard !renderedTable.isEmpty else { return nil }

    let bodyNS = body as NSString
    let prefix = bodyNS.substring(to: bodyRange.location)
    let suffix = bodyNS.substring(from: NSMaxRange(bodyRange))

    let leadingPadding: String
    if prefix.isEmpty || prefix.hasSuffix("\n\n") || prefix.hasSuffix("\r\n\r\n") {
      leadingPadding = ""
    } else if prefix.hasSuffix("\n") || prefix.hasSuffix("\r") {
      // If we are on a blank line right after document start, one newline is fine; otherwise ensure blank line.
      let trimmedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
      leadingPadding = trimmedPrefix.isEmpty ? "" : newline
    } else {
      leadingPadding = newline + newline
    }

    let trailingPadding: String
    if suffix.isEmpty || suffix.hasPrefix("\r\n\r\n") || suffix.hasPrefix("\n\n") {
      trailingPadding = ""
    } else if suffix.hasPrefix("\r\n") || suffix.hasPrefix("\n") {
      trailingPadding = newline
    } else {
      trailingPadding = newline + newline
    }

    let replacement = leadingPadding + renderedTable + trailingPadding
    let caretLocation =
      selectedRange.location + (leadingPadding as NSString).length
      + (renderedTable as NSString).length
    return MarkdownSmartEdit(
      replacedRange: selectedRange,
      replacement: replacement,
      selectedRange: NSRange(location: caretLocation, length: 0)
    )
  }

  public static func parseTabularRows(from rawText: String) -> [[String]]? {
    let trimmedOuter = rawText.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    guard
      trimmedOuter.contains("\n") || trimmedOuter.contains("\r")
        || trimmedOuter.contains("\r\n")
    else {
      return nil
    }
    guard !looksLikeMarkdownOrStructuredCode(trimmedOuter) else {
      return nil
    }

    if trimmedOuter.contains("\t"),
      let tsvRows = parseDelimited(trimmedOuter, delimiter: "\t"),
      isValidTSVGrid(tsvRows)
    {
      return normalizeCells(tsvRows)
    }

    if trimmedOuter.contains(","),
      let csvRows = parseDelimited(trimmedOuter, delimiter: ","),
      isValidCSVGrid(csvRows)
    {
      return normalizeCells(csvRows)
    }

    return nil
  }

  public static func formatGFMTable(rows: [[String]], lineEnding: String = "\n") -> String {
    guard rows.count >= 2 else { return "" }
    let columnCount = rows.map(\.count).max() ?? 0
    guard columnCount >= 2 else { return "" }

    let headerRow = MarkdownTableRow(
      cells: MarkdownTableRenderer.paddedCells(rows[0], count: columnCount),
      sourceCells: []
    )
    let separatorRow = MarkdownTableRow(
      cells: Array(repeating: "", count: columnCount),
      sourceCells: []
    )
    let dataRows = rows.dropFirst().map { row in
      MarkdownTableRow(
        cells: MarkdownTableRenderer.paddedCells(row, count: columnCount),
        sourceCells: []
      )
    }

    let alignments = (0..<columnCount).map { colIndex -> MarkdownTableAlignment in
      let values = dataRows.map { $0.cells[colIndex].trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      guard !values.isEmpty, values.allSatisfy(isNumericMetricValue) else {
        return .none
      }
      return .right
    }

    let table = MarkdownTable(
      range: NSRange(location: 0, length: 0),
      rows: [headerRow, separatorRow] + dataRows,
      alignments: alignments,
      separatorRowIndex: 1,
      selectedRowIndex: 0,
      selectedColumnIndex: 0,
      selectedCellCaretOffset: 0,
      lineEnding: lineEnding
    )
    return MarkdownTableRenderer.render(table).markdown
  }

  private static func looksLikeMarkdownOrStructuredCode(_ text: String) -> Bool {
    let nonEmptyLines =
      text
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard let first = nonEmptyLines.first else { return true }
    let disallowedPrefixes = [
      "#", ">", "- ", "* ", "+ ", "```", "~~~", "---", "+++", "{", "[", "|",
    ]
    if disallowedPrefixes.contains(where: { first.hasPrefix($0) }) {
      return true
    }
    if nonEmptyLines.allSatisfy({ $0.hasPrefix("|") && $0.hasSuffix("|") }) {
      return true
    }
    return false
  }

  private static func parseDelimited(_ text: String, delimiter: Character) -> [[String]]? {
    var rows: [[String]] = []
    var currentRow: [String] = []
    var currentField = ""
    var inQuotes = false
    var index = text.startIndex

    while index < text.endIndex {
      let ch = text[index]
      if inQuotes {
        if ch == "\"" {
          let next = text.index(after: index)
          if next < text.endIndex, text[next] == "\"" {
            currentField.append("\"")
            index = text.index(after: next)
            continue
          }
          inQuotes = false
          index = next
          continue
        }
        currentField.append(ch)
        index = text.index(after: index)
        continue
      }

      if ch == "\"" {
        if currentField.trimmingCharacters(in: .whitespaces).isEmpty {
          currentField = ""
          inQuotes = true
          index = text.index(after: index)
          continue
        }
        currentField.append(ch)
        index = text.index(after: index)
        continue
      }

      if ch == delimiter {
        currentRow.append(currentField)
        currentField = ""
        index = text.index(after: index)
        continue
      }

      if ch == "\r" || ch == "\n" || ch == "\r\n" {
        currentRow.append(currentField)
        currentField = ""
        if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
          rows.append(currentRow)
        }
        currentRow = []
        let next = text.index(after: index)
        if ch == "\r", next < text.endIndex, text[next] == "\n" {
          index = text.index(after: next)
        } else {
          index = next
        }
        continue
      }

      currentField.append(ch)
      index = text.index(after: index)
    }

    guard !inQuotes else { return nil }
    currentRow.append(currentField)
    if !currentRow.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
      rows.append(currentRow)
    }
    return rows
  }

  private static func isValidTSVGrid(_ rows: [[String]]) -> Bool {
    guard rows.count >= 2 else { return false }
    let maxCols = rows.map(\.count).max() ?? 0
    guard maxCols >= 2, maxCols <= 32 else { return false }
    let multiCellRows = rows.filter { $0.count >= 2 }.count
    return multiCellRows == rows.count
  }

  private static func isValidCSVGrid(_ rows: [[String]]) -> Bool {
    guard rows.count >= 2, let expectedCols = rows.first?.count, expectedCols >= 2,
      expectedCols <= 32
    else {
      return false
    }
    guard rows.allSatisfy({ $0.count == expectedCols }) else {
      return false
    }
    // Guard against ordinary comma-separated prose paragraphs.
    for row in rows {
      for rawCell in row {
        let trimmed = rawCell.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 120 { return false }
        if trimmed.hasSuffix("。") || trimmed.hasSuffix("！") || trimmed.hasSuffix("？") {
          return false
        }
      }
    }
    // Header cells should be reasonably concise labels.
    guard rows[0].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).count <= 48 }) else {
      return false
    }
    return true
  }

  private static func normalizeCells(_ rows: [[String]]) -> [[String]] {
    rows.map { row in
      row.map { cell in
        cell
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .replacingOccurrences(of: "\r\n", with: "<br>")
          .replacingOccurrences(of: "\n", with: "<br>")
          .replacingOccurrences(of: "\r", with: "<br>")
          .replacingOccurrences(of: "|", with: #"\|"#)
      }
    }
  }

  private static func isNumericMetricValue(_ value: String) -> Bool {
    var candidate = value
    for symbol in ["$", "¥", "€", "£", "+", "-", "−"] where candidate.hasPrefix(symbol) {
      candidate.removeFirst(symbol.count)
      break
    }
    if candidate.hasSuffix("%") {
      candidate.removeLast()
    }
    candidate = candidate.replacingOccurrences(of: ",", with: "")
    guard !candidate.isEmpty else { return false }
    var dotCount = 0
    for scalar in candidate.unicodeScalars {
      if scalar == "." {
        dotCount += 1
        if dotCount > 1 { return false }
      } else if scalar.value < 48 || scalar.value > 57 {
        return false
      }
    }
    return candidate != "."
  }
}
