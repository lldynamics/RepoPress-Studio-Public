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
        .accessibilityLabel("缩小图片")
        .accessibilityIdentifier("rss-lightbox-zoom-out")

        Button("恢复实际大小") {
          scale = 1.0
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("rss-lightbox-zoom-reset")

        Button("放大", systemImage: "plus.magnifyingglass") {
          scale = min(4.0, scale + 0.25)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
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

      ScrollView([.horizontal, .vertical]) {
        Group {
          if let loadedImage {
            Image(nsImage: loadedImage)
              .resizable()
              .aspectRatio(contentMode: .fit)
              .scaleEffect(scale)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            ContentUnavailableView(
              "无法载入本地缓存图片",
              systemImage: "photo",
              description: Text("请确认这篇文章的离线图片缓存仍然存在。")
            )
          }
        }
        .padding(WorkbenchSpacing.card)
      }
      .frame(minWidth: 640, minHeight: 460)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
      )
    }
    .padding(WorkbenchSpacing.card)
    .onAppear {
      if let url = URL(string: image.src), url.isFileURL {
        loadedImage = NSImage(contentsOf: url)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-image-lightbox")
  }
}
