import AppKit
import SwiftUI

struct SettingsNavigationList: View {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let searchText: String
  let searchItems: [SettingsSearchItem]
  var groups: [SettingsTaskGroup] = SettingsTaskGroup.allCases
  @Binding var selection: SettingsRoute
  let tabsNeedingAttention: Set<SettingsTab>
  let rowVerticalPadding: CGFloat
  let subsectionVerticalPadding: CGFloat
  var selectedSearchResultID: String? = nil
  var moveSearchSelection: (SettingsSearchSession.ResultDirection) -> Void = { _ in }
  var openSearchSelection: () -> Void = {}
  let selectSearchItem: (SettingsSearchItem) -> Void
  @FocusState private var isSearchResultsFocused: Bool

  var body: some View {
    Group {
      if isSearching {
        searchResults
      } else {
        List(selection: $selection) {
          taskGroupSections
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
      }
    }
    .accessibilityIdentifier("settings-sidebar")
  }

  private var isSearching: Bool {
    !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  @ViewBuilder
  private var searchResults: some View {
    if searchItems.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text("未找到匹配的设置项")
          .font(.workbenchBody.weight(.medium))
          .foregroundStyle(.workbenchSecondary)
        Text("可尝试搜索“Token”、“主题”、“Ollama”或“路径”")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(.vertical, WorkbenchSpacing.control)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("settings-search-empty")
      .padding(WorkbenchSpacing.content)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            sidebarSectionHeader(String(localized: "搜索结果"))
              .accessibilityAddTraits(.isHeader)
              .accessibilityIdentifier("settings-search-results")

            Text(SettingsSearchField.keyboardHelp)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .fixedSize(horizontal: false, vertical: true)

            ForEach(searchItems) { item in
              searchResultButton(item)
                .id(item.id)
            }
          }
          .padding(WorkbenchSpacing.content)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .focusable()
        .focused($isSearchResultsFocused)
        .onMoveCommand { direction in
          switch direction {
          case .up: moveSearchSelection(.previous)
          case .down: moveSearchSelection(.next)
          default: break
          }
        }
        .onKeyPress(.return) {
          guard isSearchResultsFocused else { return .ignored }
          openSearchSelection()
          return .handled
        }
        .onChange(of: selectedSearchResultID) { _, resultID in
          if let resultID { proxy.scrollTo(resultID, anchor: .center) }
        }
        .onAppear {
          if let selectedSearchResultID {
            proxy.scrollTo(selectedSearchResultID, anchor: .center)
          }
        }
      }
    }
  }

  private func searchResultButton(_ item: SettingsSearchItem) -> some View {
    let isSelected = selectedSearchResultID == item.id
    return Button {
      selectSearchItem(item)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Label(item.sectionTitle, systemImage: item.systemImage)
          .font(.workbenchBody.weight(.medium))
          .foregroundStyle(Color.primary)
          .fixedSize(horizontal: false, vertical: true)

        Text(item.tab.title)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)

        Text(item.detail)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, WorkbenchSpacing.tight)
      .padding(.horizontal, WorkbenchSpacing.control)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isSelected ? workbenchAccentColor.opacity(0.14) : Color.clear,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(isSelected ? workbenchAccentColor : Color.clear, lineWidth: 1)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .help("\(item.tab.title) · \(item.detail)")
    .accessibilityLabel(Self.searchResultAccessibilityLabel(for: item))
    .accessibilityValue(item.detail)
    .accessibilityHint("打开此设置项")
    .accessibilityIdentifier("settings-search-result-\(item.id)")
  }

  @ViewBuilder
  private var taskGroupSections: some View {
    ForEach(groups) { group in
      Section {
        ForEach(group.tabs.filter(moduleVisibility.allowsSettingsTab)) { tab in
          pageRow(tab)
            .tag(SettingsRoute.tab(tab))

          if selection.tab == tab {
            ForEach(SettingsSubsection.sections(for: tab)) { subsection in
              subsectionRow(subsection)
            }
          }
        }
      } header: {
        sidebarSectionHeader(group.title)
          .accessibilityIdentifier("settings-task-group-\(group.id)")
      }
    }
  }

  private func pageRow(_ tab: SettingsTab) -> some View {
    let needsAttention = tabsNeedingAttention.contains(tab)
    return HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: tab.systemImage)
        .foregroundStyle(selection.tab == tab ? workbenchAccentColor : WorkbenchTheme.secondaryText)
        .frame(width: 18)
        .accessibilityHidden(true)

      Text(tab.title)
        .font(.workbenchBody)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(1)

      Spacer(minLength: 2)

      if needsAttention {
        Text(SettingsSidebarPresentation.attentionBadgeTitle)
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(WorkbenchTheme.warning)
          .padding(.horizontal, WorkbenchSpacing.icon)
          .padding(.vertical, 2)
          .background(
            WorkbenchTheme.warning.opacity(WorkbenchOpacity.noticeBackground),
            in: Capsule()
          )
          .fixedSize()
          .accessibilityHidden(true)
      }
    }
    .padding(.vertical, rowVerticalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(tab.title)
    .accessibilityValue(
      needsAttention ? SettingsSidebarPresentation.attentionAccessibilityValue : ""
    )
    .accessibilityIdentifier("settings-tab-\(tab.id)")
  }

  private func subsectionRow(_ subsection: SettingsSubsection) -> some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: subsection.systemImage)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 16)
        .accessibilityHidden(true)

      Text(subsection.title)
        .font(.workbenchBody)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.leading, WorkbenchSpacing.spacious)
    .padding(.vertical, subsectionVerticalPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .tag(SettingsRoute.subsection(subsection))
    .accessibilityLabel("\(subsection.title)，\(subsection.subtitle)")
    .accessibilityIdentifier("settings-subsection-\(subsection.id)")
  }

  private func sidebarSectionHeader(_ title: String) -> some View {
    Text(title)
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(.workbenchSecondary)
      .textCase(nil)
  }

  static func searchResultAccessibilityLabel(for item: SettingsSearchItem) -> String {
    "\(item.sectionTitle)，属于 \(item.tab.title)。\(item.detail)"
  }
}

