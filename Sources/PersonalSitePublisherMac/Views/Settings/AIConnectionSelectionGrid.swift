import PublishingAICore
import SwiftUI

/// Selection remains owned by the parent binding, including unsaved-input confirmation.
struct AIConnectionSelectionGrid: View {
  let profiles: [AIConnectionProfile]
  let selection: Binding<UUID>
  var statusMessages: [UUID: String] = [:]

  var body: some View {
    LazyVGrid(
      columns: [GridItem(.adaptive(minimum: 216), spacing: WorkbenchSpacing.control)],
      alignment: .leading, spacing: WorkbenchSpacing.control
    ) {
      ForEach(profiles) { profile in
        let isSelected = selection.wrappedValue == profile.id
        Button {
          selectConnection(profile.id)
        } label: {
          HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
              .foregroundStyle(isSelected ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
              Text(profile.name)
                .font(.workbenchBody.weight(.semibold))
                .foregroundStyle(Color.primary)
                .lineLimit(2).multilineTextAlignment(.leading)
              Text(
                AIProviderChoicePresentation.title(
                  for: profile.config.preset, currentConfig: profile.config)
              )
              .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
              .lineLimit(2).multilineTextAlignment(.leading)
              if let status = statusMessages[profile.id] {
                Text(status).font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
                  .lineLimit(2).multilineTextAlignment(.leading)
              }
            }
            Spacer(minLength: 0)
          }
          .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
          .quickSwitchSelectionRow(isSelected: isSelected)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .accessibilityLabel(AIConnectionEntryPresentation.profileTitle(profile))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings-ai-connection-card-\(profile.id.uuidString)")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("正在配置的连接")
    .accessibilityIdentifier("settings-ai-managed-connection-picker")
  }

  func selectConnection(_ id: UUID) {
    guard profiles.contains(where: { $0.id == id }), id != selection.wrappedValue else { return }
    selection.wrappedValue = id
  }
}
