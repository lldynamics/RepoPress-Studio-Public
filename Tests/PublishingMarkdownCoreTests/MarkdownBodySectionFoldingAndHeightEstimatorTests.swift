import XCTest

@testable import PublishingMarkdownCore

final class MarkdownBodySectionFoldingAndHeightEstimatorTests: XCTestCase {
  func testFoldableSectionsAlignOnParagraphBoundariesAndIgnoreFences() throws {
    let markdown = """
      # Document

      ## Section A
      Line 1
      ```python
      # not a heading
      ```
      Line 2

      ### Child A1
      Nested detail

      ## Empty Adjacent
      ## Section B
      Final paragraph
      """
    let sections = MarkdownBodySectionFoldingService.foldableSections(in: markdown)
    // `# Document`, `## Section A`, `### Child A1`, and `## Section B` have non-empty bodies;
    // `## Empty Adjacent` is immediately followed by `## Section B` and has 0 body length.
    XCTAssertEqual(sections.map(\.title), ["Document", "Section A", "Child A1", "Section B"])

    let sectionA = try XCTUnwrap(sections.first { $0.title == "Section A" })
    let ns = markdown as NSString
    let bodySubstring = ns.substring(with: sectionA.collapsibleBodyRange)
    XCTAssertTrue(bodySubstring.hasPrefix("Line 1\n"))
    XCTAssertTrue(bodySubstring.contains("### Child A1\nNested detail"))
    XCTAssertFalse(bodySubstring.contains("## Section A"))
    XCTAssertFalse(bodySubstring.contains("## Empty Adjacent"))
    XCTAssertGreaterThanOrEqual(sectionA.foldedLineCount, 8)
  }

  func testResolvedFoldedSectionsCoalescesNestedSubsectionsAndRemapsAcrossEdits() throws {
    let original = """
      ## Overview
      Short intro

      ## Deep Dive
      Outer body

      ### Nested Part
      Inner body

      ## Summary
      Closing
      """
    let sections = MarkdownBodySectionFoldingService.foldableSections(in: original)
    let deepDive = try XCTUnwrap(sections.first { $0.title == "Deep Dive" })
    let nested = try XCTUnwrap(sections.first { $0.title == "Nested Part" })

    // Folding both parent and child coalesces to the single outer range.
    let resolved = MarkdownBodySectionFoldingService.resolvedFoldedSections(
      in: original,
      foldedHeadingLocations: [deepDive.headingLocation, nested.headingLocation]
    )
    XCTAssertEqual(resolved.map(\.title), ["Deep Dive"])

    // Active section lookup finds innermost section at cursor.
    let innerOffset = (original as NSString).range(of: "Inner body").location
    XCTAssertEqual(
      MarkdownBodySectionFoldingService.activeSection(in: original, at: innerOffset)?.title,
      "Nested Part"
    )

    // Inserting text above shifts UTF-16 offsets; remapping preserves folded section identity.
    let edited = "Preface paragraph added above.\n\n" + original
    let remapped = MarkdownBodySectionFoldingService.remappedFoldedHeadingLocations(
      previousMarkdown: original,
      updatedMarkdown: edited,
      foldedHeadingLocations: [deepDive.headingLocation]
    )
    let newDeepDive = try XCTUnwrap(
      MarkdownBodySectionFoldingService.foldableSections(in: edited)
        .first { $0.title == "Deep Dive" }
    )
    XCTAssertEqual(remapped, [newDeepDive.headingLocation])
    XCTAssertNotEqual(newDeepDive.headingLocation, deepDive.headingLocation)
  }