/// The native field editor consumes arrow keys before SwiftUI move commands.
/// Its delegate only intercepts result navigation; composition and ordinary
/// text editing stay with AppKit, and SwiftUI owns the query and result state.
struct SettingsSearchField: NSViewRepresentable {
  @Binding var text: String
  @Binding var isFocused: Bool
  let moveSelection: (SettingsSearchSession.ResultDirection) -> Bool
  let openSelection: () -> Void

  static var keyboardHelp: String {
    String(localized: "使用 ↑ ↓ 选择，按 Return 打开")
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.lineBreakMode = .byClipping
    field.usesSingleLineMode = true
    field.isEditable = true
    field.isSelectable = true
    field.delegate = context.coordinator
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.setAccessibilityIdentifier("settings-search-field")
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    let editor = field.currentEditor() as? NSTextView
    if editor?.hasMarkedText() != true, field.stringValue != text {
      field.stringValue = text
    }
    field.font = .systemFont(ofSize: (13 * WorkbenchTextScale.current).rounded())
    field.placeholderString = String(localized: "搜索所有设置")
    field.setAccessibilityLabel(String(localized: "搜索所有设置"))
    field.setAccessibilityHelp(Self.keyboardHelp)
    context.coordinator.synchronizeFocus(field)
  }

  static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
    coordinator.isDismantled = true
    field.delegate = nil
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: SettingsSearchField
    var isDismantled = false

    init(parent: SettingsSearchField) {
      self.parent = parent
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
      parent.isFocused = true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      parent.isFocused = false
    }

