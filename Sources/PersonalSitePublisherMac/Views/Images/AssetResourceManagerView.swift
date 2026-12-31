import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct AssetResourceManagerView: View {
  let store: WorkbenchStore
  private let serviceFactory: @Sendable () -> AssetResourceManagerService
  @ObservedObject private var imageWorkbench: WorkbenchImageWorkbenchFeatureFacade
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction

  @State private var report: AssetResourceScanReport?
  @State private var errorMessage: String?
  @State private var isLoading = false
  @State private var filter: AssetResourceManagerFilter = .all
  @State private var searchText = ""
  @State private var selectedOrphanPaths = Set<String>()
  @State private var selectedCompressionPaths = Set<String>()
  @State private var hasInitializedOrphanSelection = false
  @State private var hasInitializedCompressionSelection = false
  @State private var pendingAction: AssetResourceManagerPendingAction?
  @State private var cleanupReview: AssetCleanupReview?
  @State private var cleanupReviewMessage: String?
  @State private var compressionAchievement: ImageCompressionAchievement?
  @State private var repairReplacementPathByReferenceID: [String: String] = [:]
  @State private var repairPreviews: [AssetReferenceRepairPreview] = []
  @State private var selectedRepairPreviewIDs = Set<UUID>()
  @State private var repairMessage: String?
  @State private var repairRecoveryDraftID: UUID?
  @State private var activeScanID: UUID?

  init(
    store: WorkbenchStore,
    serviceFactory: @escaping @Sendable () -> AssetResourceManagerService = { .init() }
  ) {
    self.store = store
    self.serviceFactory = serviceFactory
    _imageWorkbench = ObservedObject(wrappedValue: store.imageWorkbench)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      header

      if let achievement = compressionAchievement {
        ImageCompressionAchievementCard(
          achievement: achievement,
          onDismiss: { compressionAchievement = nil }
        )
      }

      if let cleanupReviewMessage {
        WorkbenchStateView(
          presentation: WorkbenchStatePresentation(kind: .failure(reason: cleanupReviewMessage)),
          density: .inline
        )
      }

      if let resourceOperationStatePresentation {
        WorkbenchStateView(
          presentation: resourceOperationStatePresentation,
          density: .inline
        )
      }

      if store.activeProfile.localRepositoryRootPath.trimmedForPublishing.isEmpty {
        emptyRepositoryState
      } else if isLoading, report == nil {
        loadingState
      } else if let report {
        reportContent(report)
      } else if let errorMessage {
        failureState(errorMessage)
      } else {
        loadingState
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("资源管理大总管")
    .accessibilityIdentifier("asset-resource-manager")
    .task(id: scanInput) {
      await refresh()
    }
    .onChange(of: store.activeProfile.id) { _, _ in
      report = nil
      selectedOrphanPaths.removeAll()
      selectedCompressionPaths.removeAll()
      hasInitializedOrphanSelection = false
      hasInitializedCompressionSelection = false
      compressionAchievement = nil
      repairReplacementPathByReferenceID = [:]
      repairPreviews = []
      selectedRepairPreviewIDs = []
      repairMessage = nil
      repairRecoveryDraftID = nil
      pendingAction = nil
      cleanupReview = nil
      cleanupReviewMessage = nil
    }
    .sheet(item: $cleanupReview) { review in
      AssetCleanupConfirmationSheet(
        items: review.items,
        onConfirm: {
          cleanupReview = nil
          runCleanup(review)
        },
        onCancel: { cleanupReview = nil }
      )
    }
    .confirmationDialog(
      "确认开始图片瘦身？",
      isPresented: pendingActionBinding,
      titleVisibility: .visible
    ) {
      Button("开始瘦身", action: runCompression)
      Button("取消", role: .cancel) { pendingAction = nil }
    } message: {
      Text("将尝试压缩 \(selectedCompressionPaths.count) 张图片。只有生成结果更小、且原文件自扫描后未变化时才会原位替换。")
    }
  }

  private var header: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 14) {
        headerIntroduction
        Spacer(minLength: 10)
        headerActions
      }
      VStack(alignment: .leading, spacing: 12) {
        headerIntroduction
        headerActions
      }
    }
  }

  private var headerIntroduction: some View {
    VStack(alignment: .leading, spacing: 5) {
      Label("资源管理大总管", systemImage: "archivebox")
        .font(.workbenchPageTitle)
      Text("扫描 Markdown 和常见站点文件中的静态引用，找出待确认资源、失效路径和可瘦身图片。")
        .font(.workbenchPageSubtitle)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var headerActions: some View {
    HStack(spacing: 8) {
      Button {
        openAssetDirectory()
      } label: {
        Label("打开资源目录", systemImage: "folder")
      }
      .buttonStyle(.bordered)
      .disabled(report == nil)
      .accessibilityIdentifier("asset-manager-open-folder")

      Button {
        Task { await refresh() }
      } label: {
        Label("重新扫描", systemImage: "arrow.clockwise")
      }
      .workbenchProminentActionStyle()
      .disabled(isLoading)
      .accessibilityLabel("重新扫描资源和站点引用")
      .accessibilityIdentifier("asset-manager-refresh")
    }
    .controlSize(.regular)
  }

  private func reportContent(_ report: AssetResourceScanReport) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      summary(report)

      if !report.isComplete {
        Label {
          Text(scanWarning(report))
        } icon: {
          Image(systemName: "exclamationmark.triangle")
        }
        .font(.workbenchSupporting)
        .foregroundStyle(WorkbenchTheme.warning)
        .fixedSize(horizontal: false, vertical: true)
      }

      controls(report)
      filteredContent(report)
    }
    .onAppear { normalizeSelections(report) }
    .onChange(of: report.revisionID) { _, _ in normalizeSelections(report) }
  }

  private func summary(_ report: AssetResourceScanReport) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          Text("当前站点资源")
            .font(.workbenchHeadline)
          Text(report.assetRootPath)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .workbenchTruncatedIdentity(report.assetRootPath, lineLimit: 2)
        }
        Spacer()
        Text(ByteCountFormatter.string(fromByteCount: report.totalByteSize, countStyle: .file))
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }

      LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 10)], spacing: 10) {
        metricFilterButton(
          target: .all,
          title: String(localized: "资源总数"),
          value: "\(report.assets.count)",
          systemImage: "photo.stack"
        )
        metricFilterButton(
          target: .orphaned,
          title: String(localized: "待确认资源"),
          value: "\(report.orphanedAssets.count)",
          systemImage: "questionmark.folder"
        )
        metricFilterButton(
          target: .broken,
          title: String(localized: "失效引用"),
          value: "\(report.brokenReferences.count)",
          systemImage: "link.badge.plus"
        )
        metricFilterButton(
          target: .compressible,
          title: String(localized: "可瘦身图片"),
          value: "\(report.compressionCandidates.count)",
          systemImage: "arrow.down.right.and.arrow.up.left"
        )
      }

      Text(
        "已扫描 \(report.scannedMarkdownFileCount) 个 Markdown 文件和 \(report.scannedSupplementalFileCount ?? 0) 个站点辅助文件。"
      )
      .font(.workbenchSupporting)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("资源扫描摘要")
    .accessibilityIdentifier("asset-manager-summary")
  }

  private func metricFilterButton(
    target: AssetResourceManagerFilter,
    title: String,
    value: String,
    systemImage: String
  ) -> some View {
    Button {
      filter = target
    } label: {
      MetricTile(title: title, value: value, systemImage: systemImage)
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.card))
    .accessibilityIdentifier("asset-manager-tile-\(target.rawValue)")
  }

  private func controls(_ report: AssetResourceScanReport) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          filterPicker
          Spacer(minLength: 0)
          actionButtons(report)
        }
        VStack(alignment: .leading, spacing: 10) {
          filterPicker
          actionButtons(report)
        }
      }

      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
        TextField("搜索文件名或资源路径", text: $searchText)
          .textFieldStyle(.plain)
          .accessibilityLabel("搜索文件名或资源路径")
          .accessibilityIdentifier("asset-manager-search")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("清空搜索词")
          .accessibilityIdentifier("asset-manager-search-clear")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.icon)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
  }

  private func matchingAssets(_ items: [AssetResourceItem]) -> [AssetResourceItem] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return items }
    return items.filter { item in
      item.filename.localizedCaseInsensitiveContains(query)
        || item.repositoryPath.localizedCaseInsensitiveContains(query)
    }
  }

  private func matchingBrokenReferences(
    _ references: [AssetResourceBrokenReference]
  ) -> [AssetResourceBrokenReference] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return references }
    return references.filter { reference in
      reference.rawPath.localizedCaseInsensitiveContains(query)
        || reference.sourceMarkdownPath.localizedCaseInsensitiveContains(query)
    }
  }

  private var filterPicker: some View {
    Picker("资源范围", selection: $filter) {
      ForEach(AssetResourceManagerFilter.allCases) { option in
        Text(option.title).tag(option)
      }
    }
    .pickerStyle(.segmented)
    .frame(maxWidth: 430)
    .accessibilityIdentifier("asset-manager-filter")
  }

  private func actionButtons(_ report: AssetResourceScanReport) -> some View {
    HStack(spacing: 8) {
      Button {
        cleanupReviewMessage = nil
        cleanupReview = AssetCleanupReview(
          profile: store.activeProfile, report: report, scanInput: scanInput,
          items: report.orphanedAssets.filter { selectedOrphanPaths.contains($0.repositoryPath) }
        )
      } label: {
        Label("清理所选资源（\(selectedOrphanPaths.count)）", systemImage: "trash")
      }
      .buttonStyle(.bordered)
      .disabled(
        selectedOrphanPaths.isEmpty
          || report.orphanedAssets.isEmpty
          || !report.isComplete
          || isLoading
          || imageWorkbench.hasActiveAssetResourceOperation(for: store.activeProfile.id)
      )
      .accessibilityIdentifier("asset-manager-cleanup")

      Button {
        pendingAction = .compress
      } label: {
        Label(
          "图片瘦身（\(selectedCompressionPaths.count)）",
          systemImage: "arrow.down.right.and.arrow.up.left")
      }
      .workbenchProminentActionStyle()
      .disabled(
        selectedCompressionPaths.isEmpty
          || report.compressionCandidates.isEmpty
          || isLoading
          || imageWorkbench.hasActiveAssetResourceOperation(for: store.activeProfile.id)
      )
      .accessibilityIdentifier("asset-manager-compress")
    }
    .controlSize(.regular)
  }

  @ViewBuilder
  private func filteredContent(_ report: AssetResourceScanReport) -> some View {
    let visibleOrphans = matchingAssets(report.orphanedAssets)
    let visibleCompressible = matchingAssets(report.compressionCandidates)
    switch filter {
    case .all:
      assetSection(
        title: "未发现引用",
        detail: "扫描范围内未发现这些资源的静态引用，请确认后勾选清理。",
        items: visibleOrphans,
        selection: .orphaned,
        emptyTitle: "没有待确认资源",
        emptyMessage: "扫描结果中的资源均发现了静态引用。"
      )
      assetSection(
        title: "可瘦身图片",
        detail: "仅列出体积或尺寸较大的 JPEG、PNG、HEIC、TIFF；瘦身前会再次校验文件。",
        items: visibleCompressible,
        selection: .compressible,
        emptyTitle: "没有可瘦身图片",
        emptyMessage: "当前没有达到建议阈值且格式可安全处理的图片。"
      )
      brokenSection(report)
    case .orphaned:
      assetSection(
        title: "未发现引用",
        detail: "勾选需要清理的资源；确认后将移入 macOS 废纸篓。",
        items: visibleOrphans,
        selection: .orphaned,
        emptyTitle: "没有待确认资源",
        emptyMessage: "扫描结果中的资源均发现了引用；请留意扫描范围及完整性。"
      )
    case .compressible:
      assetSection(
        title: "可瘦身图片",
        detail: "原文件不会在扫描期间被覆盖；只有优化结果更小才会替换。",
        items: visibleCompressible,
        selection: .compressible,
        emptyTitle: "没有可瘦身图片",
        emptyMessage: "当前没有达到建议阈值且格式可安全处理的图片。"
      )
    case .broken:
      brokenSection(report)
    }
  }

  private func assetSection(
    title: LocalizedStringKey,
    detail: LocalizedStringKey,
    items: [AssetResourceItem],
    selection: AssetResourceSelection,
    emptyTitle: LocalizedStringKey,
    emptyMessage: LocalizedStringKey
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        HStack {
          Text(title)
            .font(.workbenchSectionTitle)
          Spacer()
          if !items.isEmpty {
            Button("全选") { selectAll(items, selection: selection) }
              .buttonStyle(.borderless)
            Button("清空") { clearAll(items, selection: selection) }
              .buttonStyle(.borderless)
          }
        }
        Text(detail)
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if items.isEmpty {
        EmptyStateView(
          title: emptyTitle,
          message: emptyMessage,
          systemImage: "checkmark.circle",
          density: .compactPane
        )
      } else {
        LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 { Divider() }
            Toggle(isOn: selectionBinding(for: item.repositoryPath, selection: selection)) {
              AssetResourceManagerRow(item: item)
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier(
              "asset-manager-item-\(AssetResourceIdentifier.token(for: item.repositoryPath))")
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
      }
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("asset-manager-section-\(selection.rawValue)")
  }

  @ViewBuilder
  private func brokenSection(_ report: AssetResourceScanReport) -> some View {
    let references = matchingBrokenReferences(report.brokenReferences)
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text("失效的本地相对路径")
          .font(.workbenchSectionTitle)
        Text("选择已导入文章中的断链来预览替换。其他文件可定位后编辑。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if references.isEmpty {
        EmptyStateView(
          title: "没有发现失效引用",
          message: "当前扫描到的本地图片和附件路径都能定位到资源目录中的文件。",
          systemImage: "link.circle",
          density: .compactPane
        )
      } else {
        LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          ForEach(Array(references.enumerated()), id: \.element.id) { index, reference in
            if index > 0 { Divider() }
            VStack(alignment: .leading, spacing: 3) {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                  .foregroundStyle(WorkbenchTheme.warning)
                  .accessibilityHidden(true)
                Text(reference.rawPath)
                  .font(.workbenchBody.weight(.medium))
                  .workbenchTruncatedIdentity(reference.rawPath, lineLimit: 2)
                Spacer()
                Text(reference.kind.workbenchLocalizedDisplayName)
                  .font(.workbenchMetadata)
                  .foregroundStyle(WorkbenchTheme.warning)
              }
              Text("\(reference.sourceMarkdownPath):\(reference.lineNumber) · \(reference.message)")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .workbenchTruncatedIdentity(
                  "\(reference.sourceMarkdownPath):\(reference.lineNumber) · \(reference.message)",
                  lineLimit: 2)
              AssetResourceReplacementPickerButton(
                selection: repairReplacementBinding(for: reference.id),
                candidatePaths: report.assets.map(\.repositoryPath)
              )
              HStack {
                Button("预览替换") {
                  prepareRepair(reference: reference, report: report)
                }
                .disabled(repairReplacementPathByReferenceID[reference.id]?.isEmpty != false)
                Button("定位文章") {
                  locateArticle(reference: reference, report: report)
                }
                Button("在 Finder 中显示") {
                  revealSourceFile(reference: reference, report: report)
                }
              }
            }
            .padding(.vertical, WorkbenchSpacing.tight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("失效本地资源引用")
            .accessibilityValue(
              "\(reference.sourceMarkdownPath) 第 \(reference.lineNumber) 行，\(reference.rawPath)，\(reference.message)"
            )
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("asset-manager-broken-reference-list")
      }
      if !repairPreviews.isEmpty {
        Divider()
        Text("替换预览")
          .font(.workbenchHeadline)
        ForEach(repairPreviews) { preview in
          Toggle(isOn: repairPreviewBinding(for: preview.id)) {
            VStack(alignment: .leading, spacing: 2) {
              Text("\(preview.sourcePath):\(preview.lineNumber)")
              Text("\(preview.oldPath) → \(preview.newPath)")
                .font(.workbenchMetadata.monospaced())
                .foregroundStyle(.workbenchSecondary)
            }
          }
        }
        Button("应用选中的替换（\(selectedRepairPreviewIDs.count)）") {
          applySelectedRepairs(report: report)
        }
        .workbenchProminentActionStyle()
        .disabled(selectedRepairPreviewIDs.isEmpty || isLoading)
      }
      if let repairMessage {
        Text(repairMessage)
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
      }
      if let repairRecoveryDraftID {
        Button("打开版本恢复") {
          openVersionHistory(for: repairRecoveryDraftID)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("asset-manager-open-repair-version-history")
      }
    }
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("asset-manager-broken-references")
  }

  private var loadingState: some View {
    WorkbenchStateView(
      presentation: WorkbenchStatePresentation(
        kind: .loading(detail: String(localized: "正在扫描资源和站点引用…"))
      )
    )
    .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
  }

  private var emptyRepositoryState: some View {
    WorkbenchStateView(
      presentation: WorkbenchStatePresentation(
        kind: .unavailable(
          reason: String(
            localized: "资源管理器需要读取本地仓库，才能扫描 static/images 或当前站点配置的资源目录。"
          )
        ),
        icon: "folder.badge.questionmark"
      )
    )
  }

  private func failureState(_ message: String) -> some View {
    WorkbenchStateView(
      presentation: WorkbenchStatePresentation(kind: .failure(reason: message)),
      actions: WorkbenchStateActions(
        primary: WorkbenchStateAction(
          title: "重新扫描",
          systemImage: "arrow.clockwise"
        ) {
          Task { await refresh() }
        }
      )
    )
    .frame(maxWidth: .infinity, minHeight: 180, alignment: .leading)
    .padding(WorkbenchSpacing.content)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
  }

  private var scanInput: AssetResourceScanInput {
    AssetResourceScanInput(
      profileID: store.activeProfile.id,
      repositoryRootPath: store.activeProfile.localRepositoryRootPath,
      assetRoot: store.activeProfile.assetRoot,
      contentRevision: store.imageWorkbenchInputRevision,
      resourceOperationCompletionRevision:
        imageWorkbench
        .assetResourceOperationCompletionRevision(for: store.activeProfile.id)
    )
  }

  private var pendingActionBinding: Binding<Bool> {
    Binding(
      get: { pendingAction != nil },
      set: { isPresented in
        if !isPresented { pendingAction = nil }
      }
    )
  }

  private var resourceOperationStatePresentation: WorkbenchStatePresentation? {
    guard
      let operationPresentation = imageWorkbench.assetResourceOperationPresentation(
        for: store.activeProfile.id
      )
    else {
      return nil
    }
    switch operationPresentation {
    case .loading(let detail):
      return WorkbenchStatePresentation(kind: .loading(detail: detail))
    case .success(let detail):
      return WorkbenchStatePresentation(kind: .success(detail: detail))
    case .partialSuccess(let detail):
      return WorkbenchStatePresentation(kind: .partialSuccess(detail: detail))
    case .failure(let reason):
      return WorkbenchStatePresentation(kind: .failure(reason: reason))
    }
  }

  private func refresh() async {
    let profile = store.activeProfile
    let input = scanInput
    if cleanupReview != nil {
      cleanupReviewMessage = AssetResourceManagerError.cleanupReviewChanged.localizedDescription
    }
    cleanupReview = nil
    let taskID = UUID()
    activeScanID = taskID
    isLoading = true
    errorMessage = nil
    defer {
      if activeScanID == taskID { isLoading = false }
    }
    do {
      let result = try await serviceFactory().scanAsync(profile: profile)
      try Task.checkCancellation()
      guard activeScanID == taskID, input == scanInput else { return }
      report = result
      normalizeSelections(result)
    } catch is CancellationError {
      return
    } catch {
      guard activeScanID == taskID, input == scanInput else { return }
      report = nil
      errorMessage = error.localizedDescription
    }
  }

  private func normalizeSelections(_ report: AssetResourceScanReport) {
    let orphanPaths = Set(report.orphanedAssets.map(\.repositoryPath))
    let compressionPaths = Set(report.compressionCandidates.map(\.repositoryPath))
    let orphanSelection = AssetResourceSelectionPolicy.normalizedSelection(
      currentSelection: selectedOrphanPaths,
      candidates: orphanPaths,
      hasInitializedSelection: hasInitializedOrphanSelection,
      selectsInitially: false
    )
    selectedOrphanPaths = orphanSelection.selection
    hasInitializedOrphanSelection = orphanSelection.hasInitializedSelection
    let compressionSelection = AssetResourceSelectionPolicy.normalizedSelection(
      currentSelection: selectedCompressionPaths,
      candidates: compressionPaths,
      hasInitializedSelection: hasInitializedCompressionSelection
    )
    selectedCompressionPaths = compressionSelection.selection
    hasInitializedCompressionSelection = compressionSelection.hasInitializedSelection
    // A scan is the immutable baseline for both broken-token offsets and the
    // replacement inventory. Never carry a preview across a fresh scan.
    repairPreviews = []
    selectedRepairPreviewIDs = []
  }

  private func repairReplacementBinding(for referenceID: String) -> Binding<String> {
    Binding(
      get: { repairReplacementPathByReferenceID[referenceID] ?? "" },
      set: { repairReplacementPathByReferenceID[referenceID] = $0 }
    )
  }

  private func repairPreviewBinding(for previewID: UUID) -> Binding<Bool> {
    Binding(
      get: { selectedRepairPreviewIDs.contains(previewID) },
      set: { selected in
        if selected {
          selectedRepairPreviewIDs.insert(previewID)
        } else {
          selectedRepairPreviewIDs.remove(previewID)
        }
      }
    )
  }

  private func prepareRepair(
    reference: AssetResourceBrokenReference, report: AssetResourceScanReport
  ) {
    guard let path = repairReplacementPathByReferenceID[reference.id],
      let replacement = report.assets.first(where: { $0.repositoryPath == path })
    else { return }
    do {
      let preview = try AssetReferenceRepairService().makePreview(
        reference: reference, replacement: replacement, report: report, drafts: store.drafts
      )
      let selectionReplacement = AssetReferenceRepairPreviewSelectionPolicy.replacing(
        preview: AssetReferenceRepairPreviewSelectionCandidate(
          id: preview.id,
          draftID: preview.draftID,
          sourcePath: preview.sourcePath.normalizedRelativePath()
        ),
        existingPreviews: repairPreviews.map {
          AssetReferenceRepairPreviewSelectionCandidate(
            id: $0.id,
            draftID: $0.draftID,
            sourcePath: $0.sourcePath.normalizedRelativePath()
          )
        },
        selectedPreviewIDs: selectedRepairPreviewIDs
      )
      repairPreviews.removeAll { selectionReplacement.removedPreviewIDs.contains($0.id) }
      repairPreviews.append(preview)
      selectedRepairPreviewIDs = selectionReplacement.selectedPreviewIDs
      repairMessage =
        selectionReplacement.removedPreviewIDs.isEmpty
        ? String(localized: "已生成替换预览；应用前会重新校验文章、编辑缓冲和资源路径。")
        : String(localized: "同一篇文章一次只能保留一个待应用替换；已替换该文章先前的预览。")
    } catch {
      repairRecoveryDraftID = importedDraftID(for: reference, report: report)
      repairMessage = error.localizedDescription
    }
  }

  private func applySelectedRepairs(report: AssetResourceScanReport) {
    let selected = repairPreviews.filter { selectedRepairPreviewIDs.contains($0.id) }
    do {
      let result = try store.applyAssetReferenceRepairs(selected, report: report)
      guard result.persistenceSucceeded else {
        repairRecoveryDraftID = result.appliedDraftIDs.first
        repairMessage = String(localized: "替换已写入工作区并保留恢复版本，但持久化失败；请从版本入口恢复或重试。")
        return
      }
      repairMessage = String(localized: "已应用替换并保存可恢复版本，正在重新扫描。")
      repairPreviews.removeAll { selectedRepairPreviewIDs.contains($0.id) }
      selectedRepairPreviewIDs.removeAll()
      Task { await refresh() }
    } catch {
      repairMessage = error.localizedDescription
    }
  }

  private func locateArticle(
    reference: AssetResourceBrokenReference, report: AssetResourceScanReport
  ) {
    guard report.profileID == store.activeProfile.id else {
      repairMessage = String(localized: "站点已切换，请重新扫描后再定位引用。")
      return
    }
    do {
      let location = try AssetReferenceRepairService().editorLocation(
        for: reference,
        report: report,
        drafts: store.drafts
      )
      guard store.focusDraft(location.draftID, section: .writing) else {
        throw AssetReferenceRepairError.unavailableDraft
      }
      store.requestEditorFocus(
        draftID: location.draftID,
        field: "body",
        query: reference.rawPath,
        selectedRange: location.selectedRange
      )
      repairRecoveryDraftID = location.draftID
      repairMessage = String(localized: "已打开文章并选中第 \(reference.lineNumber) 行的失效引用。")
    } catch {
      if let draftID = importedDraftID(for: reference, report: report),
        store.focusDraft(draftID, section: .writing)
      {
        repairRecoveryDraftID = draftID
        repairMessage = String(localized: "已打开文章；第 \(reference.lineNumber) 行的位置已变化，未自动选择。")
        return
      }
      openExternalSourceFile(reference: reference, report: report)
    }
  }

  private func revealSourceFile(
    reference: AssetResourceBrokenReference, report: AssetResourceScanReport
  ) {
    do {
      let source = try AssetReferenceRepairService().sourceURL(
        for: reference.sourceMarkdownPath,
        report: report
      )
      NSWorkspace.shared.activateFileViewerSelecting([source])
      repairMessage = String(
        localized: "已在 Finder 中显示 \(reference.sourceMarkdownPath) 第 \(reference.lineNumber) 行所在文件。")
    } catch {
      repairMessage = error.localizedDescription
    }
  }

  private func openExternalSourceFile(
    reference: AssetResourceBrokenReference, report: AssetResourceScanReport
  ) {
    do {
      let source = try AssetReferenceRepairService().sourceURL(
        for: reference.sourceMarkdownPath,
        report: report
      )
      guard NSWorkspace.shared.open(source) else {
        repairMessage = String(localized: "无法打开仓库文件 \(reference.sourceMarkdownPath)。")
        return
      }
      repairMessage = String(
        localized: "已在默认编辑器打开 \(reference.sourceMarkdownPath)；请编辑第 \(reference.lineNumber) 行。")
    } catch {
      repairMessage = error.localizedDescription
    }
  }

  private func importedDraftID(
    for reference: AssetResourceBrokenReference,
    report: AssetResourceScanReport
  ) -> UUID? {
    store.drafts.first {
      $0.siteProfileID == report.profileID
        && !$0.isGeneralDraft
        && $0.repositoryPath?.normalizedRelativePath()
          == reference.sourceMarkdownPath.normalizedRelativePath()
    }?.id
  }

  private func openVersionHistory(for draftID: UUID) {
    guard store.focusDraft(draftID, section: .writing) else {
      repairMessage = String(localized: "无法打开文章的版本恢复入口。")
      return
    }
    store.flushDraftBodyEditorBuffers()
    SettingsNavigation.present(
      destination: .data(.drafts),
      workspaceAction: settingsWorkspaceCommandAction
    ) {
      openSettings()
    }
  }

  private enum AssetResourceSelection: String {
    case orphaned
    case compressible
  }

  private func selectionBinding(
    for path: String,
    selection: AssetResourceSelection
  ) -> Binding<Bool> {
    Binding(
      get: {
        switch selection {
        case .orphaned: selectedOrphanPaths.contains(path)
        case .compressible: selectedCompressionPaths.contains(path)
        }
      },
      set: { isSelected in
        switch selection {
        case .orphaned:
          hasInitializedOrphanSelection = true
          if isSelected {
            selectedOrphanPaths.insert(path)
          } else {
            selectedOrphanPaths.remove(path)
          }
        case .compressible:
          hasInitializedCompressionSelection = true
          if isSelected {
            selectedCompressionPaths.insert(path)
          } else {
            selectedCompressionPaths.remove(path)
          }
        }
      }
    )
  }

  private func selectAll(_ items: [AssetResourceItem], selection: AssetResourceSelection) {
    switch selection {
    case .orphaned:
      hasInitializedOrphanSelection = true
      selectedOrphanPaths.formUnion(items.map(\.repositoryPath))
    case .compressible:
      hasInitializedCompressionSelection = true
      selectedCompressionPaths.formUnion(items.map(\.repositoryPath))
    }
  }

  private func clearAll(_ items: [AssetResourceItem], selection: AssetResourceSelection) {
    switch selection {
    case .orphaned:
      hasInitializedOrphanSelection = true
      selectedOrphanPaths.subtract(items.map(\.repositoryPath))
    case .compressible:
      hasInitializedCompressionSelection = true
      selectedCompressionPaths.subtract(items.map(\.repositoryPath))
    }
  }

  private func runCleanup(_ review: AssetCleanupReview) {
    pendingAction = nil
    guard !isLoading, review.scanInput == scanInput,
      report?.revisionID == review.report.revisionID, review.report.isComplete
    else {
      cleanupReviewMessage = AssetResourceManagerError.cleanupReviewChanged.localizedDescription
      return
    }
    let items = review.items
    guard !items.isEmpty else { return }
    let profile = review.profile
    let loadingDetail = String(localized: "正在校验并移入废纸篓…")
    guard
      let operationID = imageWorkbench.beginAssetResourceOperation(
        for: profile.id, operationTitle: String(localized: "清理所选资源（\(items.count)）"),
        loadingDetail: loadingDetail)
    else { return }
    let makeService = serviceFactory
    Task { @MainActor in
      var completionPresentation: AssetResourceOperationPresentation?
      defer {
        imageWorkbench.finishAssetResourceOperation(
          operationID, for: profile.id, presentation: completionPresentation)
      }
      do {
        let result = try await Task.detached(priority: .utility) {
          try makeService().moveOrphanedAssetsToTrash(
            profile: profile, items: items, reviewedReport: review.report)
        }.value
        let outcome = AssetResourceManagerPresentation.cleanupOutcome(
          movedToTrashCount: result.movedToTrashPaths.count,
          needsReviewCount: result.needsReviewPaths.count, failedCount: result.failedPaths.count)
        completionPresentation = Self.operationPresentation(
          isPartialSuccess: outcome.isPartialSuccess, detail: outcome.detail)
        guard imageWorkbench.isCurrentAssetResourceOperation(operationID, for: profile.id)
        else { return }
        if store.activeProfile.id == profile.id {
          selectedOrphanPaths.subtract(result.movedToTrashPaths)
        }
      } catch is CancellationError {
        return
      } catch {
        completionPresentation = .failure(reason: error.localizedDescription)
      }
    }
  }

  private func runCompression() {
    pendingAction = nil
    guard let report else { return }
    let paths = selectedCompressionPaths
    let items = report.compressionCandidates.filter { paths.contains($0.repositoryPath) }
    guard !items.isEmpty else { return }
    let profile = store.activeProfile
    let loadingDetail = String(localized: "正在校验并生成图片优化结果…")
    guard
      let operationID = imageWorkbench.beginAssetResourceOperation(
        for: profile.id,
        operationTitle: String(localized: "图片瘦身（\(items.count)）"),
        loadingDetail: loadingDetail
      )
    else {
      return
    }
    Task { @MainActor in
      var completionPresentation: AssetResourceOperationPresentation?
      defer {
        imageWorkbench.finishAssetResourceOperation(
          operationID,
          for: profile.id,
          presentation: completionPresentation
        )
      }
      do {
        let makeService = serviceFactory
        let (result, origBytes) = try await Task.detached(priority: .utility) {
          let result = try makeService().optimizeAssets(profile: profile, items: items)
          return (result, result.originalOptimizedBytes(in: items))
        }.value
        let outcome = AssetResourceManagerPresentation.compressionOutcome(
          optimizedCount: result.optimizedPaths.count, originalOptimizedBytes: origBytes,
          savedBytes: result.savedBytes, skippedCount: result.skippedPaths.count,
          failedCount: result.failedPaths.count, totalProcessed: items.count)
        let achievement = outcome.achievement
        completionPresentation = Self.operationPresentation(
          isPartialSuccess: outcome.isPartialSuccess, detail: outcome.detail)
        guard imageWorkbench.isCurrentAssetResourceOperation(operationID, for: profile.id)
        else { return }
        if store.activeProfile.id == profile.id {
          compressionAchievement = achievement
          selectedCompressionPaths.subtract(result.optimizedPaths)
        }
      } catch is CancellationError {
        return
      } catch {
        completionPresentation = .failure(reason: error.localizedDescription)
      }
    }
  }

  static func operationPresentation(
    isPartialSuccess: Bool, detail: String
  ) -> AssetResourceOperationPresentation {
    isPartialSuccess ? .partialSuccess(detail: detail) : .success(detail: detail)
  }

  private func scanWarning(_ report: AssetResourceScanReport) -> String {
    AssetResourceManagerPresentation.incompleteScanWarning(
      skippedMarkdownFileCount: report.skippedMarkdownFileCount,
      scannedSupplementalFileCount: report.scannedSupplementalFileCount,
      skippedSupplementalFileCount: report.skippedSupplementalFileCount,
      wasTruncated: report.wasTruncated)
  }

  private func openAssetDirectory() {
    guard let report else { return }
    cleanupReviewMessage = AssetResourceManagerPresentation.openDirectory(
      repository: report.repositoryRootPath, assetRoot: report.assetRootPath,
      activeRoot: store.activeProfile.localRepositoryRootPath, open: NSWorkspace.shared.open)
  }
}

private struct AssetCleanupReview: Identifiable {
  let id = UUID()
  let profile: SiteProfile
  let report: AssetResourceScanReport
  let scanInput: AssetResourceScanInput
  let items: [AssetResourceItem]
}

private struct AssetResourceScanInput: Hashable {
  let profileID: UUID
  let repositoryRootPath: String
  let assetRoot: String
  let contentRevision: UInt64
  let resourceOperationCompletionRevision: UInt64
}
