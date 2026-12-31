import AppKit
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

enum ImageWorkbenchBatchAction: Identifiable {
  case fillMetadata
  case file(ImageBatchOperation)

  static let allActions: [ImageWorkbenchBatchAction] = [
    .fillMetadata,
    .file(.optimizeJPEG),
    .file(.convertWebP),
    .file(.optimizeSVG),
    .file(.resizeLargeImages),
    .file(.removePrivacyMetadata),
  ]

  var id: String {
    switch self {
    case .fillMetadata: "fill-metadata"
    case .file(.optimizeJPEG): "optimize-jpeg"
    case .file(.convertWebP): "convert-webp"
    case .file(.optimizeSVG): "optimize-svg"
    case .file(.resizeLargeImages): "resize-large-images"
    case .file(.removePrivacyMetadata): "remove-privacy-metadata"
    case .file(.cropCover16By9): "crop-cover-16-9"
    }
  }

  var title: String {
    switch self {
    case .fillMetadata: String(localized: "补全 alt/caption")
    case .file(let operation): operation.progressTitle
    }
  }

  var shortDescription: String {
    switch self {
    case .fillMetadata: String(localized: "填写缺失的替代文本和图片说明")
    case .file(.optimizeJPEG): String(localized: "减小 JPEG 文件体积")
    case .file(.convertWebP): String(localized: "生成 WebP 并更新文章引用")
    case .file(.optimizeSVG): String(localized: "精简 SVG 中的冗余内容")
    case .file(.resizeLargeImages): String(localized: "缩小超过建议尺寸的图片")
    case .file(.cropCover16By9): String(localized: "生成适合社交分享的封面副本")
    case .file(.removePrivacyMetadata):
      String(localized: "只生成脱敏副本，并清除定位、设备、作者等嵌入元数据")
    }
  }

  var isMetadataFill: Bool {
    if case .fillMetadata = self { return true }
    return false
  }

  var isPrivacyMetadataRemoval: Bool {
    if case .file(.removePrivacyMetadata) = self { return true }
    return false
  }

  var systemImage: String {
    switch self {
    case .fillMetadata: "text.badge.checkmark"
    case .file(.optimizeJPEG): "photo.stack"
    case .file(.convertWebP): "arrow.triangle.2.circlepath"
    case .file(.optimizeSVG): "slider.horizontal.3"
    case .file(.resizeLargeImages): "arrow.down.right.and.arrow.up.left"
    case .file(.cropCover16By9): "crop"
    case .file(.removePrivacyMetadata): "hand.raised"
    }
  }

  var accessibilityIdentifier: String {
    "image-action-\(id)"
  }

  var outputDescription: String {
    switch self {
    case .fillMetadata:
      return String(localized: "补全所选图片缺失的 alt 和 caption，并同步正文中的空图片替代文本。")
    case .file(.optimizeJPEG):
      return String(localized: "生成优化后的 JPEG 副本，保留 JPEG 格式。")
    case .file(.convertWebP):
      return String(localized: "生成 WebP 副本，并把草稿图片引用更新为 WebP。")
    case .file(.optimizeSVG):
      return String(localized: "生成精简后的 SVG 副本，保留 SVG 格式。")
    case .file(.resizeLargeImages):
      return String(localized: "按原格式生成缩小尺寸的图片副本。")
    case .file(.cropCover16By9):
      return String(localized: "生成 16:9 的封面副本。")
    case .file(.removePrivacyMetadata):
      return String(localized: "只生成脱敏副本，并清除定位、设备、作者等嵌入元数据；不会覆盖原图。")
    }
  }

  var estimatedSavingRatio: Double {
    switch self {
    case .fillMetadata: 0
    case .file(.optimizeJPEG): 0.18
    case .file(.convertWebP): 0.28
    case .file(.optimizeSVG): 0.12
    case .file(.resizeLargeImages): 0.35
    case .file(.cropCover16By9): 0.20
    case .file(.removePrivacyMetadata): 0
    }
  }

  func targetCount(in summary: ImageWorkbenchSiteSummary) -> Int {
    switch self {
    case .fillMetadata:
      summary.draftSummaries.reduce(0) { result, draft in
        result + draft.items.filter { $0.missingAltText || $0.missingCaption }.count
      }
    case .file(.optimizeJPEG): summary.optimizableJPEGCount
    case .file(.convertWebP): summary.webPConvertibleCount
    case .file(.optimizeSVG): summary.optimizableSVGCount
    case .file(.resizeLargeImages): summary.resizableImageCount
    case .file(.cropCover16By9): 0
    case .file(.removePrivacyMetadata): summary.sensitiveMetadataCount
    }
  }

