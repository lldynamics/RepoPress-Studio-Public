import XCTest
import os

@testable import PublishingMarkdownCore

final class MarkdownFindReplaceServiceTests: XCTestCase {
  func testWholeWordMatchesSharedNASCorpus() throws {
    struct Example: Decodable {
      let text, query, replacement, expected: String
      let caseSensitive, regex: Bool?
      let count: Int
    }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Fixtures/markdown-whole-word.json")
    let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: url))
    XCTAssertFalse(examples.isEmpty)
    let service = MarkdownFindReplaceService()
    for example in examples {
      let options = MarkdownFindOptions(
        caseSensitive: example.caseSensitive ?? true, wholeWord: true,
        usesRegularExpression: example.regex ?? false)
      let matches = try service.matches(in: example.text, query: example.query, options: options)
      XCTAssertEqual(matches.count, example.count, example.text)
      let change = try service.replaceAll(
        in: example.text, query: example.query, replacement: example.replacement, options: options)
      XCTAssertEqual(change.replacementCount, example.count, example.text)
      XCTAssertEqual(change.text, example.expected, example.text)
    }
  }

  func testZeroWidthReplacementSkipsSelectionBoundaryAndIgnoresAnEmptyEdit() throws {
    let service = MarkdownFindReplaceService()
    let options = MarkdownFindOptions(usesRegularExpression: true)
    let acrossSelection = try service.replaceCurrentOrNext(
      in: "ab b", query: "(?=b)", replacement: "X",
      selectedRange: NSRange(location: 0, length: 1), options: options)
    XCTAssertEqual(acrossSelection.text, "ab Xb")
    XCTAssertEqual(acrossSelection.selectedRange, NSRange(location: 3, length: 1))
    XCTAssertEqual(acrossSelection.replacementCount, 1)

    let cursor = NSRange(location: 1, length: 0)
    let emptyEdit = try service.replaceCurrentOrNext(
      in: "ab b", query: "(?=b)", replacement: "", selectedRange: cursor, options: options)
    XCTAssertEqual(emptyEdit.text, "ab b")
    XCTAssertEqual(emptyEdit.selectedRange, cursor)
    XCTAssertEqual(emptyEdit.replacementCount, 0)
    XCTAssertNil(emptyEdit.edit)
  }

  func testFindNextWrapsToBeginning() throws {
    let service = MarkdownFindReplaceService()
    let result = try XCTUnwrap(
      service.findNext(
        in: "alpha beta alpha",
        query: "alpha",
        selectedRange: NSRange(location: 12, length: 5)
      )
    )

    XCTAssertEqual(result.range, NSRange(location: 0, length: 5))
    XCTAssertTrue(result.didWrap)
  }

  func testReplaceCurrentSelectionWhenItMatchesQuery() {
    let service = MarkdownFindReplaceService()
    let mutation = service.replaceCurrentOrNext(
      in: "title draft body",
      query: "draft",
      replacement: "published",
      selectedRange: NSRange(location: 6, length: 5)
    )

    XCTAssertEqual(mutation.text, "title published body")
    XCTAssertEqual(mutation.selectedRange, NSRange(location: 6, length: 9))
    XCTAssertEqual(mutation.replacementCount, 1)
  }

  func testReplaceFindsNextWhenSelectionDoesNotMatch() {
    let service = MarkdownFindReplaceService()
    let mutation = service.replaceCurrentOrNext(
      in: "first TODO second TODO",
      query: "TODO",
      replacement: "done",
      selectedRange: NSRange(location: 0, length: 5)
    )

    XCTAssertEqual(mutation.text, "first done second TODO")
    XCTAssertEqual(mutation.selectedRange, NSRange(location: 6, length: 4))
    XCTAssertEqual(mutation.replacementCount, 1)
  }

  func testReplaceAllCanBeCaseSensitive() {
    let service = MarkdownFindReplaceService()
    let mutation = service.replaceAll(
      in: "SEO seo Seo",
      query: "seo",
      replacement: "search",
      caseSensitive: true
    )

    XCTAssertEqual(mutation.text, "SEO search Seo")
    XCTAssertEqual(mutation.replacementCount, 1)
  }

  func testFindReportsCurrentMatchAndTotalInBothDirections() throws {
    let service = MarkdownFindReplaceService()
    let next = try XCTUnwrap(
      service.find(
        in: "one two one",
        query: "one",
        selectedRange: NSRange(location: 0, length: 3),
        direction: .next
      )
    )
    XCTAssertEqual(next.range, NSRange(location: 8, length: 3))
    XCTAssertEqual(next.currentNumber, 2)
    XCTAssertEqual(next.total, 2)
    XCTAssertFalse(next.didWrap)

    let previous = try XCTUnwrap(
      service.find(
        in: "one two one",
        query: "one",
        selectedRange: NSRange(location: 0, length: 3),
        direction: .previous
      )
    )
    XCTAssertEqual(previous.range, NSRange(location: 8, length: 3))
    XCTAssertEqual(previous.currentNumber, 2)
    XCTAssertTrue(previous.didWrap)
  }

  func testWholeWordDoesNotMatchInsideAnotherWord() throws {
    let service = MarkdownFindReplaceService()
    let ranges = try service.matches(
      in: "cat scatter cat_1 cat",
      query: "cat",
      options: MarkdownFindOptions(wholeWord: true)
    )

    XCTAssertEqual(
      ranges,
      [
        NSRange(location: 0, length: 3),
        NSRange(location: 18, length: 3),
      ])
  }

  func testRegularExpressionCanReplaceCaptureGroups() throws {
    let service = MarkdownFindReplaceService()
    let mutation = try service.replaceAll(
      in: "2025-07 2026-08",
      query: #"(\d{4})-(\d{2})"#,
      replacement: "$2/$1",
      options: MarkdownFindOptions(usesRegularExpression: true)
    )

    XCTAssertEqual(mutation.text, "07/2025 08/2026")
    XCTAssertEqual(mutation.replacementCount, 2)
    XCTAssertEqual(
      mutation.edit,
      MarkdownSmartEdit(
        replacedRange: NSRange(location: 0, length: 15),
        replacement: "07/2025 08/2026",
        selectedRange: NSRange(location: 0, length: 0)
      )
    )
  }

  func testInvalidRegularExpressionReturnsSpecificError() {
    let service = MarkdownFindReplaceService()

    XCTAssertThrowsError(
      try service.matches(
        in: "content",
        query: "(",
        options: MarkdownFindOptions(usesRegularExpression: true)
      )
    ) { error in
      guard case MarkdownFindReplaceError.invalidRegularExpression = error else {
        return XCTFail("Expected invalid regular expression error, got \(error)")
      }
    }
  }

  func testMatchesHonorsCancellationBeforeScanning() {
    let service = MarkdownFindReplaceService()

    XCTAssertThrowsError(
      try service.matches(
        in: String(repeating: "content ", count: 10_000),
        query: "content",
        shouldCancel: { true }
      )
    ) { error in
      XCTAssertTrue(error is CancellationError)
    }
  }

  func testMatchesHonorsCancellationWhileEnumeratingResults() {
    let service = MarkdownFindReplaceService()
    let cancellation = MarkdownFindCancellationCounter(cancelAfter: 4)

    XCTAssertThrowsError(
      try service.matches(
        in: String(repeating: "content ", count: 10_000),
        query: "content",
        shouldCancel: cancellation.shouldCancel
      )
    ) { error in
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(cancellation.checkCount, 4)
  }

  func testPositionIsZeroCurrentUntilAMatchIsSelected() throws {
    let service = MarkdownFindReplaceService()
    let position = try service.position(
      in: "draft draft",
      query: "draft",
      selectedRange: NSRange(location: 0, length: 0)
    )

    XCTAssertNil(position.currentNumber)
    XCTAssertEqual(position.total, 2)
  }

  func testReplaceAllPreservingSelectionMapsCaretAndComputesMinimalDiff() throws {
    let service = MarkdownFindReplaceService()
    let text = "首段固定。\n第一处 draft 内容，光标在此之后 | 第二处 draft 结尾。\n末段固定。"
    let ns = text as NSString
    let caretLocation = ns.range(of: "|").location

    let mutation = try service.replaceAll(
      in: text,
      query: "draft",
      replacement: "published",
      options: MarkdownFindOptions(),
      preservingSelection: NSRange(location: caretLocation, length: 0)
    )
    let edit = try XCTUnwrap(mutation.edit)
    let applied = ns.replacingCharacters(in: edit.replacedRange, with: edit.replacement)
    XCTAssertEqual(applied, mutation.text)
    XCTAssertGreaterThan(edit.replacedRange.location, 0)
    XCTAssertLessThan(NSMaxRange(edit.replacedRange), ns.length)

    let expectedCaret = (mutation.text as NSString).range(of: "|").location
    XCTAssertEqual(mutation.selectedRange, NSRange(location: expectedCaret, length: 0))
    XCTAssertEqual(edit.selectedRange, NSRange(location: expectedCaret, length: 0))

    // Enclosing multi-character selection adjusts selection length; overlapping match collapses after replacement.
    let enclosingRange = ns.range(of: "第一处 draft 内容")
    let enclosingMutation = try service.replaceAll(
      in: text,
      query: "draft",
      replacement: "published",
      options: MarkdownFindOptions(),
      preservingSelection: enclosingRange
    )
    XCTAssertEqual(
      enclosingMutation.selectedRange,
      NSRange(location: enclosingRange.location, length: ("第一处 published 内容" as NSString).length)
    )

    let firstMatchRange = ns.range(of: "draft")
    let overlappingRange = NSRange(location: firstMatchRange.location + 2, length: 5)
    let overlappingMutation = try service.replaceAll(
      in: text,
      query: "draft",
      replacement: "published",
      options: MarkdownFindOptions(),
      preservingSelection: overlappingRange
    )
    XCTAssertEqual(
      overlappingMutation.selectedRange,
      NSRange(location: firstMatchRange.location + ("published" as NSString).length, length: 0)
    )

    // No-match fallback preserves clamped selection.
    let unchanged = try service.replaceAll(
      in: "hello",
      query: "missing",
      replacement: "x",
      options: MarkdownFindOptions(),
      preservingSelection: NSRange(location: 3, length: 0)
    )
    XCTAssertEqual(unchanged.replacementCount, 0)
    XCTAssertEqual(unchanged.selectedRange, NSRange(location: 3, length: 0))
  }

  func testReplaceCurrentOrNextWithEOFRegexTerminatesCleanlyWithoutInfiniteLoop() throws {
    let service = MarkdownFindReplaceService()
    let regexOptions = MarkdownFindOptions(usesRegularExpression: true)

    let atEnd = try service.replaceCurrentOrNext(
      in: "abc",
      query: "$",
      replacement: "!",
      selectedRange: NSRange(location: 3, length: 0),
      options: regexOptions
    )
    XCTAssertEqual(atEnd.replacementCount, 0)
    XCTAssertEqual(atEnd.text, "abc")
    XCTAssertEqual(atEnd.selectedRange, NSRange(location: 3, length: 0))

    var text = "abc"
    var selection = NSRange(location: 0, length: 0)
    var totalReplacements = 0
    for _ in 0..<5 {
      let step = try service.replaceCurrentOrNext(
        in: text,
        query: "$",
        replacement: "!",
        selectedRange: selection,
        options: regexOptions
      )
      if step.replacementCount == 0 {
        break
      }
      totalReplacements += step.replacementCount
      text = step.text
      selection = step.selectedRange
    }
    XCTAssertEqual(totalReplacements, 1)
    XCTAssertEqual(text, "abc!")
    XCTAssertEqual(selection, NSRange(location: 3, length: 1))

    let emptyStep1 = try service.replaceCurrentOrNext(
      in: "abc",
      query: "$",
      replacement: "",
      selectedRange: NSRange(location: 0, length: 0),
      options: regexOptions
    )
    XCTAssertEqual(emptyStep1.replacementCount, 1)
    XCTAssertEqual(emptyStep1.selectedRange, NSRange(location: 3, length: 0))

    let emptyStep2 = try service.replaceCurrentOrNext(
      in: emptyStep1.text,
      query: "$",
      replacement: "",
      selectedRange: emptyStep1.selectedRange,
      options: regexOptions
    )
    XCTAssertEqual(emptyStep2.replacementCount, 0)
  }

  func testEmojiSurrogateNSRangeSafetyAndTagBoundaryMatching() throws {
    let service = MarkdownFindReplaceService()
    let source = "🙂 alpha 🙂 beta 🙂"
    let matches = try service.matches(in: source, query: "🙂")
    XCTAssertEqual(
      matches,
      [
        NSRange(location: 0, length: 2),
        NSRange(location: 9, length: 2),
        NSRange(location: 17, length: 2),
      ]
    )

    let midSurrogateFind = try XCTUnwrap(
      service.find(
        in: source,
        query: "🙂",
        selectedRange: NSRange(location: 1, length: 0),
        direction: .next
      )
    )
    XCTAssertEqual(midSurrogateFind.range, NSRange(location: 9, length: 2))

    let mutation = try service.replaceAll(
      in: source,
      query: "🙂",
      replacement: "🚀",
      options: MarkdownFindOptions(),
      preservingSelection: NSRange(location: 99, length: 5)
    )
    XCTAssertEqual(mutation.text, "🚀 alpha 🚀 beta 🚀")
    XCTAssertEqual(mutation.replacementCount, 3)
    XCTAssertEqual(
      mutation.selectedRange,
      NSRange(location: (mutation.text as NSString).length, length: 0)
    )
    XCTAssertNotNil(Range(mutation.selectedRange, in: mutation.text))

    let html = "<thead><tr><th>cell</th></tr></thead><track src='a.vtt'>"
    let thMatches = try service.matches(
      in: html,
      query: "th",
      options: MarkdownFindOptions(wholeWord: true)
    )
    XCTAssertEqual(thMatches.count, 2)
    let trMatches = try service.matches(
      in: html,
      query: "tr",
      options: MarkdownFindOptions(wholeWord: true)
    )
    XCTAssertEqual(trMatches.count, 2)
  }

  func testCatastrophicBacktrackingRegexAbortsPromptlyOnCancellationAndTimeout() throws {
    let adversarialText = String(repeating: "a", count: 40) + "!"
    let regexOptions = MarkdownFindOptions(usesRegularExpression: true)
    let cancelCounter = MarkdownFindCancellationCounter(cancelAfter: 3)
    let cancelService = MarkdownFindReplaceService(maximumRegexMatchDuration: .seconds(5))

    XCTAssertThrowsError(
      try cancelService.matches(
        in: adversarialText,
        query: "(a+)+b",
        options: regexOptions,
        shouldCancel: { cancelCounter.shouldCancel() }
      )
    ) { error in
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertGreaterThanOrEqual(cancelCounter.checkCount, 3)

    let timeoutService = MarkdownFindReplaceService(maximumRegexMatchDuration: .milliseconds(35))
    let start = ContinuousClock.now
    XCTAssertThrowsError(
      try timeoutService.matches(
        in: adversarialText,
        query: "(a+)+b",
        options: regexOptions
      )
    ) { error in
      guard case MarkdownFindReplaceError.invalidRegularExpression = error else {
        return XCTFail("Expected timeout invalidRegularExpression error, got \(error)")
      }
    }
    XCTAssertLessThan(start.duration(to: .now), .seconds(2))
  }
}

private final class MarkdownFindCancellationCounter: Sendable {
  private let cancelAfter: Int
  private let count = OSAllocatedUnfairLock(initialState: 0)

  init(cancelAfter: Int) {
    self.cancelAfter = cancelAfter
  }

  var checkCount: Int {
    count.withLock { $0 }
  }

  func shouldCancel() -> Bool {
    count.withLock { current in
      current += 1
      return current >= cancelAfter
    }
  }
}
