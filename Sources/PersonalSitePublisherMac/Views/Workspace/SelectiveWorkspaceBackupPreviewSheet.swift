import AppKit
import PublishingBackupCore
import PublishingWorkbenchCore
import SwiftUI

struct SelectiveWorkspaceBackupPreviewSheet: View {
  let preview: WorkspaceBackupSelectiveRestorePreview
  let target: URL
  let current: RestoreContentCounts?
  let dataManagement: WorkbenchDataManagementFeatureFacade?
  let prepareRestore: @MainActor (Set<WorkspaceBackupCategory>) async throws -> Void
  let onRestorePrepared: @MainActor () -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var selectedCategories: Set<WorkspaceBackupCategory>
  @State private var isConfirmingRestore = false
  @State private var isConfirmingCompatibility = false
  @State private var isPreparingRestore = false
  @State private var isArticleSelectionPresented = false
  @State private var restoreError: String?

  init(
    preview: WorkspaceBackupSelectiveRestorePreview,
    target: URL, current: RestoreContentCounts?,
    dataManagement: WorkbenchDataManagementFeatureFacade?,
    prepareRestore: @escaping @MainActor (Set<WorkspaceBackupCategory>) async throws -> Void,
    onRestorePrepared: @escaping @MainActor () -> Void
  ) {
    self.preview = preview
    self.target = target
    self.current = current
    self.dataManagement = dataManagement
    self.prepareRestore = prepareRestore
    self.onRestorePrepared = onRestorePrepared
    _selectedCategories = State(
      initialValue: RestoreContentCounts.initialSelection(preview, current: current))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("恢复预览")
            .font(.workbenchPageTitle)
          HStack(spacing: WorkbenchSpacing.control) {
            Text(preview.backupPreview.backupURL.lastPathComponent)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .textSelection(.enabled)
            if FileManager.default.fileExists(atPath: preview.backupPreview.backupURL.path) {
              Button {
                NSWorkspace.shared.activateFileViewerSelecting([preview.backupPreview.backupURL])
              } label: {
                Label("在访达中显示", systemImage: "folder")
                  .font(.workbenchMetadata)
              }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("selective-backup-reveal-finder")
            }
          }
        }
        Spacer()
        Button("关闭预览") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(isPreparingRestore)
      }

      LabeledContent(
        "备份时间",
        value: preview.backupPreview.createdAt.formatted(date: .abbreviated, time: .shortened))
      LabeledContent(
        "文件大小",
        value: ByteCountFormatter.string(
          fromByteCount: preview.backupPreview.totalByteCount, countStyle: .file))
      LabeledContent("格式版本", value: preview.backupPreview.formatVersion.formatted())
      LabeledContent("恢复到数据文件夹", value: target.path)
        .textSelection(.enabled)
      AccessibleStatusMessage(
        message: preview.backupPreview.includesAPIKeys
          ? String(localized: "此备份声明包含 API Key；分类恢复已禁用。")
          : String(localized: "此备份不包含 API Key、Keychain 内容或 AI 服务凭据。"),
        severity: preview.backupPreview.includesAPIKeys ? .error : .success
      )
      if preview.backupPreview.compatibility.requiresConfirmation {
        AccessibleStatusMessage(message: compatibilityMessage, severity: .warning)
      }

      Divider()
      HStack(spacing: WorkbenchSpacing.control) {
        Text("恢复范围与数量变化")
          .font(.workbenchHeadline)
        Spacer()
        if preview.availableCategories.count > 1 {
          Button("全选") {
            selectedCategories = Set(preview.availableCategories)
          }
          .buttonStyle(.borderless)
          .disabled(isPreparingRestore)
          .accessibilityIdentifier("selective-backup-select-all")

          Button("清空") {
            selectedCategories.removeAll()
          }
          .buttonStyle(.borderless)
          .disabled(selectedCategories.isEmpty || isPreparingRestore)
          .accessibilityIdentifier("selective-backup-clear-all")
        }
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(preview.availableCategories, id: \.self) { category in
            let summary = preview.categorySummaries.first { $0.category == category }
            VStack(alignment: .leading, spacing: 5) {
              Toggle(isOn: categoryBinding(category)) {
                HStack {
                  Label(categoryTitle(category), systemImage: categoryIcon(category))
                  Spacer()
                  Text(
                    "\(summary?.fileCount ?? 0) 个文件 · \(ByteCountFormatter.string(fromByteCount: summary?.byteCount ?? 0, countStyle: .file))"
                  )
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
                }
              }
              .toggleStyle(.checkbox)
              .disabled(isPreparingRestore)
              categoryContents(category)
                .font(.workbenchMetadata)
              if current?.unreadable.contains(category) == true {
                Text("无法读取本机该类别的数量。只有勾选并确认后才会替换。")
                  .foregroundStyle(WorkbenchTheme.warning)
              } else if current?.risksClearing(category, with: preview.backupPreview) == true {
                Text("此类别含有将被清空的数据，请核对数量后再勾选。")
                  .foregroundStyle(WorkbenchTheme.warning)
              }
              if category == .workbench {
                Text("草稿、历史版本、站点和工作台配置、发布历史、AI 对话及引用附件")
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
              }
              if current != nil, preview.replacementCategories.contains(category),
                selectedCategories.contains(category)
              {
                Text("将替换本机该类别")
                  .font(.workbenchMetadata)
                  .foregroundStyle(WorkbenchTheme.warning)
                  .padding(.leading, WorkbenchSpacing.spacious)
              }
            }
          }
        }
      }
      .frame(minHeight: 140)

      AccessibleStatusMessage(
        message: current == nil
          ? String(localized: "将把所选类别恢复到上方的新工作区。确认后应用将退出，请手动重新打开。")
          : String(localized: "恢复会替换所选类别，并保留恢复前的副本。确认后应用将退出，请手动重新打开。"),
        severity: .warning
      )

      HStack {
        if dataManagement != nil {
          Button("按文章添加草稿…", systemImage: "checklist") {
            isArticleSelectionPresented = true
          }
          .disabled(
            !preview.availableCategories.contains(.workbench) || isPreparingRestore)
        }
        Spacer()
        Button("继续确认恢复…", systemImage: "arrow.counterclockwise", role: .destructive) {
          if preview.backupPreview.compatibility.requiresConfirmation {
            isConfirmingCompatibility = true
          } else {
            isConfirmingRestore = true
          }
        }
        .disabled(
          selectedCategories.isEmpty || isPreparingRestore
            || preview.backupPreview.includesAPIKeys)
      }

      if isPreparingRestore {
        ProgressView("正在保存恢复前数据并准备恢复…")
          .controlSize(.small)
      }
      if let restoreError {
        AccessibleStatusMessage(message: restoreError, severity: .error)
      }

      Spacer(minLength: 0)
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 560, minHeight: 480)
    .onExitCommand {
      if !isPreparingRestore {
        dismiss()
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("selective-workspace-backup-preview")
    .interactiveDismissDisabled(isPreparingRestore)
    .confirmationDialog(
      "确认替换所选类别？",
      isPresented: $isConfirmingRestore,
      titleVisibility: .visible
    ) {
      Button("退出，下次打开时恢复", role: .destructive) {
        prepareSelectedRestore()
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text(selectedReplacementSummary)
    }
    .confirmationDialog(
      "版本兼容性提示",
      isPresented: $isConfirmingCompatibility,
      titleVisibility: .visible
    ) {
      Button("仍然继续并审阅替换范围", role: .destructive) {
        isConfirmingRestore = true
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text(compatibilityMessage)
    }
    .sheet(isPresented: $isArticleSelectionPresented) {
      if let dataManagement {
        WorkspaceBackupArticleSelectionView(
          dataManagement: dataManagement,
          backupPreview: preview.backupPreview,
          requiresCompatibilityConfirmation: preview.backupPreview.compatibility
            .requiresConfirmation,
          compatibilityMessage: String(localized: "请确认此备份与当前应用版本的兼容性。")
        )
      }
    }
  }

  private var selectedReplacementSummary: String {
    let rows = preview.availableCategories.filter(selectedCategories.contains).flatMap { category in
      comparisonRows(category).map { $0.label + " · " + $0.value }
    }
    return (rows + [target.path, String(localized: "确认后应用将退出。请手动重新打开以完成恢复。")])
      .joined(separator: "\n")
  }

  private var compatibilityMessage: String {
    switch preview.backupPreview.compatibility {
    case .compatible:
      return String(localized: "此备份与当前应用版本兼容。")
    case .createdByOlderApplication:
      return String(localized: "此备份由较旧版本的应用创建。恢复前请确认预览，部分字段可能已迁移。")
    case .createdByNewerApplication:
      return String(localized: "此备份由较新版本的应用创建；当前版本可能无法读取全部数据。建议升级后再恢复。")
    case .unknownApplicationVersion:
      return String(localized: "无法确认此备份的应用版本兼容性。请检查内容预览后再继续。")
    }
  }

  private func prepareSelectedRestore() {
    guard !isPreparingRestore else { return }
    restoreError = nil
    isPreparingRestore = true
    Task { @MainActor in
      do {
        try await prepareRestore(selectedCategories)
      } catch {
        restoreError = String(localized: "无法准备所选恢复：\(error.localizedDescription)")
        isPreparingRestore = false
        return
      }
      onRestorePrepared()
    }
  }

  private func categoryBinding(_ category: WorkspaceBackupCategory) -> Binding<Bool> {
    Binding(
      get: { selectedCategories.contains(category) },
      set: { selected in
        if selected {
          selectedCategories.insert(category)
        } else {
          selectedCategories.remove(category)
        }
      }
    )
  }

  private func categoryTitle(_ category: WorkspaceBackupCategory) -> String {
    switch category {
    case .workbench: return String(localized: "草稿与附件")
    case .knowledgeLibrary: return String(localized: "资料库")
    case .rssReader: return String(localized: "RSS 阅读器")
    case .operationHistory: return String(localized: "操作记录")
    }
  }

  @ViewBuilder
  private func categoryContents(_ category: WorkspaceBackupCategory) -> some View {
    ForEach(comparisonRows(category), id: \.label) { row in
      LabeledContent(row.label, value: row.value)
    }
    if category == .workbench, preview.backupPreview.unresolvedAttachmentCount > 0 {
      LabeledContent(
        "缺少文件的附件引用", value: preview.backupPreview.unresolvedAttachmentCount.formatted()
      )
      .foregroundStyle(WorkbenchTheme.warning)
    }
  }

  private func comparisonRows(_ category: WorkspaceBackupCategory) -> [(
    label: String, value: String
  )] {
    let backup = preview.backupPreview
    let metrics: [(String, Int?, Int?)]
    switch category {
    case .workbench: metrics = [(String(localized: "草稿"), current?.drafts, backup.draftCount)]
    case .knowledgeLibrary:
      metrics = [(String(localized: "资料"), current?.documents, backup.knowledgeDocumentCount)]
    case .rssReader:
      metrics = [
        (String(localized: "订阅数量"), current?.feeds, backup.rssFeedCount),
        (String(localized: "文章数"), current?.articles, backup.rssArticleCount),
      ]
    case .operationHistory:
      metrics = [(String(localized: "操作记录"), current?.records, backup.operationRecordCount)]
    }
    return metrics.compactMap { label, local, archived in
      archived.map { (label, countText(local, $0, category)) }
    }
  }

  private func countText(_ current: Int?, _ backup: Int, _ category: WorkspaceBackupCategory)
    -> String
  {
    guard self.current?.unreadable.contains(category) != true, let current else {
      return String(format: String(localized: "备份中 %@"), backup.formatted())
    }
    if selectedCategories.contains(category) {
      return RestoreContentCounts.comparison(current: current, restored: backup)
    }
    return String(
      format: String(localized: "当前 %@ · 备份 %@ · 保留当前"), current.formatted(), backup.formatted())
  }

  private func categoryIcon(_ category: WorkspaceBackupCategory) -> String {
    switch category {
    case .workbench: return "doc.text"
    case .knowledgeLibrary: return "books.vertical"
    case .rssReader: return "dot.radiowaves.left.and.right"
    case .operationHistory: return "clock.arrow.circlepath"
    }
  }
}
