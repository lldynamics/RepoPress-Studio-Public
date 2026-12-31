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
  @ObservedObject private var restoreRequest: StorageRestoreExitRequest
  let presentation: StorageManagementPresentation
  let scope: StorageManagementScope
  private let onRestorePreviewDismissed: @MainActor () -> Void

  @State private var usageSnapshot: WorkbenchStorageUsageSnapshot?
  @State private var usageError: String?
  @State private var isLoadingUsage = false
  @State private var isCleaningKnowledge = false
  @State private var isKnowledgeCleanupConfirmationPresented = false
  @State private var confirmedKnowledgeCleanup: [UUID: Date] = [:]
  @State private var pendingRelocationParentURL: URL?
  @State private var isRelocationConfirmationPresented = false
  @State private var isRelocating = false
  @State private var scopedFeedback = StorageManagementFeedbackState()
  @State private var isPerformingBackupOperation = false
  @State private var restorePreview: StorageRestorePreview?
  let initialBackupURL: URL?
  @State private var restoreExit = RestoreExitAfterSheetDismissal()

  init(
    store: WorkbenchStore,
    coordinator: WorkbenchLaunchCoordinator,
    backupScheduler: WorkspaceBackupScheduler,
    presentation: StorageManagementPresentation = .standalone,
    scope: StorageManagementScope = .storageAndCleanup,
    initialBackupURL: URL? = nil,
    onRestorePreviewDismissed: @escaping @MainActor () -> Void =
      RestoreExitAfterSheetDismissal.terminateApplication
  ) {
    _dataManagement = ObservedObject(wrappedValue: store.dataManagement)
    self.coordinator = coordinator
    self.backupScheduler = backupScheduler
    _restoreRequest = ObservedObject(wrappedValue: coordinator.restoreExitRequest)
    self.presentation = presentation
    self.scope = scope
    self.initialBackupURL = initialBackupURL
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
      if scope == .storageAndCleanup { await refreshUsage() }
      if let initialBackupURL { await inspectBackupForRestore(initialBackupURL) }
      await backupScheduler.refreshRecentBackups()
    }
    .sheet(item: $restorePreview, onDismiss: restorePreviewDidDismiss) { preview in
      StorageRestorePresentation(
        preview: preview, dataManagement: dataManagement,
        prepare: { categories in
          try await restoreRequest.prepare {
            try await preview.prepare(in: dataManagement, categories: categories)
          }
        }
      ) {
        guard restorePreview?.id == preview.id else { return }
        restoreExit.request(after: .restorePreview)
        restorePreview = nil
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      Task { await backupScheduler.refreshLatestBackupStatus() }
    }
    .alert(
      String(localized: "清空资料库回收站？"),
      isPresented: $isKnowledgeCleanupConfirmationPresented
    ) {
      Button(String(localized: "永久删除"), role: .destructive) {
        cleanKnowledgeRecycleBin()
      }
      Button(String(localized: "取消"), role: .cancel) { confirmedKnowledgeCleanup = [:] }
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
        confirmedKnowledgeCleanup = Dictionary(
          uniqueKeysWithValues: dataManagement.knowledge.recycledDocuments.map {
            ($0.id, $0.deletedAt)
          })
        isKnowledgeCleanupConfirmationPresented = !confirmedKnowledgeCleanup.isEmpty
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
        Button(String(localized: "仅校验备份…"), systemImage: "checkmark.shield") {
          chooseBackupForRestore(verifyOnly: true)
        }
        .accessibilityIdentifier("workspace-backup-verify")
        Button(String(localized: "从备份文件恢复…"), systemImage: "arrow.counterclockwise") {
          chooseBackupForRestore()
        }
        .accessibilityIdentifier("workspace-backup-restore")
      }
      .disabled(backupControlsDisabled)

      DataRootLocationActions(
        coordinator: coordinator, isBusy: $isRelocating,
        onRequestExit: onRestorePreviewDismissed
      )
      .disabled(backupControlsDisabled)
      Text("打开已有工作区会保留当前工作区。")
        .font(.workbenchMetadata)
      if let message = coordinator.dataRootMessage { Text(message) }

      Text("创建后自动校验；恢复前先预览内容并确认替换范围。旧版资料库备份也可从这里恢复。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if restoreRequest.isPending {
        HStack {
          Text("恢复已准备，等待安全退出。")
          Spacer()
          Button("取消恢复") { restoreRequest.cancel() }
        }
      }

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
      || dataManagement.isKnowledgeBusy || restoreRequest.isPending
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
        Text(backupScheduler.cloudUploadStatus.storageStatusText)
          .font(.workbenchMetadata)
          .foregroundStyle(backupScheduler.cloudUploadStatus.storageStatusColor)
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
      AutomaticBackupHistoryView(
        snapshots: backupScheduler.recentBackups,
        limit: WorkspaceBackupScheduler.selectedDiskRecentInventoryLimit,
        isRefreshing: backupScheduler.isRefreshingBackups,
        invalidCount: backupScheduler.invalidRecentBackupCount,
        lastError: backupScheduler.statusLevel == .error
          ? nil : backupScheduler.lastBackupFailureDetail ?? backupScheduler.settings.lastError,
        refresh: { Task { await backupScheduler.refreshRecentBackups() } },
        preview: { snapshot in
          Task {
            guard !backupControlsDisabled, restorePreview == nil else { return }
            await inspectBackupForRestore(snapshot.backupURL, snapshot: snapshot)
          }
        }
      )
      .id(backupScheduler.destinationFolderURL)
      .disabled(backupControlsDisabled)

    }
  }

  private func restorePreviewDidDismiss() {
    guard restoreExit.consumeDismissal(of: .restorePreview), restoreRequest.isPending else {
      return
    }
    onRestorePreviewDismissed()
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
    let confirmed = confirmedKnowledgeCleanup
    confirmedKnowledgeCleanup = [:]
    isCleaningKnowledge = true
    scopedFeedback.clear(.knowledge)
    Task {
      let summary = await dataManagement.knowledge.permanentlyDeleteRecycledDocuments(
        confirmed: confirmed)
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

  private func chooseBackupForRestore(verifyOnly: Bool = false) {
    guard !backupControlsDisabled else { return }
    isPerformingBackupOperation = true
    Task { @MainActor in
      defer { isPerformingBackupOperation = false }
      guard
        let backupURL = await WorkspaceBackupSelectionPanel.chooseBackupForRestore(
          directoryURL: backupScheduler.destinationFolderURL, includesLibraryBackups: true
        )
      else { return }
      if verifyOnly {
        scopedFeedback.clear(.backup)
        do {
          let message = try await Self.verifyBackup(
            backupURL, target: dataManagement.workspaceRestoreDirectory)
          scopedFeedback.setSuccess(message, for: .backup)
        } catch {
          scopedFeedback.setError(
            String(localized: "备份校验失败：\(error.localizedDescription)"), for: .backup)
        }
      } else {
        await inspectBackupForRestore(backupURL)
      }
    }
  }

  private func inspectBackupForRestore(_ url: URL, snapshot: WorkspaceBackupPreview? = nil) async {
    isPerformingBackupOperation = true
    defer { isPerformingBackupOperation = false }
    scopedFeedback.clear(.backup)
    do {
      restorePreview = try await StorageRestorePreview.inspect(
        url, target: dataManagement.workspaceRestoreDirectory, data: dataManagement,
        history: snapshot.map { (backupScheduler, $0) })
    } catch {
      scopedFeedback.setError(
        String(localized: "备份校验失败：\(error.localizedDescription)"), for: .backup)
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
