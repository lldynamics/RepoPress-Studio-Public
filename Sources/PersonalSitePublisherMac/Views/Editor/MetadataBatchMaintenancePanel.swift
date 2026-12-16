import PublishingWorkbenchCore
import SwiftUI

struct MetadataBatchMaintenancePanel: View {
  @Environment(\.dismiss) private var dismiss
  let store: WorkbenchStore
  let initialDraftIDs: Set<UUID>
  @ObservedObject private var publishing: WorkbenchPublishingFeatureFacade
  @ObservedObject private var settingsState: WorkbenchSettingsFeatureFacade
  @State private var field: MetadataBatchMaintenanceField = .tags
  @State private var operationKind: OperationKind = .add
  @State private var sourceValue = ""
  @State private var destinationValue = ""
  @State private var plan: MetadataBatchMaintenancePlan?
  @State private var selectedDraftIDs = Set<UUID>()
  @State private var message: String?
  @State private var isFailure = false

  private enum OperationKind: String, CaseIterable, Hashable, Identifiable {
    case add
    case fillEmpty
    case remove
    case rename

    var id: String { rawValue }
    var title: String {
      switch self {
      case .add: String(localized: "添加")
      case .fillEmpty: String(localized: "仅补空白")
      case .remove: String(localized: "移除")
      case .rename: String(localized: "重命名或合并")
      }
    }
  }

  init(store: WorkbenchStore, initialDraftIDs: Set<UUID>) {
    self.store = store
    self.initialDraftIDs = initialDraftIDs
    _publishing = ObservedObject(wrappedValue: store.publishing)
    _settingsState = ObservedObject(wrappedValue: store.settings)
  }

  var body: some View {
    let review = plan.map { store.reviewMetadataBatch($0) }
    return NavigationStack {
      VStack(spacing: 0) {
        controls
        Divider()
        previews(review: review)
        Divider()
        footer(review: review)
      }
      .navigationTitle(String(localized: "批量维护标签与分类"))
    }
    .frame(minWidth: 720, idealWidth: 820, minHeight: 510, idealHeight: 620)
    .onExitCommand { dismiss() }
    .onChange(of: field) { _, _ in invalidatePlan() }
    .onChange(of: operationKind) { _, _ in invalidatePlan() }
    .onChange(of: sourceValue) { _, _ in invalidatePlan() }
    .onChange(of: destinationValue) { _, _ in invalidatePlan() }
    .onChange(of: initialDraftIDs) { _, _ in invalidatePlan() }
    .onChange(of: publishing.activeProfileID) { _, _ in invalidatePlan() }
    .onChange(of: store.privacySettings.masksPrivateContent) { _, masked in
      if masked { sourceValue = "" }
      invalidatePlan()
    }
    .accessibilityIdentifier("metadata-batch-maintenance-panel")
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker(String(localized: "字段"), selection: $field) {
        ForEach(MetadataBatchMaintenanceField.allCases, id: \.self) { field in
          Text(field.localizedTitle).tag(field)
        }
      }
      .pickerStyle(.segmented)

      Picker(String(localized: "操作"), selection: $operationKind) {
        ForEach(OperationKind.allCases) { kind in
          Text(kind.title).tag(kind)
        }
      }
      .pickerStyle(.segmented)

      HStack(spacing: 10) {
        if operationKind == .remove || operationKind == .rename {
          TextField(
            operationKind == .rename
              ? String(localized: "原标签或分类")
              : String(localized: "要移除的标签或分类"),
            text: $sourceValue
          )
          .accessibilityLabel(String(localized: "原标签或分类"))

          if !existingSourceCandidates.isEmpty {
            Menu {
              ForEach(existingSourceCandidates, id: \.value) { candidate in
                let countText = candidate.count.formatted()
                Button {
                  sourceValue = candidate.value
                } label: {
                  Text(verbatim: "\(candidate.value) (\(countText))")
                }
              }
            } label: {
              Label("已有值", systemImage: "tag")
            }
            .fixedSize()
            .help("从所选文章已有的标签或分类中选择")
            .accessibilityIdentifier("metadata-batch-existing-values-menu")
          }
        }
        if operationKind != .remove {
          TextField(
            operationKind == .rename
              ? String(localized: "新标签或分类（已有值会合并）")
              : String(localized: "要添加的标签或分类"),
            text: $destinationValue
          )
          .accessibilityLabel(String(localized: "新标签或分类（已有值会合并）"))
        }
        Button(
          plan == nil ? String(localized: "生成修改预览") : String(localized: "刷新预览"),
          action: generatePlan
        )
        .workbenchProminentActionStyle()
        .keyboardShortcut(.return, modifiers: [.command])
        .disabled(!hasValidInput)
      }
      Text(
        operationKind == .fillEmpty
          ? String(localized: "只补全未填写的字段。已有标签或分类会保留，多个值用逗号分隔。")
          : String(localized: "修改仅作用于目标字段，保存前会自动核对最新变动。正文和其它 Front Matter 字段不会修改。")
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
    }
    .padding(WorkbenchSpacing.content)
  }

