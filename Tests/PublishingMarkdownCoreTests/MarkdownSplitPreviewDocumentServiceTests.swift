import Foundation
import Testing

@testable import PublishingMarkdownCore

struct MarkdownSplitPreviewDocumentServiceTests {
  @Test func rendersEmptyHintAndTitleAnchor() {
    let empty = MarkdownSplitPreviewDocumentService.render(title: "", markdown: "   \n")
    #expect(empty.titleHTML.isEmpty)
    #expect(empty.bodyHTML.contains("preview-empty-hint"))
    #expect(empty.anchorLines.isEmpty)

    let titled = MarkdownSplitPreviewDocumentService.render(title: "双栏预览测试", markdown: "")
    #expect(titled.titleHTML.contains("preview-article-title"))
    #expect(titled.titleHTML.contains("双栏预览测试"))
    #expect(titled.anchorLines == [1])
  }

  @Test func rendersAlignedGFMTableWithInlineCodePipesAndMath() {
    let markdown = """
      # 概览

      | 指标 | 对齐 | 公式 |
      | :--- | :---: | ---: |
      | `a \\| b` | **居中** | $x + y$ |
      | 第二行 | 普通 | 100 |
      """
    let doc = MarkdownSplitPreviewDocumentService.render(title: "标题", markdown: markdown)
    #expect(doc.bodyHTML.contains("data-source-line=\"1\""))
    #expect(doc.bodyHTML.contains("data-source-line=\"3\""))
    #expect(doc.bodyHTML.contains("style=\"text-align:left\""))
    #expect(doc.bodyHTML.contains("style=\"text-align:center\""))
    #expect(doc.bodyHTML.contains("style=\"text-align:right\""))
    #expect(doc.bodyHTML.contains("<strong>居中</strong>"))
    #expect(doc.bodyHTML.contains("preview-math-inline"))
    #expect(doc.mathItems.count == 1)
    #expect(doc.mathItems.first?.displayMode == false)
  }

  @Test func rendersMermaidDisplayMathCalloutTaskListAndCodeFence() {
    let markdown = """
      - [x] 已完成任务
      - [ ] 待办任务

      $$
      \\frac{a}{b} = c
      $$

      \\[E = mc^2\\]

      ```mermaid
      flowchart LR
        A --> B
      ```

      ```swift
      let answer = 42
      ```

      > [!WARNING] 注意事项
      > 请检查边界条件。
      """
    let doc = MarkdownSplitPreviewDocumentService.render(title: "完整测试", markdown: markdown)
    #expect(doc.bodyHTML.contains("task-list-item"))
    #expect(doc.bodyHTML.contains("type=\"checkbox\" disabled checked"))
    #expect(doc.mermaidItems.count == 1)
    #expect(doc.mermaidItems[0].source.contains("flowchart LR"))
    #expect(doc.mermaidItems[0].sourceLine == 10)
    #expect(doc.mathItems.count == 2)
    #expect(doc.mathItems.allSatisfy { $0.displayMode })
    #expect(doc.bodyHTML.contains("language-swift"))
    #expect(doc.bodyHTML.contains("preview-code-card"))
    #expect(doc.bodyHTML.contains("preview-code-copy"))
    #expect(doc.bodyHTML.contains("<span class=\"tok-kw\">let</span>"))
    #expect(doc.bodyHTML.contains("<span class=\"tok-num\">42</span>"))
    #expect(doc.bodyHTML.contains("preview-callout-warning"))
    #expect(doc.bodyHTML.contains("注意事项"))
  }

  @Test func rendersSSGShortcodeSummaryAndRewritesSafeAttachmentDataURLs() {
    let markdown = """
      {{< callout type="info" >}}
      组件内容预览
      {{< /callout >}}

      ![封面图](./images/cover.webp)
      """
    let dataURL = "data:image/webp;base64,UklGRg=="
    let doc = MarkdownSplitPreviewDocumentService.render(
      title: "短代码与图片",
      markdown: markdown,
      attachmentDataURLs: [
        "./images/cover.webp": dataURL,
        "evil.png": "https://attacker.example/evil.png",
      ]
    )
    #expect(doc.bodyHTML.contains("preview-shortcode-card"))
    #expect(doc.bodyHTML.contains(dataURL))
    #expect(!doc.bodyHTML.contains("attacker.example"))
  }

