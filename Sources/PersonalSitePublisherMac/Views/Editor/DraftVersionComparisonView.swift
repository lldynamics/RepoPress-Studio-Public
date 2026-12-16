import AppKit
import PublishingWorkbenchCore
import SwiftUI

private enum DraftVersionComparisonTarget: Hashable {
  case current
  case version(UUID)
}

struct DraftVersionComparisonRequestKey: Hashable, Sendable {
  enum Target: Hashable, Sendable {
    case current(draftID: UUID, metadataRevision: UInt64, bodyRevision: UInt64)
    case version(UUID)
  }

  let sourceVersionID: UUID
  let target: Target
}

struct DraftVersionComparisonRequest: Sendable {
  let key: DraftVersionComparisonRequestKey
  let previous: ArticleDraft
  let current: ArticleDraft

  static func current(
    sourceVersion: DraftVersionSnapshot,
    targetDraft: ArticleDraft,
    bodyMarkdown: String,
    bodyRevision: UInt64
  ) -> Self {
    var frozenTarget = targetDraft
    frozenTarget.bodyMarkdown = bodyMarkdown
    return Self(
      key: DraftVersionComparisonRequestKey(
        sourceVersionID: sourceVersion.id,
        target: .current(
          draftID: targetDraft.id,
          metadataRevision: targetDraft.editorMetadataRevision,
          bodyRevision: bodyRevision
        )
      ),
      previous: sourceVersion.draft,
      current: frozenTarget
    )
  }

  static func version(
    sourceVersion: DraftVersionSnapshot,
    targetVersion: DraftVersionSnapshot
  ) -> Self {
    Self(
      key: DraftVersionComparisonRequestKey(
        sourceVersionID: sourceVersion.id,
        target: .version(targetVersion.id)
      ),
      previous: sourceVersion.draft,
      current: targetVersion.draft
    )
  }
}

@MainActor
final class DraftVersionComparisonLoader: ObservableObject {
  typealias Comparator = @Sendable (ArticleDraft, ArticleDraft) async -> DraftVersionComparison

  @Published private(set) var comparison: DraftVersionComparison?
  @Published private(set) var isLoading = false

  private let comparator: Comparator
  private var cache: [DraftVersionComparisonRequestKey: DraftVersionComparison] = [:]
  private var cacheOrder: [DraftVersionComparisonRequestKey] = []
  private let cacheLimit = 8
  private var inFlight: [DraftVersionComparisonRequestKey: Task<DraftVersionComparison, Never>] =
    [:]
  private(set) var currentKey: DraftVersionComparisonRequestKey?
  private var generation: UInt64 = 0

  init(
    comparator: @escaping Comparator = { previous, current in
      await Task.detached(priority: .userInitiated) {
        DraftVersionComparisonService().compare(
          previous: previous, current: current, includeAlignedBodyRows: true)
      }.value
    }
  ) {
    self.comparator = comparator
  }

  func load(_ request: DraftVersionComparisonRequest?) async {
    generation &+= 1
    let requestedGeneration = generation
    currentKey = request?.key

    guard let request else {
      comparison = nil
      isLoading = false
      return
    }
    if let cached = cache[request.key] {
      markRecentlyUsed(request.key)
      comparison = cached
      isLoading = false
      return
    }

    comparison = nil
    isLoading = true
    let workTask: Task<DraftVersionComparison, Never>
    if let existing = inFlight[request.key] {
      workTask = existing
    } else {
      let comparator = comparator
      let previous = request.previous
      let current = request.current
      let created = Task {
        await comparator(previous, current)
      }
      inFlight[request.key] = created
      workTask = created
    }
    let result = await workTask.value
    inFlight[request.key] = nil
    cache[request.key] = result
    markRecentlyUsed(request.key)
    guard !Task.isCancelled,
      currentKey == request.key,
      generation == requestedGeneration
    else {
      return
    }
    comparison = result
    isLoading = false
  }

  // Aligned comparisons contain the full body, so retain only recent pairs.
  private func markRecentlyUsed(_ key: DraftVersionComparisonRequestKey) {
    cacheOrder.removeAll { $0 == key }
    cacheOrder.append(key)
    while cacheOrder.count > cacheLimit {
      cache.removeValue(forKey: cacheOrder.removeFirst())
    }
  }
}

