import Foundation
import PublishingDomainContracts

/// A read-only projection of the scheduler's existing evidence. File access,
/// full integrity inspection, cloud upload and recovery are separate facts.
struct WorkspaceBackupStatusPresentation {
  enum CopyState: Equatable {
    case noRecord
    case locationUnknown
    case statusUnknown
    case unavailable
    case localAvailable
    case iCloudUnrecognized
    case waitingForUpload
    case uploadConfirmed
    case uploadFailed(String)
    case corrupt
  }

  let copyState: CopyState
  let frequency: WorkspaceBackupFrequency
  let isRunning: Bool
  let lastBackupAt: Date?
  let hasFullValidationRecord: Bool
  let issues: [String]

  init(
    settings: WorkspaceBackupScheduleSettings,
    cloudUploadStatus: WorkspaceBackupCloudUploadStatus,
    isRunning: Bool,
    hasFullValidationRecord: Bool,
    invalidRecentBackupCount: Int,
    statusLevel: WorkspaceBackupSchedulerStatusLevel?,
    statusMessage: String?
  ) {
    frequency = settings.frequency
    self.isRunning = isRunning
    lastBackupAt = settings.lastBackupAt
    let hasPath = settings.lastBackupPath?.isEmpty == false
    if !hasPath {
      copyState = settings.lastBackupAt == nil ? .noRecord : .locationUnknown
    } else {
      switch cloudUploadStatus {
      // .noBackup is also the scheduler's initial, unrefreshed value. A
      // persisted path alone cannot distinguish missing from not yet checked.
      case .noBackup: copyState = .statusUnknown
      case .backupUnavailable: copyState = .unavailable
      case .localCopyComplete: copyState = .localAvailable
      case .iCloudFileUnrecognized: copyState = .iCloudUnrecognized
      case .waitingForUpload: copyState = .waitingForUpload
      case .uploadConfirmed: copyState = .uploadConfirmed
      case .uploadFailed(let message): copyState = .uploadFailed(message)
      case .manifestCorrupt: copyState = .corrupt
      }
    }
    switch copyState {
    case .localAvailable, .iCloudUnrecognized, .waitingForUpload, .uploadConfirmed, .uploadFailed:
      self.hasFullValidationRecord = hasFullValidationRecord
    case .noRecord, .locationUnknown, .statusUnknown, .unavailable, .corrupt:
      self.hasFullValidationRecord = false
    }
    var messages: [String] = []
    if invalidRecentBackupCount > 0 {
      messages.append(String(localized: "发现 \(invalidRecentBackupCount) 个自动备份校验失败，请检查备份设置。"))
    }
    if statusLevel == .error || statusLevel == .warning,
      let statusMessage, !statusMessage.isEmpty
    {
      messages.append(statusMessage)
    } else if let lastError = settings.lastError, !lastError.isEmpty {
      messages.append(lastError)
    }
    var seenMessages = Set<String>()
    issues = messages.filter { seenMessages.insert($0).inserted }
  }

  var planText: String {
    switch frequency {
    case .off: String(localized: "自动备份未开启")
    case .daily: String(localized: "自动备份：每天")
    case .weekly: String(localized: "自动备份：每周")
    }
  }

  var copyText: String {
    switch copyState {
    case .noRecord: String(localized: "尚无已完成的自动备份记录")
    case .locationUnknown: String(localized: "有历史备份记录；副本位置未知")
    case .statusUnknown: String(localized: "副本状态尚未确认，请打开备份设置检查")
    case .unavailable: String(localized: "备份暂不可访问；无法确认副本状态")
    case .localAvailable: String(localized: "本机副本可访问；云端上传状态未知")
    case .iCloudUnrecognized: String(localized: "本机副本已完成；尚未识别为 iCloud 云端文件")
    case .waitingForUpload: String(localized: "本机副本已完成；等待 iCloud 上传确认")
    case .uploadConfirmed: String(localized: "本机副本已完成；iCloud 已确认上传")
    case .uploadFailed(let message): String(localized: "本机副本已完成；iCloud 上传失败：\(message)")
    case .corrupt: String(localized: "备份清单损坏；请重新创建备份")
    }
  }

  var hasPriorCheckResult: Bool {
    switch copyState {
    case .noRecord, .locationUnknown, .statusUnknown:
      false
    case .unavailable, .localAvailable, .iCloudUnrecognized, .waitingForUpload,
      .uploadConfirmed, .uploadFailed, .corrupt:
      true
    }
  }

  var summaryText: String {
    hasPriorCheckResult ? String(localized: "上次检查：\(copyText)") : copyText
  }

  var needsAttention: Bool {
    if !issues.isEmpty { return true }
    switch copyState {
    case .locationUnknown, .statusUnknown, .unavailable, .iCloudUnrecognized, .waitingForUpload,
      .uploadFailed, .corrupt:
      return true
    case .noRecord, .localAvailable, .uploadConfirmed:
      return false
    }
  }
}
