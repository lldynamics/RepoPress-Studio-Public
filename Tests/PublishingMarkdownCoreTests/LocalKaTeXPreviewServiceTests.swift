import Testing
@testable import PublishingMarkdownCore

struct LocalKaTeXPreviewServiceTests {
  @Test func rendersCommonFractionAndCommandMarkup() {
    let rendered = LocalKaTeXPreviewService.render("\\frac{a}{b}")

    #expect(rendered.contains("local-katex-inline"))
    #expect(rendered.contains("math-fraction"))
    #expect(rendered.contains("math-numerator\">a</span>"))
    #expect(rendered.contains("math-denominator\">b</span>"))
  }

  @Test func prepareProtectsCodeAndRestoresInlineFormula() {
    let markdown = "正文 $x$\n\n```swift\nlet value = \"$y$\"\n```"
    let prepared = LocalKaTeXPreviewService.prepare(markdown: markdown)

    #expect(prepared.replacements.count == 1)
    #expect(prepared.replacements.first?.isBlock == false)
    #expect(prepared.markdown.contains("$y$"))
    #expect(!prepared.markdown.contains("$x$"))

    let token = prepared.replacements[0].token
    let restored = LocalKaTeXPreviewService.restore(
      renderedHTML: "<p>\(token)</p>",
      replacements: prepared.replacements
    )
    #expect(restored.contains("local-katex-inline"))
    #expect(!restored.contains(token))
  }

  @Test func prepareProtectsCodeAndRestoresDisplayFormula() {
    let markdown = "```\n$$not math$$\n```\n\n$$x^2$$"
    let prepared = LocalKaTeXPreviewService.prepare(markdown: markdown)

    #expect(prepared.replacements.count == 1)
    #expect(prepared.replacements.first?.isBlock == true)
    #expect(prepared.markdown.contains("$$not math$$"))

    let token = prepared.replacements[0].token
    let restored = LocalKaTeXPreviewService.restore(
      renderedHTML: "<p>\(token)</p>\n",
      replacements: prepared.replacements
    )
    #expect(restored.contains("local-katex-display"))
    #expect(!restored.contains(token))
  }

  @Test func standaloneDisplayFormulaRestoresWithRendererWhitespace() throws {
    let prepared = LocalKaTeXPreviewService.prepare(markdown: "$$x^2$$")
    let replacement = try #require(prepared.replacements.first)
    #expect(replacement.isBlock)

    let restored = LocalKaTeXPreviewService.restore(
      renderedHTML: "<div>\n  \(replacement.token) \t\n</div>",
      replacements: prepared.replacements
    )
    #expect(restored == "<div>\n  \(replacement.html) \t\n</div>")
  }

  @Test func renderEscapesUnsupportedFormulaText() {
    let rendered = LocalKaTeXPreviewService.render("a < b & c")

    #expect(rendered.contains("a &lt; b &amp; c"))
    #expect(!rendered.contains("a < b & c"))
  }

  @Test func nestedBraceGroupsDoNotDuplicateSuffixOrBlowUp() {
    let rendered = LocalKaTeXPreviewService.render("{a}+b")
    #expect(rendered.contains("a+b"))

    let nested = LocalKaTeXPreviewService.render("{{a}+b}")
    #expect(nested.contains("a+b"))
    #expect(!nested.contains("a+b+b"))

    let adversarial = String(repeating: "{{}", count: 35) + "a"
    let adversarialRendered = LocalKaTeXPreviewService.render(adversarial)
    #expect(adversarialRendered.contains("a"))
    #expect(adversarialRendered.count < 1_024)
  }