  func includes(_ item: ImageWorkbenchItem) -> Bool {
    switch self {
    case .fillMetadata:
      return item.missingAltText || item.missingCaption
    case .file(.optimizeJPEG):
      return item.canOptimizeJPEG
    case .file(.convertWebP):
      return item.canConvertToWebP
    case .file(.optimizeSVG):
      return item.canOptimizeSVG
    case .file(.resizeLargeImages):
      return item.canResizeImage
    case .file(.cropCover16By9):
      return item.isCover
    case .file(.removePrivacyMetadata):
      return item.hasSensitiveMetadata
    }
  }
}

struct ImageBatchAffectedItemID: Hashable {
  let draftID: UUID
  let attachmentID: UUID
}

struct ImageBatchAffectedItem: Identifiable {
  let draftID: UUID
  let draftTitle: String
  let item: ImageWorkbenchItem

  var id: ImageBatchAffectedItemID {
    ImageBatchAffectedItemID(draftID: draftID, attachmentID: item.attachmentID)
  }

  var detail: String {
    var parts: [String] = []
    if item.missingAltText { parts.append(String(localized: "缺 alt")) }
    if item.missingCaption { parts.append(String(localized: "缺 caption")) }
    if item.byteSize > 0 {
      parts.append(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
    }
    if let dimensions = item.dimensions {
      parts.append("\(dimensions.width)×\(dimensions.height)")
    }
    return parts.joined(separator: " · ")
  }
}

struct ImageBatchOperationPreview: Identifiable {
  let id = UUID()
  let action: ImageWorkbenchBatchAction
  let affectedItems: [ImageBatchAffectedItem]
  var context: ImageBatchPreviewContext? = nil
  var excludedFileCount: Int = 0
}

struct ImageBatchOperationPreviewView: View {
  let preview: ImageBatchOperationPreview
  let isCurrent: () -> Bool
  let cancel: () -> Void
  let confirm: ([UUID: Set<UUID>]) -> Void
  @State private var selectedItemIDs: Set<ImageBatchAffectedItemID>
  @State private var comparingJPEG: ImageBatchAffectedItem?

  init(
    preview: ImageBatchOperationPreview,
    isCurrent: @escaping () -> Bool,
    cancel: @escaping () -> Void,
    confirm: @escaping ([UUID: Set<UUID>]) -> Void
  ) {
    self.preview = preview
    self.isCurrent = isCurrent
    self.cancel = cancel
    self.confirm = confirm
    _selectedItemIDs = State(initialValue: Set(preview.affectedItems.map(\.id)))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 4) {
        Label(
          String(format: String(localized: "确认%@"), preview.action.title),
          systemImage: preview.action.systemImage
        )
        .font(.workbenchTitle3.weight(.semibold))
        Text("逐项核对影响文章和图片；取消勾选即可排除单张图片。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
        if preview.excludedFileCount > 0 {
          Text("另有 \(preview.excludedFileCount) 个所选文件未登记或不符合此操作，已排除。")
            .font(.workbenchBody).foregroundStyle(.workbenchSecondary)
            .accessibilityIdentifier("image-batch-preview-excluded")
        }
      }

      LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
        MetricTile(title: "影响文章", value: "\(selectedDraftCount)", systemImage: "doc.text")
        MetricTile(
          title: "影响图片", value: "\(selectedItems.count)", systemImage: "photo.on.rectangle")
        MetricTile(
          title: preview.action.isMetadataFill
            ? "待补字段"
            : preview.action.isPrivacyMetadataRemoval ? "隐私字段" : "预计节省",
          value: preview.action.isMetadataFill
            ? "\(selectedMetadataFieldCount)"
            : preview.action.isPrivacyMetadataRemoval
              ? "\(selectedSensitiveMetadataCount)"
              : ByteCountFormatter.string(fromByteCount: estimatedSavedBytes, countStyle: .file),
          systemImage: preview.action.isMetadataFill
            ? "text.below.photo"
            : preview.action.isPrivacyMetadataRemoval ? "hand.raised" : "arrow.down.circle"
        )
      }

      HStack {
        Text("影响明细")
          .font(.workbenchHeadline)
        Spacer()
        Button("全选") {
          selectedItemIDs = Set(preview.affectedItems.map(\.id))
        }
        .disabled(selectedItemIDs.count == preview.affectedItems.count)
        .accessibilityIdentifier("image-batch-preview-select-all")
        Button("全部排除") {
          selectedItemIDs.removeAll()
        }
        .disabled(selectedItemIDs.isEmpty)
        .accessibilityIdentifier("image-batch-preview-exclude-all")
      }

