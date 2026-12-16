import Foundation
import PublishingBackupCore
import SwiftUI

extension WorkspaceBackupCategory {
  var restoreDisplayName: String {
    switch self {
    case .workbench: String(localized: "草稿与附件")
    case .knowledgeLibrary: String(localized: "资料库")
    case .rssReader: String(localized: "RSS 阅读器")
    case .operationHistory: String(localized: "操作记录")
    }
  }
}

struct AutomaticBackupHistoryView: View {
  let snapshots: [WorkspaceBackupPreview]
  let limit: Int
  let isRefreshing: Bool
  let invalidCount: Int
  let lastError: String?
  let refresh: () -> Void
  let preview: (WorkspaceBackupPreview) -> Void
  @State private var expanded = false
  @State private var category: WorkspaceBackupCategory?

  static func filtered(
    _ snapshots: [WorkspaceBackupPreview], containing category: WorkspaceBackupCategory?
  ) -> [WorkspaceBackupPreview] {
    guard let category else { return snapshots }
    return snapshots.filter { $0.verifiedCategories.contains(category) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if invalidCount > 0 {
        AccessibleStatusMessage(
          message: String(
            localized: "发现 \(invalidCount) 个自动备份校验失败，请重新备份或检查保存位置。"),
          severity: .warning)
      }
      if let lastError, !lastError.isEmpty {
        AccessibleStatusMessage(message: lastError, severity: .error)
          .fixedSize(horizontal: false, vertical: true)
      }
      DisclosureGroup(isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          Text("按修改时间检查最近 \(limit.formatted()) 份自动快照，只列出通过校验的副本。更早的快照可从备份文件打开。")
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
          HStack {
            Picker("包含内容", selection: $category) {
              Text("全部").tag(WorkspaceBackupCategory?.none)
              ForEach(WorkspaceBackupCategory.allCases, id: \.self) { value in
                Text(value.restoreDisplayName).tag(Optional(value))
              }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .accessibilityIdentifier("workspace-snapshot-category")
            Spacer(minLength: 0)
            Button("刷新", systemImage: "arrow.clockwise", action: refresh)
              .disabled(isRefreshing)
              .accessibilityIdentifier("workspace-snapshot-refresh")
          }
          .controlSize(.small)
          .accessibilityElement(children: .contain)
          if isRefreshing {
            ProgressView("正在校验自动快照…").controlSize(.small)
          } else {
            let rows = Self.filtered(snapshots, containing: category)
            if rows.isEmpty {
              Text("没有符合条件的已校验快照。")
                .foregroundStyle(.workbenchSecondary)
            }
            ForEach(rows) { snapshot in
              Divider()
              snapshotRow(snapshot)
            }
          }
        }
        .padding(.top, WorkbenchSpacing.tight)
        .font(.workbenchMetadata)
      } label: {
        Label("最近的自动快照", systemImage: "clock.arrow.circlepath")
          .font(.workbenchItemTitle)
      }
      .accessibilityIdentifier("workspace-snapshot-history")
    }
  }

  private func snapshotRow(_ snapshot: WorkspaceBackupPreview) -> some View {
    let date = snapshot.createdAt.formatted(date: .abbreviated, time: .standard)
    let size = ByteCountFormatter.string(fromByteCount: snapshot.totalByteCount, countStyle: .file)
    return VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      ViewThatFits(in: .horizontal) {
        HStack {
          Text(verbatim: date).fontWeight(.medium).fixedSize()
          Spacer()
          previewButton(snapshot, date: date)
        }
        VStack(alignment: .leading) {
          Text(verbatim: date).fontWeight(.medium)
          previewButton(snapshot, date: date)
        }
      }
      Text(
        verbatim: ([size] + snapshot.verifiedCategories.map(\.restoreDisplayName))
          .joined(separator: " · ")
      )
      .fixedSize(horizontal: false, vertical: true)
      Text(verbatim: snapshot.backupURL.lastPathComponent)
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(snapshot.backupURL.path)
        .textSelection(.enabled)
    }
    .accessibilityElement(children: .contain)
  }

  private func previewButton(_ snapshot: WorkspaceBackupPreview, date: String) -> some View {
    Button("预览并恢复…") { preview(snapshot) }
      .controlSize(.small)
      .accessibilityValue(date)
      .accessibilityIdentifier("workspace-snapshot-preview")
  }
}
