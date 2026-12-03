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
}
