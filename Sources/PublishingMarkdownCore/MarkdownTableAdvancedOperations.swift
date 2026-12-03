import Foundation

public enum MarkdownTableAlignment: String, CaseIterable, Equatable, Sendable {
  case none
  case left
  case center
  case right
}

struct MarkdownTable: Sendable {
  let range: NSRange
  var rows: [MarkdownTableRow]
  var alignments: [MarkdownTableAlignment]
  let separatorRowIndex: Int
  let selectedRowIndex: Int
  let selectedColumnIndex: Int
  let selectedCellCaretOffset: Int
  let lineEnding: String

  var columnCount: Int {
    max(
      alignments.count,
      rows.enumerated()
        .filter { $0.offset != separatorRowIndex }
        .map { $0.element.cells.count }
        .max() ?? 0
    )
  }
}

struct MarkdownTableRow: Sendable {
  var cells: [String]
  let sourceCells: [ParsedMarkdownTableCell]
}

struct ParsedMarkdownTableRow: Sendable {
  let cells: [ParsedMarkdownTableCell]
}

struct ParsedMarkdownTableCell: Sendable {
  let content: String
  let contentRange: NSRange
}

struct MarkdownSourceLine: Sendable {
  let content: String
  let contentRange: NSRange
  let fullRange: NSRange
}

struct RenderedMarkdownTable: Sendable {
  let markdown: String
  let cellRanges: [[NSRange]]
}

enum MarkdownTableRenderer {
  static func renderedEdit(
    for table: MarkdownTable,
    targetRow: Int,
    targetColumn: Int,
    caretOffset: Int? = nil
  ) -> MarkdownSmartEdit? {
    let rendered = render(table)
    guard targetRow >= 0,
      targetRow < rendered.cellRanges.count,
      targetColumn >= 0,
      targetColumn < rendered.cellRanges[targetRow].count
    else {
      return nil
    }

    let cellRange = rendered.cellRanges[targetRow][targetColumn]
    let relativeSelection: NSRange
    if let caretOffset {
      relativeSelection = NSRange(
        location: cellRange.location + min(max(0, caretOffset), cellRange.length),
        length: 0
      )
    } else {
      relativeSelection = cellRange
    }

    return MarkdownSmartEdit(
      replacedRange: table.range,
      replacement: rendered.markdown,
      selectedRange: NSRange(
        location: table.range.location + relativeSelection.location,
        length: relativeSelection.length
      )
    )
  }

  static func render(_ table: MarkdownTable) -> RenderedMarkdownTable {
    let columnCount = table.columnCount
    let normalizedRows = table.rows.enumerated().map { rowIndex, row in
      rowIndex == table.separatorRowIndex
        ? Array(repeating: "", count: columnCount)
        : paddedCells(row.cells, count: columnCount)
    }
    let alignments = paddedAlignments(table.alignments, count: columnCount)
    let widths = (0..<columnCount).map { columnIndex in
      max(
        minimumColumnWidth(for: alignments[columnIndex]),
        normalizedRows.enumerated()
          .filter { $0.offset != table.separatorRowIndex }
          .map { displayWidth(of: $0.element[columnIndex]) }
          .max() ?? 0
      )
    }

    var markdown = ""
    var cellRanges: [[NSRange]] = []
    for rowIndex in normalizedRows.indices {
      if rowIndex > 0 {
        markdown += table.lineEnding
      }

      markdown += "| "
      var ranges: [NSRange] = []
      for columnIndex in 0..<columnCount {
        let token: String
        let contentLength: Int
        if rowIndex == table.separatorRowIndex {
          token = separatorToken(alignment: alignments[columnIndex], width: widths[columnIndex])
          contentLength = (token as NSString).length
        } else {
          let content = normalizedRows[rowIndex][columnIndex]
          token =
            content
            + String(
              repeating: " ",
              count: max(0, widths[columnIndex] - displayWidth(of: content))
            )
          contentLength = (content as NSString).length
        }

        let location = (markdown as NSString).length
        markdown += token
        ranges.append(NSRange(location: location, length: contentLength))
        markdown += " |"
        if columnIndex + 1 < columnCount {
          markdown += " "
        }
      }
      cellRanges.append(ranges)
    }

    return RenderedMarkdownTable(markdown: markdown, cellRanges: cellRanges)
  }

