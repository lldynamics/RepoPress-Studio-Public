import AppKit
import Foundation
import PublishingBackupCore
import PublishingDomainContracts
import PublishingKnowledgeCore

struct SafeTerminationFailurePresentation: Equatable {
  let title: String
  let detail: String

  @MainActor
  func makeAlert() -> NSAlert {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    return alert
  }

  static func validation(
    _ failure: WorkbenchSafeTerminationValidationFailure?
  ) -> Self {
    switch failure {
    case .notPrepared, nil:
      return Self(
        title: String(localized: "退出保存尚未完成"),
        detail: String(localized: "尚未形成可校验的保存结果。正文仍保留在软件中，请重新发起退出。"))
    case .contentChanged:
      return Self(
        title: String(localized: "确认期间内容发生变化"),
        detail: String(localized: "最新内容仍保留在软件中，请再次退出以保存这些修改。"))
    case .savingInProgress:
      return Self(
        title: String(localized: "保存操作尚未完成"),
        detail: String(localized: "请等待当前保存完成后再退出。正文仍保留在软件中。"))
    case .primaryUnavailable(let reason):
      return Self(
        title: String(localized: "原工作台保存位置无法确认"),
        detail: reason + "\n" + String(localized: "请保留原文件，另存恢复包后再退出。"))
    case .recoveryPackageUnavailable(let reason):
      return Self(
        title: String(localized: "恢复包校验未通过"),
        detail: reason + "\n" + String(localized: "请保留现有恢复包，另选位置重新另存。软件将继续保持打开。"))
    case .recoveryPackageChanged:
      return Self(
        title: String(localized: "恢复包已被替换"),
        detail: String(localized: "当前恢复包已不是刚才校验的文件，请另选位置重新另存。正文仍保留在软件中。"))
    }
  }

  static func recoveryExport(_ error: Error) -> Self {
    let knownSourceUnavailable: Bool
    switch error {
    case KnowledgeLibraryBackupError.sourceUnavailable,
      WorkspaceBackupError.sourceUnavailable, WorkspaceBackupError.attachmentSourceUnavailable:
      knownSourceUnavailable = true
    default:
      knownSourceUnavailable = false
    }
    let error = error as NSError
    let readUnavailable =
      error.domain == NSCocoaErrorDomain
      && [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(
        error.code)
    let destinationUnavailable =
      error.domain == NSCocoaErrorDomain
      && [
        CocoaError.fileWriteUnknown.rawValue, CocoaError.fileWriteNoPermission.rawValue,
        CocoaError.fileWriteInvalidFileName.rawValue, CocoaError.fileWriteFileExists.rawValue,
        CocoaError.fileWriteOutOfSpace.rawValue, CocoaError.fileWriteVolumeReadOnly.rawValue,
      ]
      .contains(error.code)
    let title: String
    let action: String
    if readUnavailable {
      title = String(localized: "恢复文件读取失败")
      action = String(localized: "请保留现有文件与软件中的正文，按下方原因检查文件位置和读取权限后重试。")
    } else if knownSourceUnavailable {
      title = String(localized: "恢复来源文件不可用")
      action = String(localized: "请先复制或导出重要正文，再检查缺失或不可读的资料来源。不要删除原文件。")
    } else if destinationUnavailable {
      title = String(localized: "恢复包保存位置不可用")
      action = String(localized: "请另选可写且空间足够的位置；正文仍保留在软件中。")
    } else {
      title = String(localized: "恢复包未能完成")
      action = String(localized: "请保留现有文件与软件中的正文，按下方原因处理后重试。")
    }
    return Self(title: title, detail: error.localizedDescription + "\n" + action)
  }
}
