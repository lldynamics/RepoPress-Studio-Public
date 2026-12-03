import PublishingWorkbenchCore
import SwiftUI

enum DraftOwnershipTransferFilter {
  static func filteredItems(
    _ items: [DraftOwnershipTransferItem],
    searchText: String,
    conflictsOnly: Bool
  ) -> [DraftOwnershipTransferItem] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return items.filter { item in
      if conflictsOnly && item.conflicts.isEmpty {
        return false
      }
      guard !query.isEmpty else { return true }
      return item.title.localizedCaseInsensitiveContains(query)
        || item.sourceProfileName.localizedCaseInsensitiveContains(query)
        || item.targetProfileName.localizedCaseInsensitiveContains(query)
        || (item.targetMarkdownPath?.localizedCaseInsensitiveContains(query) == true)
        || (item.targetPermalink?.localizedCaseInsensitiveContains(query) == true)
    }
  }

  static func conflictSummaryText(for plan: DraftOwnershipTransferPlan) -> String {
    plan.items
      .filter { !$0.conflicts.isEmpty }
      .map { item in
        let details = item.conflicts.map { "\($0.title)：\($0.message)" }.joined(separator: "；")
        return "\(item.title) — \(details)"
      }
      .joined(separator: "\n")
  }
}

struct DraftOwnershipTransferConfirmationView: View {
  let plan: DraftOwnershipTransferPlan
  let onConfirm: (DraftOwnershipTransferPlan) -> Bool

  @Environment(\.dismiss) private var dismiss
  @State private var searchText = ""
  @State private var conflictsOnly = false
  @State private var didCopyConflicts = false

  private var visibleItems: [DraftOwnershipTransferItem] {
    DraftOwnershipTransferFilter.filteredItems(
      plan.items,
      searchText: searchText,
      conflictsOnly: conflictsOnly
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      header

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
          if !plan.conflicts.isEmpty {
            conflictSummary
          }

          if plan.items.count > 1 {
            filterToolbar
          }

          if visibleItems.isEmpty {
            Text("未找到匹配的待转移文章。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          } else {
            ForEach(visibleItems) { item in
              transferItem(item)
            }
          }

          Label(
            String(localized: "归属变更只更新工作台中的草稿，不会修改或删除原站点仓库文件，也不会撤回线上版本。"),
            systemImage: "externaldrive.badge.checkmark"
          )
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(WorkbenchSpacing.page)
      }

      Divider()

      HStack(spacing: WorkbenchSpacing.control) {
        Spacer()

        Button(String(localized: "取消"), role: .cancel) {
          dismiss()
        }
        .keyboardShortcut(.cancelAction)

        Button(confirmButtonTitle) {
          if onConfirm(plan) {
            dismiss()
          }
        }
        .keyboardShortcut(.defaultAction)
        .workbenchProminentActionStyle()
        .disabled(!plan.canApply)
        .help(plan.canApply ? confirmButtonHelp : String(localized: "请先处理冲突后重新打开此面板"))
      }
      .padding(WorkbenchSpacing.content)
    }
    .frame(minWidth: 640, idealWidth: 700, minHeight: 480, idealHeight: 620)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("draft-ownership-transfer-sheet")
  }

