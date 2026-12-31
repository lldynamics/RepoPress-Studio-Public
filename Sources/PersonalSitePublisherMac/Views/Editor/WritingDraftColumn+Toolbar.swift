import SwiftUI

extension WritingDraftColumn {
  @ViewBuilder
  var sitePagesEntry: some View {
    if let pagesRoot {
      Button {
        guard store.activeProfile.localRepositoryRootURL == pagesRoot else { return }
        pagesProfile = store.activeProfile
      } label: {
        Label("站点页面", systemImage: "doc.on.doc")
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .accessibilityIdentifier("writing-site-pages")
      Divider()
    }
  }

  var writingHeader: some View {
    WorkspaceContextListHeader(title: "文章", allowsStackedSubtitle: true) {
      HStack(spacing: 6) {
        contentScopePicker
          .fixedSize(horizontal: true, vertical: false)
          .layoutPriority(1)
        // Only show "shown / total" when a filter or search hides some articles.
        Text(
          filteredDraftCount == visibleDraftCount
            ? String(localized: "\(visibleDraftCount) 篇")
            : String(localized: "\(filteredDraftCount) / \(visibleDraftCount) 篇")
        )
        .lineLimit(1)
        .fixedSize()

        if let delta = draftCountDelta {
          Text(delta > 0 ? "+\(delta)" : "\(delta)")
            .font(.workbenchMetadata.weight(.semibold))
            .foregroundStyle(delta > 0 ? WorkbenchTheme.success : WorkbenchTheme.risk)
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, 2)
            .background(
              (delta > 0 ? WorkbenchTheme.success : WorkbenchTheme.risk)
                .opacity(WorkbenchOpacity.accentBackground),
              in: Capsule()
            )
            .fixedSize()
        }
      }
    } actions: {
      if isDraftListLoading && visibleDraftSnapshot.isEmpty {
        ProgressView()
          .controlSize(.small)
          .help(String(localized: "加载草稿中…"))
      }

      // Creation is a compact icon so the only filled primary action on screen
      // stays "准备发布"; ⌘N creates an article from anywhere.
      Button {
        if let workspaceWindowSession {
          workspaceWindowSession.writingTabsState.isShowingWritingHome = true
        } else {
          onSelectDraft(nil)
        }
      } label: {
        WorkspaceSidebarHeaderIcon("house")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .help(String(localized: "写作首页"))
      .accessibilityLabel("写作首页")
      .accessibilityIdentifier("writing-open-home")

      Button {
        isWritingCalendarPresented = true
      } label: {
        WorkspaceSidebarHeaderIcon("calendar")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .help(String(localized: "写作日历"))
      .accessibilityLabel("写作日历")
      .accessibilityIdentifier("writing-open-calendar")

      Group {
        if store.draftListContentScope == .general {
          Button {
            store.createGeneralDraft()
          } label: {
            WorkspaceSidebarHeaderIcon("square.and.pencil")
          }
          .help(String(localized: "新建仅本地草稿"))
          .accessibilityLabel("新建仅本地草稿")
        } else {
          Button {
            store.createDraft()
          } label: {
            WorkspaceSidebarHeaderIcon("square.and.pencil")
          }
          .help(String(localized: "新建站点文章（⌘N）"))
          .accessibilityLabel("新建站点文章")
        }
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .accessibilityIdentifier("writing-create-article")

      Menu {
        draftListArrangementMenus
        Divider()
        sitePagesEntry
        Button {
          store.createDraft()
        } label: {
          Label("新建站点文章", systemImage: "doc.badge.plus")
        }
        Button {
          store.createGeneralDraft()
        } label: {
          Label("新建仅本地草稿", systemImage: "square.and.pencil")
        }

        Button {
          isTemplatePickerPresented = true
        } label: {
          Label("从模板新建…", systemImage: "doc.text.image")
        }

        Divider()

        Button {
          store.flushDraftBodyEditorBuffers()
          openDataManagement(.drafts)
        } label: {
          Label("版本、回收站与备份…", systemImage: "archivebox")
        }
        .accessibilityIdentifier("writing-open-data-management")
      } label: {
        WorkspaceSidebarHeaderIcon("ellipsis.circle")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .help("其他新建选项、版本、回收站与备份")
      .accessibilityLabel("其他新建选项与数据管理")
      .accessibilityIdentifier("writing-create-menu")
    }
  }

  var draftListToolbar: some View {
    VStack(spacing: WorkbenchSpacing.control) {
      if selectedDraftIDs.count > 1 {
        bulkSelectionBar
      }

      HStack(spacing: WorkbenchSpacing.tight) {
        searchField
        savedFiltersButton
        draftListFilterMenu
        draftListSortMenu
      }

      if isSearchFieldFocused || focusedSearchToken != nil {
        searchTokens
      }

      quickFilterBar

      activeFilterBanner
    }
  }

  private var searchTokens: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: WorkbenchSpacing.tight) {
        ForEach(WritingDraftSearchToken.allCases, id: \.self, content: searchToken)
      }
      VStack(spacing: WorkbenchSpacing.tight) {
        HStack(spacing: WorkbenchSpacing.tight) {
          searchToken(.category)
          searchToken(.tag)
        }
        HStack(spacing: WorkbenchSpacing.tight) {
          searchToken(.exclude)
          searchToken(.body)
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("搜索语法")
  }

  private func searchToken(_ token: WritingDraftSearchToken) -> some View {
    Button {
      searchText = token.appending(to: searchText)
      isSearchFieldFocused = true
    } label: {
      Text(token.label)
        .font(.workbenchSupporting)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity)
        .padding(WorkbenchSpacing.tight)
        .background(WorkbenchBackgroundStyle.control, in: Capsule())
    }
    .focused($focusedSearchToken, equals: token)
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.bubble))
    .help(token == .body ? "body:\"…\"" : token.prefix)
    .accessibilityLabel(token == .exclude ? String(localized: "排除标签") : token.label)
    .accessibilityValue(token.prefix)
    .accessibilityIdentifier("writing-search-\(token.rawValue)")
  }

  private var searchField: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .font(.workbenchMetadata)

      // Short prompt so it never clips in a 240 pt sidebar; the accessibility
      // label keeps the full description of the searched fields.
      TextField(
        "搜索文章",
        text: Binding(get: { searchText }, set: { searchText = $0 })
      )
      .textFieldStyle(.plain)
      .focused($isSearchFieldFocused)
      .accessibilityLabel("搜索标题、摘要、标签或路径")
      .accessibilityValue(searchText.nilIfEmpty ?? String(localized: "未输入"))
      .accessibilityIdentifier("writing-draft-search")

      if !searchText.isEmpty {
        Button {
          searchText = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .foregroundStyle(.workbenchSecondary)
        .help(String(localized: "清除搜索"))
        .accessibilityLabel("清除草稿搜索")
      }

      // Full-text search is a scope of the same search, so it lives inside
      // the field instead of occupying its own sidebar row.
      Button {
        sceneCommandRouter.draftFullTextSearchAction?.open(
          DraftFullTextSearchRequest(
            query: searchText.trimmingCharacters(in: .whitespacesAndNewlines),
            scope: store.draftListContentScope == .general ? .generalDrafts : .currentSite
          )
        )
      } label: {
        Image(systemName: "doc.text.magnifyingglass")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .foregroundStyle(.workbenchSecondary)
      .help("在命令面板中搜索文章正文")
      .accessibilityLabel("在命令面板中搜索文章正文")
      .accessibilityIdentifier("writing-draft-full-text-search")
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.icon)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  @ViewBuilder
  private var activeFilterBanner: some View {
    // Quick filters and the search field already display their active state.
    // Only show this banner when an overflow menu filter is active.
    if filter != .all && !DraftListFilter.primaryFilters.contains(filter) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "line.3.horizontal.decrease.circle.fill")
          .font(.workbenchMetadata)
          .foregroundStyle(workbenchAccentColor)
        Text(String(format: String(localized: "已筛选：%@"), filter.localizedDisplayName))
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)

        Spacer(minLength: 0)

        Button {
          filter = .all
        } label: {
          HStack(spacing: 2) {
            Text(String(localized: "清除筛选"))
            Image(systemName: "xmark")
              .font(.system(size: WorkbenchIconSize.indicator, weight: .bold))
          }
          .font(.workbenchMetadata)
          .foregroundStyle(workbenchAccentColor)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .help(String(localized: "重置所有筛选与搜索条件"))
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(
        workbenchAccentColor.opacity(WorkbenchOpacity.accentBackground),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
    }
  }

  private var quickFilterBar: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: WorkbenchSpacing.tight) {
        ForEach(DraftListFilter.primaryFilters) { candidate in
          quickFilterChip(candidate)
        }
      }

