import Foundation
import PublishingKnowledgeCore
import XCTest

@testable import PersonalSitePublisherMac

final class RSSInspectorContentTests: XCTestCase {
  func testLinksResolveRelativeURLsDecodeEntitiesAndDeduplicate() {
    let article = makeArticle(
      """
      <a href="/guide?q=1&amp;lang=en">Guide &amp; more</a>
      <a href="https://example.com/guide?q=1&amp;lang=en">duplicate</a>
      <a href="../next">Next</a>
      """)
    XCTAssertEqual(
      RSSInspectorContent.links(in: article),
      .available([
        RSSInspectorLink(
          title: "Guide & more", url: URL(string: "https://example.com/guide?q=1&lang=en")!),
        RSSInspectorLink(title: "Next", url: URL(string: "https://example.com/next")!),
      ]))
  }

  func testLinksExcludeFragmentsExecutableSchemesAndCredentials() {
    let extracted = RSSInspectorContent.links(
      in: makeArticle(
        """
        <a href="#heading">Jump</a><a href="javascript:alert(1)">JS</a>
        <a href="file:///etc/passwd">File</a><a href="mailto:a@example.com">Mail</a>
        <a href="https://user:pass@example.com/">Credentials</a>
        <a href="https://example.org/safe">Safe</a>
        """))
    XCTAssertEqual(
      extracted,
      .available([
        RSSInspectorLink(title: "Safe", url: URL(string: "https://example.org/safe")!)
      ]))
  }

  func testLinksAreBoundedAndRejectEntitiesAndOversizedHTML() {
    let html = (0..<60).map { "<a href='/\($0)'>Link</a>" }.joined()
    guard case .available(let links) = RSSInspectorContent.links(in: makeArticle(html)) else {
      return XCTFail("Expected bounded HTML to be parsed")
    }
    XCTAssertEqual(links.count, 50)
    XCTAssertEqual(
      RSSInspectorContent.links(in: makeArticle("<!ENTITY x SYSTEM 'file:///etc/passwd'>")),
      .unavailable(.unsupportedEntity))
    XCTAssertEqual(
      RSSInspectorContent.links(in: makeArticle(String(repeating: "x", count: 2_097_153))),
      .unavailable(.tooLarge))
    XCTAssertEqual(RSSInspectorContent.links(in: makeArticle("<")), .unavailable(.invalidContent))
  }

  func testSummaryIsUsedOnlyWhenBodyIsEmpty() {
    var article = makeArticle("")
    article.summaryHTML = "<a href='/summary'>Summary</a>"
    XCTAssertEqual(
      RSSInspectorContent.links(in: article),
      .available([
        RSSInspectorLink(title: "Summary", url: URL(string: "https://example.com/summary")!)
      ]))
    article.contentHTML = "<p>Body has no links</p>"
    XCTAssertEqual(RSSInspectorContent.links(in: article), .available([]))
    article.summaryHTML = ""
    article.contentHTML = ""
    XCTAssertEqual(RSSInspectorContent.links(in: article), .available([]))
  }

  func testRelationsRequireExplicitSourceTitleOrTagMatch() {
    var article = makeArticle("")
    article.title = "Swift reading notes"
    article.tags = ["Swift"]
    let header = RSSArticleHeader(article: article)
    XCTAssertEqual(
      RSSInspectorContent.relation(
        article: header, title: "Other", tags: [], sourceURL: article.link), .source)
    XCTAssertEqual(
      RSSInspectorContent.relation(
        article: header, title: "Other", tags: ["swift"], sourceURL: nil), .tag)
    XCTAssertEqual(
      RSSInspectorContent.relation(
        article: header, title: "Reading notes", tags: [], sourceURL: nil), .title)
    XCTAssertNil(RSSInspectorContent.relation(article: header, title: "", tags: [], sourceURL: nil))
    XCTAssertNil(
      RSSInspectorContent.relation(
        article: header, title: "Unrelated", tags: ["Other"], sourceURL: nil))
  }

  @MainActor
  func testReaderSelectionIsWindowLocalAndClearedOnArticleChange() {
    let first = RSSReaderPresentationState()
    let second = RSSReaderPresentationState()
    first.selectedArticleID = "one"
    first.selectedReaderText = "Excerpt from one"
    XCTAssertTrue(second.selectedReaderText.isEmpty)
    first.selectedArticleID = "one"
    XCTAssertEqual(first.selectedReaderText, "Excerpt from one")
    first.selectedArticleID = "two"
    first.updateReaderSelection("Late callback from one", articleID: "one")
    XCTAssertTrue(first.selectedReaderText.isEmpty)
    first.updateReaderSelection("Current callback", articleID: "two")
    XCTAssertEqual(first.selectedReaderText, "Current callback")
    first.selectedReaderText = "Excerpt from two"
    first.selectedArticleID = nil
    XCTAssertTrue(first.selectedReaderText.isEmpty)
  }

  private func makeArticle(_ html: String) -> RSSArticle {
    RSSArticle(
      id: "one", feedID: UUID(), title: "Article",
      link: URL(string: "https://example.com/posts/one"), contentHTML: html)
  }
}
