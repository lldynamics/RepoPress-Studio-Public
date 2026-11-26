import Foundation
import PublishingMarkdownCore
import XCTest

final class MarkdownSSGLinkCompletionTests: XCTestCase {
  private let service = MarkdownCursorCompletionService()

  private func sampleArticles() -> [MarkdownCompletionArticle] {
    [
      MarkdownCompletionArticle(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID(),
        title: "Swift Concurrency Guide",
        slug: "swift-concurrency-guide",
        destination: "/posts/swift-concurrency-guide/",
        sourceReference: "@/posts/2026/swift-concurrency-guide.md",
        headings: [
          MarkdownCompletionHeading(title: "Actors", anchor: "actors", level: 2),
          MarkdownCompletionHeading(title: "Sendable Rules", anchor: "sendable-rules", level: 2),
        ]
      ),
      MarkdownCompletionArticle(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID(),
        title: "Hugo Setup",
        slug: "hugo-setup",
        destination: "/posts/hugo-setup/",
        sourceReference: nil,
        headings: []
      ),
    ]
  }

  func testShouldBuildCompletionRecognizesHugoShortcodeDelimiters() {
    let angle = "See {{< ref \"swift"
    XCTAssertTrue(
      service.shouldBuildCompletion(
        in: angle,
        selectedRange: NSRange(location: (angle as NSString).length, length: 0)
      )
    )
    let percent = "See {{% relref \"hugo"
    XCTAssertTrue(
      service.shouldBuildCompletion(
        in: percent,
        selectedRange: NSRange(location: (percent as NSString).length, length: 0)
      )
    )
  }

  func testHugoRefAndRelrefCompletionWithAndWithoutHeadings() throws {
    let articles = sampleArticles()

    let markdown = "Read [guide]({{< ref \"swift"
    let context = try XCTUnwrap(
      service.completion(
        in: markdown,
        selectedRange: NSRange(location: (markdown as NSString).length, length: 0),
        articles: articles
      )
    )
    XCTAssertEqual(context.kind, .internalLink)
    XCTAssertEqual(context.candidates.count, 1)
    let first = try XCTUnwrap(context.candidates.first)
    XCTAssertEqual(first.replacement, "{{< ref \"posts/2026/swift-concurrency-guide.md\" >}}")

    let headingMarkdown = "Read {{% relref \"swift#act\" %}}"
    let cursor = (headingMarkdown as NSString).range(of: "\" %}}").location
    let headingContext = try XCTUnwrap(
      service.completion(
        in: headingMarkdown,
        selectedRange: NSRange(location: cursor, length: 0),
        articles: articles
      )
    )
    XCTAssertEqual(headingContext.candidates.count, 1)
    let headingCandidate = try XCTUnwrap(headingContext.candidates.first)
    XCTAssertEqual(
      headingCandidate.replacement,
      "{{% relref \"posts/2026/swift-concurrency-guide.md#actors\" %}}"
    )
  }

  func testHugoRefFallsBackToDestinationWhenSourceReferenceMissing() throws {
    let articles = sampleArticles()
    let markdown = "Link {{< relref hugo"
    let context = try XCTUnwrap(
      service.completion(
        in: markdown,
        selectedRange: NSRange(location: (markdown as NSString).length, length: 0),
        articles: articles
      )
    )
    let candidate = try XCTUnwrap(context.candidates.first)
    XCTAssertEqual(candidate.replacement, "{{< relref \"posts/hugo-setup\" >}}")
  }

  func testHugoRefIgnoresUnrelatedShortcodesAndClosedTags() {
    let articles = sampleArticles()
    let closed = "Done {{< ref \"swift\" >}} next"
    XCTAssertNil(
      service.completion(
        in: closed,
        selectedRange: NSRange(location: (closed as NSString).length, length: 0),
        articles: articles
      )
    )

    let otherShortcode = "Image {{< figure \"swift"
    XCTAssertNil(
      service.completion(
        in: otherShortcode,
        selectedRange: NSRange(location: (otherShortcode as NSString).length, length: 0),
        articles: articles
      )
    )
  }
}
