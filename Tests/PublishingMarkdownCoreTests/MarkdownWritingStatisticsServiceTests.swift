import XCTest
@testable import PublishingMarkdownCore

final class MarkdownWritingStatisticsServiceTests: XCTestCase {
  func testContinuousChineseTextCountsEveryIdeograph() {
    let statistics = MarkdownWritingStatisticsService.statistics(
      in: "从这里开始写作，连续中文不应只算一个词。"
    )

    XCTAssertEqual(statistics.hanCharacterCount, 18)
    XCTAssertEqual(statistics.wordCount, 0)
    XCTAssertEqual(statistics.writingUnitCount, 18)
    XCTAssertEqual(statistics.estimatedReadingMinutes, 1)
  }

  func testBasicCJKBlockAndOutlyingIdeographsMatchUnicodeProperties() {
    let block = (0x4E00...0x9FFF).compactMap(UnicodeScalar.init)
    XCTAssertEqual(block.count, 20_992)
    XCTAssertTrue(block.allSatisfy { $0.properties.isIdeographic })
    let boundaries = "\u{4DFF}\u{A000}\u{3007}\u{3400}\u{F900}\u{20000}"
    let text = String(String.UnicodeScalarView(block)) + boundaries
    let expected = text.unicodeScalars.filter { $0.properties.isIdeographic }.count
    let counts = MarkdownWritingStatisticsService.statistics(in: text)
    XCTAssertEqual(counts.hanCharacterCount, expected)
    let append = MarkdownWritingStatisticsService.savedBodyChange(from: text, to: text + "界")
    XCTAssertEqual(append.addedWritingUnits, 1)
    XCTAssertEqual(append.removedWritingUnits, 0)
    XCTAssertEqual(append.currentWritingUnits, counts.writingUnitCount + 1)
  }

  func testLatinTextCountsWordsInsteadOfCharacters() {
    let text = Array(repeating: "markdown", count: 500).joined(separator: " ")
    let statistics = MarkdownWritingStatisticsService.statistics(in: text)

    XCTAssertEqual(statistics.hanCharacterCount, 0)
    XCTAssertEqual(statistics.wordCount, 500)
    XCTAssertEqual(statistics.writingUnitCount, 500)
    XCTAssertEqual(statistics.estimatedReadingMinutes, 2)
  }

  func testEveryASCIIScalarKeepsTheUnicodeWordBoundariesInBothCounters() {
    for value in UInt8(0)...127 {
      let scalar = UnicodeScalar(value)
      let text = "a\(scalar)b字"
      let words = CharacterSet.alphanumerics.contains(scalar) ? 1 : 2
      let counts = MarkdownWritingStatisticsService.statistics(in: text)
      XCTAssertEqual(counts.wordCount, words, "ASCII \(value)")
      XCTAssertEqual(counts.hanCharacterCount, 1)
      let saved = MarkdownWritingStatisticsService.savedBodyChange(from: "", to: text)
      XCTAssertEqual(saved.currentWritingUnits, words + 1)
      XCTAssertEqual(saved.addedWritingUnits, words + 1)
      XCTAssertEqual(saved.removedWritingUnits, 0)
    }
  }

  func testMixedTextCombinesChineseCharactersAndOtherLanguageWords() {
    let statistics = MarkdownWritingStatisticsService.statistics(
      in: "用 SwiftUI 构建 300 个页面"
    )

    XCTAssertEqual(statistics.hanCharacterCount, 6)
    XCTAssertEqual(statistics.wordCount, 2)
    XCTAssertEqual(statistics.writingUnitCount, 8)
    XCTAssertEqual(statistics.estimatedReadingMinutes, 1)
  }

  func testMarkdownPunctuationDoesNotInflateWritingUnits() {
    let statistics = MarkdownWritingStatisticsService.statistics(
      in: "## 标题\n\n**hello**, [world](https://example.com)."
    )

    XCTAssertEqual(statistics.hanCharacterCount, 2)
    XCTAssertEqual(statistics.wordCount, 5)
    XCTAssertEqual(statistics.writingUnitCount, 7)
  }

