import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class MarkdownTextEditInferenceTests: XCTestCase {
  func testCanonicalReplacementAndEmojiStraddlingBulkComparisonBoundaries() throws {
    for count in [1_021, 1_022, 1_023, 1_024, 1_025, 2_047] {
      let padding = String(repeating: "x", count: count)
      for (old, new) in [("é", "e\u{301}"), ("e\u{301}", "é"), ("😀", "😌"), ("中", "重")] {
        let before = padding + old + padding
        let after = padding + new + padding
        let edit = try XCTUnwrap(
          MarkdownTextEdit.inferred(previousText: before, currentText: after))
        XCTAssertEqual(edit.replacedRange, NSRange(location: count, length: old.utf16.count))
        let rebuilt = (before as NSString).replacingCharacters(in: edit.replacedRange, with: new)
        XCTAssertTrue(rebuilt.utf16.elementsEqual(after.utf16))
        XCTAssertNil(MarkdownTextEdit.inferred(previousText: before, currentText: before))
      }
    }
  }

  func testInfersInsertedRangeFromStablePrefixAndSuffix() throws {
    let edit = try XCTUnwrap(
      MarkdownTextEdit.inferred(
        previousText: "before\nafter",
        currentText: "before\nnew after"
      )
    )

    XCTAssertEqual(edit.previousText, "before\nafter")
    XCTAssertEqual(edit.replacedRange, NSRange(location: 7, length: 0))
  }

  func testInferenceDoesNotSplitUTF16SurrogatePair() throws {
    let edit = try XCTUnwrap(
      MarkdownTextEdit.inferred(
        previousText: "a😀b",
        currentText: "a🚀b"
      )
    )

    XCTAssertEqual(edit.replacedRange, NSRange(location: 1, length: 2))
  }

  func testUnchangedTextHasNoInferredEdit() {
    XCTAssertNil(
      MarkdownTextEdit.inferred(previousText: "unchanged", currentText: "unchanged")
    )
  }

  func testSharedUTF8BytesDoNotSplitScalarsOrConsumeTheSameTextTwice() throws {
    let cases: [(String, String, Int, Int)] = [
      ("", "中", 0, 0), ("😌", "", 0, 2),
      ("中😀尾", "中😌尾", 1, 2),
      ("😀\u{10000}尾", "😀\u{20000}尾", 2, 2),
      ("开Ā尾", "开一尾", 1, 1),
      ("👩‍💻e\u{301}\r\n", "👩‍💻e\u{300}\r\n", 6, 1),
      ("甲\r\n乙", "甲\n乙", 1, 1),
      ("😀😀😀", "😀😀", 4, 2),
    ]
    for (previous, current, location, length) in cases {
      let edit = try XCTUnwrap(
        MarkdownTextEdit.inferred(previousText: previous, currentText: current))
      XCTAssertEqual(edit.replacedRange, NSRange(location: location, length: length))
    }
  }

  func testLongAttributedDocumentKeepsUTF16RangesThroughSuccessiveEdits() throws {
    let section = String(repeating: "# 一篇很长的文章\n这段测试包含🍎、汉字以及英文。hello!\r\n", count: 2_352)
    let document = NSMutableAttributedString(string: section + "😀" + section + "😆" + section)
    let units = section.utf16.count
    let changes: [(NSRange, String)] = [
      (NSRange(location: 0, length: 0), "开头"),
      (NSRange(location: units + 2, length: 2), "😌"),
      (NSRange(location: units * 2 + 4, length: 2), ""),
      (NSRange(location: units * 3 + 4, length: 0), "结尾"),
    ]
    for (range, replacement) in changes {
      let previous = document.string
      document.replaceCharacters(in: range, with: replacement)
      let edit = try XCTUnwrap(
        MarkdownTextEdit.inferred(previousText: previous, currentText: document.string))
      XCTAssertEqual(edit.replacedRange, range)
      let rebuilt = (edit.previousText as NSString).replacingCharacters(
        in: edit.replacedRange, with: replacement)
      XCTAssertTrue(rebuilt.utf16.elementsEqual(document.string.utf16))
    }
  }
}
