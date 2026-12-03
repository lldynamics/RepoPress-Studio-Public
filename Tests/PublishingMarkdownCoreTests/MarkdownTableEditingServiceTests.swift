import XCTest

@testable import PublishingMarkdownCore

final class MarkdownTableEditingServiceTests: XCTestCase {
  private let service = MarkdownTableEditingService()

  func testFindsTableContextAndRejectsTextOutsideTablesAndFencedCode() throws {
    let markdown = "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nEnd"
    let context = try XCTUnwrap(
      service.context(
        in: markdown,
        selectedRange: cursor(in: markdown, token: "1")
      )
    )

    XCTAssertEqual(context.rowIndex, 2)
    XCTAssertEqual(context.columnIndex, 0)
    XCTAssertFalse(context.isSeparatorRow)
    XCTAssertTrue(context.canDeleteRow)
    XCTAssertTrue(context.canDeleteColumn)
    XCTAssertNil(
      service.context(
        in: markdown,
        selectedRange: cursor(in: markdown, token: "Intro")
      )
    )

    let tableWithTrailingNewline = "| A | B |\n| --- | --- |\n| 1 | 2 |\n"
    XCTAssertNil(
      service.context(
        in: tableWithTrailingNewline,
        selectedRange: NSRange(
          location: (tableWithTrailingNewline as NSString).length,
          length: 0
        )
      )
    )

    let fenced = "```\n| A | B |\n| --- | --- |\n| 1 | 2 |\n```"
    XCTAssertNil(
      service.context(
        in: fenced,
        selectedRange: cursor(in: fenced, token: "1")
      )
    )
  }

  func testTableParserIgnoresEscapedAndCodeSpanPipes() throws {
    let markdown = "| A \\| literal | `B|C` |\n| --- | --- |\n| x | y |"
    let context = try XCTUnwrap(
      service.context(
        in: markdown,
        selectedRange: cursor(in: markdown, token: "y")
      )
    )

    XCTAssertEqual(context.columnIndex, 1)
  }

  func testTabNavigatesEditableCellsAndSkipsSeparatorRow() throws {
    let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"

    let headerNext = try edit(
      markdown,
      range: cursor(in: markdown, token: "A"),
      command: .navigateForward
    )
    XCTAssertEqual(selectedText(afterApplying: headerNext, to: markdown), "B")

    let firstDataCell = try edit(
      markdown,
      range: cursor(in: markdown, token: "B"),
      command: .navigateForward
    )
    XCTAssertEqual(selectedText(afterApplying: firstDataCell, to: markdown), "1")

    let previousHeaderCell = try edit(
      markdown,
      range: cursor(in: markdown, token: "1"),
      command: .navigateBackward
    )
    XCTAssertEqual(selectedText(afterApplying: previousHeaderCell, to: markdown), "B")
  }

  func testTabFromLastCellAppendsBlankRowAndMovesToItsFirstCell() throws {
    let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"
    let edit = try self.edit(
      markdown,
      range: cursor(in: markdown, token: "2"),
      command: .navigateForward
    )
    let updated = applying(edit, to: markdown)

    XCTAssertEqual(
      updated,
      "| A   | B   |\n| --- | --- |\n| 1   | 2   |\n|     |     |"
    )
    XCTAssertEqual(edit.selectedRange.length, 0)
    XCTAssertEqual((updated as NSString).substring(with: edit.selectedRange), "")
  }

  func testTabMaterializesMissingTrailingCellInRaggedRow() throws {
    let markdown = "| A | B |\n| --- | --- |\n| 1 |"
    let edit = try self.edit(
      markdown,
      range: cursor(in: markdown, token: "1"),
      command: .navigateForward
    )
    let updated = applying(edit, to: markdown)

    XCTAssertEqual(
      updated,
      "| A   | B   |\n| --- | --- |\n| 1   |     |"
    )
    XCTAssertEqual(edit.selectedRange.length, 0)
  }

  func testFormatsTableAndPreservesAlignmentMarkers() throws {
    let markdown = "|Name|Score|\n|:---|---:|\n|Ada|9|"
    let edit = try self.edit(
      markdown,
      range: cursor(in: markdown, token: "Ada", offset: 2),
      command: .format
    )
    let updated = applying(edit, to: markdown)

    XCTAssertEqual(
      updated,
      "| Name | Score |\n| :--- | ----: |\n| Ada  | 9     |"
    )
    XCTAssertEqual(edit.selectedRange.length, 0)
    XCTAssertEqual((updated as NSString).substring(to: edit.selectedRange.location).suffix(2), "Ad")
  }

