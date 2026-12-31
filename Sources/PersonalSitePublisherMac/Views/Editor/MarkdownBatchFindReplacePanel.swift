import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

struct MarkdownBatchFindReplacePanel: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var publishing: WorkbenchPublishingFeatureFacade

  @ObservedObject private var settings: WorkbenchSettingsFeatureFacade
  let store: WorkbenchStore
  let siteProfileID: UUID?

  @State private var query = ""
  @State private var replacement = ""
  @State private var isCaseSensitive = false
  @State private var isWholeWord = false
  @State private var usesRegularExpression = false
  @State private var previewScope: MarkdownBatchReplaceScope?
  @State private var plan: MarkdownBatchReplacePlan?
  @State private var selectedDocumentIDs: Set<UUID> = []
  @State private var appliedPlan: MarkdownBatchReplacePlan?
  @State private var message = ""
  @State private var isFailure = false
  @State private var planningTask: Task<Void, Never>?
  @State private var planningRequestID = UUID()
  @State private var isPlanning = false
  @State private var previewFilterText = ""
  @State private var applicableOnly = false
  @FocusState private var isQueryFocused: Bool

  private var regexErrorMessage: String? {
    MarkdownBatchReplaceHelper.regexValidationMessage(
      query: query,
      usesRegularExpression: usesRegularExpression
    )
  }

  private let planningService = MarkdownBatchFindReplacePlanningService()
  init(store: WorkbenchStore, siteProfileID: UUID?) {
    self.store = store
    self.siteProfileID = siteProfileID
    _publishing = ObservedObject(wrappedValue: store.publishing)
    _settings = ObservedObject(wrappedValue: store.settings)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        controls
        Divider()
        previewContent
        Divider()
        actionBar
      }
      .navigationTitle("跨文章批量查找替换")
    }
    .frame(minWidth: 760, idealWidth: 880, minHeight: 560, idealHeight: 680)
    .onAppear {
      isQueryFocused = true
    }
    .onDisappear {
      cancelPlanning(showsMessage: false)
    }
    .onChange(of: currentScope) { _, _ in invalidateScope() }
    .onChange(of: query) { _, _ in markPreviewStale() }
    .onChange(of: replacement) { _, _ in markPreviewStale() }
    .onChange(of: isCaseSensitive) { _, _ in markPreviewStale() }
    .onChange(of: isWholeWord) { _, _ in markPreviewStale() }
    .onChange(of: usesRegularExpression) { _, _ in markPreviewStale() }
    .onExitCommand {
      dismiss()
    }
    .accessibilityIdentifier("markdown-batch-find-replace-panel")
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        TextField("查找正文", text: $query)
          .textFieldStyle(.roundedBorder)
          .focused($isQueryFocused)
          .accessibilityLabel("查找正文")
          .accessibilityIdentifier("markdown-batch-find-query")
          .disabled(isBusy)
        Button {
          let currentQuery = query
          query = replacement
          replacement = currentQuery
        } label: {
          Image(systemName: "arrow.left.arrow.right")
        }
        .buttonStyle(.borderless)
        .disabled(isBusy || (query.isEmpty && replacement.isEmpty))
        .help("互换查找与替换内容")
        .accessibilityLabel("互换查找与替换内容")
        .accessibilityIdentifier("markdown-batch-swap-fields")

        TextField("替换为", text: $replacement)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("替换正文")
          .accessibilityIdentifier("markdown-batch-replacement")
          .disabled(isBusy)
        if isPlanning {
          Button("取消计算") {
            cancelPlanning(showsMessage: true)
          }
          .accessibilityIdentifier("markdown-batch-cancel-planning-button")
        } else {
          Button("生成预览") { generatePreview() }
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(query.isEmpty || regexErrorMessage != nil)
            .accessibilityIdentifier("markdown-batch-preview-button")
        }
      }

      if let regexErrorMessage {
        Label(regexErrorMessage, systemImage: "exclamationmark.triangle")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.risk)
          .accessibilityIdentifier("markdown-batch-regex-error")
      }

      HStack(spacing: 14) {
        Toggle("区分大小写", isOn: $isCaseSensitive)
        Toggle("全词匹配", isOn: $isWholeWord)
        Toggle("正则表达式", isOn: $usesRegularExpression)
          .disabled(isBusy)

        Spacer()
        Label(
          siteProfileID == nil ? "全部站点" : "当前站点",
          systemImage: siteProfileID == nil ? "rectangle.3.group" : "doc.text"
        )
        .foregroundStyle(.workbenchSecondary)
      }
      .toggleStyle(.checkbox)
      .font(.workbenchMetadata)
      .disabled(isBusy)

      if !message.isEmpty, previewScope == nil || previewScope == currentScope {
        if isBusy {
          Label(message, systemImage: "hourglass")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .accessibilityIdentifier("markdown-batch-status")
        } else {
          Label(
            message,
            systemImage: isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
          )
          .font(.workbenchMetadata)
          .foregroundStyle(isFailure ? WorkbenchTheme.warning : WorkbenchTheme.success)
          .accessibilityIdentifier("markdown-batch-status")
        }
      }
    }
    .padding(WorkbenchSpacing.content)
  }

  @ViewBuilder
  private var previewContent: some View {
    if let plan, previewScope == currentScope {
      if plan.previews.isEmpty {
        EmptyStateView(
          title: "没有可检查的文章", message: "当前范围内没有站点文章。",
          systemImage: "doc.text.magnifyingglass", density: .compactPane)
      } else {
        let selection = visibleSelection
        VStack(spacing: 0) {
          if plan.previews.count > 2 {
            HStack(spacing: WorkbenchSpacing.control) {
              TextField("筛选预览文章标题", text: $previewFilterText)
                .textFieldStyle(.roundedBorder)
                .font(.workbenchMetadata)
                .accessibilityLabel("筛选预览文章标题")
                .accessibilityIdentifier("markdown-batch-preview-filter")
              Toggle("仅看可替换", isOn: $applicableOnly)
                .toggleStyle(.checkbox)
                .font(.workbenchMetadata)
                .accessibilityIdentifier("markdown-batch-applicable-only")
            }
            .padding(.horizontal, WorkbenchSpacing.content)
            .padding(.vertical, WorkbenchSpacing.icon)
          }

          List {
            Section {
              ForEach(selection.previews, id: \.documentID) { preview in
                previewRow(preview)
              }
            } header: {
              HStack {
                Text("\(plan.applicablePreviews.count) 篇可替换，共 \(plan.totalMatchCount) 处")
                Spacer()
                Button(selection.allSelected ? "取消全选" : "选择全部") {
                  selectedDocumentIDs = selection.togglingAll(in: selectedDocumentIDs)
                }
                .buttonStyle(.borderless)
                .disabled(selection.applicableIDs.isEmpty)
              }
            }
          }
          .listStyle(.inset)
        }
        .disabled(isBusy)
      }
    } else {
      EmptyStateView(
        title: "先生成替换预览", message: "正文不会立即修改。预览会记录每篇文章的内容快照，执行前再次检查冲突。",
        systemImage: "doc.text.magnifyingglass", density: .compactPane)
    }
  }

  private func previewRow(_ preview: MarkdownBatchReplacePreview) -> some View {
    let presentation = MarkdownBatchReplacePreviewPresentation(preview: preview)
    return HStack(alignment: .top, spacing: 10) {
      Toggle(
        "",
        isOn: Binding(
          get: { selectedDocumentIDs.contains(preview.documentID) },
          set: { isSelected in
            if isSelected {
              selectedDocumentIDs.insert(preview.documentID)
            } else {
              selectedDocumentIDs.remove(preview.documentID)
            }
          }
        )
      )
      .labelsHidden()
      .toggleStyle(.checkbox)
      .disabled(!preview.canApply)
      .accessibilityLabel("选择\(preview.title)")

      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text(preview.title.nilIfEmpty ?? String(localized: "未命名文章"))
            .fontWeight(.semibold)
          Spacer()
          Text(presentation.statusText)
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(
              preview.canApply ? WorkbenchTheme.success : WorkbenchTheme.secondaryText
            )
        }

        if let sourceExcerpt = presentation.sourceExcerpt {
          Text(sourceExcerpt)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(2)
        }
        if preview.canApply {
          Label(
            replacement.isEmpty ? "匹配内容将被删除" : "替换为：\(replacement)",
            systemImage: "arrow.turn.down.right"
          )
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
        }
      }
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("markdown-batch-preview-\(preview.documentID.uuidString)")
  }

  private var actionBar: some View {
    HStack {
      Button("关闭") { dismiss() }
        .keyboardShortcut(.cancelAction)

      if appliedPlan != nil, previewScope == currentScope {
        Button {
          rollbackLastApplication()
        } label: {
          Label("回滚上次替换", systemImage: "arrow.uturn.backward")
        }
        .disabled(isBusy)
        .accessibilityIdentifier("markdown-batch-rollback-button")
      }

      Spacer()

      let count = visibleSelection.selected.count
      if count < selectedDocumentIDs.count {
        Text("仅应用筛选结果中的勾选项")
          .font(.workbenchMetadata)
      }
      Text("已选择 \(count) 篇")
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)

      Button {
        applySelected()
      } label: {
        Label("应用所选替换", systemImage: "checkmark.circle.fill")
      }
      .workbenchProminentActionStyle()
      .disabled(count == 0 || previewScope != currentScope)
      .disabled(isBusy)
      .accessibilityIdentifier("markdown-batch-apply-button")
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.card)
  }

  private var options: MarkdownFindOptions {
    MarkdownFindOptions(
      caseSensitive: isCaseSensitive,
      wholeWord: isWholeWord,
      usesRegularExpression: usesRegularExpression
    )
  }

  private var currentScope: MarkdownBatchReplaceScope {
    MarkdownBatchReplaceScope(
      drafts: publishing.drafts, siteProfileID: siteProfileID,
      masksPrivateContent: store.privacySettings.masksPrivateContent)
  }

  private var visibleSelection: MarkdownBatchVisibleSelection {
    MarkdownBatchVisibleSelection(
      plan: plan, searchText: previewFilterText, applicableOnly: applicableOnly,
      selectedIDs: selectedDocumentIDs)
  }

  private func invalidateScope() {
    guard previewScope != nil else { return }
    cancelPlanning(showsMessage: false)
    previewScope = nil
    plan = nil
    appliedPlan = nil
    selectedDocumentIDs = []
    message = String(localized: "文章范围或隐私设置已变化，请重新生成预览。")
    isFailure = true
  }

  private var isBusy: Bool {
    isPlanning
  }

  private func markPreviewStale() {
    let hadPreview = plan != nil
    if isPlanning {
      cancelPlanning(showsMessage: false)
    }
    guard hadPreview else { return }
    plan = nil
    selectedDocumentIDs = []
    message = "查找条件已变化，请重新生成预览。"
    isFailure = false
  }

  private func generatePreview(afterRollback: Bool = false) {
    let scope = currentScope
    if previewScope != scope { invalidateScope() }
    previewScope = scope
    let documents = scope.documents(in: store)
    let requestedQuery = query
    let requestedReplacement = replacement
    let requestedOptions = options
    let requestID = UUID()
    planningRequestID = requestID
    isPlanning = true
    message = String(localized: "正在后台计算替换预览…")
    isFailure = false
    planningTask = Task { @MainActor in
      do {
        let generated = try await MarkdownBatchReplaceHelper.planInBackground(
          documents: documents,
          query: requestedQuery,
          replacement: requestedReplacement,
          options: requestedOptions
        )
        guard !Task.isCancelled, planningRequestID == requestID else { return }
        guard scope == currentScope else {
          invalidateScope()
          return
        }
        planningTask = nil
        isPlanning = false
        previewFilterText = ""
        applicableOnly = false
        plan = generated
        selectedDocumentIDs = Set(generated.applicablePreviews.map(\.documentID))
        message =
          generated.applicablePreviews.isEmpty
          ? String(localized: "没有找到可替换的正文内容。")
          : String(localized: "预览已生成；应用时会再次校验文章快照。")
        if afterRollback { message = String(localized: "上次批量替换已安全回滚，并已重新生成预览。") }
        isFailure = false
      } catch is CancellationError {
        guard planningRequestID == requestID else { return }
        planningTask = nil
        isPlanning = false
        message = String(localized: "预览计算已取消。")
        isFailure = false
      } catch {
        guard planningRequestID == requestID else { return }
        planningTask = nil
        isPlanning = false
        plan = nil
        selectedDocumentIDs = []
        message = String(localized: "无法生成预览：\(error.localizedDescription)")
        isFailure = true
      }
    }
  }

  private func cancelPlanning(showsMessage: Bool) {
    guard isPlanning else { return }
    planningRequestID = UUID()
    planningTask?.cancel()
    planningTask = nil
    isPlanning = false
    if showsMessage {
      message = String(localized: "预览或复验计算已取消。")
      isFailure = false
    }
  }

  private func applySelected() {
    guard !isBusy, let previewPlan = plan, let scope = previewScope, scope == currentScope else {
      return
    }
    let selectedPreviews = visibleSelection.selected
    guard !selectedPreviews.isEmpty else { return }

    let selectedIDs = Set(selectedPreviews.map(\.documentID))
    let selectedDocuments = scope.documents(in: store, selecting: selectedIDs)
    let requestID = UUID()
    planningRequestID = requestID
    isPlanning = true
    message = String(localized: "正在后台复验所选文章…")
    isFailure = false
    planningTask = Task { @MainActor in
      do {
        let revalidated = try await MarkdownBatchReplaceHelper.planInBackground(
          documents: selectedDocuments,
          query: previewPlan.query,
          replacement: previewPlan.replacement,
          options: previewPlan.options,
          expectedOriginals: selectedPreviews.map(\.originalSnapshot)
        )
        guard !Task.isCancelled, planningRequestID == requestID else { return }
        guard scope == currentScope else {
          invalidateScope()
          return
        }
        planningTask = nil
        isPlanning = false
        guard
          revalidated.previews.count == selectedPreviews.count,
          !revalidated.hasConflicts,
          revalidated.applicablePreviews.count == selectedPreviews.count
        else {
          plan = revalidated
          selectedDocumentIDs = Set(revalidated.applicablePreviews.map(\.documentID))
          message = String(
            localized: "文章在预览后发生变化，整批替换已停止；请检查冲突并重新预览。"
          )
          isFailure = true
          return
        }

        guard scope == previewScope, scope == currentScope else {
          invalidateScope()
          return
        }
        let result = MarkdownBatchBodyTransaction.perform(
          revalidated.applicablePreviews.map {
            .init(
              id: $0.documentID, title: $0.title, before: $0.originalSnapshot.markdown,
              after: $0.proposedMarkdown)
          }, in: store, scope: scope)
        guard result.completed else {
          let restored = result.states.contains(.restored) && !result.states.contains(.needsReview)
          let detail = String(localized: "写入期间检测到版本变化，已撤销本次已写入的内容。")
          message = restored ? detail + "\n" + result.report : result.report
          isFailure = true
          return
        }

        appliedPlan = revalidated
        selectedDocumentIDs = []
        message = String(
          localized:
            "已替换 \(revalidated.applicablePreviews.count) 篇文章、\(revalidated.totalMatchCount) 处；可用“回滚上次替换”恢复。"
        )
        isFailure = false
      } catch is CancellationError {
        guard planningRequestID == requestID else { return }
        planningTask = nil
        isPlanning = false
        message = String(localized: "替换复验已取消，正文没有修改。")
        isFailure = false
      } catch {
        guard planningRequestID == requestID else { return }
        planningTask = nil
        isPlanning = false
        message = String(localized: "替换失败：\(error.localizedDescription)")
        isFailure = true
      }
    }
  }

  @MainActor
  private func rollbackLastApplication() {
    guard !isBusy, let appliedPlan, let scope = previewScope, scope == currentScope else { return }
    let appliedIDs = Set(appliedPlan.applicablePreviews.map(\.documentID))
    let rollback = planningService.rollbackPlan(
      currentDocuments: scope.documents(in: store, selecting: appliedIDs),
      appliedPlan: appliedPlan
    )
    guard !rollback.hasConflicts else {
      let conflicts = rollback.previews.compactMap { preview -> String? in
        if case .conflict = preview.status { return preview.title }
        return nil
      }
      message =
        String(localized: "文章在替换后又被编辑，未执行回滚，请检查版本历史。") + "\n" + conflicts.joined(separator: "\n")
      isFailure = true
      return
    }
    let result = MarkdownBatchBodyTransaction.perform(
      rollback.applicablePreviews.map {
        .init(
          id: $0.documentID, title: $0.title, before: $0.currentMarkdown ?? "",
          after: $0.restoredMarkdown)
      }, in: store, scope: scope)
    guard result.completed else {
      message = result.report
      isFailure = true
      return
    }
    self.appliedPlan = nil
    generatePreview(afterRollback: true)
  }
}
