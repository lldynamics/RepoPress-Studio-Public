import AppKit
import PublishingKnowledgeCore
import SwiftUI

extension WorkbenchThumbnailCache {
  // Isolate untrusted feed images from Quick Look and the regular file cache.
  static let feedIcons = WorkbenchThumbnailCache(
    maximumCachedEntries: 256, maximumCachedBytes: 4 * 1_024 * 1_024
  ) { decodeFeedIcon($0) }

  private static func decodeFeedIcon(_ request: WorkbenchThumbnailRequest) -> WorkbenchDecodedImage?
  {
    let url = request.fileURL
    guard url.isFileURL, !Task.isCancelled else { return nil }
    let size = request.maxPixelSize
    if url.pathExtension.lowercased() != "svg" {
      return WorkbenchImageIOThumbnailDecoder.downsampledImage(at: url, maxPixelSize: size)
        .map(WorkbenchDecodedImage.init(value:))
    }
    guard let data = RSSArticleMediaCacheService.validatedCachedSVG(at: url),
      let image = NSImage(data: data),
      image.size.width.isFinite, image.size.height.isFinite,
      image.size.width > 0, image.size.height > 0
    else { return nil }
    let scale = CGFloat(size) / max(image.size.width, image.size.height)
    guard scale.isFinite else { return nil }
    let width = max(1, Int((image.size.width * scale).rounded()))
    let height = max(1, Int((image.size.height * scale).rounded()))
    guard
      let bitmap = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
    return bitmap.makeImage().map(WorkbenchDecodedImage.init(value:))
  }
}

struct RSSFeedIconView: View {
  struct Source: Hashable {
    let cachedFileURL: URL?
    var feedID: UUID?
    var cacheDirectory: URL?
    var updatedAt: Date?

    nonisolated func load() async -> WorkbenchDecodedImage? {
      if let cachedFileURL, let image = await thumbnail(cachedFileURL) { return image }
      guard let feedID, let cacheDirectory, !Task.isCancelled else { return nil }
      let local = RSSArticleMediaCacheService.cachedFaviconURL(
        for: feedID, cacheDirectoryURL: cacheDirectory)
      guard let local, local != cachedFileURL else { return nil }
      return await thumbnail(local)
    }

    private func thumbnail(_ url: URL) async -> WorkbenchDecodedImage? {
      guard url.isFileURL, !Task.isCancelled else { return nil }
      return await WorkbenchThumbnailCache.feedIcons.image(
        for: WorkbenchThumbnailRequest(fileURL: url, maxPixelSize: 64, displayScale: 1))
    }
  }

  let source: Source
  let fallbackSystemImage: String
  let fallbackTint: Color
  @State private var loaded: (source: Source, image: WorkbenchDecodedImage)?

  var body: some View {
    Group {
      if let loaded, loaded.source == source {
        Image(decorative: loaded.image.value, scale: 1)
          .resizable()
          .interpolation(.high)
          .scaledToFill()
      } else {
        Image(systemName: fallbackSystemImage)
          .foregroundStyle(fallbackTint)
      }
    }
    .frame(width: WorkbenchIconSize.inline, height: WorkbenchIconSize.inline)
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge))
    .accessibilityHidden(true)
    .task(id: source) {
      let image = await source.load()
      guard !Task.isCancelled else { return }
      loaded = image.map { (source, $0) }
    }
  }
}
