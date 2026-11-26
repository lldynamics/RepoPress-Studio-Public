import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownCodeSyntaxHighlighterTests: XCTestCase {
  func testCanonicalLanguageNormalizesCommonFenceAliases() {
    XCTAssertEqual(
      MarkdownCodeSyntaxHighlighter.canonicalLanguage("js title=\"app.js\""), "javascript")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("TSX"), "typescript")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("py"), "python")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("rb"), "ruby")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("rs"), "rust")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("kt"), "kotlin")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("zsh"), "bash")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("yml"), "yaml")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("c++"), "cpp")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("h"), "c")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("c#"), "csharp")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("objective-c"), "objc")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("svg"), "html")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("scss"), "css")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage("md"), "markdown")
    XCTAssertEqual(MarkdownCodeSyntaxHighlighter.canonicalLanguage(nil), "")
  }

  func testHighlightsSwiftRustAndTypeScriptTokens() {
    let swiftCode = """
      @MainActor
      struct ArticleCard: View {
        // Line comment
        /* Block comment */
        let count = 0x2A
        let note = \"\"\"
        multiline \"escaped\"
        \"\"\"
      }
      """
    let swiftTokens = MarkdownCodeSyntaxHighlighter.tokens(in: swiftCode, language: "swift")
    XCTAssertTrue(swiftTokens.contains(.init(text: "@MainActor", kind: .attribute)))
    XCTAssertTrue(swiftTokens.contains(.init(text: "struct", kind: .keyword)))
    XCTAssertTrue(swiftTokens.contains(.init(text: "ArticleCard", kind: .type)))
    XCTAssertTrue(swiftTokens.contains(.init(text: "// Line comment", kind: .comment)))
    XCTAssertTrue(swiftTokens.contains(.init(text: "/* Block comment */", kind: .comment)))
    XCTAssertTrue(swiftTokens.contains(.init(text: "0x2A", kind: .number)))
    XCTAssertTrue(swiftTokens.contains { $0.kind == .string && $0.text.contains("multiline") })

    let rustCode = "#[derive(Debug)]\nfn main() { let x = 1; }"
    let rustTokens = MarkdownCodeSyntaxHighlighter.tokens(in: rustCode, language: "rs")
    XCTAssertTrue(rustTokens.contains(.init(text: "#[derive(Debug)]", kind: .attribute)))
    XCTAssertTrue(rustTokens.contains(.init(text: "fn", kind: .keyword)))

    let tsCode = "const msg = `hello world`;"
    let tsTokens = MarkdownCodeSyntaxHighlighter.tokens(in: tsCode, language: "ts")
    XCTAssertTrue(tsTokens.contains(.init(text: "const", kind: .keyword)))
    XCTAssertTrue(tsTokens.contains(.init(text: "`hello world`", kind: .string)))
  }

  func testHighlightsPythonShellJSONYAMLMetaMarkupCSSAndSQL() {
    let pyCode = "# py\ndef compute():\n  '''doc'''\n  return True"
    let pyTokens = MarkdownCodeSyntaxHighlighter.tokens(in: pyCode, language: "py")
    XCTAssertTrue(pyTokens.contains(.init(text: "# py", kind: .comment)))
    XCTAssertTrue(pyTokens.contains(.init(text: "def", kind: .keyword)))
    XCTAssertTrue(pyTokens.contains(.init(text: "'''doc'''", kind: .string)))
    XCTAssertTrue(pyTokens.contains(.init(text: "True", kind: .keyword)))

    let shCode = "export PATH=\"$HOME/bin:${USER}\""
    let shTokens = MarkdownCodeSyntaxHighlighter.tokens(in: "echo $HOME ${USER}", language: "sh")
    _ = shCode
    XCTAssertTrue(shTokens.contains(.init(text: "echo", kind: .keyword)))
    XCTAssertTrue(shTokens.contains(.init(text: "$HOME", kind: .attribute)))
    XCTAssertTrue(shTokens.contains(.init(text: "${USER}", kind: .attribute)))

    let jsonCode = "{\"enabled\": true, \"title\": \"RepoPress\", \"port\": -8080, \"empty\": null}"
    let jsonTokens = MarkdownCodeSyntaxHighlighter.tokens(in: jsonCode, language: "json")
    XCTAssertTrue(jsonTokens.contains(.init(text: "\"enabled\"", kind: .attribute)))
    XCTAssertTrue(jsonTokens.contains(.init(text: "true", kind: .keyword)))
    XCTAssertTrue(jsonTokens.contains(.init(text: "\"RepoPress\"", kind: .string)))
    XCTAssertTrue(jsonTokens.contains(.init(text: "-8080", kind: .number)))
    XCTAssertTrue(jsonTokens.contains(.init(text: "null", kind: .keyword)))

    let yamlCode = "[server]\nhost: 'localhost' # local\nport: 3000\nenabled: yes"
    let yamlTokens = MarkdownCodeSyntaxHighlighter.tokens(in: yamlCode, language: "yaml")
    XCTAssertTrue(yamlTokens.contains(.init(text: "[server]", kind: .type)))
    XCTAssertTrue(yamlTokens.contains(.init(text: "host", kind: .attribute)))
    XCTAssertTrue(yamlTokens.contains(.init(text: "'localhost'", kind: .string)))
    XCTAssertTrue(yamlTokens.contains(.init(text: "# local", kind: .comment)))
    XCTAssertTrue(yamlTokens.contains(.init(text: "3000", kind: .number)))
    XCTAssertTrue(yamlTokens.contains(.init(text: "yes", kind: .keyword)))

    let htmlCode = "<!-- note --><div class=\"card\">Hi</div>"
    let htmlTokens = MarkdownCodeSyntaxHighlighter.tokens(in: htmlCode, language: "html")
    XCTAssertTrue(htmlTokens.contains(.init(text: "<!-- note -->", kind: .comment)))
    XCTAssertTrue(htmlTokens.contains(.init(text: "<div", kind: .keyword)))
    XCTAssertTrue(htmlTokens.contains(.init(text: "class", kind: .attribute)))
    XCTAssertTrue(htmlTokens.contains(.init(text: "\"card\"", kind: .string)))

    let cssCode = "/* base */ @media screen { color: #ff00aa; width: 16px; content: \"ok\"; }"
    let cssTokens = MarkdownCodeSyntaxHighlighter.tokens(in: cssCode, language: "css")
    XCTAssertTrue(cssTokens.contains(.init(text: "/* base */", kind: .comment)))
    XCTAssertTrue(cssTokens.contains(.init(text: "@media", kind: .keyword)))
    XCTAssertTrue(cssTokens.contains(.init(text: "color", kind: .attribute)))
    XCTAssertTrue(cssTokens.contains(.init(text: "#ff00aa", kind: .number)))
    XCTAssertTrue(cssTokens.contains(.init(text: "16px", kind: .number)))

    let sqlCode = "-- query\nSELECT id FROM posts WHERE published = true LIMIT 5"
    let sqlTokens = MarkdownCodeSyntaxHighlighter.tokens(in: sqlCode, language: "sql")
    XCTAssertTrue(sqlTokens.contains(.init(text: "-- query", kind: .comment)))
    XCTAssertTrue(sqlTokens.contains(.init(text: "SELECT", kind: .keyword)))
    XCTAssertTrue(sqlTokens.contains(.init(text: "FROM", kind: .keyword)))
    XCTAssertTrue(sqlTokens.contains(.init(text: "5", kind: .number)))
  }

  func testHighlightedHTMLSupportsCSSClassesInlinePaletteAndEscapesUntrustedTags() {
    let source = "let tag = \"<script>&\" // x"
    let cssHTML = MarkdownCodeSyntaxHighlighter.highlightedHTML(
      for: source,
      language: "swift",
      mode: .cssClasses
    )
    XCTAssertTrue(cssHTML.contains("<span class=\"tok-kw\">let</span>"))
    XCTAssertTrue(cssHTML.contains("&lt;script&gt;&amp;"))
    XCTAssertFalse(cssHTML.contains("<script>"))

    let inlineHTML = MarkdownCodeSyntaxHighlighter.highlightedHTML(
      for: source,
      language: "swift",
      mode: .inlineStyles(.atomOneDark)
    )
    XCTAssertTrue(inlineHTML.contains("style=\"color: #c678dd;\">let</span>"))
    XCTAssertTrue(inlineHTML.contains("style=\"color: #98c379;\">"))
  }

  func testUTF16TokenRunsClipToViewportAndWindowLargeCodeBlocks() {
    let doc = "前缀\n```swift\nlet value = 42\n```\n后缀" as NSString
    let blockRange = doc.range(of: "```swift\nlet value = 42\n```")
    let runs = MarkdownCodeSyntaxHighlighter.utf16TokenRuns(
      in: doc,
      fencedBlockRange: blockRange,
      clipTo: NSRange(location: 0, length: doc.length)
    )
    XCTAssertTrue(
      runs.contains { $0.kind == .attribute && doc.substring(with: $0.range) == "swift" })
    XCTAssertTrue(runs.contains { $0.kind == .keyword && doc.substring(with: $0.range) == "let" })
    XCTAssertTrue(runs.contains { $0.kind == .number && doc.substring(with: $0.range) == "42" })

    // Verify large block (>16_384 UTF-16) windowing works cleanly.
    let repeatedBody = Array(repeating: "let item = 100", count: 1_300).joined(separator: "\n")
    let largeDoc = "```swift\n\(repeatedBody)\n```" as NSString
    let fullLargeRange = NSRange(location: 0, length: largeDoc.length)
    let viewport = NSRange(location: 9_000, length: 120)
    let windowedRuns = MarkdownCodeSyntaxHighlighter.utf16TokenRuns(
      in: largeDoc,
      fencedBlockRange: fullLargeRange,
      clipTo: viewport
    )
    XCTAssertFalse(windowedRuns.isEmpty)
    XCTAssertTrue(
      windowedRuns.allSatisfy {
        $0.range.location >= viewport.location && NSMaxRange($0.range) <= NSMaxRange(viewport)
      }
    )
  }
}
