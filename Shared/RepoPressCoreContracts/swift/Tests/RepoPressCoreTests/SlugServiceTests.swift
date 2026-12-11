import Foundation
import RepoPressCore
import XCTest

final class SlugServiceTests: XCTestCase {
  func testASCIIFoldingWidthAndPOSIXLowercasing() {
    XCTAssertEqual(
      RPSlugService.slug(from: "Ｚｏｌａ 发布：从 0 到 1"),
      "zola-发布-从-0-到-1"
    )
    XCTAssertEqual(
      RPSlugService.slug(from: "Café Crème I"),
      "cafe-creme-i"
    )
  }

  func testPreservesChineseJapaneseHangulAndCJKExtensionB() {
    XCTAssertEqual(RPSlugService.slug(from: "中文标题"), "中文标题")
    XCTAssertEqual(RPSlugService.slug(from: "日本語 테스트"), "日本語-테스트")
    XCTAssertEqual(RPSlugService.slug(from: "漢字 𠮷野家"), "漢字-𠮷野家")
    XCTAssertEqual(RPSlugService.slug(from: "한글 가"), "한글-가")
  }

  func testFallbackStylesAndRecognitionAreCrossPlatformDeterministic() throws {
    let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    let fixedDate = try XCTUnwrap(
      calendar.date(from: DateComponents(year: 2026, month: 10, day: 11, hour: 14, minute: 4))
    )

    let iosFallback = RPSlugService.slug(
      from: "!!!",
      date: fixedDate,
      fallbackStyle: .postCompact,
      timeZone: utc
    )
    let macFallback = RPSlugService.slug(
      from: "   ",
      date: fixedDate,
      fallbackStyle: .dateDashed,
      timeZone: utc
    )

    XCTAssertEqual(iosFallback, "post-20261011-1404")
    XCTAssertEqual(macFallback, "2026-10-11-1404")
    XCTAssertTrue(RPSlugService.isFallbackSlug(" post-20261011-1404 "))
    XCTAssertTrue(RPSlugService.isFallbackSlug(" 2026-10-11-1404 "))

    for nonFallback in [
      "my-article",
      "2026-10-11-article",
      "2026-10-11-1404-notes",
      "post-20261011-1404-notes",
      "post-20261011",
      "2026-10-11",
      ""
    ] {
      XCTAssertFalse(RPSlugService.isFallbackSlug(nonFallback), nonFallback)
    }
  }

  func testSiteSlugValidationRulesAndCodableRoundTrip() throws {
    XCTAssertTrue(SiteSlugValidationRule.lowercaseKebab.isValid("zola-中文标题-2026"))
    XCTAssertFalse(SiteSlugValidationRule.lowercaseKebab.isValid("zola--中文标题"))
    XCTAssertFalse(SiteSlugValidationRule.lowercaseKebab.isValid("Zola-中文标题"))
    XCTAssertFalse(SiteSlugValidationRule.lowercaseKebab.isValid("zola_guide"))
    XCTAssertFalse(SiteSlugValidationRule.lowercaseKebab.isValid("-zola"))
    XCTAssertFalse(SiteSlugValidationRule.lowercaseKebab.isValid("zola-"))

    XCTAssertTrue(SiteSlugValidationRule.relaxed.isValid("Zola_中文-테스트"))
    XCTAssertTrue(SiteSlugValidationRule.relaxed.isValid("zola--guide"))
    XCTAssertFalse(SiteSlugValidationRule.relaxed.isValid("-"))
    XCTAssertFalse(SiteSlugValidationRule.relaxed.isValid("--"))
    XCTAssertFalse(SiteSlugValidationRule.relaxed.isValid("_"))
    XCTAssertFalse(SiteSlugValidationRule.relaxed.isValid("-abc"))
    XCTAssertFalse(SiteSlugValidationRule.relaxed.isValid("abc-"))

    XCTAssertTrue(SiteSlugValidationRule.disabled.isValid("legacy/Path 01"))
    XCTAssertFalse(SiteSlugValidationRule.disabled.isValid("   \n  "))

    XCTAssertEqual(
      SiteSlugValidationRule.allCases.map(\.id),
      SiteSlugValidationRule.allCases.map(\.rawValue)
    )
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    for rule in SiteSlugValidationRule.allCases {
      let decoded = try decoder.decode(SiteSlugValidationRule.self, from: encoder.encode(rule))
      XCTAssertEqual(decoded, rule)
    }
  }
}
