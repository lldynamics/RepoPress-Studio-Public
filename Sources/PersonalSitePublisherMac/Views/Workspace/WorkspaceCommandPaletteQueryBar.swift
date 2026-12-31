import SwiftUI

struct WorkspaceCommandPaletteQueryBar: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Environment(\.dismiss) private var dismiss
  @Binding var query: String
  let isSearchFocused: FocusState<Bool>.Binding
  let submit: () -> Void

  var body: some View {
    HStack(spacing: WorkbenchSpacing.card) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(
          isSearchFocused.wrappedValue ? workbenchAccentColor : WorkbenchTheme.secondaryText)
      TextField(
        String(localized: "搜索内容、AI 功能、工作区或命令…"),
        text: $query
      )
      .textFieldStyle(.plain)
      .font(.workbenchTitle3)
      .focused(isSearchFocused)
      .accessibilityLabel(String(localized: "搜索内容、AI 功能、工作区或命令…"))
      .accessibilityIdentifier("workspace-command-palette-query")
      .onSubmit { submit() }
      if !query.isEmpty {
        Button {
          query = ""
          isSearchFocused.wrappedValue = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(String(localized: "清除搜索"))
        .accessibilityLabel(String(localized: "清除搜索"))
        .accessibilityIdentifier("workspace-command-palette-clear-query")
      }
      Text("⇧⌘K").workbenchShortcutKeycap()
      Button {
        dismiss()
      } label: {
        Label("关闭", systemImage: "xmark")
          .labelStyle(.iconOnly)
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle())
      .help(String(localized: "关闭"))
      .accessibilityLabel("关闭")
      .accessibilityIdentifier("workspace-command-palette-close")
    }
    .padding(WorkbenchSpacing.content)
  }
}

struct WorkspacePaletteRecentSearches: View {
  typealias Entry = WorkspacePaletteSearchHistory.Entry
  @Binding var data: Data
  let siteID: UUID
  let moduleVisibility: WorkspaceModuleVisibility
  let refocus: () -> Void
  let restore: (Entry) -> Void

  private func remove(_ entry: Entry?) {
    var history = WorkspacePaletteSearchHistory(data: data, siteID: siteID)
    history.remove(entry)
    if let updated = history.encoded { data = updated }
    refocus()
  }

  var body: some View {
    let entries = WorkspacePaletteSearchHistory(data: data, siteID: siteID).entries.filter {
      $0.scope.normalized(for: moduleVisibility) == $0.scope
    }
    if !entries.isEmpty {
      HStack(spacing: WorkbenchSpacing.control) {
        Label("最近搜索", systemImage: "clock")
          .foregroundStyle(.workbenchSecondary)
          .fixedSize()
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: WorkbenchSpacing.tight) {
            ForEach(entries) { entry in
              let scopeTitle = entry.scopeTitle
              Button {
                restore(entry)
              } label: {
                Text(verbatim: entry.query)
                  .lineLimit(1)
                  .frame(maxWidth: 164)
                  .padding(.horizontal, WorkbenchSpacing.icon)
                  .padding(.vertical, WorkbenchSpacing.tight)
                  .background(WorkbenchBackgroundStyle.control, in: Capsule())
              }
              .buttonStyle(
                WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.bubble)
              )
              .help(scopeTitle + " · " + entry.query)
              .accessibilityLabel(Text(verbatim: scopeTitle + " · " + entry.query))
              .contextMenu {
                Button("移除这条搜索") { remove(entry) }
              }
            }
          }
        }
        Button("清除记录") { remove(nil) }
          .buttonStyle(.borderless)
          .fixedSize()
          .accessibilityIdentifier("workspace-command-palette-clear-history")
      }
      .font(.workbenchMetadata)
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.bottom, WorkbenchSpacing.card)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("workspace-command-palette-recent-searches")
    }
  }
}
