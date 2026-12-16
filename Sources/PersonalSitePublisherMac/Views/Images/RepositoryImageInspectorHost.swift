import ImageIO
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

/// Both image entry points use the same read-only, cancellable trial.
struct JPEGComparisonView: View {
  let sourcePath: String?
  let name: String
  let height: CGFloat
  let isCurrent: () -> Bool
  let close: () -> Void
  @State private var preview: JPEGCompressionPreview?
  @State private var message: String?

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("压缩对比").font(.workbenchHeadline)
        Text(name).font(.workbenchSupporting).workbenchTruncatedIdentity(name)
        Spacer()
        Button("关闭预览", action: close)
          .accessibilityIdentifier("jpeg-comparison-close")
      }
      if let preview {
        JPEGComparisonFigures(
          original: preview.original, compressed: preview.compressed,
          originalBytes: preview.originalBytes, compressedBytes: preview.compressedBytes,
          savedBytes: preview.savedBytes, height: height)
      } else if let message {
        Text(message).font(.workbenchBody)
      } else {
        ProgressView("正在生成 JPEG 对比图…")
          .frame(maxWidth: .infinity, minHeight: height)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("jpeg-comparison")
    .task(id: sourcePath) {
      preview = nil
      message = nil
      guard isCurrent(), let sourcePath, !sourcePath.isEmpty else {
        message = String(localized: "图片或文章在预览后已变化，请重新预览处理范围。")
        return
      }
      do {
        let result = try await JPEGCompressionPreviewRenderer.shared.render(
          source: URL(fileURLWithPath: sourcePath))
        try Task.checkCancellation()
        guard isCurrent() else {
          message = String(localized: "图片或文章在预览后已变化，请重新预览处理范围。")
          return
        }
        guard let result else {
          message = String(localized: "仅支持预览单帧 JPEG 图片。")
          return
        }
        preview = result
      } catch {
        if !Task.isCancelled { message = error.localizedDescription }
      }
    }
  }
}

struct RepositoryImageInspectorHost: View {
  let store: WorkbenchStore
  @ObservedObject var session: RepositoryImageBrowserSession
  let onOpenDraft: (UUID) -> Void
  @ObservedObject private var imageWorkbench: WorkbenchImageWorkbenchFeatureFacade

  init(
    store: WorkbenchStore, session: RepositoryImageBrowserSession,
    onOpenDraft: @escaping (UUID) -> Void
  ) {
    self.store = store
    self.session = session
    self.onOpenDraft = onOpenDraft
    _imageWorkbench = ObservedObject(wrappedValue: store.imageWorkbench)
  }

  var body: some View {
    Group {
      if session.matches(store.activeProfile), let asset = session.selectedAsset,
        session.resourceMode == .repository
      {
        RepositoryImageInspectorContent(
          store: store, session: session, asset: asset,
          isWorking: imageWorkbench.isProcessingBatch, onOpenDraft: onOpenDraft)
      } else {
        EmptyStateView(
          title: session.selectedPaths.count > 1 ? "已选择多张图片" : "选择一张图片",
          message: session.selectedPaths.count > 1
            ? "使用“处理所选…”预览批处理范围，或选择单张图片查看文章用法。"
            : "在图库中选择图片，查看文件信息和文章中的用法。",
          systemImage: "photo.on.rectangle", density: .compactPane
        )
      }
    }
  }
}

private struct RepositoryImageInspectorContent: View {
  let store: WorkbenchStore
  @ObservedObject var session: RepositoryImageBrowserSession
  let asset: RepositoryImageAsset
  let isWorking: Bool
  let onOpenDraft: (UUID) -> Void
  @StateObject private var saveStatus: WorkbenchMarkdownEditorSaveStatusFeatureFacade
  @State private var dimensionsText: String?
  @State private var editError: String?

  init(
    store: WorkbenchStore, session: RepositoryImageBrowserSession,
    asset: RepositoryImageAsset, isWorking: Bool, onOpenDraft: @escaping (UUID) -> Void
  ) {
    self.store = store
    self.session = session
    self.asset = asset
    self.isWorking = isWorking
    self.onOpenDraft = onOpenDraft
    _saveStatus = StateObject(
      wrappedValue: WorkbenchMarkdownEditorSaveStatusFeatureFacade(
        store: store, draftID: session.targetDraftID ?? store.activeProfile.id))
  }

  private var usage: RepositoryImageArticleUsage? {
    guard let draftID = session.targetDraftID,
      let draft = store.draft(for: draftID), draft.belongs(toSiteProfileID: store.activeProfile.id),
      let attachment = draft.attachments.first(where: {
        $0.mediaKind == .image && $0.repositoryPath == asset.repositoryPath
      })
    else { return nil }
    return RepositoryImageArticleUsage(
      draftID: draftID, attachmentID: attachment.id,
      altText: attachment.altText, caption: attachment.caption,
      isCover: draft.coverAttachmentID == attachment.id)
  }

