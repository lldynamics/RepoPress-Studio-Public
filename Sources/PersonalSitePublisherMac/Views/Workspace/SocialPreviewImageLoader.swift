import SwiftUI

struct SocialPreviewImageLoader<Content: View>: View {
  let path: String?
  let revision: Date
  @ViewBuilder let content: (NSImage?) -> Content
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var loaded: (Identity, NSImage)?

  private struct Identity: Hashable {
    let request: WorkbenchThumbnailRequest?
    let revision: Date
  }

  var body: some View {
    let identity = Identity(
      request: path.map {
        WorkbenchThumbnailRequest(
          fileURL: URL(fileURLWithPath: $0), maxPixelSize: 1024,
          displayScale: displayScale)
      }, revision: revision)
    content(loaded?.0 == identity ? loaded?.1 : nil)
      .task(id: identity) {
        guard let request = identity.request,
          let result = await WorkbenchThumbnailCache.shared.image(for: request)
        else {
          if !Task.isCancelled { loaded = nil }
          return
        }
        guard !Task.isCancelled else { return }
        withTransaction(
          WorkbenchMotion.imageTransaction(
            wasCached: result.wasCached, reduceMotion: reduceMotion)
        ) {
          loaded = (identity, NSImage(cgImage: result.value, size: .zero))
        }
      }
  }
}

extension WorkspaceSocialPreviewCard {
  @ViewBuilder
  func socialPreviewImage(_ image: NSImage?, placeholder: String) -> some View {
    // Keep the card's aspect ratio identical for loading, failure and success.
    Color.clear
      .aspectRatio(1200.0 / 630, contentMode: .fit)
      .overlay {
        if let image {
          Image(nsImage: image).resizable().scaledToFill()
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        } else {
          VStack(spacing: 6) {
            Image(systemName: "photo").font(.workbenchTitle3)
            Text(placeholder).font(.workbenchMetadata)
          }
          .foregroundStyle(.workbenchSecondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(WorkbenchBackgroundStyle.control)
          .transition(.identity)
        }
      }
      .clipped()
      .accessibilityHidden(true)
  }
}
