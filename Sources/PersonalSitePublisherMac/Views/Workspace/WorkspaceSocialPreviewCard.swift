import AppKit
import PublishingCoreSupport
import PublishingWorkbenchCore
import SwiftUI

/// Both the sidebar and the enlarged preview use the same content and accessibility labels.
struct WorkspaceSocialPreviewCard: View {
  let card: SEOSocialPreviewCard
  let imagePath: String?
  let revision: Date

  var body: some View {
    socialPreviewBudgetSummary(card)
    socialPreviewCard(card)
  }

  private func socialPreviewBudgetSummary(_ card: SEOSocialPreviewCard) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(card.kind.localizedDisplayName, systemImage: card.kind.systemImage)
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)

      HStack(alignment: .firstTextBaseline, spacing: 10) {
        socialPreviewBudgetLabel(
          fieldName: "标题",
          countText: card.titleBudgetText,
          limit: card.titleCharacterLimit,
          isWithinBudget: card.isTitleWithinBudget
        )
        socialPreviewBudgetLabel(
          fieldName: "描述",
          countText: card.descriptionBudgetText,
          limit: card.descriptionCharacterLimit,
          isWithinBudget: card.isDescriptionWithinBudget
        )
      }

      if let imageAspectRatio = card.imageAspectRatio {
        Text("图片建议比例：\(imageAspectRatio)。\(card.imageGuidance)")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, 2)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(card.kind.localizedDisplayName) 内容预算")
    .accessibilityValue(
      "标题 \(card.titleBudgetText) 字符，建议不超过 \(card.titleCharacterLimit) 字符。描述 \(card.descriptionBudgetText) 字符，建议不超过 \(card.descriptionCharacterLimit) 字符。"
    )
  }

  private func socialPreviewBudgetLabel(
    fieldName: String,
    countText: String,
    limit: Int,
    isWithinBudget: Bool
  ) -> some View {
    let localizedFieldName = String(localized: String.LocalizationValue(fieldName))
    return Label {
      Text("\(localizedFieldName) \(countText) 字符")
    } icon: {
      Image(systemName: isWithinBudget ? "checkmark.circle" : "exclamationmark.triangle")
    }
    .font(.workbenchMetadata.monospacedDigit())
    .foregroundStyle(isWithinBudget ? WorkbenchTheme.secondaryText : WorkbenchTheme.warning)
    .help("\(localizedFieldName)建议不超过 \(limit) 字符")
    .accessibilityLabel("\(localizedFieldName)字符数")
    .accessibilityValue(
      "\(countText) 字符，建议不超过 \(limit) 字符"
    )
  }

  @ViewBuilder
  private func socialPreviewCard(_ card: SEOSocialPreviewCard) -> some View {
    switch card.kind {
    case .search:
      searchResultPreview(card)
    case .openGraph, .twitter:
      SocialPreviewImageLoader(
        path: imagePath, revision: revision
      ) { image in
        if card.kind == .openGraph {
          openGraphPreview(card, image: image)
        } else {
          xCardPreview(card, image: image)
        }
      }
    }
  }

  private func searchResultPreview(_ card: SEOSocialPreviewCard) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 5) {
        Image(systemName: "globe")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Text(card.siteName)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Text(card.urlText)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
      }
      Text(card.title)
        .font(.workbenchBody.weight(.medium))
        .foregroundStyle(.primary)
        .workbenchTruncatedTitle(card.title, lineLimit: 2)
      Text(card.description)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(3)
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, alignment: .leading)
    .workbenchSubtleBorderedCard()
    .accessibilityElement(children: .combine)
    .accessibilityLabel("搜索结果预览")
    .accessibilityValue(socialPreviewAccessibilityValue(card))
  }

  private func openGraphPreview(_ card: SEOSocialPreviewCard, image: NSImage?) -> some View {
    let imageDescription = socialPreviewImageAccessibilityText(card, image: image)
    return VStack(alignment: .leading, spacing: 0) {
      socialPreviewImage(image, placeholder: "Open Graph 图片")
      VStack(alignment: .leading, spacing: 5) {
        Text("\(card.siteName) · \(card.urlText)")
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
        Text(card.title)
          .font(.workbenchBody.weight(.semibold))
          .workbenchTruncatedTitle(card.title, lineLimit: 2)
        Text(card.description)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(3)
      }
      .padding(WorkbenchSpacing.card)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .workbenchSubtleBorderedCard()
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Open Graph 链接卡片预览")
    .accessibilityValue(socialPreviewAccessibilityValue(card, imageDescription: imageDescription))
  }

  private func xCardPreview(_ card: SEOSocialPreviewCard, image: NSImage?) -> some View {
    let imageDescription = socialPreviewImageAccessibilityText(card, image: image)
    return VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("𝕏").font(.workbenchTitle3.weight(.bold))
        Text(card.siteName).font(.workbenchMetadata.weight(.semibold))
        Spacer(minLength: 0)
      }
      .padding(.horizontal, WorkbenchSpacing.card)
      .padding(.top, WorkbenchSpacing.control)

      socialPreviewImage(image, placeholder: "X 卡片图片")
        .padding(.top, WorkbenchSpacing.control)

      VStack(alignment: .leading, spacing: 4) {
        Text(card.urlText)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
        Text(card.title)
          .font(.workbenchBody.weight(.semibold))
          .workbenchTruncatedTitle(card.title, lineLimit: 2)
        Text(card.description)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
      }
      .padding(WorkbenchSpacing.card)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .workbenchSubtleBorderedCard()
    .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    .accessibilityElement(children: .combine)
    .accessibilityLabel("X 链接卡片预览")
    .accessibilityValue(socialPreviewAccessibilityValue(card, imageDescription: imageDescription))
  }

  private func socialPreviewAccessibilityValue(
    _ card: SEOSocialPreviewCard,
    imageDescription: String? = nil
  ) -> String {
    var parts = [
      "站点 \(card.siteName)",
      "地址 \(card.urlText)",
      "标题 \(card.title)",
      "描述 \(card.description)",
    ]
    if let imageDescription { parts.append(imageDescription) }
    return parts.joined(separator: "，")
  }

  private func socialPreviewImageAccessibilityText(_ card: SEOSocialPreviewCard, image: NSImage?)
    -> String
  {
    guard imagePath != nil else { return "未设置社交图片" }
    guard image != nil else { return "社交图片不可用，显示占位" }
    if let imageAltText = card.imageAltText?.nilIfEmpty {
      return "图片：\(imageAltText)"
    }
    return "已设置社交图片"
  }
}
