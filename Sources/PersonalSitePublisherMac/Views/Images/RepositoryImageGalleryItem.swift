import PublishingDomainContracts
import SwiftUI

struct RepositoryImageGalleryTile: View {
  @Environment(\.workbenchAccentColor) private var accentColor
  let asset: RepositoryImageAsset
  let isSelected: Bool
  let thumbnailSize: Double
  var showsSelectionBadge = false
  @State private var isHovering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(WorkbenchBackgroundStyle.subtle)
        .frame(height: thumbnailSize * 0.68)
        .overlay {
          WorkbenchThumbnailView(
            fileURL: asset.fileURL, maxPixelSize: 640, cornerRadius: WorkbenchCornerRadius.control)
        }
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            .strokeBorder(
              isSelected ? accentColor : WorkbenchBorderStyle.hairline,
              lineWidth: isSelected ? 2 : 1
            )
        }
        .overlay(alignment: .topTrailing) {
          if showsSelectionBadge && isSelected {
            Image(systemName: "checkmark.circle.fill")
              .font(.workbenchBody)
              .symbolRenderingMode(.palette)
              .foregroundStyle(Color.white, accentColor)
              .padding(WorkbenchSpacing.tight)
          }
        }
        .accessibilityHidden(true)
      Text(asset.filename)
        .font(.workbenchCardTitle)
        .lineLimit(1).truncationMode(.middle)
      HStack(spacing: 5) {
        Text(ByteCountFormatter.string(fromByteCount: asset.byteSize, countStyle: .file))
        Spacer(minLength: 0)
        if !asset.references.isEmpty {
          Label("\(asset.references.count)", systemImage: "doc.text")
        }
      }
      .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
    }
    .padding(WorkbenchSpacing.tight)
    .background(
      isSelected
        ? accentColor.opacity(0.1)
        : (isHovering ? Color.primary.opacity(0.04) : Color.clear),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .contentShape(Rectangle())
    .onHover { hovering in
      isHovering = hovering
    }
    .help(asset.repositoryPath)
  }
}

struct RepositoryImageGalleryRow: View {
  let asset: RepositoryImageAsset

  var body: some View {
    HStack(spacing: 12) {
      WorkbenchThumbnailView(
        fileURL: asset.fileURL, maxPixelSize: 160, cornerRadius: WorkbenchCornerRadius.badge
      )
      .frame(width: 70, height: 48).clipped().accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(asset.filename).font(.workbenchCardTitle).lineLimit(1)
        Text(asset.repositoryPath).font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary).lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 6)
      Text(ByteCountFormatter.string(fromByteCount: asset.byteSize, countStyle: .file))
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
      Label("\(asset.references.count)", systemImage: "doc.text")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .accessibilityElement(children: .combine)
  }
}

struct RepositoryImageSidebarHost: View {
  @ObservedObject var session: RepositoryImageBrowserSession
  @Binding var stage: ImageWorkbenchContextStage

  var body: some View {
    RepositoryImageFolderSidebar(
      inventory: session.inventory, isLoading: session.isLoading,
      errorMessage: session.errorMessage, scope: $session.scope,
      expandedPaths: $session.expandedPaths,
      onBrowse: {
        stage = .resources
        session.resourceMode = .repository
      },
      onOpenMaintenance: {
        stage = .resources
        session.resourceMode = .manager
      },
      onRefresh: { session.refreshRequestID = UUID() }
    )
  }
}
