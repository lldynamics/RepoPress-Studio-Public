import XCTest

@testable import PublishingWorkbenchCore

final class MarkdownEditorAnalysisServiceTests: XCTestCase {
  private let markdown = """
    # 标题

    ### 跳级章节
    ![](images/cover-photo.png)

    ## 风险章节
    api_key = "abcdefghijklmnopqrstuvwxyz"

    引用[^missing]
    """

  func testBuildsDiagnosticsAndOutlineInOneSnapshot() {
    let snapshot = MarkdownEditorAnalysisService().analyze(markdown)

    XCTAssertTrue(snapshot.diagnostics.contains { $0.id.hasPrefix("heading-jump") })
    XCTAssertTrue(snapshot.diagnostics.contains { $0.id.hasPrefix("image-alt") })
    XCTAssertTrue(snapshot.diagnostics.contains { $0.id.hasPrefix("missing-footnote") })
    XCTAssertEqual(snapshot.outlineItems.map(\.title), ["标题", "跳级章节", "风险章节"])
    XCTAssertEqual(snapshot.outlineItems.last?.publicRiskSummary.errorCount, 1)
  }

  func testTypingAnalysisCanSkipOutlineWork() {
    let snapshot = MarkdownEditorAnalysisService().analyze(
      markdown,
      includeOutline: false
    )

    XCTAssertFalse(snapshot.diagnostics.isEmpty)
    XCTAssertTrue(snapshot.outlineItems.isEmpty)
  }

  func testBackgroundAnalysisMatchesSynchronousSnapshot() async {
    let service = MarkdownEditorAnalysisService()
    let expected = service.analyze(markdown)
    let background = await service.analyzeInBackground(markdown)

    XCTAssertEqual(background.diagnostics, expected.diagnostics)
    XCTAssertEqual(background.outlineItems.map(\.level), expected.outlineItems.map(\.level))
    XCTAssertEqual(background.outlineItems.map(\.title), expected.outlineItems.map(\.title))
    XCTAssertEqual(
      background.outlineItems.map(\.sectionRange),
      expected.outlineItems.map(\.sectionRange)
    )
    XCTAssertEqual(
      background.outlineItems.map(\.publicRiskSummary.errorCount),
      expected.outlineItems.map(\.publicRiskSummary.errorCount)
    )
  }

  @MainActor
  func testAlreadyCancelledBackgroundAnalysisDoesNotScanOrPopulateCache() async {
    let service = MarkdownEditorAnalysisService(cache: MarkdownEditorAnalysisCache(capacity: 2))
    let task = Task { @MainActor in
      await service.analyzeInBackground("# Synthetic\n\nBody")
    }
    task.cancel()
    let snapshot = await task.value
    XCTAssertEqual(snapshot, .empty)
    XCTAssertEqual(service.debugDiagnosticScanCount, 0)
    XCTAssertEqual(service.debugOutlineScanCount, 0)
  }

  func testBoundedCacheReusesDiagnosticsOnOutlineUpgradeAndEvictsOldestEntry() {
    let cache = MarkdownEditorAnalysisCache(capacity: 2)
    let service = MarkdownEditorAnalysisService(cache: cache)

    // 1. Typing pass skips outline work -> 1 diagnostic scan, 0 outline scans.
    let typingSnapshot = service.analyze(markdown, includeOutline: false)
    XCTAssertFalse(typingSnapshot.diagnostics.isEmpty)
    XCTAssertTrue(typingSnapshot.outlineItems.isEmpty)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 0)

    // 2. Opening the outline panel upgrades the cached entry without rescanning diagnostics!
    let fullSnapshot = service.analyze(markdown, includeOutline: true)
    XCTAssertEqual(fullSnapshot.diagnostics, typingSnapshot.diagnostics)
    XCTAssertEqual(fullSnapshot.outlineItems.count, 3)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)

    // 3. Dual-editor / tab switch hit reuses both diagnostics and outline!
    let repeatSnapshot = service.analyze(markdown, includeOutline: true)
    XCTAssertEqual(repeatSnapshot, fullSnapshot)
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)

    // 4. Navigation-only request projects clean risk summaries without rescanning!
    let navOnly = service.analyze(markdown, includeOutline: false, includeOutlineNavigation: true)
    XCTAssertTrue(navOnly.outlineItems.allSatisfy(\.publicRiskSummary.isClear))
    XCTAssertEqual(service.debugDiagnosticScanCount, 1)
    XCTAssertEqual(service.debugOutlineScanCount, 1)

    // 5. Bounded LRU capacity (2) evicts oldest document cleanly.
    _ = service.analyze("# Doc B\nBody B", includeOutline: false)
    _ = service.analyze("# Doc C\nBody C", includeOutline: false)
    XCTAssertEqual(service.debugDiagnosticScanCount, 3)
    _ = service.analyze(markdown, includeOutline: false)
    XCTAssertEqual(service.debugDiagnosticScanCount, 4)
  }
}
