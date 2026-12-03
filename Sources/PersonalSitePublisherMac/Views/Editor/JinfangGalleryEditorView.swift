import PublishingMarkdownCore
import SwiftUI

struct JinfangGalleryArrangementButton: View {
  let draftID: UUID
  let isEnabled: Bool
  let makeSession: () -> JinfangGalleryEditorSession?
  let onApply: (JinfangGalleryEditorSession) async -> Bool
  let onPreview: (UUID) -> Void
  @State private var session: JinfangGalleryEditorSession?
  @State private var previewHandoff = JinfangGalleryPreviewHandoff()

  var body: some View {
    Button {
      session = makeSession()
    } label: {
      Label("图集编排", systemImage: "photo.on.rectangle.angled")
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .disabled(!isEnabled)
    .help("拖动图片调整顺序、编辑图注或批量添加图片。")
    .accessibilityIdentifier("markdown-gallery-arrange")
    .sheet(
      item: $session,
      onDismiss: {
        if let target = previewHandoff.take(afterDismissingFor: draftID) {
          onPreview(target)
        }
      }
    ) { model in
      JinfangGalleryEditorView(model: model, onApply: onApply) { preview in
        if preview {
          previewHandoff.request(for: model.snapshot.draftID)
        } else {
          previewHandoff.cancel()
        }
        session = nil
      }
    }
    .onChange(of: draftID) { _, _ in
      session?.close()
      session = nil
      previewHandoff.cancel()
    }
  }
}

struct JinfangGalleryEditorView: View {
  @ObservedObject var model: JinfangGalleryEditorSession
  let onApply: (JinfangGalleryEditorSession) async -> Bool
  let onFinish: (Bool) -> Void
  @State private var isFileDropTargeted = false
  @State private var draggedImageID: UUID?
  @State private var dragTarget: JinfangGalleryDragTarget?
  @State private var dragGeometry = JinfangGalleryDragGeometry()
  private let dragCoordinateSpace = "jinfang-gallery-scroll-viewport"
  private let columns = [GridItem(.adaptive(minimum: 230, maximum: 320), spacing: 16)]

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("图集编排").font(.workbenchPageTitle)
          let countText = model.images.count.formatted()
          Text(
            model.images.isEmpty
              ? model.snapshot.title
              : "\(model.snapshot.title) · \(countText) 张"
          )
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
        }
        Spacer()
        if model.isBusy { ProgressView().controlSize(.small) }
        Button {
          Task { @MainActor in
            let urls = await ImageSelectionPanel.chooseImages()
            model.importImages(urls)
          }
        } label: {
          Label("添加图片…", systemImage: "photo.badge.plus")
        }
        .disabled(model.isBusy)
        .accessibilityIdentifier("gallery-add-images")
      }
      Text("拖动缩略图调整顺序，也可使用前移、后移按钮。图注显示在照片下方；正文和文章信息会保留。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        LazyVGrid(columns: columns, alignment: .leading, spacing: WorkbenchSpacing.content) {
          ForEach(Array(model.images.enumerated()), id: \.element.id) { index, image in
            tile(image, index: index)
          }
        }
        .padding(WorkbenchSpacing.tight)
        if model.images.count > 1 {
          Text("移到最后")
            .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
            .background(
              dragTarget == .end
                ? Color.accentColor.opacity(WorkbenchOpacity.accentBackground) : Color.clear,
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            )
            .overlay {
              if dragTarget == .end {
                RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
                  .strokeBorder(Color.accentColor, lineWidth: 2)
              }
            }
            .background {
              GeometryReader { geometry in
                Color.clear.preference(
                  key: JinfangGalleryDragGeometryPreference.self,
                  value: JinfangGalleryDragGeometry(
                    endZone: geometry.frame(in: .named(dragCoordinateSpace))))
              }
            }
            .accessibilityIdentifier("gallery-reorder-end-target")
        }
        VStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "photo.badge.plus")
            .font(.system(size: WorkbenchIconSize.section))
            .foregroundStyle(.workbenchSecondary)
          Text("将多张图片拖到这里添加")
            .font(.workbenchBody)
          if model.images.isEmpty {
            Text("当前没有可整理的独立图片。内联图片、HTML 和代码中的图片会保留在源码中。")
              .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 92)
        .background(
          isFileDropTargeted
            ? AnyShapeStyle(Color.accentColor.opacity(WorkbenchOpacity.selectionBackground))
            : WorkbenchBackgroundStyle.subtle,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        )
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
          guard !model.isBusy else { return false }
          model.importImages(urls.filter(\.isFileURL))
          return true
        } isTargeted: {
          isFileDropTargeted = $0
        }
        .accessibilityIdentifier("gallery-image-drop-zone")
      }
      .coordinateSpace(name: dragCoordinateSpace)
      .scrollDisabled(draggedImageID != nil)
      .onPreferenceChange(JinfangGalleryDragGeometryPreference.self) { dragGeometry = $0 }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      if let message = model.message {
        Text(message).font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.risk)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("gallery-edit-message")
      }
      Divider()
      HStack {
        Button("取消", role: .cancel) { onFinish(false) }
          .keyboardShortcut(.cancelAction).disabled(model.isBusy)
        Spacer()
        Button("应用并在浏览器预览") { apply(preview: true) }
          .disabled(model.isBusy)
          .accessibilityIdentifier("gallery-apply-preview")
        Button("应用") { apply(preview: false) }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(model.isBusy || !model.hasChanges)
          .accessibilityIdentifier("gallery-apply")
      }
    }
    .padding(WorkbenchSpacing.page)
    .workbenchSheetSize(.wide)
    .interactiveDismissDisabled(model.isBusy)
    .onExitCommand {
      if !model.isBusy {
        onFinish(false)
      }
    }
    .onDisappear { model.close() }
    .accessibilityIdentifier("gallery-arrangement-sheet")
  }

  private func tile(_ image: JinfangGalleryDocument.Image, index: Int) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Group {
        if let url = model.thumbnailURL(for: image) {
          WorkbenchThumbnailView(fileURL: url, maxPixelSize: 640)
        } else {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
            .fill(WorkbenchBackgroundStyle.subtle)
            .overlay {
              Image(systemName: "photo")
                .font(.system(size: WorkbenchIconSize.hero))
                .foregroundStyle(.workbenchSecondary)
            }
        }
      }
      .frame(height: 150).clipped()
      .contentShape(Rectangle())
      .highPriorityGesture(thumbnailDrag(for: image.id))
      .overlay(alignment: .topTrailing) {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
          .font(.system(size: WorkbenchIconSize.inline, weight: .semibold))
          .padding(WorkbenchSpacing.icon)
          .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
          )
          .padding(WorkbenchSpacing.icon)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      .opacity(draggedImageID == image.id ? 0.55 : 1)
      .accessibilityLabel(String(localized: "照片 \(index + 1)"))
      .accessibilityHint("拖动以调整照片顺序")
      HStack {
        Text(String(localized: "照片 \(index + 1)")).font(.workbenchCardTitle)
        Spacer()
        Button {
          model.move(image.id, by: -1)
        } label: {
          Image(systemName: "arrow.left")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(index == 0 || model.isBusy)
        .help("前移").accessibilityLabel("前移照片")
        Button {
          model.move(image.id, by: 1)
        } label: {
          Image(systemName: "arrow.right")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(index == model.images.count - 1 || model.isBusy)
        .help("后移").accessibilityLabel("后移照片")
      }
      let captionValue =
        model.images.first(where: { $0.id == image.id })?.caption ?? image.caption
      HStack(alignment: .top, spacing: WorkbenchSpacing.icon) {
        TextField(
          "图注",
          text: Binding(
            get: { captionValue },
            set: { value in
              if let target = model.images.firstIndex(where: { $0.id == image.id }) {
                model.images[target].caption = value
              }
            }
          ), axis: .vertical
        )
        .lineLimit(1...3).textFieldStyle(.roundedBorder)
        .disabled(model.isBusy)
        .accessibilityLabel(String(localized: "照片 \(index + 1) 的图注"))
        .accessibilityIdentifier("gallery-caption-\(index)")

        if !captionValue.isEmpty && !model.isBusy {
          Button {
            if let target = model.images.firstIndex(where: { $0.id == image.id }) {
              model.images[target].caption = ""
            }
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("清空图注")
          .accessibilityIdentifier("gallery-caption-clear-\(index)")
        }
      }
      Text(image.source).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .workbenchTruncatedIdentity(image.source)
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .contentShape(Rectangle())
    .overlay {
      if draggedImageID == image.id || dragTarget == .image(image.id) {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
          .strokeBorder(
            Color.accentColor,
            style: StrokeStyle(
              lineWidth: dragTarget == .image(image.id) ? 3 : 2,
              dash: draggedImageID == image.id ? [6, 4] : [])
          )
          .allowsHitTesting(false)
      }
    }
    .background {
      GeometryReader { geometry in
        Color.clear.preference(
          key: JinfangGalleryDragGeometryPreference.self,
          value: JinfangGalleryDragGeometry(
            tiles: [image.id: geometry.frame(in: .named(dragCoordinateSpace))]))
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("gallery-photo-\(index)")
  }

  private func thumbnailDrag(for id: UUID) -> some Gesture {
    DragGesture(minimumDistance: 6, coordinateSpace: .named(dragCoordinateSpace))
      .onChanged { value in
        guard !model.isBusy else { return }
        draggedImageID = id
        dragTarget = dragGeometry.target(at: value.location, dragging: id)
      }
      .onEnded { value in
        let target = dragGeometry.target(at: value.location, dragging: id)
        draggedImageID = nil
        dragTarget = nil
        guard !model.isBusy else { return }
        switch target {
        case .image(let destination): model.move(id, to: destination)
        case .end: model.moveToEnd(id)
        case nil: break
        }
      }
  }

  private func apply(preview: Bool) {
    guard !model.isBusy else { return }
    do {
      _ = try model.replacementBody()
    } catch {
      model.message = String(localized: "此图注无法按原图片语法保存。请避免换行、直引号和右括号；短代码图注留空时会回退到原 alt。")
      return
    }
    model.isApplying = true
    model.message = nil
    Task { @MainActor in
      let applied = await onApply(model)
      model.isApplying = false
      if applied {
        model.markApplied()
        onFinish(preview)
      } else {
        model.message = String(localized: "文章或图片路径已变化，未应用图集修改。请保留需要的图注，关闭后重新整理。")
        EditorAccessibilityAnnouncementCenter.announce(model.message ?? "", priority: .high)
      }
    }
  }
}

/// Preview starts only after the arrangement sheet is gone, leaving its host
/// free to present command trust or startup errors on the same coordinator.
struct JinfangGalleryPreviewHandoff {
  private var pendingDraftID: UUID?

  mutating func request(for draftID: UUID) { pendingDraftID = draftID }
  mutating func cancel() { pendingDraftID = nil }

  mutating func take(afterDismissingFor currentDraftID: UUID) -> UUID? {
    let target = pendingDraftID
    pendingDraftID = nil
    return target == currentDraftID ? target : nil
  }
}
