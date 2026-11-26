import PublishingDomainContracts
import XCTest

@testable import PersonalSitePublisherMac

final class ArticleProvenanceLocalizationTests: XCTestCase {
  func testArticleProvenanceUsesStableSemanticDisplayNameKeys() {
    let expected: [ArticleProvenance: String] = [
      .humanOriginal: "display.article-provenance.human-original",
      .aiAssisted: "display.article-provenance.ai-assisted",
      .aiAuthored: "display.article-provenance.ai-authored",
      .hybrid: "display.article-provenance.hybrid",
    ]

    for provenance in ArticleProvenance.allCases {
      XCTAssertEqual(provenance.workbenchDisplayNameSemanticKey, expected[provenance])
      XCTAssertFalse(provenance.localizedDisplayName.isEmpty)
    }
  }
}

extension ArticleProvenanceLocalizationTests {
  func testDraftListRiskAndPendingChangeFiltersHaveDistinctLocalizedNames() {
    XCTAssertEqual(
      DraftListFilter.pendingChanges.workbenchDisplayNameSemanticKey,
      "display.draft-list-filter.pending-changes")
    XCTAssertEqual(
      DraftListFilter.attention.workbenchDisplayNameSemanticKey,
      "display.draft-list-filter.attention")
    XCTAssertFalse(DraftListFilter.pendingChanges.localizedDisplayName.isEmpty)
    XCTAssertFalse(DraftListFilter.attention.localizedDisplayName.isEmpty)
    XCTAssertNotEqual(
      DraftListFilter.pendingChanges.localizedDisplayName,
      DraftListFilter.attention.localizedDisplayName)
    XCTAssertEqual(DraftListFilter.all.quickFilterTitle, String(localized: "全部"))
  }
}
