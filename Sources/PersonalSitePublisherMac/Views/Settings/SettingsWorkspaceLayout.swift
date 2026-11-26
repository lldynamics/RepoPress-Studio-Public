import SwiftUI

enum SettingsSidebarPresentation {
  static let minimumWidth: CGFloat = 232
  static let maximumWidth: CGFloat = 320
  static var attentionBadgeTitle: String { String(localized: "需配置") }
  static var attentionAccessibilityValue: String { String(localized: "需要配置") }

  static func clampedWidth(_ scaledWidth: CGFloat) -> CGFloat {
    min(max(scaledWidth, minimumWidth), maximumWidth)
  }
}

enum SettingsWorkspaceLayout {
  struct Presentation {
    let usesCompactVerticalMetrics: Bool
    let primarySidebarWidth: CGFloat
    let searchFieldHeight: CGFloat
    let pageHeaderHeight: CGFloat
    let sidebarRowVerticalPadding: CGFloat
    let subsectionRowVerticalPadding: CGFloat
  }

  static let compactHeightThreshold: CGFloat = 720
  static let minimumDetailWidth: CGFloat = 560

  static func presentation(
    width: CGFloat,
    height: CGFloat = WorkbenchSettingsMetrics.idealHeight,
    scaledSidebarWidth: CGFloat,
    density: WorkbenchInterfaceDensity = .comfortable
  ) -> Presentation {
    let preferredSidebarWidth = SettingsSidebarPresentation.clampedWidth(scaledSidebarWidth)
    let availableSidebarWidth = max(
      SettingsSidebarPresentation.minimumWidth,
      width - minimumDetailWidth
    )
    let compactPrimaryWidth = min(preferredSidebarWidth, availableSidebarWidth)
    let usesCompactVerticalMetrics =
      density == .compact || height < compactHeightThreshold

    return Presentation(
      usesCompactVerticalMetrics: usesCompactVerticalMetrics,
      primarySidebarWidth: compactPrimaryWidth,
      searchFieldHeight: usesCompactVerticalMetrics ? 32 : 36,
      pageHeaderHeight: usesCompactVerticalMetrics ? 68 : 76,
      sidebarRowVerticalPadding: usesCompactVerticalMetrics ? 4 : 6,
      subsectionRowVerticalPadding: usesCompactVerticalMetrics ? 3 : 5
    )
  }

  static func availableDetailWidth(
    totalWidth: CGFloat,
    presentation: Presentation
  ) -> CGFloat {
    totalWidth - presentation.primarySidebarWidth
  }
}
