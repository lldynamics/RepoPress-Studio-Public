import PublishingMarkdownCore
import XCTest

final class MarkdownWordDiffServiceTests: XCTestCase {
  func testWordDiffPreservesExactReconstructionForMixedCJKAndEnglishMarkdown() {
    let before = "这个 `render()` 实现**非常复杂**，而且 slow path 难以维护。"
    let after = "这个 `render()` 实现**更加简洁**，且 fast path 易于维护与测试。"

    let summary = MarkdownWordDiffService.compare(before: before, after: after)
    XCTAssertTrue(summary.hasChanges)
    XCTAssertGreaterThan(summary.removedTokenCount, 0)
    XCTAssertGreaterThan(summary.addedTokenCount, 0)

    let reconstructedBefore = summary.segments
      .filter { $0.kind != .added }
      .map(\.text)
      .joined()
    let reconstructedAfter = summary.segments
      .filter { $0.kind != .removed }
      .map(\.text)
      .joined()

    XCTAssertEqual(reconstructedBefore, before)
    XCTAssertEqual(reconstructedAfter, after)
    XCTAssertTrue(summary.segments.contains { $0.kind == .removed && $0.text.contains("非常复杂") })
    XCTAssertTrue(summary.segments.contains { $0.kind == .added && $0.text.contains("更加简洁") })
    XCTAssertTrue(summary.segments.contains { $0.kind == .removed && $0.text.contains("slow") })
    XCTAssertTrue(summary.segments.contains { $0.kind == .added && $0.text.contains("fast") })
  }

  func testUnchangedAndEmptyInputsProduceCleanSummary() {
    let empty = MarkdownWordDiffService.compare(before: "", after: "")
    XCTAssertFalse(empty.hasChanges)
    XCTAssertTrue(empty.segments.isEmpty)

    let identical = MarkdownWordDiffService.compare(before: "保持不变的段落", after: "保持不变的段落")
    XCTAssertFalse(identical.hasChanges)
    XCTAssertEqual(
      identical.segments, [MarkdownWordDiffSegment(id: 0, kind: .unchanged, text: "保持不变的段落")])
  }

  func testLargeMultiParagraphSelectionFallsBackToLineChunkedWordDiffSafely() {
    let paragraphA = (0..<120).map { "段落\($0)：原始说明文字 with `code_\($0)`。" }.joined(separator: "\n")
    let paragraphB = (0..<120).map { index in
      index == 60
        ? "段落\(index)：精简后的清晰表述 with `updated_\(index)`。"
        : "段落\(index)：原始说明文字 with `code_\(index)`。"
    }.joined(separator: "\n")

    let summary = MarkdownWordDiffService.compare(before: paragraphA, after: paragraphB)
    XCTAssertTrue(summary.hasChanges)

    let reconstructedBefore = summary.segments
      .filter { $0.kind != .added }
      .map(\.text)
      .joined()
    let reconstructedAfter = summary.segments
      .filter { $0.kind != .removed }
      .map(\.text)
      .joined()

    XCTAssertEqual(reconstructedBefore, paragraphA)
    XCTAssertEqual(reconstructedAfter, paragraphB)
    XCTAssertTrue(summary.segments.contains { $0.kind == .added && $0.text.contains("updated_60") })
  }
}
