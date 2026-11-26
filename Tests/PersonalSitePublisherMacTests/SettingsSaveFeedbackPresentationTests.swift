import XCTest

@testable import PersonalSitePublisherMac

final class SettingsSaveFeedbackPresentationTests: XCTestCase {
  func testIdleSettingsHaveNoPersistentSuccessOrAutosaveNotice() {
    let idle = SettingsSaveStatusPresentation(
      hasUnsavedChanges: false, lastSaveError: nil,
      isRecoveryWriteProtected: false, recoveryMessage: nil)
    XCTAssertEqual(idle.kind, .idle)
    XCTAssertFalse(idle.isVisible)
    XCTAssertFalse(idle.canRetry)
  }

  func testSavingRemainsVisibleAndFailurePreservesRetry() {
    let saving = SettingsSaveStatusPresentation(
      hasUnsavedChanges: true, lastSaveError: nil,
      isRecoveryWriteProtected: false, recoveryMessage: nil)
    XCTAssertEqual(saving.kind, .saving)
    XCTAssertTrue(saving.isVisible)
    let failed = SettingsSaveStatusPresentation(
      hasUnsavedChanges: true, lastSaveError: "Synthetic failure",
      isRecoveryWriteProtected: false, recoveryMessage: nil)
    XCTAssertEqual(failed.kind, .error)
    XCTAssertTrue(failed.isVisible)
    XCTAssertTrue(failed.canRetry)
  }

  func testBackupWarningAndWriteProtectionKeepTheirDistinctRecoveryRules() {
    let warning = SettingsSaveStatusPresentation(
      hasUnsavedChanges: false, lastSaveError: "Backup fixture failure",
      isRecoveryWriteProtected: false, recoveryMessage: nil)
    XCTAssertEqual(warning.kind, .warning)
    XCTAssertTrue(warning.isVisible)
    XCTAssertFalse(warning.canRetry)
    let protected = SettingsSaveStatusPresentation(
      hasUnsavedChanges: true, lastSaveError: "Save fixture failure",
      isRecoveryWriteProtected: true, recoveryMessage: "Protected fixture")
    XCTAssertEqual(protected.kind, .error)
    XCTAssertEqual(protected.title, "Protected fixture")
    XCTAssertTrue(protected.isVisible)
    XCTAssertFalse(protected.canRetry)
  }
}
