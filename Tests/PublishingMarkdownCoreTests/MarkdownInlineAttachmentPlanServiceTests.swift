import XCTest

@testable import PublishingMarkdownCore

final class MarkdownInlineAttachmentPlanServiceTests: XCTestCase {
  func testPlansStandaloneImageAndBlockFormulaInUTF16Coordinates() throws {
    let markdown = "🙂\n![封面](<images/cover one.png>)\n$$x^2 + y^2$$"
    let plan = MarkdownInlineAttachmentPlanService.plan(in: markdown)

    XCTAssertEqual(plan.items.count, 2)
    guard case .image(let reference, let altText) = plan.items[0].kind else {
      return XCTFail("Expected image")
    }
    XCTAssertEqual(reference, "images/cover one.png")
    XCTAssertEqual(altText, "封面")
    XCTAssertEqual(
      (markdown as NSString).substring(with: plan.items[0].range), "![封面](<images/cover one.png>)")
    guard case .formula(let source, let displayMode) = plan.items[1].kind else {
      return XCTFail("Expected formula")
    }
    XCTAssertEqual(source, "x^2 + y^2")
    XCTAssertEqual(displayMode, .display)
  }

  func testExcludesCodeAndNonStandaloneFormula() {
    let markdown = "```\n![x](image.png)\n$$hidden$$\n```\nText $$inline$$ text"
    XCTAssertTrue(MarkdownInlineAttachmentPlanService.plan(in: markdown).items.isEmpty)
  }

  func testRejectsImageEmbeddedInProse() {
    let markdown = "before ![x](image.png) after"
    XCTAssertTrue(MarkdownInlineAttachmentPlanService.plan(in: markdown).items.isEmpty)
  }

  func testPlansMultilineDisplayFormula() throws {
    let markdown = "\\[\n\\frac{a}{b}\n\\]"
    let item = try XCTUnwrap(MarkdownInlineAttachmentPlanService.plan(in: markdown).items.first)
    guard case .formula(let source, let displayMode) = item.kind else {
      return XCTFail("Expected formula")
    }
    XCTAssertEqual(source, "\\frac{a}{b}")
    XCTAssertEqual(displayMode, .display)
  }

  func testPlansInlineFormulaWithoutTreatingCurrencyOrDisplayDelimitersAsInline() throws {
    let markdown = "质量与能量满足 $E = mc^2$，价格为 $5。\n\n$$x^2$$"
    let plan = MarkdownInlineAttachmentPlanService.plan(in: markdown)

    guard plan.items.count == 2 else {
      return XCTFail("Expected one inline formula and one display formula")
    }
    guard case .formula(let inlineSource, let inlineMode) = plan.items[0].kind else {
      return XCTFail("Expected inline formula")
    }
    XCTAssertEqual(inlineSource, "E = mc^2")
    XCTAssertEqual(inlineMode, .inline)
    XCTAssertEqual((markdown as NSString).substring(with: plan.items[0].range), "$E = mc^2$")

    guard case .formula(let displaySource, let displayMode) = plan.items[1].kind else {
      return XCTFail("Expected display formula")
    }
    XCTAssertEqual(displaySource, "x^2")
    XCTAssertEqual(displayMode, .display)
  }

  func testInlineFormulaExcludesEscapedDelimitersCodeAndWhitespaceBoundaries() {
    let markdown = #"\$escaped$ `$code$` $ spaced$ $trailing $ and $valid_1$"#
    let plan = MarkdownInlineAttachmentPlanService.plan(in: markdown)

    XCTAssertEqual(plan.items.count, 1)
    guard case .formula(let source, let displayMode) = plan.items[0].kind else {
      return XCTFail("Expected inline formula")
    }
    XCTAssertEqual(source, "valid_1")
    XCTAssertEqual(displayMode, .inline)
  }