      VStack(spacing: WorkbenchSpacing.tight) {
        HStack(spacing: WorkbenchSpacing.tight) {
          ForEach(DraftListFilter.primaryFilters.prefix(2)) { candidate in
            quickFilterChip(candidate)
          }
        }
        HStack(spacing: WorkbenchSpacing.tight) {
          ForEach(DraftListFilter.primaryFilters.dropFirst(2)) { candidate in
            quickFilterChip(candidate)
          }
        }
      }
    }
    .padding(2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("writing-draft-quick-filters")
  }

  private func quickFilterChip(_ candidate: DraftListFilter) -> some View {
    let isSelected = filter == candidate
    return Button {
      filter = candidate
    } label: {
      Text(candidate.quickFilterTitle)
        .font(.workbenchSupporting)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, WorkbenchSpacing.tight)
        .padding(.vertical, WorkbenchSpacing.tight)
        .foregroundStyle(isSelected ? WorkbenchTheme.primaryActionForeground : Color.primary)
        .background(
          isSelected ? workbenchProminentActionFill : Color.clear,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
        )
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.bubble))
    .help(candidate.quickFilterTitle)
    .accessibilityLabel(candidate.quickFilterTitle)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("writing-draft-quick-filter-\(candidate.rawValue)")
  }

  private var draftListFilterMenu: some View {
    let hasActiveFilter = filter != .all
    return Menu {
      ForEach(DraftListFilter.primaryFilters) { candidate in
        filterButton(candidate)
      }
      Divider()
      ForEach(DraftListFilter.overflowFilters) { candidate in
        filterButton(candidate)
      }
    } label: {
      WorkspaceSidebarHeaderIcon(
        hasActiveFilter
          ? "line.3.horizontal.decrease.circle.fill"
          : "line.3.horizontal.decrease"
      )
      .foregroundStyle(
        hasActiveFilter ? AnyShapeStyle(workbenchAccentColor) : AnyShapeStyle(.workbenchSecondary)
      )
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(filter.localizedDisplayName)
    .accessibilityLabel("筛选")
    .accessibilityValue(filter.localizedDisplayName)
    .accessibilityIdentifier("writing-draft-filter")
  }

  private var draftListSortMenu: some View {
    let hasCustomSort = sortOrder != .updatedNewest
    return Menu {
      Picker("排序", selection: $sortOrderRawValue) {
        ForEach(WritingDraftSortOrder.allCases) { option in
          Text(option.localizedDisplayName).tag(option.rawValue)
        }
      }
    } label: {
      WorkspaceSidebarHeaderIcon("arrow.up.arrow.down")
        .foregroundStyle(
          hasCustomSort ? AnyShapeStyle(workbenchAccentColor) : AnyShapeStyle(.workbenchSecondary)
        )
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(sortOrder.localizedDisplayName)
    .accessibilityLabel("排序")
    .accessibilityValue(sortOrder.localizedDisplayName)
    .accessibilityIdentifier("writing-draft-sort")
  }

  private var draftListArrangementMenus: some View {
    Menu {
      Picker("文章分组方式", selection: $displayModeRawValue) {
        ForEach(WritingDraftListDisplayMode.allCases) { option in
          Text(writingDraftDisplayModeName(option)).tag(option.rawValue)
        }
      }
      if store.draftListContentScope == .general {
        Divider()
        Button {
          beginCreatingGeneralFolder(for: Array(selectedDraftIDs))
        } label: {
          Label("新建文件夹并移入所选草稿…", systemImage: "folder.badge.plus")
        }
        .disabled(selectedDraftIDs.isEmpty)
      }
    } label: {
      Label("文章显示选项", systemImage: writingDraftDisplayModeIcon(effectiveDisplayMode))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(writingDraftDisplayModeName(effectiveDisplayMode))
    .accessibilityLabel(String(localized: "文章显示选项"))
    .accessibilityValue(writingDraftDisplayModeName(effectiveDisplayMode))
    .accessibilityIdentifier("writing-draft-display-mode")
  }

  private func writingDraftDisplayModeName(_ mode: WritingDraftListDisplayMode) -> String {
    switch mode {
    case .flat:
      return String(localized: "列表")
    case .folders:
      return String(localized: "文件夹")
    case .publicationDate:
      return String(localized: "按发布日期")
    }
  }

  private func writingDraftDisplayModeIcon(_ mode: WritingDraftListDisplayMode) -> String {
    switch mode {
    case .flat: return "list.bullet"
    case .folders: return "folder"
    case .publicationDate: return "calendar"
    }
  }

  @ViewBuilder
  private func filterButton(_ candidate: DraftListFilter) -> some View {
    Button {
      filter = candidate
    } label: {
      if filter == candidate {
        Label(candidate.localizedDisplayName, systemImage: "checkmark")
      } else {
        Text(candidate.localizedDisplayName)
      }
    }
    .accessibilityAddTraits(filter == candidate ? .isSelected : [])
  }
}
