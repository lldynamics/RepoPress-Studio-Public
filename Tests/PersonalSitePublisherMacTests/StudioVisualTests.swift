import AppKit
import PublishingMarkdownCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class StudioVisualTests: XCTestCase {
  func testEveryArtworkDecodesAndCoversMeetTheSharingSize() throws {
    XCTAssertEqual(StudioArtwork.covers.count, 8)
    XCTAssertEqual(StudioArtwork.diagrams.count, 6)
    let urls = try StudioArtwork.allCases.map { try XCTUnwrap($0.url) }
    XCTAssertEqual(Set(urls).count, 26)
    for asset in StudioArtwork.allCases {
      let url = try XCTUnwrap(asset.url)
      let bitmap = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)))
      XCTAssertGreaterThan(bitmap.pixelsWide, 140, asset.rawValue)
      XCTAssertGreaterThan(bitmap.pixelsHigh, 140, asset.rawValue)
      if StudioArtwork.covers.contains(asset) {
        XCTAssertEqual(bitmap.pixelsWide, 1200)
        XCTAssertEqual(bitmap.pixelsHigh, 630)
      } else if !StudioArtwork.diagrams.contains(asset) {
        XCTAssertTrue(bitmap.hasAlpha, asset.rawValue)
      }
    }
  }

  func testAllCoverThemesRenderDistinctFixedSizePNGsAndUseTheTitleAndSite() throws {
    var results: Set<Data> = []
    for theme in StudioCoverTheme.allCases {
      let image = try StudioCoverCard(theme: theme, title: "Lake 湖边手记", site: "Field Notes").png()
      let bitmap = try XCTUnwrap(NSBitmapImageRep(data: image))
      XCTAssertEqual(bitmap.pixelsWide, 1200)
      XCTAssertEqual(bitmap.pixelsHigh, 630)
      XCTAssertGreaterThan(image.count, 30_000)
      results.insert(image)
      XCTAssertNotEqual(
        try StudioCoverCard(theme: theme, title: "另一篇文章", site: "Field Notes").png(), image)
      XCTAssertNotEqual(
        try StudioCoverCard(theme: theme, title: "Lake 湖边手记", site: "另一个站点").png(), image)
    }
    XCTAssertEqual(results.count, 4)
  }

  func testSharingCoverScalesTheTitleAndSiteIndependentlyOnTheSameCanvas() throws {
    let original = try XCTUnwrap(
      WorkbenchTextScalePreference.allCases.first { $0.scale == WorkbenchTextScale.current })
    defer { WorkbenchTextScale.shared.apply(original) }

    for (title, site) in [("春日手记 Spring", ""), ("", "山野 Field Notes")] {
      let card = StudioCoverCard(theme: .lake, title: title, site: site)
      var versions = Set<Data>()
      for scale in WorkbenchTextScalePreference.allCases {
        WorkbenchTextScale.shared.apply(scale)
        let png = try card.png()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertEqual(bitmap.pixelsWide, 1200)
        XCTAssertEqual(bitmap.pixelsHigh, 630)
        versions.insert(png)
      }
      XCTAssertEqual(versions.count, WorkbenchTextScalePreference.allCases.count, title + site)
    }
  }

  func testAllCoverThemesKeepLongHeadlinesAndSiteNamesAtTheLargestScale() throws {
    let original = try XCTUnwrap(
      WorkbenchTextScalePreference.allCases.first { $0.scale == WorkbenchTextScale.current })
    defer { WorkbenchTextScale.shared.apply(original) }
    WorkbenchTextScale.shared.apply(.largest)
    let title = "清晨穿过山谷，在旧地图上寻找回家的路 · Notes from a long journey"
    let site = "山野手记与城市观察 · Field Notes and Stories from the Road"
    // Changing only the final character detects truncation even if the rest of the text renders.
    let changedTitle = String(title.dropLast()) + "x"
    let changedSite = String(site.dropLast()) + "m"
    for theme in StudioCoverTheme.allCases {
      let png = try StudioCoverCard(theme: theme, title: title, site: site).png()
      let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
      XCTAssertEqual(bitmap.pixelsWide, 1200)
      XCTAssertEqual(bitmap.pixelsHigh, 630)
      XCTAssertNotEqual(png, try StudioCoverCard(theme: theme, title: "", site: site).png())
      XCTAssertNotEqual(png, try StudioCoverCard(theme: theme, title: title, site: "").png())
      XCTAssertNotEqual(
        png, try StudioCoverCard(theme: theme, title: changedTitle, site: site).png(),
        theme.rawValue)
      XCTAssertNotEqual(
        png, try StudioCoverCard(theme: theme, title: title, site: changedSite).png(),
        theme.rawValue)
    }
  }

  func testIllustrationsPreserveUnknownSymbols() {
    let symbols = [
      "photo", "books.vertical", "dot.radiowaves.left.and.right", "folder",
      "magnifyingglass", "checklist", "sparkles", "calendar",
    ]
    XCTAssertEqual(Set(symbols.compactMap(StudioArtwork.emptyState(for:))).count, 8)
    XCTAssertNil(StudioArtwork.emptyState(for: "exclamationmark.triangle"))
  }

  func testInlineLayoutCentersWithoutCroppingOrUpscaling() throws {
    let bounds = NSRect(x: 17, y: 20, width: 470, height: 200)
    let rect = try XCTUnwrap(
      MarkdownInlineImageLayout.fittedRect(
        image: CGSize(width: 1200, height: 630), in: bounds))
    XCTAssertEqual(rect.midX, bounds.midX, accuracy: 0.01)
    XCTAssertEqual(rect.midY, bounds.midY, accuracy: 0.01)
    XCTAssertEqual(rect.width / rect.height, 1200.0 / 630, accuracy: 0.001)
    XCTAssertTrue(bounds.insetBy(dx: -0.1, dy: -0.1).contains(rect))
    let small = NSSize(width: 96, height: 48)
    XCTAssertEqual(MarkdownInlineImageLayout.fittedRect(image: small, in: bounds)?.size, small)
    XCTAssertNil(MarkdownInlineImageLayout.fittedRect(image: .zero, in: bounds))
    XCTAssertEqual(MarkdownInlineImageLayout.height(column: 628, html: false), 164)
    XCTAssertEqual(MarkdownInlineImageLayout.height(column: 640, html: false), 164)
    XCTAssertEqual(MarkdownInlineImageLayout.height(column: 680, html: false), 244)
    XCTAssertEqual(MarkdownInlineImageLayout.height(column: 1100, html: false), 280)
    XCTAssertEqual(MarkdownInlineImageLayout.height(column: 1100, html: true), 164)
    XCTAssertEqual(MarkdownInlineImageLayout.height(column: 150, html: false), 128)
  }

  func testCodeCopyUsesBodyCoordinatesAndRejectsAStaleOrOpenFence() throws {
    let body = "前言 🪴\n~~~swift\n  print(42)\n~~~\n"
    let range = NSRange(location: (body as NSString).range(of: "print").location, length: 0)
    let service = MarkdownCursorContextService()
    let match = try XCTUnwrap(service.fenceMatch(in: body, selectedRange: range))
    XCTAssertEqual(match.languageHint, "swift")
    XCTAssertEqual(
      MarkdownCodeCopy.source(in: body, selectedRange: range, expected: match),
      "  print(42)\n")
    XCTAssertNil(MarkdownCodeCopy.source(in: "abc\n" + body, selectedRange: range, expected: match))
    let open = String(body.dropLast(4))
    let incomplete = try XCTUnwrap(service.fenceMatch(in: open, selectedRange: range))
    XCTAssertNil(MarkdownCodeCopy.source(in: open, selectedRange: range, expected: incomplete))
  }
}
