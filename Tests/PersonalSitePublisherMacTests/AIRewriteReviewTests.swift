import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class AIRewriteReviewTests: XCTestCase {
  func testReportsChangedValuesByCategoryInSourceOrder() async {
    let review = AIRewriteReview(
      before: """
        🐳 2025 年 1 月 9 日，16GB，1,000 千克，-3.25℃，10%。
        [文档](https://a.example/v1) ![图](/img/1.jpg) `npm install`
        """,
      after: """
        ✨ 2026-12-13，16MB，900 千克，+3.25℃，15%。
        [文档](https://a.example/v2) ![图](/img/2.jpg) `npm update`
        """)
    let changes = await review.changes()
    XCTAssertEqual(
      changes,
      [
        .init(kind: .date, removed: ["2025 年 1 月 9 日"], added: ["2026-12-13"]),
        .init(
          kind: .quantity, removed: ["16GB", "1,000 千克", "-3.25℃", "10%"],
          added: ["16MB", "900 千克", "+3.25℃", "15%"]),
        .init(
          kind: .link, removed: ["https://a.example/v1"], added: ["https://a.example/v2"]),
        .init(kind: .image, removed: ["/img/1.jpg"], added: ["/img/2.jpg"]),
        .init(kind: .code, removed: ["`npm install`"], added: ["`npm update`"]),
      ])
  }

  func testIgnoresEditedProseCaptionsAndTitlesWhenValuesAreUnchanged() async {
    let review = AIRewriteReview(
      before: #"一共 3 台 [文档](https://a.example/path(a) "title") ![图](<a b.png>)"#,
      after: #"共有 3 台 [指南](https://a.example/path(a) "guide") ![图片](<a b.png>)"#)
    let changes = await review.changes()
    XCTAssertTrue(changes.isEmpty)
    let same = await AIRewriteReview(before: review.before, after: review.before).changes()
    XCTAssertTrue(same.isEmpty)
  }

  func testDoesNotReportNumbersOrLinksInsideCodeTwice() async {
    let code = "~~~sh\nopen https://example.com/v1\n~~~"
    let replacement = "```sh\nopen https://example.com/v2\n```"
    let review = AIRewriteReview(
      before: code + "\n`16GB`", after: replacement + "\n`32GB`")
    let changes = await review.changes()
    XCTAssertEqual(
      changes,
      [.init(kind: .code, removed: [code, "`16GB`"], added: [replacement, "`32GB`"])])
  }

  func testPreservesMovedRepeatedAndRemovedOccurrences() async {
    let swap = await AIRewriteReview(before: "甲 3 乙 8", after: "甲 8 乙 3").changes()
    XCTAssertEqual(swap, [.init(kind: .quantity, removed: ["3", "8"], added: ["8", "3"])])
    let fewer = await AIRewriteReview(before: "12 12 12", after: "12 12").changes()
    XCTAssertEqual(fewer, [.init(kind: .quantity, removed: ["12"], added: [])])
    let separated = await AIRewriteReview(before: "1、2、3、4、5", after: "1、8、3、9、5").changes()
    XCTAssertEqual(separated, [.init(kind: .quantity, removed: ["2", "4"], added: ["8", "9"])])
  }

  func testChecksValuesInsideLinkTextSeparatelyFromTheDestination() async {
    let review = AIRewriteReview(
      before: "[2025 年 16GB](/articles/v1)", after: "[2026 年 32GB](/articles/v1)")
    let changes = await review.changes()
    XCTAssertEqual(
      changes,
      [
        .init(kind: .date, removed: ["2025 年"], added: ["2026 年"]),
        .init(kind: .quantity, removed: ["16GB"], added: ["32GB"]),
      ])
  }

  func testStandaloneAndReferenceDestinations() async {
    let review = AIRewriteReview(
      before: "https://a.example/v1。\n[doc]: /old.md\n/img/a.jpg",
      after: "https://a.example/v2。\n[doc]: /new.md\n/img/new.jpg")
    let changes = await review.changes()
    XCTAssertEqual(
      changes,
      [
        .init(
          kind: .link, removed: ["https://a.example/v1", "/old.md"],
          added: ["https://a.example/v2", "/new.md"]),
        .init(kind: .image, removed: ["/img/a.jpg"], added: ["/img/new.jpg"]),
      ])
  }

  func testLargeChangeKeepsCompleteSpanWithoutSharedEnds() async {
    let content = Array(repeating: "3", count: 600)
    let review = AIRewriteReview(
      before: "1 2", after: "1 " + content.joined(separator: " ") + " 2")
    let changes = await review.changes()
    XCTAssertEqual(changes, [.init(kind: .quantity, removed: [], added: content)])
  }
}
