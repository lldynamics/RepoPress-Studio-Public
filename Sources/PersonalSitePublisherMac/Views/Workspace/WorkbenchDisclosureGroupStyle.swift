import SwiftUI

/// A full-width disclosure button with a distinct accessibility identity.
/// Keeping the identity on the button preserves identifiers in its content.
struct WorkbenchDisclosureGroupStyle: DisclosureGroupStyle {
  let toggleIdentifier: String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var direction

  func makeBody(configuration: Configuration) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Button {
        withTransaction(WorkbenchMotion.disclosureTransaction(reduceMotion: reduceMotion)) {
          configuration.isExpanded.toggle()
        }
      } label: {
        HStack(spacing: WorkbenchSpacing.control) {
          Image(systemName: "chevron.forward")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
            .frame(width: 12, height: 12)
            .rotationEffect(
              .degrees(configuration.isExpanded ? (direction == .rightToLeft ? -90 : 90) : 0)
            )
            .accessibilityHidden(true)
          configuration.label
          Spacer(minLength: 0)
        }
        .padding(.vertical, WorkbenchSpacing.icon)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .accessibilityIdentifier(toggleIdentifier)
      .accessibilityValue(configuration.isExpanded ? Text("已展开") : Text("已收起"))

      if configuration.isExpanded {
        configuration.content
          .transition(WorkbenchMotion.statusTransition(reduceMotion: reduceMotion))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
