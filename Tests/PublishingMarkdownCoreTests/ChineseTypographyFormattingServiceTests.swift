import XCTest

@testable import PublishingMarkdownCore

final class ChineseTypographyFormattingServiceTests: XCTestCase {
  private let service = ChineseTypographyFormattingService()

  func testInsertsSpacesBetweenChineseAndLatinWords() {
    let input = "使用Mac版编辑器开发Swift应用"
    let expected = "使用 Mac 版编辑器开发 Swift 应用"
    XCTAssertEqual(service.formattedText(for: input), expected)
  }

  func testInsertsSpacesBetweenChineseAndDigitsAndExtensionCharacters() {
    let input = "在2026年共完成100篇博客，含扩展字𠀀Test示例"
    let expected = "在 2026 年共完成 100 篇博客，含扩展字𠀀 Test 示例"
    XCTAssertEqual(service.formattedText(for: input), expected)
  }

  func testCleansSpacesAroundFullWidthPunctuation() {
    let input = "你好 ， 世界 ！ 这是 《 Swift 进阶 》 。"
    let expected = "你好，世界！这是《Swift 进阶》。"
    XCTAssertEqual(service.formattedText(for: input), expected)
  }

  func testPreservesYAMLAndTOMLFrontMatter() {
    let yamlInput = """
      ---
      title: 我的Swift6博客
      date: 2026-08-15
      tags: [Swift, Mac]
      ---
      欢迎阅读这篇Blog文章。
      """
    let yamlExpected = """
      ---
      title: 我的Swift6博客
      date: 2026-08-15
      tags: [Swift, Mac]
      ---
      欢迎阅读这篇 Blog 文章。
      """
    XCTAssertEqual(service.formattedText(for: yamlInput), yamlExpected)

    let tomlInput = """
      +++
      title = "我的Zola博客2026"
      +++
      正文Zola内容
      """
    let tomlExpected = """
      +++
      title = "我的Zola博客2026"
      +++
      正文 Zola 内容
      """
    XCTAssertEqual(service.formattedText(for: tomlInput), tomlExpected)
  }

  func testPreservesFencedCodeBlocksIncludingUnclosedTrailingFence() {
    let input = """
      这是正文Swift代码介绍：

      ```swift
      let myVariable = "无需空格中文Chinese"
      ```

      代码块外部的Swift代码需要空格。

      ~~~python
      x = "未闭合代码块Chinese123"
      """
    let expected = """
      这是正文 Swift 代码介绍：

      ```swift
      let myVariable = "无需空格中文Chinese"
      ```

      代码块外部的 Swift 代码需要空格。

      ~~~python
      x = "未闭合代码块Chinese123"
      """
    XCTAssertEqual(service.formattedText(for: input), expected)
  }

  func testPreservesMultiBacktickInlineCodeInlineMathDisplayMathAndCurrency() {
    let input =
      #"公式$\text{中文}x+1$与``code `inner` 中文123``保持原样，价格\$100或$10到$20正常排版，块公式$$\text{值}y=2$$不变。"#
    let expected =
      #"公式$\text{中文}x+1$与``code `inner` 中文123``保持原样，价格\$100 或$10 到$20 正常排版，块公式$$\text{值}y=2$$不变。"#
    XCTAssertEqual(service.formattedText(for: input), expected)
  }

