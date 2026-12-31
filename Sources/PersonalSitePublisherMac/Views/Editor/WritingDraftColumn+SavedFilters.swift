import SwiftUI

extension DraftListFilter {
  var sharedScope: String {
    switch self {
    case .draft: "siteDraft"
    case .privateArticles: "private"
    default: rawValue
    }
  }

  init?(sharedScope: String) {
    switch sharedScope {
    case "siteDraft": self = .draft
    case "private": self = .privateArticles
    default:
      guard let known = Self(rawValue: sharedScope) else { return nil }
      self = known
    }
  }
}

extension WritingDraftSortOrder {
  var sharedOrder: String {
    switch self {
    case .updatedNewest: "updatedDesc"
    case .updatedOldest: "updatedAsc"
    case .articleDateNewest: "dateDesc"
    case .articleDateOldest: "dateAsc"
    case .titleAscending: "titleAsc"
    case .titleDescending: "titleDesc"
    }
  }
}

extension WritingDraftListDisplayMode {
  var sharedGroup: String {
    switch self {
    case .flat: "none"
    case .folders: "folder"
    case .publicationDate: "date"
    }
  }
}

extension WritingDraftColumn {
  /// Switching content scope can automatically select its first article.
  /// This selection should not clear a saved search that excludes it.
  struct SavedFilterApplication {
    let query: String
    let filter: DraftListFilter
    let selected: Set<UUID>
  }

  var savedFiltersButton: some View {
    Button {
      isSavedFiltersPresented.toggle()
    } label: {
      WorkspaceSidebarHeaderIcon("bookmark")
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .help(String(localized: "常用筛选"))
    .accessibilityLabel("常用筛选")
    .accessibilityIdentifier("writing-saved-filters")
    .popover(isPresented: $isSavedFiltersPresented) {
      savedFilterPicker.id(store.activeProfileID)
    }
  }

  private var savedFilterPicker: some View {
    let siteID = store.activeProfileID
    let current = store.writingPreferences[siteID]
    let scope =
      contentScopeSelection.wrappedValue == .general && filter == .all
      ? "localOnly" : filter.sharedScope
    return SavedWritingFiltersPopover(
      items: current.filters.map { item in
        .init(name: item.name, query: item.query, filter: DraftListFilter(sharedScope: item.scope))
      },
      save: { name in
        var next = current
        next.filters.removeAll { $0.name == name }
        next.filters.insert(
          .init(
            name: name, query: searchText, scope: scope,
            sort: sortOrder.sharedOrder, group: displayMode.sharedGroup), at: 0)
        return store.saveWritingPreferences(next, for: siteID)
      },
      remove: { name in
        var next = current
        next.filters.removeAll { $0.name == name }
        return store.saveWritingPreferences(next, for: siteID)
      },
      apply: { name in
        guard store.activeProfileID == siteID,
          let item = current.filters.first(where: { $0.name == name }),
          let selection = DraftListFilter(sharedScope: item.scope),
          let order = WritingDraftSortOrder.allCases.first(where: { $0.sharedOrder == item.sort }),
          let group = WritingDraftListDisplayMode.allCases.first(where: {
            $0.sharedGroup == item.group
          })
        else { return }
        isSavedFiltersPresented = false
        contentScopeSelection.wrappedValue = selection == .localOnly ? .general : .currentSite
        searchText = item.query
        filter = selection == .localOnly ? .all : selection
        sortOrderRawValue = order.rawValue
        displayModeRawValue = group.rawValue
        savedFilterApplication = SavedFilterApplication(
          query: item.query, filter: filter,
          selected: Set([selectedDraftID, store.selectedDraftID].compactMap { $0 }))
        draftFilterDebounceTask?.cancel()
        applyDraftFilterDebounce()
      })
  }
}

private struct SavedWritingFiltersPopover: View {
  struct Item {
    let name: String
    let query: String
    let filter: DraftListFilter?
  }

  let items: [Item]
  let save: (String) -> Bool
  let remove: (String) -> Bool
  let apply: (String) -> Void
  @State private var name = ""
  @State private var failed = false

  private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var replacing: Bool { items.contains { $0.name == title } }
  private var full: Bool { items.count >= 16 && !replacing }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Text("常用筛选").font(.workbenchHeadline)
      if !items.isEmpty {
        ScrollView {
          VStack(spacing: WorkbenchSpacing.control) {
            ForEach(items, id: \.name) { item in
              HStack {
                Button {
                  apply(item.name)
                } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.name).lineLimit(1)
                    Text(
                      item.filter.map {
                        [$0.localizedDisplayName, item.query].filter { !$0.isEmpty }
                          .joined(separator: " · ")
                      } ?? String(localized: "仅可在浏览器中应用")
                    )
                    .font(.workbenchMetadata)
                    .foregroundStyle(.workbenchSecondary)
                    .lineLimit(1)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(Rectangle())
                }
                .buttonStyle(WorkbenchFocusRingButtonStyle())
                .disabled(item.filter == nil)
                Button {
                  failed = !remove(item.name)
                } label: {
                  Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("移除筛选 \(item.name)")
              }
            }
          }
        }
        .frame(height: min(240, CGFloat(items.count) * 46))
        Divider()
      }
      Text("保存当前的搜索词、筛选范围、排序和分组，本站其他设备也能使用。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      TextField("筛选名称", text: $name)
        .accessibilityLabel("筛选名称")
        .textFieldStyle(.roundedBorder)
        .accessibilityIdentifier("writing-saved-filter-name")
      if full || failed {
        Text(
          full ? String(localized: "最多保存 16 项，请先移除一项。") : String(localized: "未能保存写作偏好，请检查工作区状态。")
        )
        .font(.workbenchSupporting)
        .foregroundStyle(WorkbenchTheme.warning)
      }
      Button(replacing ? String(localized: "更新同名筛选") : String(localized: "保存当前筛选")) {
        failed = !save(title)
        if !failed { name = "" }
      }
      .workbenchProminentActionStyle()
      .disabled(title.isEmpty || title.utf16.count > 40 || full)
      .accessibilityIdentifier("writing-save-filter")
    }
    .padding(WorkbenchSpacing.card)
    .frame(width: 310)
  }
}
