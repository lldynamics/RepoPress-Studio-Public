import PublishingKnowledgeCore
import XCTest

@testable import PersonalSitePublisherMac

final class RSSAppleTranslationRoutingTests: XCTestCase {
  private let target = RSSArticleTranslationTarget.simplifiedChinese

  func testTranslationResultsEvictLeastRecentlyRequestedArticle() {
    var cache = RSSReaderRecentValues<String, Int>(capacity: 2)
    cache.insert(1, for: "a")
    cache.insert(2, for: "b")
    XCTAssertTrue(cache.touch("a"))
    cache.insert(3, for: "c")
    XCTAssertNil(cache["b"])
    XCTAssertEqual(cache["a"], 1)
    cache.removeValue(forKey: "c")
    cache.insert(4, for: "d")
    XCTAssertEqual(cache["d"], 4)
    XCTAssertFalse(cache.touch("c"))
  }

  func testAIBackendAlwaysUsesAIIncludingCustomTarget() {
    let custom = RSSArticleTranslationTarget.custom(language: "Português (Brasil)")!
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .ai,
      force: false,
      target: custom,
      isAppleTranslationAvailable: false,
      availability: nil
    )

    XCTAssertEqual(decision, .ai)
  }

  func testAppleOnMacOS14IsBlockedWithoutAIFallback() {
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: true,
      target: target,
      isAppleTranslationAvailable: false,
      availability: .installed
    )

    XCTAssertEqual(decision, .blocked(.requiresMacOS15))
  }

  func testAutomaticInstalledPairUsesApple() {
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: false,
      target: target,
      isAppleTranslationAvailable: true,
      availability: .installed
    )

    XCTAssertEqual(decision, .apple)
  }

  func testAutomaticSupportedPairOnlyReportsDownloadRequirement() {
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: false,
      target: target,
      isAppleTranslationAvailable: true,
      availability: .supported
    )

    XCTAssertEqual(decision, .blocked(.languageDownloadRequired))
  }

  func testManualSupportedPairMayAskSystemToDownload() {
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: true,
      target: target,
      isAppleTranslationAvailable: true,
      availability: .supported
    )

    XCTAssertEqual(decision, .apple)
  }

  func testUnsupportedPairIsReportedForAutomaticAndManualRequests() {
    let automatic = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: false,
      target: target,
      isAppleTranslationAvailable: true,
      availability: .unsupported
    )
    let manual = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: true,
      target: target,
      isAppleTranslationAvailable: true,
      availability: .unsupported
    )

    XCTAssertEqual(automatic, .blocked(.unsupportedLanguagePair))
    XCTAssertEqual(manual, .blocked(.unsupportedLanguagePair))
  }

  func testAppleCustomTargetIsBlockedBeforeAvailability() {
    let custom = RSSArticleTranslationTarget.custom(language: "Português (Brasil)")!
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: true,
      target: custom,
      isAppleTranslationAvailable: true,
      availability: .installed
    )

    XCTAssertEqual(decision, .blocked(.customTarget))
  }

  func testMissingAvailabilityDoesNotPermitAutomaticAppleRequest() {
    let decision = RSSArticleTranslationRoutingPolicy.decision(
      backend: .apple,
      force: false,
      target: target,
      isAppleTranslationAvailable: true,
      availability: nil
    )

    XCTAssertEqual(decision, .blocked(.availabilityUnknown))
  }

  func testTranslationCacheKeySeparatesAppleAndAIResults() {
    let fetchedAt = Date(timeIntervalSinceReferenceDate: 42)
    let appleKey = RSSArticleTranslationCacheKey(
      articleID: "article-1",
      fetchedAt: fetchedAt,
      contentVersion: 1,
      targetCode: target.languageCode,
      backend: .apple
    )
    let aiKey = RSSArticleTranslationCacheKey(
      articleID: "article-1",
      fetchedAt: fetchedAt,
      contentVersion: 1,
      targetCode: target.languageCode,
      backend: .ai
    )

    XCTAssertNotEqual(appleKey, aiKey)
  }

  func testTranslationCacheKeySeparatesSummaryAndCachedFullText() {
    let summary = RSSArticleTranslationContentVersion.make(
      for: RSSArticle(id: "article-1", feedID: UUID(), title: "标题", summaryHTML: "摘要")
    )
    let fullText = RSSArticleTranslationContentVersion.make(
      for: RSSArticle(
        id: "article-1", feedID: UUID(), title: "标题", summaryHTML: "摘要", contentHTML: "完整正文")
    )

    XCTAssertNotEqual(summary, fullText)
  }
}