  @ViewBuilder
  private func previews(review: MetadataBatchReview?) -> some View {
    if let plan, let review {
      let applicable = plan.applicablePreviews
      if !review.unavailable.isEmpty {
        EmptyStateView(
          title: "可编辑的文章已变化",
          message: "请刷新预览后再应用修改。",
          systemImage: "arrow.clockwise",
          density: .compactPane
        )
      } else if applicable.isEmpty {
        EmptyStateView(
          title: "没有需要修改的文章",
          message: "已跳过无变化、内容被遮挡或不可用的文章。",
          systemImage: "checkmark.circle",
          density: .compactPane
        )
      } else {
        let applicableCountText = applicable.count.formatted()
        let skipped = max(0, initialDraftIDs.count - applicable.count)
        let conflicts = Set(review.conflicts)
        let selectedAllApplicable = applicable.allSatisfy {
          selectedDraftIDs.contains($0.documentID)
        }
        List {
          Section {
            ForEach(applicable) { preview in
              HStack(alignment: .top, spacing: 10) {
                Toggle(
                  isOn: Binding(
                    get: { selectedDraftIDs.contains(preview.documentID) },
                    set: { isSelected in
                      if isSelected {
                        selectedDraftIDs.insert(preview.documentID)
                      } else {
                        selectedDraftIDs.remove(preview.documentID)
                      }
                    }
                  )
                ) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(preview.title.nilIfEmpty ?? String(localized: "未命名文章"))

                VStack(alignment: .leading, spacing: 6) {
                  Text(preview.title.nilIfEmpty ?? String(localized: "未命名文章"))
                    .font(.workbenchHeadline)
                  if conflicts.contains(preview.documentID) {
                    Label("字段已变化，请刷新预览或取消勾选此文。", systemImage: "exclamationmark.triangle")
                      .font(.workbenchMetadata)
                      .foregroundStyle(WorkbenchTheme.warning)
                  }
                  HStack(alignment: .top, spacing: 8) {
                    metadataValueColumn(
                      title: String(localized: "原值"), values: preview.originalValues)
                    Image(systemName: "arrow.right")
                      .foregroundStyle(.workbenchSecondary)
                      .padding(.top, WorkbenchSpacing.page)
                    metadataValueColumn(
                      title: String(localized: "建议值"), values: preview.proposedValues)
                  }
                }
              }
              .padding(.vertical, WorkbenchSpacing.tight)
            }
          } header: {
            HStack {
              Text("共 \(applicableCountText) 篇可修改")
              if skipped > 0 {
                Text("跳过 \(skipped.formatted()) 篇")
                  .foregroundStyle(.workbenchSecondary)
                  .help("已跳过无变化、内容被遮挡或不可用的文章。")
              }
              Spacer()
              Button(selectedAllApplicable ? "取消全选" : "选择全部") {
                if selectedAllApplicable {
                  selectedDraftIDs.removeAll()
                } else {
                  selectedDraftIDs = Set(applicable.map(\.documentID))
                }
              }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("metadata-batch-toggle-select-all")
            }
          }
        }
        .listStyle(.inset)
      }
    } else {
      EmptyStateView(
        title: "先生成预览",
        message: "不会直接写入文章；请先确认逐篇变化。",
        systemImage: "eye",
        density: .compactPane
      )
    }
  }

  private func metadataValueColumn(title: String, values: [String]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.workbenchMetadata.weight(.semibold)).foregroundStyle(.workbenchSecondary)
      Text(values.isEmpty ? String(localized: "（空）") : values.joined(separator: "、"))
        .font(.workbenchMetadata.monospaced())
        .textSelection(.enabled)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  private func footer(review: MetadataBatchReview?) -> some View {
    let selectedCountText = selectedDraftIDs.count.formatted()
    return HStack {
      Button(String(localized: "关闭"), action: dismiss.callAsFunction)
        .keyboardShortcut(.cancelAction)
      if let message {
        Text(message)
          .font(.workbenchMetadata)
          .foregroundStyle(isFailure ? WorkbenchTheme.risk : WorkbenchTheme.success)
          .accessibilityLabel(message)
      }
      Spacer()
      if plan != nil {
        Text("已选择 \(selectedCountText) 篇")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }
      Button(String(localized: "应用已选变化"), action: applyPlan)
        .workbenchProminentActionStyle()
        .disabled(
          selectedDraftIDs.isEmpty || review?.unavailable.isEmpty != true
            || !selectedDraftIDs.isDisjoint(with: review?.conflicts ?? [])
        )
        .accessibilityIdentifier("metadata-batch-maintenance-apply")
    }
    .padding(WorkbenchSpacing.content)
  }

