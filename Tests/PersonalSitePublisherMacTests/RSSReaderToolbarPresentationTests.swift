import ApplicationServices
import PublishingAICore
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class RSSReaderToolbarPresentationTests: XCTestCase {
  func testWideToolbarKeepsNamedReadingTranslationAndSharingEntrypoints() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let article = makeArticle()
    let reader = makeReader(article: article)
    let ui = EditorAccessibilityFixture(
      reader.readerToolbar(for: article, speechArticle: article), width: 900, height: 100)
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "rss-reader-reading-menu") != nil }
    XCTAssertNotNil(ui.element(identifier: "rss-reader-workflow-menu"))
    let translation = try XCTUnwrap(ui.element(identifier: "rss-reader-translation-menu"))
    XCTAssertTrue(translation.isAccessibilityEnabled())
    XCTAssertEqual(translation.accessibilityValue() as? String, "Apple 本机翻译")
    XCTAssertNotNil(ui.element(identifier: "rss-reader-full-text-toggle"))
    XCTAssertNotNil(ui.element(identifier: "rss-reader-star"))
    XCTAssertNotNil(ui.element(identifier: "rss-reader-read-toggle"))
    XCTAssertNotNil(ui.element(identifier: "rss-reader-more-actions"))
  }

  func testVeryNarrowToolbarRetainsEnabledOverflowWithoutClippedPrimaryButtons() async throws {
    try XCTSkipUnless(
      AXIsProcessTrusted(), "macOS Accessibility authorization is required for the hosted UI test")
    let article = makeArticle()
    let reader = makeReader(article: article)
    let ui = EditorAccessibilityFixture(
      reader.readerToolbar(for: article, speechArticle: article), width: 190, height: 100)
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "rss-reader-more-actions") != nil }
    XCTAssertTrue(
      try XCTUnwrap(ui.element(identifier: "rss-reader-more-actions")).isAccessibilityEnabled())
    XCTAssertNil(ui.element(identifier: "rss-reader-star"))
    XCTAssertNil(ui.element(identifier: "rss-reader-full-text-toggle"))
    XCTAssertNotNil(ui.element(label: "返回 RSS 文章列表"))
  }

  private func makeArticle() -> RSSArticle {
    RSSArticle(
      id: "toolbar", feedID: UUID(), title: "Toolbar article",
      link: URL(string: "https://example.invalid/article"), contentHTML: "<p>Local article</p>")
  }

  private func makeReader(article: RSSArticle) -> RSSArticleReader {
    RSSArticleReader(
      articleHeader: nil, article: article, isLoading: false, loadError: nil,
      feedTitle: "Local feed", feedIconURL: nil, highlights: [], hasRenderableBody: true,
      readingMinutes: 1, allowRemoteImages: .constant(false), selectedText: .constant(""),
      readingFontSize: .constant(17), readingLineSpacing: .constant(1.6),
      readingParagraphSpacing: .constant(0.8), readingFontFamily: .constant(.system),
      readingTextAlignment: .constant(.natural), readingCodeHighlightTheme: .constant(.adaptive),
      readingTheme: .constant(.system), readingProgress: 0, onReadingProgress: { _ in },
      onBack: {}, onRetryLoad: {}, onOpenOriginal: {}, onToggleStarred: {}, onToggleRead: {},
      onNavigationError: { _ in }, onBeginHighlight: {}, onBeginNote: {}, onEditTags: {},
      onDeleteHighlight: { _ in }, onSaveToKnowledge: { _ in }, onAddExcerptNote: { _ in },
      onInsertReference: { _ in }, onCreateInspirationDraft: { _ in }, translation: nil,
      translationBackend: .constant(.apple), translationTargetCode: .constant("zh-Hans"),
      translationCustomLanguage: .constant(""), automaticTranslation: .constant(false),
      isAppleTranslationAvailable: true, translationIsRunning: false, translationError: nil,
      dataSharingConsent: AIDataSharingConsentPresentation(
        providerName: "Local", destination: "Local", destinationState: .local, isGranted: true),
      onTranslate: { _ in }, onClearTranslation: {}, onOpenAISettings: {}, workflowIsBusy: false,
      isTruncatedCandidate: false, isShowingFullText: false, isFetchingFullText: false,
      fullTextError: nil, isOutsideFilteredResults: false, onReturnToResults: {},
      automaticFullTextExtraction: nil, onToggleFullText: {}, onRefreshFullText: {})
  }
}
