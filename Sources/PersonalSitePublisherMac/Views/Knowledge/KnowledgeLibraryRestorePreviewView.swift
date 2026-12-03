import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeLibraryRestorePreviewView: View {
  let preview: KnowledgeLibraryBackupPreview
  let target: URL
  let currentCount: Int?
  let currentCountUnreadable: Bool
  let prepare: @MainActor () async throws -> Void
  @State private var restoreError: String?
  @State private var confirmReplacement = false
  @State private var isConfirmingRestore = false
  let onRestorePrepared: @MainActor () -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var isRestoring = false

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(alignment: .top, spacing: 12) {
        Image(systemName: "checkmark.shield.fill")
          .font(.system(size: WorkbenchIconSize.hero))
          .foregroundStyle(WorkbenchTheme.success)
        VStack(alignment: .leading, spacing: 4) {
          Text("备份完整性校验通过")
            .font(.workbenchTitle2.weight(.semibold))
          Text(preview.backupURL.lastPathComponent)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .textSelection(.enabled)
        }
      }

      Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 9) {
        metadataRow(
          "创建时间", value: preview.createdAt.formatted(date: .abbreviated, time: .shortened))
        metadataRow("应用版本", value: preview.applicationVersion)
        metadataRow("恢复到数据文件夹", value: target.path)
        metadataRow("资料", value: comparison)
        metadataRow("文件夹", value: "\(preview.folderCount) 个")
        metadataRow("章节片段", value: "\(preview.chunkCount) 个")
        metadataRow(
          "备份大小",
          value: ByteCountFormatter.string(fromByteCount: preview.totalByteCount, countStyle: .file)
        )
      }

      if !preview.sampleTitles.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("最近资料")
            .font(.workbenchHeadline)
          ForEach(preview.sampleTitles, id: \.self) { title in
            Label(title, systemImage: "doc.text")
              .workbenchTruncatedTitle(title)
          }
        }
      }

      Label {
        Text("恢复会替换当前资料库。当前资料库会先完整保留在恢复目录，可用于手动回退；恢复将在下次打开应用时生效。")
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(WorkbenchTheme.warning)
      }
      .padding(WorkbenchSpacing.card)
      .background(
        WorkbenchTheme.warning.opacity(0.1),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel))

      if currentCountUnreadable {
        Toggle("确认替换数量无法读取的现有资料库", isOn: $confirmReplacement)
      } else if requiresReplacementAcknowledgement {
        Toggle("确认用空备份替换现有资料库", isOn: $confirmReplacement)
      }
      if let lastError = restoreError {
        Text(lastError)
          .font(.workbenchBody)
          .foregroundStyle(WorkbenchTheme.risk)
          .textSelection(.enabled)
      }

      HStack {
        Spacer()
        Button("关闭预览") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(isRestoring)
        Button("继续确认恢复…") {
          isConfirmingRestore = true
        }
        .keyboardShortcut(.defaultAction)
        .disabled(isRestoring || (requiresReplacementAcknowledgement && !confirmReplacement))
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(width: 520)
    .accessibilityIdentifier("knowledge-restore-preview")
    .interactiveDismissDisabled(isRestoring)
    .confirmationDialog("确认替换所选类别？", isPresented: $isConfirmingRestore) {
      Button("退出，下次打开时恢复", role: .destructive) { stageRestore() }
      Button("取消", role: .cancel) {}
    }
  }

  private var requiresReplacementAcknowledgement: Bool {
    currentCountUnreadable || ((currentCount ?? 0) > 0 && preview.documentCount == 0)
  }

  private var comparison: String {
    if let currentCount, !currentCountUnreadable {
      return RestoreContentCounts.comparison(current: currentCount, restored: preview.documentCount)
    }
    return preview.documentCount.formatted()
  }

  private func metadataRow(_ label: LocalizedStringKey, value: String) -> some View {
    GridRow {
      Text(label)
        .foregroundStyle(.workbenchSecondary)
      Text(value)
        .textSelection(.enabled)
    }
  }

  private func stageRestore() {
    guard !isRestoring else { return }
    isRestoring = true
    Task {
      do { try await prepare() } catch {
        restoreError = error.localizedDescription
        isRestoring = false
        return
      }
      onRestorePrepared()
    }
  }
}
