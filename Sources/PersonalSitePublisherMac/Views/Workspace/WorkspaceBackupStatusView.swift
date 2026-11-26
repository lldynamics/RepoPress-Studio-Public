import Foundation
import SwiftUI

struct WorkspaceBackupStatusView: View {
  let presentation: WorkspaceBackupStatusPresentation
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(alignment: .firstTextBaseline) {
        Label(String(localized: "自动备份状态"), systemImage: "externaldrive.badge.timemachine")
          .font(.workbenchItemTitle)
        Spacer()
        Button(String(localized: "打开备份设置")) {
          SettingsNavigation.present(
            destination: .data(.backup),
            workspaceAction: settingsWorkspaceCommandAction
          ) { openSettings() }
        }
        .accessibilityIdentifier("workspace-backup-status-open-settings")
      }
      Text(presentation.summaryText)
        .font(.workbenchMetadata)
        .foregroundStyle(
          presentation.needsAttention ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("workspace-backup-status-copy")
      HStack(spacing: WorkbenchSpacing.control) {
        Text(presentation.planText)
        if let date = presentation.lastBackupAt {
          Text(String(localized: "最近成功记录：\(date.formatted(date: .abbreviated, time: .shortened))"))
        }
      }
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
      Text("手动导出的备份不在此统计。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if presentation.hasFullValidationRecord {
        Text("最近清单记有此副本的完整性校验；不代表已验证恢复结果。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if presentation.isRunning {
        ProgressView(String(localized: "正在创建并校验备份…"))
          .controlSize(.small)
      }
      ForEach(presentation.issues, id: \.self) { issue in
        Text(issue)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchTheme.neutral.opacity(0.06),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace-backup-status")
  }
}
