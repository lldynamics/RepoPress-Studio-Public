import PublishingWorkbenchCore
import SwiftUI

/// A review surface for a queue owned by `WorkbenchStore`. It deliberately
/// creates work only after the user presses the create button.
struct AIBatchMaintenancePanel: View {
  @Environment(\.dismiss) private var dismiss
  let store: WorkbenchStore
  let initialDraftIDs: Set<UUID>
  let siteProfileID: UUID
  private let maintenance: AIBatchMaintenanceStore
  private enum QueueResultFilter: String, CaseIterable, Identifiable {
    case all
    case ready
    case failed
    case done

    var id: String { rawValue }

    var title: String {
      switch self {
      case .all:
        String(localized: "全部")
      case .ready:
        String(localized: "待审核")
      case .failed:
        String(localized: "失败")
      case .done:
        String(localized: "已处理")
      }
    }

    func matches(_ status: AIBatchMaintenanceItemStatus) -> Bool {
      switch self {
      case .all:
        true
      case .ready:
        status == .ready || status == .pending || status == .running
      case .failed:
        status == .failed
      case .done:
        status == .applied || status == .skipped
      }
    }
  }

  @State private var operation: AIBatchMaintenanceOperation = .summary
  @State private var executionBackend: AIBatchMaintenanceExecutionBackend = .configuredProvider
  @State private var selectedDraftIDs: Set<UUID>
  @State private var draftSearch = ""
  @State private var resultFilter: QueueResultFilter = .all
  @State private var showingResetConfirmation = false

  init(store: WorkbenchStore, initialDraftIDs: Set<UUID>) {
    self.store = store
    self.initialDraftIDs = initialDraftIDs
    self.siteProfileID = store.activeProfileID
    maintenance = store.aiBatchMaintenance
    let eligible = store.drafts.filter {
      initialDraftIDs.contains($0.id) && $0.belongs(toSiteProfileID: store.activeProfileID)
        && !$0.isPrivate && !$0.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }.prefix(AIBatchMaintenanceQueue.maximumItemCount)
    _selectedDraftIDs = State(initialValue: Set(eligible.map(\.id)))
  }

