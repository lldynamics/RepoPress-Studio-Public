import PublishingDomainContracts
import XCTest

@testable import PersonalSitePublisherMac

final class RepositoryJinfangDualLedgerPresentationTests: XCTestCase {
  func testIntensityLevelsScaleWithCountAndWritingUnits() {
    XCTAssertEqual(
      JinfangDualLedgerPresentation.intensityLevel(articleCount: 0, writingUnits: 0), 0)
    XCTAssertEqual(
      JinfangDualLedgerPresentation.intensityLevel(articleCount: 1, writingUnits: 120), 1)
    XCTAssertEqual(
      JinfangDualLedgerPresentation.intensityLevel(articleCount: 1, writingUnits: 480), 2)
    XCTAssertEqual(
      JinfangDualLedgerPresentation.intensityLevel(articleCount: 1, writingUnits: 1_100), 3)
    XCTAssertEqual(
      JinfangDualLedgerPresentation.intensityLevel(articleCount: 2, writingUnits: 200), 4)
    XCTAssertEqual(
      JinfangDualLedgerPresentation.intensityLevel(articleCount: 1, writingUnits: 2_100), 4)
  }

  func testCellIndexMapsGridCoordinatesAndRejectsOutOfBounds() {
    let step = JinfangDualLedgerPresentation.cellSize + JinfangDualLedgerPresentation.cellGap
    XCTAssertEqual(
      JinfangDualLedgerPresentation.cellIndex(at: CGPoint(x: 2, y: 2), cellCount: 364),
      0
    )
    XCTAssertEqual(
      JinfangDualLedgerPresentation.cellIndex(
        at: CGPoint(x: step * 2 + 3, y: step * 4 + 3),
        cellCount: 364
      ),
      2 * 7 + 4
    )
    XCTAssertNil(
      JinfangDualLedgerPresentation.cellIndex(at: CGPoint(x: -1, y: 2), cellCount: 364)
    )
    XCTAssertNil(
      JinfangDualLedgerPresentation.cellIndex(
        at: CGPoint(x: 2, y: step * 8),
        cellCount: 364
      )
    )
    XCTAssertNil(
      JinfangDualLedgerPresentation.cellIndex(
        at: CGPoint(x: step * 10, y: 2),
        cellCount: 20
      )
    )
  }

  func testDefaultFeaturedCellAndDetailFormattingCoverPublicPrivateAndOverlapDays() {
    let emptyCell = JinfangDualLedgerDayCell(
      dayKey: "2026-11-08",
      ledger: .none,
      publicArticleCount: 0,
      publicWritingUnits: 0,
      privateArticleCount: 0,
      privateWritingUnits: 0
    )
    let pubCell = JinfangDualLedgerDayCell(
      dayKey: "2026-11-09",
      ledger: .publicOnly,
      publicArticleCount: 1,
      publicWritingUnits: 640,
      privateArticleCount: 0,
      privateWritingUnits: 0
    )
    let privCell = JinfangDualLedgerDayCell(
      dayKey: "2026-11-10",
      ledger: .privateOnly,
      publicArticleCount: 0,
      publicWritingUnits: 0,
      privateArticleCount: 1,
      privateWritingUnits: 320
    )
    let bothCell = JinfangDualLedgerDayCell(
      dayKey: "2026-11-11",
      ledger: .dualOverlap,
      publicArticleCount: 1,
      publicWritingUnits: 900,
      privateArticleCount: 2,
      privateWritingUnits: 510
    )
    let report = JinfangDualLedgerHeatmapReport(
      cells: [emptyCell, pubCell, privCell, bothCell],
      publicDays: 2,
      privateDays: 2,
      overlapDays: 1,
      publicArticleCount: 2,
      privateArticleCount: 3,
      publicWritingUnits: 1_540,
      privateWritingUnits: 830
    )

    XCTAssertEqual(JinfangDualLedgerPresentation.columnCount(for: report.cells.count), 1)
    XCTAssertEqual(
      JinfangDualLedgerPresentation.defaultFeaturedCell(in: report)?.dayKey, "2026-11-11")
    XCTAssertTrue(JinfangDualLedgerPresentation.detailLine(for: pubCell).contains("公开 1 篇"))
    XCTAssertTrue(JinfangDualLedgerPresentation.detailLine(for: privCell).contains("私密 1 篇"))
    XCTAssertTrue(JinfangDualLedgerPresentation.detailLine(for: bothCell).contains("公开 1 篇"))
    XCTAssertTrue(JinfangDualLedgerPresentation.detailLine(for: bothCell).contains("私密 2 篇"))
  }
}
