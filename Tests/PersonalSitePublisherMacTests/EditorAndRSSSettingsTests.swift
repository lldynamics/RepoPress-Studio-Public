import AppKit
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class EditorAndRSSSettingsTests: XCTestCase {
  func testEditorSettingsUseExistingPreferenceKeysWithoutDuplicates() {
    let keys = [
      MarkdownEditorComfortPreferences.fontSizeKey,
      MarkdownEditorComfortPreferences.lineSpacingKey,
      MarkdownEditorComfortPreferences.bodyWidthKey,
      MarkdownEditorComfortPreferences.spellCheckEnabledKey,
      MarkdownEditorComfortPreferences.paragraphFocusEnabledKey,
      MarkdownEditorComfortPreferences.warmPaperBackgroundEnabledKey,
      MarkdownEditorComfortPreferences.automaticPairingEnabledKey,
      MarkdownEditorComfortPreferences.bodyFontStyleKey,
      MarkdownEditorComfortPreferences.liveBlockPreviewsEnabledKey,
    ]

    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertEqual(MarkdownEditorComfortConfiguration.defaultFontSize, 16)
    XCTAssertEqual(MarkdownEditorComfortConfiguration.defaultLineSpacing, 4)
    XCTAssertEqual(MarkdownEditorComfortConfiguration.defaultBodyWidth, 1080)
  }

  func testRSSReaderDefaultsAreOffAndUseCentralizedKeys() {
    XCTAssertEqual(
      RSSReaderUserPreferences.automaticTranslationEnabledKey,
      "rssReaderAutomaticTranslationEnabled"
    )
    XCTAssertEqual(
      RSSReaderUserPreferences.remoteImagesEnabledKey,
      "rssReaderRemoteImagesEnabled"
    )
    XCTAssertFalse(RSSReaderUserPreferences.defaultAutomaticTranslationEnabled)
    XCTAssertFalse(RSSReaderUserPreferences.defaultRemoteImagesEnabled)
  }

  func testRSSReaderTranslationBackendPreferenceUsesStableRawValues() {
    XCTAssertEqual(
      RSSReaderUserPreferences.translationBackendKey,
      "rssReaderTranslationBackend"
    )
    XCTAssertEqual(RSSArticleTranslationBackend.apple.rawValue, "apple")
    XCTAssertEqual(RSSArticleTranslationBackend.ai.rawValue, "ai")

    let expectedDefault: RSSArticleTranslationBackend =
      if #available(macOS 15.0, *) { .apple } else { .ai }
    XCTAssertEqual(RSSReaderUserPreferences.defaultTranslationBackend, expectedDefault)

    let suiteName = "RSSReaderUserPreferencesTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    XCTAssertEqual(
      RSSReaderUserPreferences.translationBackend(defaults: defaults),
      expectedDefault
    )
    defaults.set(
      RSSArticleTranslationBackend.ai.rawValue,
      forKey: RSSReaderUserPreferences.translationBackendKey)
    XCTAssertEqual(
      RSSReaderUserPreferences.translationBackend(defaults: defaults),
      .ai
    )
  }

  func testSharedReaderTypographyDefaultsAndKeysAreStable() {
    let keys = [
      ReaderTypographyConfiguration.fontSizeKey,
      ReaderTypographyConfiguration.lineSpacingKey,
      ReaderTypographyConfiguration.themeKey,
      ReaderTypographyConfiguration.fontFamilyKey,
      ReaderTypographyConfiguration.paragraphSpacingKey,
      ReaderTypographyConfiguration.textAlignmentKey,
      ReaderTypographyConfiguration.codeHighlightThemeKey,
    ]

    XCTAssertEqual(Set(keys).count, keys.count)
    XCTAssertEqual(ReaderTypographyConfiguration.fontSizeKey, "rssReaderFontSize")
    XCTAssertEqual(ReaderTypographyConfiguration.lineSpacingKey, "rssReaderLineSpacing")
    XCTAssertEqual(ReaderTypographyConfiguration.defaultFontFamily, .system)
    XCTAssertEqual(ReaderTypographyConfiguration.defaultParagraphSpacing, 0.82)
    XCTAssertEqual(ReaderTypographyConfiguration.defaultTextAlignment, .natural)
    XCTAssertEqual(ReaderTypographyConfiguration.defaultCodeHighlightTheme, .adaptive)
    XCTAssertEqual(ReaderFontFamily.newYork.rawValue, "newYork")
    XCTAssertEqual(ReaderFontFamily.songti.rawValue, "songti")
    XCTAssertEqual(
      ReaderTypographyConfiguration.normalizedFontSize(.nan),
      ReaderTypographyConfiguration.defaultFontSize
    )
    XCTAssertEqual(
      ReaderTypographyConfiguration.normalizedLineSpacing(.infinity),
      ReaderTypographyConfiguration.defaultLineSpacing
    )
    XCTAssertEqual(
      ReaderTypographyConfiguration.normalizedParagraphSpacing(-10),
      ReaderTypographyConfiguration.paragraphSpacingRange.lowerBound
    )
  }
}

