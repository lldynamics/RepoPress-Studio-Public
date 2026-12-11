import XCTest

@testable import PublishingWorkbenchCore

final class MarkdownOutlineServiceTests: XCTestCase {
  func testLiteralTrailingHashesRemainInOutlineTitles() {
    let outline = MarkdownOutlineService().outline(
      in: "# C#\r\n## C# ###\r\n### Topic###\r\n", scansPublicRisk: false)
    XCTAssertEqual(outline.map(\.title), ["C#", "C#", "Topic###"])
  }

  func testMovingAndDuplicatingAtEOFKeepCRLFAndUTF16Selection() throws {
    let service = MarkdownOutlineService()
    let source = "## A\r\n😀\r\n## B\r\n尾"
    let outline = service.outline(in: source, scansPublicRisk: false)
    let move = try XCTUnwrap(
      service.moveSectionEdit(in: source, item: outline[0], direction: .down))
    let moved = applying(move, to: source)
    XCTAssertEqual(moved, "## B\r\n尾\r\n\r\n## A\r\n😀\r\n")
    XCTAssertEqual(move.selectedRange.location, (moved as NSString).range(of: "## A").location)
    let copy = try XCTUnwrap(service.duplicateSectionEdit(in: source, item: outline[1]))
    XCTAssertEqual(applying(copy, to: source), source + "\r\n\r\n## B\r\n尾")
  }

  func testParsesH1ThroughH3Headings() {
    let outline = MarkdownOutlineService().outline(
      in: """
        # Title

        ## Plan
        Body

        ### Detail
        More

        #### Ignored
        """
    )

    XCTAssertEqual(outline.map(\.level), [1, 2, 3])
    XCTAssertEqual(outline.map(\.title), ["Title", "Plan", "Detail"])
  }

  func testIgnoresMarkdownHeadingsInsideBacktickAndTildeFences() {
    let outline = MarkdownOutlineService().outline(
      in: """
        # Actual

        ```swift
        ## Backtick heading
        ```

        ~~~markdown
        ### Tilde heading
        ~~~

        ## Also actual
        """
    )

    XCTAssertEqual(outline.map(\.title), ["Actual", "Also actual"])
  }

  func testUnclosedFenceHidesMarkdownAndHTMLHeadingsFromOutline() {
    let outline = MarkdownOutlineService().outline(
      in: """
        ```html
        ## Markdown heading
        <h2>HTML heading</h2>
        """
    )

    XCTAssertTrue(outline.isEmpty)
  }

  func testSectionRangesJumpToHeadingStarts() throws {
    let markdown = """
      Intro

      ## First
      Alpha

      ## Second
      Beta
      """

    let outline = MarkdownOutlineService().outline(in: markdown)
    let first = try XCTUnwrap(outline.first)
    let second = try XCTUnwrap(outline.last)

    XCTAssertEqual((markdown as NSString).substring(with: first.headingRange), "## First")
    XCTAssertEqual((markdown as NSString).substring(with: second.headingRange), "## Second")
    XCTAssertTrue((markdown as NSString).substring(with: first.sectionRange).contains("Alpha"))
    XCTAssertFalse((markdown as NSString).substring(with: first.sectionRange).contains("Beta"))
  }

  func testMarksSectionsWithPublicRiskIssues() throws {
    let outline = MarkdownOutlineService().outline(
      in: """
        ## Safe
        Public content.

        ## Risky
        api_key = "abcdefghijklmnopqrstuvwxyz"
        """
    )

    let safe = try XCTUnwrap(outline.first)
    let risky = try XCTUnwrap(outline.last)

    XCTAssertTrue(safe.publicRiskSummary.isClear)
    XCTAssertEqual(risky.publicRiskSummary.errorCount, 1)
  }

  func testParsesHTMLHeadingsWhenMarkdownHeadingsAreAbsent() {
    let outline = MarkdownOutlineService().outline(
      in: """
        <article><h1 class="hero">HTML Title</h1><p>Intro</p><H2>Plan <em>now</em></H2><h3 data-level="3">Detail</h3></article>
        """
    )

    XCTAssertEqual(outline.map(\.level), [1, 2, 3])
    XCTAssertEqual(outline.map(\.title), ["HTML Title", "Plan now", "Detail"])
    XCTAssertEqual(outline.map(\.headingLength), [32, 26, 30])
  }