    func control(
      _ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector
    ) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch commandSelector {
      case #selector(NSResponder.moveUp(_:)):
        return parent.moveSelection(.previous)
      case #selector(NSResponder.moveDown(_:)):
        return parent.moveSelection(.next)
      case #selector(NSResponder.insertNewline(_:)):
        parent.openSelection()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        if !parent.text.isEmpty {
          parent.text = ""
        } else {
          parent.isFocused = false
        }
        return true
      default:
        return false
      }
    }

    func synchronizeFocus(_ field: NSTextField) {
      // Defer responder changes out of SwiftUI's update, then inspect the
      // current binding so an older request cannot steal newly moved focus.
      DispatchQueue.main.async { [weak self, weak field] in
        guard let self, !self.isDismantled, let field, let window = field.window else { return }
        if self.parent.isFocused {
          if field.currentEditor() == nil { window.makeFirstResponder(field) }
        } else if field.currentEditor() != nil {
          window.makeFirstResponder(nil)
        }
      }
    }
  }
}

struct SettingsDetailHeader<TrailingContent: View>: View {
  let tab: SettingsTab
  let subsection: SettingsSubsection
  let minimumHeight: CGFloat
  let trailingContent: () -> TrailingContent

  init(
    tab: SettingsTab,
    subsection: SettingsSubsection,
    minimumHeight: CGFloat,
    @ViewBuilder trailingContent: @escaping () -> TrailingContent = { EmptyView() }
  ) {
    self.tab = tab
    self.subsection = subsection
    self.minimumHeight = minimumHeight
    self.trailingContent = trailingContent
  }

  var body: some View {
    HStack(alignment: .center, spacing: WorkbenchSpacing.content) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack(spacing: WorkbenchSpacing.card) {
          Text(tab.title)
            .font(.workbenchTitle2.weight(.semibold))
            .layoutPriority(1)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("settings-detail-title")
            .accessibilityHint(tab.subtitle)

          scopeBadge
        }

        Text(contextualSubtitle)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
          .truncationMode(.tail)
          .accessibilityIdentifier("settings-detail-subtitle")
      }

      Spacer(minLength: WorkbenchSpacing.content)

      trailingContent()
    }
    .padding(.horizontal, WorkbenchSpacing.spacious)
    .padding(.vertical, WorkbenchSpacing.card)
    .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var contextualSubtitle: String {
    guard SettingsSubsection.sections(for: tab).count > 1 else {
      return tab.subtitle
    }
    return "\(subsection.title) · \(subsection.subtitle)"
  }

  private var scopeBadge: some View {
    Label(
      tab.scopePresentation.badgeTitle,
      systemImage: tab.scopePresentation.systemImage
    )
    .font(.workbenchMetadata.weight(.medium))
    .foregroundStyle(.workbenchSecondary)
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(Color.primary.opacity(0.06), in: Capsule())
    .fixedSize(horizontal: true, vertical: false)
    .accessibilityLabel(
      tab.scopePresentation.accessibilityDescription
    )
  }
}

struct SettingsSidebarSearchBar: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Binding var query: String
  @Binding var isFocused: Bool
  let minimumHeight: CGFloat
  let moveSelection: (SettingsSearchSession.ResultDirection) -> Bool
  let openSelection: () -> Void
  let focusShortcutAction: () -> Void

  var body: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "magnifyingglass")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)

      SettingsSearchField(
        text: $query,
        isFocused: $isFocused,
        moveSelection: moveSelection,
        openSelection: openSelection
      )
      .frame(maxWidth: .infinity)

      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.workbenchSecondary)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help("清除搜索")
        .accessibilityLabel("清除设置搜索")
        .accessibilityIdentifier("settings-clear-search")
      } else if !isFocused {
        Text(verbatim: "⌘F")
          .font(.workbenchMetadata.monospaced())
          .foregroundStyle(.workbenchSecondary)
          .padding(.horizontal, WorkbenchSpacing.tight)
          .padding(.vertical, 1)
          .background(
            Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
          )
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, WorkbenchSpacing.card)
    .frame(minHeight: minimumHeight)
    .background(
      Color.primary.opacity(0.055),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .stroke(
          isFocused ? workbenchAccentColor : Color.primary.opacity(0.10),
          lineWidth: 1
        )
    }
    .background {
      Button("聚焦设置搜索", action: focusShortcutAction)
        .keyboardShortcut("f", modifiers: [.command])
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
  }
}