  func testInsertsAndDeletesRowsWithoutAllowingHeaderDeletion() throws {
    let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"
    let dataCursor = cursor(in: markdown, token: "1")

    let insertedAbove = try edit(markdown, range: dataCursor, command: .insertRowAbove)
    XCTAssertEqual(
      applying(insertedAbove, to: markdown),
      "| A   | B   |\n| --- | --- |\n|     |     |\n| 1   | 2   |"
    )

    let insertedBelow = try edit(markdown, range: dataCursor, command: .insertRowBelow)
    XCTAssertEqual(
      applying(insertedBelow, to: markdown),
      "| A   | B   |\n| --- | --- |\n| 1   | 2   |\n|     |     |"
    )

    let deleted = try edit(markdown, range: dataCursor, command: .deleteRow)
    XCTAssertEqual(applying(deleted, to: markdown), "| A   | B   |\n| --- | --- |")
    XCTAssertNil(
      service.edit(
        in: markdown,
        selectedRange: cursor(in: markdown, token: "A"),
        command: .deleteRow
      )
    )
  }

  func testInsertsAndDeletesColumnsAndKeepsAtLeastOneColumn() throws {
    let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"
    let secondColumnCursor = cursor(in: markdown, token: "B")

    let inserted = try edit(markdown, range: secondColumnCursor, command: .insertColumnBefore)
    XCTAssertEqual(
      applying(inserted, to: markdown),
      "| A   |     | B   |\n| --- | --- | --- |\n| 1   |     | 2   |"
    )

    let deleted = try edit(markdown, range: secondColumnCursor, command: .deleteColumn)
    XCTAssertEqual(
      applying(deleted, to: markdown),
      "| A   |\n| --- |\n| 1   |"
    )

    let oneColumn = "| A |\n| --- |\n| 1 |"
    XCTAssertNil(
      service.edit(
        in: oneColumn,
        selectedRange: cursor(in: oneColumn, token: "A"),
        command: .deleteColumn
      )
    )
  }

  func testAlignsColumnLeftCenterRightAndNonePreservingCaret() throws {
    let markdown = "| Name | Score |\n| --- | --- |\n| Ada | 98 |"
    let scoreCursor = cursor(in: markdown, token: "98", offset: 1)

    let alignedRight = try edit(markdown, range: scoreCursor, command: .alignColumn(.right))
    let step1 = applying(alignedRight, to: markdown)
    XCTAssertEqual(step1, "| Name | Score |\n| ---- | ----: |\n| Ada  | 98    |")
    let ctxRight = try XCTUnwrap(
      service.context(in: step1, selectedRange: alignedRight.selectedRange))
    XCTAssertEqual(ctxRight.columnAlignment, .right)

    let alignedCenter = try edit(
      step1, range: alignedRight.selectedRange, command: .alignColumn(.center))
    let step2 = applying(alignedCenter, to: step1)
    XCTAssertEqual(step2, "| Name | Score |\n| ---- | :---: |\n| Ada  | 98    |")

    let alignedLeft = try edit(
      step2, range: alignedCenter.selectedRange, command: .alignColumn(.left))
    let step3 = applying(alignedLeft, to: step2)
    XCTAssertEqual(step3, "| Name | Score |\n| ---- | :---- |\n| Ada  | 98    |")

    let alignedNone = try edit(
      step3, range: alignedLeft.selectedRange, command: .alignColumn(.none))
    XCTAssertEqual(
      applying(alignedNone, to: step3),
      "| Name | Score |\n| ---- | ----- |\n| Ada  | 98    |"
    )
  }

  func testAligningNarrowColumnKeepsAtLeastThreeDashesAndPreservesTableContext() throws {
    let markdown = "| A | B |\n| --- | --- |\n| 1 | 2 |"
    var current = markdown
    var selection = cursor(in: markdown, token: "1")
    for alignment in [
      MarkdownTableAlignment.left, .center, .right, .none,
    ] {
      let applied = try edit(current, range: selection, command: .alignColumn(alignment))
      current = applying(applied, to: current)
      selection = applied.selectedRange
      let context = try XCTUnwrap(service.context(in: current, selectedRange: selection))
      XCTAssertEqual(context.columnAlignment, alignment)
    }
  }

