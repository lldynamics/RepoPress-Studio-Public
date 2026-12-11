import AppKit
import CoreGraphics
import ImageIO
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

private struct KnowledgeDecodedImage: @unchecked Sendable {
  let value: CGImage
}

struct KnowledgeImageDataThumbnailView: View {
  let data: Data
  let requestID: UUID

  @State private var image: KnowledgeDecodedImage?

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
        .fill(.quaternary)
      if let image {
        Image(decorative: image.value, scale: 1)
          .resizable()
          .scaledToFill()
      } else {
        Image(systemName: "photo")
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous))
    .task(id: requestID) {
      let decoded = await Self.decodeThumbnail(data: data, maximumPixelSize: 160)
      guard !Task.isCancelled else { return }
      image = decoded
    }
  }

  private static func decodeThumbnail(
    data: Data,
    maximumPixelSize: Int
  ) async -> KnowledgeDecodedImage? {
    let decodingTask = Task.detached(priority: .utility) { () -> KnowledgeDecodedImage? in
      guard !Task.isCancelled,
        let source = CGImageSourceCreateWithData(
          data as CFData,
          [kCGImageSourceShouldCache: false] as CFDictionary
        )
      else { return nil }
      let options =
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
          kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ] as CFDictionary
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
        !Task.isCancelled
      else { return nil }
      return KnowledgeDecodedImage(value: image)
    }
    return await withTaskCancellationHandler {
      await decodingTask.value
    } onCancel: {
      decodingTask.cancel()
    }
  }
}

/// Constrain the rendered pixels after aspect-fill layout, not only its proposal.
struct KnowledgeDocumentThumbnailFrame: ViewModifier {
  func body(content: Content) -> some View {
    content
      .frame(width: 38, height: 38)
      .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous))
  }
}

struct KnowledgeDocumentThumbnailView: View {
  let knowledge: KnowledgeStore
  let document: KnowledgeDocument

  @State private var fileURL: URL?