      List(preview.affectedItems) { affected in
        HStack {
          Toggle(isOn: selectionBinding(for: affected.id)) {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: "photo")
                .foregroundStyle(.workbenchSecondary)
                .frame(width: 16)
              VStack(alignment: .leading, spacing: 3) {
                Text(affected.item.originalFilename)
                  .font(.workbenchBody.weight(.medium))
                  .workbenchTruncatedIdentity(affected.item.originalFilename)
                Text(affected.draftTitle)
                  .font(.workbenchSupporting)
                  .foregroundStyle(.workbenchSecondary)
                  .workbenchTruncatedTitle(affected.draftTitle)
                if !affected.detail.isEmpty {
                  Text(affected.detail)
                    .font(.workbenchSupporting)
                    .foregroundStyle(.workbenchSecondary)
                }
              }
            }
          }
          .toggleStyle(.checkbox)
          .accessibilityIdentifier(
            "image-batch-preview-item-\(affected.draftID)-\(affected.item.attachmentID)")
          if case .file(.optimizeJPEG) = preview.action {
            Spacer()
            Button("压缩对比") { comparingJPEG = affected }
              .buttonStyle(.borderless)
              .accessibilityValue(affected.item.originalFilename)
              .accessibilityIdentifier(
                "image-jpeg-preview-\(affected.draftID)-\(affected.item.attachmentID)")
          }
        }
      }
      .frame(minHeight: 230, idealHeight: 300)
      .sheet(item: $comparingJPEG) { affected in
        JPEGComparisonView(
          sourcePath: affected.item.sourceFilePath, name: affected.item.originalFilename,
          height: 300, isCurrent: isCurrent, close: { comparingJPEG = nil }
        )
        .padding(WorkbenchSpacing.page)
        .frame(width: 720)
      }

      GroupBox(String(localized: "输出与恢复")) {
        VStack(alignment: .leading, spacing: 6) {
          Text(preview.action.outputDescription)
          Label("开始前会为每篇受影响文章创建“批处理前”版本点。", systemImage: "clock.arrow.circlepath")
          Label("文件处理期间可以取消；未应用的临时文件会被清理。", systemImage: "xmark.circle")
        }
        .font(.workbenchSupporting)
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      HStack {
        Button("取消", action: cancel)
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("image-batch-preview-cancel")
        Spacer()
        Button {
          confirm(selectionByDraft)
        } label: {
          Label(
            String(format: String(localized: "确认并开始（%d 张）"), selectedItems.count),
            systemImage: "play.fill"
          )
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(selectedItemIDs.isEmpty || comparingJPEG != nil)
        .accessibilityIdentifier("image-batch-preview-confirm")
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 640, idealWidth: 720, minHeight: 620, idealHeight: 720)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("图片批处理影响预览")
    .accessibilityIdentifier("image-batch-preview")
  }

  private var selectedItems: [ImageBatchAffectedItem] {
    preview.affectedItems.filter { selectedItemIDs.contains($0.id) }
  }

  private var selectedDraftCount: Int {
    Set(selectedItems.map(\.draftID)).count
  }

  private var selectedMetadataFieldCount: Int {
    selectedItems.reduce(0) { count, affected in
      count + (affected.item.missingAltText ? 1 : 0) + (affected.item.missingCaption ? 1 : 0)
    }
  }

  private var selectedSensitiveMetadataCount: Int {
    selectedItems.filter(\.item.hasSensitiveMetadata).count
  }

  private var estimatedSavedBytes: Int64 {
    let selectedBytes = selectedItems.reduce(Int64(0)) { $0 + max(0, $1.item.byteSize) }
    return Int64(Double(selectedBytes) * preview.action.estimatedSavingRatio)
  }

  private var selectionByDraft: [UUID: Set<UUID>] {
    Dictionary(grouping: selectedItems, by: \.draftID)
      .mapValues { Set($0.map(\.item.attachmentID)) }
  }

  private func selectionBinding(for itemID: ImageBatchAffectedItemID) -> Binding<Bool> {
    Binding(
      get: { selectedItemIDs.contains(itemID) },
      set: { isSelected in
        if isSelected {
          selectedItemIDs.insert(itemID)
        } else {
          selectedItemIDs.remove(itemID)
        }
      }
    )
  }
}

struct AssetCleanupConfirmationSheet: View {
  @Environment(\.dismiss) private var dismiss
  let items: [AssetResourceItem]
  let onConfirm: () -> Void
  let onCancel: () -> Void

  private var representativeItems: [AssetResourceItem] {
    Array(items.prefix(5))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("确认移入废纸篓？", systemImage: "trash")
        .font(.workbenchHeadline)

      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Image(systemName: "arrow.uturn.backward.circle.fill")
            .foregroundStyle(WorkbenchTheme.success)
          Text("清空废纸篓前可在 macOS 废纸篓恢复")
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(WorkbenchTheme.success)
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.tight)
        .background(
          WorkbenchTheme.success.opacity(0.12),
          in: Capsule()
        )

