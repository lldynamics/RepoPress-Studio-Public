import AppKit
import SwiftUI

/// Shared visual treatment for the connection alias and credential entry fields.
struct AISettingsInputSurface: ViewModifier {
  let isFocused: Bool

  func body(content: Content) -> some View {
    content
      .textFieldStyle(.plain)
      .labelsHidden()
      .font(.workbenchBody)
      .padding(.horizontal, WorkbenchSpacing.card)
      .padding(.vertical, WorkbenchSpacing.control)
      .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
      .background(
        Color(nsColor: .textBackgroundColor),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(
            isFocused ? Color.accentColor : WorkbenchTheme.secondaryText.opacity(0.55),
            lineWidth: isFocused ? 2 : 1
          )
      }
  }
}
