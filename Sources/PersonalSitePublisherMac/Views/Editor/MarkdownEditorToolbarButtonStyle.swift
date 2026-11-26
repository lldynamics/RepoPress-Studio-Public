import SwiftUI

/// Interaction chrome for controls sitting directly on the editor's writing surface.
struct MarkdownEditorToolbarSurface: ViewModifier {
  @Environment(\.isFocused) private var isFocused
  @State private var isHovered = false
  var isPressed = false
  var isSelected = false

  func body(content: Content) -> some View {
    content
      .modifier(
        MarkdownEditorToolbarChrome(
          isHovered: isHovered, isPressed: isPressed, isSelected: isSelected, isFocused: isFocused)
      )
      .onHover { isHovered = $0 }
  }
}

/// Stateless painting shared by toolbar buttons and menu labels.
struct MarkdownEditorToolbarChrome: ViewModifier {
  @Environment(\.workbenchAccentColor) private var accentColor
  @Environment(\.isEnabled) private var isEnabled
  var isHovered = false
  var isPressed = false
  var isSelected = false
  var isFocused = false

  func body(content: Content) -> some View {
    content
      .opacity(isEnabled ? 1 : 0.45)
      .background {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .fill(backgroundColor)
      }
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(
            isFocused && isEnabled
              ? accentColor : (isSelected ? accentColor.opacity(0.70) : .clear),
            lineWidth: isFocused && isEnabled ? 2 : (isSelected ? 1 : 0)
          )
      }
  }

  private var backgroundColor: Color {
    guard isEnabled else { return isSelected ? accentColor.opacity(0.10) : .clear }
    if isSelected { return accentColor.opacity(isPressed ? 0.18 : 0.10) }
    if isPressed { return Color.primary.opacity(0.10) }
    if isHovered { return Color.primary.opacity(0.04) }
    return .clear
  }
}

struct MarkdownEditorToolbarButtonStyle: ButtonStyle {
  let showsTitle: Bool
  var isSelected = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.workbenchButtonLabel)
      .padding(.horizontal, showsTitle ? 8 : 6)
      .frame(minWidth: showsTitle ? nil : 30, minHeight: 30)
      .fixedSize(horizontal: showsTitle, vertical: false)
      .modifier(
        MarkdownEditorToolbarSurface(isPressed: configuration.isPressed, isSelected: isSelected))
  }
}

/// For labels that already provide their own sizing, such as formatting controls.
struct MarkdownEditorCompactToolbarButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .modifier(MarkdownEditorToolbarSurface(isPressed: configuration.isPressed))
  }
}
