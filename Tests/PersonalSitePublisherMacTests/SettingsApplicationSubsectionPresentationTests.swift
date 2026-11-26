import XCTest

@testable import PersonalSitePublisherMac

final class SettingsApplicationSubsectionPresentationTests: XCTestCase {
  func testApplicationTabsExposeFocusedStableSubsections() {
    XCTAssertEqual(
      SettingsSubsection.sections(for: .dataManagement),
      [.dataDrafts, .dataStorage, .dataBackup, .dataMigration]
    )
    XCTAssertEqual(
      SettingsSubsection.sections(for: .appearance),
      [.appearanceBehavior, .appearanceTheme, .appearanceModules, .privacyMasking]
    )
    XCTAssertEqual(
      SettingsSubsection.sections(for: .editor),
      [
        .editorTypography, .editorAssistance, .editorAutomation,
        .appearanceDefaults,
      ]
    )
    XCTAssertEqual(
      SettingsSubsection.sections(for: .rss),
      [.rssRefresh, .rssReading, .rssOfflineNetwork, .rssMigration, .rssCleanup]
    )
  }
}
