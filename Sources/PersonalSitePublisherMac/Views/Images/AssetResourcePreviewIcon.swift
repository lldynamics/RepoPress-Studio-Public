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

struct ImageCompressionAchievementCard: View {
  let achievement: ImageCompressionAchievement
  let onDismiss: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      ZStack {
        Circle()
          .fill(WorkbenchTheme.success.opacity(0.18))
          .frame(width: 42, height: 42)
        Image(systemName: "sparkles")
          .font(.workbenchTitle3)
          .foregroundStyle(WorkbenchTheme.success)
      }

      VStack(alignment: .leading, spacing: 3) {
        Text(
          "成功为 \(achievement.optimizedCount) 张图片瘦身，节省了 \(ByteCountFormatter.string(fromByteCount: achievement.savedBytes, countStyle: .file)) (\(Int(round(achievement.savedPercentage)))%) 存储空间"
        )
        .font(.workbenchBody.weight(.semibold))
        .foregroundStyle(WorkbenchTheme.success)

        Text("已自动将更优体积的原位替换，优化后未发生体积下降的图片已原样保留。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      Spacer(minLength: 8)

      Button {
        onDismiss()
      } label: {
        Image(systemName: "xmark")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
          .padding(WorkbenchSpacing.icon)
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .accessibilityLabel("关闭瘦身成就卡片")
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchTheme.success.opacity(0.08),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .stroke(WorkbenchTheme.success.opacity(0.3), lineWidth: 1)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("图片瘦身成就")
  }
}
