import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownChangedPathBehaviorTests: XCTestCase {
  func testOversizedImageLineDoesNotHideFollowingImageOrCorruptUTF16Coordinates() throws {
    let oversizedLine = String(repeating: "x", count: 65_537)
    let imageSource = "![封面🙂](assets/cover.png)"
    let markdown = oversizedLine + "\r\n" + imageSource
    let occurrences = MarkdownImageSource.occurrences(in: markdown)

    XCTAssertEqual(occurrences.count, 1)
    let occurrence = try XCTUnwrap(occurrences.first)
    XCTAssertEqual(occurrence.range, (markdown as NSString).range(of: imageSource))
    XCTAssertEqual(occurrence.image.reference, "assets/cover.png")
    XCTAssertEqual(occurrence.image.altText, "封面🙂")
    XCTAssertEqual((markdown as NSString).substring(with: occurrence.range), imageSource)
    XCTAssertNil(MarkdownImageSource.parse("![alt](" + oversizedLine + ")"))
  }

  func testImageParserBalancesNestedPathParenthesesAndEscapedTitleQuotes() throws {
    let source = #"![alt](assets/chart(v1).png "caption \"quoted\"")"#
    let image = try XCTUnwrap(MarkdownImageSource.parse(source))

    XCTAssertEqual(image.reference, "assets/chart(v1).png")
    XCTAssertEqual(image.title, "caption \"quoted\"")
    XCTAssertEqual(image.altText, "alt")
    XCTAssertEqual(MarkdownImageSource.parse(image.rendered()), image)
    XCTAssertNil(MarkdownImageSource.parse(#"![alt](assets/chart(v1.png)"#))
  }

  func testImageParserRejectsUnsupportedAlignmentAndEmptyUnsafeOrControlCharacterDestination() {
    let unsupportedAlignment =
      #"<p align="justify"><img src="cover.png" alt="cover" width="50%"></p>"#
    XCTAssertNil(MarkdownImageSource.parse(unsupportedAlignment))
    for source in [
      "![alt](<>)", "![alt](javascript:alert(1))", "![alt](data:image/png;base64,AAAA)",
      "![alt](safe\u{0001}image.png)",
    ] {
      XCTAssertNil(MarkdownImageSource.parse(source), source)
    }
  }

  func testEmptyAttachmentPlanCanIncrementallyBecomeAnImageAndHashesByItsItems() throws {
    let empty = MarkdownInlineAttachmentPlanService.plan(in: "")
    let manuallyEmpty = MarkdownInlineAttachmentPlan(items: [])
    XCTAssertEqual(empty, manuallyEmpty)
    XCTAssertEqual(Set([empty, manuallyEmpty]).count, 1)
    let markdown = "![new](new.png)"
    let updated = try XCTUnwrap(
      MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
        empty, previousMarkdown: "", currentMarkdown: markdown,
        replacedRange: NSRange(location: 0, length: 0)))

    XCTAssertEqual(updated, MarkdownInlineAttachmentPlanService.plan(in: markdown))
    XCTAssertEqual(updated.items.count, 1)
    XCTAssertEqual(updated.items.first?.kind, .image(reference: "new.png", altText: "new"))
    XCTAssertEqual(Set([updated, .init(items: updated.items)]).count, 1)
  }

  func testOrdinaryEditBeforeLiveTableShiftsBothAttachmentAndEmbeddedBlockRange() throws {
    let table = "| A | B |\n| --- | --- |\n| one | two |\n"
    let previous = "intro\n\n" + table
    let current = "intro extended\n\n" + table
    let block = try XCTUnwrap(MarkdownLiveBlockPlanService.blocks(in: previous).first)
    let previousPlan = MarkdownInlineAttachmentPlan(items: [
      .init(range: block.range, kind: .liveBlock(block))
    ])
    let updated = try XCTUnwrap(
      MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
        previousPlan, previousMarkdown: previous, currentMarkdown: current,
        replacedRange: (previous as NSString).range(of: "intro")))
    let expected = try XCTUnwrap(MarkdownLiveBlockPlanService.blocks(in: current).first)

    XCTAssertEqual(updated.items.count, 1)
    XCTAssertEqual(updated.items.first?.range, expected.range)
    XCTAssertEqual(updated.items.first?.kind, .liveBlock(expected))
    XCTAssertEqual(expected.source, block.source)
    XCTAssertEqual((current as NSString).substring(with: expected.range), table)
    XCTAssertEqual(previousPlan.items.first?.range, block.range)
  }

  func testInlineCodeChoosesMatchingDelimiterWithinTheParagraph() {
    let markdown = [
      "😀 ``outer ` inner`` then `next`.",
      #"\`escaped opener, then `real` and `ends with \`"#,
      "a `multiline\nspan`",
      "open `literal\r\n \t\r\nonly ` here",
      "open `before\n~~~\nliteral\n~~~\nafter`",
    ].joined(separator: "\n\n")
    let ranges = MarkdownCodeRangeScanner.scan(markdown).inlineRanges
    XCTAssertEqual(
      ranges.map { (markdown as NSString).substring(with: $0) },
      [
        "``outer ` inner``", "`next`", "`real`", #"`ends with \`"#, "`multiline\nspan`",
      ])
  }

  func testMultilineInlineCodeNumberIsIgnoredWhenItsLineAlsoContainsOrdinaryText() throws {
    let markdown = "😀 `code\n9、literal` outside\n1、first\n3、third"
    let numberRange = (markdown as NSString).range(of: "9")
    let protected = MarkdownCodeRangeScanner.scan(markdown).allRanges
    XCTAssertTrue(protected.contains { NSIntersectionRange($0, numberRange).length == 1 })
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
      .filter { $0.id.hasPrefix("ordered-list-sequence-") }

    XCTAssertEqual(diagnostics.count, 1)
    let diagnostic = try XCTUnwrap(diagnostics.first)
    XCTAssertEqual(diagnostic.range, (markdown as NSString).range(of: "3"))
    XCTAssertEqual(diagnostic.replacement, "2")
    let fix = try XCTUnwrap(MarkdownInlineDiagnosticService.quickFix(for: diagnostic, in: markdown))
    let fixed = (markdown as NSString).replacingCharacters(
      in: fix.replacedRange, with: fix.replacement)
    XCTAssertTrue(fixed.contains("9、literal` outside"))
    XCTAssertTrue(fixed.hasSuffix("2、third"))
  }

  func testFootnoteDefinitionCapturesUnicodeIdentifierWithoutMaskingMissingReference() {
    let markdown = "定义[^资料]\n缺失[^missing]\n[^资料]: 已定义的内容"
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
      .filter { $0.id.hasPrefix("missing-footnote-") }

    XCTAssertEqual(diagnostics.count, 1)
    XCTAssertEqual(diagnostics.first?.range, (markdown as NSString).range(of: "[^missing]"))
    XCTAssertTrue(diagnostics.first?.message.contains("missing") == true)
  }

  func testOneLineAndUnclosedRawHTMLProtectOnlyTheirOwnLiveBlockRegions() throws {
    let table = "| A | B |\n| --- | --- |\n| one | two |\n"
    let oneLineHTML = "<div>literal region</div>\n\n" + table
    let visible = MarkdownLiveBlockPlanService.blocks(in: oneLineHTML)
    XCTAssertEqual(visible.map(\.kind), [.table])
    XCTAssertEqual(visible.first?.range, (oneLineHTML as NSString).range(of: table))

    let unclosedHTML = "<section>\n" + table
    XCTAssertTrue(MarkdownLiveBlockPlanService.blocks(in: unclosedHTML).isEmpty)
    let closedHTML = unclosedHTML + "</section>\n\n" + table
    let following = MarkdownLiveBlockPlanService.blocks(in: closedHTML)
    XCTAssertEqual(following.map(\.kind), [.table])
    XCTAssertEqual(
      following.first?.range, (closedHTML as NSString).range(of: table, options: .backwards))
    XCTAssertEqual(try XCTUnwrap(following.first).source, table)
  }

  func testPairedCustomShortcodeBecomesOneLiveBlockWithoutConsumingFollowingText() throws {
    let shortcode = "{{< panel >}}\ncontent\n{{< /panel >}}"
    let markdown = shortcode + "\n\nordinary trailing text"
    let blocks = MarkdownLiveBlockPlanService.blocks(in: markdown)

    XCTAssertEqual(blocks.count, 1)
    let block = try XCTUnwrap(blocks.first)
    XCTAssertEqual(block.kind, .shortcode)
    XCTAssertEqual(block.source, shortcode)
    XCTAssertEqual(block.range, (markdown as NSString).range(of: shortcode))
    XCTAssertFalse(block.source.contains("ordinary trailing text"))
  }

  func testProjectionOrdersOverlappingLiveBlockKindsAndSourcesIndependentlyOfInputOrder() throws {
    let source = "same block"
    let range = NSRange(location: 0, length: (source as NSString).length)
    func attachment(_ kind: MarkdownLiveBlock.Kind, _ content: String)
      -> MarkdownTextPresentationAttachment
    {
      .init(sourceRange: range, kind: .liveBlock(.init(range: range, kind: kind, source: content)))
    }
    let mermaid = attachment(.mermaid, "graph TD")
    let table = attachment(.table, "table data")
    let alpha = attachment(.table, "alpha")
    let zulu = attachment(.table, "zulu")
    for (first, second, expected) in [(table, mermaid, mermaid), (zulu, alpha, alpha)] {
      for attachments in [[first, second], [second, first]] {
        let projection = MarkdownTextPresentationProjection(
          source: source, attachments: attachments)
        XCTAssertEqual(projection.acceptedAttachments, [expected])
        XCTAssertEqual(projection.rejectedAttachments.map(\.reason), [.overlapsAcceptedAttachment])
        XCTAssertEqual(projection.presentation, "\u{FFFC}")
        XCTAssertEqual(
          projection.sourceRange(forPresentationRange: NSRange(location: 0, length: 1)), range)
      }
    }
  }

  func testEmbeddedHTMLRemovesUnsupportedAlignmentWhileKeepingSafeAttributesAndText() throws {
    let markdown = #"<p align="justify" title="retained">readable text</p>"#
    let prepared = MarkdownEmbeddedHTMLService.prepare(markdown: markdown)
    let replacement = try XCTUnwrap(prepared.replacements.first)

    XCTAssertEqual(replacement.html, #"<p title="retained">readable text</p>"#)
    XCTAssertEqual(prepared.issues.count, 1)
    let issue = try XCTUnwrap(prepared.issues.first)
    XCTAssertEqual(issue.severity, .warning)
    XCTAssertTrue(issue.message.contains("align"))
    XCTAssertTrue((markdown as NSString).substring(with: issue.range).contains("align"))
    for alignment in ["left", "center", "right"] {
      let allowed = MarkdownEmbeddedHTMLService.prepare(
        markdown: "<p align=\"\(alignment)\">text</p>")
      XCTAssertTrue(allowed.issues.isEmpty)
      XCTAssertEqual(allowed.replacements.first?.html, "<p align=\"\(alignment)\">text</p>")
    }
  }
}
