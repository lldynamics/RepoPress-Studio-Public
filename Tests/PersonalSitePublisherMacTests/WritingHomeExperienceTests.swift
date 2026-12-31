import Foundation
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WritingHomeExperienceTests: XCTestCase {
  func testSwitchingModesKeepsEarlierAndSubsequentCustomizations() throws {
    let suite = "WritingHomeExperienceTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("review", forKey: "writing.preferredLayout")
    defaults.set(false, forKey: "writing.showCover")
    XCTAssertNil(defaults.string(forKey: WritingExperience.key))
    WritingExperience.simple.choose(in: defaults)
    XCTAssertEqual(defaults.string(forKey: "writing.preferredLayout"), "review")
    XCTAssertTrue(defaults.bool(forKey: "writing.compactFormatting"))
    XCTAssertTrue(defaults.bool(forKey: "workspace.markdownCompactHeader"))
    defaults.set(false, forKey: "writing.compactFormatting")
    WritingExperience.blog.choose(in: defaults)
    XCTAssertFalse(defaults.bool(forKey: "writing.showCover"))
    XCTAssertTrue(defaults.bool(forKey: "writing.showSummary"))
    XCTAssertFalse(defaults.bool(forKey: "workspace.markdownCompactHeader"))
    WritingExperience.simple.choose(in: defaults)
    XCTAssertFalse(defaults.bool(forKey: "writing.compactFormatting"))
    XCTAssertFalse(defaults.bool(forKey: "writing.showSummary"))
    XCTAssertEqual(defaults.string(forKey: "writing.preferredLayout"), "review")
  }

  func testFreshModesApplyTheExistingLayoutAndToolbarPreferences() throws {
    let suite = "WritingHomeExperienceTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for mode in WritingExperience.allCases {
      mode.choose(in: defaults)
      XCTAssertEqual(defaults.string(forKey: WritingExperience.key), mode.rawValue)
      XCTAssertEqual(defaults.string(forKey: "writing.preferredLayout"), mode.layout)
      XCTAssertEqual(defaults.bool(forKey: "writing.compactFormatting"), mode == .simple)
      XCTAssertEqual(defaults.bool(forKey: "writing.showCover"), mode == .blog)
      XCTAssertEqual(defaults.bool(forKey: "writing.toolbarLabels"), mode != .simple)
    }
  }

  func testAllSectionsUseTheSameFilterAndOrderingAsTheirFiveRowPreview() {
    let cutoff = Date(timeIntervalSince1970: 100)
    let articles = (0..<45).map { index in
      var item = WritingHomeView.Article(
        id: UUID(), title: String(index), updated: cutoff.addingTimeInterval(Double(index % 5 - 3)),
        isLocal: index.isMultiple(of: 4), isReady: index.isMultiple(of: 2),
        needsReview: index.isMultiple(of: 3), due: nil)
      if index.isMultiple(of: 5) { item.issue = .save }
      return item
    }
    let summary = WritingHomeView.Summary(articles, cutoff: cutoff)
    let sections: [(WritingHomeView.SectionKind, WritingHomeView.Group)] = [
      (.urgent, summary.urgent), (.recent, summary.recent), (.review, summary.review),
      (.ready, summary.ready), (.overdue, summary.overdue),
    ]
    for (kind, preview) in sections {
      let complete = kind.all(in: articles, cutoff: cutoff)
      XCTAssertGreaterThan(complete.count, 5)
      XCTAssertEqual(complete.count, preview.count)
      XCTAssertEqual(complete.prefix(5).map(\.id), preview.rows.map(\.id))
      XCTAssertEqual(Set(complete.map(\.id)).count, complete.count)
    }
  }
}
