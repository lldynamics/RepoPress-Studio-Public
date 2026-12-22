import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class WorkbenchAppearancePreferencesTests: XCTestCase {
  func testSettingsTabRecoveryDoesNotOverrideSavedPreferencesOrRestoreInvalidTabs() throws {
    let suite = "SettingsRecovery.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let file = folder.appendingPathComponent(SettingsNavigation.tabRecoveryURL.lastPathComponent)
    func restored() -> SettingsTab {
      SettingsNavigation.restoredRoute(defaults: defaults, recoveryURL: file).tab
    }
    XCTAssertEqual(restored(), .token)
    WorkbenchPreferenceRecovery.record("removed-tab", at: file, flushed: false)
    XCTAssertEqual(restored(), .token)
    WorkbenchPreferenceRecovery.record(SettingsTab.editor.id, at: file, flushed: false)
    XCTAssertEqual(restored(), .editor)
    defaults.set(SettingsTab.ai.id, forKey: SettingsNavigation.lastViewedTabStorageKey)
    XCTAssertEqual(restored(), .ai)
    WorkbenchPreferenceRecovery.record(SettingsTab.ai.id, at: file, flushed: true)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }

  @MainActor
  func testTextScaleRecoversFailedPreferenceWritesUntilTheNextSuccessfulSave() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = WorkbenchTextScalePreference.recoveryLocation(home: folder, bundleID: nil)
    XCTAssertNotEqual(
      file, WorkbenchTextScalePreference.recoveryLocation(home: folder, bundleID: "test"))
    var value = "standard"
    var succeeds = false
    let selection = WorkbenchTextScalePreference.recoverableSelection(
      Binding(get: { value }, set: { value = $0 }), recoveryURL: file, flush: { succeeds })
    XCTAssertEqual(WorkbenchTextScalePreference.recoveredScale(at: file), .standard)
    selection.wrappedValue = "largest"
    XCTAssertEqual(value, "largest")
    XCTAssertEqual(WorkbenchTextScalePreference.recoveredScale(at: file), .largest)
    selection.wrappedValue = "unknown"
    XCTAssertEqual(selection.wrappedValue, "largest")
    let blocked = WorkbenchTextScalePreference.recoverableSelection(
      Binding(get: { value }, set: { value = $0 }),
      recoveryURL: file.appendingPathComponent("unwritable"), flush: { false })
    blocked.wrappedValue = "extraLarge"
    XCTAssertEqual(value, "extraLarge")
    XCTAssertEqual(WorkbenchTextScalePreference.recoveredScale(at: file), .largest)
    succeeds = true
    selection.wrappedValue = "large"
    XCTAssertEqual(value, "large")
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }

  @MainActor
  func testAppearancePickerReadsTheIsolatedTextScaleAtLaunch() async throws {
    let suite = "AppearanceScale.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    let previous = WorkbenchTextScale.current
    defer {
      defaults.removePersistentDomain(forName: suite)
      WorkbenchTextScale.shared.apply(
        WorkbenchTextScalePreference.allCases.first { $0.scale == previous } ?? .standard)
    }
    let view = AppearanceSettingsView(
      autoRunPreflightBinding: .constant(false), scanRepositoryOnLaunch: .constant(false),
      masksPrivateContent: .constant(false)
    )
    .workbenchTypography()
    .defaultAppStorage(defaults)
    let fixture = EditorAccessibilityFixture(view, width: 800, height: 980)
    defer { fixture.tearDown() }
    let identifier = "settings-interface-text-scale-picker"
    try await fixture.wait { fixture.element(identifier: identifier) != nil }
    defaults.set("largest", forKey: WorkbenchTextScalePreference.storageKey)
    try await fixture.wait { WorkbenchTextScale.current == 1.5 }
    let control = try XCTUnwrap(fixture.element(identifier: identifier)?.object as? NSPopUpButton)
    XCTAssertEqual(control.selectedItem?.representedObject as? String, "largest")
  }

  func testAppearanceModeUsesStableValuesAndFallsBackToSystem() {
    XCTAssertEqual(WorkbenchAppearanceMode.allCases, [.system, .light, .dark])
    XCTAssertEqual(WorkbenchAppearanceMode.resolved(rawValue: nil), .system)
    XCTAssertEqual(WorkbenchAppearanceMode.resolved(rawValue: "unknown"), .system)
    XCTAssertEqual(WorkbenchAppearanceMode.resolved(rawValue: "dark"), .dark)
    XCTAssertNil(WorkbenchAppearanceMode.system.colorScheme)
    XCTAssertEqual(WorkbenchAppearanceMode.light.colorScheme, .light)
    XCTAssertEqual(WorkbenchAppearanceMode.dark.colorScheme, .dark)
  }

  func testInterfaceDensityDefaultsToComfortable() {
    XCTAssertEqual(WorkbenchInterfaceDensity.allCases, [.comfortable, .compact])
    XCTAssertEqual(WorkbenchInterfaceDensity.resolved(rawValue: nil), .comfortable)
    XCTAssertEqual(WorkbenchInterfaceDensity.resolved(rawValue: "unknown"), .comfortable)
    XCTAssertEqual(WorkbenchInterfaceDensity.resolved(rawValue: "compact"), .compact)
    XCTAssertEqual(WorkbenchInterfaceDensity.comfortable.controlSize, .regular)
    XCTAssertEqual(WorkbenchInterfaceDensity.compact.controlSize, .small)
  }

  func testTextScalePreferenceUsesStableValuesAndFallsBackToStandard() {
    XCTAssertEqual(
      WorkbenchTextScalePreference.allCases,
      [.standard, .large, .extraLarge, .largest]
    )
    XCTAssertEqual(WorkbenchTextScalePreference.storageKey, "workbenchTextScaleV1")
    XCTAssertEqual(WorkbenchTextScalePreference.resolved(rawValue: nil), .standard)
    XCTAssertEqual(WorkbenchTextScalePreference.resolved(rawValue: "unknown"), .standard)
    XCTAssertEqual(WorkbenchTextScalePreference.resolved(rawValue: "extraLarge"), .extraLarge)
    XCTAssertEqual(WorkbenchTextScalePreference.standard.scale, 1)
    XCTAssertEqual(WorkbenchTextScalePreference.large.scale, 1.15)
    XCTAssertEqual(WorkbenchTextScalePreference.extraLarge.scale, 1.3)
    XCTAssertEqual(WorkbenchTextScalePreference.largest.scale, 1.5)
  }
}
