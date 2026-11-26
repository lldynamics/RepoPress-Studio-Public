import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class WorkbenchAccentPaletteTests: XCTestCase {
  func testPaletteCasesAndStableStorageValues() {
    XCTAssertEqual(
      WorkbenchAccentPalette.allCases,
      [.system, .emerald, .blue, .violet, .amber, .rose, .graphite]
    )
    XCTAssertEqual(WorkbenchAccentPalette.storageKey, "workbenchAccentPaletteV1")
    XCTAssertEqual(WorkbenchAccentPalette.emerald.rawValue, "emerald")
  }

  func testUnknownOrMissingPreferenceFallsBackToSystem() {
    XCTAssertEqual(WorkbenchAccentPalette.resolved(rawValue: nil), .emerald)
    XCTAssertEqual(WorkbenchAccentPalette.resolved(rawValue: ""), .emerald)
    XCTAssertEqual(WorkbenchAccentPalette.resolved(rawValue: "unknown"), .emerald)
    XCTAssertEqual(WorkbenchAccentPalette.resolved(rawValue: "system"), .system)
    XCTAssertEqual(WorkbenchAccentPalette.resolved(rawValue: "violet"), .violet)
  }

  func testSystemPaletteLeavesSceneTintToMacOS() {
    XCTAssertNil(WorkbenchAccentPalette.system.tint)
    for palette in WorkbenchAccentPalette.allCases where palette != .system {
      XCTAssertNotNil(palette.tint, "\(palette) should tint scene controls")
    }
  }

  func testSelectedPaletteReadsTheProvidedDefaultsSuite() throws {
    let suiteName = "WorkbenchAccentPaletteTests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    XCTAssertEqual(WorkbenchAccentPalette.selected(in: defaults), .emerald)
    defaults.set(WorkbenchAccentPalette.rose.rawValue, forKey: WorkbenchAccentPalette.storageKey)
    XCTAssertEqual(WorkbenchAccentPalette.selected(in: defaults), .rose)
  }

  func testProminentActionFillMaintainsWhiteLabelContrastAcrossAppearances() throws {
    let appearanceNames: [NSAppearance.Name] = [.aqua, .darkAqua]
    for palette in WorkbenchAccentPalette.allCases {
      for appearanceName in appearanceNames {
        let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
        var resolvedColor: NSColor?
        appearance.performAsCurrentDrawingAppearance {
          resolvedColor = NSColor(palette.prominentActionFill).usingColorSpace(.sRGB)
        }
        let srgb = try XCTUnwrap(resolvedColor)
        let contrast = Self.contrastRatioWithWhite(srgb)
        XCTAssertGreaterThanOrEqual(
          contrast,
          4.5,
          "\(palette) prominentActionFill in \(appearanceName.rawValue) must keep >= 4.5:1 contrast"
        )
      }
    }
  }

  private static func contrastRatioWithWhite(_ srgb: NSColor) -> Double {
    func linearize(_ channel: CGFloat) -> Double {
      let value = Double(channel)
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    let luminance =
      0.2126 * linearize(srgb.redComponent)
      + 0.7152 * linearize(srgb.greenComponent)
      + 0.0722 * linearize(srgb.blueComponent)
    return 1.05 / (luminance + 0.05)
  }
}