  func testHTMLFallbackUsesChapterTitleForEmptyHeading() throws {
    let markdown = "<div><h2><span></span></h2></div>"
    let item = try XCTUnwrap(MarkdownOutlineService().outline(in: markdown).first)

    XCTAssertEqual(item.level, 2)
    XCTAssertEqual(item.title, "章节")
    XCTAssertEqual(item.headingLocation, 5)
    XCTAssertEqual(item.sectionRange, item.headingRange)
    XCTAssertTrue(item.publicRiskSummary.isClear)
  }

  func testParentSectionRangeIncludesChildHeadingsButStopsAtNextParent() throws {
    let markdown = """
      ## Parent
      Intro

      ### Child
      Details

      ## Next
      Ending
      """

    let outline = MarkdownOutlineService().outline(in: markdown)
    let parent = try XCTUnwrap(outline.first)
    let parentMarkdown = (markdown as NSString).substring(with: parent.sectionRange)

    XCTAssertTrue(parentMarkdown.contains("### Child"))
    XCTAssertTrue(parentMarkdown.contains("Details"))
    XCTAssertFalse(parentMarkdown.contains("## Next"))
  }

  func testMovesParentSectionWithItsChildrenAndKeepsIntroInPlace() throws {
    let markdown = """
      Intro

      ## Alpha
      A

      ### Alpha Child
      A1

      ## Beta
      B
      """
    let service = MarkdownOutlineService()
    let alpha = try XCTUnwrap(service.outline(in: markdown).first)
    let edit = try XCTUnwrap(
      service.moveSectionEdit(in: markdown, item: alpha, direction: .down)
    )

    let updated = applying(edit, to: markdown)

    XCTAssertTrue(updated.hasPrefix("Intro\n\n## Beta\nB\n\n## Alpha"))
    XCTAssertTrue(updated.contains("### Alpha Child\nA1"))
    XCTAssertLessThan(
      try XCTUnwrap(updated.range(of: "## Beta")?.lowerBound),
      try XCTUnwrap(updated.range(of: "## Alpha")?.lowerBound)
    )
  }

  func testSectionEditPreservesFenceAndUTF16HeadingLocations() throws {
    let markdown = """
      ## 😀 First
      ```swift
      ## Inside fence
      ```

      ## 第二
      Body
      """
    let service = MarkdownOutlineService()
    let outline = service.outline(in: markdown)
    XCTAssertEqual(outline.map(\.title), ["😀 First", "第二"])

    let first = try XCTUnwrap(outline.first)
    let edit = try XCTUnwrap(service.duplicateSectionEdit(in: markdown, item: first))
    let updated = applying(edit, to: markdown)

    XCTAssertEqual(updated.components(separatedBy: "## Inside fence").count - 1, 2)
    XCTAssertEqual(updated.components(separatedBy: "```swift").count - 1, 2)
    XCTAssertEqual(updated.components(separatedBy: "```").count - 1, 4)
    XCTAssertEqual(
      MarkdownOutlineService().outline(in: updated).map(\.title), ["😀 First", "😀 First", "第二"])
  }

  func testMovesChildOnlyWithinItsParentSection() throws {
    let markdown = """
      ## Parent

      ### First
      One

      ### Second
      Two

      ## Other Parent

      ### Other Child
      Three
      """
    let service = MarkdownOutlineService()
    let outline = service.outline(in: markdown)
    let first = try XCTUnwrap(outline.first { $0.title == "First" })
    let second = try XCTUnwrap(outline.first { $0.title == "Second" })

    XCTAssertTrue(service.canMoveSection(first, direction: .down, in: markdown))
    XCTAssertFalse(service.canMoveSection(second, direction: .down, in: markdown))

    let edit = try XCTUnwrap(
      service.moveSectionEdit(in: markdown, item: first, direction: .down)
    )
    let updated = applying(edit, to: markdown)

    XCTAssertLessThan(
      try XCTUnwrap(updated.range(of: "### Second")?.lowerBound),
      try XCTUnwrap(updated.range(of: "### First")?.lowerBound)
    )
    XCTAssertLessThan(
      try XCTUnwrap(updated.range(of: "### First")?.lowerBound),
      try XCTUnwrap(updated.range(of: "## Other Parent")?.lowerBound)
    )
  }

