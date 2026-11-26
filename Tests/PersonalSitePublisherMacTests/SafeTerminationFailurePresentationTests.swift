import Foundation
import PublishingDomainContracts
import XCTest

@testable import PersonalSitePublisherMac

final class SafeTerminationFailurePresentationTests: XCTestCase {
  func testPackageFailureIsNotPresentedAsAnEditorContentChange() {
    let package = SafeTerminationFailurePresentation.validation(
      .recoveryPackageUnavailable("payload-checksum-marker"))
    let content = SafeTerminationFailurePresentation.validation(.contentChanged)
    XCTAssertNotEqual(package.title, content.title)
    XCTAssertTrue(package.detail.contains("payload-checksum-marker"))
    XCTAssertNotEqual(package.detail, content.detail)
  }

  func testMissingSourceAndUnwritableDestinationKeepTheirOriginalReasons() {
    let missing = NSError(
      domain: NSCocoaErrorDomain, code: CocoaError.fileReadNoSuchFile.rawValue,
      userInfo: [NSLocalizedDescriptionKey: "missing-historical-attachment-marker"])
    let unwritable = NSError(
      domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue,
      userInfo: [NSLocalizedDescriptionKey: "unwritable-destination-marker"])
    let source = SafeTerminationFailurePresentation.recoveryExport(missing)
    let destination = SafeTerminationFailurePresentation.recoveryExport(unwritable)
    XCTAssertNotEqual(source.title, destination.title)
    XCTAssertTrue(source.detail.contains(missing.localizedDescription))
    XCTAssertTrue(destination.detail.contains(unwritable.localizedDescription))
  }

  func testPrimaryFailureAndReplacedPackageHaveDistinctGuidance() {
    let primary = SafeTerminationFailurePresentation.validation(
      .primaryUnavailable("missing-primary-marker"))
    let replaced = SafeTerminationFailurePresentation.validation(.recoveryPackageChanged)
    let busy = SafeTerminationFailurePresentation.validation(.savingInProgress)
    XCTAssertTrue(primary.detail.contains("missing-primary-marker"))
    XCTAssertNotEqual(primary.title, replaced.title)
    XCTAssertNotEqual(primary.title, busy.title)
  }
}