  @Test func distinctFormulaPlaceholdersSurviveDoubleDigitIndicesAndAdjacentDigits() {
    let expressions = (0..<24).map { "变量_\($0)" }
    let markdown = expressions.map { "$\($0)$7" }.joined(separator: "，")
    let expected = expressions.map { LocalKaTeXPreviewService.render($0) + "7" }
      .joined(separator: "，")
    #expect(
      MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(markdown)
        == "<p>\(expected)</p>\n")
  }

  @Test func inlinePlaceholdersBeforeCombiningMarksRetainTheOriginalText() {
    let accent = "\u{0301}"
    let markdown = "$x$\(accent) <b>y</b>\(accent)"
    let html = MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(markdown)
    let formula = LocalKaTeXPreviewService.render("x")
    #expect(html == "<p>\(formula)\(accent) <b>y</b>\(accent)</p>\n")
  }

  @Test func splitPreviewUsesThePreparedSourceForEachFormula() {
    let markdown = #"🧮 \(a_1\) 与 `$hidden$` 及 $b^2$。"#
    let document = MarkdownSplitPreviewDocumentService.render(title: "", markdown: markdown)
    #expect(document.mathItems.map(\.source) == ["b^2", "a_1"])
    for item in document.mathItems {
      let rendered = LocalKaTeXPreviewService.render(item.source)
      #expect(document.bodyHTML.contains("id=\"\(item.id)\">\(rendered)</span>"))
    }
  }

  @Test func nestedCommandArgumentsUseTheSameDepthBudgetAsBraceGroups() {
    let formula =
      String(repeating: #"\sqrt{"#, count: 256) + "<x>&" + String(repeating: "}", count: 256)
    let rendered = LocalKaTeXPreviewService.render(formula)
    #expect(rendered.components(separatedBy: #"class="math-root""#).count - 1 == 65)
    #expect(rendered.contains("&lt;x&gt;&amp;"))
    #expect(!rendered.contains("<x>"))
  }

  @Test func restoreDoesNotInjectHTMLIntoTagAttributes() {
    let prepared = LocalKaTeXPreviewService.prepare(markdown: #"![alt $x$](a.png "t $x$") and $x$"#)
    let token = prepared.replacements[0].token
    let html =
      #"<p><img src="a.png" alt="alt "# + token + #"" title="t "# + token + #""> and "#
      + token + "</p>"
    let restored = LocalKaTeXPreviewService.restore(
      renderedHTML: html,
      replacements: prepared.replacements
    )

    let imageTagEnd = restored.firstIndex(of: ">").flatMap { restored.index(after: $0) }
    let afterFirstTag = imageTagEnd.map { String(restored[$0...]) } ?? restored
    #expect(!afterFirstTag.prefix(45).contains("<span"))
    #expect(restored.contains(#"alt="alt x""#) || restored.contains(#"alt="alt $x$""#))
    #expect(restored.contains(#"title="t x""#) || restored.contains(#"title="t $x$""#))
    #expect(restored.contains("local-katex-inline"))
    #expect(!restored.contains(token))
  }

  @Test func mathTokensCannotBypassHTMLURLOrReservedTokenSanitization() {
    let inputs = [
      #"<a href="$javascript:alert(1)$">Click</a>"#,
      #"[Click]($javascript:alert(1)$)"#,
      #"[Click](<$javascript:alert(1)$>)"#,
      #"<img src="$file:///etc/passwd$"> "#,
      #"[Ref]: $javascript:alert(1)$"#,
    ]
    for input in inputs {
      let html = MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(input)
      #expect(!html.contains(#"href="javascript:"#), "Blocked javascript: in \(input)")
      #expect(!html.contains(#"src="file:"#), "Blocked file: in \(input)")
    }

    let hijack =
      #"<div class="$ preview-code-card $">"#
      + #"<span class="$ preview-code-copy $">Copy</span>"#
      + #"<pre><code>payload</code></pre></div>"#
    let splitDoc = MarkdownSplitPreviewDocumentService.render(title: "", markdown: hijack)
    #expect(!splitDoc.bodyHTML.contains("preview-code-card"))
    #expect(!splitDoc.bodyHTML.contains("preview-code-copy"))
    #expect(!splitDoc.bodyHTML.contains("local-katex"))

    let backslashInput =
      #"<img src="/\evil.example/pixel.png"> "#
      + #"and [x](/\evil.example/phish) and [y](\evil.example)"#
    let backslashHTML = MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(
      backslashInput)
    #expect(!backslashHTML.contains(#"src="/\evil.example"#))
    #expect(!backslashHTML.contains(#"href="/\evil.example"#))
    #expect(!backslashHTML.contains(#"href="\evil.example"#))

    let mathInsideDiv = MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(
      "<div>$E=mc^2$</div>"
    )
    #expect(mathInsideDiv.contains("local-katex-inline"))
  }

  @Test func restoreHandlesMultipleBlockAndInlineReplacementsAndEscapesOperators() {
    let markdown = """
      $$a & b < c > d "e" 'f'$$

      $x_1 + y^2$ and $z_3$

      $$g_4$$
      """
    let html = MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(markdown)
    #expect(html.contains("&amp;"))
    #expect(html.contains("&lt;"))
    #expect(html.contains("&gt;"))
    #expect(html.contains("&quot;"))
    #expect(html.contains("&#39;"))
    #expect(html.contains("local-katex-display"))
    #expect(html.contains("local-katex-inline"))
  }
}