  func testReadingTimeUsesIndependentChineseAndLatinRates() {
    let chinese = String(repeating: "字", count: 501)
    let latin = Array(repeating: "word", count: 251).joined(separator: " ")

    XCTAssertEqual(
      MarkdownWritingStatisticsService.statistics(in: chinese).estimatedReadingMinutes,
      2
    )
    XCTAssertEqual(
      MarkdownWritingStatisticsService.statistics(in: latin).estimatedReadingMinutes,
      2
    )
  }

  func testEmptyTextHasNoReadingTime() {
    XCTAssertEqual(
      MarkdownWritingStatisticsService.statistics(in: "").estimatedReadingMinutes,
      0
    )
  }

  func testSavedBodyChangeRecordsRealAdditionsAndDeletions() {
    let addition = MarkdownWritingStatisticsService.savedBodyChange(from: "你好", to: "你好世界")
    XCTAssertEqual(addition.addedWritingUnits, 2)
    XCTAssertEqual(addition.removedWritingUnits, 0)
    XCTAssertEqual(addition.netWritingUnits, 2)
    let deletion = MarkdownWritingStatisticsService.savedBodyChange(from: "你好世界", to: "你好")
    XCTAssertEqual(deletion.addedWritingUnits, 0)
    XCTAssertEqual(deletion.removedWritingUnits, 2)
  }

  func testSameLengthReplacementHasBothInsertionsAndDeletions() {
    let change = MarkdownWritingStatisticsService.savedBodyChange(from: "你好", to: "再见")
    XCTAssertEqual(change.netWritingUnits, 0)
    XCTAssertEqual(change.addedWritingUnits, 2)
    XCTAssertEqual(change.removedWritingUnits, 2)
  }

  func testDiffUnitCountMatchesCanonicalMultilingualStatistics() {
    let text = "中文 hello e\u{301} 123 русский — test"
    let change = MarkdownWritingStatisticsService.savedBodyChange(from: "", to: text)
    XCTAssertEqual(
      change.currentWritingUnits,
      MarkdownWritingStatisticsService.statistics(in: text).writingUnitCount)
    XCTAssertEqual(change.addedWritingUnits, change.currentWritingUnits)
    XCTAssertEqual(change.removedWritingUnits, 0)
  }

  func testOversizedDisjointRewriteLeavesGrossCountsUnknownEvenAtZeroNet() {
    let change = MarkdownWritingStatisticsService.savedBodyChange(
      from: String(repeating: "old ", count: 3_000), to: String(repeating: "new ", count: 3_000))
    XCTAssertEqual(change.netWritingUnits, 0)
    XCTAssertNil(change.addedWritingUnits)
    XCTAssertNil(change.removedWritingUnits)
  }

  func testDiffTokenBudgetPreservesCountsAtBothBoundaries() {
    let original = String(repeating: "中", count: 24_999)
    let limit = original + " e\u{301}"
    let longer = limit + " 新"
    let exact = MarkdownWritingStatisticsService.savedBodyChange(from: original, to: limit)
    XCTAssertEqual(exact.addedWritingUnits, 1)
    for (old, new) in [(limit, longer), (longer, limit)] {
      let result = MarkdownWritingStatisticsService.savedBodyChange(from: old, to: new)
      XCTAssertEqual(
        result.currentWritingUnits,
        MarkdownWritingStatisticsService.statistics(in: new).writingUnitCount)
      XCTAssertEqual(result.netWritingUnits, old == limit ? 1 : -1)
      XCTAssertNil(result.addedWritingUnits)
      XCTAssertNil(result.removedWritingUnits)
    }
  }

  func testLargeCommonPrefixDoesNotPreventARecordedSmallAppend() {
    let original = String(repeating: "中", count: 10_000)
    let change = MarkdownWritingStatisticsService.savedBodyChange(
      from: original, to: original + "新增")
    XCTAssertEqual(change.addedWritingUnits, 2)
    XCTAssertEqual(change.removedWritingUnits, 0)
  }
}
