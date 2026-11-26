import Foundation
import PublishingMarkdownCore
import Testing

@Suite("Zola & Jinfang @/ Internal Link Completion Tests")
struct MarkdownZolaLinkCompletionTests {
  private let service = MarkdownCursorCompletionService()

  private var sampleArticles: [MarkdownCompletionArticle] {
    [
      MarkdownCompletionArticle(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        title: "零脚本架构设计",
        slug: "zero-js",
        destination: "/posts/2026/zero-js/",
        sourceReference: "@/posts/2026/zero-js.md",
        headings: [
          MarkdownCompletionHeading(title: "核心原则", anchor: "principles", level: 2),
          MarkdownCompletionHeading(title: "边缘检索", anchor: "edge-search", level: 2),
        ]
      ),
      MarkdownCompletionArticle(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        title: "Front Matter 规范",
        slug: "front-matter",
        destination: "/posts/2026/Front%20Matter/",
        sourceReference: "@/posts/2026/Front Matter.md",
        headings: []
      ),
    ]
  }

  @Test("Completes @/ source paths inside Markdown link destination and consumes closing paren")
  func completesZolaPathInsideMarkdownLink() throws {
    let md = "参见 [设计说明](@/zero)"
    let cursor = (md as NSString).range(of: "zero").location + 4
    let ctx = try #require(
      service.completion(
        in: md,
        selectedRange: NSRange(location: cursor, length: 0),
        articles: sampleArticles
      )
    )
    #expect(ctx.kind == .internalLink)
    let first = try #require(ctx.candidates.first)
    let edit = try #require(service.edit(applying: first, in: md))
    let updated = (md as NSString).replacingCharacters(
      in: edit.replacedRange, with: edit.replacement)
    #expect(updated == "参见 [设计说明](@/posts/2026/zero-js.md)")
  }

  @Test("Wraps @/ source paths containing spaces in angle brackets")
  func wrapsSpaceContainingZolaPathInAngleBrackets() throws {
    let md = "参见 [头信息](@/Front)"
    let cursor = (md as NSString).range(of: "Front").location + 5
    let ctx = try #require(
      service.completion(
        in: md,
        selectedRange: NSRange(location: cursor, length: 0),
        articles: sampleArticles
      )
    )
    let first = try #require(ctx.candidates.first)
    let edit = try #require(service.edit(applying: first, in: md))
    let updated = (md as NSString).replacingCharacters(
      in: edit.replacedRange, with: edit.replacement)
    #expect(updated == "参见 [头信息](<@/posts/2026/Front Matter.md>)")
  }

  @Test("Completes #heading anchors on @/ source links and standalone @/ triggers")
  func completesHeadingAnchorsAndStandaloneZolaRefs() throws {
    let md = "直达 @/zero-js#边缘"
    let cursor = (md as NSString).length
    let ctx = try #require(
      service.completion(
        in: md,
        selectedRange: NSRange(location: cursor, length: 0),
        articles: sampleArticles
      )
    )
    let candidate = try #require(ctx.candidates.first)
    let edit = try #require(service.edit(applying: candidate, in: md))
    let updated = (md as NSString).replacingCharacters(
      in: edit.replacedRange, with: edit.replacement)
    #expect(updated == "直达 [零脚本架构设计 · 边缘检索](@/posts/2026/zero-js.md#edge-search)")
  }
}
