import XCTest

@testable import PublishingMarkdownCore

final class MarkdownTreeSitterEngineTests: XCTestCase {
  func testFirstAndIncrementalParsesReadPastUTF16ChunkBoundary() throws {
    // Put the 1,024-unit read boundary inside each sequence. Query the engine
    // directly so the fallback highlighter cannot conceal a truncated tree.
    for sequence in ["😀", "\r\n", "e\u{301}"] {
      let engine = try MarkdownTreeSitterEngine()
      let suffix = sequence + "\n\n# Tail\n\n**bold**\n"
      for (revision, first) in ["a", "b"].enumerated() {
        let markdown = first + String(repeating: "a", count: 1_022) + suffix
        let source = markdown as NSString
        let captures = try engine.highlights(
          in: markdown,
          source: source,
          range: NSRange(location: 0, length: source.length),
          revision: UInt64(revision),
          edit: nil
        )
        let context = "sequence=\(sequence.debugDescription), revision=\(revision)"
        XCTAssertEqual(
          captures.filter { $0.name == "text.title" }.map { $0.range },
          [source.range(of: "Tail")],
          context
        )
        XCTAssertEqual(
          captures.filter { $0.name == "text.strong" }.map { $0.range },
          [source.range(of: "**bold**")],
          context
        )
      }
      XCTAssertEqual(engine.initialParseCount, 1)
      XCTAssertEqual(engine.incrementalParseCount, 1)
    }
  }
}
