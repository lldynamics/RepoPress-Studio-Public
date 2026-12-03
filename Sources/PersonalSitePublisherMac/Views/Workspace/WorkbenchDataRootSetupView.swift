import SwiftUI

struct WorkbenchDataRootSetupView: View {
  @ObservedObject var coordinator: WorkbenchLaunchCoordinator

  @State private var preview: StorageRestorePreview?
  @State private var isInspecting = false
  @State private var exitAfterDismissal = false

  var body: some View {
    VStack(spacing: 22) {
      Image(systemName: "externaldrive.fill.badge.plus")
        .font(.system(size: WorkbenchIconSize.hero, weight: .medium))
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)

      VStack(spacing: 8) {
        Text("设置数据文件夹")
          .font(.workbenchTitle2.weight(.semibold))
        Text("资料库、RSS、工作台和应用内附件会统一保存在这个文件夹。删除并重新安装应用后，再次选择它即可恢复。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 540)
      }

      if let message = coordinator.dataRootMessage {
        AccessibleStatusMessage(
          message: message,
          severity: coordinator.dataRootMessageSeverity,
          announcesNonUrgentStatus: true
        )
        .font(.workbenchBody)
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.vertical, WorkbenchSpacing.control)
        .background(
          WorkbenchTheme.neutral.opacity(0.08),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
        )
        .frame(maxWidth: 560)
      }

      VStack(spacing: 10) {
        Button {
          Task { await coordinator.useRecommendedDataRoot() }
        } label: {
          Label("在推荐位置新建工作区", systemImage: "folder.badge.plus")
            .frame(maxWidth: .infinity)
        }
        .workbenchProminentActionStyle()
        .controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("workbench-data-root-use-recommended")

        Button("在其他位置新建工作区…") {
          Task { await coordinator.createNewDataRoot() }
        }
        Text("推荐位置位于此 Mac 的“应用程序支持”文件夹。之后可在“存储与清理”中迁移。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .multilineTextAlignment(.center)

        Divider()

        Button {
          Task { await coordinator.restoreExistingDataRoot() }
        } label: {
          Label("打开已有工作区…", systemImage: "folder")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)

        Button {
          Task { await chooseBackup() }
        } label: {
          Label("从备份文件恢复…", systemImage: "arrow.counterclockwise")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        if isInspecting { ProgressView("正在处理并校验备份…") }

        if coordinator.canMigrateLegacyData {
          Button {
            Task { await coordinator.migrateLegacyData() }
          } label: {
            Label("迁移本机旧版数据…", systemImage: "arrow.right.circle")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .controlSize(.large)
        }
      }
      .frame(width: 360)
      .disabled(isInspecting)

      Text("工作区数据和备份不包含 API Key。AI Key 按设置独立保存在受限本地配置、系统钥匙串或本次会话。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
    .padding(WorkbenchSpacing.spacious + WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Keep the setup container queryable without inheriting its identifier onto each control.
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workbench-data-root-setup")
    .sheet(
      item: $preview,
      onDismiss: {
        if exitAfterDismissal { RestoreExitAfterSheetDismissal.terminateApplication() }
      }
    ) { selected in
      StorageRestorePresentation(
        preview: selected,
        prepare: { categories in
          try await coordinator.prepareNewWorkspaceRestore(selected, categories: categories)
        },
        onRestorePrepared: {
          exitAfterDismissal = true
          preview = nil
        })
    }
  }

  private func chooseBackup() async {
    guard !isInspecting else { return }
    isInspecting = true
    defer { isInspecting = false }
    guard
      let file = await WorkspaceBackupSelectionPanel.chooseBackupForRestore(
        includesLibraryBackups: true),
      let parent = await WorkbenchDataRootSelectionPanel.chooseDestinationParent(
        forMigration: false)
    else { return }
    let target = WorkbenchLaunchCoordinator.availableDataRootURL(
      in: parent, reuseEmptyExistingRoot: false)
    do {
      preview = try await StorageRestorePreview.inspect(file, target: target)
    } catch {
      coordinator.showDataRootSetup(message: error.localizedDescription, severity: .error)
    }
  }
}

struct WorkbenchDataRootProgressView: View {
  let message: String

  var body: some View {
    VStack(spacing: 14) {
      ProgressView()
        .controlSize(.small)
      Text(message)
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(message)
  }
}