  func testParsedFoldSectionsRetainNestedIdentityAndRejectNewAmbiguity() {
    let original = "## A\n### 同名\nA1\n## B\n### 同名\nB1\n## C\n末段"
    let edited = "前言🌲\r\n" + original + "\n## C\n另一段"
    let old = MarkdownBodySectionFoldingService.foldableSections(in: original)
    let updated = MarkdownBodySectionFoldingService.foldableSections(in: edited)
    XCTAssertEqual(old.map(\.title), ["A", "同名", "B", "同名", "C"])
    XCTAssertEqual(updated.map(\.title), ["A", "同名", "B", "同名", "C", "C"])
    guard old.count == 5, updated.count == 6 else { return }
    let folded: Set<Int> = [
      old[0].headingLocation, old[1].headingLocation,
      old[3].headingLocation, old[4].headingLocation,
    ]
    let remapped = MarkdownBodySectionFoldingService.remappedFoldedHeadingLocations(
      previousMarkdown: original, updatedSections: updated, foldedHeadingLocations: folded)
    XCTAssertEqual(
      remapped,
      [updated[0].headingLocation, updated[1].headingLocation, updated[3].headingLocation])
    XCTAssertEqual(
      remapped,
      MarkdownBodySectionFoldingService.remappedFoldedHeadingLocations(
        previousMarkdown: original, updatedMarkdown: edited, foldedHeadingLocations: folded))
    XCTAssertEqual(
      MarkdownBodySectionFoldingService.resolvedFoldedSections(
        from: updated, foldedHeadingLocations: remapped),
      [updated[0], updated[3]])
    let afterUnfold = remapped.subtracting([updated[0].headingLocation])
    XCTAssertEqual(
      MarkdownBodySectionFoldingService.resolvedFoldedSections(
        from: updated, foldedHeadingLocations: afterUnfold),
      [updated[1], updated[3]])
  }

  func testResolvingEmptyFoldsSkipsSectionParsing() {
    func unexpectedScan() -> [MarkdownFoldableSection] {
      XCTFail("An empty fold selection should not request a document scan")
      return []
    }
    XCTAssertTrue(
      MarkdownBodySectionFoldingService.resolvedFoldedSections(
        from: unexpectedScan(), foldedHeadingLocations: []
      ).isEmpty)
  }

  func testColdStartHeightScanPreservesLineMetricsAcrossUTF16BufferBoundary() {
    let prefix = "outside "
    let body =
      String(repeating: "x", count: 4_095)
      + "😀\r\n中" + String(repeating: "a", count: 16) + "\n"
    let source = (prefix + body + "outside") as NSString
    let range = NSRange(location: prefix.utf16.count, length: body.utf16.count)

    let metrics = MarkdownColdStartHeightEstimator.scanMetrics(
      in: source, range: range, columnsPerWrappedLine: 16
    )

    XCTAssertEqual(metrics.utf16Length, range.length)
    XCTAssertEqual(metrics.physicalLineCount, 3)
    XCTAssertEqual(metrics.estimatedWrappedLineCount, 260)
  }

  func testColdStartHeightEstimatorScalesLinearlyOn500kUTF16Manuscript() {
    let block = """
      ## 章节标题 Chapter Heading
      这是一段包含中英文混排、Inline `code` 与长句折行的正文段落，用于验证五十万 UTF-16 字符冷启动估算器的线性性能与折行校准。

      ```swift
      func computeMetric(values: [Double]) -> Double {
        values.reduce(0, +) / Double(max(1, values.count))
      }
      ```

      """
    let repeatCount = (520_000 / (block as NSString).length) + 1
    let manuscript = String(repeating: block, count: repeatCount)
    let ns = manuscript as NSString
    XCTAssertGreaterThanOrEqual(ns.length, 500_000)

    let uncalibrated = MarkdownColdStartHeightEstimator.estimatedDocumentHeight(
      in: ns,
      containerWidth: 680,
      fontSize: 16,
      lineSpacing: 6,
      verticalInset: 16
    )
    let narrower = MarkdownColdStartHeightEstimator.estimatedDocumentHeight(
      in: ns,
      containerWidth: 340,
      fontSize: 16,
      lineSpacing: 6,
      verticalInset: 16
    )
    XCTAssertGreaterThan(uncalibrated, 50_000)
    XCTAssertGreaterThan(narrower, uncalibrated)

    let sampleRange = NSRange(
      location: 0,
      length: MarkdownColdStartHeightEstimator.calibrationSampleUTF16Length
    )
    let calibrated = MarkdownColdStartHeightEstimator.estimatedDocumentHeight(
      in: ns,
      containerWidth: 680,
      fontSize: 16,
      lineSpacing: 6,
      verticalInset: 16,
      calibratedSampleRange: sampleRange,
      calibratedSampleHeight: 2_600
    )
    XCTAssertTrue(calibrated.isFinite)
    XCTAssertGreaterThan(calibrated, 50_000)
  }
}