  static func minimumColumnWidth(for alignment: MarkdownTableAlignment) -> Int {
    switch alignment {
    case .none: return 3
    case .left, .right: return 4
    case .center: return 5
    }
  }

  static func separatorToken(
    alignment: MarkdownTableAlignment,
    width: Int
  ) -> String {
    let normalizedWidth = max(minimumColumnWidth(for: alignment), width)
    switch alignment {
    case .none:
      return String(repeating: "-", count: normalizedWidth)
    case .left:
      return ":" + String(repeating: "-", count: normalizedWidth - 1)
    case .center:
      return ":" + String(repeating: "-", count: max(1, normalizedWidth - 2)) + ":"
    case .right:
      return String(repeating: "-", count: normalizedWidth - 1) + ":"
    }
  }

  static func displayWidth(of value: String) -> Int {
    value.reduce(into: 0) { width, character in
      let isNarrow = character.unicodeScalars.allSatisfy { scalar in
        scalar.value < 0x80 || CharacterSet.nonBaseCharacters.contains(scalar)
      }
      width += isNarrow ? 1 : 2
    }
  }

  static func paddedCells(_ cells: [String], count: Int) -> [String] {
    if cells.count >= count {
      return Array(cells.prefix(count))
    }
    return cells + Array(repeating: "", count: count - cells.count)
  }

  static func paddedAlignments(
    _ alignments: [MarkdownTableAlignment],
    count: Int
  ) -> [MarkdownTableAlignment] {
    if alignments.count >= count {
      return Array(alignments.prefix(count))
    }
    return alignments + Array(repeating: .none, count: count - alignments.count)
  }
}

enum MarkdownTableAdvancedOperations {
  static func alignColumn(
    in table: MarkdownTable,
    alignment: MarkdownTableAlignment
  ) -> MarkdownSmartEdit? {
    let columnCount = table.columnCount
    guard table.selectedColumnIndex >= 0, table.selectedColumnIndex < columnCount else {
      return nil
    }
    var updated = table
    updated.alignments = MarkdownTableRenderer.paddedAlignments(
      updated.alignments,
      count: columnCount
    )
    updated.alignments[table.selectedColumnIndex] = alignment
    let caretOffset =
      table.selectedRowIndex == table.separatorRowIndex ? nil : table.selectedCellCaretOffset
    return MarkdownTableRenderer.renderedEdit(
      for: updated,
      targetRow: table.selectedRowIndex,
      targetColumn: table.selectedColumnIndex,
      caretOffset: caretOffset
    )
  }

  static func moveRow(
    in table: MarkdownTable,
    up: Bool
  ) -> MarkdownSmartEdit? {
    let firstDataRow = table.separatorRowIndex + 1
    let row = table.selectedRowIndex
    guard row >= firstDataRow, row < table.rows.count else {
      return nil
    }
    let destination = up ? row - 1 : row + 1
    guard destination >= firstDataRow, destination < table.rows.count else {
      return nil
    }
    var updated = table
    updated.rows.swapAt(row, destination)
    return MarkdownTableRenderer.renderedEdit(
      for: updated,
      targetRow: destination,
      targetColumn: table.selectedColumnIndex,
      caretOffset: table.selectedCellCaretOffset
    )
  }

  static func moveColumn(
    in table: MarkdownTable,
    left: Bool
  ) -> MarkdownSmartEdit? {
    let columnCount = table.columnCount
    let column = table.selectedColumnIndex
    guard column >= 0, column < columnCount else {
      return nil
    }
    let destination = left ? column - 1 : column + 1
    guard destination >= 0, destination < columnCount else {
      return nil
    }
    var updated = table
    updated.alignments = MarkdownTableRenderer.paddedAlignments(
      updated.alignments,
      count: columnCount
    )
    updated.alignments.swapAt(column, destination)
    for rowIndex in updated.rows.indices where rowIndex != updated.separatorRowIndex {
      updated.rows[rowIndex].cells = MarkdownTableRenderer.paddedCells(
        updated.rows[rowIndex].cells,
        count: columnCount
      )
      updated.rows[rowIndex].cells.swapAt(column, destination)
    }
    let caretOffset =
      table.selectedRowIndex == table.separatorRowIndex ? nil : table.selectedCellCaretOffset
    return MarkdownTableRenderer.renderedEdit(
      for: updated,
      targetRow: table.selectedRowIndex,
      targetColumn: destination,
      caretOffset: caretOffset
    )
  }
}
