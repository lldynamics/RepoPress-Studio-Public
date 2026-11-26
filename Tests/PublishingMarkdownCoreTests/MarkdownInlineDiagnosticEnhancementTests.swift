import Foundation
import PublishingCoreSupport
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownInlineDiagnosticEnhancementTests: XCTestCase {
  func testFindsBareURLButIgnoresMarkdownLinkAndCode() {
    let markdown = """
      正文 https://example.com/a
      [官网](https://example.com/b)
      `https://example.com/c`
      """

    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
      .filter { $0.id.hasPrefix("bare-url-") }

    XCTAssertEqual(diagnostics.count, 1)
    XCTAssertEqual(diagnostics.first?.replacement, "[链接](https://example.com/a)")
  }

  func testFindsUnclosedFenceAndChineseOrderedListGap() {
    let markdown = """
      1、第一项
      3、第三项

      ```swift
      print("hello")
      """

    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    XCTAssertTrue(diagnostics.contains { $0.id.hasPrefix("ordered-list-sequence-") })
    XCTAssertTrue(diagnostics.contains { $0.id.hasPrefix("unclosed-code-fence-") })
  }

  func testFindsMissingInternalArticleButIgnoresKnownTargetAndCode() {
    let markdown = """
      [[已有文章]]
      [[不存在]]
      `[[代码示例]]`
      """
    let context = MarkdownInlineDiagnosticContext(
      knownArticleTitles: ["已有文章"]
    )

    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(
      in: markdown,
      context: context
    ).filter { $0.id.hasPrefix("missing-internal-link-") }

    XCTAssertEqual(diagnostics.count, 1)
    XCTAssertTrue(diagnostics.first?.message.contains("不存在") == true)
  }

  func testInlineDiagnosticsOfferSafeHeadingAndImageFixes() throws {
    let markdown = "# 标题\n\n### 跳级\n\n![](images/cover-photo.png)\n\n引用[^missing]"
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)

    XCTAssertTrue(diagnostics.contains { $0.id.hasPrefix("heading-jump") })
    XCTAssertTrue(diagnostics.contains { $0.id.hasPrefix("image-alt") })
    XCTAssertTrue(
      diagnostics.contains { $0.id.hasPrefix("missing-footnote") && $0.severity == .error })

    let image = try XCTUnwrap(diagnostics.first { $0.id.hasPrefix("image-alt") })
    let edit = try XCTUnwrap(MarkdownInlineDiagnosticService.quickFix(for: image, in: markdown))
    let fixed = (markdown as NSString).replacingCharacters(
      in: edit.replacedRange, with: edit.replacement)
    XCTAssertTrue(fixed.contains("![cover photo](images/cover-photo.png)"))
  }

  func testInlineDiagnosticsReportUnsafeEmbeddedHTML() {
    let markdown = #"正文 <img src="javascript:alert(1)" onerror="run()">"#

    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)

    XCTAssertTrue(diagnostics.contains { $0.title == CoreL10n.text("HTML 链接已拦截") })
    XCTAssertTrue(diagnostics.contains { $0.message.contains("onerror") && $0.severity == .error })
  }

  func testCodeExamplesDoNotCreateImageHeadingFootnoteOrListDiagnostics() {
    let markdown = """
      # 正文
      ```markdown
      # 代码标题
      ![](code.png)
      1、代码项
      3、代码项
      [^code]: 代码脚注
      ```
      ### 正文跳级
      正文引用[^missing]
      """

    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    XCTAssertFalse(diagnostics.contains { $0.id.hasPrefix("image-alt-") })
    XCTAssertEqual(diagnostics.filter { $0.id.hasPrefix("heading-jump-") }.count, 1)
    XCTAssertEqual(diagnostics.filter { $0.id.hasPrefix("missing-footnote-") }.count, 1)
    XCTAssertFalse(diagnostics.contains { $0.id.hasPrefix("ordered-list-sequence-") })
  }

  func testCodeFootnoteDefinitionDoesNotSatisfyRealReference() {
    let markdown = """
      ```text
      [^note]: 只存在于代码示例
      ```
      正文引用[^note]
      """

    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    XCTAssertEqual(diagnostics.filter { $0.id.hasPrefix("missing-footnote-") }.count, 1)
  }

  func testInlineCodeIsIgnoredWithoutHidingRealHeading() throws {
    let markdown = "# 一\n### 使用 `#` 和 ``##``"
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    let heading = try XCTUnwrap(diagnostics.first { $0.id.hasPrefix("heading-jump-") })
    XCTAssertNotNil(MarkdownInlineDiagnosticService.quickFix(for: heading, in: markdown))
  }

  func testNestedAndTildeFencesSuppressCodeDiagnosticsButPreserveUnclosedFence() {
    let markdown = """
      ~~~~md
      ![](tilde.png)
      ~~~
      ![](nested.png)
      """
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    XCTAssertFalse(diagnostics.contains { $0.id.hasPrefix("image-alt-") })
    XCTAssertTrue(diagnostics.contains { $0.id.hasPrefix("unclosed-code-fence-") })
  }

  func testQuickFixRejectsDiagnosticMovedIntoFence() {
    let markdown = """
      ```md
      https://example.com
      ```
      """
    let stale = MarkdownInlineDiagnostic(
      id: "bare-url-stale",
      severity: .warning,
      title: "链接缺少说明文字",
      message: "",
      range: (markdown as NSString).range(of: "https://example.com"),
      replacement: "[链接](https://example.com)"
    )
    XCTAssertNil(MarkdownInlineDiagnosticService.quickFix(for: stale, in: markdown))
  }

  func testQuickFixRejectsStaleDiagnosticMovedIntoInlineCode() {
    let markdown = "`https://example.com`"
    let stale = MarkdownInlineDiagnostic(
      id: "bare-url-stale",
      severity: .warning,
      title: "链接缺少说明文字",
      message: "",
      range: (markdown as NSString).range(of: "https://example.com"),
      replacement: "[链接](https://example.com)"
    )
    XCTAssertNil(MarkdownInlineDiagnosticService.quickFix(for: stale, in: markdown))
  }

  func testEmojiAndCRLFKeepDiagnosticCoordinatesAndRealFixes() throws {
    let markdown = "😀 正文 https://example.com\r\n![](cover.png)\r\n正文引用[^missing]"
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    let image = try XCTUnwrap(diagnostics.first { $0.id.hasPrefix("image-alt-") })
    XCTAssertEqual(
      image.range.location, (markdown as NSString).range(of: "![](cover.png)").location)
    XCTAssertNotNil(MarkdownInlineDiagnosticService.quickFix(for: image, in: markdown))
    XCTAssertEqual(diagnostics.filter { $0.id.hasPrefix("missing-footnote-") }.count, 1)
  }

  func testMultilineInlineCodeDoesNotParticipateInHeadingOrListChecks() {
    let markdown = "# 正文\n``示例\n#### 代码标题\n1、示例\n3、示例\n结束``\n## 下一节\n1、使用 `代码`\n3、第三项"
    let diagnostics = MarkdownInlineDiagnosticService.diagnostics(in: markdown)
    XCTAssertFalse(diagnostics.contains { $0.id.hasPrefix("heading-jump-") })
    let lists = diagnostics.filter { $0.id.hasPrefix("ordered-list-sequence-") }
    XCTAssertEqual(lists.count, 1)
    XCTAssertEqual(lists.first?.replacement, "2")
    XCTAssertEqual(lists.first?.range.location, (markdown as NSString).range(of: "3、第三项").location)
  }

  func testRealDiagnosticBecomingCodeAtSameOffsetCannotBeApplied() throws {
    let original = "前言：😀\n# 标题\n### 跳级"
    let diagnostic = try XCTUnwrap(
      MarkdownInlineDiagnosticService.diagnostics(in: original)
        .first { $0.id.hasPrefix("heading-jump-") })
    // The opening fence has the same UTF-16 length as the original first line.
    let edited = "```md\n# 标题\n### 跳级"
    XCTAssertEqual((original as NSString).length, (edited as NSString).length)
    XCTAssertNil(MarkdownInlineDiagnosticService.quickFix(for: diagnostic, in: edited))
  }
}
