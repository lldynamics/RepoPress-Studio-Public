import AppKit
import Foundation
import PublishingDomainContracts
import PublishingTestSupport
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class WritingCalendarDayCellPresentationTests: XCTestCase {
  func testEmptyOrUnquantifiableDayKeepsOnlyDateWithoutZeroPlaceholders() {
    var day = makeDay()
    var value = presentation(day)
    XCTAssertNil(value.publicationText)
    XCTAssertNil(value.addedText)
    XCTAssertNil(value.removedText)
    XCTAssertTrue(value.accessibilityValue.isEmpty)
    XCTAssertEqual(value.intensityLevel, 0)

    day.hasUnquantifiedEditingActivity = true
    value = presentation(day)
    XCTAssertNil(value.publicationText)
    XCTAssertNil(value.addedText)
    XCTAssertNil(value.removedText)
    XCTAssertFalse(value.accessibilityValue.isEmpty)
    XCTAssertEqual(value.intensityLevel, 0)
  }

  func testUnpublishedEditingDayShowsIndependentAdditionAndDeletionLabels() {
    var day = makeDay()
    day.observedAddedWritingUnits = 120
    day.observedRemovedWritingUnits = 30
    let value = presentation(day)
    XCTAssertNil(value.publicationText)
    XCTAssertTrue(value.addedText?.contains("120") == true)
    XCTAssertTrue(value.removedText?.contains("30") == true)
    XCTAssertTrue(value.accessibilityValue.contains("120"))
    XCTAssertTrue(value.accessibilityValue.contains("30"))
    XCTAssertGreaterThan(value.intensityLevel, 0)
  }

  func testPublicationCountDoesNotUseArticleLengthAsEditingActivity() {
    let value = presentation(makeDay(publicationCount: 2))
    XCTAssertTrue(value.publicationText?.contains("2") == true)
    XCTAssertNil(value.addedText)
    XCTAssertNil(value.removedText)
    XCTAssertEqual(value.intensityLevel, 2)
  }

  func testKnownZeroIsHiddenAndRemovalOnlyDayStillEmphasizesActivity() {
    var day = makeDay()
    day.observedAddedWritingUnits = 0
    day.observedRemovedWritingUnits = 0
    var value = presentation(day)
    XCTAssertNil(value.addedText)
    XCTAssertNil(value.removedText)
    XCTAssertEqual(value.intensityLevel, 0)
    day.observedRemovedWritingUnits = 1
    value = presentation(day)
    XCTAssertNil(value.addedText)
    XCTAssertNotNil(value.removedText)
    XCTAssertEqual(value.intensityLevel, 1)
  }

  func testIntensityNormalizesPublicationAndEditingSeparatelyBeforeTakingMaximum() {
    XCTAssertEqual(level(articles: 1, added: 500), 1)
    XCTAssertEqual(level(articles: 2, added: 500), 2)
    XCTAssertEqual(level(articles: 1, added: 1_000), 2)
    XCTAssertEqual(level(articles: 2, added: 1_000), 2)
    XCTAssertEqual(level(articles: 0, added: 250, removed: 250), 1)
  }

  func testIntensityHasBoundedMonotonicLevelsIncludingThresholdsAndExtremeCounts() {
    XCTAssertEqual((0...6).map { level(articles: $0) }, [0, 1, 2, 3, 4, 4, 4])
    let amounts = [0, 1, 500, 501, 1_000, 1_001, 1_500, 1_501, 2_000, 2_001]
    XCTAssertEqual(amounts.map { level(added: $0) }, [0, 1, 1, 2, 2, 3, 3, 4, 4, 4])
    XCTAssertEqual(level(articles: Int.max, added: Int.max, removed: Int.max), 4)
    XCTAssertEqual(level(articles: -1, added: -1, removed: nil), 0)
    let opacities = (0...4).map { presentation(makeDay(publicationCount: $0)).backgroundOpacity }
    XCTAssertEqual(opacities, opacities.sorted())
    XCTAssertLessThanOrEqual(opacities.last ?? 1, 0.18)
  }

  func testLargeCountsRemainUnabbreviatedAndAccessibleWithPartialEvidence() {
    var day = makeDay(publicationCount: 1)
    day.observedAddedWritingUnits = Int.max
    day.observedRemovedWritingUnits = 1
    day.hasUnquantifiedEditingActivity = true
    let value = presentation(day)
    let fullNumber = Int.max.formatted(.number.locale(Locale(identifier: "en_US")))
    XCTAssertTrue(value.addedText?.contains(fullNumber) == true)
    XCTAssertTrue(value.accessibilityValue.contains(fullNumber))
    XCTAssertTrue(value.accessibilityValue.contains("1"))
    var complete = day
    complete.hasUnquantifiedEditingActivity = false
    XCTAssertNotEqual(value.accessibilityValue, presentation(complete).accessibilityValue)
  }

  func testEditingCountsUsePlusAndUnicodeMinusWithFullAccessibleValues() {
    var day = makeDay()
    day.observedAddedWritingUnits = 10_000
    day.observedRemovedWritingUnits = 10_000
    let value = presentation(day)
    XCTAssertEqual(value.addedText, "+10,000")
    XCTAssertEqual(value.removedText, "−10,000")
    XCTAssertFalse(value.addedText?.contains("字/词") == true)
    XCTAssertFalse(value.removedText?.contains("删") == true)
    XCTAssertTrue(value.accessibilityValue.contains("10,000"))
    XCTAssertNotEqual(
      value.accessibilityValue, [value.addedText, value.removedText].compactMap { $0 }.joined())
  }

  func testEditingCountVariantsCompactLargeNumbersWithoutChangingFullEvidence() {
    var day = makeDay()
    day.observedAddedWritingUnits = Int.max
    day.observedRemovedWritingUnits = Int.max
    let value = presentation(day)
    for style in WritingCalendarDayCellPresentation.EditingNumberStyle.allCases {
      XCTAssertTrue(value.addedText(style: style)?.hasPrefix("+") == true)
      XCTAssertTrue(value.removedText(style: style)?.hasPrefix("−") == true)
    }
    let full = value.addedText ?? ""
    XCTAssertLessThan((value.addedText(style: .compact) ?? "").count, full.count)
    XCTAssertLessThan((value.addedText(style: .scientific) ?? "").count, full.count)
    XCTAssertTrue(
      value.accessibilityValue.contains(
        Int.max.formatted(.number.locale(Locale(identifier: "en_US")))))
    day.observedAddedWritingUnits = 0
    day.observedRemovedWritingUnits = nil
    let empty = presentation(day)
    for style in WritingCalendarDayCellPresentation.EditingNumberStyle.allCases {
      XCTAssertNil(empty.addedText(style: style))
      XCTAssertNil(empty.removedText(style: style))
    }
    XCTAssertTrue(empty.accessibilityValue.isEmpty)
  }

  @MainActor
  func testRenderActualCalendarGridPreviewWithSignCounts() throws {
    // Render the same grid used by the product; no window, application launch,
    // clipboard or user workspace is involved in this synthetic preview.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
    var days = try (1...30).map { number in
      let date = try XCTUnwrap(calendar.date(byAdding: .day, value: number - 1, to: start))
      return WritingCalendarDay(
        dayKey: String(format: "2026-11-%02d", number), date: date, isInRange: true)
    }
    for (index, count) in [(0, 1), (1, 2), (4, 1)] {
      days[index].archivedArticles = (0..<count).map { _ in
        WritingCalendarArticle(
          id: UUID(), title: "Synthetic", currentWritingUnits: 1, publicationDate: days[index].date)
      }
    }
    for (index, added, removed) in [
      (0, 10_000, 0), (1, 10_000, 10_000), (2, 1_800_000, 600_000),
      (6, 1_100, 0), (7, Int.max, Int.max),
    ] {
      days[index].observedAddedWritingUnits = added
      days[index].observedRemovedWritingUnits = removed
    }
    days[3].hasUnquantifiedEditingActivity = true
    let report = WritingCalendarMonth(
      monthStart: start, days: days, undatedArticleCount: 1,
      rangeArticles: days.flatMap(\.archivedArticles), writingChanges: []
    )
    let view = WritingCalendarView(
      scopeTitle: "Synthetic", loadMonth: { _, _, _, _ in report }, onOpenDraft: { _ in })
    let output = TestTemporaryDirectory.rootURL
      .appendingPathComponent("writing-calendar-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    addTeardownBlock {
      try FileManager.default.removeItem(at: output)
    }
    for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
      let content = view.calendarGrid(report)
        .padding(16)
        .frame(width: 700)
        .background(.background)
        .environment(\.colorScheme, scheme)
      let renderer = ImageRenderer(content: content)
      renderer.scale = 2
      let cgImage = try XCTUnwrap(renderer.cgImage)
      let png = try XCTUnwrap(
        NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]))
      try png.write(to: output.appendingPathComponent("calendar-sign-grid-\(name).png"))
      let decoded = try XCTUnwrap(NSBitmapImageRep(data: png))
      XCTAssertEqual(decoded.pixelsWide, 1_400)
      XCTAssertGreaterThan(decoded.pixelsHigh, 0)
    }
  }

  @MainActor
  func testCalendarChangeSubtotalRejectsOverflowAndKeepsKnownPartialEvidence() {
    let article = WritingCalendarArticle(
      id: UUID(), title: "Synthetic", currentWritingUnits: 0, publicationDate: makeDay().date)
    func change(added: Int?, removed: Int?) -> WritingCalendarChange {
      WritingCalendarChange(
        article: article,
        activity: DraftWritingActivityDay(
          dayKey: "2026-10-31", netWritingUnits: (added ?? 0) - (removed ?? 0), bodySaveCount: 1,
          addedWritingUnits: added, removedWritingUnits: removed))
    }
    let known = change(added: 5, removed: 2)
    let totals = WritingCalendarChangeStatistics.knownTotals(
      for: [known, change(added: nil, removed: nil)])
    XCTAssertEqual(totals?.added, 5)
    XCTAssertEqual(totals?.removed, 2)
    XCTAssertNil(WritingCalendarChangeStatistics.knownTotals(for: []))
    XCTAssertNil(
      WritingCalendarChangeStatistics.knownTotals(
        for: [change(added: Int.max, removed: 0), known]))
    XCTAssertNil(
      WritingCalendarChangeStatistics.knownTotals(
        for: [change(added: 0, removed: Int.max), known]))
  }

  private func presentation(_ day: WritingCalendarDay) -> WritingCalendarDayCellPresentation {
    WritingCalendarDayCellPresentation(day: day, locale: Locale(identifier: "en_US"))
  }

  private func level(articles: Int = 0, added: Int? = nil, removed: Int? = nil) -> Int {
    WritingCalendarDayCellPresentation.intensityLevel(
      publicationCount: articles, addedWritingUnits: added, removedWritingUnits: removed
    )
  }

  private func makeDay(publicationCount: Int = 0) -> WritingCalendarDay {
    let date = Date(timeIntervalSince1970: 1_793_491_200)
    var day = WritingCalendarDay(dayKey: "2026-10-31", date: date, isInRange: true)
    day.archivedArticles = (0..<publicationCount).map { _ in
      WritingCalendarArticle(
        id: UUID(), title: "Synthetic", currentWritingUnits: 50_000, publicationDate: date)
    }
    return day
  }
}