  var body: some View {
    let currentUsage = usage
    VStack(spacing: 0) {
      RepositoryImageInspectorView(
        asset: asset, dimensionsText: dimensionsText,
        availableDrafts: store.visibleDrafts.map {
          RepositoryImageTargetDraft(id: $0.id, title: $0.title)
        },
        targetDraftID: $session.targetDraftID, usage: currentUsage, isWorking: isWorking,
        saveStatusText: editError ?? saveStatus.shortSaveStatus,
        saveStatusIsError: editError != nil || saveStatus.saveFailure != nil,
        onEditAlt: { edit(.altText($0), usage: currentUsage) },
        onEditCaption: { edit(.caption($0), usage: currentUsage) },
        onSetCover: { edit(.cover($0), usage: currentUsage) },
        onFillMetadata: { edit(.fillMissing, usage: currentUsage) },
        onAttach: attach,
        onOpenDraft: onOpenDraft,
        onPreview: { session.previewURL = asset.fileURL }
      )
      if let failure = saveStatus.saveFailure, currentUsage != nil {
        VStack(alignment: .leading, spacing: 6) {
          Text(failure.message).font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.risk)
          if failure.canRetry {
            Button("重试保存") { saveStatus.retrySave() }.buttonStyle(.bordered)
          }
        }.padding(WorkbenchSpacing.card)
      }
    }
    .onChange(of: session.targetDraftID) { _, draftID in
      editError = nil
      if let draftID { saveStatus.trackDraft(draftID) }
    }
    .onChange(of: asset.repositoryPath) { _, _ in editError = nil }
    .task(id: asset) {
      dimensionsText = nil
      let url = asset.fileURL
      let dimensions = await Task.detached(priority: .utility) {
        guard
          let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil as String? }
        return "\(width) × \(height)"
      }.value
      if !Task.isCancelled { dimensionsText = dimensions }
    }
  }

  private func edit(_ edit: RepositoryImageUsageEdit, usage: RepositoryImageArticleUsage?) {
    guard !isWorking, session.matches(store.activeProfile), let usage,
      session.selectedAsset?.repositoryPath == asset.repositoryPath,
      session.targetDraftID == usage.draftID
    else { return }
    if store.editRepositoryImageUsage(
      draftID: usage.draftID, attachmentID: usage.attachmentID,
      expectedRepositoryPath: asset.repositoryPath, profileID: store.activeProfile.id, edit: edit
    ) {
      editError = nil
    } else {
      editError = String(localized: "图片或文章已变化，请重新选择后编辑。")
    }
  }

  private func attach(to draftID: UUID) {
    guard !isWorking, session.matches(store.activeProfile),
      store.visibleDrafts.contains(where: { $0.id == draftID })
    else { return }
    store.imageWorkbench.attachRepositoryImage(
      repositoryPath: asset.repositoryPath, toDraftID: draftID)
    session.targetDraftID = draftID
    session.refreshRequestID = UUID()
  }
}

// Adapt store models at the feature boundary; presentation and selection state stay value-only.
extension RepositoryImageInventorySource {
  init(_ profile: SiteProfile) {
    self.init(
      profileID: profile.id, repositoryPath: profile.localRepositoryRootPath,
      assetRoot: profile.assetRoot)
  }
}

extension RepositoryImageBrowserSession {
  func prepare(for profile: SiteProfile, preferredDraftID: UUID?) {
    prepare(for: RepositoryImageInventorySource(profile), preferredDraftID: preferredDraftID)
  }

  func matches(_ profile: SiteProfile) -> Bool {
    matches(source: RepositoryImageInventorySource(profile))
  }

  func compareDuplicates(
    _ request: RepositoryImageDuplicateRequest, profile: SiteProfile
  ) async throws -> RepositoryImageDuplicateReport {
    guard accepts(request), matches(profile) else { throw CancellationError() }
    let report = try await RepositoryImageInventoryService().duplicateReportAsync(
      inventory: request.inventory, visiblePaths: request.visiblePaths, profile: profile)
    guard accepts(request) else { throw CancellationError() }
    return report
  }
}

extension ImageBatchPreviewContext {
  @MainActor init(store: WorkbenchStore) {
    self.init(
      source: RepositoryImageInventorySource(store.activeProfile),
      imageRevision: store.imageWorkbenchInputRevision)
  }

  @MainActor func matches(_ store: WorkbenchStore) -> Bool {
    source == RepositoryImageInventorySource(store.activeProfile)
      && imageRevision == store.imageWorkbenchInputRevision
  }
}

