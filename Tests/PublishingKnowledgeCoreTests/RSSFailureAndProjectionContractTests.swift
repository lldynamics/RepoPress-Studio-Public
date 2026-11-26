import Foundation
import XCTest

@testable import PublishingKnowledgeCore

final class RSSFailureAndProjectionContractTests: XCTestCase {
  func testTransportErrorsMapToActionableRetryCategoriesWithoutNetworkRequests() {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let cases: [(URLError.Code, RSSFeedIssueCategory, RSSFeedRetryStrategy, RSSFeedIssueStage)] = [
      (.badURL, .invalidAddress, .requiresAction, .validation),
      (.unsupportedURL, .invalidAddress, .requiresAction, .validation),
      (.notConnectedToInternet, .offline, .automatic, .transport),
      (.networkConnectionLost, .offline, .automatic, .transport),
      (.cannotFindHost, .dnsFailure, .automatic, .transport),
      (.dnsLookupFailed, .dnsFailure, .automatic, .transport),
      (.timedOut, .timeout, .automatic, .transport),
      (.secureConnectionFailed, .tlsFailure, .requiresAction, .transport),
      (.serverCertificateUntrusted, .tlsFailure, .requiresAction, .transport),
      (.cancelled, .cancelled, .none, .transport),
      (.cannotDecodeContentData, .unknown, .automatic, .transport),
    ]
    for (code, category, retry, stage) in cases {
      let issue = RSSFeedIssue.from(error: URLError(code), occurredAt: date)
      XCTAssertEqual(issue.category, category)
      XCTAssertEqual(issue.retryStrategy, retry)
      XCTAssertEqual(issue.stage, stage)
      XCTAssertEqual(issue.occurredAt, date)
      XCTAssertFalse(issue.userMessage.isEmpty)
      XCTAssertNotNil(issue.technicalDetail)
    }
    let cancelled = RSSFeedIssue.from(error: CancellationError(), occurredAt: date)
    XCTAssertEqual(cancelled.category, .cancelled)
    XCTAssertFalse(cancelled.shouldRetryAutomatically)
    let fallback = RSSFeedIssue.from(
      error: NSError(
        domain: "offline-fixture", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "isolated failure"]),
      stage: .discovery, occurredAt: date)
    XCTAssertEqual(fallback.stage, .discovery)
    XCTAssertEqual(fallback.category, .unknown)
    XCTAssertEqual(fallback.technicalDetail, "isolated failure")
  }

  func testHTTPFailurePoliciesPreserveServerRetryDateAndHumanActionRequirements() {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let retryAt = date.addingTimeInterval(120)
    for status in [408, 429, 500, 503, 599] {
      let issue = RSSFeedIssue.http(statusCode: status, retryAt: retryAt, occurredAt: date)
      XCTAssertEqual(issue.stage, .response)
      XCTAssertEqual(issue.retryStrategy, .afterDate)
      XCTAssertEqual(issue.retryAt, retryAt)
      XCTAssertTrue(issue.shouldRetryAutomatically)
      XCTAssertEqual(issue.technicalDetail, "HTTP \(status)")
    }
    for (status, category) in [
      (401, RSSFeedIssueCategory.authenticationRequired), (403, .permissionDenied),
      (404, .notFound), (410, .gone),
    ] {
      let issue = RSSFeedIssue.http(statusCode: status, occurredAt: date)
      XCTAssertEqual(issue.category, category)
      XCTAssertEqual(issue.retryStrategy, .requiresAction)
      XCTAssertFalse(issue.shouldRetryAutomatically)
    }
    let unusual = RSSFeedIssue.http(
      statusCode: 418, technicalDetail: "fixture teapot", occurredAt: date)
    XCTAssertEqual(unusual.category, .httpFailure)
    XCTAssertEqual(unusual.retryStrategy, .manual)
    XCTAssertEqual(unusual.technicalDetail, "fixture teapot")
  }

  func testReaderErrorsKeepTypedStagesAndWrappedIssuesPreserveOriginalDetails() throws {
    let cases: [(RSSReaderError, RSSFeedIssueStage, RSSFeedIssueCategory)] = [
      (.unsupportedFeedURL, .validation, .unsupportedAddress),
      (.privateNetworkAccessDenied, .validation, .permissionDenied),
      (.network("transport fixture"), .transport, .unknown),
      (.invalidHTTPResponse, .response, .invalidResponse),
      (.emptyFeed, .parsing, .emptyFeed),
      (.invalidOPML("OPML fixture"), .parsing, .invalidContent),
      (.noOPMLFeeds, .parsing, .emptyFeed),
      (.persistence("storage fixture"), .persistence, .storage),
    ]
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    for (error, stage, category) in cases {
      let issue = RSSFeedIssue.from(error: error, occurredAt: date)
      XCTAssertEqual(issue.stage, stage)
      XCTAssertEqual(issue.category, category)
      XCTAssertEqual(issue.occurredAt, date)
      XCTAssertFalse(issue.userMessage.isEmpty)
      XCTAssertEqual(RSSFeedIssue.from(error: RSSFeedIssueError(issue)), issue)
      XCTAssertEqual(RSSFeedIssueError(issue).errorDescription, issue.userMessage)
    }
    let issue = RSSFeedIssue(
      stage: .response, category: .rateLimited, retryStrategy: .afterDate,
      userMessage: "  " + String(repeating: "m", count: 1_100),
      technicalDetail: String(repeating: "t", count: 4_100) + "  ", occurredAt: date)
    XCTAssertEqual(issue.userMessage.count, 1_000)
    XCTAssertEqual(issue.technicalDetail?.count, 4_000)
    XCTAssertEqual(issue.retryStrategy, .automatic)
    XCTAssertEqual(
      try JSONDecoder().decode(RSSFeedIssue.self, from: JSONEncoder().encode(issue)), issue)
  }

  func testHeaderCompatibilityProjectionDropsPayloadButPreservesIdentityAndReadingState() throws {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let original = RSSArticle(
      id: "projection", feedID: UUID(), title: "Title",
      link: try XCTUnwrap(URL(string: "https://example.com/article")),
      author: "Author", publishedAt: date, summaryHTML: "summary",
      contentHTML: String(repeating: "word ", count: 441),
      webPageSnapshotHTML: "private payload", fetchedAt: date, readAt: date, isStarred: true,
      tags: ["tag"])
    XCTAssertEqual(original.estimatedReadingMinutes, 3)
    let header = RSSArticleHeader(article: original)
    let projected = RSSArticle(header: header)
    XCTAssertEqual(projected.id, original.id)
    XCTAssertEqual(projected.feedID, original.feedID)
    XCTAssertEqual(projected.title, original.title)
    XCTAssertEqual(projected.link, original.link)
    XCTAssertEqual(projected.author, original.author)
    XCTAssertEqual(projected.publishedAt, original.publishedAt)
    XCTAssertEqual(projected.readAt, original.readAt)
    XCTAssertTrue(projected.isStarred)
    XCTAssertEqual(projected.tags, ["tag"])
    XCTAssertEqual(projected.contentHTML, "")
    XCTAssertNil(projected.webPageSnapshotHTML)
    XCTAssertEqual(projected.readableSummary, "summary")
    let empty = RSSArticle(id: "empty", feedID: original.feedID, title: "Empty")
    XCTAssertEqual(empty.estimatedReadingMinutes, 1)
    let cjk = RSSArticle(
      id: "cjk", feedID: original.feedID, title: "中文",
      contentHTML: String(repeating: "中", count: 441))
    XCTAssertEqual(cjk.estimatedReadingMinutes, 3)
  }
}
