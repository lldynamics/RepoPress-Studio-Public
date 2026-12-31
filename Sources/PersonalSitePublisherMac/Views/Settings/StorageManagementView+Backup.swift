import Foundation
import PublishingBackupCore
import PublishingDomainContracts
import SwiftUI

extension StorageManagementView {
  /// Inspect the package without reading live data or preparing a restore.
  static func verifyBackup(_ url: URL, target: URL) async throws -> String {
    let inspection = try await StorageRestorePreview.inspect(url, target: target)
    let message = String(
      format: String(localized: "备份校验通过，未更改工作区：%@。"), url.lastPathComponent)
    guard case .workspace(let workspace) = inspection.content,
      workspace.backupPreview.unresolvedAttachmentCount > 0
    else { return message }
    return message + " "
      + String(
        format: String(localized: "%d 个附件引用仅含元数据，包内没有对应文件。"),
        workspace.backupPreview.unresolvedAttachmentCount)
  }

  var legacyAutomaticBackupDescription: String {
    let frequency =
      backupScheduler.settings.frequency == .weekly
      ? String(localized: "每周") : String(localized: "每天")
    let categories = WorkspaceBackupCategory.allCases
      .filter { backupScheduler.selectedCategories.contains($0) }
      .map(\.restoreDisplayName)
      .joined(separator: "、")
    return String(localized: "现有计划保持不变：\(frequency)，\(categories)。关闭后重新开启将改为每天完整备份。")
  }

  var backupSchedulerStatusSeverity: AccessibleStatusSeverity {
    switch backupScheduler.statusLevel {
    case .success: .success
    case .warning: .warning
    case .error: .error
    case .info, .none: .info
    }
  }
}
