import Foundation
import XCTest

@testable import PublishingMarkdownCore

final class MarkdownCursorWorkflowServicesTests: XCTestCase {
  func testArticleCatalogIsNeededOnlyForCrossDocumentLinkForms() {
    for prefix in ["/ta", "@Note", "～～", "[[#本章", "中文😀[[#"] {
      XCTAssertFalse(
        MarkdownCursorCompletionService.needsArticleCatalog(linePrefix: prefix), prefix)
    }
    for prefix in ["[[", "[[Note#part", "[[#Here]] [[Else", "@/posts/a", "{{< ref ", "{{% relref "]
    {
      XCTAssertTrue(MarkdownCursorCompletionService.needsArticleCatalog(linePrefix: prefix), prefix)
    }
  }

  func testSlashCompletionExposesFourRequiredCommandsAndStaleGuard() throws {
    let service = MarkdownCursorCompletionService()
    let all = try XCTUnwrap(
      service.completion(
        in: "/",
        selectedRange: NSRange(location: 1, length: 0)
      )
    )
    XCTAssertEqual(
      Set(all.candidates.map(\.id)),
      Set(["slash-table", "slash-code", "slash-image", "slash-footnote"])
    )

    let source = "/表"
    let tableContext = try XCTUnwrap(
      service.completion(
        in: source,
        selectedRange: NSRange(location: (source as NSString).length, length: 0)
      )
    )
    let table = try XCTUnwrap(tableContext.candidates.first { $0.id == "slash-table" })
    let edit = try XCTUnwrap(service.edit(applying: table, in: source))
    XCTAssertTrue(edit.replacement.hasPrefix("| 列 1 |"))
    XCTAssertEqual(
      (edit.replacement as NSString).substring(
        with: NSRange(
          location: edit.selectedRange.location - edit.replacedRange.location,
          length: edit.selectedRange.length
        )
      ),
      "列 1"
    )
    XCTAssertNil(service.edit(applying: table, in: "/不同"))
  }

  func testFootnoteCompletionChoosesUnusedNumericIdentifier() throws {
    let markdown = "已有[^2]\n\n/脚注"
    let service = MarkdownCursorCompletionService()
    let context = try XCTUnwrap(
      service.completion(
        in: markdown,
        selectedRange: NSRange(location: (markdown as NSString).length, length: 0)
      )
    )
    let candidate = try XCTUnwrap(context.candidates.first)
    XCTAssertTrue(candidate.replacement.contains("[^3]"))
    XCTAssertTrue(candidate.replacement.contains("[^3]:"))
  }

  func testInternalLinkCompletionHandlesOpenAndClosedWikiSyntax() throws {
    let article = MarkdownCompletionArticle(
      id: UUID(),
      title: "发布流程",
      slug: "publish-flow",
      destination: "/posts/publish-flow/"
    )
    let service = MarkdownCursorCompletionService()
    let openSource = "参见 [[发]]"
    let closingLocation = (openSource as NSString).range(of: "]]").location
    let openContext = try XCTUnwrap(
      service.completion(
        in: openSource,
        selectedRange: NSRange(location: closingLocation, length: 0),
        articles: [article]
      )
    )
    let candidate = try XCTUnwrap(openContext.candidates.first)
    XCTAssertEqual(candidate.expectedText, "[[发]]")
    let edit = try XCTUnwrap(service.edit(applying: candidate, in: openSource))
    let replaced = (openSource as NSString).replacingCharacters(
      in: edit.replacedRange,
      with: edit.replacement
    )
    XCTAssertEqual(replaced, "参见 [发布流程](/posts/publish-flow/)")

    let closedSource = "参见 [[发布流程]]"
    let closed = try XCTUnwrap(
      service.completion(
        in: closedSource,
        selectedRange: NSRange(location: (closedSource as NSString).length, length: 0),
        articles: [article]
      )
    )
    XCTAssertEqual(closed.query, "发布流程")
  }