struct DraftVersionComparisonView: View {
  let store: WorkbenchStore
  let sourceVersion: DraftVersionSnapshot
  @ObservedObject private var publishing: WorkbenchPublishingFeatureFacade
  @StateObject private var liveContext: WorkbenchMarkdownEditorLiveContextFeatureFacade
  @StateObject private var comparisonLoader: DraftVersionComparisonLoader
  @Environment(\.dismiss) private var dismiss
  @State private var sourceVersionID: UUID
  @State private var versions: [DraftVersionSnapshot]
  @State private var versionPendingRestoreID: UUID?
  @State private var target = DraftVersionComparisonTarget.current
  @State private var changesOnly = false
  @State private var isRestoreConfirmationPresented = false
  @State private var copiedSourceVersionID: UUID?
  @State private var partialSelection = DraftVersionRestoreSelection()
  @State private var pendingPartialRestore: DraftVersionPartialRestore?
  @State private var partialRestoreFailed = false

  init(store: WorkbenchStore, sourceVersion: DraftVersionSnapshot) {
    self.store = store
    self.sourceVersion = sourceVersion
    _sourceVersionID = State(initialValue: sourceVersion.id)
    _versions = State(initialValue: store.versions(for: sourceVersion.draftID))
    _publishing = ObservedObject(wrappedValue: store.publishing)
    _liveContext = StateObject(
      wrappedValue: WorkbenchMarkdownEditorLiveContextFeatureFacade(
        store: store,
        draftID: sourceVersion.draftID
      )
    )
    _comparisonLoader = StateObject(wrappedValue: DraftVersionComparisonLoader())
  }

  private var selectedSourceVersion: DraftVersionSnapshot? {
    versions.first { $0.id == sourceVersionID }
  }

  private var currentDraft: ArticleDraft? {
    publishing.drafts.first { $0.id == sourceVersion.draftID }
  }