  private var queue: AIBatchMaintenanceQueue? { maintenance.queue(for: siteProfileID) }
  private var supportsOnDeviceBackend: Bool {
    store.ai.appleFoundationModelAvailability.isAvailable && operation.supportsAppleFoundationModels
  }
  private var effectiveExecutionBackend: AIBatchMaintenanceExecutionBackend {
    supportsOnDeviceBackend ? executionBackend : .configuredProvider
  }
  private var isOnDeviceMode: Bool {
    effectiveExecutionBackend == .appleFoundationModels
  }
  private var activeBodyCharacterLimit: Int {
    isOnDeviceMode
      ? WorkbenchAIStore.appleFoundationMaximumBodyCharacters
      : AIBatchMaintenanceService.maximumBodyCharacters
  }
  private var siteDrafts: [ArticleDraft] {
    store.drafts.filter {
      $0.belongs(toSiteProfileID: siteProfileID) && (isOnDeviceMode || !$0.isPrivate)
        && !$0.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }
  private var selectedDrafts: [ArticleDraft] {
    siteDrafts.filter { selectedDraftIDs.contains($0.id) }
  }
  private var filteredSiteDrafts: [ArticleDraft] {
    let query = draftSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return siteDrafts }
    return siteDrafts.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }
  private var hasExistingQueue: Bool { queue != nil }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          configuration
          selection
          if let message = maintenance.message {
            Text(message).font(.workbenchBody).foregroundStyle(.workbenchSecondary)
              .frame(maxWidth: .infinity, alignment: .leading).padding(WorkbenchSpacing.card)
              .background(
                WorkbenchBackgroundStyle.control,
                in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
          }
          queueSummary
          results
        }
        .padding(WorkbenchSpacing.page)
      }
      .navigationTitle("AI 批量维护")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { close() }
            .accessibilityIdentifier("ai-batch-maintenance-close")
        }
      }
    }
    .frame(minWidth: 760, idealWidth: 880, minHeight: 600, idealHeight: 760)
    .onExitCommand { close() }
    .alert("已有批量队列", isPresented: $showingResetConfirmation) {
      Button("取消", role: .cancel) {}
      Button("创建并重置", role: .destructive) { createQueue() }
    } message: {
      Text("重置会丢弃当前队列中的预览结果。")
    }
    .onChange(of: operation) { _, newValue in
      if !newValue.supportsAppleFoundationModels {
        executionBackend = .configuredProvider
      }
    }
    .onChange(of: executionBackend) { _, _ in
      let validIDs = Set(siteDrafts.map(\.id))
      selectedDraftIDs = selectedDraftIDs.intersection(validIDs)
    }
    .onDisappear { maintenance.pause(siteProfileID: siteProfileID) }
    .accessibilityIdentifier("ai-batch-maintenance-panel")
  }

  private var configuration: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("维护项目").font(.workbenchHeadline)
      Picker("维护项目", selection: $operation) {
        ForEach(AIBatchMaintenanceOperation.allCases) { item in
          Text(item.title).tag(item)
        }
      }
      .pickerStyle(.segmented)
      if supportsOnDeviceBackend {
        Picker("运行模型", selection: $executionBackend) {
          ForEach(AIBatchMaintenanceExecutionBackend.allCases) { backend in
            Text(backend.title).tag(backend)
          }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("ai-batch-maintenance-backend-picker")
      }
      if isOnDeviceMode {
        Text("当前模型：Apple 本机基础模型（离线、零 API 费用，支持私密文章） · 每篇文章生成一次建议 · 正文输入上限 8,000 字符")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        Text(
          "当前模型：\(store.aiProviderConfig(for: currentProfile).normalizedModel) · 每篇文章生成一次建议；重试会再次请求 · 正文输入上限 48,000 字符"
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private var selection: some View {
    GroupBox("选择文章") {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          if isOnDeviceMode {
            Text(
              "显示当前站点全部文章（含私密文章） · 已选 \(selectedDraftIDs.count) / 最多 300 篇"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          } else {
            Text(
              "仅显示当前站点的非私密文章 · 已选 \(selectedDraftIDs.count) / 最多 300 篇"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          }
          Spacer()
          if supportsMissingMetadataSelection {
            Button("仅选空缺项") {
              let missingIDs =
                siteDrafts
                .filter(isMissingTargetMetadata)
                .prefix(AIBatchMaintenanceQueue.maximumItemCount)
                .map(\.id)
              selectedDraftIDs = Set(missingIDs)
            }
            .help("自动选择缺少目标摘要或标签的文章")
            .accessibilityIdentifier("ai-batch-maintenance-select-missing")
          }
          Button("全选") {
            selectedDraftIDs = Set(
              siteDrafts.prefix(AIBatchMaintenanceQueue.maximumItemCount).map(\.id))
          }
          Button("清空") { selectedDraftIDs.removeAll() }
        }
        HStack(spacing: WorkbenchSpacing.control) {
          TextField("搜索文章标题", text: $draftSearch)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("搜索可维护文章标题")
            .accessibilityIdentifier("ai-batch-maintenance-draft-search")
          if !draftSearch.isEmpty {
            Button {
              draftSearch = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空搜索词")
          }
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(filteredSiteDrafts) { draft in
              Toggle(
                isOn: Binding(
                  get: { selectedDraftIDs.contains(draft.id) },
                  set: { checked in
                    if checked && selectedDraftIDs.count < AIBatchMaintenanceQueue.maximumItemCount
                    {
                      selectedDraftIDs.insert(draft.id)
                    }
                    if !checked { selectedDraftIDs.remove(draft.id) }
                  }
                )
              ) {
                Text(draft.title.nilIfEmpty ?? String(localized: "未命名文章"))
              }
              .toggleStyle(.checkbox)
            }
          }
        }
        .frame(maxHeight: 220)
        .scrollIndicators(.automatic)
        if siteDrafts.isEmpty {
          Text(
            isOnDeviceMode ? "当前站点没有可维护的文章。" : "当前站点没有可维护的非私密文章。"
          )
          .foregroundStyle(.workbenchSecondary)
        } else if filteredSiteDrafts.isEmpty {
          Text("没有匹配的可维护文章。").foregroundStyle(.workbenchSecondary)
        }
        if !selectedDrafts.isEmpty {
          batchEstimateCard
        }
        Button("创建批量队列") {
          if hasExistingQueue { showingResetConfirmation = true } else { createQueue() }
        }
        .workbenchProminentActionStyle()
        .disabled(
          selectedDrafts.isEmpty || selectedDrafts.count > AIBatchMaintenanceQueue.maximumItemCount
            || maintenance.runningSiteID != nil
        )
        .accessibilityIdentifier("ai-batch-maintenance-create")
      }
      .padding(WorkbenchSpacing.tight)
    }
  }

  @ViewBuilder private var queueSummary: some View {
    if let queue {
      GroupBox("队列") {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("\(queue.operation.title) · \(queue.displayModelName)")
            Spacer()
            Text("\(queue.processedCount)/\(queue.totalCount)")
              .monospacedDigit()
          }
          ProgressView(value: queue.progressFraction)
          HStack {
            Text(
              "待处理 \(queue.pendingCount) · 就绪 \(queue.readyCount) · 失败 \(queue.failedCount) · 已应用/跳过 \(queue.appliedCount + queue.skippedCount)"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            Spacer()
            let anotherSiteRunning =
              maintenance.runningSiteID != nil && maintenance.runningSiteID != siteProfileID
            if queue.runningCount > 0 {
              Button("暂停") { maintenance.pause(siteProfileID: siteProfileID) }
            } else if anotherSiteRunning {
              Text("其他站点正在处理").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
            } else {
              Button(queue.isPaused ? String(localized: "继续") : String(localized: "开始")) {
                maintenance.start(siteProfileID: siteProfileID)
              }
              .disabled(queue.pendingCount == 0 || maintenance.runningSiteID != nil)
            }
            if queue.failedCount > 0 {
              Button("重试失败") { maintenance.start(siteProfileID: siteProfileID, retryFailed: true) }
                .disabled(maintenance.runningSiteID != nil)
            }
            if queue.isPaused {
              Text(
                queue.runningCount > 0 && maintenance.runningSiteID == siteProfileID
                  ? "当前文章完成后暂停" : "已暂停"
              )
              .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
            }
          }
        }
        .padding(WorkbenchSpacing.tight)
      }
    }
  }

  private var supportsMissingMetadataSelection: Bool {
    operation == .summary || operation == .tags || operation == .metadata
  }

  private func isMissingTargetMetadata(_ draft: ArticleDraft) -> Bool {
    let missingSummary = draft.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let missingTags = draft.tags.isEmpty
    switch operation {
    case .summary:
      return missingSummary
    case .tags:
      return missingTags
    case .metadata:
      return missingSummary || missingTags
    case .terminologyReview, .internalLinksReview:
      return false
    }
  }

  @ViewBuilder private var results: some View {
    if let queue {
      let currentReadyItems = queue.items.filter {
        $0.status == .ready && maintenance.isCurrent(item: $0, siteProfileID: siteProfileID)
      }
      let filteredItems = queue.items.filter { resultFilter.matches($0.status) }
      let readyCountText = currentReadyItems.count.formatted()
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: WorkbenchSpacing.control) {
          Text("结果").font(.workbenchHeadline)

          Picker("结果筛选", selection: $resultFilter) {
            ForEach(QueueResultFilter.allCases) { filter in
              Text(filter.title).tag(filter)
            }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .frame(maxWidth: 260)
          .accessibilityLabel("结果筛选")
          .accessibilityIdentifier("ai-batch-maintenance-result-filter")

          Spacer()

          if !currentReadyItems.isEmpty {
            let isReviewOnly =
              queue.operation == .terminologyReview || queue.operation == .internalLinksReview
            Button(
              isReviewOnly
                ? String(localized: "全部标记已审阅（\(readyCountText)）")
                : String(localized: "应用全部就绪项（\(readyCountText)）")
            ) {
              for item in currentReadyItems {
                if isReviewOnly {
                  maintenance.markReviewed(itemID: item.id, siteProfileID: siteProfileID)
                } else {
                  _ = maintenance.apply(itemID: item.id, siteProfileID: siteProfileID)
                }
              }
            }
            .workbenchProminentActionStyle()
            .controlSize(.small)
            .disabled(maintenance.runningSiteID != nil)
            .accessibilityIdentifier("ai-batch-maintenance-apply-all-ready")
          }
        }

        if filteredItems.isEmpty {
          Text("当前筛选条件下没有结果记录。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        } else {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(filteredItems) { item in
              itemRow(item, operation: queue.operation)
            }
          }
        }
      }
    }
  }

  private func itemRow(_ item: AIBatchMaintenanceItem, operation: AIBatchMaintenanceOperation)
    -> some View
  {
    let current = store.drafts.first { $0.id == item.draftID }
    return VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(item.draftTitle.nilIfEmpty ?? String(localized: "未命名文章")).font(
          .workbenchMetadata.weight(.semibold))
        if let modelName = item.modelName ?? queue?.modelName {
          Text(modelName).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        }
        Spacer()
        Text(statusTitle(item.status)).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        if item.status == .ready {
          let current = maintenance.isCurrent(item: item, siteProfileID: siteProfileID)
          if operation == .terminologyReview || operation == .internalLinksReview {
            if current {
              Button("标记已审阅") {
                maintenance.markReviewed(itemID: item.id, siteProfileID: siteProfileID)
              }
            }
          } else {
            Button("应用") { _ = maintenance.apply(itemID: item.id, siteProfileID: siteProfileID) }
              .disabled(!current || maintenance.runningSiteID != nil)
          }
          if !current {
            Button("丢弃陈旧结果") {
              _ = maintenance.discardStaleResult(itemID: item.id, siteProfileID: siteProfileID)
            }
            .disabled(maintenance.runningSiteID != nil)
          }
        }
        if item.status != .running && item.status != .applied {
          Button("重新生成") {
            _ = maintenance.regenerate(itemID: item.id, siteProfileID: siteProfileID)
          }
          .disabled(maintenance.runningSiteID != nil)
        }
        if [.pending, .ready, .failed].contains(item.status) {
          Button("跳过") {
            _ = maintenance.skip(itemID: item.id, siteProfileID: siteProfileID)
          }
          .disabled(maintenance.runningSiteID != nil)
        }
        if item.status == .ready && !maintenance.isCurrent(item: item, siteProfileID: siteProfileID)
        {
          Text("文章已变化，请重新创建预览").font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.risk)
        }
      }
      if let error = item.errorMessage {
        Text(error).font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.risk)
      }
      if let result = item.resultText {
        DisclosureGroup("展开结果预览") {
          resultPreview(
            result: result, operation: operation, current: item.status == .failed ? nil : current
          )
        }
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
  }

  @ViewBuilder private func resultPreview(
    result: String, operation: AIBatchMaintenanceOperation, current: ArticleDraft?
  ) -> some View {
    if operation != .terminologyReview && operation != .internalLinksReview, let current {
      let parsed = AIBatchMaintenanceService().suggestion(operation: operation, text: result)
      VStack(alignment: .leading, spacing: 4) {
        if operation == .summary || operation == .metadata {
          Text("当前摘要：\(current.summary.nilIfEmpty ?? "（空）")")
          Text("建议摘要：\(parsed?.summary ?? "（未识别）")")
        }
        if operation == .tags || operation == .metadata {
          Text("当前标签：\(current.tags.isEmpty ? "（空）" : current.tags.joined(separator: "、"))")
          Text(
            "建议标签：\(parsed?.tags.isEmpty == false ? parsed!.tags.joined(separator: "、") : "（未识别）")")
        }
        Text(result).font(.workbenchMetadata).textSelection(.enabled)
      }
    } else {
      Text(result).font(.workbenchMetadata).textSelection(.enabled)
    }
  }

  private var currentProfile: SiteProfile {
    store.profiles.first { $0.id == siteProfileID } ?? store.activeProfile
  }

  private var batchEstimateCard: some View {
    let profile = currentProfile
    let config = isOnDeviceMode ? nil : store.aiProviderConfig(for: profile)
    let modelID = config?.normalizedModel ?? WorkbenchAIStore.appleFoundationModelIdentifier
    let estimate = AIBatchMaintenanceCostEstimator().estimate(
      drafts: selectedDrafts,
      operation: operation,
      profile: profile,
      modelID: modelID,
      config: config,
      relatedDraftCount: siteDrafts.count,
      maximumBodyCharacters: activeBodyCharacterLimit
    )
    return VStack(alignment: .leading, spacing: 4) {
      Text(
        String(
          format: String(localized: "运行前估算：%lld 篇 · 输入约 %@ tokens · 预计总计 %@–%@ tokens"),
          Int64(estimate.articleCount),
          estimate.estimatedInputTokens.formatted(),
          estimate.estimatedTotalTokensLow.formatted(),
          estimate.estimatedTotalTokensHigh.formatted()
        )
      )
      .font(.workbenchMetadata.weight(.medium))
      .monospacedDigit()

      if let low = estimate.estimatedCostUSDLow, let high = estimate.estimatedCostUSDHigh {
        Text(
          String(
            format: String(localized: "参考费用区间：$%.4f – $%.4f USD（本地估算，实际以服务商账单为准）"),
            low,
            high
          )
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .monospacedDigit()
      } else {
        Text(String(localized: "当前模型暂无内置公开单价，仅展示 Token 规模估算。"))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      if estimate.truncatedArticleCount > 0 {
        Text(
          String(
            format: String(localized: "其中 %lld 篇文章超过 %@ 字符上限，发送时将自动截断正文。"),
            Int64(estimate.truncatedArticleCount),
            activeBodyCharacterLimit.formatted()
          )
        )
        .font(.workbenchMetadata)
        .foregroundStyle(WorkbenchTheme.warning)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(WorkbenchSpacing.tight)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityIdentifier("ai-batch-maintenance-estimate")
  }

  private func createQueue() {
    _ = maintenance.create(
      draftIDs: selectedDraftIDs,
      operation: operation,
      siteProfileID: siteProfileID,
      executionBackend: effectiveExecutionBackend
    )
  }

  private func close() {
    pauseAndDismiss()
  }

  private func pauseAndDismiss() {
    maintenance.pause(siteProfileID: siteProfileID)
    dismiss()
  }

  private func statusTitle(_ status: AIBatchMaintenanceItemStatus) -> String {
    switch status {
    case .pending: return String(localized: "待处理")
    case .running: return String(localized: "处理中")
    case .ready: return String(localized: "待审核")
    case .failed: return String(localized: "失败")
    case .applied: return String(localized: "已应用/已审阅")
    case .skipped: return String(localized: "已跳过")
    }
  }
}