  func testMovesDataRowsAndColumnsWithinBounds() throws {
    let markdown = "| ColA | ColB |\n| :--- | ---: |\n| r1a | r1b |\n| r2a | r2b |"
    let r1Cursor = cursor(in: markdown, token: "r1a")
    let r2Cursor = cursor(in: markdown, token: "r2a")

    let ctxRow1 = try XCTUnwrap(service.context(in: markdown, selectedRange: r1Cursor))
    XCTAssertFalse(ctxRow1.canMoveRowUp)
    XCTAssertTrue(ctxRow1.canMoveRowDown)
    XCTAssertFalse(ctxRow1.canMoveColumnLeft)
    XCTAssertTrue(ctxRow1.canMoveColumnRight)
    XCTAssertNil(service.edit(in: markdown, selectedRange: r1Cursor, command: .moveRowUp))

    let movedDown = try edit(markdown, range: r1Cursor, command: .moveRowDown)
    let afterRowMove = applying(movedDown, to: markdown)
    XCTAssertEqual(
      afterRowMove,
      "| ColA | ColB |\n| :--- | ---: |\n| r2a  | r2b  |\n| r1a  | r1b  |"
    )

    let movedUp = try edit(markdown, range: r2Cursor, command: .moveRowUp)
    XCTAssertEqual(applying(movedUp, to: markdown), afterRowMove)

    let movedColRight = try edit(markdown, range: r1Cursor, command: .moveColumnRight)
    let afterColMove = applying(movedColRight, to: markdown)
    XCTAssertEqual(
      afterColMove,
      "| ColB | ColA |\n| ---: | :--- |\n| r1b  | r1a  |\n| r2b  | r2a  |"
    )
    let movedColLeft = try edit(
      afterColMove,
      range: movedColRight.selectedRange,
      command: .moveColumnLeft
    )
    XCTAssertEqual(
      applying(movedColLeft, to: afterColMove),
      "| ColA | ColB |\n| :--- | ---: |\n| r1a  | r1b  |\n| r2a  | r2b  |"
    )
  }

  func testDelimitedTablePasteConvertsTSVAndStrictCSVWhileGuardingCodeAndProse() throws {
    let pasteService = MarkdownDelimitedTablePasteService()
    let tsv = "模块\t耗时\t通过率\n解析器\t12\t99.5%\n渲染器\t8\t100%"
    let doc = "前文段落\n\n\n后文段落"
    let tsvEdit = try XCTUnwrap(
      pasteService.tableEdit(
        in: doc,
        selectedRange: NSRange(location: 6, length: 0),
        pastedText: tsv
      )
    )
    let renderedTSV = applying(tsvEdit, to: doc)
    XCTAssertTrue(renderedTSV.contains("| 模块   | 耗时 | 通过率 |"))
    XCTAssertTrue(renderedTSV.contains("| :---") == false)
    XCTAssertTrue(renderedTSV.contains("----: |"))

    let csv = "\"功能,模块\",状态,数量\n\"代码|高亮\",完成,3\n自动补全,完成,5"
    let csvEdit = try XCTUnwrap(
      pasteService.tableEdit(
        in: "",
        selectedRange: NSRange(location: 0, length: 0),
        pastedText: csv
      )
    )
    XCTAssertTrue(csvEdit.replacement.contains("功能,模块"))
    XCTAssertTrue(csvEdit.replacement.contains(#"代码\|高亮"#))

    // Ordinary comma-separated Chinese prose must NEVER become a table.
    let prose = "第一行有逗号，但这只是普通句子。\n第二行也有逗号，同样是散文段落。"
    XCTAssertNil(
      pasteService.tableEdit(
        in: "",
        selectedRange: NSRange(location: 0, length: 0),
        pastedText: prose
      )
    )

    // Inside fenced code blocks or existing GFM tables, TSV paste stays plain text.
    let codeDoc = "```text\n\n```"
    XCTAssertNil(
      pasteService.tableEdit(
        in: codeDoc,
        selectedRange: NSRange(location: 8, length: 0),
        pastedText: tsv
      )
    )
    let existingTable = "| A | B |\n| --- | --- |\n| 1 | 2 |"
    XCTAssertNil(
      pasteService.tableEdit(
        in: existingTable,
        selectedRange: cursor(in: existingTable, token: "1"),
        pastedText: tsv
      )
    )
  }

  func testDelimitedTablePasteRecognizesCRLFSpreadsheetRows() {
    XCTAssertEqual(
      MarkdownDelimitedTablePasteService.parseTabularRows(from: "Name\tCount\r\nA\t1\r\nB\t2"),
      [["Name", "Count"], ["A", "1"], ["B", "2"]]
    )
    XCTAssertEqual(
      MarkdownDelimitedTablePasteService.parseTabularRows(from: "Name,Count\r\nA,1\r\nB,2"),
      [["Name", "Count"], ["A", "1"], ["B", "2"]]
    )
  }

  private func edit(
    _ markdown: String,
    range: NSRange,
    command: MarkdownTableEditingCommand
  ) throws -> MarkdownSmartEdit {
    try XCTUnwrap(
      service.edit(in: markdown, selectedRange: range, command: command)
    )
  }

  private func cursor(in markdown: String, token: String, offset: Int = 0) -> NSRange {
    let tokenRange = (markdown as NSString).range(of: token)
    return NSRange(location: tokenRange.location + offset, length: 0)
  }

  private func applying(_ edit: MarkdownSmartEdit, to markdown: String) -> String {
    (markdown as NSString).replacingCharacters(
      in: edit.replacedRange,
      with: edit.replacement
    )
  }

  private func selectedText(
    afterApplying edit: MarkdownSmartEdit,
    to markdown: String
  ) -> String {
    let updated = applying(edit, to: markdown)
    return (updated as NSString).substring(with: edit.selectedRange)
  }
}
