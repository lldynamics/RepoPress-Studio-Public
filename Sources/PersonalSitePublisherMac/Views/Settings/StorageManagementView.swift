import AppKit
import PublishingBackupCore
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

@MainActor
struct StorageManagementView: View {
  @ObservedObject private var dataManagement: WorkbenchDataManagementFeatureFacade
  @ObservedObject var coordinator: WorkbenchLaunchCoordinator
  @ObservedObject var backupScheduler: WorkspaceBackupScheduler
  let presentation: StorageManagementPresentation
  let scope: StorageManagementScope
  private let onRestorePreviewDismissed: @MainActor () -> Void

  @State private var usageSnapshot: WorkbenchStorageUsageSnapshot?
  @State private var usageError: String?
  @State private var isLoadingUsage = false
  @State private var isCleaningKnowledge = false
  @State private var isKnowledgeCleanupConfirmationPresented = false
  @State private var pendingRelocationParentURL: URL?
  @State private var isRelocationConfirmationPresented = false
  @State private var isRelocating = false
  @State private var scopedFeedback = StorageManagementFeedbackState()
  @State private var isPerformingBackupOperation = false
  @State private var restorePreview: StorageRestorePreview?
  @State private var selectiveRestoreStagingDirectory: URL?
  @State private var restoreExit = RestoreExitAfterSheetDismissal()

  init(
    store: WorkbenchStore,
    coordinator: WorkbenchLaunchCoordinator,
    backupScheduler: WorkspaceBackupScheduler,
    presentation: StorageManagementPresentation = .standalone,
    scope: StorageManagementScope = .storageAndCleanup,
    onRestorePreviewDismissed: @escaping @MainActor () -> Void =
      RestoreExitAfterSheetDismissal.terminateApplication
  ) {
    _dataManagement = ObservedObject(wrappedValue: store.dataManagement)
    self.coordinator = coordinator
    self.backupScheduler = backupScheduler
    self.presentation = presentation
    self.scope = scope
    self.onRestorePreviewDismissed = onRestorePreviewDismissed
  }

