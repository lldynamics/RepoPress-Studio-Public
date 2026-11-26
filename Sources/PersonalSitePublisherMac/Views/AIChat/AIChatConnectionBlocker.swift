import SwiftUI

extension AIChatContextInspectorView {
  var connectionBlockerBanner: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(
        systemName: connectionReadiness == .missingAPIKey
          ? "key.horizontal" : "exclamationmark.triangle"
      )
      .foregroundStyle(WorkbenchTheme.warning)
      Text(connectionReadiness.title).font(.workbenchMetadata.weight(.semibold))
      if AIChatConnectionBlockerPresentation.shouldShowDetail(
        title: connectionReadiness.title,
        detail: connectionReadiness.detail
      ) {
        Text(connectionReadiness.detail)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Button(String(localized: "ai-assistant.configure")) { openAICredentialsSettings() }
        .controlSize(.small)
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.control)
    .background(WorkbenchTheme.warning.opacity(WorkbenchOpacity.noticeBackground))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(connectionReadiness.title)
    .accessibilityValue(connectionReadiness.detail)
  }

  var shouldShowConnectionBlocker: Bool {
    connectionReadiness != .ready && connectionReadiness != .noDraft
  }
}