  private var filterToolbar: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
        TextField(String(localized: "筛选文章标题或目标路径"), text: $searchText)
          .textFieldStyle(.plain)
          .font(.workbenchMetadata)
          .accessibilityLabel("筛选待转移文章")
          .accessibilityIdentifier("ownership-transfer-search")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("清空文章筛选")
          .accessibilityIdentifier("ownership-transfer-search-clear")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        WorkbenchBackgroundStyle.control,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )

      if !plan.conflicts.isEmpty {
        Toggle("仅看冲突项", isOn: $conflictsOnly)
          .toggleStyle(.checkbox)
          .font(.workbenchMetadata)
          .accessibilityIdentifier("ownership-transfer-conflicts-only")
      }
    }
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: headerSystemImage)
        .font(.system(size: WorkbenchIconSize.section, weight: .semibold))
        .foregroundStyle(plan.conflicts.isEmpty ? WorkbenchTheme.success : WorkbenchTheme.risk)
        .frame(width: 42, height: 42)
        .background(
          (plan.conflicts.isEmpty ? WorkbenchTheme.success : WorkbenchTheme.risk)
            .opacity(WorkbenchOpacity.accentBackground),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
        )

      VStack(alignment: .leading, spacing: 5) {
        Text(panelTitle)
          .font(.workbenchTitle2.weight(.semibold))

        Text(panelSummary)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      Spacer(minLength: 0)
    }
    .padding(WorkbenchSpacing.page)
  }

  private var conflictSummary: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.icon) {
      HStack(spacing: WorkbenchSpacing.control) {
        Label {
          Text("发现 \(plan.conflicts.count) 项冲突，当前操作不会执行")
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.workbenchHeadline)
        .foregroundStyle(WorkbenchTheme.risk)

        Spacer()

        Button {
          ClipboardWriter.copy(
            DraftOwnershipTransferFilter.conflictSummaryText(for: plan),
            successMessage: String(localized: "已复制冲突详情。")
          ) { _ in
            didCopyConflicts = true
          }
        } label: {
          Label(
            didCopyConflicts ? "已复制冲突" : "复制冲突摘要",
            systemImage: didCopyConflicts ? "checkmark" : "doc.on.doc"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("ownership-transfer-copy-conflicts")
      }

      Text("修改重复文章的 slug 或日期后，再重新选择目标站点。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchTheme.risk.opacity(WorkbenchOpacity.accentBackground),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel))
  }

  private func transferItem(_ item: DraftOwnershipTransferItem) -> some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        transferValueRow(
          label: String(localized: "归属"),
          source: item.sourceProfileName,
          target: item.targetProfileName
        )
        transferValueRow(
          label: String(localized: "Markdown 路径"),
          source: item.sourceMarkdownPath ?? String(localized: "不绑定站点"),
          target: item.targetMarkdownPath ?? String(localized: "不再生成站点路径")
        )
        transferValueRow(
          label: String(localized: "永久链接"),
          source: item.sourcePermalink ?? String(localized: "不绑定站点"),
          target: item.targetPermalink ?? String(localized: "不再生成站点永久链接")
        )

        ForEach(item.conflicts) { conflict in
          Label {
            VStack(alignment: .leading, spacing: 2) {
              Text(conflict.title)
                .font(.workbenchMetadata.weight(.semibold))
              Text(conflict.message)
                .font(.workbenchMetadata)
            }
          } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
          }
          .foregroundStyle(WorkbenchTheme.risk)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.vertical, WorkbenchSpacing.tight)
    } label: {
      Text(item.title)
        .font(.workbenchHeadline)
        .lineLimit(2)
    }
  }

  private func transferValueRow(label: String, source: String, target: String) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
      GridRow {
        Text(label)
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 108, alignment: .leading)

        Text(source)
          .font(.workbenchMetadata.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      GridRow {
        Text("")
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Image(systemName: "arrow.down")
            .foregroundStyle(.workbenchSecondary)
          Text(target)
            .font(.workbenchMetadata.monospaced())
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private var panelTitle: String {
    switch plan.operation {
    case .moveToSite:
      return plan.isBatch ? String(localized: "批量移入当前站点") : String(localized: "移入当前站点")
    case .copyToSite:
      return plan.isBatch ? String(localized: "批量复制到站点") : String(localized: "复制到站点")
    case .moveToGeneral:
      return plan.isBatch ? String(localized: "批量转为仅本地草稿") : String(localized: "转为仅本地草稿")
    }
  }

  private var panelSummary: String {
    switch plan.operation {
    case .moveToSite:
      return String(localized: "原稿将改为归属目标站点，并重置发布状态与仓库关联。")
    case .copyToSite:
      return String(localized: "原稿保持不变，在目标站点创建一份可独立编辑的新草稿。")
    case .moveToGeneral:
      return String(localized: "文章将解除站点归属并保留正文，之后不能直接发布。")
    }
  }

  private var headerSystemImage: String {
    switch plan.operation {
    case .moveToSite:
      return "arrow.right.doc.on.clipboard"
    case .copyToSite:
      return "doc.on.doc"
    case .moveToGeneral:
      return "tray.and.arrow.down"
    }
  }

  private var confirmButtonTitle: String {
    switch plan.operation {
    case .moveToSite:
      return plan.isBatch ? String(localized: "确认批量移动") : String(localized: "确认移动")
    case .copyToSite:
      return plan.isBatch ? String(localized: "确认批量复制") : String(localized: "确认复制")
    case .moveToGeneral:
      return plan.isBatch ? String(localized: "确认批量转换") : String(localized: "确认转换")
    }
  }

  private var confirmButtonHelp: String {
    plan.isBatch
      ? String(localized: "执行后可撤销本次批量归属变更")
      : String(localized: "执行后可撤销本次归属变更")
  }
}
