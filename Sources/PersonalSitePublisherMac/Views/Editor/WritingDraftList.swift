import PublishingWorkbenchCore
import SwiftUI

extension WritingDraftColumn {
  var paginatedDrafts: [ArticleDraft] {
    paginatedDraftSnapshot
  }

  private var draftListAccessibilityValue: String {
    String(localized: "已显示 \(paginatedDrafts.count) 篇，共 \(filteredDraftCount) 篇")
  }

  private var draftListBase: some View {
    List(selection: draftSelection) {
      if isDraftListLoading {
        ForEach(0..<skeletonPlaceholderCount, id: \.self) { _ in
          WritingDraftSkeletonRow()
            .listRowInsets(listRowInsets)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .allowsHitTesting(false)
        }
      } else {
        if filteredDraftCount == 0 {
          draftListEmptyState
        } else if isFolderDisplayMode {
          folderDraftListContent
        } else if effectiveDisplayMode == .publicationDate {
          publicationDateSectionedDraftListContent
        } else if sortOrder == .updatedNewest || sortOrder == .updatedOldest {
          recencySectionedDraftListContent
        } else {
          ForEach(Array(paginatedDrafts.enumerated()), id: \.1.id) { index, draft in
            draftRow(draft)
              .onAppear {
                maybeLoadMoreDraftsIfNeeded(
                  currentIndex: index,
                  visibleCount: paginatedDrafts.count
                )
              }
          }

          if paginatedDrafts.count < filteredDraftCount {
            loadMoreDraftsButton
          }
        }
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
    .background(Color.clear)
  }

  private var publicationDateProjection: WritingDraftPublicationDateProjection {
    publicationDateProjection(for: filteredDrafts)
  }

  private func publicationDateProjection(for drafts: [ArticleDraft])
    -> WritingDraftPublicationDateProjection
  {
    let service = WritingCalendarService()
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    return WritingDraftPublicationDateProjection(
      filteredDrafts: drafts, calendar: calendar, locale: locale,
      publicationDate: { draft in
        guard !store.privateContentDisplay(for: draft).isMasked else { return nil }
        return service.publicationDate(for: draft, profile: store.profile(for: draft))
      }
    )
  }

  /// Searches reveal results transiently. Programmatic selection also loads
  /// the selected row before opening its ancestors, including later pages.
  func synchronizePublicationDateExpansionState(
    reset: Bool = false, revealSelection: Bool = false
  ) {
    if reset { hasInitializedPublicationDateExpansion = false }
    guard effectiveDisplayMode == .publicationDate else { return }
    let projection = publicationDateProjection
    let universeProjection = publicationDateProjection(for: visibleDraftSnapshot)
    if !hasInitializedPublicationDateExpansion {
      publicationDateExpansionState = WritingDraftFolderExpansionState(
        initiallyExpandedFolderIDs: universeProjection.roots.filter { $0.kind == .year }.map(\.id)
      )
      hasInitializedPublicationDateExpansion = true
    } else {
      // Filtering must not erase user choices for temporarily hidden years.
      publicationDateExpansionState.reconcile(validFolderIDs: universeProjection.allNodeIDs)
    }
    publicationDateExpansionState.clearTransientReveal()
    if !debouncedSearchText.isEmpty {
      publicationDateExpansionState.revealSearchResultAncestors(projection.allNodeIDs)
    }
    guard revealSelection, let selectedDraftID,
      let ancestors = projection.ancestorsByDraftID[selectedDraftID],
      let selectedIndex = draftListCache.filteredDraftIDs.firstIndex(of: selectedDraftID)
    else { return }
    if selectedIndex >= draftListLimit {
      draftListLimit = selectedIndex + 1
      refreshVisibleRowPresentations()
    }
    publicationDateExpansionState.revealAncestorsForSelection(ancestors)
  }

  @ViewBuilder
  private var publicationDateSectionedDraftListContent: some View {
    let entries = publicationDateProjection.entries(
      loadedDraftIDs: Set(paginatedDrafts.map(\.id)),
      expandedNodeIDs: publicationDateExpansionState.expandedFolderIDs
    )
    ForEach(entries) { entry in
      if let node = entry.node {
        publicationDateHeaderRow(node, depth: entry.depth)
      } else if let row = entry.row {
        draftRow(row.draft)
          .padding(.leading, CGFloat(entry.depth) * 14)
          .onAppear {
            maybeLoadMoreDraftsIfNeeded(
              currentIndex: row.index, visibleCount: paginatedDrafts.count
            )
          }
      }
    }
    if paginatedDrafts.count < filteredDraftCount {
      loadMoreDraftsButton
    }
  }

  private func publicationDateHeaderRow(
    _ node: WritingDraftPublicationDateProjection.Node, depth: Int
  ) -> some View {
    let isExpanded = publicationDateExpansionState.isExpanded(node.id)
    let groupTotalText = node.totalDraftCount.formatted(.number.locale(locale))
    return Button {
      publicationDateExpansionState.toggle(node.id)
    } label: {
      HStack(spacing: 7) {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
          .frame(width: 12)
        Text(node.title)
        Text("（\(groupTotalText) 篇）")
          .monospacedDigit()
        Spacer(minLength: 6)
      }
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(.workbenchSecondary)
      .padding(.leading, CGFloat(depth) * 14)
      .padding(.horizontal, WorkbenchSpacing.tight)
      .padding(.vertical, WorkbenchSpacing.tight)
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .listRowInsets(listRowInsets)
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .accessibilityLabel(String(localized: "\(node.title)，\(groupTotalText) 篇文章"))
    .accessibilityValue(isExpanded ? String(localized: "已展开") : String(localized: "已折叠"))
    .accessibilityIdentifier("writing-draft-date-\(node.id)")
  }

  /// When ordered by update time, "今天 / 本周 / 更早" headers make long lists
  /// easier to scan; other orders keep a single flat list.
  @ViewBuilder
  private var recencySectionedDraftListContent: some View {
    ForEach(WritingDraftRecencyGroup.sections(for: paginatedDrafts)) { section in
      Section {
        ForEach(section.rows, id: \.draft.id) { row in
          draftRow(row.draft)
            .onAppear {
              maybeLoadMoreDraftsIfNeeded(
                currentIndex: row.index,
                visibleCount: paginatedDrafts.count
              )
            }
        }
      } header: {
        Text(section.group.title)
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
          .accessibilityAddTraits(.isHeader)
      }
    }

    if paginatedDrafts.count < filteredDraftCount {
      loadMoreDraftsButton
    }
  }

  @ViewBuilder
  private var folderDraftListContent: some View {
    ForEach(draftListCache.folderEntries) { entry in
      folderDraftListEntry(entry)
    }

    if paginatedDrafts.count < filteredDraftCount {
      loadMoreDraftsButton
    }
  }

  @ViewBuilder
  private func folderDraftListEntry(_ entry: WritingDraftFolderListEntry) -> some View {
    if let folder = entry.folder {
      folderHeaderRow(folder, depth: entry.depth)
    } else if let draftID = entry.draftID,
      let draft = draftListCache.renderedDraft(for: draftID)
    {
      draftRow(draft)
        .padding(.leading, CGFloat(entry.depth) * 14)
    }
  }

  private func folderHeaderRow(_ folder: DraftFolderNode, depth: Int) -> some View {
    let isExpanded = folderExpansionState.isExpanded(folder.id)
    let displayName = folderDisplayName(for: folder)
    let expansionLabel =
      isExpanded
      ? String(localized: "已展开")
      : String(localized: "已折叠")

    return Button {
      folderExpansionState.toggle(folder.id)
      updateFolderEntriesCache()
    } label: {
      HStack(spacing: 7) {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 12)

        Image(systemName: folderSystemImage(for: folder))
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 16)

        Text(displayName)
          .font(.workbenchBody.weight(.medium))
          .workbenchTruncatedIdentity(displayName)

        Spacer(minLength: 6)

        Text(folder.totalDescendantDraftCount.formatted())
          .font(.workbenchSupporting.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(.leading, CGFloat(depth) * 14)
      .padding(.horizontal, WorkbenchSpacing.tight)
      .padding(.vertical, WorkbenchSpacing.tight)
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .listRowInsets(listRowInsets)
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .help(folderHeaderHelp(for: folder))
    .accessibilityLabel(
      String(localized: "\(displayName)，\(folder.totalDescendantDraftCount) 篇文章")
    )
    .accessibilityValue(expansionLabel)
    .accessibilityIdentifier(
      "writing-draft-folder-\(RepositoryAccessibilityIdentifier.token(for: folder.id))"
    )
    .contextMenu {
      if store.draftListContentScope == .general, folder.kind == .directory {
        Button("重命名文件夹…") {
          beginRenamingGeneralFolder(folder.name)
        }
        Button("移出文件夹") {
          moveGeneralFolderContentsToUnfiled(folder.name)
        }
      }
    }
  }

  private func folderDisplayName(for folder: DraftFolderNode) -> String {
    switch folder.kind {
    case .directory:
      return folder.name
    case .protectedContent:
      return String(localized: "display.draft-list-filter.private-articles")
    case .unfiled:
      return String(localized: "未分类")
    case .root:
      return String(localized: "文件夹")
    }
  }

  private func folderSystemImage(for folder: DraftFolderNode) -> String {
    switch folder.kind {
    case .directory:
      return "folder"
    case .protectedContent:
      return "lock.folder"
    case .unfiled:
      return "tray"
    case .root:
      return "folder"
    }
  }

  private func folderHeaderHelp(for folder: DraftFolderNode) -> String {
    switch folder.kind {
    case .protectedContent:
      return String(localized: "display.draft-list-filter.private-articles")
    case .unfiled:
      return String(localized: "未分类")
    case .directory, .root:
      return folder.directoryPath ?? folderDisplayName(for: folder)
    }
  }

  private var draftListWithInputEvents: some View {
    draftListBase
      .background {
        WritingDraftImageSummaryRefreshHost(store: store)
      }
      .onDeleteCommand {
        requestDeleteSelectedDraft()
      }
      .onAppear {
        synchronizeDraftSelectionFromWindow()
        applyDraftFilterDebounce()
        refreshDraftListLoadingState()
        refreshDraftCountsWithoutFiltering()
        synchronizePublicationDateExpansionState(revealSelection: true)
      }
      .onChange(of: searchText) { _, _ in
        scheduleDraftFilterDebounce()
      }
      .onChange(of: filter) { _, _ in
        scheduleDraftFilterDebounce()
      }
      .onChange(of: sortOrderRawValue) { _, _ in
        handleDraftListSortChange()
      }
  }

  private var draftListWithStoreEvents: some View {
    draftListWithInputEvents
      .onChange(of: debouncedSearchText) { _, _ in
        handleDraftListFilterChange()
        synchronizePublicationDateExpansionState()
      }
      .onChange(of: debouncedFilter) { _, _ in
        handleDraftListFilterChange()
      }
      .onChange(of: draftListState.taskQueueStateVersion) { _, _ in
        handleDraftListStoreUpdate()
      }
      .onChange(of: draftListState.articleStatusRevision) { _, _ in
        handleDraftListStoreUpdate()
      }
      .onChange(of: draftListState.repositoryReport) { _, _ in
        handleDraftListStoreUpdate()
      }
      .onChange(of: draftListState.presentationRevision) { _, _ in
        handleDraftListPresentationRevisionChange()
      }
      .onChange(of: draftListState.contentScope) { _, _ in
        applyDraftFilterDebounce()
        synchronizePublicationDateExpansionState(reset: true, revealSelection: true)
      }
      .onChange(of: displayModeRawValue) { _, _ in
        synchronizeFolderExpansionState()
        synchronizePublicationDateExpansionState(revealSelection: true)
      }
      .onChange(of: selectedDraftID) { _, _ in
        revealSelectedDraftIfNeeded()
        synchronizeDraftSelectionFromWindow()
        synchronizePublicationDateExpansionState(revealSelection: true)
      }
      .onChange(of: draftListCache.filteredDraftIDs) { _, _ in
        synchronizePublicationDateExpansionState()
      }
      .onChange(of: filteredDraftCount) { _, newCount in
        handleFilteredDraftCountChange(newCount)
      }
  }

  var draftList: some View {
    draftListWithStoreEvents
      .accessibilityLabel("文章列表")
      .accessibilityValue(draftListAccessibilityValue)
      .accessibilityIdentifier("writing-draft-list")
  }

  private var loadMoreDraftsButton: some View {
    Button {
      loadMoreDrafts()
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "chevron.down.circle")
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 16)
        Text("显示更多文章")
        Spacer(minLength: 8)
        Text("\(paginatedDrafts.count) / \(filteredDraftCount)")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, WorkbenchSpacing.tight)
      .padding(.vertical, WorkbenchSpacing.icon)
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .listRowInsets(listRowInsets)
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .accessibilityLabel("显示更多文章")
    .accessibilityValue(
      String(localized: "当前显示 \(paginatedDrafts.count) 篇，共 \(filteredDraftCount) 篇")
    )
    .accessibilityHint(String(localized: "每次再显示最多 \(draftPageStep) 篇文章"))
  }

  private func maybeLoadMoreDraftsIfNeeded(
    currentIndex: Int,
    visibleCount: Int
  ) {
    guard visibleCount < filteredDraftCount else {
      return
    }
    let triggerIndex = max(0, visibleCount - draftLoadMorePrefetchThreshold)
    guard currentIndex >= triggerIndex else {
      return
    }
    guard draftListCache.lastLoadMoreTriggerCount != visibleCount else {
      return
    }
    draftListCache.lastLoadMoreTriggerCount = visibleCount
    loadMoreDrafts()
  }

  private func draftRow(_ draft: ArticleDraft) -> some View {
    let presentation =
      draftListCache.rowPresentations[draft.id]
      ?? WritingDraftRowPresentation(
        draft: draft,
        profile: store.profile(for: draft),
        display: store.privateContentDisplay(for: draft)
      )
    return WritingDraftRow(presentation: presentation)
      .tag(draft.id)
      .listRowInsets(listRowInsets)
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .contextMenu {
        draftContextMenu(for: draft)
      }
  }

  @ViewBuilder
  private func draftContextMenu(for draft: ArticleDraft) -> some View {
    let actionDraft = liveDraft(for: draft) ?? draft

    Button {
      onFocusDraft(draft.id, .writing)
    } label: {
      Label("编辑文章", systemImage: "square.and.pencil")
    }

    if let session = workspaceWindowSession {
      Button {
        session.openDraftInTab(draft.id, pinned: false) { section, activeID in
          store.selectSection(section)
          _ = store.activateDraftSelectionContext(activeID)
        }
      } label: {
        Label("在新标签页打开", systemImage: "plus.square.on.square")
      }

      Button {
        let isCurrentlyPinned = session.writingTabsState.isPinned(draft.id)
        if isCurrentlyPinned {
          session.writingTabsState.togglePin(draft.id)
        } else {
          session.openDraftInTab(draft.id, pinned: true) { section, activeID in
            store.selectSection(section)
            _ = store.activateDraftSelectionContext(activeID)
          }
        }
      } label: {
        let isPinned = session.writingTabsState.isPinned(draft.id)
        Label(
          isPinned ? "取消固定标签页" : "固定到标签栏",
          systemImage: isPinned ? "pin.slash" : "pin"
        )
      }

      if session.writingTabsState.primaryDraftID != draft.id {
        Button {
          session.openDraftInSplitComparison(draft.id) { section, activeID in
            store.selectSection(section)
            _ = store.activateDraftSelectionContext(activeID)
          }
        } label: {
          Label("在右侧并排对照", systemImage: "rectangle.split.2x1")
        }
      }
    }

    Button {
      openWindow(id: "content-popout", value: PopOutWindowTarget.draft(draft.id))
    } label: {
      Label("弹出为独立窗口", systemImage: "arrow.up.forward.app")
    }

    if !actionDraft.isGeneralDraft {
      Button {
        onFocusDraft(draft.id, .contentHealth)
      } label: {
        Label("查看发布检查", systemImage: "checklist")
      }
    } else {
      Button {
        exportGeneralDraft(actionDraft)
      } label: {
        Label("导出 Markdown…", systemImage: "square.and.arrow.up")
      }
    }

    Divider()

    draftOwnershipActions(for: actionDraft)

    if actionDraft.isGeneralDraft {
      generalDraftFolderActions(for: actionDraft)
    }

    Button {
      onFocusDraft(draft.id, .images)
    } label: {
      Label("在图片工作台检查此文", systemImage: "photo.on.rectangle")
    }

    Divider()

    if !actionDraft.isGeneralDraft,
      actionDraft.repositoryPath?.trimmedForPublishing.nilIfEmpty != nil
    {
      Button(role: .destructive) {
        guard let currentDraft = liveDraft(for: actionDraft) else { return }
        requestUnpublish(currentDraft)
      } label: {
        Label("从网站下线…", systemImage: "globe.badge.chevron.backward")
      }

      Button {
        guard let currentDraft = liveDraft(for: actionDraft) else { return }
        requestDelete(currentDraft)
      } label: {
        Label("仅移到回收站…", systemImage: "trash")
      }
    } else {
      Button(role: .destructive) {
        guard let currentDraft = liveDraft(for: actionDraft) else { return }
        requestDelete(currentDraft)
      } label: {
        Label("删除文章", systemImage: "trash")
      }
    }
  }
}

/// Keeps image-summary refreshes attached to a tiny leaf view. The writing
/// list itself does not observe image input revisions, so image-bearing body
/// edits cannot invalidate the sidebar tree.
private struct WritingDraftImageSummaryRefreshHost: View {
  let store: WorkbenchStore
  @ObservedObject private var imageWorkbench: WorkbenchImageWorkbenchFeatureFacade

  init(store: WorkbenchStore) {
    self.store = store
    _imageWorkbench = ObservedObject(wrappedValue: store.imageWorkbench)
  }

  var body: some View {
    Color.clear
      .frame(width: 0, height: 0)
      .task(id: store.imageWorkbenchInputRevision) {
        await store.refreshImageWorkbenchSiteSummaryInBackground()
      }
  }
}
