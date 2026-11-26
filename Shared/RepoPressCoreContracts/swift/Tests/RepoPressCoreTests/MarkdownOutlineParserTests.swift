import Foundation
import RepoPressCore
import XCTest

final class MarkdownOutlineParserTests: XCTestCase {
  func testParserBuildsHierarchicalOutlineWithUTF16RangesCRLFAndDuplicateTitles() throws {
    let markdown =
      "引言😀\r\n===\r\n\r\n## 重复\r\n正文\r\n" +
      "### 子章节 ###\r\n## 重复\r\n结尾"

    let headings = try XCTUnwrap(MarkdownOutlineParser.parse(markdown))
    XCTAssertEqual(headings.map(\.level), [1, 2, 3, 2])
    XCTAssertEqual(headings.map(\.title), ["引言😀", "重复", "子章节", "重复"])
    XCTAssertEqual(Set(headings.map(\.id)).count, headings.count)

    let source = markdown as NSString
    let firstDuplicate = source.range(of: "## 重复")
    let secondDuplicate = source.range(
      of: "## 重复",
      range: NSRange(
        location: NSMaxRange(firstDuplicate),
        length: source.length - NSMaxRange(firstDuplicate)
      )
    )
    XCTAssertEqual(headings[0].range, source.range(of: "引言😀"))
    XCTAssertEqual(headings[1].range.location, firstDuplicate.location)
    XCTAssertEqual(headings[2].range, source.range(of: "### 子章节 ###"))
    XCTAssertEqual(headings[3].range.location, secondDuplicate.location)
    XCTAssertEqual(
      headings[1].range.location,
      ("引言😀\r\n===\r\n\r\n" as NSString).length
    )
  }

  func testParserExcludesFencedAndIndentedCode() throws {
    let markdown = """
    ```markdown
    # fenced backticks
    Setext in fence
    ===
    ```

        ## indented code

    ~~~swift
    ### fenced tildes
    ~~~~

    # Visible
    Visible Setext
    ---
    #NoSpace
    ####### Too many markers
    """

    let headings = try XCTUnwrap(MarkdownOutlineParser.parse(markdown))
    XCTAssertEqual(headings.map(\.title), ["Visible", "Visible Setext"])
    XCTAssertEqual(headings.map(\.level), [1, 2])
  }

  func testActiveHeadingUsesLatestHeadingBeforeUTF16Selection() throws {
    let markdown = "# 第一节\n正文😀\n## 第二节\n更多正文\n### 第三节"
    let headings = try XCTUnwrap(MarkdownOutlineParser.parse(markdown))
    let source = markdown as NSString

    XCTAssertEqual(
      MarkdownOutlineParser.activeHeading(
        in: headings,
        selectionLocation: source.range(of: "更多正文").location
      )?.title,
      "第二节"
    )
    XCTAssertNil(
      MarkdownOutlineParser.activeHeading(in: headings, selectionLocation: -1)
    )
  }

  func testCancelledParseStopsBeforePublishingPartialOutline() {
    let markdown = (0 ..< 2_000)
      .map { "## Section \($0)\nParagraph \($0)" }
      .joined(separator: "\n\n")
    let probe = OutlineCancellationProbe()

    XCTAssertNil(
      MarkdownOutlineParser.parse(markdown) {
        probe.shouldCancel()
      }
    )
    XCTAssertGreaterThan(probe.count, 2)
  }
}

private final class OutlineCancellationProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var cancellationChecks = 0

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return cancellationChecks
  }

  func shouldCancel() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    cancellationChecks += 1
    return cancellationChecks > 2
  }
}