  func testDuplicatesAndDeletesWholeParentSection() throws {
    let markdown = """
      ## Parent
      Body

      ### Child
      Details

      ## Next
      Ending
      """
    let service = MarkdownOutlineService()
    let parent = try XCTUnwrap(service.outline(in: markdown).first)

    let duplicated = applying(
      try XCTUnwrap(service.duplicateSectionEdit(in: markdown, item: parent)),
      to: markdown
    )
    XCTAssertEqual(duplicated.components(separatedBy: "## Parent").count - 1, 2)
    XCTAssertEqual(duplicated.components(separatedBy: "### Child").count - 1, 2)

    let deleted = applying(
      try XCTUnwrap(service.deleteSectionEdit(in: markdown, item: parent)),
      to: markdown
    )
    XCTAssertFalse(deleted.contains("## Parent"))
    XCTAssertFalse(deleted.contains("### Child"))
    XCTAssertTrue(deleted.contains("## Next\nEnding"))
  }

  func testBuildsDeterministicAnchorLinksIncludingDuplicateHeadings() throws {
    let markdown = """
      ## Hello, *World*!
      First

      ## Hello, *World*!
      Second

      ## Hello World-1
      Reserved suffix

      ## Hello, *World*!
      Third duplicate

      ## 中文 标题
      Third

      ## [Docs](https://example.com)
      Fourth
      """
    let service = MarkdownOutlineService()
    let outline = service.outline(in: markdown)

    XCTAssertEqual(service.anchorLink(for: outline[0], in: markdown), "#hello-world")
    XCTAssertEqual(service.anchorLink(for: outline[1], in: markdown), "#hello-world-1")
    XCTAssertEqual(service.anchorLink(for: outline[2], in: markdown), "#hello-world-1-1")
    XCTAssertEqual(service.anchorLink(for: outline[3], in: markdown), "#hello-world-2")
    XCTAssertEqual(service.anchorLink(for: outline[4], in: markdown), "#中文-标题")
    XCTAssertEqual(service.anchorLink(for: outline[5], in: markdown), "#docs")
  }

  private func applying(_ edit: MarkdownSmartEdit, to markdown: String) -> String {
    (markdown as NSString).replacingCharacters(in: edit.replacedRange, with: edit.replacement)
  }
}

final class MarkdownOutlineReorderingTests: XCTestCase {
  func testReordersWholeSiblingSectionIncludingDescendants() throws {
    let markdown = """
      # Root

      ## Alpha 😀
      Alpha body

      ### Alpha child
      Child body

      ## Beta
      Beta body
      """
    let service = MarkdownOutlineService()
    let items = service.outline(in: markdown)
    let alpha = try XCTUnwrap(items.first { $0.title == "Alpha 😀" })
    let beta = try XCTUnwrap(items.first { $0.title == "Beta" })

    let edit = try XCTUnwrap(
      service.reorderSectionEdit(in: markdown, item: alpha, target: beta, placement: .after)
    )

    XCTAssertEqual(
      applying(edit, to: markdown),
      "# Root\n\n## Beta\nBeta body\n\n## Alpha 😀\nAlpha body\n\n### Alpha child\nChild body\n\n"
    )
  }

  func testReordersSiblingsWithCRLFAndAddsOnlyRequiredFinalSeparator() throws {
    let markdown = "## Alpha\r\n😀 body\r\n\r\n### Child\r\nChild body\r\n## Beta\r\nBeta body"
    let service = MarkdownOutlineService()
    let items = service.outline(in: markdown)
    let alpha = try XCTUnwrap(items.first { $0.title == "Alpha" })
    let beta = try XCTUnwrap(items.first { $0.title == "Beta" })

    let edit = try XCTUnwrap(
      service.reorderSectionEdit(in: markdown, item: beta, target: alpha, placement: .before)
    )

    XCTAssertEqual(
      applying(edit, to: markdown),
      "## Beta\r\nBeta body\r\n\r\n## Alpha\r\n😀 body\r\n\r\n### Child\r\nChild body\r\n"
    )
  }

