import PublishingDomainContracts
import XCTest
@testable import PersonalSitePublisherMac

final class DefaultRuleExpansionStateTests: XCTestCase {
  func testOptionalRuleSectionsStartCollapsed() {
    let state = DefaultRuleExpansionState()

    XCTAssertFalse(state.pathRules)
  }

  func testStructuredPathDestinationRevealsPathRules() {
    var state = DefaultRuleExpansionState()

    state.revealPathRules(
      for: .rules(.paths),
      legacyHealthDestination: nil
    )

    XCTAssertTrue(state.pathRules)
  }

  func testLegacyHealthDestinationStillRevealsPathRules() {
    var state = DefaultRuleExpansionState()

    state.revealPathRules(
      for: nil,
      legacyHealthDestination: .defaultRules
    )

    XCTAssertTrue(state.pathRules)
  }

  func testTopLevelRulesDestinationDoesNotForceExpansion() {
    var state = DefaultRuleExpansionState()

    state.revealPathRules(
      for: .tab(.defaultRules),
      legacyHealthDestination: nil
    )

    XCTAssertFalse(state.pathRules)
  }

  @MainActor
  func testMultilingualDirectoryHintAppearsOnlyForHugoAndZola() {
    for siteKind in SiteKind.allCases {
      XCTAssertEqual(
        DefaultRulePathSection.showsTranslationLanguageDirectoryHint(for: siteKind),
        siteKind == .hugo || siteKind == .zola,
        "Unexpected multilingual directory hint visibility for \(siteKind)"
      )
    }
  }
}
