import SwiftUI

enum EmptyStateDensity {
  case fullPage
  case compactPane
  case inline

  fileprivate var workbenchDensity: WorkbenchStateDensity {
    switch self {
    case .fullPage:
      return .fullPage
    case .compactPane:
      return .compactPane
    case .inline:
      return .inline
    }
  }
}

struct EmptyStateView: View {
  let title: LocalizedStringKey
  let message: LocalizedStringKey?
  let systemImage: String
  let density: EmptyStateDensity
  let actionTitle: LocalizedStringKey?
  let actionSystemImage: String
  let action: (() -> Void)?

  init(
    title: LocalizedStringKey,
    message: LocalizedStringKey? = nil,
    systemImage: String,
    density: EmptyStateDensity = .fullPage,
    actionTitle: LocalizedStringKey? = nil,
    actionSystemImage: String = "arrow.right.circle",
    action: (() -> Void)? = nil
  ) {
    self.title = title
    self.message = message
    self.systemImage = systemImage
    self.density = density
    self.actionTitle = actionTitle
    self.actionSystemImage = actionSystemImage
    self.action = action
  }

  var body: some View {
    WorkbenchStateView(
      presentation: WorkbenchStatePresentation(
        kind: .empty,
        icon: systemImage
      ),
      density: density.workbenchDensity,
      titleOverride: title,
      detail: message,
      actions: WorkbenchStateActions(
        primary: actionTitle.flatMap { title in
          action.map { handler in
            WorkbenchStateAction(
              title: title,
              systemImage: actionSystemImage,
              action: handler
            )
          }
        }
      )
    )
  }
}

struct GuidedEmptyStateAction: Identifiable {
  let id: String
  let title: LocalizedStringKey
  let subtitle: LocalizedStringKey
  let systemImage: String
  let action: () -> Void
}

struct GuidedEmptyStateView: View {
  let title: LocalizedStringKey
  let message: LocalizedStringKey
  let systemImage: String
  let actions: [GuidedEmptyStateAction]
  @State private var hoveredActionID: String?

  var body: some View {
    VStack(spacing: 24) {
      VStack(spacing: 12) {
        if let asset = StudioArtwork.emptyState(for: systemImage) {
          StudioIllustration(asset: asset, size: 96, fallback: systemImage)
        } else {
          Image(systemName: systemImage)
            .font(.system(size: WorkbenchIconSize.hero, weight: .medium))
            .foregroundStyle(.workbenchSecondary)
            .frame(width: 72, height: 72)
            .background(WorkbenchTheme.neutral.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
        }

        VStack(spacing: 4) {
          Text(title)
            .font(.workbenchTitle2.weight(.bold))
            .foregroundStyle(.primary)

          Text(message)
            .font(.workbenchBody)
            .foregroundStyle(.workbenchSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
        }
      }

      if !actions.isEmpty {
        VStack(spacing: 10) {
          ForEach(actions) { item in
            let isHovered = hoveredActionID == item.id
            Button(action: item.action) {
              actionCard(for: item, isHovered: isHovered)
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.panel))
            .onHover { hovering in
              if hovering {
                hoveredActionID = item.id
              } else if hoveredActionID == item.id {
                hoveredActionID = nil
              }
            }
          }
        }
        .frame(maxWidth: 440)
      }
    }
    .padding(WorkbenchSpacing.spacious + WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func actionCard(for item: GuidedEmptyStateAction, isHovered: Bool) -> some View {
    HStack(spacing: 14) {
      Image(systemName: item.systemImage)
        .font(.system(size: WorkbenchIconSize.prominent, weight: .medium))
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 28, height: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.title)
          .font(.workbenchBody.weight(.semibold))
          .foregroundStyle(.primary)
        Text(item.subtitle)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
      Image(systemName: "chevron.right")
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(isHovered ? Color.primary : WorkbenchTheme.secondaryText)
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.card)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
        .fill(isHovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03))
    )
    .overlay(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel, style: .continuous)
        .strokeBorder(
          isHovered ? Color.primary.opacity(0.18) : Color.primary.opacity(0.08), lineWidth: 1
        )
    )
  }
}
