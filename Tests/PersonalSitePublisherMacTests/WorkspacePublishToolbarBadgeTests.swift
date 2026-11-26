import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class WorkspacePublishToolbarBadgeTests: XCTestCase {
  func testPrimaryActionUsesUpdateOnlyForPublishedArticle() {
    XCTAssertEqual(
      WorkspacePreparePublishToolbarButton.primaryActionTitle(isPublished: true), "更新文章")
    XCTAssertEqual(
      WorkspacePreparePublishToolbarButton.primaryActionTitle(isPublished: false), "发布这篇")
  }

  func testPrimaryActionIsDisabledWithoutCurrentArticleOrWhileBusy() {
    let noArticle = PublishCommandAction(currentArticleID: nil, publishAll: {})
    XCTAssertFalse(WorkspacePreparePublishToolbarButton.isPrimaryActionEnabled(noArticle))

    let busy = PublishCommandAction(
      currentArticleID: UUID(), isBusy: true, publishArticle: {}, publishAll: {})
    XCTAssertFalse(WorkspacePreparePublishToolbarButton.isPrimaryActionEnabled(busy))
  }

  func testBlockingStatusShowsTheCompleteChecklistCount() {
    // Content and publish-condition blockers both use the error severity.
    XCTAssertEqual(
      WorkspacePublishToolbarBadge.make(severity: .error, count: 6),
      .blockingCount(6)
    )
  }

  func testWarningOnlyStatusShowsADot() {
    XCTAssertEqual(
      WorkspacePublishToolbarBadge.make(severity: .warning, count: 6),
      .warningDot
    )
  }

  func testReadyAndPendingStatusesShowNoBadge() {
    for severity in [PublishingStatusSeverity.ready, .pending] {
      XCTAssertEqual(
        WorkspacePublishToolbarBadge.make(severity: severity, count: 6),
        .none
      )
    }
  }

  func testOtherNonblockingStatusesShowNoBadge() {
    for severity in [PublishingStatusSeverity.information, .active] {
      XCTAssertEqual(
        WorkspacePublishToolbarBadge.make(severity: severity, count: 6),
        .none
      )
    }
  }

  func testZeroOrMissingCountShowsNoBadge() {
    for severity in [PublishingStatusSeverity.error, .warning, .ready, .pending] {
      for count: Int? in [0, nil] {
        XCTAssertEqual(
          WorkspacePublishToolbarBadge.make(severity: severity, count: count),
          .none
        )
      }
    }
  }

  func testNegativeCountShowsNoBadge() {
    for severity in [PublishingStatusSeverity.error, .warning] {
      XCTAssertEqual(
        WorkspacePublishToolbarBadge.make(severity: severity, count: -1),
        .none
      )
    }
  }
}

@MainActor
final class WorkspacePreparePublishToolbarHelpTests: XCTestCase {
  func testNoCurrentArticleDoesNotExposeUnrelatedReadiness() {
    let help = WorkspacePreparePublishToolbarButton.publishHelp(
      for: status(count: 2), hasCurrentArticle: false)
    XCTAssertFalse(help.contains("FirstReason"))
    XCTAssertFalse(help.contains("StatusValue"))
    XCTAssertFalse(help.isEmpty)
  }

  func testOutstandingWorkExplainsTheFirstReason() {
    let help = WorkspacePreparePublishToolbarButton.publishHelp(
      for: status(count: 2), hasCurrentArticle: true)
    XCTAssertTrue(help.contains("FirstReason"))
    XCTAssertFalse(help.contains("StatusValue"))
  }

  func testNothingOutstandingRepeatsTheStatus() {
    for count: Int? in [nil, 0] {
      let help = WorkspacePreparePublishToolbarButton.publishHelp(
        for: status(count: count), hasCurrentArticle: true)
      XCTAssertTrue(help.contains("StatusValue"))
      XCTAssertTrue(help.contains("FirstReason"))
    }
  }

  private func status(count: Int?) -> PublishingStatusPopoverItem {
    PublishingStatusPopoverItem(
      area: .draft, value: "StatusValue", detail: "FirstReason",
      statusImage: "checklist", color: .secondary, severity: .ready, count: count)
  }
}
