import XCTest

@testable import PersonalSitePublisherMac

final class RestoreSheetExitPresentationTests: XCTestCase {
  func testSuccessfulRestoreWaitsForPreviewThenDataTaskDismissal() {
    var previewExit = RestoreExitAfterSheetDismissal()
    var dataTaskExit = RestoreExitAfterSheetDismissal()
    var exitCount = 0
    func dismissDataTask() {
      if dataTaskExit.consumeDismissal(of: .dataTask) {
        exitCount += 1
      }
    }

    previewExit.request(after: .restorePreview)
    dismissDataTask()
    XCTAssertEqual(exitCount, 0, "An early task dismissal must not exit")

    if previewExit.consumeDismissal(of: .restorePreview) {
      dataTaskExit.request(after: .dataTask)
    }
    XCTAssertTrue(dataTaskExit.isPending)
    XCTAssertEqual(exitCount, 0, "Closing the preview alone must not exit")

    dismissDataTask()
    dismissDataTask()
    XCTAssertEqual(exitCount, 1, "The task dismissal consumes the request once")
  }

  func testCancellationOrFailedPreparationLeavesBothDismissalsUnarmed() {
    var previewExit = RestoreExitAfterSheetDismissal()
    var dataTaskExit = RestoreExitAfterSheetDismissal()

    XCTAssertFalse(previewExit.consumeDismissal(of: .restorePreview))
    XCTAssertFalse(dataTaskExit.consumeDismissal(of: .dataTask))
  }

  func testStandalonePreviewOnlyReleasesExitForItsOwnDismissal() {
    var previewExit = RestoreExitAfterSheetDismissal()

    previewExit.request(after: .restorePreview)
    previewExit.request(after: .dataTask)
    XCTAssertFalse(previewExit.consumeDismissal(of: .dataTask))
    XCTAssertTrue(previewExit.isPending)
    XCTAssertTrue(previewExit.consumeDismissal(of: .restorePreview))
    XCTAssertFalse(previewExit.consumeDismissal(of: .restorePreview))
    XCTAssertFalse(previewExit.isPending)
  }
}
