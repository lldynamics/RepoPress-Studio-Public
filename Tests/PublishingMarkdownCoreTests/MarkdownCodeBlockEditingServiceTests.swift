import XCTest

@testable import PublishingMarkdownCore

final class MarkdownCodeBlockEditingServiceTests: XCTestCase {
  func testFenceStateOnlyClosesForMatchingMarkerAndSufficientLength() {
    let open = "~~~~swift\nlet value = 1\n"
    for interior in ["~~~\n", "````\n", "~~~~ with-info\n"] {
      let prefix = open + interior + "another line\n"
      let source = prefix as NSString
      XCTAssertTrue(MarkdownCodeRangeScanner.isInsideFencedCodeBlock(source, before: source.length))
    }
    let closed = (open + "~~~~~\n\nOutside the fence\n") as NSString
    XCTAssertFalse(MarkdownCodeRangeScanner.isInsideFencedCodeBlock(closed, before: closed.length))
  }

  private let service = MarkdownAdvancedEditingService()

  func testDeletingLastInteriorLinePreservesClosingFenceNewline() throws {
    for newline in ["\n", "\r\n"] {
      let markdown = ["```swift", "first", "last", "```"].joined(separator: newline)
      let edit = try XCTUnwrap(
        service.lineEdit(
          in: markdown,
          selectedRange: NSRange(
            location: (markdown as NSString).range(of: "last").location, length: 0),
          command: .deleteLine
        )
      )
      XCTAssertEqual(
        (markdown as NSString).replacingCharacters(in: edit.replacedRange, with: edit.replacement),
        ["```swift", "first", "```"].joined(separator: newline)
      )
    }
  }

  func testMovesLinesInsideFencedCodeBlockWithoutCrossingFenceBoundaries() throws {
    let markdown = """
      前缀段落

      ```swift
      let first = 1
      let second = 2
      let third = 3
      ```

      后缀段落
      """
    let ns = markdown as NSString
    let secondCaret = ns.range(of: "second").location + 2

    let movedUp = try XCTUnwrap(
      service.lineEdit(
        in: markdown,
        selectedRange: NSRange(location: secondCaret, length: 0),
        command: .moveUp
      )
    )
    let afterUp = ns.replacingCharacters(in: movedUp.replacedRange, with: movedUp.replacement)
    XCTAssertTrue(afterUp.contains("```swift\nlet second = 2\nlet first = 1\nlet third = 3\n```"))

    // Already at top of code block interior: moving up again must return nil and never cross ```swift.
    XCTAssertNil(
      service.lineEdit(
        in: afterUp,
        selectedRange: movedUp.selectedRange,
        command: .moveUp
      )
    )

    // Move multi-line selection down to bottom of code block interior, then verify boundary stop.
    let multiRange = (afterUp as NSString).range(of: "let second = 2\nlet first = 1")
    let movedDown = try XCTUnwrap(
      service.lineEdit(
        in: afterUp,
        selectedRange: multiRange,
        command: .moveDown
      )
    )
    let afterDown = (afterUp as NSString).replacingCharacters(
      in: movedDown.replacedRange,
      with: movedDown.replacement
    )
    XCTAssertTrue(afterDown.contains("```swift\nlet third = 3\nlet second = 2\nlet first = 1\n```"))

    let thirdLineAtBottom = (afterDown as NSString).range(of: "let first = 1").location
    XCTAssertNil(
      service.lineEdit(
        in: afterDown,
        selectedRange: NSRange(location: thirdLineAtBottom, length: 0),
        command: .moveDown
      )
    )

    // Fence delimiter lines themselves and selections spanning across a fence remain protected.
    let fenceHeaderCaret = ns.range(of: "```swift").location + 3
    XCTAssertNil(
      service.lineEdit(
        in: markdown,
        selectedRange: NSRange(location: fenceHeaderCaret, length: 0),
        command: .moveDown
      )
    )
    let closingFenceCaret = ns.range(of: "```\n\n后缀").location
    XCTAssertNil(
      service.lineEdit(
        in: markdown,
        selectedRange: NSRange(location: closingFenceCaret, length: 0),
        command: .deleteLine
      )
    )
  }