  func testCodeLanguageCompletionAndCodeBlockSuppression() throws {
    let markdown = "```sw\nlet value = 1\n```"
    let cursor = (markdown as NSString).range(of: "sw").upperBound
    let service = MarkdownCursorCompletionService()
    let context = try XCTUnwrap(
      service.completion(
        in: markdown,
        selectedRange: NSRange(location: cursor, length: 0)
      )
    )
    XCTAssertEqual(context.kind, .codeLanguage)
    let swift = try XCTUnwrap(context.candidates.first { $0.id == "language-swift" })
    let edit = try XCTUnwrap(service.edit(applying: swift, in: markdown))
    XCTAssertEqual(
      (markdown as NSString).replacingCharacters(in: edit.replacedRange, with: edit.replacement),
      "```swift\nlet value = 1\n```"
    )

    let slashInsideFence = "```\n/表格\n```"
    let slashCursor = (slashInsideFence as NSString).range(of: "/表格").upperBound
    XCTAssertNil(
      service.completion(
        in: slashInsideFence,
        selectedRange: NSRange(location: slashCursor, length: 0)
      )
    )
  }

  func testCursorPositionUsesGraphemeColumnAndTracksUTF16Column() throws {
    let markdown = "😀a\r\n二\n"
    let service = MarkdownCursorContextService()
    let lines = service.lineLocations(in: markdown)
    XCTAssertEqual(lines.count, 3)
    XCTAssertEqual(lines.map(\.lineNumber), [1, 2, 3])

    let position = try XCTUnwrap(
      service.position(
        in: markdown,
        selectedRange: NSRange(location: 2, length: 0)
      )
    )
    XCTAssertEqual(position.line, 1)
    XCTAssertEqual(position.column, 2)
    XCTAssertEqual(position.utf16Column, 3)

    let lineTwoEnd = try XCTUnwrap(
      service.jumpTarget(in: markdown, line: 2, column: 2)
    )
    XCTAssertEqual(lineTwoEnd.location, lines[1].contentRange.location + 1)
    XCTAssertNil(service.jumpTarget(in: markdown, line: 4))
  }

  func testFenceMatchingReturnsCounterpartAndUnclosedState() throws {
    let markdown = "正文\n```swift\nlet value = 1\n````   \n结尾"
    let service = MarkdownCursorContextService()
    let match = try XCTUnwrap(service.fenceMatches(in: markdown).first)
    XCTAssertEqual(match.marker, "`")
    XCTAssertEqual(match.markerLength, 3)
    XCTAssertEqual(match.languageHint, "swift")
    XCTAssertEqual(match.openingLine, 2)
    XCTAssertEqual(match.closingLine, 4)
    XCTAssertEqual(match.closingMarkerRange?.length, 4)
    XCTAssertTrue(match.isClosed)
    XCTAssertEqual(
      service.counterpartFenceMarkerRange(
        in: markdown,
        cursorLocation: match.openingMarkerRange.location
      ),
      match.closingMarkerRange
    )

    let unclosed = try XCTUnwrap(
      service.fenceMatches(in: "~~~yaml\nvalue: true").first
    )
    XCTAssertFalse(unclosed.isClosed)
    XCTAssertNil(unclosed.closingLine)
  }
}

extension NSRange {
  var upperBound: Int {
    NSMaxRange(self)
  }
}

