import Foundation
import PublishingKnowledgeCore
import XCTest

@testable import PersonalSitePublisherMac

final class RSSArticleHTMLLocalizationTests: XCTestCase {
  func testInterfaceLanguageSwitchDoesNotReuseOtherLanguageHTML() {
    let article = RSSArticle(
      id: "synthetic-localization-cache", feedID: UUID(), title: "小花与白云",
      contentHTML: "<p>小花开了。</p><img src=\"https://example.invalid/image.png\">"
    )
    let chinese = RSSArticleHTMLRenderer.render(
      article: article, readingMinutes: 3, allowRemoteImages: false,
      locale: Locale(identifier: "zh-Hans"))
    let english = RSSArticleHTMLRenderer.render(
      article: article, readingMinutes: 3, allowRemoteImages: false,
      locale: Locale(identifier: "en"))
    let chineseAgain = RSSArticleHTMLRenderer.render(
      article: article, readingMinutes: 3, allowRemoteImages: false,
      locale: Locale(identifier: "zh-Hans"))

    XCTAssertTrue(chinese.contains("约 3 分钟读完"))
    XCTAssertTrue(chinese.contains("远程图片已关闭"))
    XCTAssertTrue(english.contains("About 3 min read"))
    XCTAssertTrue(english.contains("Remote images are off."))
    XCTAssertFalse(english.contains("约 3 分钟读完"))
    XCTAssertFalse(english.contains("远程图片已关闭"))
    XCTAssertTrue(english.contains("小花与白云"), "Article text must not be translated.")
    XCTAssertFalse(english.contains("<img"), "Localization must not enable remote resources.")
    XCTAssertEqual(chineseAgain, chinese)
    XCTAssertNotEqual(english, chinese)
  }

  func testRawSourceRenderingUsesRequestedInterfaceLanguage() {
    let source = "<p>Body</p><img src=\"https://example.invalid/image.png\">"
    let english = RSSArticleHTMLRenderer.render(
      source: source, baseURL: nil, allowRemoteImages: false,
      languageTag: "fr", locale: Locale(identifier: "en"))
    let chinese = RSSArticleHTMLRenderer.render(
      source: source, baseURL: nil, allowRemoteImages: false,
      languageTag: "fr", locale: Locale(identifier: "zh-Hans"))

    XCTAssertTrue(english.contains("Remote images are off."))
    XCTAssertTrue(chinese.contains("远程图片已关闭"))
    XCTAssertTrue(english.contains("lang=\"fr\""))
    XCTAssertTrue(chinese.contains("lang=\"fr\""))
    XCTAssertFalse(english.contains("<img"))
    XCTAssertFalse(chinese.contains("<img"))
  }
}
