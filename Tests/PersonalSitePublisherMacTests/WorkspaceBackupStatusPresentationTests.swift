import Foundation
import PublishingDomainContracts
import XCTest

@testable import PersonalSitePublisherMac

final class WorkspaceBackupStatusPresentationTests: XCTestCase {
  func testDisabledUnconfiguredScheduleDoesNotClaimBackupExists() {
    let status = makeStatus()

    XCTAssertEqual(status.frequency, .off)
    XCTAssertEqual(status.copyState, .noRecord)
    XCTAssertFalse(status.hasFullValidationRecord)
    XCTAssertNil(status.lastBackupAt)
  }

  func testEnabledScheduleWithoutCompletedBackupStillHasNoRecord() {
    let status = makeStatus(settings: .init(frequency: .daily))

    XCTAssertEqual(status.frequency, .daily)
    XCTAssertEqual(status.copyState, .noRecord)
  }

  func testDisablingSchedulePreservesExistingBackupAndSuccessDate() {
    let date = Date(timeIntervalSince1970: 100)
    let status = makeStatus(
      settings: .init(
        frequency: .off, lastBackupAt: date, lastBackupPath: "/backup/last.psworkspacebackup"),
      cloudUploadStatus: .localCopyComplete,
      hasFullValidationRecord: true
    )

    XCTAssertEqual(status.frequency, .off)
    XCTAssertEqual(status.copyState, .localAvailable)
    XCTAssertEqual(status.lastBackupAt, date)
    XCTAssertTrue(status.hasFullValidationRecord)
  }

  func testLocalAccessAndDirectoryValidationDateDoNotImplyFullIntegrityValidation() {
    let status = makeStatus(
      settings: .init(lastValidationAt: Date(), lastBackupPath: "/backup/last.psworkspacebackup"),
      cloudUploadStatus: .localCopyComplete,
      statusLevel: .success,
      statusMessage: "已校验 0 个自动备份"
    )

    XCTAssertEqual(status.copyState, .localAvailable)
    XCTAssertFalse(status.hasFullValidationRecord)
    XCTAssertTrue(status.issues.isEmpty)
  }

  func testOtherCloudProviderStaysUnknownRatherThanConfirmingUpload() {
    let status = makeStatus(
      settings: .init(
        destinationPath: "/fixture/Library/CloudStorage/Provider/Backups",
        lastBackupPath: "/fixture/Library/CloudStorage/Provider/Backups/last.psworkspacebackup"
      ),
      cloudUploadStatus: .localCopyComplete
    )

    XCTAssertEqual(status.copyState, .localAvailable)
    XCTAssertFalse(status.hasFullValidationRecord)
  }

  func testICloudEvidenceStatesRemainDistinct() {
    let settings = WorkspaceBackupScheduleSettings(lastBackupPath: "/backup/last.psworkspacebackup")
    let cases: [(WorkspaceBackupCloudUploadStatus, WorkspaceBackupStatusPresentation.CopyState)] = [
      (.iCloudFileUnrecognized, .iCloudUnrecognized),
      (.waitingForUpload, .waitingForUpload),
      (.uploadConfirmed, .uploadConfirmed),
      (.uploadFailed("离线"), .uploadFailed("离线")),
    ]

    for (input, expected) in cases {
      let status = makeStatus(settings: settings, cloudUploadStatus: input)
      XCTAssertEqual(status.copyState, expected)
      XCTAssertFalse(status.hasFullValidationRecord)
    }
  }

  func testUnavailableCorruptAndUnconfirmedCopiesCannotKeepCachedValidationClaim() {
    let settings = WorkspaceBackupScheduleSettings(lastBackupPath: "/backup/last.psworkspacebackup")
    let cases: [(WorkspaceBackupCloudUploadStatus, WorkspaceBackupStatusPresentation.CopyState)] = [
      (.noBackup, .statusUnknown),
      (.backupUnavailable, .unavailable),
      (.manifestCorrupt, .corrupt),
    ]

    for (input, expected) in cases {
      let status = makeStatus(
        settings: settings, cloudUploadStatus: input, hasFullValidationRecord: true
      )
      XCTAssertEqual(status.copyState, expected)
      XCTAssertFalse(status.hasFullValidationRecord)
      XCTAssertTrue(status.needsAttention)
    }
  }