extension MarkdownCursorWorkflowServicesTests {
  func testLimitedLinkCompletionPreservesFullCountOrderingAndUTF16Replacement() throws {
    let service = MarkdownCursorCompletionService()
    let articles =
      (1...30).reversed().map {
        MarkdownCompletionArticle(
          id: UUID(), title: "Café 😀 \($0)", slug: "post-\($0)", destination: "/posts/\($0)/")
      } + [
        MarkdownCompletionArticle(
          id: UUID(), title: "An earlier title", slug: "cafe-match", destination: "/elsewhere/")
      ]
    let markdown = "😀 参见 [[ＣＡＦＥ]]"
    let cursor = (markdown as NSString).range(of: "]]").location
    let full = try XCTUnwrap(
      service.completion(
        in: markdown, selectedRange: NSRange(location: cursor, length: 0), articles: articles))
    let limited = try XCTUnwrap(
      service.completion(
        in: markdown, selectedRange: NSRange(location: cursor, length: 0), articles: articles,
        internalLinkCandidateLimit: 12))
    XCTAssertEqual(full.candidates.count, 31, "Explicit calls retain every candidate by default")
    XCTAssertEqual(full.totalCandidateCount, 31)
    XCTAssertEqual(limited.totalCandidateCount, 31)
    XCTAssertEqual(limited.candidates, Array(full.candidates.prefix(12)))
    XCTAssertEqual(full.candidates.first?.title, "Café 😀 1")
    XCTAssertEqual(
      full.candidates.last?.title, "An earlier title", "Title prefixes precede slug matches")
    let candidate = try XCTUnwrap(limited.candidates.first)
    XCTAssertEqual(candidate.expectedText, "[[ＣＡＦＥ]]")
    let edit = try XCTUnwrap(service.edit(applying: candidate, in: markdown))
    XCTAssertEqual(
      (markdown as NSString).replacingCharacters(in: edit.replacedRange, with: edit.replacement),
      "😀 参见 [Café 😀 1](/posts/1/)")
    XCTAssertEqual(
      edit.selectedRange.location,
      edit.replacedRange.location + (edit.replacement as NSString).length)
  }

  func testInternalLinkDisplayLimitLeavesSlashKeyboardCandidatesCompleteAndSuppressesInlineCode()
    throws
  {
    let snippets = (0..<20).map {
      MarkdownSnippet(
        id: "command\($0)", title: "Command \($0)", detail: "", systemImage: "text.alignleft",
        kind: .snippet, markdown: "Body \($0)", shortcut: "command\($0)")
    }
    let service = MarkdownCursorCompletionService()
    let context = try XCTUnwrap(
      service.completion(
        in: "/", selectedRange: NSRange(location: 1, length: 0), snippets: snippets,
        internalLinkCandidateLimit: 12))
    XCTAssertEqual(context.candidates.count, 24)
    XCTAssertEqual(context.totalCandidateCount, 24)
    let article = MarkdownCompletionArticle(id: UUID(), title: "a", slug: "a", destination: "/a/")
    for markdown in ["x [[a]] x", "` [[a]] `"] {
      let result = service.completion(
        in: markdown, selectedRange: NSRange(location: 7, length: 0),
        articles: [article], internalLinkCandidateLimit: 12)
      if markdown.hasPrefix("`") { XCTAssertNil(result) } else { XCTAssertNotNil(result) }
    }
  }

  func testHeadingCompletionPreservesLiteralTrailingHashes() {
    let headings = MarkdownCursorCompletionService.extractHeadings(
      in: "# C#\n## Topic###\n## Topic ###\n### Title #"
    )
    XCTAssertEqual(headings.map(\.title), ["C#", "Topic###", "Topic", "Title"])
  }

  func testKnowledgeMatchesCountTheWholeLibraryButBuildOnlyVisibleCitations() throws {
    let recent = (0..<80).map { index in
      MarkdownCompletionKnowledgeItem(
        id: UUID(), title: "条目 \(index)", subtitle: index < 20 ? "Café 期刊" : "其他来源",
        replacement: "引用 \(index)")
    }
    let exactTitle = MarkdownCompletionKnowledgeItem(
      id: UUID(), title: "Ｃａｆé", subtitle: "旧收藏", replacement: "最早收藏的原文")
    let library = recent + [exactTitle]
    var built: [UUID] = []
    var sourceReads = 0
    func complete(_ markdown: String) -> MarkdownCompletionContext? {
      MarkdownCursorCompletionService().completion(
        in: markdown, selectedRange: NSRange(location: (markdown as NSString).length, length: 0),
        context: nil,
        knowledgeLookup: { query, limit in
          MarkdownCompletionKnowledgeMatches(
            in: library, query: query, limit: limit, title: { $0.title },
            source: { item in
              sourceReads += 1
              return item.subtitle
            },
            makeItem: { item in
              built.append(item.id)
              return item
            })
        })
    }

    let recentMatches = try XCTUnwrap(complete("@"))
    XCTAssertEqual(recentMatches.totalCandidateCount, 81)
    XCTAssertEqual(sourceReads, 0)
    XCTAssertEqual(built, recent.prefix(12).map(\.id))
    XCTAssertEqual(recentMatches.candidates.map(\.title), recent.prefix(12).map(\.title))

    built.removeAll()
    let matches = try XCTUnwrap(complete("参见 @cafe"))
    let expected = [exactTitle] + recent.prefix(11)
    XCTAssertEqual(matches.totalCandidateCount, 21)
    XCTAssertEqual(built, expected.map(\.id))
    XCTAssertEqual(matches.candidates.map(\.replacement), expected.map(\.replacement))
    XCTAssertEqual(matches.candidates.first?.expectedText, "@cafe")

    built.removeAll()
    XCTAssertNil(complete("@没有这份资料"))
    XCTAssertTrue(built.isEmpty)
  }

