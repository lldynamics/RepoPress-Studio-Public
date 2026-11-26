import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownLiveBlockPlanServiceTests: XCTestCase {
  func testFindsMermaidWithUnicodeAndCRLFAndReturnsInnerSource() {
    let markdown = "标题🙂" + "\r\n```mermaid\r\ngraph TD\r\n A-->B\r\n```\r\n"
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)

    XCTAssertEqual(blocks.count, 1)
    XCTAssertEqual(blocks.first?.kind, .mermaid)
    XCTAssertEqual(blocks.first?.source, "graph TD\r\n A-->B\r\n")
    XCTAssertEqual(
      blocks.first?.range,
      (markdown as NSString).range(of: "```mermaid\r\ngraph TD\r\n A-->B\r\n```\r\n")
    )
  }

  func testRejectsMismatchedAndUnclosedMermaidFences() {
    let markdown = "```mermaid\na-->b\n~~~\n```mermaid\nc-->d"
    XCTAssertTrue(MarkdownLiveBlockPlanService.blocks(in: markdown).isEmpty)
  }

  func testRejectsIndentedAndTabbedMermaidFenceAndProtectsUnclosedComment() {
    let markdown = "    ```mermaid\na-->b\n```\n<!--\n| a | b |\n|---|---|\n"
    XCTAssertTrue(MarkdownLiveBlockPlanService.blocks(in: markdown).isEmpty)
  }

  func testExcludesRawHTMLBlockAndUnclosedShortcodeBody() {
    let markdown = "<pre>\n| a | b |\n|---|---|\n| c | d |\n</pre>\n{{< custom >}}\nbody\n"
    XCTAssertTrue(MarkdownLiveBlockPlanService.blocks(in: markdown).isEmpty)
  }

  func testRawHTMLContainingMermaidRemainsLiteral() {
    let markdown = "<pre>\n```mermaid\ngraph TD\n```\n</pre>\n"
    XCTAssertTrue(MarkdownLiveBlockPlanService.blocks(in: markdown).isEmpty)
  }

  func testCapsManyClosedMermaidBlocks() {
    let markdown = String(
      repeating: "```mermaid\ngraph TD\na-->b\n```\n", count: 100)
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)
    XCTAssertEqual(blocks.count, 80)
    XCTAssertTrue(blocks.allSatisfy { $0.kind == .mermaid })
  }

  func testHeaderAndSeparatorWithoutBodyIsStillATable() {
    let markdown = "| A | B |\n|---|---|\n"
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)
    XCTAssertEqual(blocks.map(\.kind), [.table])
  }

  func testMultibacktickCodeSpanKeepsPipesInsideTheCell() {
    let markdown = "| A | B |\n|---|---|\n| ```a|b``` | value |\n"
    XCTAssertEqual(MarkdownLiveBlockPlanService.blocks(in: markdown).map(\.kind), [.table])
  }

  func testExcludesFencedCodeCommentsAndIndentedTables() {
    let markdown = """
      <!--
      | a | b |
      |---|---|
      | c | d |
      -->
      ```text
      | a | b |
      |---|---|
      | c | d |
      ```
          | a | b |
          |---|---|
          | c | d |
      """
    XCTAssertTrue(MarkdownLiveBlockPlanService.blocks(in: markdown).isEmpty)
  }

  func testFindsTableWithEscapedPipeAndCodeSpan() {
    let markdown = "| Name | Value |\n| --- | :---: |\n| `a|b` | escaped \\| pipe |\n"
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)

    XCTAssertEqual(blocks.map(\.kind), [.table])
    XCTAssertEqual(blocks.first?.source, markdown)
  }

  func testPriorityKeepsFormulaInsideTableAndShortcodeOutOfPlan() {
    let markdown = """
      {{< callout >}}
      $$
      x^2
      $$
      {{< /callout >}}

      | Formula | Value |
      | --- | --- |
      | $$x$$ | body |
      """
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)

    XCTAssertEqual(blocks.map(\.kind), [.shortcode, .table])
  }

  func testDisplayMathUsesFormulaSourceAndInlineMathIsIgnored() {
    let markdown = "inline $x$\n\n\\[\n\\frac{a}{b}\n\\]\n"
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)

    XCTAssertEqual(blocks.map(\.kind), [.math])
    XCTAssertEqual(blocks.first?.source, "\\frac{a}{b}")
  }
}