  @Test func attachmentDataURLsCannotBreakOutOfImageSourceAttributes() {
    let payload =
      #"data:image/png;base64,AA==" onerror="window.injected=true"><script>injected()</script>"#
    let doc = MarkdownSplitPreviewDocumentService.render(
      title: "Synthetic attachment boundary",
      markdown: "![test](image.png)",
      attachmentDataURLs: ["image.png": payload]
    )
    #expect(!doc.bodyHTML.contains(#"" onerror=""#))
    #expect(!doc.bodyHTML.contains("<script>"))
    #expect(doc.bodyHTML.contains(MarkupEscaping.htmlDoubleQuotedAttribute(payload)))
  }

  @Test func resolvesLocalImagePathsWithoutMappingExternalOrUnrelatedImages() {
    let first = "data:image/png;base64,QUJD"
    let second = "data:image/png;base64,REVG"
    let doc = MarkdownSplitPreviewDocumentService.render(
      title: "",
      markdown: """
        ![first](/images/one/logo.png?size=2)
        ![second](./images/two/logo.png)
        ![unrelated](images/missing/logo.png)
        ![external](https://example.invalid/images/one/logo.png)
        ![external](//example.invalid/images/one/logo.png)
        """,
      attachmentDataURLs: [
        "/images/one/logo.png": first,
        "images/two/logo.png": second,
        "https://example.invalid/images/one/logo.png": first,
      ])
    #expect(doc.bodyHTML.components(separatedBy: first).count == 2)
    #expect(doc.bodyHTML.components(separatedBy: second).count == 2)
    #expect(doc.bodyHTML.contains("images/missing/logo.png"))
    #expect(doc.bodyHTML.contains("https://example.invalid/images/one/logo.png"))
    #expect(doc.bodyHTML.contains("//example.invalid/images/one/logo.png"))
  }

  @Test func normalizesEscapedLocalPathsAndRejectsConflictingAliases() {
    let image = "data:image/png;base64,QUJD"
    let doc = MarkdownSplitPreviewDocumentService.render(
      title: "",
      markdown: "![escaped](./folder/image%20one.png)\n\n![ambiguous](folder/image.png)",
      attachmentDataURLs: [
        "folder/image one.png": image,
        "folder/image.png": image,
        "./folder/image.png": "data:image/png;base64,REVG",
      ])
    #expect(doc.bodyHTML.components(separatedBy: image).count == 2)
    #expect(doc.bodyHTML.contains("src=\"folder/image.png\""))
    #expect(!doc.bodyHTML.contains("base64,REVG"))
  }

  @Test func buildsOfflineShellHTMLAndThemeStylesheets() {
    let lightWarm = MarkdownSplitPreviewTheme(
      isDark: false,
      usesWarmPaper: true,
      fontSize: 17,
      lineSpacing: 8,
      usesSerifBody: true
    )
    let darkPlain = MarkdownSplitPreviewTheme(
      isDark: true,
      usesWarmPaper: false,
      fontSize: 15,
      lineSpacing: 4,
      usesSerifBody: false
    )
    let shell = MarkdownSplitPreviewDocumentService.shellHTML(theme: lightWarm)
    #expect(shell.contains("Content-Security-Policy"))
    #expect(shell.contains("connect-src 'none'"))
    #expect(shell.contains("New York"))

    let darkCSS = MarkdownSplitPreviewDocumentService.stylesheet(for: darkPlain)
    #expect(darkCSS.contains("#1b1c1d"))
    #expect(darkCSS.contains("PingFang SC"))
    #expect(darkCSS.contains(".preview-callout-letter"))
  }

  @Test func rendersJinfangLetterCalloutTitledCodeFenceAndSnippets() {
    let markdown = """
      > [!LETTER] 致读者
      > 见字如面。

      ```rust title="engine/build.mjs" {1,3-5}
      fn main() {}
      ```
      """
    let doc = MarkdownSplitPreviewDocumentService.render(title: "Jinfang 扩展", markdown: markdown)
    #expect(doc.bodyHTML.contains("preview-callout-letter"))
    #expect(doc.bodyHTML.contains("LETTER"))
    #expect(doc.bodyHTML.contains("致读者"))
    #expect(doc.bodyHTML.contains("rust · engine/build.mjs"))

    let edit = MarkdownAdvancedEditingService().formattingEdit(
      in: "见字如面。",
      selectedRange: NSRange(location: 0, length: 5),
      command: .callout(.letter)
    )
    #expect(edit?.replacement.contains("> [!LETTER]") == true)

    let snippetIDs = Set(MarkdownSnippetLibraryService.builtIns.map(\.id))
    #expect(snippetIDs.contains("template-jinfang-note"))
    #expect(snippetIDs.contains("template-jinfang-project"))
    #expect(snippetIDs.contains("snippet-callout-letter"))
    #expect(snippetIDs.contains("snippet-sidenote"))
    #expect(snippetIDs.contains("snippet-titled-code"))
  }
}
