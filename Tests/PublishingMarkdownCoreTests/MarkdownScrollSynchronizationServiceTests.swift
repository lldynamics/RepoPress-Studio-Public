import XCTest

@testable import PublishingMarkdownCore

final class MarkdownScrollSynchronizationServiceTests: XCTestCase {
  func testProgressUsesScrollableLengthRatherThanFullContentLength() {
    let service = MarkdownScrollSynchronizationService()

    XCTAssertEqual(
      service.progress(contentOffset: 400, viewportLength: 200, contentLength: 1_000),
      0.5,
      accuracy: 0.000_1
    )
  }

  func testContentOffsetRoundTripsProgress() {
    let service = MarkdownScrollSynchronizationService()
    let offset = service.contentOffset(
      progress: 0.625,
      viewportLength: 300,
      contentLength: 1_500
    )

    XCTAssertEqual(offset, 750, accuracy: 0.000_1)
    XCTAssertEqual(
      service.progress(contentOffset: offset, viewportLength: 300, contentLength: 1_500),
      0.625,
      accuracy: 0.000_1
    )
  }

  func testValuesAreClampedAndNonScrollableContentStaysAtTop() {
    let service = MarkdownScrollSynchronizationService()

    XCTAssertEqual(
      service.contentOffset(progress: -1, viewportLength: 200, contentLength: 1_000), 0)
    XCTAssertEqual(
      service.contentOffset(progress: 2, viewportLength: 200, contentLength: 1_000), 800)
    XCTAssertEqual(service.progress(contentOffset: 50, viewportLength: 500, contentLength: 200), 0)
    XCTAssertEqual(
      service.progress(contentOffset: .infinity, viewportLength: 200, contentLength: 1_000), 0)
  }

  func testDocumentIndexExtractsHeadingsOutsideFences() {
    let markdown = """
      # Title

      Intro paragraph.

      ```python
      # comment inside backtick fence
      ## fake heading
      ```

      ## Chapter One

      ~~~bash
      ### tilde comment
      ~~~

      ### Subsection 1.1
      Tail line
      """
    let index = MarkdownScrollDocumentIndex(markdown: markdown)
    XCTAssertEqual(
      index.headings,
      [
        MarkdownScrollHeadingAnchor(line: 1, level: 1),
        MarkdownScrollHeadingAnchor(line: 10, level: 2),
        MarkdownScrollHeadingAnchor(line: 16, level: 3),
      ]
    )
    XCTAssertEqual(index.totalLines, 17)
  }

  func testMapPeerScrollPiecewiseInterpolatesAcrossUnequalSections() {
    var primaryLines = ["# Intro"]
    primaryLines.append(contentsOf: Array(repeating: "Expanded prose line.", count: 38))
    primaryLines.append("## Architecture")
    primaryLines.append(contentsOf: Array(repeating: "Short summary.", count: 10))
    let primaryMarkdown = primaryLines.joined(separator: "\n")

    var secondaryLines = ["# Intro"]
    secondaryLines.append(contentsOf: Array(repeating: "Brief intro.", count: 8))
    secondaryLines.append("## Architecture")
    secondaryLines.append(
      contentsOf: Array(repeating: "Detailed bilingual explanation.", count: 50))
    let secondaryMarkdown = secondaryLines.joined(separator: "\n")

    let primaryIndex = MarkdownScrollDocumentIndex(markdown: primaryMarkdown)
    let secondaryIndex = MarkdownScrollDocumentIndex(markdown: secondaryMarkdown)
    let service = MarkdownScrollSynchronizationService()

    // Primary's `## Architecture` is at line 40 (~80% of 50 lines), whereas Secondary's
    // `## Architecture` is at line 10 (~15% of 60 lines). Anchor mapping aligns headings!
    let mappedAtHeading = service.mapPeerScroll(
      sourcePositionLine: 40,
      sourceProgress: 0.78,
      sourceIndex: primaryIndex,
      targetIndex: secondaryIndex
    )
    XCTAssertEqual(mappedAtHeading.sourceLine, 10)
    XCTAssertLessThan(mappedAtHeading.progress, 0.25)

    // Halfway through Primary's first section (line 20 of 1...40) maps halfway through
    // Secondary's first section (line ~5-6 of 1...10).
    let mappedMidFirstSection = service.mapPeerScroll(
      sourcePositionLine: 20,
      sourceProgress: 0.40,
      sourceIndex: primaryIndex,
      targetIndex: secondaryIndex
    )
    XCTAssertEqual(mappedMidFirstSection.sourceLine, 5)
  }

  func testMapPeerScrollPreservesBoundariesAndFallsBackWithoutHeadings() {
    let service = MarkdownScrollSynchronizationService()
    let plainSource = MarkdownScrollDocumentIndex(markdown: "a\nb\nc\nd\ne")
    let plainTarget = MarkdownScrollDocumentIndex(markdown: "1\n2\n3\n4\n5\n6\n7\n8\n9\n10")

    let top = service.mapPeerScroll(
      sourcePositionLine: 1,
      sourceProgress: 0,
      sourceIndex: plainSource,
      targetIndex: plainTarget
    )
    XCTAssertNil(top.sourceLine)
    XCTAssertEqual(top.progress, 0)

    let bottom = service.mapPeerScroll(
      sourcePositionLine: 5,
      sourceProgress: 1,
      sourceIndex: plainSource,
      targetIndex: plainTarget
    )
    XCTAssertNil(bottom.sourceLine)
    XCTAssertEqual(bottom.progress, 1)

    let middle = service.mapPeerScroll(
      sourcePositionLine: 3,
      sourceProgress: 0.5,
      sourceIndex: plainSource,
      targetIndex: plainTarget
    )
    XCTAssertNil(middle.sourceLine)
    XCTAssertEqual(middle.progress, 0.5, accuracy: 0.000_1)
  }
}
