import AppKit
import PublishingKnowledgeCore
import SwiftUI

struct RSSArticleImageLightboxSheet: View {
  let image: RSSArticleTappedImage
  let articleTitle: String
  let onSaveToKnowledge: ((URL, String) async -> Void)?
  @Environment(\.dismiss) private var dismiss
  @State private var scale: CGFloat = 1.0
  @State private var loadedImage: NSImage?
  @State private var isSaving = false

  var body: some View {
    VStack(spacing: WorkbenchSpacing.control) {
      HStack {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text(image.alt.isEmpty ? "图片预览" : image.alt)
            .font(.workbenchHeadline)
            .lineLimit(1)
          Text(articleTitle)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(1)
        }
        Spacer()
        Button("缩小", systemImage: "minus.magnifyingglass") {
          scale = max(0.5, scale - 0.25)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .disabled(scale <= 0.5)
        .help(String(localized: "缩小图片"))
        .accessibilityLabel("缩小图片")
        .accessibilityIdentifier("rss-lightbox-zoom-out")

        Button("恢复实际大小") {
          scale = 1.0
        }
        .buttonStyle(.bordered)
        .disabled(abs(scale - 1.0) < 0.001)
        .help(String(localized: "恢复实际大小（100%）"))
        .accessibilityIdentifier("rss-lightbox-zoom-reset")

        Button("放大", systemImage: "plus.magnifyingglass") {
          scale = min(4.0, scale + 0.25)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .disabled(scale >= 4.0)
        .help(String(localized: "放大图片"))
        .accessibilityLabel("放大图片")
        .accessibilityIdentifier("rss-lightbox-zoom-in")

        if let onSaveToKnowledge, let fileURL = URL(string: image.src), fileURL.isFileURL {
          Button(isSaving ? "正在保存…" : "保存到资料库", systemImage: "tray.and.arrow.down") {
            guard !isSaving else { return }
            isSaving = true
            Task {
              await onSaveToKnowledge(fileURL, image.alt)
              isSaving = false
            }
          }
          .workbenchProminentActionStyle()
          .disabled(isSaving)
          .accessibilityIdentifier("rss-lightbox-save-to-knowledge")
        }

        Button("关闭") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .buttonStyle(.bordered)
          .accessibilityIdentifier("rss-lightbox-close")
      }

      Divider()

      GeometryReader { proxy in
        let viewportWidth = max(240, proxy.size.width - WorkbenchSpacing.card * 2)
        let viewportHeight = max(180, proxy.size.height - WorkbenchSpacing.card * 2)
        ScrollView([.horizontal, .vertical]) {
          Group {
            if let loadedImage {
              let fitted = fittedImageSize(
                for: loadedImage.size,
                in: CGSize(width: viewportWidth, height: viewportHeight)
              )
              Image(nsImage: loadedImage)
                .resizable()
                .interpolation(.high)
                .frame(width: fitted.width * scale, height: fitted.height * scale)
                .frame(
                  minWidth: viewportWidth,
                  minHeight: viewportHeight,
                  alignment: .center
                )
            } else {
              EmptyStateView(
                title: "无法载入本地缓存图片",
                message: "请确认这篇文章的离线图片缓存仍然存在。",
                systemImage: "photo",
                density: .compactPane
              )
              .frame(minWidth: viewportWidth, minHeight: viewportHeight)
            }
          }
          .padding(WorkbenchSpacing.card)
        }
      }
      .frame(minWidth: 640, minHeight: 460)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
    }
    .padding(WorkbenchSpacing.card)
    .workbenchSheetSize(.wide)
    .onExitCommand { dismiss() }
    .onAppear {
      if let url = URL(string: image.src), url.isFileURL {
        loadedImage = NSImage(contentsOf: url)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-image-lightbox")
  }

  private func fittedImageSize(for naturalSize: CGSize, in viewport: CGSize) -> CGSize {
    guard naturalSize.width > 0, naturalSize.height > 0 else {
      return viewport
    }
    let ratio = min(viewport.width / naturalSize.width, viewport.height / naturalSize.height, 1.0)
    return CGSize(
      width: max(1, (naturalSize.width * ratio).rounded()),
      height: max(1, (naturalSize.height * ratio).rounded())
    )
  }
}
