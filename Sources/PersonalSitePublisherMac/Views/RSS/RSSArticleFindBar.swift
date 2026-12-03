import SwiftUI

struct RSSArticleFindBar: View {
  @Binding var query: String
  let totalMatches: Int
  let currentMatchIndex: Int
  let onPrevious: () -> Void
  let onNext: () -> Void
  let onClose: () -> Void
  @FocusState private var isFieldFocused: Bool

  var body: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
      TextField("在文章正文中查找…", text: $query)
        .textFieldStyle(.plain)
        .font(.workbenchBody)
        .focused($isFieldFocused)
        .accessibilityLabel("在当前 RSS 文章中查找")
        .accessibilityIdentifier("rss-reader-find-field")
        .onSubmit(onNext)

      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Text(statusText)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .monospacedDigit()
          .accessibilityIdentifier("rss-reader-find-status")
      }

      Button("上一处", systemImage: "chevron.up", action: onPrevious)
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .disabled(totalMatches == 0)
        .help("上一个匹配")
        .accessibilityLabel("上一个匹配")
        .accessibilityIdentifier("rss-reader-find-previous")

      Button("下一处", systemImage: "chevron.down", action: onNext)
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .disabled(totalMatches == 0)
        .help("下一个匹配")
        .accessibilityLabel("下一个匹配")
        .accessibilityIdentifier("rss-reader-find-next")

      Button(action: onClose) {
        Image(systemName: "xmark")
          .frame(minWidth: 24, minHeight: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle())
      .help("关闭页内查找")
      .accessibilityLabel("关闭页内查找")
      .accessibilityIdentifier("rss-reader-find-close")
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .strokeBorder(.separator.opacity(0.45))
    }
    .onAppear { isFieldFocused = true }
    .onExitCommand(perform: onClose)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-find-bar")
  }

  private var statusText: String {
    if totalMatches == 0 {
      return "0/0"
    }
    return "\(currentMatchIndex)/\(totalMatches)"
  }
}
