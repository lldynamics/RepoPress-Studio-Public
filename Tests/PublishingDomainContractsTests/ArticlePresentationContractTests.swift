import Foundation
import XCTest

@testable import PublishingDomainContracts

final class ArticlePresentationContractTests: XCTestCase {
  func testProvenanceKeepsDistinctIdentityIconTagAndDisclosureForEveryAuthorshipMode() {
    let expected: [(ArticleProvenance, String, String, String?)] = [
      (.humanOriginal, "humanOriginal", "person.fill", nil),
      (.aiAssisted, "aiAssisted", "wand.and.sparkles", "AI辅助"),
      (.aiAuthored, "aiAuthored", "cpu", "AI主笔"),
      (.hybrid, "hybrid", "person.2.fill", "人机混合"),
    ]
    XCTAssertEqual(expected.map { $0.0 }, ArticleProvenance.allCases)
    for (value, identity, image, tag) in expected {
      XCTAssertEqual(value.id, identity)
      XCTAssertEqual(value.systemImage, image)
      XCTAssertEqual(value.tag, tag)
      XCTAssertFalse(value.displayName.isEmpty)
      if value == .humanOriginal {
        XCTAssertNil(value.disclosureText)
      } else {
        XCTAssertTrue(value.disclosureText?.contains("AI") == true)
      }
    }
    XCTAssertNotEqual(
      ArticleProvenance.aiAssisted.disclosureText, ArticleProvenance.aiAuthored.disclosureText)
  }

  func testVisibilityPresentationAndWireValuesRoundTripWithoutLosingPrivacy() throws {
    XCTAssertEqual(ArticleVisibility.allCases, [.public, .private])
    for (value, name, image) in [
      (ArticleVisibility.public, "公开", "globe"), (.private, "私密", "lock"),
    ] {
      XCTAssertEqual(value.id, value.rawValue)
      XCTAssertEqual(value.displayName, name)
      XCTAssertEqual(value.systemImage, image)
      XCTAssertEqual(
        try JSONDecoder().decode(ArticleVisibility.self, from: JSONEncoder().encode(value)), value)
    }
    XCTAssertThrowsError(
      try JSONDecoder().decode(ArticleVisibility.self, from: Data("\"unlisted\"".utf8)))
  }
}
