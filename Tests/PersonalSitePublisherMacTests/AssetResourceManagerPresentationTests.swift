import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class AssetResourceManagerPresentationTests: XCTestCase {
  @MainActor
  func testOpenDirectoryRequiresCurrentSiteAndPhysicalDirectoryAndReportsOpenFailure() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: root) }
    let site = root.appendingPathComponent("site")
    let assets = site.appendingPathComponent("images")
    try manager.createDirectory(at: assets, withIntermediateDirectories: true)
    try manager.createSymbolicLink(
      at: site.appendingPathComponent("link"), withDestinationURL: root)
    var opened: [URL] = []
    func attempt(_ path: String, active: URL? = nil, succeeds: Bool = true) -> String? {
      AssetResourceManagerPresentation.openDirectory(
        repository: site.path, assetRoot: path, activeRoot: (active ?? site).path
      ) { url in
        opened.append(url)
        return succeeds
      }
    }
    for path in ["link", "..", ".", "", "/images", "missing"] {
      XCTAssertNotNil(attempt(path))
    }
    XCTAssertNotNil(attempt("images", active: root))
    XCTAssertTrue(opened.isEmpty)
    XCTAssertNotNil(attempt("images", succeeds: false))
    XCTAssertNil(attempt("images"))
    XCTAssertEqual(
      opened.map(\.path), Array(repeating: assets.resolvingSymlinksInPath().path, count: 2))
  }

  func testFilterCasesExposeDistinctNonEmptyTitlesAndIDs() {
    let cases = AssetResourceManagerFilter.allCases
    XCTAssertEqual(cases.count, 4)
    XCTAssertEqual(Set(cases.map(\.id)).count, 4)
    for filter in cases {
      XCTAssertFalse(filter.title.isEmpty)
    }
    XCTAssertEqual(AssetResourceManagerPendingAction.cleanup.id, "cleanup")
    XCTAssertEqual(AssetResourceManagerPendingAction.compress.id, "compress")
  }

  func testIncompleteScanWarningCombinesAllReasons() {
    let warning = AssetResourceManagerPresentation.incompleteScanWarning(
      skippedMarkdownFileCount: 3,
      scannedSupplementalFileCount: 5,
      skippedSupplementalFileCount: 2,
      wasTruncated: true
    )
    XCTAssertTrue(warning.contains("3"))
    XCTAssertTrue(warning.contains("2"))
    XCTAssertTrue(warning.contains("预算") || warning.contains("budget"))
  }

  func testIncompleteScanWarningFlagsLegacyMissingSupplementalCounts() {
    let warning = AssetResourceManagerPresentation.incompleteScanWarning(
      skippedMarkdownFileCount: 0,
      scannedSupplementalFileCount: nil,
      skippedSupplementalFileCount: nil,
      wasTruncated: false
    )
    XCTAssertFalse(warning.isEmpty)
    XCTAssertTrue(warning.contains("旧扫描") || warning.contains("legacy") || warning.contains("站点"))
  }

  func testCleanupOutcomeDistinguishesFullAndPartialSuccess() {
    let clean = AssetResourceManagerPresentation.cleanupOutcome(
      movedToTrashCount: 4,
      needsReviewCount: 0,
      failedCount: 0
    )
    XCTAssertFalse(clean.isPartialSuccess)
    XCTAssertEqual(clean.detail, "已移入废纸篓 4 个资源。")

    let partial = AssetResourceManagerPresentation.cleanupOutcome(
      movedToTrashCount: 2,
      needsReviewCount: 1,
      failedCount: 1
    )
    XCTAssertTrue(partial.isPartialSuccess)
    XCTAssertTrue(partial.detail.contains("2 个资源"))
    XCTAssertTrue(partial.detail.contains("1 个已完成但未返回废纸篓位置"))
    XCTAssertTrue(partial.detail.contains("1 个未处理"))
  }

  func testCompressionOutcomeCalculatesPercentageAndPartialStatus() throws {
    let optimized = AssetResourceManagerPresentation.compressionOutcome(
      optimizedCount: 2,
      originalOptimizedBytes: 1_000_000,
      savedBytes: 250_000,
      skippedCount: 1,
      failedCount: 0,
      totalProcessed: 3
    )
    XCTAssertTrue(optimized.isPartialSuccess)
    let achievement = try XCTUnwrap(optimized.achievement)
    XCTAssertEqual(achievement.optimizedCount, 2)
    XCTAssertEqual(achievement.savedBytes, 250_000)
    XCTAssertEqual(achievement.savedPercentage, 25.0, accuracy: 0.001)
    XCTAssertEqual(achievement.totalProcessed, 3)
    XCTAssertTrue(optimized.detail.contains("1 张保留原文件"))

    let unchanged = AssetResourceManagerPresentation.compressionOutcome(
      optimizedCount: 0,
      originalOptimizedBytes: 0,
      savedBytes: 0,
      skippedCount: 0,
      failedCount: 0,
      totalProcessed: 2
    )
    XCTAssertFalse(unchanged.isPartialSuccess)
    XCTAssertNil(unchanged.achievement)
    XCTAssertEqual(unchanged.detail, "没有图片在优化后变得更小。")
  }
}