@MainActor
extension EditorAndRSSSettingsTests {
  func testComfortPopoverUsesSharedEditorPreferences() async throws {
    let suite = "HostedComfortPopover-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    typealias Preferences = MarkdownEditorComfortPreferences
    defaults.set(18.0, forKey: Preferences.fontSizeKey)
    defaults.set(6.0, forKey: Preferences.lineSpacingKey)
    defaults.set(880.0, forKey: Preferences.bodyWidthKey)
    var openedSettings = false
    let ui = EditorAccessibilityFixture(
      MarkdownEditorComfortPopover { openedSettings = true }
        .defaultAppStorage(defaults), width: 360, height: 460)
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "editor-comfort-font-style") != nil }
    for (name, initial) in [("font-size", 18), ("line-spacing", 6), ("body-width", 880)] {
      let slider = try XCTUnwrap(ui.element(identifier: "editor-comfort-" + name, role: .slider))
      XCTAssertEqual((slider.accessibilityValue() as? NSNumber)?.intValue, initial)
    }
    for (name, key) in [
      ("warm-paper", Preferences.warmPaperBackgroundEnabledKey),
      ("paragraph-focus", Preferences.paragraphFocusEnabledKey),
      ("live-block-previews", Preferences.liveBlockPreviewsEnabledKey),
    ] {
      XCTAssertFalse(defaults.bool(forKey: key))
      try ui.press(identifier: "editor-comfort-" + name)
      try await ui.wait { defaults.bool(forKey: key) }
      try ui.press(identifier: "editor-comfort-" + name)
      try await ui.wait { !defaults.bool(forKey: key) }
    }
    XCTAssertFalse(openedSettings)
    try ui.press(identifier: "editor-comfort-more")
    XCTAssertTrue(openedSettings)
  }

  func testMountedLiveBlockPreferenceChangesOnlyIsolatedDefaults() async throws {
    let suite = "HostedEditorPreferences-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = MarkdownEditorComfortPreferences.liveBlockPreviewsEnabledKey
    defaults.set(false, forKey: key)
    let ui = EditorAccessibilityFixture(
      EditorSettingsView().defaultAppStorage(defaults), width: 760, height: 1600)
    defer { ui.tearDown() }
    try await ui.wait { ui.element(identifier: "editor-live-block-previews") != nil }
    let toggle = try XCTUnwrap(ui.element(identifier: "editor-live-block-previews"))
    XCTAssertTrue(toggle.isAccessibilityEnabled())
    try ui.press(identifier: "editor-live-block-previews")
    try await ui.wait { defaults.bool(forKey: key) }
    try ui.press(identifier: "editor-live-block-previews")
    try await ui.wait { !defaults.bool(forKey: key) }
  }
}
