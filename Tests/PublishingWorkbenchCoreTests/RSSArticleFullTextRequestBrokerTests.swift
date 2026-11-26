import Foundation
import XCTest
import os

@testable import PublishingKnowledgeCore

final class RSSArticleFullTextRequestBrokerTests: XCTestCase {
  private enum TestError: Error { case expected }

  private actor Probe {
    var callCount = 0
    var activeCount = 0
    var maximumActiveCount = 0
    var activeCountByHost: [String: Int] = [:]
    var maximumActiveCountByHost: [String: Int] = [:]
    var hasReachedTwoConcurrentRequests = false
    var concurrencyWaiters: [CheckedContinuation<Void, Never>] = []

    func start(host: String) {
      callCount += 1
      activeCount += 1
      activeCountByHost[host, default: 0] += 1
      maximumActiveCount = max(maximumActiveCount, activeCount)
      maximumActiveCountByHost[host] = max(
        maximumActiveCountByHost[host] ?? 0,
        activeCountByHost[host] ?? 0
      )
    }

    func finish(host: String) {
      activeCount -= 1
      activeCountByHost[host, default: 1] -= 1
    }

    func startAndWaitForTwo(host: String) async {
      start(host: host)
      if activeCount >= 2 {
        hasReachedTwoConcurrentRequests = true
        let waiters = concurrencyWaiters
        concurrencyWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
      } else if !hasReachedTwoConcurrentRequests {
        await withCheckedContinuation { continuation in
          concurrencyWaiters.append(continuation)
        }
      }
    }
  }

  func testDeduplicatesConcurrentRequestsForTheSameArticle() async throws {
    let events = OSAllocatedUnfairLock<[RSSFullTextRequestDiagnostic]>(initialState: [])
    let broker = RSSArticleFullTextRequestBroker { event in
      events.withLock { $0.append(event) }
    }
    let probe = Probe()

    async let first = broker.perform(articleID: "same", host: "example.com") {
      await probe.start(host: "example.com")
      try await Task.sleep(for: .milliseconds(50))
      await probe.finish(host: "example.com")
      return Self.record(articleID: "same")
    }
    async let second = broker.perform(articleID: "same", host: "example.com") {
      await probe.start(host: "example.com")
      try await Task.sleep(for: .milliseconds(50))
      await probe.finish(host: "example.com")
      return Self.record(articleID: "same")
    }

    let records = try await [first, second]
    XCTAssertEqual(records.map(\.articleID), ["same", "same"])
    let callCount = await probe.callCount
    XCTAssertEqual(callCount, 1)
    let diagnostics = await broker.diagnostics
    XCTAssertEqual(diagnostics.completedCount, 1)
    XCTAssertEqual(diagnostics.lastEvent?.outcome.rawValue, "ready")
    XCTAssertEqual(events.withLock { $0.count }, 1)
  }

  func testLimitsGlobalAndPerHostConcurrency() async throws {
    let broker = RSSArticleFullTextRequestBroker(
      maximumConcurrentRequests: 2,
      maximumConcurrentRequestsPerHost: 1
    )
    let probe = Probe()

    async let first = Self.run(
      broker: broker,
      probe: probe,
      articleID: "first",
      host: "one.example"
    )
    async let second = Self.run(
      broker: broker,
      probe: probe,
      articleID: "second",
      host: "one.example"
    )
    async let third = Self.run(
      broker: broker,
      probe: probe,
      articleID: "third",
      host: "two.example"
    )

    _ = try await [first, second, third]
    let maximumActiveCount = await probe.maximumActiveCount
    let maximumActiveCountByHost = await probe.maximumActiveCountByHost
    XCTAssertEqual(maximumActiveCount, 2)
    XCTAssertEqual(maximumActiveCountByHost["one.example"], 1)
    XCTAssertEqual(maximumActiveCountByHost["two.example"], 1)
  }

  func testFailureClearsInFlightEntryForRetry() async throws {
    let broker = RSSArticleFullTextRequestBroker()
    let probe = Probe()

    do {
      _ = try await broker.perform(articleID: "retry", host: "example.com") {
        await probe.start(host: "example.com")
        await probe.finish(host: "example.com")
        throw TestError.expected
      }
      XCTFail("首次请求应失败")
    } catch TestError.expected {
      // Expected.
    }

    let retried = try await broker.perform(articleID: "retry", host: "example.com") {
      await probe.start(host: "example.com")
      await probe.finish(host: "example.com")
      return Self.record(articleID: "retry")
    }

    XCTAssertEqual(retried.status, .ready)
    let callCount = await probe.callCount
    XCTAssertEqual(callCount, 2)
  }