  func testInitialCloudStatusWithPersistedPathIsUnconfirmedRatherThanMissing() {
    let status = makeStatus(
      settings: .init(lastBackupAt: Date(), lastBackupPath: "/backup/last.psworkspacebackup"),
      cloudUploadStatus: .noBackup,
      hasFullValidationRecord: true
    )

    XCTAssertEqual(status.copyState, .statusUnknown)
    XCTAssertFalse(status.hasPriorCheckResult)
    XCTAssertFalse(status.hasFullValidationRecord)
  }

  func testPublishedCopyStatesArePresentedAsPriorChecks() {
    let settings = WorkspaceBackupScheduleSettings(lastBackupPath: "/backup/last.psworkspacebackup")
    let cloudStatuses: [WorkspaceBackupCloudUploadStatus] = [
      .localCopyComplete, .backupUnavailable, .iCloudFileUnrecognized, .waitingForUpload,
      .uploadConfirmed, .uploadFailed("离线"), .manifestCorrupt,
    ]
    for cloudStatus in cloudStatuses {
      let status = makeStatus(settings: settings, cloudUploadStatus: cloudStatus)
      XCTAssertTrue(status.hasPriorCheckResult)
    }
  }

  func testHistoricalTimestampWithoutPathIsUnknownRatherThanAvailable() {
    let status = makeStatus(
      settings: .init(lastBackupAt: Date()), cloudUploadStatus: .uploadConfirmed,
      hasFullValidationRecord: true
    )

    XCTAssertEqual(status.copyState, .locationUnknown)
    XCTAssertFalse(status.hasFullValidationRecord)
    XCTAssertTrue(status.needsAttention)
  }

  func testCurrentErrorsAndInvalidHistoryRemainVisibleBesideConfirmedUpload() {
    let status = makeStatus(
      settings: .init(lastBackupPath: "/backup/last.psworkspacebackup", lastError: "旧错误"),
      cloudUploadStatus: .uploadConfirmed,
      invalidRecentBackupCount: 2,
      statusLevel: .error,
      statusMessage: "最近备份失败"
    )

    XCTAssertEqual(status.copyState, .uploadConfirmed)
    XCTAssertEqual(status.issues.count, 2)
    XCTAssertTrue(status.issues.contains("最近备份失败"))
    XCTAssertFalse(status.issues.contains("旧错误"))
    XCTAssertTrue(status.needsAttention)
  }

  func testPersistedBackupErrorSurvivesSuccessfulInventoryRefresh() {
    let status = makeStatus(
      settings: .init(lastBackupPath: "/backup/last.psworkspacebackup", lastError: "备份写入失败"),
      cloudUploadStatus: .localCopyComplete,
      statusLevel: .success,
      statusMessage: "已校验 1 个自动备份"
    )

    XCTAssertEqual(status.issues, ["备份写入失败"])
    XCTAssertTrue(status.needsAttention)
  }

  func testRunningBackupDoesNotInventACompletedCopy() {
    let status = makeStatus(isRunning: true)

    XCTAssertTrue(status.isRunning)
    XCTAssertEqual(status.copyState, .noRecord)
  }

  private func makeStatus(
    settings: WorkspaceBackupScheduleSettings = .init(),
    cloudUploadStatus: WorkspaceBackupCloudUploadStatus = .noBackup,
    isRunning: Bool = false,
    hasFullValidationRecord: Bool = false,
    invalidRecentBackupCount: Int = 0,
    statusLevel: WorkspaceBackupSchedulerStatusLevel? = nil,
    statusMessage: String? = nil
  ) -> WorkspaceBackupStatusPresentation {
    WorkspaceBackupStatusPresentation(
      settings: settings,
      cloudUploadStatus: cloudUploadStatus,
      isRunning: isRunning,
      hasFullValidationRecord: hasFullValidationRecord,
      invalidRecentBackupCount: invalidRecentBackupCount,
      statusLevel: statusLevel,
      statusMessage: statusMessage
    )
  }
}