  private var comparisonRequest: DraftVersionComparisonRequest? {
    guard let selectedSourceVersion else { return nil }
    switch target {
    case .current:
      guard let currentDraft else { return nil }
      return .current(
        sourceVersion: selectedSourceVersion,
        targetDraft: currentDraft,
        bodyMarkdown: liveContext.bodyMarkdown,
        bodyRevision: liveContext.bodyRevision
      )
    case .version(let versionID):
      guard let targetVersion = versions.first(where: { $0.id == versionID }) else {
        return nil
      }
      return .version(sourceVersion: selectedSourceVersion, targetVersion: targetVersion)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      comparisonHeader
        .padding(WorkbenchSpacing.content)

      Divider()

      if comparisonLoader.isLoading {
        WorkbenchStateView(
          presentation: WorkbenchStatePresentation(
            kind: .loading(detail: String(localized: "正在计算版本差异…"))
          )
        )
      } else if let comparison = comparisonLoader.comparison {
        comparisonContent(comparison)
      } else {
        WorkbenchStateView(
          presentation: WorkbenchStatePresentation(
            kind: .unavailable(
              reason: String(localized: "当前文章或所选对比版本已不存在。")
            )
          )
        )
      }

      Divider()

      ViewThatFits(in: .horizontal) {
        HStack {
          restoreNotice
          Spacer(minLength: 12)
          restoreActions
        }
        VStack(alignment: .leading, spacing: 10) {
          restoreNotice
          restoreActions
        }
      }
      .padding(WorkbenchSpacing.content)
    }
    .frame(idealWidth: 980, minHeight: 420, idealHeight: 720)
    .navigationTitle("版本差异")
    .confirmationDialog(
      String(localized: "恢复左侧版本？"),
      isPresented: $isRestoreConfirmationPresented,
      titleVisibility: .visible
    ) {
      Button("恢复左侧版本", role: .destructive) {
        guard let versionID = versionPendingRestoreID,
          versions.contains(where: { $0.id == versionID }), currentDraft != nil
        else { return }
        if store.restoreDraftVersion(versionID) {
          dismiss()
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("恢复前会自动保存当前内容，因此仍可从版本历史回到恢复前状态。")
    }
    .sheet(item: $pendingPartialRestore) { plan in
      DraftVersionRestoreReview(plan: plan) {
        guard target == .current, selectedSourceVersion?.id == plan.source.id else {
          return .stale
        }
        let result = store.restoreDraftSelection(plan)
        if result == .restored {
          pendingPartialRestore = nil
          dismiss()
        }
        return result
      }
    }
    .alert("文章或历史版本已变化，请重新选择。", isPresented: $partialRestoreFailed) {
      Button("好", role: .cancel) {}
    }
    .onChange(of: comparisonRequest?.key) { _, _ in
      partialSelection = DraftVersionRestoreSelection(
        isEnabled: partialSelection.isEnabled && target == .current)
    }
    .onChange(of: sourceVersionID) { _, selectedID in
      if target == .version(selectedID) { target = .current }
    }
    .onReceive(publishing.draftVersionChanges) { snapshots in
      versions = snapshots.filter { $0.draftID == sourceVersion.draftID }
        .sorted { $0.capturedAt > $1.capturedAt }
    }
    .task(id: comparisonRequest?.key) {
      await comparisonLoader.load(comparisonRequest)
    }
    .accessibilityIdentifier("draft-version-comparison")
  }

  private var restoreNotice: some View {
    Text(
      partialSelection.isEnabled
        ? String(localized: "选择左侧要恢复的正文行、标题、摘要或标签。勾选仅在右侧出现的行会删除该行。")
        : String(localized: "恢复只替换文章内容；当前仓库路径、远端版本和发布状态会保留。")
    )
    .font(.workbenchMetadata)
    .foregroundStyle(.workbenchSecondary)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var restoreActions: some View {
    HStack {
      Spacer(minLength: 0)
      if let selectedSourceVersion, !partialSelection.isEnabled {
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(selectedSourceVersion.draft.bodyMarkdown, forType: .string)
          copiedSourceVersionID = selectedSourceVersion.id
        } label: {
          if copiedSourceVersionID == selectedSourceVersion.id {
            Label("已复制正文", systemImage: "checkmark")
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            Label("复制左侧正文", systemImage: "doc.on.doc")
          }
        }
        .disabled(selectedSourceVersion.draft.bodyMarkdown.trimmedForPublishing.isEmpty)
        .accessibilityIdentifier("draft-version-copy-source-body")
      }
      Button("取消") {
        dismiss()
      }
      .keyboardShortcut(.cancelAction)
      if partialSelection.isEnabled {
        Button("预览局部恢复…") {
          guard target == .current, let request = comparisonRequest,
            let source = selectedSourceVersion, let comparison = comparisonLoader.comparison,
            comparisonLoader.currentKey == request.key,
            let plan = partialSelection.plan(
              request: request, source: source, comparison: comparison)
          else {
            partialRestoreFailed = true
            return
          }
          pendingPartialRestore = plan
        }
        .disabled(partialSelection.isEmpty || comparisonLoader.isLoading)
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("draft-version-preview-selection")
      } else {
        Button {
          versionPendingRestoreID = selectedSourceVersion?.id
          isRestoreConfirmationPresented = true
        } label: {
          if let selectedSourceVersion {
            // swift-format-ignore
            Text("恢复左侧版本 · \(selectedSourceVersion.capturedAt.formatted(date: .abbreviated, time: .shortened))")
          } else {
            Text("恢复左侧版本")
          }
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(currentDraft == nil || selectedSourceVersion == nil)
      }
    }
  }

  @ViewBuilder
  private var swapSidesButton: some View {
    if case .version(let targetVersionID) = target,
      versions.contains(where: { $0.id == targetVersionID })
    {
      Button {
        let previousSource = sourceVersionID
        sourceVersionID = targetVersionID
        target = .version(previousSource)
      } label: {
        Image(systemName: "arrow.left.arrow.right")
      }
      .help("互换左右对比版本")
      .accessibilityLabel("互换左右对比版本")
      .accessibilityIdentifier("draft-version-swap-sides")
    }
  }

  private var comparisonHeader: some View {
    VStack(alignment: .leading, spacing: 12) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .bottom, spacing: 12) {
          sourcePicker
          swapSidesButton
          targetPicker
        }
        VStack(alignment: .leading, spacing: 12) {
          sourcePicker
          swapSidesButton
          targetPicker
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack {
          comparisonSummary
          Spacer(minLength: 12)
          changesOnlyToggle
        }
        VStack(alignment: .leading, spacing: 10) {
          comparisonSummary
          changesOnlyToggle
        }
      }
    }
  }

  private var sourcePicker: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("旧版（左侧）").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      Picker("旧版（左侧）", selection: $sourceVersionID) {
        if selectedSourceVersion == nil {
          Text("所选版本已不存在。").tag(sourceVersionID)
        }
        ForEach(versions) { version in
          Text(versionMenuTitle(version)).tag(version.id)
        }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .accessibilityIdentifier("draft-version-source-picker")
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var targetPicker: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("新版（右侧）").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      Picker("新版（右侧）", selection: $target) {
        Text("当前文章").tag(DraftVersionComparisonTarget.current)
        if case .version(let versionID) = target,
          !versions.contains(where: { $0.id == versionID })
        {
          Text("所选版本已不存在。").tag(target)
        }
        ForEach(versions.filter { $0.id != sourceVersionID }) { version in
          Text(versionMenuTitle(version)).tag(DraftVersionComparisonTarget.version(version.id))
        }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .accessibilityIdentifier("draft-version-target-picker")
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var changesOnlyToggle: some View {
    HStack {
      if target == .current {
        Toggle("局部恢复", isOn: $partialSelection.isEnabled)
          .accessibilityIdentifier("draft-version-partial-restore")
      }
      Toggle("只看改动", isOn: $changesOnly)
        .accessibilityIdentifier("draft-version-changes-only")
    }
    .toggleStyle(.checkbox)
  }

  @ViewBuilder
  private var comparisonSummary: some View {
    if let comparison = comparisonLoader.comparison {
      HStack(spacing: 8) {
        comparisonBadge("元数据 \(comparison.fieldChanges.count)", color: WorkbenchTheme.info)
        comparisonBadge("+\(comparison.addedLineCount)", color: WorkbenchTheme.success)
        comparisonBadge("−\(comparison.removedLineCount)", color: WorkbenchTheme.risk)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(
        "元数据变化 \(comparison.fieldChanges.count) 项，新增 \(comparison.addedLineCount) 行，删除 \(comparison.removedLineCount) 行"
      )
    }
  }

  private func comparisonBadge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(.workbenchMetadata.monospacedDigit().weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(color.opacity(0.1), in: Capsule())
  }

  private func comparisonContent(_ comparison: DraftVersionComparison) -> some View {
    let isIdentical =
      comparison.fieldChanges.isEmpty
      && comparison.addedLineCount == 0
      && comparison.removedLineCount == 0
    return GeometryReader { geometry in
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if isIdentical {
            Label("所选两个版本的元数据与正文内容完全一致", systemImage: "checkmark.circle.fill")
              .font(.workbenchBody.weight(.medium))
              .foregroundStyle(WorkbenchTheme.success)
              .padding(WorkbenchSpacing.card)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                WorkbenchTheme.success.opacity(0.08),
                in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
              )
              .accessibilityIdentifier("draft-version-identical-banner")
          }
          if partialSelection.isEnabled, target == .current,
            !comparison.suggestedMergeRowIDs.isEmpty
          {
            mergeSuggestion(comparison)
          }
          DraftVersionMetadataChangesView(
            changes: comparison.fieldChanges,
            selection: partialSelection.isEnabled ? $partialSelection.fields : nil
          )
          DraftVersionAlignedBodyView(
            rows: comparison.alignedBodyRows,
            changesOnly: changesOnly,
            availableWidth: max(0, geometry.size.width - 2 * WorkbenchSpacing.content),
            selection: partialSelection.isEnabled ? $partialSelection.rowIDs : nil
          )
        }
        .padding(WorkbenchSpacing.content)
      }
      .accessibilityIdentifier("draft-version-synchronized-scroll")
    }
  }

  private func mergeSuggestion(_ comparison: DraftVersionComparison) -> some View {
    let count = Int64(comparison.suggestedMergeRowIDs.count)
    return VStack(alignment: .leading, spacing: 6) {
      Button {
        partialSelection.includeSuggestedRows(from: comparison)
      } label: {
        Label(
          String.localizedStringWithFormat(String(localized: "选中建议补回的 %lld 行"), count),
          systemImage: "text.badge.plus")
      }
      .disabled(comparison.suggestedMergeRowIDs.isSubset(of: partialSelection.rowIDs))
      .accessibilityIdentifier("draft-version-select-missing-lines")
      Text("只建议补回前后文一致、当前文章中未出现的旧版正文。保留已有勾选，请在预览时核对这些行是否曾被有意删除。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func versionMenuTitle(_ version: DraftVersionSnapshot) -> String {
    "\(version.reason.localizedDisplayName) · \(version.capturedAt.formatted(date: .abbreviated, time: .standard))"
  }

}

struct DraftVersionRestoreSelection {
  var isEnabled = false
  var fields: Set<DraftVersionEditableField> = []
  var rowIDs: Set<Int> = []

  var isEmpty: Bool { fields.isEmpty && rowIDs.isEmpty }

  mutating func includeSuggestedRows(from comparison: DraftVersionComparison) {
    guard isEnabled else { return }
    rowIDs.formUnion(comparison.suggestedMergeRowIDs)
  }

  func plan(
    request: DraftVersionComparisonRequest, source: DraftVersionSnapshot,
    comparison: DraftVersionComparison
  ) -> DraftVersionPartialRestore? {
    guard isEnabled, !isEmpty, request.key.sourceVersionID == source.id,
      case .current(let draftID, _, let bodyRevision) = request.key.target,
      draftID == source.draftID, request.previous == source.draft
    else { return nil }
    return DraftVersionPartialRestore(
      source: source, current: request.current, bodyRevision: bodyRevision,
      comparison: comparison, fields: fields, rowIDs: rowIDs)
  }
}
