import PublishingWorkbenchCore
import SwiftUI

struct KnowledgeLibraryHealthView: View {
  @Environment(\.dismiss) private var dismiss
  private let knowledgeStore: KnowledgeStore
  @StateObject private var state: KnowledgeLibraryHealthFeatureFacade
  @State private var repairPreviews: [KnowledgeSourceRefreshPreview] = []
  @State private var selectedRepairIDs: Set<UUID> = []
  @State private var didAnalyzeRepairs = false

  private var selectedRepairPreviews: [KnowledgeSourceRefreshPreview] {
    repairPreviews.filter { selectedRepairIDs.contains($0.documentID) }
  }

  init(knowledge: KnowledgeStore) {
    self.knowledgeStore = knowledge
    _state = StateObject(
      wrappedValue: KnowledgeLibraryHealthFeatureFacade(store: knowledge)
    )
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Label("资料库健康", systemImage: "checkmark.shield")
          .font(.workbenchHeadline)
        Spacer()
        Button("重新检查") { Task { await refresh() } }
          .disabled(state.isLoading || state.isBusy)
        Button("完成") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(WorkbenchSpacing.content)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let health = state.healthSnapshot {
            healthSummary(health)
            repairSection(health)
            semanticSection(health)
            KnowledgeLocalEmbeddingSection { config in
              await knowledgeStore.applyLocalEmbeddingConfiguration(config)
              await refresh()
            }
          } else if state.isLoading {
            WorkbenchStateView(
              presentation: WorkbenchStatePresentation(
                kind: .loading(
                  detail: String(localized: "正在检查解析器、正文质量和本地语义索引…")
                )
              ),
              density: .compactPane
            )
          } else {
            let hasFailureReason = state.lastError != nil
            WorkbenchStateView(
              presentation: WorkbenchStatePresentation(
                kind: .failure(
                  reason: state.lastError ?? ""
                )
              ),
              density: .compactPane,
              detail: hasFailureReason ? nil : "请重新检查资料库。",
              actions: WorkbenchStateActions(
                primary: WorkbenchStateAction(
                  title: "重新检查",
                  systemImage: "arrow.clockwise",
                  action: { Task { await refresh() } }
                )
              )
            )
          }
        }
        .padding(WorkbenchSpacing.page)
        .frame(maxWidth: 880, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
      }
    }
    .frame(minWidth: 760, idealWidth: 900, minHeight: 620, idealHeight: 760)
    .onExitCommand {
      if !state.isBusy {
        dismiss()
      }
    }
    .task { await refresh() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-library-health")
  }

  private func healthSummary(_ health: KnowledgeLibraryHealthSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label(
          health.needsAttention ? "发现可修复项目" : "资料库状态良好",
          systemImage: health.needsAttention ? "wrench.and.screwdriver" : "checkmark.circle.fill"
        )
        .font(.workbenchTitle3.weight(.semibold))
        .foregroundStyle(health.needsAttention ? WorkbenchTheme.warning : WorkbenchTheme.success)
        Spacer()
        Text("当前解析器 v\(health.currentParserVersion)")
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
      }

      HStack(spacing: 10) {
        metric("资料", value: health.documentCount, systemImage: "books.vertical")
        metric("检索片段", value: health.indexedChunkCount, systemImage: "text.quote")
        metric(
          "旧版资料", value: health.outdatedParserDocumentCount, systemImage: "clock.arrow.circlepath")
        metric(
          "低质量片段", value: health.lowQualityChunkCount,
          systemImage: "line.3.horizontal.decrease.circle")
      }
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.subtle,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .accessibilityElement(children: .contain)
  }

  private func metric(_ title: String, value: Int, systemImage: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(title, systemImage: systemImage)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Text(value.formatted())
        .font(.workbenchTitle3.weight(.semibold).monospacedDigit())
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func repairSection(_ health: KnowledgeLibraryHealthSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("网页正文净化", systemImage: "doc.text.magnifyingglass")
          .font(.workbenchHeadline)
        Spacer()
        Button(didAnalyzeRepairs ? "重新分析" : "分析并预览") {
          Task { await analyzeRepairs() }
        }
        .disabled(health.locallyRepairableDocumentCount == 0 || state.isBusy)
      }
      Text("使用资料库内保存的原始网页归档重新提取正文，不联网、不覆盖旧版本；完成后同时重建全文和本地语义索引。")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)

      if health.outdatedParserDocumentCount > health.locallyRepairableDocumentCount {
        Label(
          "有 \(health.outdatedParserDocumentCount - health.locallyRepairableDocumentCount) 条旧版资料缺少可用网页归档，需要重新导入。",
          systemImage: "exclamationmark.triangle"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(WorkbenchTheme.warning)
      }

      if didAnalyzeRepairs && repairPreviews.isEmpty {
        Label("没有可在本机重新净化的网页资料。", systemImage: "checkmark.circle")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }

      if repairPreviews.count > 1 {
        HStack(spacing: WorkbenchSpacing.control) {
          let selectedCountText = selectedRepairPreviews.count.formatted()
          let totalCountText = repairPreviews.count.formatted()
          Text("已勾选 \(selectedCountText) / \(totalCountText) 条")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Spacer()
          Button("全选") {
            selectedRepairIDs = Set(repairPreviews.map(\.documentID))
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("knowledge-health-select-all")
          Button("清空") {
            selectedRepairIDs.removeAll()
          }
          .buttonStyle(.borderless)
          .disabled(selectedRepairIDs.isEmpty)
          .accessibilityIdentifier("knowledge-health-clear-selection")
        }
      }

      ForEach(repairPreviews, id: \.documentID) { preview in
        if repairPreviews.count > 1 {
          HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
            Toggle(
              "",
              isOn: Binding(
                get: { selectedRepairIDs.contains(preview.documentID) },
                set: { isSelected in
                  if isSelected {
                    selectedRepairIDs.insert(preview.documentID)
                  } else {
                    selectedRepairIDs.remove(preview.documentID)
                  }
                }
              )
            )
            .labelsHidden()
            .padding(.top, WorkbenchSpacing.card)
            .accessibilityLabel("勾选修复资料")

            repairPreviewRow(preview)
          }
        } else {
          repairPreviewRow(preview)
        }
      }

      if !repairPreviews.isEmpty {
        HStack {
          Text("修复会为每条资料创建新版本，旧版本仍可恢复。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Spacer()
          Button("修复 \(selectedRepairPreviews.count) 条资料") {
            Task { await applyRepairs() }
          }
          .workbenchProminentActionStyle()
          .disabled(selectedRepairPreviews.isEmpty || state.isBusy)
        }
      }
    }
  }

  private func repairPreviewRow(_ preview: KnowledgeSourceRefreshPreview) -> some View {
    let documentTitle = state.documentTitle(for: preview.documentID) ?? "网页资料"
    return VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(documentTitle)
          .font(.workbenchBody.weight(.semibold))
          .workbenchTruncatedTitle(documentTitle)
        Spacer()
        Text(
          "v\(preview.currentRevision.parserVersion) → v\(KnowledgeLibraryService.parserVersion)"
        )
        .font(.workbenchMetadata.monospaced())
        .foregroundStyle(.workbenchSecondary)
      }
      if preview.difference.hasChanges {
        HStack(spacing: 6) {
          if preview.difference.addedLineCount > 0 {
            Text("+\(preview.difference.addedLineCount)")
              .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
              .foregroundStyle(WorkbenchTheme.success)
              .padding(.horizontal, WorkbenchSpacing.icon)
              .padding(.vertical, 2)
              .background(WorkbenchTheme.success.opacity(0.12), in: Capsule())
          }
          if preview.difference.removedLineCount > 0 {
            Text("−\(preview.difference.removedLineCount)")
              .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
              .foregroundStyle(WorkbenchTheme.risk)
              .padding(.horizontal, WorkbenchSpacing.icon)
              .padding(.vertical, 2)
              .background(WorkbenchTheme.risk.opacity(0.12), in: Capsule())
          }
          Text(String(localized: "行变化"))
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      } else {
        Text(String(localized: "正文内容一致；仍会升级解析器版本并重新生成索引。"))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      if let warning = preview.importPreview.candidates.first?.warnings.last {
        Text(warning)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .combine)
  }

  private func semanticSection(_ health: KnowledgeLibraryHealthSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("本地语义索引", systemImage: "point.3.connected.trianglepath.dotted")
          .font(.workbenchHeadline)
        Spacer()
        Button("重建全部语义索引") {
          Task { await state.rebuildAllSemanticIndex() }
        }
        .disabled(!state.hasDocuments || state.isBusy)
      }

      if state.isBusy {
        WorkbenchStateView(
          presentation: WorkbenchStatePresentation(
            kind: .loading(
              detail: String(localized: "正在构建本地向量并更新语义索引…")
            )
          ),
          density: .inline
        )
      } else {
        Text(
          health.semanticRepairChunkCount == 0
            ? "当前片段均有可用的本地语义向量。"
            : "有 \(health.semanticRepairChunkCount) 个片段的向量缺失、维度不匹配或指向旧版本。"
        )
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private func refresh() async {
    await state.refreshLibraryHealth()
  }

  private func analyzeRepairs() async {
    didAnalyzeRepairs = true
    let previews = await state.localContentRepairPreviews() ?? []
    repairPreviews = previews
    selectedRepairIDs = Set(previews.map(\.documentID))
  }

  private func applyRepairs() async {
    let target = selectedRepairPreviews
    guard !target.isEmpty, await state.applyLocalContentRepairs(target) else { return }
    let appliedIDs = Set(target.map(\.documentID))
    repairPreviews.removeAll { appliedIDs.contains($0.documentID) }
    selectedRepairIDs.subtract(appliedIDs)
    didAnalyzeRepairs = true
  }
}
