import AppKit
import PublishingBackupCore
import PublishingDomainContracts
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class StorageCapacityVisualizationTests: XCTestCase {
  func testRestoreDefaultsPreserveNonemptyAndUnreadableCategories() {
    var backup = WorkspaceBackupPreview(
      backupURL: URL(fileURLWithPath: "/fixture/backup"), createdAt: .distantPast,
      applicationVersion: "1.0", includesAPIKeys: false, profileCount: 0, draftCount: 0,
      draftVersionCount: 0, releaseRecordCount: 0, attachmentReferenceCount: 0,
      unresolvedAttachmentCount: 0, components: [], fileCount: 0, totalByteCount: 0)
    backup.knowledgeDocumentCount = 1
    backup.rssFeedCount = 1
    backup.rssArticleCount = 0
    backup.operationRecordCount = 1
    let categories = WorkspaceBackupCategory.allCases
    let manifest = WorkspaceBackupManifest(
      applicationVersion: "1.0", profileCount: 0, draftCount: 0,
      draftVersionCount: 0, releaseRecordCount: 0, attachmentReferenceCount: 0,
      unresolvedAttachmentCount: 0, components: [], fileCount: 0, totalByteCount: 0,
      attachmentReferences: [], files: [], selectedCategories: categories)
    let preview = WorkspaceBackupSelectiveRestorePreview(
      manifest: manifest, backupPreview: backup, availableCategories: categories,
      selectedCategories: [], replacementCategories: [], categorySummaries: [])
    let current = RestoreContentCounts(
      drafts: 2, documents: 3, feeds: 1, articles: 5, records: 4, unreadable: [.knowledgeLibrary])

    XCTAssertEqual(
      RestoreContentCounts.initialSelection(preview, current: current), [.operationHistory])
    XCTAssertEqual(RestoreContentCounts.initialSelection(preview, current: nil), Set(categories))
    XCTAssertTrue(current.risksClearing(.workbench, with: backup))
    XCTAssertTrue(current.risksClearing(.rssReader, with: backup))
    XCTAssertFalse(current.risksClearing(.knowledgeLibrary, with: backup))
    XCTAssertFalse(current.risksClearing(.operationHistory, with: backup))
    var refreshed = current
    refreshed.unreadable = []
    XCTAssertFalse(current.matches(refreshed, categories: [.knowledgeLibrary]))
    XCTAssertTrue(
      current.matches(refreshed, categories: [.workbench, .rssReader, .operationHistory]))
    refreshed.articles += 1
    XCTAssertTrue(current.matches(refreshed, categories: [.workbench]))
    XCTAssertFalse(current.matches(refreshed, categories: [.rssReader]))
  }

  func testBackupStatusKeepsWaitingSeparateFromConfirmedAndShowsUploadFailureDetail() {
    let statuses: [WorkspaceBackupCloudUploadStatus] = [
      .noBackup, .backupUnavailable, .localCopyComplete, .iCloudFileUnrecognized,
      .waitingForUpload, .uploadConfirmed, .uploadFailed("Storage unavailable"), .manifestCorrupt,
    ]
    XCTAssertEqual(Set(statuses.map(\.storageStatusText)).count, statuses.count)
    XCTAssertTrue(statuses.allSatisfy { !$0.storageStatusText.isEmpty })
    XCTAssertTrue(
      WorkspaceBackupCloudUploadStatus.uploadFailed("Storage unavailable")
        .storageStatusText.contains("Storage unavailable"))
    XCTAssertEqual(
      WorkspaceBackupCloudUploadStatus.waitingForUpload.storageStatusColor, WorkbenchTheme.warning)
    XCTAssertEqual(
      WorkspaceBackupCloudUploadStatus.uploadConfirmed.storageStatusColor, WorkbenchTheme.success)
    XCTAssertEqual(
      WorkspaceBackupCloudUploadStatus.manifestCorrupt.storageStatusColor, WorkbenchTheme.risk)
    XCTAssertEqual(
      WorkspaceBackupCloudUploadStatus.noBackup.storageStatusColor, WorkbenchTheme.neutral)
  }

  func testEmptyAndMultipleCategoriesRemainAccessibleAndLaidOut() throws {
    for values: (Int64, Int64, Int64, Int64, Int64, Int64) in [
      (0, 0, 0, 0, 0, 0),
      (100, 30, 25, 20, 15, 10),
    ] {
      let ui = EditorAccessibilityFixture(
        StorageCapacityVisualization(
          totalByteCount: values.0, knowledgeLibraryByteCount: values.1,
          rssReaderByteCount: values.2, managedAttachmentsByteCount: values.3,
          automaticBackupsByteCount: values.4, otherByteCount: values.5
        ), width: 500, height: 100)
      defer { ui.tearDown() }

      let bar = try XCTUnwrap(ui.element(label: "存储空间占用比例图"))
      let frame = try XCTUnwrap(bar.object.accessibilityFrame?())
      XCTAssertGreaterThan(frame.width, 0)
      XCTAssertGreaterThan(frame.height, 0)
      for label in ["资料库", "RSS", "附件", "备份", "其他"] {
        let legend = try XCTUnwrap(
          ui.elements().first { $0.accessibilityValue() as? String == label },
          "Missing legend: \(label)")
        let legendFrame = try XCTUnwrap(legend.object.accessibilityFrame?())
        XCTAssertGreaterThan(legendFrame.width, 0, label)
        XCTAssertGreaterThan(legendFrame.height, 0, label)
      }
    }
  }
}