  private var existingSourceCandidates: [(value: String, count: Int)] {
    let selected = store.metadataBatchCandidates(in: initialDraftIDs)
    return Self.existingFieldValues(in: selected, field: field)
  }

  static func existingFieldValues(
    in drafts: [ArticleDraft],
    field: MetadataBatchMaintenanceField
  ) -> [(value: String, count: Int)] {
    var counts: [String: Int] = [:]
    for draft in drafts {
      let rawValues = field == .tags ? draft.tags : draft.categories
      let uniqueValues = Set(
        rawValues.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      )
      for value in uniqueValues {
        counts[value, default: 0] += 1
      }
    }
    return counts.map { (value: $0.key, count: $0.value) }.sorted { lhs, rhs in
      if lhs.count != rhs.count { return lhs.count > rhs.count }
      return lhs.value.localizedStandardCompare(rhs.value) == .orderedAscending
    }
  }

  private var hasValidInput: Bool {
    let service = MetadataBatchMaintenanceService()
    return switch operationKind {
    case .add, .fillEmpty: !service.normalizedInputValues(destinationValue).isEmpty
    case .remove: !service.normalizedInputValues(sourceValue).isEmpty
    case .rename:
      !service.normalizedInputValues(sourceValue).isEmpty
        && !service.normalizedInputValues(destinationValue).isEmpty
    }
  }

  private var operation: MetadataBatchMaintenanceOperation {
    switch operationKind {
    case .add: .add(destinationValue)
    case .fillEmpty: .fillEmpty(destinationValue)
    case .remove: .remove(sourceValue)
    case .rename: .rename(source: sourceValue, destination: destinationValue)
    }
  }

  private func generatePlan() {
    let selected = store.metadataBatchCandidates(in: initialDraftIDs)
    let nextPlan = MetadataBatchMaintenanceService().plan(
      drafts: selected,
      field: field,
      operation: operation
    )
    selectedDraftIDs = nextPlan.selection(refreshing: plan, selectedDraftIDs: selectedDraftIDs)
    plan = nextPlan
    message = nil
  }

  private func invalidatePlan() {
    plan = nil
    selectedDraftIDs = []
    message = nil
  }

  private func applyPlan() {
    guard let plan else { return }
    switch store.applyMetadataBatchMaintenance(plan, selectedDraftIDs: selectedDraftIDs) {
    case .applied(let changedCount, let versionCount):
      invalidatePlan()
      message = String(
        format: String(localized: "已更新 %d 篇文章，并保存 %d 个恢复版本。"),
        changedCount,
        versionCount
      )
      isFailure = false
    case .conflicts(let ids):
      message = String(format: String(localized: "%d 篇文章的目标字段已变化，未写入任何文章；请重新预览。"), ids.count)
      isFailure = true
    case .unavailable(let ids):
      message = String(format: String(localized: "%d 篇文章已不存在或无权访问，未写入任何文章。"), ids.count)
      isFailure = true
    case .preflightPersistenceFailed:
      message = String(localized: "保存失败，未写入元数据或创建恢复版本；请检查存储和文章文件状态后重新预览。")
      isFailure = true
    case .recoveryVersionPersistenceFailed:
      message = String(localized: "恢复版本保存失败，未写入元数据；请检查存储后重新预览。")
      isFailure = true
    case .insufficientRecoveryVersions:
      message = String(localized: "恢复版本未覆盖全部文章，未应用修改；请减少本次选择的文章数量。")
      isFailure = true
    case .persistenceFailed(let recoveryVersionCount):
      message = String(
        format: String(localized: "保存失败，已保留 %d 个恢复版本；部分文章文件可能已保存。请通过版本恢复检查后重新预览。"),
        recoveryVersionCount
      )
      isFailure = true
    case .noChanges:
      message = String(localized: "没有可应用的变化。")
      isFailure = true
    }
  }
}
