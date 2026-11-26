import PublishingWorkbenchCore
import SwiftUI

struct AIChatFollowUpSuggestionsView: View {
  let suggestions: [AIChatFollowUpSuggestion]
  let isChatRunning: Bool
  let draft: ArticleDraft
  let onSelect: (AIChatFollowUpSuggestion) -> Void

  var body: some View {
    if !suggestions.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 4) {
          Image(systemName: "sparkles")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
          Text(String(localized: "建议下一步："))
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(.workbenchSecondary)
        }

        // Fit a single row when possible; otherwise keep all actions in the
        // conversation's vertical scroll area, without a nested scroller.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            suggestionButtons
          }
          .fixedSize(horizontal: true, vertical: false)

          VStack(alignment: .leading, spacing: 8) {
            suggestionButtons
          }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai-chat-follow-up-suggestions")
      }
      .padding(.top, WorkbenchSpacing.tight)
    }
  }

  private var suggestionButtons: some View {
    ForEach(suggestions) { suggestion in
      Button {
        onSelect(suggestion)
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
          if let icon = suggestion.icon {
            Image(systemName: icon)
              .font(.workbenchMetadata)
          }
          Text(suggestion.title)
            .font(.workbenchMetadata.weight(.medium))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.tight)
        .background(
          Color.primary.opacity(suggestion.kind == .toolAction ? 0.08 : 0.05),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.bubble)
        )
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.bubble)
            .stroke(
              Color.primary.opacity(suggestion.kind == .toolAction ? 0.18 : 0.1), lineWidth: 1
            )
        }
        .contentShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.bubble))
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.bubble))
      .disabled(isChatRunning)
      .help(suggestion.prompt)
      .accessibilityLabel(suggestion.title)
      .accessibilityHint(suggestion.prompt)
      .accessibilityIdentifier("ai-chat-follow-up-\(suggestion.id)")
    }
  }
}