  func testDiagnosticsClassifyFailureAndCancellationAndCountRetryAttempts() async throws {
    let events = OSAllocatedUnfairLock<[RSSFullTextRequestDiagnostic]>(initialState: [])
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let broker = RSSArticleFullTextRequestBroker { event in
      events.withLock { $0.append(event) }
    }

    do {
      _ = try await broker.perform(articleID: "retry", host: "example.com") {
        attempts.withLock { $0 += 1 }
        throw RSSReaderError.network("retry-sensitive-error")
      }
      XCTFail("首次请求应失败")
    } catch let error as RSSReaderError {
      XCTAssertEqual(error, .network("retry-sensitive-error"))
    }

    do {
      _ = try await broker.perform(articleID: "cancel", host: "example.com") {
        throw CancellationError()
      }
      XCTFail("取消的请求应抛出 CancellationError")
    } catch is CancellationError {
      // Expected.
    }

    let retried = try await broker.perform(articleID: "retry", host: "example.com") {
      attempts.withLock { $0 += 1 }
      return Self.record(articleID: "retry")
    }

    XCTAssertEqual(retried.status, .ready)
    XCTAssertEqual(attempts.withLock { $0 }, 2)
    let diagnostics = await broker.diagnostics
    XCTAssertEqual(diagnostics.completedCount, 3)
    XCTAssertEqual(diagnostics.failureCount, 1)
    XCTAssertEqual(diagnostics.cancellationCount, 1)
    XCTAssertEqual(
      events.withLock { $0.map { $0.outcome.rawValue } },
      ["networkFailure", "cancelled", "ready"]
    )
  }

  func testDiagnosticErrorClassificationCoversRSSAndURLFailures() {
    let cases: [(any Error, String)] = [
      (RSSReaderError.network("network detail"), "networkFailure"),
      (RSSReaderError.invalidHTTPResponse, "networkFailure"),
      (RSSReaderError.httpStatus(503), "httpFailure"),
      (RSSReaderError.persistence("disk detail"), "persistenceFailure"),
      (RSSReaderError.invalidFeedURL, "otherFailure"),
      (URLError(.cancelled), "cancelled"),
      (URLError(.timedOut), "networkFailure"),
      (TestError.expected, "otherFailure"),
    ]

    for (error, expectedOutcome) in cases {
      XCTAssertEqual(
        RSSFullTextRequestDiagnostic.outcome(for: error).rawValue,
        expectedOutcome,
        "Unexpected classification for \(type(of: error))"
      )
    }
  }

  func testDiagnosticEventExcludesSourceURLBodyAndRawErrorMessage() async throws {
    let events = OSAllocatedUnfairLock<[RSSFullTextRequestDiagnostic]>(initialState: [])
    let broker = RSSArticleFullTextRequestBroker { event in
      events.withLock { $0.append(event) }
    }
    let sourceURL = try XCTUnwrap(
      URL(string: "https://example.com/private-article?token=secret-url-token"))
    let privateBody = "private article body secret-body-marker"
    let rawError = "origin response included secret-error-marker"

    do {
      _ = try await broker.perform(
        articleID: "private-article-guid",
        host: "example.com",
        sourceURL: sourceURL
      ) {
        _ = privateBody
        throw RSSReaderError.network(rawError)
      }
      XCTFail("Expected the simulated network failure")
    } catch let error as RSSReaderError {
      XCTAssertEqual(error, .network(rawError))
    }

    let event = try XCTUnwrap(events.withLock { $0.last })
    let publicDiagnostic = "\(event) \(event.logMessage)"
    for sensitiveValue in [sourceURL.absoluteString, privateBody, rawError, "private-article-guid"]
    {
      XCTAssertFalse(publicDiagnostic.contains(sensitiveValue))
    }
    XCTAssertEqual(event.outcome.rawValue, "networkFailure")
  }

  func testSummaryRetainsOnlyBoundedCountersAndMostRecentEvent() async throws {
    let broker = RSSArticleFullTextRequestBroker()
    var lastRequestID: UUID?

    for index in 0..<12 {
      _ = try await broker.perform(articleID: "article-\(index)", host: "example.com") {
        Self.record(articleID: "article-\(index)")
      }
      lastRequestID = await broker.diagnostics.lastEvent?.requestID
    }

    let summary = await broker.diagnostics
    XCTAssertEqual(summary.completedCount, 12)
    XCTAssertEqual(summary.lastEvent?.requestID, lastRequestID)
  }

