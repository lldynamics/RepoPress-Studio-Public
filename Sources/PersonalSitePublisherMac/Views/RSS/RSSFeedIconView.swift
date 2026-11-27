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
      } else {
        fallbackIcon
      }
    }
    .frame(width: WorkbenchIconSize.inline, height: WorkbenchIconSize.inline)
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge))
    .accessibilityHidden(true)
  }

  private var fallbackIcon: some View {
    Image(systemName: fallbackSystemImage)
      .foregroundStyle(fallbackTint)
  }
}