extension ImageBatchSelectionValidation {
  static func isValid(
    _ selection: [UUID: Set<UUID>], affectedItems: [ImageBatchAffectedItem], drafts: [ArticleDraft]
  ) -> Bool {
    let paths = Dictionary(
      uniqueKeysWithValues: drafts.map { draft in
        (
          draft.id,
          Dictionary(
            uniqueKeysWithValues: draft.attachments.filter { $0.mediaKind == .image }.map {
              ($0.id, $0.repositoryPath)
            })
        )
      })
    return isValid(selection, affectedItems: affectedItems, draftAttachmentPaths: paths)
  }
}

@MainActor
struct RepositoryImageDuplicateActions {
  let store: WorkbenchStore
  let session: RepositoryImageBrowserSession

  func compare(_ request: RepositoryImageDuplicateRequest) async throws
    -> RepositoryImageDuplicateReport
  {
    try await session.compareDuplicates(request, profile: store.activeProfile)
  }

  func accepts(_ request: RepositoryImageDuplicateRequest) -> Bool {
    session.accepts(request) && session.matches(store.activeProfile)
      && !store.imageWorkbench.isProcessingBatch
  }
}

struct RepositoryImageConsolidationChoice: Identifiable {
  let id = UUID()
  let group: RepositoryImageDuplicateReport.Group
  let target: RepositoryImageAsset
}

struct RepositoryImageConsolidationReview: View {
  let actions: RepositoryImageDuplicateActions
  let request: RepositoryImageDuplicateRequest
  let choice: RepositoryImageConsolidationChoice
  @Environment(\.dismiss) private var dismiss
  @State private var plan: RepositoryImageConsolidation?
  @State private var selected: Set<UUID> = []
  @State private var submitted: Set<UUID>?
  @State private var errorMessage: String?

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      Text("统一重复图片引用").font(.workbenchPageTitle)
      Text(verbatim: choice.target.repositoryPath)
        .font(.workbenchBody.monospaced()).textSelection(.enabled)
      Text("仅更新勾选文章的已登记附件和可确认的正文图片。先保存恢复版本，保留全部原文件。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if let errorMessage {
        Text(errorMessage).foregroundStyle(WorkbenchTheme.risk)
      } else if let plan, submitted == nil {
        preview(plan)
      } else {
        ProgressView("正在核对图片和文章…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Spacer(minLength: 0)
      HStack {
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("确认统一引用") { submitted = selected }
          .disabled(selected.isEmpty || submitted != nil || errorMessage != nil)
          .accessibilityIdentifier("repository-image-consolidate-confirm")
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 560, idealWidth: 650, minHeight: 370, idealHeight: 490)
    .accessibilityIdentifier("repository-image-consolidate-review")
    .task(id: submitted) {
      do {
        guard actions.accepts(request) else { throw AssetReferenceRepairError.stalePreview }
        if let submitted, let plan {
          let persisted = try await actions.store.applyRepositoryImageConsolidation(
            plan, selected: submitted, isCurrent: { actions.accepts(request) })
          actions.store.imageWorkbench.setActionMessage(
            persisted
              ? String(localized: "已统一所选文章的图片引用，原文件均已保留。")
              : String(localized: "图片引用已修改，但保存未完成。请重试保存或从版本历史恢复。"))
          actions.session.refreshRequestID = UUID()
          dismiss()
        } else {
          let result = try await actions.store.previewRepositoryImageConsolidation(
            group: choice.group, keeping: choice.target.repositoryPath,
            inventory: request.inventory)
          guard actions.accepts(request), !Task.isCancelled else { return }
          plan = result
        }
      } catch {
        if !Task.isCancelled { errorMessage = error.localizedDescription }
      }
    }
  }

  @ViewBuilder
  private func preview(_ plan: RepositoryImageConsolidation) -> some View {
    if plan.skipped > 0 || plan.edits.isEmpty {
      Text("隐私文章、未保存的输入、外部图片和无法确定目标的引用已跳过。")
        .font(.workbenchSupporting)
        .foregroundStyle(WorkbenchTheme.warning)
    }
    if plan.edits.isEmpty {
      Text("没有可安全统一的图片引用。")
    } else {
      let ids = Set(plan.edits.map(\.id))
      Button(selected == ids ? String(localized: "取消全选") : String(localized: "全选")) {
        selected = selected == ids ? [] : ids
      }.buttonStyle(.link)
      List(plan.edits) { row in
        Toggle(
          isOn: Binding(
            get: { selected.contains(row.id) },
            set: { value in
              if value { selected.insert(row.id) } else { selected.remove(row.id) }
            })
        ) {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
            HStack {
              Text(verbatim: row.title).font(.workbenchBody.weight(.medium))
              Spacer()
              if row.isCover { Text("封面") }
              Text("正文图片引用")
              Text(row.imageCount.formatted()).monospacedDigit()
            }
            Text(verbatim: row.oldPath).font(.workbenchMetadata.monospaced())
          }
        }
        .toggleStyle(.checkbox)
      }
    }
  }
}