  var body: some View {
    Group {
      if presentation == .embedded {
        storageSections
      } else {
        Form {
          storageSections
        }
        .formStyle(.grouped)
        .padding(WorkbenchSpacing.content)
      }
    }
    .task(id: coordinator.dataRootPath) {
      await refreshUsage()
      await backupScheduler.refreshRecentBackups()
    }
    .sheet(item: $restorePreview, onDismiss: restorePreviewDidDismiss) { preview in
      StorageRestorePresentation(preview: preview, dataManagement: dataManagement) {
        guard restorePreview?.id == preview.id else { return }
        restoreExit.request(after: .restorePreview)
        restorePreview = nil
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      backupScheduler.refreshCloudUploadStatus()
    }
    .alert(
      String(localized: "清空资料库回收站？"),
      isPresented: $isKnowledgeCleanupConfirmationPresented
    ) {
      Button(String(localized: "永久删除"), role: .destructive) {
        cleanKnowledgeRecycleBin()
      }
      Button(String(localized: "取消"), role: .cancel) {}
    } message: {
      Text("回收站中的资料、检索索引和应用内保存的本地副本将被永久删除。此操作无法撤销。")
    }
    .alert(
      String(localized: "复制并切换存储位置？"),
      isPresented: $isRelocationConfirmationPresented
    ) {
      Button(String(localized: "复制并切换")) {
        relocateDataRoot()
      }
      Button(String(localized: "取消"), role: .cancel) {
        pendingRelocationParentURL = nil
      }
    } message: {
      Text(relocationConfirmationMessage)
    }
    .accessibilityIdentifier("storage-management-settings")
  }

  @ViewBuilder
  private var storageSections: some View {
    switch scope {
    case .storageAndCleanup:
      currentLocationSection
      knowledgeSection
      relocationSection
    case .backupAndRestore:
      backupSection
    }
  }

  private var currentLocationSection: some View {
    Section(String(localized: "当前存储位置")) {
      if let rootURL {
        LabeledContent(String(localized: "文件夹")) {
          Text(rootURL.path)
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
        if let usageSnapshot {
          LabeledContent(
            String(localized: "总占用"),
            value: formattedByteCount(usageSnapshot.totalByteCount)
          )
          LabeledContent(
            String(localized: "本地文件"),
            value: usageSnapshot.regularFileCount.formatted()
          )
          storageBreakdown(snapshot: usageSnapshot)
        } else if isLoadingUsage {
          ProgressView(String(localized: "正在计算存储空间…"))
            .controlSize(.small)
        }

        HStack {
          Button(String(localized: "在 Finder 中显示"), systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([rootURL])
          }
          Button(String(localized: "重新计算"), systemImage: "arrow.clockwise") {
            Task { await refreshUsage() }
          }
          .disabled(isLoadingUsage || isRelocating)
        }
      } else {
        Text("当前数据文件夹尚未准备完成。")
          .foregroundStyle(.workbenchSecondary)
      }

      if let usageError {
        AccessibleStatusMessage(message: usageError, severity: .error)
          .textSelection(.enabled)
      }
      if let dataRootMessage = coordinator.dataRootMessage {
        Text(dataRootMessage)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .textSelection(.enabled)
      }
    }
  }

  @ViewBuilder
  private func storageBreakdown(snapshot: WorkbenchStorageUsageSnapshot) -> some View {
    StorageCapacityVisualization(
      totalByteCount: snapshot.totalByteCount,
      knowledgeLibraryByteCount: snapshot.knowledgeLibraryByteCount,
      rssReaderByteCount: snapshot.rssReaderByteCount,
      managedAttachmentsByteCount: snapshot.managedAttachmentsByteCount,
      automaticBackupsByteCount: snapshot.automaticBackupsByteCount,
      otherByteCount: snapshot.otherByteCount
    )
    .padding(.vertical, WorkbenchSpacing.tight)

    LabeledContent(
      String(localized: "资料库"),
      value: formattedByteCount(snapshot.knowledgeLibraryByteCount)
    )
    LabeledContent(
      String(localized: "RSS"),
      value: formattedByteCount(snapshot.rssReaderByteCount)
    )
    LabeledContent(
      String(localized: "应用内附件"),
      value: formattedByteCount(snapshot.managedAttachmentsByteCount)
    )
    LabeledContent(
      String(localized: "自动备份"),
      value: formattedByteCount(snapshot.automaticBackupsByteCount)
    )
    LabeledContent(
      String(localized: "其他工作台数据"),
      value: formattedByteCount(snapshot.otherByteCount)
    )
  }

  private var knowledgeSection: some View {
    Section(String(localized: "资料库清理")) {
      LabeledContent(
        String(localized: "资料"),
        value: dataManagement.knowledgeDocumentCount.formatted()
      )
      LabeledContent(
        String(localized: "回收站"),
        value: dataManagement.knowledgeRecycledDocumentCount.formatted()
      )
      Text("只清空已经移入资料库回收站的内容；仍在资料库中的正文和原始外部文件不会被删除。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Button(String(localized: "清空资料库回收站"), systemImage: "trash", role: .destructive) {
        isKnowledgeCleanupConfirmationPresented = true
      }
      .disabled(
        dataManagement.knowledgeRecycledDocumentCount == 0
          || dataManagement.isKnowledgeBusy
          || isCleaningKnowledge
          || isRelocating
      )
      StorageScopedFeedbackBanner(feedback: scopedFeedback[.knowledge])
    }
  }

  private var backupSection: some View {
    Section(String(localized: "备份与恢复")) {
      Text("备份包含草稿、历史版本、配置、资料库（含笔记）、RSS、附件、发布记录和 AI 对话；不包含 API Key。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button(String(localized: "立即备份…"), systemImage: "externaldrive.badge.plus") {
          createWorkspaceBackup()
        }
        .accessibilityIdentifier("workspace-backup-now")
        Button(String(localized: "恢复…"), systemImage: "arrow.counterclockwise") {
          chooseBackupForRestore()
        }
        .accessibilityIdentifier("workspace-backup-restore")
      }
      .disabled(backupControlsDisabled)

      Text("创建后自动校验；恢复前先预览内容并确认替换范围。旧版资料库备份也可从这里恢复。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      if isPerformingBackupOperation {
        ProgressView(String(localized: "正在处理并校验备份…"))
          .controlSize(.small)
      }
      StorageScopedFeedbackBanner(feedback: scopedFeedback[.backup])

      automaticBackupSection
    }
  }

  private var backupControlsDisabled: Bool {
    isRelocating || isPerformingBackupOperation || backupScheduler.isRunning
      || dataManagement.isKnowledgeBusy
  }

  private var automaticBackupSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      Divider()
      Toggle(
        String(localized: "自动备份"),
        isOn: Binding(
          get: { backupScheduler.settings.frequency != .off },
          set: { backupScheduler.setAutomaticBackupEnabled($0) }
        )
      )
      .accessibilityIdentifier("workspace-automatic-backup")
      .disabled(backupControlsDisabled)

      Text("开启后每天自动备份完整工作区，内容未变化时跳过。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if backupScheduler.settings.frequency != .off,
        backupScheduler.settings.frequency != .daily
          || backupScheduler.selectedCategories != Set(WorkspaceBackupCategory.allCases)
      {
        Text(legacyAutomaticBackupDescription)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      LabeledContent(String(localized: "保存位置")) {
        HStack {
          Text(backupScheduler.destinationFolderLabel)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(backupScheduler.destinationFolderLabel)
          Button(String(localized: "更改…")) {
            chooseAutomaticBackupDirectory()
          }
          .accessibilityLabel(String(localized: "更改自动备份保存位置"))
          .disabled(backupControlsDisabled)
        }
      }
      Text(
        backupScheduler.settings.preserveAutomaticBackupHistoryOnSelectedDisk
          ? String(localized: "当前保存位置保留全部自动快照，请留意磁盘空间。")
          : String(localized: "自动快照按最多 12 份、90 天和 4 GiB 保留，并始终保留最近的有效备份。")
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
      Text("可选择本机、外置磁盘或云盘文件夹。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      if let lastBackupAt = backupScheduler.settings.lastBackupAt {
        LabeledContent(
          String(localized: "最近成功备份"),
          value: lastBackupAt.formatted(date: .abbreviated, time: .shortened)
        )
      }
      LabeledContent(String(localized: "备份副本状态")) {
        Text(cloudUploadStatusText(backupScheduler.cloudUploadStatus))
          .font(.workbenchMetadata)
          .foregroundStyle(cloudUploadStatusColor(backupScheduler.cloudUploadStatus))
          .fixedSize(horizontal: false, vertical: true)
      }
      if backupScheduler.isRunning {
        ProgressView(String(localized: "正在创建并校验自动备份…"))
          .controlSize(.small)
      }
      if let statusMessage = backupScheduler.statusMessage, !statusMessage.isEmpty {
        AccessibleStatusMessage(
          message: statusMessage,
          severity: backupSchedulerStatusSeverity,
          announcesNonUrgentStatus: backupScheduler.statusLevel == .info
            || backupScheduler.statusLevel == .success
        )
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      }
      if backupScheduler.invalidRecentBackupCount > 0 {
        AccessibleStatusMessage(
          message: String(
            localized: "发现 \(backupScheduler.invalidRecentBackupCount) 个自动备份校验失败，请重新备份或检查保存位置。"),
          severity: .warning
        )
      }
      if backupScheduler.statusLevel != .error,
        let lastError = backupScheduler.settings.lastError, !lastError.isEmpty
      {
        AccessibleStatusMessage(message: lastError, severity: .error)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var legacyAutomaticBackupDescription: String {
    let frequency =
      backupScheduler.settings.frequency == .weekly
      ? String(localized: "每周") : String(localized: "每天")
    let categories = WorkspaceBackupCategory.allCases
      .filter { backupScheduler.selectedCategories.contains($0) }
      .map { category in
        switch category {
        case .workbench: String(localized: "草稿与附件")
        case .knowledgeLibrary: String(localized: "资料库")
        case .rssReader: String(localized: "RSS 阅读器")
        case .operationHistory: String(localized: "操作记录")
        }
      }
      .joined(separator: "、")
    return String(localized: "现有计划保持不变：\(frequency)，\(categories)。关闭后重新开启将改为每天完整备份。")
  }

  private func cleanupRestoreStaging() {
    guard let stagingDirectory = selectiveRestoreStagingDirectory else { return }
    try? FileManager.default.removeItem(at: stagingDirectory)
    selectiveRestoreStagingDirectory = nil
  }

  private func restorePreviewDidDismiss() {
    cleanupRestoreStaging()
    guard restoreExit.consumeDismissal(of: .restorePreview) else { return }
    onRestorePreviewDismissed()
  }

  private func cloudUploadStatusText(_ status: WorkspaceBackupCloudUploadStatus) -> String {
    switch status {
    case .noBackup: return String(localized: "尚无已完成的备份")
    case .backupUnavailable: return String(localized: "备份暂不可访问；无法确认副本状态")
    case .localCopyComplete: return String(localized: "本地副本已完成")
    case .iCloudFileUnrecognized: return String(localized: "本机副本已完成；尚未识别为 iCloud 云端文件")
    case .waitingForUpload: return String(localized: "本机副本已完成；等待 iCloud 上传确认")
    case .uploadConfirmed: return String(localized: "本机副本已完成；iCloud 已确认上传")
    case .uploadFailed(let message): return String(localized: "本机副本已完成；iCloud 上传失败：\(message)")
    case .manifestCorrupt: return String(localized: "备份清单损坏；请重新创建备份")
    }
  }

  private func cloudUploadStatusColor(_ status: WorkspaceBackupCloudUploadStatus) -> Color {
    switch status {
    case .noBackup: return WorkbenchTheme.neutral
    case .backupUnavailable: return WorkbenchTheme.warning
    case .localCopyComplete, .uploadConfirmed: return WorkbenchTheme.success
    case .uploadFailed, .manifestCorrupt: return WorkbenchTheme.risk
    case .iCloudFileUnrecognized, .waitingForUpload: return WorkbenchTheme.warning
    }
  }

  private var relocationSection: some View {
    Section(String(localized: "更改存储位置")) {
      Text("选择本机或外置硬盘中的目标位置。RepoPress Studio 会新建数据文件夹，复制并校验全部资料库、RSS 和附件后再切换；原文件夹会保留。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      DataRootLocationActions(
        coordinator: coordinator, isBusy: $isRelocating, onCopy: chooseRelocationDestination,
        onRequestExit: onRestorePreviewDismissed)
      if isRelocating {
        ProgressView(String(localized: "正在复制并校验，请勿断开硬盘…"))
          .controlSize(.small)
      } else {
        Text("切换成功后应用会退出。重新打开即可使用新位置；确认无误前请不要删除原文件夹。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      StorageScopedFeedbackBanner(feedback: scopedFeedback[.relocation])
    }
  }

  private var rootURL: URL? {
    coordinator.dataRootPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
  }

  private var relocationConfirmationMessage: String {
    guard let parentURL = pendingRelocationParentURL else {
      return String(localized: "请选择新的存储位置。")
    }
    return String(
      format: String(localized: "RepoPress Studio 将在 %@ 中创建新的数据文件夹。复制并校验成功后应用会退出，原文件夹不会删除。"),
      parentURL.path
    )
  }

  private func formattedByteCount(_ byteCount: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
  }

  private func refreshUsage() async {
    guard let rootURL else { return }
    isLoadingUsage = true
    usageError = nil
    do {
      usageSnapshot = try await Task.detached(priority: .utility) {
        try WorkbenchStorageUsageService().snapshot(
          for: WorkbenchDataRootLayout(rootURL: rootURL)
        )
      }.value
    } catch {
      usageError = error.localizedDescription
    }
    isLoadingUsage = false
  }

  private func cleanKnowledgeRecycleBin() {
    isCleaningKnowledge = true
    scopedFeedback.clear(.knowledge)
    Task {
      let summary = await dataManagement.knowledge.emptyRecycleBin()
      if summary.failedDocumentCount > 0 || summary.failedStoredFileCount > 0 {
        scopedFeedback.setError(
          String(
            format: String(localized: "资料库仅完成部分清理：删除 %@ 条资料，%@ 条资料和 %@ 个本地文件未能移除。"),
            summary.removedDocumentCount.formatted(),
            summary.failedDocumentCount.formatted(),
            summary.failedStoredFileCount.formatted()
          ),
          for: .knowledge
        )
      } else {
        scopedFeedback.setSuccess(
          String(
            format: String(localized: "资料库清理完成：永久删除 %@ 条资料。"),
            summary.removedDocumentCount.formatted()
          ),
          for: .knowledge
        )
      }
      isCleaningKnowledge = false
      await refreshUsage()
    }
  }

  private func createWorkspaceBackup() {
    guard !backupControlsDisabled else { return }
    isPerformingBackupOperation = true
    Task { @MainActor in
      defer { isPerformingBackupOperation = false }
      guard
        let destinationURL = await WorkspaceBackupSelectionPanel.chooseBackupDestination(
          directoryURL: backupScheduler.destinationFolderURL
        )
      else { return }
      scopedFeedback.clear(.backup)
      let preview = await dataManagement.createWorkspaceBackup(at: destinationURL)
      if let preview {
        scopedFeedback.setSuccess(
          String(
            format: String(localized: "完整备份已创建：%@（%@）。"),
            preview.backupURL.lastPathComponent,
            formattedByteCount(preview.totalByteCount)
          ),
          for: .backup
        )
      } else {
        scopedFeedback.setError(dataManagement.lastSaveStatus, for: .backup)
      }
    }
  }

  private func chooseBackupForRestore() {
    guard !backupControlsDisabled else { return }
    isPerformingBackupOperation = true
    Task { @MainActor in
      defer { isPerformingBackupOperation = false }
      guard
        let backupURL = await WorkspaceBackupSelectionPanel.chooseBackupForRestore(
          directoryURL: backupScheduler.destinationFolderURL, includesLibraryBackups: true
        )
      else { return }
      scopedFeedback.clear(.backup)
      if backupURL.pathExtension.lowercased() == "pslibrarybackup" {
        if let preview = await dataManagement.knowledge.backupPreview(from: backupURL) {
          restorePreview = StorageRestorePreview(content: .library(preview))
        } else {
          scopedFeedback.setError(dataManagement.knowledge.statusMessage, for: .backup)
        }
        return
      }
      do {
        let values = try backupURL.resourceValues(forKeys: [.isUbiquitousItemKey])
        let inspectionURL: URL
        if values.isUbiquitousItem == true {
          inspectionURL = try await iCloudWorkspaceBackupStore().downloadToLocalStaging(backupURL)
          selectiveRestoreStagingDirectory = inspectionURL.deletingLastPathComponent()
        } else {
          inspectionURL = backupURL
        }
        let preview = try await dataManagement.workspaceBackupSelectiveRestorePreview(
          from: inspectionURL)
        restorePreview = StorageRestorePreview(content: .workspace(preview))
      } catch {
        cleanupRestoreStaging()
        scopedFeedback.setError(
          String(localized: "备份校验失败：\(error.localizedDescription)"),
          for: .backup
        )
      }
    }
  }

  private func chooseAutomaticBackupDirectory() {
    guard !backupControlsDisabled else { return }
    isPerformingBackupOperation = true
    Task { @MainActor in
      defer { isPerformingBackupOperation = false }
      guard let folderURL = await WorkspaceBackupSelectionPanel.chooseBackupDirectory() else {
        return
      }
      do {
        try backupScheduler.setDestinationFolder(folderURL)
        scopedFeedback.setSuccess(String(localized: "自动备份目录已更新。"), for: .backup)
      } catch {
        scopedFeedback.setError(
          String(
            format: String(localized: "自动备份目录不可用：%@"),
            error.localizedDescription
          ),
          for: .backup
        )
      }
    }
  }

  private var backupSchedulerStatusSeverity: AccessibleStatusSeverity {
    switch backupScheduler.statusLevel {
    case .success: .success
    case .warning: .warning
    case .error: .error
    case .info, .none: .info
    }
  }

  private func chooseRelocationDestination() {
    Task {
      guard
        let parentURL = await WorkbenchDataRootSelectionPanel.chooseDestinationParent(
          forMigration: true
        )
      else { return }
      pendingRelocationParentURL = parentURL
      isRelocationConfirmationPresented = true
    }
  }

  private func relocateDataRoot() {
    guard let parentURL = pendingRelocationParentURL else { return }
    pendingRelocationParentURL = nil
    isRelocating = true
    scopedFeedback.clear(.relocation)
    Task {
      let result = await coordinator.relocateCurrentDataRoot(in: parentURL)
      guard let result else {
        isRelocating = false
        return
      }
      scopedFeedback.setSuccess(
        String(
          format: String(localized: "数据已复制到 %@，即将退出应用。"),
          result.destinationRootURL.path
        ),
        for: .relocation
      )
      onRestorePreviewDismissed()
    }
  }
}
