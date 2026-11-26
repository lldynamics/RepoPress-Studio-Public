import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownInlineAIContextServiceTests: XCTestCase {
  private let service = MarkdownInlineAIContextService()

  func testContextIsCursorScopedAndBoundedByUTF16Length() {
    let markdown = "前文\n你好世界\n最后一行"
    let cursor = ("前文\n你好世界\n最后" as NSString).length

    XCTAssertEqual(
      service.context(in: markdown, cursorUTF16Location: cursor, maximumUTF16Length: 5),
      "世界\n最后"
    )
    XCTAssertNil(service.context(in: markdown, cursorUTF16Location: 0))
    XCTAssertNil(service.context(in: markdown, cursorUTF16Location: -1))
  }

  func testNormalizedContinuationRemovesOnlyOuterNewlinesAndCapsLength() {
    XCTAssertEqual(
      service.normalizedContinuation("\n  下一句。\n\n", maximumUTF16Length: 4),
      "  下一"
    )
    XCTAssertNil(service.normalizedContinuation("\n  \n"))
  }

  func testCursorWindowBoundsBothSidesWithoutSplittingComposedCharacters() {
    let markdown = "开头😀前e\u{301}后结尾"
    let cursor = ("开头😀前" as NSString).length
    let window = service.window(
      in: markdown, cursorUTF16Location: cursor,
      maximumPrefixUTF16Length: 2, maximumSuffixUTF16Length: 3
    )
    XCTAssertEqual(window?.textBeforeCursor, "前")
    XCTAssertEqual(window?.textAfterCursor, "e\u{301}后")
    XCTAssertEqual(window?.sourceRange, NSRange(location: cursor - 1, length: 4))
    XCTAssertEqual(
      service.window(in: markdown, cursorUTF16Location: cursor, maximumSuffixUTF16Length: 1)?
        .textAfterCursor,
      ""
    )
    let insideSequence = service.window(in: markdown, cursorUTF16Location: cursor + 1)
    XCTAssertEqual(insideSequence?.textBeforeCursor, "开头😀前")
    XCTAssertEqual(insideSequence?.textAfterCursor, "e\u{301}后结尾")
    XCTAssertEqual(insideSequence?.sourceRange, NSRange(location: 0, length: markdown.utf16.count))
  }

  func testCursorWindowHandlesUnboundedSuffixAndInvalidCursor() {
    XCTAssertEqual(
      service.window(in: "前后", cursorUTF16Location: 1, maximumSuffixUTF16Length: Int.max)?
        .textAfterCursor,
      "后"
    )
    XCTAssertEqual(
      service.window(in: "前后", cursorUTF16Location: 1, maximumSuffixUTF16Length: Int.min)?
        .textAfterCursor,
      ""
    )
    XCTAssertNil(service.window(in: "前后", cursorUTF16Location: -1))
    XCTAssertNil(service.window(in: "前后", cursorUTF16Location: 3))
    XCTAssertNil(service.window(in: " 前后", cursorUTF16Location: 1))
  }

  func testContextNeverReturnsPartialComposedCharacters() {
    let markdown = "前😀后"
    let cursorAfterEmoji = ("前😀" as NSString).length

    XCTAssertEqual(
      service.context(
        in: markdown,
        cursorUTF16Location: cursorAfterEmoji,
        maximumUTF16Length: 2
      ),
      "😀"
    )
    XCTAssertNil(
      service.context(
        in: markdown,
        cursorUTF16Location: cursorAfterEmoji,
        maximumUTF16Length: 1
      )
    )
    XCTAssertEqual(
      service.context(in: markdown, cursorUTF16Location: 2),
      "前"
    )
  }

  func testNormalizedContinuationTruncatesAtComposedCharacterBoundary() {
    XCTAssertEqual(
      service.normalizedContinuation("a😀b", maximumUTF16Length: 2),
      "a"
    )
    XCTAssertEqual(
      service.normalizedContinuation("a😀b", maximumUTF16Length: 3),
      "a😀"
    )
    XCTAssertEqual(
      service.normalizedContinuation("e\u{301}x", maximumUTF16Length: 2),
      "e\u{301}"
    )
    XCTAssertNil(service.normalizedContinuation("😀", maximumUTF16Length: 1))
  }
}