  func testKnowledgeLookupRunsOnlyForAnActiveProseMention() {
    let service = MarkdownCursorCompletionService()
    for (beforeCursor, afterCursor) in [
      ("prose", ""), ("dev@library", ""), ("@old query", ""),
      ("`@library", "`"), ("```\n@library", "\n```"),
    ] {
      let markdown = beforeCursor + afterCursor
      let completion = service.completion(
        in: markdown,
        selectedRange: NSRange(location: (beforeCursor as NSString).length, length: 0),
        context: nil,
        knowledgeLookup: { _, _ in
          XCTFail("Unexpected library lookup in \(markdown)")
          return MarkdownCompletionKnowledgeMatches(
            in: [MarkdownCompletionKnowledgeItem](), query: "", limit: 12,
            title: { $0.title }, source: \.subtitle, makeItem: { $0 })
        })
      XCTAssertNil(completion)
    }
  }

  func testKnowledgeCandidateRetainsTheCitedVersionAndExcerptAcrossLibraryUpdates() throws {
    let service = MarkdownCursorCompletionService()
    let documentID = UUID()
    let originalRevision = UUID()
    let newerRevision = UUID()
    func suggestion(revision: UUID, quote: String?) throws -> MarkdownCompletionCandidate {
      let item = MarkdownCompletionKnowledgeItem(
        id: documentID, title: "资料", subtitle: "摘录", replacement: quote ?? "《资料》",
        revisionID: revision, quotedExcerpt: quote)
      return try XCTUnwrap(
        service.completion(
          in: "@资料", selectedRange: NSRange(location: 3, length: 0),
          knowledgeItems: [item])?.candidates.first)
    }

    let selected = try suggestion(revision: originalRevision, quote: "先前版本的引用原文")
    let refreshed = try suggestion(revision: newerRevision, quote: nil)
    XCTAssertEqual(selected.id, refreshed.id)
    let original = try XCTUnwrap(selected.knowledgeReference)
    XCTAssertEqual(original.documentID, documentID)
    XCTAssertEqual(original.revisionID, originalRevision)
    XCTAssertEqual(original.quotedExcerpt, "先前版本的引用原文")
    let latest = try XCTUnwrap(refreshed.knowledgeReference)
    XCTAssertEqual(latest.revisionID, newerRevision)
    XCTAssertNil(latest.quotedExcerpt)
  }

