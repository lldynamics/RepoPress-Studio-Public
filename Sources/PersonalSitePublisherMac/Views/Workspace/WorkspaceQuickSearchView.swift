import Foundation
import PublishingWorkbenchCore
import SwiftUI

struct WorkspaceQuickSearchSnapshot {
  let matchingDrafts: [ArticleDraft]
  let visibleDrafts: [ArticleDraft]

  var isEmpty: Bool { matchingDrafts.isEmpty }
}

struct WorkspaceQuickSearchView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @EnvironmentObject private var sceneCommandRouter: WorkspaceSceneCommandRouter
  let store: WorkbenchStore
  let scope: WorkspaceQuickSearchScope
  let selectedSection: WorkspaceSection
  let onSelectSection: (WorkspaceSection) -> Void
  @ObservedObject private var contentHealthSidebarProjection: ContentHealthSidebarProjection
  private let contentHealthFilter: Binding<ContentHealthContextFilter>?
  private let imageWorkbenchContextStage: Binding<ImageWorkbenchContextStage>?
  private let imageBrowserSession: RepositoryImageBrowserSession?
  private let repositoryContextStage: Binding<RepositoryContextStage>?
  private let draftListState: DraftListStore
  @State private var query = ""
  @FocusState private var isSearchFocused: Bool

  init(
    store: WorkbenchStore,
    scope: WorkspaceQuickSearchScope,
    selectedSection: WorkspaceSection,
    onSelectSection: @escaping (WorkspaceSection) -> Void,
    contentHealthSidebarProjection: ContentHealthSidebarProjection,
    contentHealthFilter: Binding<ContentHealthContextFilter>? = nil,
    imageWorkbenchContextStage: Binding<ImageWorkbenchContextStage>? = nil,
    imageBrowserSession: RepositoryImageBrowserSession? = nil,
    repositoryContextStage: Binding<RepositoryContextStage>? = nil
  ) {
    self.store = store
    self.scope = scope
    self.selectedSection = selectedSection
    self.onSelectSection = onSelectSection
    _contentHealthSidebarProjection = ObservedObject(
      wrappedValue: contentHealthSidebarProjection
    )
    self.contentHealthFilter = contentHealthFilter
    self.imageWorkbenchContextStage = imageWorkbenchContextStage
    self.imageBrowserSession = imageBrowserSession
    self.repositoryContextStage = repositoryContextStage
    draftListState = store.draftList
  }

  var body: some View {
    VStack(spacing: 0) {
      if let repositoryContextStage {
        // Site pages lead with the same stage list as site checks, which has
        // no search field, so switching between them never shifts the rows.
        repositoryStageNavigation(repositoryContextStage)
          .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
          .padding(.bottom, WorkspaceSidebarMetrics.toolbarVerticalPadding)
        if showsSearchField {
          searchField
            .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
            .padding(.bottom, WorkspaceSidebarMetrics.toolbarVerticalPadding)
        }
      } else {
        if showsSearchField {
          searchField
            .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
            .padding(.vertical, WorkspaceSidebarMetrics.toolbarVerticalPadding)
        }

        if let imageWorkbenchContextStage {
          imageStageNavigation(imageWorkbenchContextStage)
            .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
            .padding(.bottom, WorkspaceSidebarMetrics.toolbarVerticalPadding)
        } else if let contentHealthFilter {
          contentHealthNavigation(contentHealthFilter)
            .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
            .padding(.bottom, WorkspaceSidebarMetrics.toolbarVerticalPadding)
        }
      }

      if contentHealthFilter == nil {
        Divider()

        if scope == .imageResources {
          if let imageBrowserSession, let imageWorkbenchContextStage {
            RepositoryImageSidebarHost(
              session: imageBrowserSession, stage: imageWorkbenchContextStage
            )
          } else {
            imageResourceState
          }
        } else {
          searchResultsContent(searchSnapshot)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // On the checks page the stage navigation is the only child; keep its own
    // repository-sidebar-stage-navigation container.
    .workbenchAccessibilityContainer(identifier: "workspace-quick-search")
  }

  private func repositoryStageNavigation(
    _ stage: Binding<RepositoryContextStage>
  ) -> some View {
    VStack(spacing: 2) {
      ForEach(RepositoryContextStage.navigationStages) { item in
        repositoryStageButton(item, stage: stage)
      }
      WorkspaceSidebarStageButton(
        title: WorkspaceNavigationRouteDescriptor.accessibilityLabel(for: .contentHealth),
        systemImage: WorkspaceSection.contentHealth.systemImage,
        isSelected: selectedSection == .contentHealth,
        help: WorkspaceNavigationRouteDescriptor.title(for: .contentHealth) + "（⌘5）",
        identifier: "repository-sidebar-stage-checks"
      ) {
        contentHealthFilter?.wrappedValue = .overview
        onSelectSection(.contentHealth)
      }
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("仓库与发布页面")
    .accessibilityValue(
      selectedSection == .contentHealth
        ? WorkspaceNavigationRouteDescriptor.title(for: .contentHealth)
        : stage.wrappedValue.primaryNavigationStage.accessibilityTitle
    )
    .accessibilityIdentifier("repository-sidebar-stage-navigation")
  }

  private func repositoryStageButton(
    _ item: RepositoryContextStage,
    stage: Binding<RepositoryContextStage>
  ) -> some View {
    let isSelected = selectedSection == .sync && stage.wrappedValue.primaryNavigationStage == item
    let isDisabled = item.requiresRepository && !hasSelectedRepository

    return WorkspaceSidebarStageButton(
      title: item.title,
      systemImage: repositoryStageSystemImage(item),
      isSelected: isSelected,
      isDisabled: isDisabled,
      help: item.accessibilityTitle,
      identifier: "repository-sidebar-stage-\(item.rawValue)"
    ) {
      stage.wrappedValue = item
      onSelectSection(.sync)
    }
  }

  private func imageStageNavigation(
    _ stage: Binding<ImageWorkbenchContextStage>
  ) -> some View {
    VStack(spacing: 2) {
      ForEach(ImageWorkbenchContextStage.navigationStages) { item in
        WorkspaceSidebarStageButton(
          title: item.title,
          systemImage: item.systemImage,
          isSelected: stage.wrappedValue == item,
          help: item.accessibilityTitle,
          identifier: "image-sidebar-stage-\(item.rawValue)"
        ) {
          stage.wrappedValue = item
        }
      }
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("图片工作台页面")
    .accessibilityValue(stage.wrappedValue.accessibilityTitle)
    .accessibilityIdentifier("image-sidebar-stage-navigation")
  }

  private func contentHealthNavigation(
    _ filter: Binding<ContentHealthContextFilter>
  ) -> some View {
    VStack(spacing: 2) {
      ForEach(ContentHealthContextFilter.navigationFilters) { item in
        WorkspaceSidebarStageButton(
          title: item.title,
          systemImage: item.systemImage,
          isSelected: filter.wrappedValue == item,
          help: item.accessibilityTitle,
          identifier: "content-health-sidebar-stage-\(item.rawValue)"
        ) {
          filter.wrappedValue = item
        }
      }
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("内容健康页面")
    .accessibilityValue(filter.wrappedValue.accessibilityTitle)
    .accessibilityIdentifier("content-health-sidebar-stage-navigation")
  }

  private func repositoryStageSystemImage(_ stage: RepositoryContextStage) -> String {
    switch stage {
    case .overview:
      return "rectangle.grid.2x2"
    case .changes:
      return "arrow.left.arrow.right"
    case .history:
      return "clock.arrow.circlepath"
    }
  }

  /// Empty and loading states sit a little lower than the list they replace.
  private static let emptyStateTopInset = WorkbenchSpacing.spacious + WorkbenchSpacing.tight

  private var showsSearchField: Bool {
    scope != .imageResources && contentHealthFilter == nil
  }

  private var hasSelectedRepository: Bool {
    !store.activeProfile.localRepositoryRootPath
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .isEmpty
  }

  private var searchField: some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)

      TextField("筛选标题、标签等", text: $query)
        .textFieldStyle(.plain)
        .focused($isSearchFocused)
        .onSubmit(openFirstResult)
        .accessibilityLabel("筛选当前站点文章信息")
        .help("仅筛选标题、Slug、摘要、标签、分类和路径；正文请使用全文搜索。")
        .accessibilityValue(query.nilIfEmpty ?? "未输入")
        .accessibilityIdentifier("workspace-quick-search-field")

      if !query.isEmpty {
        Button {
          query = ""
          isSearchFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help("清除搜索")
        .accessibilityLabel("清除搜索")
        .accessibilityIdentifier("workspace-quick-search-clear")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .frame(minHeight: 30)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
    }
  }

  @ViewBuilder
  private func searchResultsContent(_ snapshot: WorkspaceQuickSearchSnapshot) -> some View {
    if store.visibleDrafts.isEmpty {
      noArticlesState
    } else if scope == .aiFixes {
      switch contentHealthQueueState {
      case .loading:
        aiFixQueueLoadingState
      case .failed:
        aiFixQueueFailureState
      case .cancelled:
        aiFixQueueCancelledState
      case .ready:
        if snapshot.isEmpty {
          if normalizedQuery.isEmpty {
            noAIFixableArticlesState
          } else {
            noResultsState
          }
        } else {
          resultList(snapshot)
        }
      }
    } else if snapshot.isEmpty {
      noResultsState
    } else {
      resultList(snapshot)
    }
  }

  private var imageResourceState: some View {
    VStack(spacing: 10) {
      Image(systemName: "photo.stack")
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      Text("图片资源")
        .font(.workbenchItemTitle)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.top, Self.emptyStateTopInset)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("image-resource-sidebar-state")
  }

  private func resultList(_ snapshot: WorkspaceQuickSearchSnapshot) -> some View {
    List {
      Section {
        ForEach(snapshot.visibleDrafts) { draft in
          resultRow(draft)
        }
      } header: {
        HStack(spacing: 8) {
          Text(LocalizedStringKey(resultSectionTitle))
          Spacer(minLength: 4)
          Text(resultCountLabel(for: snapshot))
            .foregroundStyle(.workbenchSecondary)
        }
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
    .accessibilityLabel("当前站点文章搜索结果")
    .accessibilityIdentifier("workspace-quick-search-results")
  }

  private func resultRow(_ draft: ArticleDraft) -> some View {
    let display = store.privateContentDisplay(for: draft)
    let title = display.title.nilIfEmpty ?? String(localized: "未命名文章")
    let detail =
      display.isMasked
      ? display.summary
      : (draft.slug.nilIfEmpty ?? display.summary)

    return Button {
      openDraft(draft.id)
    } label: {
      HStack(spacing: 9) {
        Image(systemName: draft.isPrivate ? "lock.doc" : "doc.text")
          .foregroundStyle(.workbenchSecondary)
          .frame(width: 16)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.workbenchItemTitle)
            .foregroundStyle(.primary)
            .lineLimit(1)
          if !detail.isEmpty {
            Text(detail)
              .font(.workbenchSupporting)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)
          }
        }

        Spacer(minLength: 4)

        Image(systemName: "chevron.right")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .help("打开文章\(title)")
    .accessibilityLabel(title)
    .accessibilityHint("打开文章并进入写作页面")
    .accessibilityIdentifier("workspace-quick-search-draft-\(draft.id.uuidString)")
  }

  private var noArticlesState: some View {
    VStack(spacing: 10) {
      Image(systemName: "doc.badge.plus")
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      Text("当前站点还没有文章")
        .font(.workbenchItemTitle)
      Button {
        store.createDraft()
      } label: {
        Label("新建文章", systemImage: "plus")
      }
      .controlSize(.regular)
      .accessibilityIdentifier("workspace-quick-search-create-draft")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.top, Self.emptyStateTopInset)
  }

  private var noResultsState: some View {
    VStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      Text("没有匹配的文章")
        .font(.workbenchItemTitle)
      Button("在正文中查找") {
        if let request = WorkspaceQuickSearchPresentation.fullTextSearchRequest(query: query) {
          sceneCommandRouter.draftFullTextSearchAction?.open(request)
        }
      }
      .buttonStyle(.link)
      .disabled(sceneCommandRouter.draftFullTextSearchAction == nil)
      .help("在当前站点的全文搜索中继续查找")
      .accessibilityIdentifier("workspace-quick-search-find-in-body")
      Button("清除搜索") {
        query = ""
        isSearchFocused = true
      }
      .buttonStyle(.link)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.top, Self.emptyStateTopInset)
  }

  private var aiFixQueueLoadingState: some View {
    VStack(spacing: 10) {
      ProgressView()
        .controlSize(.small)
      Text("正在生成 AI 可修复队列")
        .font(.workbenchItemTitle)
      Text("内容健康快照完成后，这里只显示可由 AI 协助修复的文章。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.top, Self.emptyStateTopInset)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("content-health-sidebar-ai-fix-loading")
  }

  private var aiFixQueueFailureState: some View {
    VStack(spacing: 10) {
      Image(systemName: "exclamationmark.triangle")
        .font(.workbenchTitle2)
        .foregroundStyle(WorkbenchTheme.warning)
        .accessibilityHidden(true)
      Text("AI 可修复队列暂时不可用")
        .font(.workbenchItemTitle)
      Text("请在右侧重新检查内容健康快照。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.top, Self.emptyStateTopInset)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("content-health-sidebar-ai-fix-failure")
  }

  private var aiFixQueueCancelledState: some View {
    VStack(spacing: 10) {
      Image(systemName: "pause.circle")
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      Text("内容健康检查已取消")
        .font(.workbenchItemTitle)
      Text("请在内容健康页面点击“重新开始”，生成 AI 可修复队列。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.top, Self.emptyStateTopInset)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("content-health-sidebar-ai-fix-cancelled")
  }

  private var noAIFixableArticlesState: some View {
    VStack(spacing: 10) {
      Image(systemName: "checkmark.circle")
        .font(.workbenchTitle2)
        .foregroundStyle(WorkbenchTheme.success)
        .accessibilityHidden(true)
      Text("当前没有可由 AI 修复的文章")
        .font(.workbenchItemTitle)
      Text("当前站点的摘要、标签和 Front Matter 暂无可由 AI 协助修复的问题。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.top, Self.emptyStateTopInset)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("content-health-sidebar-ai-fix-empty")
  }

  private var normalizedQuery: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var resultSectionTitle: String {
    WorkspaceQuickSearchPresentation.resultSectionTitle(
      query: normalizedQuery,
      scope: scope
    )
  }

  private var searchSnapshot: WorkspaceQuickSearchSnapshot {
    _ = draftListState.presentationRevision
    let index = draftListState.searchIndex(for: .activeSite)
    let matchingDrafts = index.matching(
      query: normalizedQuery,
      preferredDraftIDs: preferredDraftIDs
    ).filter { draft in
      (includedDraftIDs?.contains(draft.id) ?? true)
        && (normalizedQuery.isEmpty
          || store.matchesPrivacyProtectedDraftSearch(
            draft,
            query: normalizedQuery,
            profile: store.activeProfile
          ))
    }
    let visibleDrafts = WorkspaceQuickSearchPresentation.visibleDrafts(
      from: matchingDrafts,
      query: normalizedQuery
    )
    return WorkspaceQuickSearchSnapshot(
      matchingDrafts: matchingDrafts,
      visibleDrafts: visibleDrafts
    )
  }

  private var includedDraftIDs: Set<UUID>? {
    switch scope {
    case .recent:
      return nil
    case .imageResources:
      return []
    case .aiFixes:
      switch contentHealthQueueState {
      case .ready(let orderedDraftIDs):
        return Set(orderedDraftIDs)
      case .loading, .failed, .cancelled:
        return []
      }
    }
  }

  private var preferredDraftIDs: [UUID]? {
    guard scope == .aiFixes,
      case .ready(let orderedDraftIDs) = contentHealthQueueState
    else {
      return nil
    }
    return orderedDraftIDs
  }

  private var contentHealthQueueState: ContentHealthSidebarProjection.QueueState {
    contentHealthSidebarProjection.queueState(for: store.activeProfile.id)
  }

  private func resultCountLabel(for snapshot: WorkspaceQuickSearchSnapshot) -> String {
    let count = snapshot.matchingDrafts.count
    let limit =
      normalizedQuery.isEmpty
      ? WorkspaceQuickSearchPresentation.recentResultLimit
      : WorkspaceQuickSearchPresentation.searchResultLimit
    return count > limit ? "\(limit)+" : "\(count)"
  }

  private func openFirstResult() {
    guard let draftID = searchSnapshot.visibleDrafts.first?.id else { return }
    openDraft(draftID)
  }

  private func openDraft(_ draftID: UUID) {
    _ = store.focusDraft(draftID, section: .writing)
  }
}
