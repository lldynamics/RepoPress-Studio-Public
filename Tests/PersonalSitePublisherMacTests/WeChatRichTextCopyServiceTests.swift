import AppKit
import XCTest

@testable import PersonalSitePublisherMac

final class WeChatRichTextCopyServiceTests: XCTestCase {
  @MainActor
  func testCopyToPrivatePasteboardWritesStyledHTMLAndPlainMarkdown() throws {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }

    let markdown = "## 合成标题\n\n正文含有 **合成粗体**。\n\n> 合成引用。"

    XCTAssertTrue(
      WeChatRichTextCopyService.copyToPasteboard(markdown: markdown, pasteboard: pasteboard)
    )

    XCTAssertEqual(pasteboard.string(forType: .string), markdown)
    let html = try XCTUnwrap(pasteboard.string(forType: .html))
    XCTAssertTrue(html.contains("<h2 style=\""))
    XCTAssertTrue(html.contains("合成标题"))
    XCTAssertTrue(html.contains("<strong style=\"font-weight: 700;"))
    XCTAssertTrue(html.contains("合成粗体"))
    XCTAssertNil(pasteboard.availableType(from: [.rtf, .rtfd]))

    // Import the private board's HTML as a receiving rich-text editor would.
    // This never uses the user's system clipboard or a visible editor window.
    let pasted = try NSAttributedString(
      data: XCTUnwrap(html.data(using: .utf8)),
      options: [.documentType: NSAttributedString.DocumentType.html],
      documentAttributes: nil
    )
    XCTAssertTrue(pasted.string.contains("合成标题"))
    let boldRange = (pasted.string as NSString).range(of: "合成粗体")
    XCTAssertNotEqual(boldRange.location, NSNotFound)
    if boldRange.location != NSNotFound {
      var retainsBold = false
      pasted.enumerateAttribute(.font, in: boldRange) { value, _, _ in
        if let font = value as? NSFont {
          retainsBold = retainsBold || NSFontManager.shared.traits(of: font).contains(.boldFontMask)
        }
      }
      XCTAssertTrue(retainsBold)
    }
  }

  @MainActor
  func testCopyToPrivatePasteboardReplacesPreviousContents() {
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.setString("旧哨兵", forType: .string)
    pasteboard.setString("旧 HTML 哨兵", forType: .html)

    let markdown = "新内容 **新粗体**"
    XCTAssertTrue(
      WeChatRichTextCopyService.copyToPasteboard(markdown: markdown, pasteboard: pasteboard)
    )

    XCTAssertEqual(pasteboard.string(forType: .string), markdown)
    XCTAssertFalse(pasteboard.string(forType: .html)?.contains("旧 HTML 哨兵") ?? true)
    XCTAssertFalse(pasteboard.string(forType: .string)?.contains("旧哨兵") ?? true)
  }

  func testRenderHTMLEmbedsInlineStylesForHeadingsAndParagraphs() {
    let markdown = """
      ## 二级标题

      这是一段测试文本，带有 **加粗** 和 `行内代码`。
      """
    let html = WeChatRichTextCopyService.renderHTML(markdown: markdown, title: "文章总标题")

    XCTAssertTrue(html.contains("font-family: -apple-system"))
    XCTAssertTrue(html.contains("border-bottom: 2px solid"))
    XCTAssertTrue(html.contains("border-left: 4px solid"))
    XCTAssertTrue(html.contains("二级标题"))
    XCTAssertTrue(html.contains("<strong style=\"font-weight: 700;"))
    XCTAssertTrue(html.contains("<code style=\"background-color: #f1f2f4;"))
  }

  func testRenderHTMLEmbedsStylesForQuotesAndCodeBlocks() {
    let markdown = """
      > 这是一句精选引文。

      ```swift
      print("Hello WeChat")
      ```
      """
    let html = WeChatRichTextCopyService.renderHTML(markdown: markdown)

    XCTAssertTrue(html.contains("<blockquote style=\"margin: 18px 0;"))
    XCTAssertTrue(html.contains("<pre style=\"background-color: #282c34;"))
    XCTAssertTrue(html.contains("Hello WeChat"))
    XCTAssertTrue(html.contains("style=\"color: #98c379;\""))
    XCTAssertFalse(
      html.contains("background-color: #282c34;\"><code style=\"background-color: #f1f2f4;"))
  }

  func testCodeBlockPlaceholdersNeverReplaceUserText() {
    let markdown = "`___WECHAT_CODE_BLOCK_0___`\n\n```swift\nlet value = 1\n```"
    let html = WeChatRichTextCopyService.renderHTML(markdown: markdown)
    XCTAssertTrue(html.contains("___WECHAT_CODE_BLOCK_0___"))
    XCTAssertEqual(html.components(separatedBy: "<pre style=").count - 1, 1)
  }

  func testRenderHTMLEmbedsStylesForTables() {
    let markdown = """
      | 平台 | 支持状态 |
      | --- | --- |
      | 微信公众号 | 完美支持 |
      | 知乎专栏 | 完美支持 |
      """
    let html = WeChatRichTextCopyService.renderHTML(markdown: markdown)

    XCTAssertTrue(html.contains("<table style=\"border-collapse: collapse;"))
    XCTAssertTrue(html.contains("<th style=\"background-color: #f6f8fa;"))
    XCTAssertTrue(html.contains("<td style=\"padding: 9px 14px;"))
  }
}
