import SwiftUI

extension AIChatContextInspectorView {
  var connectionBlockerBanner: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
        blockerLeading
        Spacer(minLength: WorkbenchSpacing.control)
        blockerActionButton
      }
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        blockerLeading
        HStack {
          Spacer(minLength: 0)
          blockerActionButton
        }
      }
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.control)
    .background(WorkbenchTheme.warning.opacity(WorkbenchOpacity.noticeBackground))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(connectionReadiness.title)
    .accessibilityValue(connectionReadiness.detail)
  }

  private var blockerLeading: some View {
    HStack(alignment: .top, spacing: WorkbenchSpacing.control) {
      Image(
        systemName: connectionReadiness == .missingAPIKey
          ? "key.horizontal" : "exclamationmark.triangle"
      )
      .foregroundStyle(WorkbenchTheme.warning)
      VStack(alignment: .leading, spacing: 2) {
        Text(connectionReadiness.title)
          .font(.workbenchMetadata.weight(.semibold))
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
      }
    }
  }

  private var blockerActionButton: some View {
    Button(String(localized: "ai-assistant.configure")) { openAICredentialsSettings() }
      .controlSize(.small)
      .fixedSize()
  }

  var shouldShowConnectionBlocker: Bool {
    connectionReadiness != .ready && connectionReadiness != .noDraft
  }
}