  func testSlashTriggerInListsQuotesAndExtendedHeadingKnowledgeAndAssetCompletions() throws {
    let service = MarkdownCursorCompletionService()

    for line in ["  - /表", "1. /表", "- [ ] /表", "> /表"] {
      let caret = (line as NSString).length
      XCTAssertTrue(
        service.shouldBuildCompletion(in: line, selectedRange: NSRange(location: caret, length: 0))
      )
      let ctx = try XCTUnwrap(
        service.completion(in: line, selectedRange: NSRange(location: caret, length: 0))
      )
      XCTAssertEqual(ctx.kind, .slashCommand)
      XCTAssertEqual(ctx.candidates.first?.id, "slash-table")
    }

    // Heading extraction & same-document [[#anchor completion (ignoring fenced code # comments).
    let docWithHeadings = """
      # 架构总览
      ```bash
      # shell comment
      ```
      ## 性能优化
      ## 性能优化
      参见 [[#性能]]
      """
    let extracted = MarkdownCursorCompletionService.extractHeadings(in: docWithHeadings)
    XCTAssertEqual(extracted.map(\.anchor), ["架构总览", "性能优化", "性能优化-1"])

    let localAnchorCursor = (docWithHeadings as NSString).range(of: "]]").location
    let localAnchorCtx = try XCTUnwrap(
      service.completion(
        in: docWithHeadings,
        selectedRange: NSRange(location: localAnchorCursor, length: 0)
      )
    )
    XCTAssertEqual(localAnchorCtx.candidates.map(\.detail), ["#性能优化", "#性能优化-1"])

    // Cross-article [[article#heading completion.
    let targetArticle = MarkdownCompletionArticle(
      id: UUID(),
      title: "编辑器指南",
      slug: "editor-guide",
      destination: "/posts/editor-guide/",
      headings: [MarkdownCompletionHeading(title: "快捷键一览", anchor: "快捷键一览", level: 2)]
    )
    let crossMarkdown = "详见 [[编辑器#快捷]]"
    let crossCursor = (crossMarkdown as NSString).range(of: "]]").location
    let crossCtx = try XCTUnwrap(
      service.completion(
        in: crossMarkdown,
        selectedRange: NSRange(location: crossCursor, length: 0),
        articles: [targetArticle]
      )
    )
    XCTAssertEqual(
      crossCtx.candidates.first?.replacement,
      "[编辑器指南 · 快捷键一览](/posts/editor-guide/#快捷键一览)"
    )

    // @ Knowledge reference completion & email suppression.
    let noteID = UUID()
    let knowledgeItems = [
      MarkdownCompletionKnowledgeItem(
        id: noteID,
        title: "TextKit 2 渲染笔记",
        subtitle: "技术摘录",
        replacement: "[TextKit 2 渲染笔记](https://example.com/textkit2)"
      )
    ]
    let knowledgeMarkdown = "参考 @TextKit"
    let knowledgeCtx = try XCTUnwrap(
      service.completion(
        in: knowledgeMarkdown,
        selectedRange: NSRange(location: (knowledgeMarkdown as NSString).length, length: 0),
        knowledgeItems: knowledgeItems
      )
    )
    XCTAssertEqual(knowledgeCtx.kind, .knowledgeReference)
    XCTAssertEqual(
      knowledgeCtx.candidates.first?.replacement,
      "[TextKit 2 渲染笔记](https://example.com/textkit2)"
    )
    let emailMarkdown = "联系 dev@TextKit"
    XCTAssertNil(
      service.completion(
        in: emailMarkdown,
        selectedRange: NSRange(location: (emailMarkdown as NSString).length, length: 0),
        knowledgeItems: knowledgeItems
      )
    )

    // ![alt]() asset path completion consuming auto-paired ')' cleanly.
    let assets = [
      MarkdownCompletionAsset(
        path: "images/cover-hero.webp",
        displayName: "cover-hero.webp",
        altText: "架构图"
      )
    ]
    let pairedImage = "![架构图]()"
    let insideParens = (pairedImage as NSString).length - 1
    let assetCtx = try XCTUnwrap(
      service.completion(
        in: pairedImage,
        selectedRange: NSRange(location: insideParens, length: 0),
        assets: assets
      )
    )
    XCTAssertEqual(assetCtx.kind, .assetPath)
    let assetCandidate = try XCTUnwrap(assetCtx.candidates.first)
    let assetEdit = try XCTUnwrap(service.edit(applying: assetCandidate, in: pairedImage))
    XCTAssertEqual(
      (pairedImage as NSString).replacingCharacters(
        in: assetEdit.replacedRange,
        with: assetEdit.replacement
      ),
      "![架构图](images/cover-hero.webp)"
    )
  }
}