  func testReturnedRejectionAndFailureRemainDistinctFromSuccessfulExtraction() async throws {
    let broker = RSSArticleFullTextRequestBroker()
    let rejected = try await broker.perform(articleID: "rejected", host: "example.com") {
      .rejected(articleID: "rejected", failureMessage: "private rejection reason")
    }
    let first = await broker.diagnostics
    XCTAssertEqual(rejected.status, .rejected)
    XCTAssertEqual(first.rejectionCount, 1)
    XCTAssertEqual(first.failureCount, 0)
    XCTAssertEqual(first.lastEvent?.outcome, .rejected)

    let failed = try await broker.perform(articleID: "failed", host: "example.com") {
      .failed(articleID: "failed", failureMessage: "private extraction reason")
    }
    let final = await broker.diagnostics
    XCTAssertEqual(failed.status, .failed)
    XCTAssertEqual(final.completedCount, 2)
    XCTAssertEqual(final.rejectionCount, 1)
    XCTAssertEqual(final.failureCount, 1)
    XCTAssertEqual(final.lastEvent?.outcome, .otherFailure)
    XCTAssertNotEqual(first.lastEvent?.requestID, final.lastEvent?.requestID)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(final.lastEvent).durationMilliseconds, 0)
  }

  func testDoesNotDeduplicateWhenSameGUIDMovesToAnotherSourceURL() async throws {
    let broker = RSSArticleFullTextRequestBroker()
    let probe = Probe()
    let oldURL = try XCTUnwrap(URL(string: "https://example.com/posts/old"))
    let newURL = try XCTUnwrap(URL(string: "https://example.com/posts/new"))

    async let oldRequest = broker.perform(
      articleID: "stable-guid",
      host: "example.com",
      sourceURL: oldURL
    ) {
      await probe.start(host: "example.com")
      try await Task.sleep(for: .milliseconds(25))
      await probe.finish(host: "example.com")
      return Self.record(articleID: "stable-guid")
    }
    async let newRequest = broker.perform(
      articleID: "stable-guid",
      host: "example.com",
      sourceURL: newURL,
      forceRefresh: true,
      allowsPrivateNetworkAccess: true
    ) {
      await probe.start(host: "example.com")
      await probe.finish(host: "example.com")
      return Self.record(articleID: "stable-guid")
    }

    _ = try await [oldRequest, newRequest]
    let callCount = await probe.callCount
    XCTAssertEqual(callCount, 2)
  }

  func testDoesNotDeduplicateWhenRefreshOrPrivateNetworkPermissionChanges() async throws {
    let broker = RSSArticleFullTextRequestBroker()
    let probe = Probe()
    let sourceURL = try XCTUnwrap(URL(string: "https://example.com/posts/same"))

    async let normal = broker.perform(
      articleID: "same-guid",
      host: "example.com",
      sourceURL: sourceURL
    ) {
      await probe.start(host: "example.com")
      await probe.finish(host: "example.com")
      return Self.record(articleID: "same-guid")
    }
    async let forceRefresh = broker.perform(
      articleID: "same-guid",
      host: "example.com",
      sourceURL: sourceURL,
      forceRefresh: true
    ) {
      await probe.start(host: "example.com")
      await probe.finish(host: "example.com")
      return Self.record(articleID: "same-guid")
    }
    async let privateNetwork = broker.perform(
      articleID: "same-guid",
      host: "example.com",
      sourceURL: sourceURL,
      allowsPrivateNetworkAccess: true
    ) {
      await probe.start(host: "example.com")
      await probe.finish(host: "example.com")
      return Self.record(articleID: "same-guid")
    }

    _ = try await [normal, forceRefresh, privateNetwork]
    let callCount = await probe.callCount
    XCTAssertEqual(callCount, 3)
  }

  private static func run(
    broker: RSSArticleFullTextRequestBroker,
    probe: Probe,
    articleID: String,
    host: String
  ) async throws -> RSSArticleFullTextRecord {
    try await broker.perform(articleID: articleID, host: host) {
      await probe.startAndWaitForTwo(host: host)
      await probe.finish(host: host)
      return Self.record(articleID: articleID)
    }
  }

  private static func record(articleID: String) -> RSSArticleFullTextRecord {
    .ready(
      articleID: articleID,
      contentHTML: "<p>full text</p>",
      plainText: "full text",
      confidence: 0.9
    )
  }
}
