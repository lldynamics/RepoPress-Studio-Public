import XCTest

@testable import PersonalSitePublisherMac

final class SettingsSearchSessionTests: XCTestCase {
  func testIndexedResultIDsAreUnique() {
    let ids = SettingsSearchIndex.allItems.map(\.id)
    XCTAssertEqual(Set(ids).count, ids.count)
  }

  func testOpeningAndReturningToResultsPreservesTheOriginalQuery() throws {
    var session = SettingsSearchSession()
    session.updateQuery("主题")
    let result = try XCTUnwrap(SettingsSearchIndex.search(query: session.query).first)

    session.open(result)
    XCTAssertEqual(session.query, "主题")
    XCTAssertTrue(session.canReturnToResults)
    XCTAssertEqual(session.sidebarQuery, "")
    XCTAssertEqual(session.highlight?.subsection, .appearanceTheme)

    // Browsing another page dismisses the cue without losing the way back.
    session.dismissHighlight()
    XCTAssertTrue(session.canReturnToResults)
    session.showResults()
    XCTAssertEqual(session.sidebarQuery, "主题")
    XCTAssertFalse(session.canReturnToResults)
    XCTAssertNil(session.highlight)
    XCTAssertTrue(SettingsSearchIndex.search(query: session.query).contains(result))
  }

  func testEditingOrClearingTheQueryLeavesTheOpenedResultState() throws {
    var session = SettingsSearchSession()
    session.updateQuery("主题")
    session.open(try XCTUnwrap(SettingsSearchIndex.search(query: session.query).first))

    session.updateQuery("字体")
    XCTAssertEqual(session.sidebarQuery, "字体")
    XCTAssertFalse(session.canReturnToResults)
    XCTAssertNil(session.highlight)

    session.updateQuery("")
    XCTAssertEqual(session.sidebarQuery, "")
    XCTAssertFalse(session.canReturnToResults)
  }

  func testAnOlderTimeoutCannotDismissANewerSelectionOfTheSameResult() throws {
    var session = SettingsSearchSession()
    session.updateQuery("主题")
    let result = try XCTUnwrap(SettingsSearchIndex.search(query: session.query).first)
    session.open(result)
    let firstID = try XCTUnwrap(session.highlight?.id)
    session.showResults()
    session.open(result)
    let secondID = try XCTUnwrap(session.highlight?.id)

    XCTAssertNotEqual(firstID, secondID)
    session.dismissHighlight(id: firstID)
    XCTAssertEqual(session.highlight?.id, secondID)
    session.dismissHighlight(id: secondID)
    XCTAssertNil(session.highlight)
  }

  func testEveryIndexedResultHighlightsItsDestinationTab() {
    for item in SettingsSearchIndex.allItems {
      var session = SettingsSearchSession()
      session.open(item)
      XCTAssertEqual(session.highlight?.subsection.tab, item.tab, item.id)
    }
  }

  func testReturnUsesFirstVisibleResultBeforeKeyboardSelection() throws {
    var session = SettingsSearchSession()
    let results = Array(SettingsSearchIndex.allItems.prefix(3))
    session.updateQuery("设置")

    XCTAssertNil(session.selectedResultID)
    XCTAssertEqual(session.resultToOpen(in: results), results.first)
    XCTAssertTrue(session.moveResultSelection(.next, in: results))
    XCTAssertEqual(session.selectedResultID, results[0].id)
    XCTAssertTrue(session.moveResultSelection(.next, in: results))
    XCTAssertEqual(session.resultToOpen(in: results), results[1])

    session.open(try XCTUnwrap(session.resultToOpen(in: results)))
    XCTAssertNil(session.resultToOpen(in: results))
    session.showResults()
    XCTAssertEqual(session.query, "设置")
    XCTAssertEqual(session.resultToOpen(in: results), results[1])
  }

  func testKeyboardSelectionStopsAtBoundariesAndUpStartsAtLastResult() {
    var session = SettingsSearchSession()
    let results = Array(SettingsSearchIndex.allItems.prefix(3))
    session.updateQuery("设置")

    XCTAssertTrue(session.moveResultSelection(.previous, in: results))
    XCTAssertEqual(session.selectedResultID, results.last?.id)
    XCTAssertTrue(session.moveResultSelection(.next, in: results))
    XCTAssertEqual(session.selectedResultID, results.last?.id)
    for _ in 0..<results.count {
      XCTAssertTrue(session.moveResultSelection(.previous, in: results))
    }
    XCTAssertEqual(session.selectedResultID, results.first?.id)
  }