  func testIncrementalUpdateShiftsAttachmentsAfterOrdinaryTextInsertion() throws {
    let previous = "开头\n\n公式 $E = mc^2$。\n\n$$x^2$$"
    let previousPlan = MarkdownInlineAttachmentPlanService.plan(in: previous)
    let insertionLocation = (previous as NSString).range(of: "开头").location + 1
    let current = (previous as NSString).replacingCharacters(
      in: NSRange(location: insertionLocation, length: 0),
      with: "正文"
    )

    let updatedPlan = try XCTUnwrap(
      MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
        previousPlan,
        previousMarkdown: previous,
        currentMarkdown: current,
        replacedRange: NSRange(location: insertionLocation, length: 0)
      )
    )
    XCTAssertEqual(updatedPlan, MarkdownInlineAttachmentPlanService.plan(in: current))
  }

  func testIncrementalStructuralLineEditsMatchFullPlannerInUTF16Coordinates() throws {
    let fixtures: [(String, String, String)] = [
      ("😀 Intro\n\nplain\n\n![tail](tail.png)", "plain", "![封面](cover.png)"),
      ("😀 Intro\r\n\r\n![旧](cover.png)\r\n\r\n$tail$", "旧", "新的 🧪 alt"),
      ("Intro\n\n公式 $a+b$。\n\n![tail](tail.png)", "a+b", "x^2 + y_1"),
      ("Intro\n\n公式 $a+b$。\n\n![tail](tail.png)", "$a+b$", "ordinary"),
      ("Intro\n\n![cover](cover.png)\n\n$tail$", "![cover](cover.png)", ""),
      ("Intro\n\n    ![cover](cover.png)\n\n$tail$", "    !", "!"),
      (
        "Intro\n\n<p align=\"center\"><img src=\"a.png\" alt=\"😀\" width=\"50%\"></p>\n\n$tail$",
        "50%", "75%"
      ),
    ]
    for (previous, needle, replacement) in fixtures {
      let range = (previous as NSString).range(of: needle)
      let current = (previous as NSString).replacingCharacters(in: range, with: replacement)
      let result = try XCTUnwrap(
        MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
          MarkdownInlineAttachmentPlanService.plan(in: previous), previousMarkdown: previous,
          currentMarkdown: current, replacedRange: range), needle)
      XCTAssertEqual(result, MarkdownInlineAttachmentPlanService.plan(in: current), needle)
    }
  }

  func testIncrementalStructuralEditsKeepCrossLineSyntaxOnFullFallback() {
    let fixtures = [
      "Intro\n\n```swift\n![code](a.png)\n```\n\ntext",
      "Intro\n\n`code across\nlines`\n\ntext",
      "Intro\n\n$$\nx+y\n$$\n\ntext",
      "Intro\n\n\\[x+y\\]\n\ntext",
      "Intro\n\n[ref]: a.png\n\ntext",
    ]
    for previous in fixtures {
      let range = (previous as NSString).range(of: "text")
      let current = (previous as NSString).replacingCharacters(in: range, with: "![new](new.png)")
      XCTAssertNil(
        MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
          MarkdownInlineAttachmentPlanService.plan(in: previous), previousMarkdown: previous,
          currentMarkdown: current, replacedRange: range))
    }
    for replacement in ["\n![new](a.png)", "$$x$$", "```", "[ref]: a.png"] {
      let previous = "Intro\n\ntext"
      let range = (previous as NSString).range(of: "text")
      XCTAssertNil(
        MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
          MarkdownInlineAttachmentPlanService.plan(in: previous), previousMarkdown: previous,
          currentMarkdown: (previous as NSString).replacingCharacters(in: range, with: replacement),
          replacedRange: range))
    }
  }

  func testMultilineAndIncompleteImageSyntaxAlwaysKeepsStructuralFallback() {
    let fixtures = [
      "Intro\n\n![a\nb](x.png)\n\nTail",
      "Intro\n\n![a\nb\n\nTail",
      "Intro\n\n![a](<images/one\ntwo.png>)\n\nTail",
      "Intro\n\n![a](x.png \"title\ncontinued\")\n\nTail",
      "Intro\n\n<p align=\"center\">\n<img src=\"x.png\" alt=\"a\" width=\"50%\"></p>\n\nTail",
      "Intro\n\n<p align=\"center\"><img src=\"x.png\"\n\nTail",
    ]
    for previous in fixtures {
      let range = (previous as NSString).range(of: "Tail")
      let current = (previous as NSString).replacingCharacters(in: range, with: "![new](a.png)")
      XCTAssertNil(
        MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
          MarkdownInlineAttachmentPlanService.plan(in: previous), previousMarkdown: previous,
          currentMarkdown: current, replacedRange: range), previous)
    }
  }

  func testRepeatedUTF16EditsRemainEquivalentAfterMalformedSyntaxAndRecovery() throws {
    var previous = "😀 Intro\n\n![a](x.png)\n\nTail"
    var previousPlan = MarkdownInlineAttachmentPlanService.plan(in: previous)
    let edits = [
      ("![a](x.png)", "![封面 🧪](one.png)"),
      ("![封面 🧪](one.png)", "$x+y$"),
      ("$x+y$", "![unfinished"),
      ("Tail", "completed](two.png)"),
      ("![unfinished\n\ncompleted](two.png)", "![recovered](three.png)"),
      ("recovered", "最后 😀"),
    ]
    var localCount = 0
    for (needle, replacement) in edits {
      let range = (previous as NSString).range(of: needle)
      XCTAssertNotEqual(range.location, NSNotFound)
      let current = (previous as NSString).replacingCharacters(in: range, with: replacement)
      let incremental = MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
        previousPlan, previousMarkdown: previous, currentMarkdown: current, replacedRange: range)
      let full = MarkdownInlineAttachmentPlanService.plan(in: current)
      if let incremental {
        XCTAssertEqual(incremental, full)
        localCount += 1
      }
      previous = current
      previousPlan = incremental ?? full
    }
    XCTAssertEqual(localCount, 3)
  }

  func testLiveBlockModeCanRequireFullStructuralFallback() {
    let previous = "| A | B |\n| --- | x |"
    let range = (previous as NSString).range(of: "x")
    let current = (previous as NSString).replacingCharacters(in: range, with: "---")
    XCTAssertNil(
      MarkdownInlineAttachmentPlanService.incrementallyUpdatedPlan(
        MarkdownInlineAttachmentPlanService.plan(in: previous), previousMarkdown: previous,
        currentMarkdown: current, replacedRange: range, allowStructuralLineUpdates: false))
  }

  func testUnclosedBackslashMathAndImageAltDoNotBacktrackExponentially() {
    let unclosedMath = "$" + String(repeating: "\\alpha", count: 35)
    let unclosedImage = "![" + String(repeating: "\\a", count: 35)
    XCTAssertTrue(MarkdownInlineAttachmentPlanService.plan(in: unclosedMath).items.isEmpty)
    XCTAssertTrue(MarkdownInlineAttachmentPlanService.plan(in: unclosedImage).items.isEmpty)
  }

  func testPlanItemBinarySearchMatchesExactRangeHandlesSameLocationAndMisses() {
    let first = MarkdownInlineAttachmentItem(
      range: NSRange(location: 4, length: 10), kind: .formula(source: "a", displayMode: .inline)
    )
    let sameLocationShort = MarkdownInlineAttachmentItem(
      range: NSRange(location: 20, length: 5), kind: .formula(source: "b", displayMode: .inline)
    )
    let sameLocationLong = MarkdownInlineAttachmentItem(
      range: NSRange(location: 20, length: 12), kind: .image(reference: "x.png", altText: "x")
    )
    let tail = MarkdownInlineAttachmentItem(
      range: NSRange(location: 48, length: 8), kind: .formula(source: "c", displayMode: .display)
    )
    let plan = MarkdownInlineAttachmentPlan(
      items: [first, sameLocationShort, sameLocationLong, tail]
    )

    XCTAssertEqual(plan.item(matching: first.range), first)
    XCTAssertEqual(plan.item(matching: sameLocationShort.range), sameLocationShort)
    XCTAssertEqual(plan.item(matching: sameLocationLong.range), sameLocationLong)
    XCTAssertEqual(plan.item(matching: tail.range), tail)
    XCTAssertNil(plan.item(matching: NSRange(location: 20, length: 9)))
    XCTAssertNil(plan.item(matching: NSRange(location: 0, length: 1)))
    XCTAssertNil(plan.item(matching: NSRange(location: 99, length: 2)))
    XCTAssertNil(MarkdownInlineAttachmentPlan(items: []).item(matching: first.range))
  }
}
