import Foundation
import SwiftUI

extension WorkbenchPageMetrics {
  /// Use the outer page geometry, never a measurement of the column itself.
  /// The minimum preserves the existing split layout; the cap keeps the main column dominant.
  static func operationalContextWidth(forAvailableWidth availableWidth: CGFloat) -> CGFloat {
    min(440, max(operationalContextWidth, availableWidth * 0.28))
  }
}

extension WorkbenchBorderStyle {
  static var hairline: Color { stroke }
}

extension View {
  @ViewBuilder
  func workbenchAdaptiveLabelStyle(iconOnly: Bool) -> some View {
    if iconOnly {
      labelStyle(.iconOnly)
    } else {
      labelStyle(.titleAndIcon)
    }
  }

  func workbenchSubtleBorderedCard(
    cornerRadius: CGFloat = WorkbenchCornerRadius.control
  ) -> some View {
    background(WorkbenchBackgroundStyle.subtle, in: RoundedRectangle(cornerRadius: cornerRadius))
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(WorkbenchBorderStyle.stroke)
      )
  }
}
