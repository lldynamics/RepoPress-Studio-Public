import XCTest

@testable import PublishingMarkdownCore

final class MarkdownRichTextPasteServiceTests: XCTestCase {
  private let service = MarkdownRichTextPasteService()

  func testPasteBudgetsAndOrderedListRange() throws {
    XCTAssertNil(service.conversion(fromHTML: "<!DOCTYPE html><p>content</p>"))
    XCTAssertNil(service.conversion(fromHTML: String(repeating: "x", count: 2_097_153)))
    let deep =
      String(repeating: "<div>", count: 72) + "text" + String(repeating: "</div>", count: 72)
    XCTAssertNil(service.conversion(fromHTML: deep))
    let ordered = "<ol start=\"\(Int.max)\"><li>one</li><li>two</li></ol>"
    let converted = try XCTUnwrap(service.conversion(fromHTML: ordered))
    XCTAssertEqual(converted.markdown, "1. one\n2. two")
  }

  func testConvertsHeadingsFormattingListsLinksAndRemovesTrackingParameters() throws {
    let html = """
      <main style="font-family: Comic Sans">
        <h2>发布说明</h2>
        <p>请阅读 <strong>完整</strong> <a href="https://example.com/guide?id=42&amp;utm_source=mail&amp;fbclid=secret">指南</a>。</p>
        <ol start="3"><li>检查草稿</li><li>发布站点<ul><li>确认状态</li></ul></li></ol>
        <script>steal()</script>
      </main>
      """

    let conversion = try XCTUnwrap(service.conversion(fromHTML: html))

    XCTAssertEqual(
      conversion.markdown,
      """
      ## 发布说明

      请阅读 **完整** [指南](https://example.com/guide?id=42)。

      3. 检查草稿
      4. 发布站点
        - 确认状态
      """
    )
    XCTAssertEqual(conversion.removedTrackingParameterCount, 2)
    XCTAssertFalse(conversion.markdown.contains("font-family"))
    XCTAssertFalse(conversion.markdown.contains("steal"))
  }

  func testConvertsTableCodeBlockAndImage() throws {
    let html = """
      <table>
        <tr><th align="left">名称</th><th style="text-align: right">数量</th></tr>
        <tr><td>苹果 | 梨</td><td>2</td></tr>
      </table>
      <pre><code class="language-swift">let value = `raw`</code></pre>
      <p><img src="https://example.com/image.png?utm_campaign=spring" alt="结构图"></p>
      """

    let conversion = try XCTUnwrap(service.conversion(fromHTML: html))

    XCTAssertTrue(conversion.markdown.contains("| 名称 | 数量 |"))
    XCTAssertTrue(conversion.markdown.contains("| :--- | ---: |"))
    XCTAssertTrue(conversion.markdown.contains(#"| 苹果 \| 梨 | 2 |"#))
    XCTAssertTrue(conversion.markdown.contains("```swift\nlet value = `raw`\n```"))
    XCTAssertTrue(conversion.markdown.contains("![结构图](https://example.com/image.png)"))
    XCTAssertEqual(conversion.removedTrackingParameterCount, 1)
  }

  func testResolvesRelativeDestinationsAndRejectsUnsafeSchemes() throws {
    let html = """
      <p><a href="guide/page.html?utm_medium=copy#intro">相对链接</a></p>
      <p><a href="javascript:alert(1)">不安全链接</a></p>
      """

    let conversion = try XCTUnwrap(
      service.conversion(
        fromHTML: html,
        baseURL: URL(string: "https://example.com/docs/")
      ))

    XCTAssertTrue(
      conversion.markdown.contains("[相对链接](https://example.com/docs/guide/page.html#intro)"))
    XCTAssertTrue(conversion.markdown.contains("不安全链接"))
    XCTAssertFalse(conversion.markdown.contains("javascript:"))
  }

  func testBuildsSelectionReplacementEdit() throws {
    let markdown = "保留 旧内容 结尾"
    let range = (markdown as NSString).range(of: "旧内容")
    let conversion = try XCTUnwrap(
      service.conversion(
        fromHTML: "<p><em>新内容</em></p>"
      ))
    let edit = try XCTUnwrap(
      service.edit(
        in: markdown,
        selectedRange: range,
        conversion: conversion
      ))

    XCTAssertEqual(
      (markdown as NSString).replacingCharacters(in: edit.replacedRange, with: edit.replacement),
      "保留 *新内容* 结尾"
    )
    XCTAssertEqual(edit.selectedRange, NSRange(location: 8, length: 0))
  }

  func testURLSanitizerPreservesSafeUnicodeDestinations() throws {
    let result = try XCTUnwrap(
      MarkdownPastedURLSanitizer.sanitize(
        "https://example.com/资料/😀?id=42&utm_source=copy"
      ))
    let components = try XCTUnwrap(URLComponents(string: result.value))

    XCTAssertEqual(result.scheme, "https")
    XCTAssertEqual(components.path, "/资料/😀")
    XCTAssertEqual(components.queryItems, [URLQueryItem(name: "id", value: "42")])
    XCTAssertEqual(result.removedTrackingParameterCount, 1)
    XCTAssertEqual(MarkdownPastedURLSanitizer.markdownDestination("资料/😀.md"), "资料/😀.md")
  }

  func testURLSanitizerRejectsUnicodeControlAndFormatScalars() {
    let controls = [
      "\u{0000}", "\u{0009}", "\u{001F}", "\u{007F}", "\u{0085}",
      "\u{200B}", "\u{202E}", "\u{2060}", "\u{FEFF}", "\u{E0001}",
    ]

    for control in controls {
      let label = control.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: ",")
      XCTAssertNil(
        MarkdownPastedURLSanitizer.sanitize("https://example.com/a\(control)b"),
        "Control scalar U+\(label) must not survive URL sanitization."
      )
      XCTAssertNil(MarkdownPastedURLSanitizer.sanitize("#a\(control)b"))
    }
  }

  func testURLSanitizerTrimsUnicodeWhitespaceButRejectsItInsideUnresolvedPaths() throws {
    let whitespaces = [
      " ", "\t", "\n", "\r", "\u{0085}", "\u{00A0}", "\u{1680}", "\u{2003}",
      "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}",
    ]

    for whitespace in whitespaces {
      let result = try XCTUnwrap(
        MarkdownPastedURLSanitizer.sanitize(
          "\(whitespace)https://example.com/guide\(whitespace)"
        ))
      XCTAssertEqual(result.value, "https://example.com/guide")
      XCTAssertNil(MarkdownPastedURLSanitizer.sanitize("folder\(whitespace)name.md"))
      XCTAssertEqual(
        MarkdownPastedURLSanitizer.markdownDestination("folder\(whitespace)name.md"),
        "<folder\(whitespace)name.md>"
      )
    }
  }
}
