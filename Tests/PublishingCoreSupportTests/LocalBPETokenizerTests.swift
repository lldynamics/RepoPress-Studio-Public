import Foundation
import XCTest
@testable import PublishingCoreSupport

final class LocalBPETokenizerTests: XCTestCase {
  func testCl100kOfficialVectors() {
    let tokenizer = LocalBPETokenizer(encoding: .cl100kBase)
    XCTAssertTrue(tokenizer.isExact)
    XCTAssertEqual(tokenizer.encode("hello world"), [15_339, 1_917])
    XCTAssertEqual(
      tokenizer.encode("你好，世界"),
      [57_668, 53_901, 3_922, 3_574, 244, 98_220]
    )
    XCTAssertEqual(tokenizer.tokenCount("👋🌍"), 6)
  }

  func testO200kOfficialVectors() {
    let tokenizer = LocalBPETokenizer(encoding: .o200kBase)
    XCTAssertTrue(tokenizer.isExact)
    XCTAssertEqual(tokenizer.encode("hello world"), [24_912, 2_375])
    XCTAssertEqual(tokenizer.encode("你好，世界"), [177_519, 979, 28_428])
    XCTAssertEqual(tokenizer.encode("👋🌍"), [28_823, 233, 64_364, 235])
  }

  func testMissingResourceUsesConservativeByteUpperBound() {
    let missingURL = URL(fileURLWithPath: "/private/tmp/repopress-missing-tokenizer.tiktoken")
    let tokenizer = LocalBPETokenizer(encoding: .cl100kBase, resourceURL: missingURL)
    let text = "hello 世界 👋"
    XCTAssertFalse(tokenizer.isExact)
    XCTAssertEqual(tokenizer.tokenCount(text), text.utf8.count)
    XCTAssertEqual(tokenizer.precision, .conservativeFallback)
  }

  func testUnknownModelDoesNotGuessAnEncoding() {
    XCTAssertNil(LocalBPETokenizer.encoding(forModel: "codex-default"))
    let tokenizer = LocalBPETokenizer(model: "vendor-private-model")
    XCTAssertNil(tokenizer.encoding)
    XCTAssertFalse(tokenizer.isExact)
    XCTAssertEqual(tokenizer.tokenCount("hello"), 5)
  }

  func testLongRepetitiveTextUsesHeapMergeWithinBound() {
    let tokenizer = LocalBPETokenizer(encoding: .o200kBase)
    let text = String(repeating: "中文内容与重复段落。", count: 4_000)
    measure {
      XCTAssertGreaterThan(tokenizer.tokenCount(text), 0)
    }
  }

  func testSingleTokenFastPathMatchesMixedEnglishChineseCodeAndNoWhitespace() {
    let tokenizer = LocalBPETokenizer(encoding: .o200kBase)
    let cl100k = LocalBPETokenizer(encoding: .cl100kBase)
    let samples = [
      "function parseDocument(input: string) { return input.trim(); }",
      "在 Swift 6 中通过 vDSP_mmul 提升向量检索吞吐量，保留 100% 精度。",
      "supercalifragilisticexpialidocious_and_extremely_long_identifier_without_spaces_1234567890",
      "a b c d e f g h i j k l m n o p q r s t u v w x y z",
    ]
    for sample in samples {
      XCTAssertEqual(tokenizer.encode(sample).count, tokenizer.tokenCount(sample))
      XCTAssertEqual(cl100k.encode(sample).count, cl100k.tokenCount(sample))
      XCTAssertGreaterThan(tokenizer.tokenCount(sample), 0)
    }
  }
}