  func testDuplicatesAndDeletesLinesInsideClosedAndUnclosedFencedCodeBlocks() throws {
    let closed = "~~~python\nprint(1)\n~~~"
    let caret = (closed as NSString).range(of: "print").location + 2

    let dupAbove = try XCTUnwrap(
      service.lineEdit(
        in: closed,
        selectedRange: NSRange(location: caret, length: 0),
        command: .duplicateAbove
      )
    )
    XCTAssertEqual(
      (closed as NSString).replacingCharacters(
        in: dupAbove.replacedRange, with: dupAbove.replacement),
      "~~~python\nprint(1)\nprint(1)\n~~~"
    )

    let selRange = (closed as NSString).range(of: "print(1)")
    let dupBelow = try XCTUnwrap(
      service.lineEdit(in: closed, selectedRange: selRange, command: .duplicateBelow)
    )
    XCTAssertEqual(
      (closed as NSString).replacingCharacters(
        in: dupBelow.replacedRange, with: dupBelow.replacement),
      "~~~python\nprint(1)\nprint(1)\n~~~"
    )

    let deletedSole = try XCTUnwrap(
      service.lineEdit(
        in: closed,
        selectedRange: NSRange(location: caret, length: 0),
        command: .deleteLine
      )
    )
    XCTAssertEqual(
      (closed as NSString).replacingCharacters(
        in: deletedSole.replacedRange, with: deletedSole.replacement),
      "~~~python\n~~~"
    )

    // Unclosed code block at EOF without trailing newline:
    let unclosed = "```sh\r\necho a\r\necho b"
    let lastCaret = (unclosed as NSString).range(of: "echo b").location
    let dupUnclosed = try XCTUnwrap(
      service.lineEdit(
        in: unclosed,
        selectedRange: NSRange(location: lastCaret, length: 0),
        command: .duplicateBelow
      )
    )
    XCTAssertEqual(
      (unclosed as NSString).replacingCharacters(
        in: dupUnclosed.replacedRange, with: dupUnclosed.replacement),
      "```sh\r\necho a\r\necho b\r\necho b"
    )

    let delUnclosed = try XCTUnwrap(
      service.lineEdit(
        in: unclosed,
        selectedRange: NSRange(location: lastCaret, length: 0),
        command: .deleteLine
      )
    )
    XCTAssertEqual(
      (unclosed as NSString).replacingCharacters(
        in: delUnclosed.replacedRange, with: delUnclosed.replacement),
      "```sh\r\necho a"
    )

    // Task completion toggle returns nil inside code blocks.
    let taskInCode = "```md\n- [ ] demo\n```"
    let taskCaret = (taskInCode as NSString).range(of: "demo").location
    XCTAssertNil(
      service.lineEdit(
        in: taskInCode,
        selectedRange: NSRange(location: taskCaret, length: 0),
        command: .toggleTaskCompletion
      )
    )
  }