  func testHandlesUnclosedBackticksAndInvalidInlineMathGracefully() {
    let input = "未闭合``代码Swift与孤立$ 符号100及行尾$\n下一行$\\$转义$与$abc\n跨行$"
    let formatted = service.formattedText(for: input)
    XCTAssertTrue(formatted.contains("代码 Swift"))
    XCTAssertTrue(formatted.contains("符号 100"))
    XCTAssertTrue(formatted.contains(#"$\$转义$"#))
  }

  func testPreservesWikiLinksFootnotesReferenceLinksShortcodesAndHTML() {
    let input = """
      参见[[我的Swift笔记]]与脚注[^note1]及引用[链接][refId]和[Apple官网](https://apple.com/cn/mac)，组件{{< callout title="中文Title" >}}与<!-- 注释Todo -->保留。

      [refId]: https://example.com/中文Path123
      [^note1]: 脚注正文Rust示例
      """
    let expected = """
      参见[[我的Swift笔记]]与脚注[^note1]及引用[链接][refId]和[Apple 官网](https://apple.com/cn/mac)，组件{{< callout title="中文Title" >}}与<!-- 注释Todo -->保留。

      [refId]: https://example.com/中文Path123
      [^note1]: 脚注正文 Rust 示例
      """
    XCTAssertEqual(service.formattedText(for: input), expected)
  }

  func testCollapsesExcessConsecutiveNewlinesAndEmptyInput() {
    XCTAssertEqual(service.formattedText(for: ""), "")
    XCTAssertEqual(service.formattedText(for: "A"), "A")
    XCTAssertEqual(
      ChineseTypographyFormattingService.format(markdown: "第一段\n\n\n\n\n第二段   "),
      "第一段\n\n第二段"
    )
  }

  func testFormattingEditPreservesCaretAndMinimalReplacementRangeOnWholeDocument() throws {
    let input = "首段不变。\n\n前文Swift代码\n\n正在编辑😀位置Test词组\n\n尾段不变。"
    let ns = input as NSString
    let caretBeforeTest = ns.range(of: "Test").location

    let edit = try XCTUnwrap(
      service.formattingEdit(
        in: input,
        selectedRange: NSRange(location: caretBeforeTest, length: 0)
      )
    )
    let updated = ns.replacingCharacters(in: edit.replacedRange, with: edit.replacement)
    XCTAssertEqual(updated, "首段不变。\n\n前文 Swift 代码\n\n正在编辑😀位置 Test 词组\n\n尾段不变。")
    // Minimal replacement must skip unchanged prefix and suffix paragraphs.
    XCTAssertGreaterThan(edit.replacedRange.location, 0)
    XCTAssertLessThan(NSMaxRange(edit.replacedRange), ns.length)
    // Caret stays right after "正在编辑😀位置" (before " Test").
    let expectedCaret = (updated as NSString).range(of: " Test").location
    XCTAssertEqual(edit.selectedRange, NSRange(location: expectedCaret, length: 0))
  }

  func testFormattingEditHandlesSelectionBoundaryAndUnchangedCases() throws {
    XCTAssertNil(service.formattingEdit(in: ""))
    XCTAssertNil(service.formattingEdit(in: "已规范的 Swift 文本"))
    XCTAssertNil(
      service.formattingEdit(
        in: "已规范的 Swift 文本",
        selectedRange: NSRange(location: 0, length: 4)
      )
    )
    XCTAssertNil(
      service.formattingEdit(
        in: "测试Swift",
        selectedRange: NSRange(location: 99, length: 5)
      )
    )

    let subInput = "前文Swift不改，选区Rust格式化"
    let subRange = (subInput as NSString).range(of: "选区Rust格式化")
    let subEdit = try XCTUnwrap(service.formattingEdit(in: subInput, selectedRange: subRange))
    let subResult = (subInput as NSString).replacingCharacters(
      in: subEdit.replacedRange,
      with: subEdit.replacement
    )
    XCTAssertEqual(subResult, "前文Swift不改，选区 Rust 格式化")
    XCTAssertEqual(
      subEdit.selectedRange,
      NSRange(location: subRange.location, length: ("选区 Rust 格式化" as NSString).length)
    )

    // Nil selectedRange keeps legacy caret at 0; start/end and whitespace carets map cleanly.
    let nilRangeEdit = try XCTUnwrap(service.formattingEdit(in: "测试Swift"))
    XCTAssertEqual(nilRangeEdit.selectedRange, NSRange(location: 0, length: 0))

    let startCaretEdit = try XCTUnwrap(
      service.formattingEdit(in: "测试Swift", selectedRange: NSRange(location: 0, length: 0))
    )
    XCTAssertEqual(startCaretEdit.selectedRange, NSRange(location: 0, length: 0))

    let endCaretEdit = try XCTUnwrap(
      service.formattingEdit(in: "测试Swift", selectedRange: NSRange(location: 7, length: 0))
    )
    XCTAssertEqual(endCaretEdit.selectedRange, NSRange(location: 8, length: 0))

    let blankLineText = "甲Swift\n\n\n\n乙Rust"
    let blankCaret = (blankLineText as NSString).range(of: "\n\n\n\n").location + 2
    let blankEdit = try XCTUnwrap(
      service.formattingEdit(
        in: blankLineText,
        selectedRange: NSRange(location: blankCaret, length: 0)
      )
    )
    XCTAssertEqual(blankEdit.selectedRange.length, 0)

    // Surrogate-pair boundary safety in minimalReplacement.
    let emojiDiff = ChineseTypographyFormattingService.minimalReplacement(
      from: "😀" as NSString,
      to: "😁" as NSString
    )
    XCTAssertEqual(emojiDiff.replacedRange, NSRange(location: 0, length: 2))
    XCTAssertEqual(emojiDiff.replacement, "😁")
  }
}
