import Foundation
import PublishingMarkdownCore
import XCTest

final class MarkdownLinkAuditCodeRangesTests: XCTestCase {
  func testMarksCodeWithinContainersAndKeepsOrdinaryContentVisible() {
    let markdown = """
      😀 Plain [link](/plain/)
          continued [link](/paragraph/)

      - item
          - [link](/nested/)
      - ~~~
        [code](/list-code/)
        ~~~
      [link](/after-list/)

      > ~~~
      > [code](/quoted-code/)
      > ~~~

          [code](/indented-code/)
      """
    assertProtectedTargets(
      in: markdown, protected: ["/list-code/", "/quoted-code/", "/indented-code/"],
      visible: ["/plain/", "/paragraph/", "/nested/", "/after-list/"])
  }

  func testInlineSpansRespectParagraphsHeadingsListItemsAndTableCells() {
    let markdown = """
      - `unmatched
      - [real](/list/) leftover`

      `unmatched
      # Title
      [real](/heading/) leftover`

      | A | B |
      |---|---|
      | `unterminated | [real](/cell/) leftover` |
      | `[code](/code-cell/)` | ok |

      > `a multiline
      > [code](/inline/) example`
      """.replacingOccurrences(of: "\n", with: "\r\n")
    assertProtectedTargets(
      in: markdown, protected: ["/code-cell/", "/inline/"],
      visible: ["/list/", "/heading/", "/cell/"])
  }

  private func assertProtectedTargets(in markdown: String, protected: [String], visible: [String]) {
    let source = markdown as NSString
    let ranges = MarkdownCodeRangeScanner.literalRangesForLinkAudit(in: markdown)
    for target in protected + visible {
      let range = source.range(of: target)
      XCTAssertNotEqual(range.location, NSNotFound)
      XCTAssertEqual(
        ranges.contains { NSIntersectionRange(range, $0).length > 0 }, protected.contains(target),
        target)
    }
  }
}
