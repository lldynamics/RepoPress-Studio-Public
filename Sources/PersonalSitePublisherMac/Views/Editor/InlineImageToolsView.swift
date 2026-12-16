import AppKit
import PublishingDomainContracts
import PublishingMarkdownCore
import PublishingWorkbenchCore
import SwiftUI

struct InlineImageToolsView: View {
  let target: MarkdownInlineImageTarget
  let draftID: UUID
  let store: WorkbenchStore
  let commandTarget: MarkdownEditorCommandTarget
  @ObservedObject private var images: WorkbenchImageWorkbenchFeatureFacade
  @State private var altText: String
  @State private var showsAlt = false
  @State private var showsLayout = false
  @State private var showsJPEGPreview = false
  @State private var alignment: MarkdownImageSource.Alignment
  @State private var width: Int
  @State private var message = ""
  @State private var generation: Task<Void, Never>?
  @State private var isGenerating = false
  @State private var ownsBatch = false
  @State private var didCopyMarkdown = false

  init(
    target: MarkdownInlineImageTarget, draftID: UUID, store: WorkbenchStore,
    commandTarget: MarkdownEditorCommandTarget
  ) {
    self.target = target
    self.draftID = draftID
    self.store = store
    self.commandTarget = commandTarget
    _images = ObservedObject(wrappedValue: store.imageWorkbench)
    _altText = State(initialValue: target.source.altText)
    _alignment = State(initialValue: target.source.alignment ?? .center)
    _width = State(initialValue: target.source.widthPercent ?? 100)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Text(target.attachment?.originalFilename ?? target.source.reference)
          .font(.workbenchMetadata).lineLimit(1).truncationMode(.middle)
        Spacer()
        Button {
          let snippet = "![\(normalizedAlt)](\(target.source.reference))"
          ClipboardWriter.copy(
            snippet,
            successMessage: String(localized: "已复制图片 Markdown 引用。")
          ) { _ in
            didCopyMarkdown = true
          }
        } label: {
          Label(
            didCopyMarkdown ? "已复制" : "复制引用",
            systemImage: didCopyMarkdown ? "checkmark" : "doc.on.doc"
          )
          .font(.workbenchMetadata)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("inline-image-copy-markdown")

        Button {
          commandTarget.closeInlineImageTools()
        } label: {
          Image(systemName: "xmark")
        }
        .buttonStyle(.borderless).accessibilityLabel(Text("关闭图片工具"))
        .keyboardShortcut(.cancelAction)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: WorkbenchSpacing.control) {
          primaryTools
          secondaryTools
        }.fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          HStack(spacing: WorkbenchSpacing.control) { primaryTools }
          HStack(spacing: WorkbenchSpacing.control) { secondaryTools }
        }
      }
      .disabled(isGenerating || images.isProcessingBatch)
      .controlSize(.small)

      if showsJPEGPreview, let attachment = target.attachment {
        JPEGComparisonView(
          sourcePath: attachment.sourceFilePath, name: attachment.originalFilename,
          height: 150, isCurrent: current, close: { showsJPEGPreview = false })
      }
      if showsLayout { layoutControls }
      if showsAlt { altControls }
      if isGenerating || (ownsBatch && images.isProcessingBatch) {
        HStack {
          ProgressView().controlSize(.small)
          Text(isGenerating ? String(localized: "正在生成图片描述…") : (images.actionMessage ?? ""))
            .font(.workbenchMetadata)
          Button("取消") {
            generation?.cancel()
            if ownsBatch { images.cancelBatchProcessing() }
          }
        }
      }
      if !message.isEmpty {
        Text(message).font(.workbenchMetadata).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if target.attachment == nil {
        Text("此图片未登记为文章附件；可修改描述和布局，文件处理需先导入图片。")
          .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      }
      if !showsAlt {
        Button("编辑 Alt 文本") { showsAlt = true }.buttonStyle(.link)
      }
    }
    .padding(WorkbenchSpacing.card)
    .frame(width: 520)
    .onExitCommand { commandTarget.closeInlineImageTools() }
    .onDisappear { generation?.cancel() }
    .onChange(of: images.isProcessingBatch) { _, running in
      if running { showsJPEGPreview = false }
      if ownsBatch && !running {
        message = images.actionMessage ?? ""
        ownsBatch = false
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("图片工具"))
    .accessibilityIdentifier("inline-image-tools")
  }

  @ViewBuilder private var primaryTools: some View {
    tool("设为封面", icon: "star", action: setCover).disabled(target.attachment == nil)
    tool("AI 描述", icon: "sparkles", action: generateAlt).disabled(target.attachment == nil)
      .help("AI 生成 Alt 描述")
    Menu {
      Button("预览 JPEG 压缩效果") {
        guard current() else { return }
        showsLayout = false
        showsAlt = false
        showsJPEGPreview = true
      }
      .accessibilityIdentifier("inline-image-preview-jpeg")
      Button("压缩 JPEG") { process(.optimizeJPEG) }
      Button("转换 WebP") { process(.convertWebP) }
      Button("优化 SVG") { process(.optimizeSVG) }
    } label: {
      Label("压缩", systemImage: "arrow.down.right.and.arrow.up.left")
    }
    .disabled(target.attachment == nil)
  }

  @ViewBuilder private var secondaryTools: some View {
    tool("清理 EXIF", icon: "eye.slash") { process(.removePrivacyMetadata) }
      .disabled(target.attachment == nil)
    tool("对齐/宽度", icon: "arrow.left.and.right") { showsLayout.toggle() }
  }

  private var layoutControls: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Divider()
      HStack {
        Picker("对齐", selection: $alignment) {
          Text("左对齐").tag(MarkdownImageSource.Alignment.left)
          Text("居中").tag(MarkdownImageSource.Alignment.center)
          Text("右对齐").tag(MarkdownImageSource.Alignment.right)
        }
        Picker("宽度", selection: $width) {
          ForEach([25, 50, 75, 100], id: \.self) { value in Text("\(value)%").tag(value) }
        }
      }
      HStack {
        Button("恢复 Markdown 图片") { applySource(width: nil, alignment: nil) }
        Spacer()
        Button("应用布局") { applySource(width: width, alignment: alignment) }
      }
      Text("布局使用 HTML 图片标签；发布效果取决于站点主题是否允许 HTML。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
    }.disabled(isGenerating || images.isProcessingBatch)
  }

  private var altControls: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Divider()
      HStack(alignment: .top, spacing: WorkbenchSpacing.icon) {
        TextField("Alt 文本", text: $altText, axis: .vertical)
          .textFieldStyle(.roundedBorder).lineLimit(2...4)
          .accessibilityLabel(Text("图片 Alt 文本"))
        if !altText.isEmpty {
          Button {
            altText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("清空 Alt 文本")
          .accessibilityIdentifier("inline-image-alt-clear")
        }
      }
      Button("采用描述") {
        applySource(
          width: target.source.widthPercent, alignment: target.source.alignment, updatesAlt: true)
      }.disabled(isGenerating || images.isProcessingBatch)
    }
  }

  private func tool(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) { Label(title, systemImage: icon) }.buttonStyle(.borderless)
  }

  private func current() -> Bool {
    guard commandTarget.isCurrentInlineImage(target, draftID: draftID),
      let draft = store.draft(for: draftID),
      target.attachment.map({ draft.attachments.contains($0) }) ?? true
    else {
      message = String(localized: "文章或图片已变化，请重新点击图片。")
      return false
    }
    return true
  }

  private func setCover() {
    guard current(), let attachment = target.attachment else { return }
    if store.updateInlineImageMetadata(draftID: draftID, attachment: attachment, setCover: true) {
      commandTarget.closeInlineImageTools()
    } else {
      message = String(localized: "文章或图片已变化，请重新点击图片。")
    }
  }

  private func process(_ operation: ImageBatchOperation) {
    guard current(), let attachment = target.attachment else { return }
    if operation == .convertWebP && !SiteImageWorkbenchService.supportsWebPEncoding {
      message = String(localized: "本机缺少 WebP 编码器，可先使用 JPEG 压缩。")
      return
    }
    ownsBatch = store.processInlineImage(operation, draftID: draftID, attachment: attachment)
    message = images.actionMessage ?? ""
  }

  private func generateAlt() {
    guard current(), let attachment = target.attachment, !isGenerating else { return }
    isGenerating = true
    message = String(localized: "仅发送所选图片给已授权的 AI 服务；生成后可编辑并采用。")
    generation = Task { @MainActor in
      defer {
        isGenerating = false
        generation = nil
      }
      do {
        let suggestion = try await store.generateInlineImageAlt(
          draftID: draftID, attachment: attachment)
        try Task.checkCancellation()
        guard current() else { return }
        altText = suggestion
        showsAlt = true
        message = String(localized: "描述尚未写入文章，请核对后采用。")
      } catch is CancellationError {
        message = String(localized: "图片描述请求已取消或文章已变化。")
      } catch { message = error.localizedDescription }
    }
  }

  private func applySource(
    width: Int?, alignment: MarkdownImageSource.Alignment?, updatesAlt: Bool = false
  ) {
    guard current() else { return }
    let source = MarkdownImageSource(
      reference: target.source.reference,
      altText: updatesAlt ? normalizedAlt : target.source.altText,
      title: target.source.title, widthPercent: width, alignment: alignment)
    let applied = commandTarget.applyInlineImageSource(source, target: target, draftID: draftID) {
      guard updatesAlt, let attachment = target.attachment else { return true }
      return updateAltMetadata(normalizedAlt, replacing: attachment)
    }
    if !applied { message = String(localized: "文章或图片已变化，请重新点击图片。") }
  }

  private var normalizedAlt: String {
    altText.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(
      separator: " ")
  }

  @discardableResult
  private func updateAltMetadata(_ value: String, replacing attachment: DraftAttachment) -> Bool {
    guard store.updateInlineImageMetadata(draftID: draftID, attachment: attachment, altText: value),
      let updated = store.draft(for: draftID)?.attachments.first(where: { $0.id == attachment.id })
    else { return false }
    commandTarget.inlineImageUndoManager?.registerUndo(withTarget: commandTarget) { _ in
      updateAltMetadata(attachment.altText, replacing: updated)
    }
    return true
  }
}