        Text("以下 \(items.count) 个资源在扫描范围内未发现静态引用。动态引用和未扫描文件仍可能使用它们；请确认后再移入废纸篓。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text("待清理代表性文件预览（前 \(representativeItems.count) 项）：")
          .font(.workbenchMetadata.weight(.semibold))

        VStack(alignment: .leading, spacing: 6) {
          ForEach(representativeItems) { item in
            HStack(spacing: 8) {
              AssetResourcePreviewIcon(
                imageURL: item.kind == .image ? URL(fileURLWithPath: item.absoluteFilePath) : nil,
                systemImage: item.kind.systemImage)

              VStack(alignment: .leading, spacing: 1) {
                Text(item.filename)
                  .font(.workbenchMetadata.weight(.medium))
                  .lineLimit(1)
                Text(item.repositoryPath)
                  .font(.workbenchMetadata.monospaced())
                  .foregroundStyle(.workbenchSecondary)
                  .lineLimit(1)
              }

              Spacer(minLength: 8)

              Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(.workbenchSecondary)
            }
            .padding(WorkbenchSpacing.icon)
            .background(
              WorkbenchBackgroundStyle.control,
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            )
          }

          if items.count > representativeItems.count {
            Text(
              String(
                format: String(localized: "…以及另外 %lld 个未列出的资源文件。"),
                Int64(items.count - representativeItems.count)
              )
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .padding(.leading, WorkbenchSpacing.tight)
          }
        }
      }

      Spacer(minLength: 0)

      HStack {
        Button("取消", role: .cancel) {
          onCancel()
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        Spacer()
        Button(role: .destructive) {
          onConfirm()
          dismiss()
        } label: {
          Label("移入废纸篓（\(items.count) 个）", systemImage: "trash")
        }
        .workbenchProminentActionStyle(tint: WorkbenchTheme.risk)
        .accessibilityIdentifier("asset-manager-cleanup-confirm")
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 480, idealWidth: 540, minHeight: 380, idealHeight: 460)
    .accessibilityLabel("资源清理确认")
  }
}

struct AssetResourceManagerRow: View {
  let item: AssetResourceItem

  var body: some View {
    HStack(spacing: 10) {
      AssetResourcePreviewIcon(
        imageURL: item.kind == .image ? URL(fileURLWithPath: item.absoluteFilePath) : nil,
        systemImage: item.kind.systemImage)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.filename)
          .font(.workbenchBody.weight(.medium))
          .workbenchTruncatedIdentity(item.filename)
        Text(item.repositoryPath)
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
          .workbenchTruncatedIdentity(item.repositoryPath)
      }
      Spacer(minLength: 8)
      VStack(alignment: .trailing, spacing: 2) {
        Text(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))
          .font(.workbenchMetadata.monospacedDigit())
        if let dimensions = item.dimensions {
          Text(dimensions.workbenchDimensionText)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        } else {
          Text(item.kind.workbenchLocalizedDisplayName)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .contextMenu {
      Button {
        NSWorkspace.shared.activateFileViewerSelecting([
          URL(fileURLWithPath: item.absoluteFilePath)
        ])
      } label: {
        Label("在访达中显示", systemImage: "folder")
      }
      Button {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.repositoryPath, forType: .string)
      } label: {
        Label("复制仓库路径", systemImage: "doc.on.doc")
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(item.filename)
    .accessibilityValue(
      "\(item.kind.workbenchLocalizedDisplayName)，\(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))，\(item.references.count) 个已识别引用"
    )
  }
}

extension ImageWorkbenchView {
  func importRepositoryImages(
    _ urls: [URL], folder: String, inventory: RepositoryImageInventory, sanitizeMetadata: Bool
  ) {
    let profile = store.activeProfile
    let source = RepositoryImageInventorySource(profile)
    guard !importing, session.matches(source: source) else { return }
    importing = true
    session.importReport = nil
    Task { @MainActor in
      defer { importing = false }
      var items: [RepositoryImageImportReport.Item] = []
      var seen: Set<URL> = []
      for url in urls {
        guard !Task.isCancelled, source == RepositoryImageInventorySource(store.activeProfile),
          session.matches(source: source)
        else { return }
        let repeated = !seen.insert(url.standardizedFileURL).inserted
        let item = await Task.detached(priority: .utility) {
          RepositoryImageInventoryService().importImageItem(
            url, folder: folder, inventory: inventory, profile: profile,
            sanitizeMetadata: sanitizeMetadata, repeated: repeated)
        }.value
        items.append(item)
      }
      guard source == RepositoryImageInventorySource(store.activeProfile),
        session.matches(source: source)
      else { return }
      let report = RepositoryImageImportReport(items: items)
      session.importReport = report
      if report.imported > 0 { await refreshRepositoryInventory() }
    }
  }
}
