import XCTest

@testable import PublishingKnowledgeCore

final class KnowledgeChunkingTokenTests: XCTestCase {
  func testChunkTokenEstimateUsesLocalTokenizerInsteadOfCharacterRatio() throws {
    let section = KnowledgeExtractedSection(
      headingPath: "第一章",
      text: "hello world"
    )
    let chunks = KnowledgeChunkingService(maximumChunkCharacters: 320).chunks(
      documentID: UUID(),
      revisionID: UUID(),
      sections: [section]
    )
    let chunk = try XCTUnwrap(chunks.first)
    XCTAssertEqual(chunk.tokenEstimate, 2)
    XCTAssertNotEqual(
      chunk.tokenEstimate,
      max(1, Int(ceil(Double(chunk.content.count) / 3.0)))
    )
  }

  func testChunkingPreservesParagraphBoundariesWhileCountingLargeChineseText() {
    let section = KnowledgeExtractedSection(
      text: (0..<5).map { "段落 \($0)：" + String(repeating: "中文检索内容。", count: 50) }
        .joined(separator: "\n\n")
    )
    let chunks = KnowledgeChunkingService(maximumChunkCharacters: 420).chunks(
      documentID: UUID(),
      revisionID: UUID(),
      sections: [section]
    )
    XCTAssertGreaterThan(chunks.count, 1)
    XCTAssertTrue(chunks.allSatisfy { $0.tokenEstimate > 0 })
    XCTAssertTrue(
      chunks.allSatisfy { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) == $0.content }
    )
  }

  func testChunkingPreservesFencedCodeBlocksAcrossBlankLinesAndSplitsOnSentenceBoundaries() {
    let fencedCode = """
      ```swift
      func first() {
        print("a")
      }

      func second() {
        print("b")
      }
      ```
      """
    let codeChunks = KnowledgeChunkingService(maximumChunkCharacters: 320, overlapCharacters: 0)
      .chunks(
        documentID: UUID(),
        revisionID: UUID(),
        sections: [KnowledgeExtractedSection(text: fencedCode)]
      )
    XCTAssertEqual(codeChunks.count, 1)
    XCTAssertTrue(codeChunks[0].content.contains("func first()"))
    XCTAssertTrue(codeChunks[0].content.contains("func second()"))

    let sentences = (0..<20).map { "这是第\($0)句用于测试自然句界切分的中文示例内容。" }.joined()
    let proseChunks = KnowledgeChunkingService(maximumChunkCharacters: 320, overlapCharacters: 0)
      .chunks(
        documentID: UUID(),
        revisionID: UUID(),
        sections: [KnowledgeExtractedSection(text: sentences)]
      )
    XCTAssertGreaterThan(proseChunks.count, 1)
    XCTAssertTrue(proseChunks.allSatisfy { $0.content.count <= 320 })
    XCTAssertTrue(proseChunks[0].content.hasSuffix("。"))
  }
}
