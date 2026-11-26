import AppKit
import SwiftUI

struct RSSFeedIconView: View {
  let cachedFileURL: URL?
  let remoteURL: URL?
  let fallbackSystemImage: String
  let fallbackTint: Color

  var body: some View {
    Group {
      if let cachedFileURL, let nsImage = NSImage(contentsOf: cachedFileURL) {
        Image(nsImage: nsImage)
          .resizable()
          .interpolation(.high)
          .scaledToFill()
      } else if let remoteURL {
        AsyncImage(url: remoteURL) { phase in
          Self.asyncPhaseContent(phase, fallback: fallbackIcon)
        }
      } else {
        fallbackIcon
      }
    }
    .frame(width: WorkbenchIconSize.inline, height: WorkbenchIconSize.inline)
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge))
    .accessibilityHidden(true)
  }

  @ViewBuilder
  static func asyncPhaseContent<Fallback: View>(
    _ phase: AsyncImagePhase,
    fallback: Fallback
  ) -> some View {
    if case .success(let image) = phase {
      image
        .resizable()
        .scaledToFill()
    } else {
      fallback
    }
  }

  private var fallbackIcon: some View {
    Image(systemName: fallbackSystemImage)
      .foregroundStyle(fallbackTint)
  }
}
