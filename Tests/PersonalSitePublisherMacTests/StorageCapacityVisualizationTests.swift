import AppKit
import PublishingBackupCore
import PublishingDomainContracts
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class StorageCapacityVisualizationTests: XCTestCase {
  func testSnapshotHistoryWaitsForExplicitPreviewAndRefresh() async throws {
    var snapshot = WorkspaceBackupPreview(
      backupURL: URL(fileURLWithPath: "/fixture/automatic.psworkspacebackup"),
      createdAt: Date(timeIntervalSince1970: 1_700_000_000), applicationVersion: "1.0",
      includesAPIKeys: false, profileCount: 1, draftCount: 1, draftVersionCount: 0,
      releaseRecordCount: 0, attachmentReferenceCount: 0, unresolvedAttachmentCount: 0,
      components: [], fileCount: 2, totalByteCount: 1_024)
    snapshot.verifiedCategories = [.workbench, .operationHistory]
    var refreshed = 0
    var opened: [WorkspaceBackupPreview] = []
    let ui = EditorAccessibilityFixture(
      AutomaticBackupHistoryView(
        snapshots: [snapshot], limit: 12, isRefreshing: false, invalidCount: 0,
        lastError: nil, refresh: { refreshed += 1 }, preview: { opened.append($0) }),
      width: 470, height: 380)
    defer { ui.tearDown() }
    let history = "workspace-snapshot-history"
    let action = "workspace-snapshot-preview"
    try await ui.wait { ui.element(identifier: history) != nil }
    XCTAssertNil(ui.element(identifier: action))
    try ui.press(identifier: history)
    try await ui.wait {
      ui.element(identifier: action)?.isAccessibilityEnabled() == true
        && ui.element(identifier: "workspace-snapshot-refresh")?.isAccessibilityEnabled() == true
    }
    XCTAssertNotNil(ui.element(identifier: "workspace-snapshot-category"))
    XCTAssertTrue(opened.isEmpty)
    XCTAssertEqual(refreshed, 0)
    try ui.press(identifier: "workspace-snapshot-refresh")
    XCTAssertEqual(refreshed, 1)
    XCTAssertTrue(opened.isEmpty)
    try ui.press(identifier: action)
    XCTAssertEqual(opened, [snapshot])
  }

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

extension StorageCapacityVisualizationTests {
  func testSelectiveRestoreOnlyPreparesAfterConfirmationAndCanRetry() async throws {
    let categories = WorkspaceBackupCategory.allCases
    var backup = WorkspaceBackupPreview(
      backupURL: URL(fileURLWithPath: "/fixture/preview"), createdAt: .distantPast,
      applicationVersion: "1.0", includesAPIKeys: false, profileCount: 0, draftCount: 2,
      draftVersionCount: 0, releaseRecordCount: 0, attachmentReferenceCount: 1,
      unresolvedAttachmentCount: 1, components: [], fileCount: 4, totalByteCount: 400)
    backup.compatibility = .compatible
    backup.knowledgeDocumentCount = 3
    backup.rssFeedCount = 0
    backup.rssArticleCount = 0
    backup.operationRecordCount = 2
    let manifest = WorkspaceBackupManifest(
      applicationVersion: backup.applicationVersion, profileCount: 0, draftCount: 2,
      draftVersionCount: 0, releaseRecordCount: 0, attachmentReferenceCount: 1,
      unresolvedAttachmentCount: 1, components: [], fileCount: 4, totalByteCount: 400,
      attachmentReferences: [], files: [], selectedCategories: categories)
    let preview = WorkspaceBackupSelectiveRestorePreview(
      manifest: manifest, backupPreview: backup, availableCategories: categories,
      selectedCategories: Set(categories), replacementCategories: Set(categories),
      categorySummaries: categories.map { .init(category: $0, fileCount: 1, byteCount: 100) })
    var attempts: [Set<WorkspaceBackupCategory>] = []
    var completions = 0
    let ui = EditorAccessibilityFixture(
      SelectiveWorkspaceBackupPreviewSheet(
        preview: preview, target: URL(fileURLWithPath: "/fixture/restore"),
        current: RestoreContentCounts(
          drafts: 1, documents: 1, feeds: 1, articles: 1,
          records: 1, unreadable: [.knowledgeLibrary]),
        dataManagement: nil,
        prepareRestore: {
          attempts.append($0)
          if attempts.count == 1 { throw CocoaError(.fileWriteOutOfSpace) }
        },
        onRestorePrepared: { completions += 1 }))
    defer { ui.tearDown() }
    let review = "继续确认恢复…"
    let confirm = "退出，下次打开时恢复"
    try await ui.wait { ui.element(label: review)?.isAccessibilityEnabled() == true }
    try ui.press(identifier: "selective-backup-clear-all")
    try await ui.wait { ui.element(label: review)?.isAccessibilityEnabled() == false }
    try ui.press(identifier: "selective-backup-select-all")
    for attempt in 1...2 {
      try await ui.wait { ui.element(label: review)?.isAccessibilityEnabled() == true }
      try ui.press(label: review)
      func confirmationButton() -> NSButton? {
        ui.elements(includePopovers: true).compactMap { $0.object as? NSButton }
          .first { $0.title == confirm && $0.isEnabled }
      }
      try await ui.wait { confirmationButton() != nil }
      XCTAssertEqual(attempts.count, attempt - 1)
      try XCTUnwrap(confirmationButton()).performClick(nil)
      try await ui.wait { attempts.count == attempt }
      XCTAssertEqual(attempts.last, Set(categories))
      XCTAssertEqual(completions, attempt - 1)
    }
  }
}