  func testLanguageAwareToggleCommentSupportsLineAndWrappedCommentStyles() throws {
    // 1. Swift (//) with indentation and blank lines
    let swiftDoc = "```swift title=\"demo\"\n  let a = 1\n\n  let b = 2\n```"
    let swiftRange = (swiftDoc as NSString).range(of: "  let a = 1\n\n  let b = 2")
    let commentedSwiftEdit = try XCTUnwrap(
      service.lineEdit(in: swiftDoc, selectedRange: swiftRange, command: .toggleComment)
    )
    let commentedSwift = (swiftDoc as NSString).replacingCharacters(
      in: commentedSwiftEdit.replacedRange,
      with: commentedSwiftEdit.replacement
    )
    XCTAssertEqual(
      commentedSwift,
      "```swift title=\"demo\"\n  // let a = 1\n\n  // let b = 2\n```"
    )

    let uncommentedSwiftEdit = try XCTUnwrap(
      service.lineEdit(
        in: commentedSwift,
        selectedRange: commentedSwiftEdit.selectedRange,
        command: .toggleComment
      )
    )
    XCTAssertEqual(
      (commentedSwift as NSString).replacingCharacters(
        in: uncommentedSwiftEdit.replacedRange,
        with: uncommentedSwiftEdit.replacement
      ),
      swiftDoc
    )

    // 2. Python (#) including compact "#value" uncommenting and zero-length caret
    let pyDoc = "```python\n  #compact\n```"
    let pyCaret = (pyDoc as NSString).range(of: "compact").location
    let pyUncomment = try XCTUnwrap(
      service.lineEdit(
        in: pyDoc,
        selectedRange: NSRange(location: pyCaret, length: 0),
        command: .toggleComment
      )
    )
    let pyPlain = (pyDoc as NSString).replacingCharacters(
      in: pyUncomment.replacedRange,
      with: pyUncomment.replacement
    )
    XCTAssertEqual(pyPlain, "```python\n  compact\n```")
    let pyComment = try XCTUnwrap(
      service.lineEdit(
        in: pyPlain, selectedRange: pyUncomment.selectedRange, command: .toggleComment)
    )
    XCTAssertEqual(
      (pyPlain as NSString).replacingCharacters(
        in: pyComment.replacedRange, with: pyComment.replacement),
      "```python\n  # compact\n```"
    )

    // 3. SQL (--)
    let sqlDoc = "```sql\nSELECT 1;\n```"
    let sqlCaret = (sqlDoc as NSString).range(of: "SELECT").location
    let sqlEdit = try XCTUnwrap(
      service.lineEdit(
        in: sqlDoc,
        selectedRange: NSRange(location: sqlCaret, length: 0),
        command: .toggleComment
      )
    )
    XCTAssertEqual(
      (sqlDoc as NSString).replacingCharacters(
        in: sqlEdit.replacedRange, with: sqlEdit.replacement),
      "```sql\n-- SELECT 1;\n```"
    )

    // 4. HTML (<!-- -->) and CSS (/* */) wrapped styles, including compact unwrap
    let htmlDoc = "```html\n  <div>ok</div>\n```"
    let htmlRange = (htmlDoc as NSString).range(of: "  <div>ok</div>")
    let htmlCommentedEdit = try XCTUnwrap(
      service.lineEdit(in: htmlDoc, selectedRange: htmlRange, command: .toggleComment)
    )
    let htmlCommented = (htmlDoc as NSString).replacingCharacters(
      in: htmlCommentedEdit.replacedRange,
      with: htmlCommentedEdit.replacement
    )
    XCTAssertEqual(htmlCommented, "```html\n  <!-- <div>ok</div> -->\n```")
    let htmlUncommentedEdit = try XCTUnwrap(
      service.lineEdit(
        in: htmlCommented,
        selectedRange: htmlCommentedEdit.selectedRange,
        command: .toggleComment
      )
    )
    XCTAssertEqual(
      (htmlCommented as NSString).replacingCharacters(
        in: htmlUncommentedEdit.replacedRange,
        with: htmlUncommentedEdit.replacement
      ),
      htmlDoc
    )

    let cssCompact = "```css\n/*color: red;*/\n\n```"
    let cssRange = (cssCompact as NSString).range(of: "/*color: red;*/\n")
    let cssUncomment = try XCTUnwrap(
      service.lineEdit(in: cssCompact, selectedRange: cssRange, command: .toggleComment)
    )
    XCTAssertEqual(
      (cssCompact as NSString).replacingCharacters(
        in: cssUncomment.replacedRange, with: cssUncomment.replacement),
      "```css\ncolor: red;\n\n```"
    )

    // Blank line inside code block returns nil for comment toggle; out-of-bounds returns nil.
    let blankCaret = (cssCompact as NSString).range(of: "\n\n```").location + 1
    XCTAssertNil(
      service.lineEdit(
        in: cssCompact,
        selectedRange: NSRange(location: blankCaret, length: 0),
        command: .toggleComment
      )
    )
    XCTAssertNil(
      MarkdownCodeBlockEditingService.enclosingInterior(
        in: cssCompact as NSString,
        for: NSRange(location: -1, length: 0)
      )
    )
  }
}