  func testQueryEditAndEmptyResultsResetKeyboardSelection() {
    var session = SettingsSearchSession()
    let results = Array(SettingsSearchIndex.allItems.prefix(3))
    session.updateQuery("设置")
    session.moveResultSelection(.previous, in: results)

    session.updateQuery("主题")
    XCTAssertNil(session.selectedResultID)
    XCTAssertEqual(session.resultToOpen(in: results), results.first)
    session.moveResultSelection(.next, in: results)
    XCTAssertFalse(session.moveResultSelection(.next, in: []))
    XCTAssertNil(session.selectedResultID)
    XCTAssertNil(session.resultToOpen(in: []))

    session.updateQuery(" \n ")
    XCTAssertFalse(session.moveResultSelection(.next, in: results))
    XCTAssertNil(session.resultToOpen(in: results))
  }

  func testRemovedVisibleResultCannotBeOpenedEvenBeforeReconciliation() {
    var session = SettingsSearchSession()
    let results = Array(SettingsSearchIndex.allItems.prefix(3))
    session.updateQuery("设置")
    session.moveResultSelection(.previous, in: results)
    let visibleResults = Array(results.dropLast())

    XCTAssertEqual(session.resultToOpen(in: visibleResults), visibleResults.first)
    session.reconcileResults(visibleResults)
    XCTAssertNil(session.selectedResultID)
    session.moveResultSelection(.next, in: visibleResults)
    XCTAssertEqual(session.selectedResultID, visibleResults.first?.id)
    session.reconcileResults([])
    XCTAssertNil(session.selectedResultID)
    XCTAssertNil(session.resultToOpen(in: []))
  }

  func testVisibilityReconciliationPreservesAStillVisibleSelection() {
    var session = SettingsSearchSession()
    let results = Array(SettingsSearchIndex.allItems.prefix(3))
    session.updateQuery("设置")
    session.moveResultSelection(.next, in: results)
    session.moveResultSelection(.next, in: results)

    session.reconcileResults(Array(results.dropFirst()))
    XCTAssertEqual(session.selectedResultID, results[1].id)
    XCTAssertEqual(session.resultToOpen(in: Array(results.dropFirst())), results[1])
  }

  func testHiddenResultsDoNotAcceptKeyboardMovement() throws {
    var session = SettingsSearchSession()
    let results = Array(SettingsSearchIndex.allItems.prefix(3))
    session.updateQuery("设置")
    session.open(try XCTUnwrap(results.first))

    XCTAssertFalse(session.moveResultSelection(.next, in: results))
    XCTAssertNil(session.resultToOpen(in: results))
    XCTAssertEqual(session.query, "设置")
  }

  func testHighlightClipsToTheViewportAndStopsBeforeTheNextSection() {
    let highlight = SettingsSearchHighlight(subsection: .appearanceBehavior)
    let frame = highlight.visibleFrame(
      anchorFrames: [
        .appearanceBehavior: CGRect(x: 20, y: -40, width: 560, height: 0),
        .appearanceTheme: CGRect(x: 20, y: 180, width: 560, height: 0),
        // A stale frame from another page must not shorten this section.
        .aiConnection: CGRect(x: 20, y: 30, width: 560, height: 0),
      ],
      viewport: CGRect(x: 0, y: 0, width: 600, height: 400)
    )
    XCTAssertEqual(frame, CGRect(x: 20, y: 0, width: 560, height: 180))
  }

  func testHighlightDoesNotDrawForMissingOrOffscreenAnchors() {
    let highlight = SettingsSearchHighlight(subsection: .appearanceTheme)
    let viewport = CGRect(x: 0, y: 0, width: 600, height: 400)
    XCTAssertNil(highlight.visibleFrame(anchorFrames: [:], viewport: viewport))
    XCTAssertNil(
      highlight.visibleFrame(
        anchorFrames: [
          .appearanceTheme: CGRect(x: 20, y: 500, width: 560, height: 0)
        ],
        viewport: viewport
      )
    )
  }
}