  var body: some View {
    Group {
      if let fileURL {
        WorkbenchThumbnailView(
          fileURL: fileURL,
          maxPixelSize: WorkbenchThumbnailSizing.listMaxPixelSize,
          cornerRadius: WorkbenchCornerRadius.control
        )
      } else {
        Image(systemName: "photo")
          .foregroundStyle(.workbenchSecondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(
            .quaternary, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
      }
    }
    .modifier(KnowledgeDocumentThumbnailFrame())
    .accessibilityHidden(true)
    .task(id: ThumbnailRequestID(documentID: document.id, revisionID: document.currentRevisionID)) {
      fileURL = nil
      let resolvedURL = await knowledge.originalFileURL(documentID: document.id)
      guard !Task.isCancelled else { return }
      fileURL = resolvedURL
    }
  }
}

private struct ThumbnailRequestID: Hashable {
  let documentID: UUID
  let revisionID: UUID?
}

struct KnowledgeImageDocumentView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let imageURL: URL?
  let title: String
  let sourceName: String
  let ocrText: String
  let highlightedAnchor: KnowledgeVisualAnchor?

  @State private var image: KnowledgeDecodedImage?
  @State private var isLoading = true
  @State private var zoom: CGFloat = 1
  @State private var gestureStartZoom: CGFloat = 1
  @State private var viewportRevision = 0
  @State private var didCopyOCRText = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      imageToolbar

      ZStack {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
          .fill(.quaternary.opacity(0.45))

        if isLoading {
          WorkbenchStateView(
            presentation: WorkbenchStatePresentation(
              kind: .loading(detail: String(localized: "正在载入图片…"))
            ),
            density: .compactPane
          )
        } else if let image {
          imageCanvas(image.value)
        } else {
          WorkbenchStateView(
            presentation: WorkbenchStatePresentation(
              kind: .failure(
                reason: String(localized: "托管副本不可读，可在资料库健康检查中重新验证。")
              )
            ),
            density: .compactPane
          )
        }
      }
      .frame(minHeight: 360, idealHeight: 520, maxHeight: 680)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(imageAccessibilityLabel)
      .accessibilityValue(imageAccessibilityValue)

      GroupBox(String(localized: "本机 OCR 文字")) {
        if ocrText.trimmedForPublishing.isEmpty {
          Text("这张图片没有识别到可检索文字；仍可使用标题、说明和标签管理。")
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          Text(ocrText)
            .font(.workbenchBody)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("图片识别文字")
        }
      }
    }
    .task(id: imageURL) {
      await loadImage(requestURL: imageURL)
    }
    .onChange(of: highlightedAnchor) { _, _ in
      zoom = 1
      gestureStartZoom = 1
      viewportRevision &+= 1
    }
  }

  private var imageAccessibilityLabel: String {
    if isLoading {
      return String(localized: "正在加载")
    }
    if image == nil {
      return String(localized: "失败")
    }
    return String(format: String(localized: "图片：%@"), title)
  }

  private var imageAccessibilityValue: String {
    if isLoading {
      return String(localized: "正在载入图片…")
    }
    if image == nil {
      return String(
        format: String(localized: "原因：%@"),
        String(localized: "托管副本不可读，可在资料库健康检查中重新验证。")
      )
    }
    return highlightedAnchor == nil
      ? ""
      : String(localized: "已高亮当前搜索命中区域")
  }

  private var imageToolbar: some View {
    HStack(spacing: 8) {
      Label("图片原稿", systemImage: "photo")
        .font(.workbenchHeadline)
      Spacer()
      Button {
        zoom = KnowledgeImageViewportPolicy.clampedZoom(zoom - 0.25)
        gestureStartZoom = zoom
      } label: {
        Label("缩小", systemImage: "minus.magnifyingglass")
      }
      .labelStyle(.iconOnly)
      .help("缩小图片（⌘-）")
      .keyboardShortcut("-", modifiers: .command)
      .disabled(image == nil || zoom <= KnowledgeImageViewportPolicy.minimumZoom)

      Text("\(Int((zoom * 100).rounded()))%")
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)
        .frame(minWidth: 40)

      Button {
        zoom = KnowledgeImageViewportPolicy.clampedZoom(zoom + 0.25)
        gestureStartZoom = zoom
      } label: {
        Label("放大", systemImage: "plus.magnifyingglass")
      }
      .labelStyle(.iconOnly)
      .help("放大图片（⌘+）")
      .keyboardShortcut("=", modifiers: .command)
      .disabled(image == nil || zoom >= KnowledgeImageViewportPolicy.maximumZoom)

      Button("适合") {
        zoom = 1
        gestureStartZoom = 1
        viewportRevision &+= 1
      }
      .help("恢复 100% 显示比例（⌘0）")
      .keyboardShortcut("0", modifiers: .command)
      .disabled(image == nil || zoom == 1)

      Divider().frame(height: 18)

      Button {
        guard !ocrText.trimmedForPublishing.isEmpty else { return }
        ClipboardWriter.copy(
          ocrText,
          successMessage: String(localized: "已复制图片识别文字。"),
          announce: EditorAccessibilityAnnouncementCenter.announce
        ) { _ in
          didCopyOCRText = true
          Task { @MainActor in
            do {
              try await Task.sleep(for: .milliseconds(1500))
            } catch {
              return
            }
            didCopyOCRText = false
          }
        }
      } label: {
        Label(
          didCopyOCRText ? "已复制" : "复制识别文字",
          systemImage: didCopyOCRText ? "checkmark" : "doc.on.doc"
        )
      }
      .help("复制图片 OCR 识别文字")
      .disabled(ocrText.trimmedForPublishing.isEmpty)

      Menu {
        Button("用系统默认应用打开") {
          if let imageURL { NSWorkspace.shared.open(imageURL) }
        }
        Button("在 Finder 中显示") {
          if let imageURL { NSWorkspace.shared.activateFileViewerSelecting([imageURL]) }
        }
      } label: {
        Label("更多图片操作", systemImage: "ellipsis.circle")
      }
      .help("更多图片操作")
      .disabled(imageURL == nil)

      if let imageURL {
        Button {
          NSWorkspace.shared.open(imageURL)
        } label: {
          Label("拖出图片文件", systemImage: "hand.draw")
        }
        .onDrag {
          Self.imageFileItemProvider(imageURL: imageURL, sourceName: sourceName)
        }
        .accessibilityLabel("拖出图片文件到其他应用")
      }
    }
  }

  static func imageFileItemProvider(imageURL: URL, sourceName: String) -> NSItemProvider {
    let provider = NSItemProvider(contentsOf: imageURL) ?? NSItemProvider(object: imageURL as NSURL)
    // The managed URL is content-addressed; use the original filename for the
    // file copy delivered by the system, without decoding or rewriting it.
    let filename = (sourceName as NSString).lastPathComponent
    provider.suggestedName =
      ["", ".", "..", "/"].contains(filename)
      ? imageURL.lastPathComponent : filename
    return provider
  }

  private func imageCanvas(_ decodedImage: CGImage) -> some View {
    GeometryReader { proxy in
      let canvasSize = proxy.size
      let fittedRect = aspectFitRect(
        imageSize: CGSize(width: decodedImage.width, height: decodedImage.height),
        in: canvasSize
      )
      let scaledSize = CGSize(width: fittedRect.width * zoom, height: fittedRect.height * zoom)
      let contentSize = KnowledgeImageViewportPolicy.contentSize(
        imageSize: CGSize(width: decodedImage.width, height: decodedImage.height),
        viewportSize: canvasSize,
        zoom: zoom
      )
      ScrollView([.horizontal, .vertical], showsIndicators: true) {
        ZStack(alignment: .topLeading) {
          Image(decorative: decodedImage, scale: 1)
            .resizable()
            .frame(width: scaledSize.width, height: scaledSize.height)

          if let highlightedAnchor {
            RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge, style: .continuous)
              .fill(workbenchAccentColor.opacity(0.16))
              .overlay {
                RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge, style: .continuous)
                  .stroke(workbenchAccentColor, lineWidth: 3)
              }
              .frame(
                width: scaledSize.width * CGFloat(highlightedAnchor.width),
                height: scaledSize.height * CGFloat(highlightedAnchor.height)
              )
              .offset(
                x: scaledSize.width * CGFloat(highlightedAnchor.x),
                y: scaledSize.height
                  * CGFloat(1 - highlightedAnchor.y - highlightedAnchor.height)
              )
              .accessibilityHidden(true)
          }
        }
        .frame(
          width: contentSize.width,
          height: contentSize.height,
          alignment: .center
        )
        .id(viewportRevision)
      }
      .background(Color.clear)
      .contentShape(Rectangle())
      .gesture(
        MagnificationGesture()
          .onChanged { value in
            zoom = KnowledgeImageViewportPolicy.clampedZoom(gestureStartZoom * value)
          }
          .onEnded { _ in gestureStartZoom = zoom }
      )
    }
  }

  private func aspectFitRect(imageSize: CGSize, in canvasSize: CGSize) -> CGRect {
    guard imageSize.width > 0, imageSize.height > 0,
      canvasSize.width > 0, canvasSize.height > 0
    else { return .zero }
    let scale = min(canvasSize.width / imageSize.width, canvasSize.height / imageSize.height)
    let fittedSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    return CGRect(
      x: (canvasSize.width - fittedSize.width) / 2,
      y: (canvasSize.height - fittedSize.height) / 2,
      width: fittedSize.width,
      height: fittedSize.height
    )
  }

  @MainActor
  private func loadImage(requestURL: URL?) async {
    image = nil
    zoom = 1
    gestureStartZoom = 1
    viewportRevision &+= 1
    guard let requestURL else {
      isLoading = false
      return
    }
    isLoading = true
    let decodeTask = Task.detached(priority: .userInitiated) {
      () -> KnowledgeDecodedImage? in
      guard !Task.isCancelled,
        let decoded = WorkbenchImageIOThumbnailDecoder.downsampledImage(
          at: requestURL,
          maxPixelSize: WorkbenchThumbnailRequest.maximumPixelSize
        ),
        !Task.isCancelled
      else { return nil }
      return KnowledgeDecodedImage(value: decoded)
    }
    let result = await withTaskCancellationHandler {
      await decodeTask.value
    } onCancel: {
      decodeTask.cancel()
    }
    guard !Task.isCancelled, imageURL == requestURL else { return }
    image = result
    isLoading = false
  }
}
