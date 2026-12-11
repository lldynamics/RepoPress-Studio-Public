import PublishingDomainContracts
import SwiftUI

enum StorageManagementPresentation {
  case standalone
  case embedded
}

enum StorageManagementScope {
  case storageAndCleanup
  case backupAndRestore
}

extension WorkspaceBackupCloudUploadStatus {
  var storageStatusText: String {
    switch self {
    case .noBackup: return String(localized: "尚无已完成的备份")
    case .backupUnavailable: return String(localized: "备份暂不可访问；无法确认副本状态")
    case .localCopyComplete: return String(localized: "本地副本已完成")
    case .iCloudFileUnrecognized: return String(localized: "本机副本已完成；尚未识别为 iCloud 云端文件")
    case .waitingForUpload: return String(localized: "本机副本已完成；等待 iCloud 上传确认")
    case .uploadConfirmed: return String(localized: "本机副本已完成；iCloud 已确认上传")
    case .uploadFailed(let message): return String(localized: "本机副本已完成；iCloud 上传失败：\(message)")
    case .manifestCorrupt: return String(localized: "备份完整性校验失败，请重新创建备份")
    }
  }

  var storageStatusColor: Color {
    switch self {
    case .noBackup: return WorkbenchTheme.neutral
    case .backupUnavailable: return WorkbenchTheme.warning
    case .localCopyComplete, .uploadConfirmed: return WorkbenchTheme.success
    case .uploadFailed, .manifestCorrupt: return WorkbenchTheme.risk
    case .iCloudFileUnrecognized, .waitingForUpload: return WorkbenchTheme.warning
    }
  }
}