  func testRejectsSameItemCrossParentAndStaleItems() throws {
    let markdown = """
      ## Parent

      ### Child
      Child body

      ## Other
      Other body

      ### Other child
      Other child body
      """
    let service = MarkdownOutlineService()
    let items = service.outline(in: markdown)
    let parent = try XCTUnwrap(items.first { $0.title == "Parent" })
    let child = try XCTUnwrap(items.first { $0.title == "Child" })
    let other = try XCTUnwrap(items.first { $0.title == "Other" })
    let otherChild = try XCTUnwrap(items.first { $0.title == "Other child" })
    let stale = MarkdownOutlineItem(
      level: other.level,
      title: "Changed title",
      headingLocation: other.headingLocation,
      headingLength: other.headingLength,
      sectionLocation: other.sectionLocation,
      sectionLength: other.sectionLength,
      publicRiskSummary: other.publicRiskSummary
    )

    XCTAssertNil(
      service.reorderSectionEdit(in: markdown, item: parent, target: parent, placement: .after)
    )
    XCTAssertNil(
      service.reorderSectionEdit(in: markdown, item: child, target: other, placement: .before)
    )
    XCTAssertNil(
      service.reorderSectionEdit(in: markdown, item: parent, target: otherChild, placement: .after)
    )
    XCTAssertNil(
      service.reorderSectionEdit(in: markdown, item: stale, target: other, placement: .after)
    )
  }

  func testPromotesAndDemotesSubtreeIncludingH4DescendantsWhileIgnoringCodeFences() throws {
    let markdown = """
      # Top Title

      ## Section Alpha
      Intro

      ```python
      # comment inside fence must remain untouched
      ## another comment
      ```

      ### Child Beta
      Body

      #### Deep Gamma
      Leaf

      ## Section Omega
      Tail
      """
    let service = MarkdownOutlineService()
    let items = service.outline(in: markdown, scansPublicRisk: false)
    let top = try XCTUnwrap(items.first { $0.title == "Top Title" })
    let alpha = try XCTUnwrap(items.first { $0.title == "Section Alpha" })

    // H1 cannot be promoted further.
    XCTAssertFalse(service.canAdjustSubtreeLevel(top, direction: .promote, in: markdown))
    XCTAssertNil(service.adjustSubtreeLevelEdit(in: markdown, item: top, direction: .promote))

    // Promote H2 subtree -> H1 + H2 + H3 while keeping `# comment` inside fence intact!
    XCTAssertTrue(service.canAdjustSubtreeLevel(alpha, direction: .promote, in: markdown))
    let promoteEdit = try XCTUnwrap(
      service.adjustSubtreeLevelEdit(in: markdown, item: alpha, direction: .promote)
    )
    let promoted = applying(promoteEdit, to: markdown)
    XCTAssertTrue(promoted.contains("# Section Alpha\n"))
    XCTAssertTrue(promoted.contains("## Child Beta\n"))
    XCTAssertTrue(promoted.contains("### Deep Gamma\n"))
    XCTAssertTrue(promoted.contains("# comment inside fence must remain untouched"))
    XCTAssertTrue(promoted.contains("\n## Section Omega\n"))

    // Demote H2 subtree -> H3 + H4 + H5, and block demote when a nested H6 would overflow.
    let demoteEdit = try XCTUnwrap(
      service.adjustSubtreeLevelEdit(in: markdown, item: alpha, direction: .demote)
    )
    let demoted = applying(demoteEdit, to: markdown)
    XCTAssertTrue(demoted.contains("### Section Alpha\n"))
    XCTAssertTrue(demoted.contains("#### Child Beta\n"))
    XCTAssertTrue(demoted.contains("##### Deep Gamma\n"))

    let withH6 = markdown.replacingOccurrences(of: "#### Deep Gamma", with: "###### Deep Gamma")
    let alphaWithH6 = try XCTUnwrap(
      service.outline(in: withH6, scansPublicRisk: false).first { $0.title == "Section Alpha" }
    )
    XCTAssertFalse(service.canAdjustSubtreeLevel(alphaWithH6, direction: .demote, in: withH6))
    XCTAssertNil(service.adjustSubtreeLevelEdit(in: withH6, item: alphaWithH6, direction: .demote))
  }

  private func applying(_ edit: MarkdownSmartEdit, to markdown: String) -> String {
    (markdown as NSString).replacingCharacters(in: edit.replacedRange, with: edit.replacement)
  }
}
