import SwiftUI

/// Leading visual for resource rows. Images show their real thumbnail so a
/// cleanup decision is not made from file names alone; other kinds keep the
/// kind symbol inside the same fixed frame to preserve row alignment.
struct AssetResourcePreviewIcon: View {
  /// Set only for image resources; `nil` renders `systemImage` instead.
  let imageURL: URL?
  let systemImage: String
  var size: CGFloat = 36

  var body: some View {
    Group {
      if let imageURL {
        WorkbenchThumbnailView(
          fileURL: imageURL,
          maxPixelSize: 128,
          cornerRadius: WorkbenchCornerRadius.badge
        )
      } else {
        Image(systemName: systemImage)
          .font(.system(size: WorkbenchIconSize.prominent))
          .foregroundStyle(.workbenchSecondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(WorkbenchBackgroundStyle.subtle)
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge, style: .continuous))
    .accessibilityHidden(true)
  }
}
