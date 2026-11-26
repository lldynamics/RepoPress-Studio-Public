import SwiftUI

struct RSSMaintenanceSettingsToggle: View {
  let title: String
  let detail: String
  @Binding var isOn: Bool
  let accessibilityIdentifier: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Toggle(title, isOn: $isOn)
        .accessibilityHint(detail)
        .accessibilityIdentifier(accessibilityIdentifier)

      Text(detail)
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
    }
  }
}

struct RSSMaintenancePruneStatus: View {
  let message: String?
  let isError: Bool

  var body: some View {
    if let message {
      AccessibleStatusMessage(
        message: message,
        severity: isError ? .error : .success,
        announcesNonUrgentStatus: true
      )
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}
