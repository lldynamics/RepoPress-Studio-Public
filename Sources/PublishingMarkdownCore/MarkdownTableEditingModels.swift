import Foundation

public enum MarkdownTableEditingCommand: Equatable, Sendable {
  case navigateForward
  case navigateBackward
  case format
  case insertRowAbove
  case insertRowBelow
  case deleteRow
  case insertColumnBefore
  case insertColumnAfter
  case deleteColumn
  case alignColumn(MarkdownTableAlignment)
  case moveRowUp
  case moveRowDown
  case moveColumnLeft
  case moveColumnRight
}

public struct MarkdownTableEditingContext: Equatable, Sendable {
  public let rowIndex: Int
  public let columnIndex: Int
  public let isSeparatorRow: Bool
  public let canDeleteRow: Bool
  public let canDeleteColumn: Bool
  public let columnAlignment: MarkdownTableAlignment
  public let canMoveRowUp: Bool
  public let canMoveRowDown: Bool
  public let canMoveColumnLeft: Bool
  public let canMoveColumnRight: Bool

  public init(
    rowIndex: Int,
    columnIndex: Int,
    isSeparatorRow: Bool,
    canDeleteRow: Bool,
    canDeleteColumn: Bool,
    columnAlignment: MarkdownTableAlignment = .none,
    canMoveRowUp: Bool = false,
    canMoveRowDown: Bool = false,
    canMoveColumnLeft: Bool = false,
    canMoveColumnRight: Bool = false
  ) {
    self.rowIndex = rowIndex
    self.columnIndex = columnIndex
    self.isSeparatorRow = isSeparatorRow
    self.canDeleteRow = canDeleteRow
    self.canDeleteColumn = canDeleteColumn
    self.columnAlignment = columnAlignment
    self.canMoveRowUp = canMoveRowUp
    self.canMoveRowDown = canMoveRowDown
    self.canMoveColumnLeft = canMoveColumnLeft
    self.canMoveColumnRight = canMoveColumnRight
  }
}
