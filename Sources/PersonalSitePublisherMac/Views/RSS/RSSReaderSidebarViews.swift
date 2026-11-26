import AppKit
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct RSSReaderWorkspaceSidebar: View {
  @ObservedObject var store: RSSReaderStore
  @ObservedObject var presentation: RSSReaderPresentationState
  var workbenchStore: WorkbenchStore? = nil

  @State private var feedPendingDeletion: RSSFeed?
  @State private var feedPendingAddressEdit: RSSFeed?
  @State private var feedPendingSettings: RSSFeed?
  @State private var smartViewPendingEdit: RSSSmartView?
  @State private var isCreatingSmartView = false
  @State private var isAutomationRulesPresented = false
  @State private var isDigestComposerPresented = false

  init(
    store: RSSReaderStore,
    presentation: RSSReaderPresentationState,
    workbenchStore: WorkbenchStore? = nil,
    feedPendingDeletion: RSSFeed? = nil,
    feedPendingAddressEdit: RSSFeed? = nil,
    feedPendingSettings: RSSFeed? = nil,
    smartViewPendingEdit: RSSSmartView? = nil,
    isCreatingSmartView: Bool = false,
    isAutomationRulesPresented: Bool = false,
    isDigestComposerPresented: Bool = false
  ) {
    self.store = store
    self.presentation = presentation
    self.workbenchStore = workbenchStore
    _feedPendingDeletion = State(initialValue: feedPendingDeletion)
    _feedPendingAddressEdit = State(initialValue: feedPendingAddressEdit)
    _feedPendingSettings = State(initialValue: feedPendingSettings)
    _smartViewPendingEdit = State(initialValue: smartViewPendingEdit)
    _isCreatingSmartView = State(initialValue: isCreatingSmartView)
    _isAutomationRulesPresented = State(initialValue: isAutomationRulesPresented)
    _isDigestComposerPresented = State(initialValue: isDigestComposerPresented)
  }

  var body: some View {
    RSSFeedSidebar(
      store: store,
      presentation: presentation,
      counts: presentation.sidebarCounts(in: store),
      selectedScope: $presentation.selectedScope,
      searchDraft: presentation.searchDraft,
      isAddSubscriptionPresented: $presentation.isAddSubscriptionPresented,
      canComposeDigest: workbenchStore != nil,
      removeFeed: { feedPendingDeletion = $0 },
      editFeedAddress: { feedPendingAddressEdit = $0 },
      editFeedSettings: { feedPendingSettings = $0 },
      createSmartView: { isCreatingSmartView = true },
      editSmartView: { smartViewPendingEdit = $0 },
      presentAutomationRules: { isAutomationRulesPresented = true },
      presentDigestComposer: { isDigestComposerPresented = true }
    )
    .sheet(item: $feedPendingAddressEdit) { feed in
      RSSEditFeedURLSheet(feed: feed) { newURL in
        try store.updateFeedURL(feedID: feed.id, newURL: newURL)
        Task { await store.refresh(feedID: feed.id, force: true) }
      }
    }
    .sheet(item: $feedPendingSettings) { feed in
      RSSFeedSettingsSheet(feed: feed, availableFolders: store.availableFolders) { draft in
        try saveFeedSettings(draft, for: feed)
      }
    }
    .sheet(isPresented: $isCreatingSmartView) {
      RSSSmartViewEditorSheet(
        existingView: nil,
        availableFolders: store.availableFolders,
        onSave: { try saveNewSmartView($0) }
      )
    }
    .sheet(item: $smartViewPendingEdit) { view in
      RSSSmartViewEditorSheet(
        existingView: view,
        availableFolders: store.availableFolders,
        onSave: { try store.upsertSmartView($0) },
        onDelete: { try deleteEditedSmartView(id: $0) }
      )
    }
    .sheet(isPresented: $isAutomationRulesPresented) {
      RSSAutomationRuleEditorSheet(store: store)
    }
    .sheet(isPresented: $isDigestComposerPresented) {
      if let workbenchStore {
        RSSDigestComposerSheet(
          rssStore: store,
          workbenchStore: workbenchStore,
          selectedScope: presentation.selectedScope
        )
      }
    }
    .confirmationDialog(
      "删除订阅？",
      isPresented: deletionConfirmationBinding,
      titleVisibility: .visible
    ) {
      Button("删除订阅与本地缓存", role: .destructive) { confirmFeedDeletion() }
        .accessibilityIdentifier("rss-confirm-delete-feed")
      Button("取消", role: .cancel) { cancelFeedDeletion() }
        .accessibilityIdentifier("rss-cancel-delete-feed")
    } message: {
      Text(
        "将删除“\(feedPendingDeletion?.displayTitle ?? "该订阅")”及本机缓存文章（包括已加入稍后阅读的文章）。删除后可在底部立即撤销。"
      )
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-sidebar")
  }

  func saveFeedSettings(_ draft: RSSFeedSettingsDraft, for feed: RSSFeed) throws {
    try store.updateFeedMetadata(
      feedID: feed.id, customTitle: draft.customTitle, folder: draft.folder,
      isPinned: draft.isPinned, isPaused: draft.isPaused,
      isMutedFromUnreadCounts: draft.isMutedFromUnreadCounts, isVIP: draft.isVIP,
      autoFullTextOverride: draft.autoFullText.optionalBool,
      autoTranslateOverride: draft.autoTranslate.optionalBool,
      customRefreshIntervalMinutes: draft.customRefreshMinutes > 0
        ? draft.customRefreshMinutes : nil
    )
  }

  func saveNewSmartView(_ view: RSSSmartView) throws {
    try store.upsertSmartView(view)
    presentation.selectedScope = .smartView(view.id)
  }

  func deleteEditedSmartView(id: UUID) throws {
    if case .smartView(let selectedID) = presentation.selectedScope, selectedID == id {
      presentation.selectedScope = .all
    }
    try store.deleteSmartView(id: id)
  }

  func confirmFeedDeletion() {
    guard let pendingFeed = feedPendingDeletion else { return }
    if case .feed(let feedID) = presentation.selectedScope, feedID == pendingFeed.id {
      presentation.selectedScope = .all
      presentation.selectedArticleID = nil
    }
    store.removeFeed(id: pendingFeed.id)
    feedPendingDeletion = nil
  }

  func cancelFeedDeletion() { feedPendingDeletion = nil }

  private var deletionConfirmationBinding: Binding<Bool> {
    Binding(
      get: { feedPendingDeletion != nil },
      set: { isPresented in
        if !isPresented { feedPendingDeletion = nil }
      }
    )
  }
}

struct RSSFeedSidebar: View {
  @ObservedObject var store: RSSReaderStore
  @ObservedObject var presentation: RSSReaderPresentationState
  let counts: RSSFeedSidebarCounts
  @Binding var selectedScope: RSSArticleScope?
  @ObservedObject var searchDraft: RSSArticleSearchDraft
  @Binding var isAddSubscriptionPresented: Bool
  var canComposeDigest: Bool = false
  @State private var isAttentionSectionExpanded = false
  @State private var expandedFolders: Set<String> = []
  @FocusState private var isSearchFocused: Bool
  let removeFeed: (RSSFeed) -> Void
  let editFeedAddress: (RSSFeed) -> Void
  var editFeedSettings: (RSSFeed) -> Void = { _ in }
  var createSmartView: () -> Void = {}
  var editSmartView: (RSSSmartView) -> Void = { _ in }
  var presentAutomationRules: () -> Void = {}
  var presentDigestComposer: () -> Void = {}

  var body: some View {
    let now = Date()
    let feedGroups = RSSFeedSidebarFeedGroups(feeds: store.feeds, now: now)
    let failedFeedCount = store.feeds.filter { feed in
      switch feed.healthStatus(now: now) {
      case .failing, .backingOff: true
      case .never, .healthy: false
      }
    }.count

    VStack(spacing: 0) {
      WorkspaceContextListHeader(title: "订阅") {
        Text("\(store.feeds.count) 个订阅 · \(counts.unreadCount) 篇未读")
      } actions: {
        Button {
          isAddSubscriptionPresented = true
        } label: {
          WorkspaceSidebarHeaderIcon("plus")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.workbenchSecondary)
        .controlSize(.small)
        .help("添加 RSS 或 Atom 订阅")
        .accessibilityLabel("添加 RSS 或 Atom 订阅")
        .accessibilityIdentifier("rss-add-subscription")

        Menu {
          managementMenuItems(failedFeedCount: failedFeedCount)
        } label: {
          WorkspaceSidebarHeaderIcon("ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("订阅刷新与整理选项")
        .accessibilityLabel("订阅刷新与整理选项")
        .accessibilityIdentifier("rss-subscription-management")
      }
      .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
      .padding(.vertical, WorkspaceSidebarMetrics.headerVerticalPadding)

      Divider()

      rssSearchToolbar
        .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
        .padding(.vertical, WorkspaceSidebarMetrics.toolbarVerticalPadding)

      Divider()

      List(selection: $selectedScope) {
        Section("阅读列表") {
          scopeRow(
            title: "全部文章",
            systemImage: "tray.full",
            scope: .all,
            count: store.articleHeaders.count
          )
          scopeRow(title: "未读", systemImage: "circle", scope: .unread, count: counts.unreadCount)
          scopeRow(title: "稍后阅读", systemImage: "star", scope: .starred, count: counts.starredCount)
        }

        RSSSidebarSmartViewsSection(
          smartViews: store.smartViews,
          onEditSmartView: editSmartView,
          onDeleteSmartView: { view in
            Self.deleteSmartView(
              view,
              store: store,
              presentation: presentation,
              selectedScope: $selectedScope
            )
          }
        )

        if !feedGroups.pinned.isEmpty {
          Section("置顶订阅") {
            ForEach(feedGroups.pinned) { feed in
              rowView(for: feed, now: now)
            }
          }
        }

        if !feedGroups.needsAttention.isEmpty {
          DisclosureGroup(isExpanded: $isAttentionSectionExpanded) {
            ForEach(feedGroups.needsAttention) { feed in
              rowView(for: feed, now: now)
            }
          } label: {
            HStack(spacing: WorkbenchSpacing.control) {
              Label("需要处理", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(WorkbenchTheme.risk)
              Spacer(minLength: WorkbenchSpacing.tight)
              Text(feedGroups.needsAttention.count.formatted())
                .font(.workbenchMetadata.monospacedDigit())
                .foregroundStyle(WorkbenchTheme.risk)
                .accessibilityHidden(true)
            }
          }
          .accessibilityLabel("需要处理")
          .accessibilityValue(
            String(format: String(localized: "%lld 个订阅"), Int64(feedGroups.needsAttention.count))
          )
        }

        if !feedGroups.folders.isEmpty {
          Section("分组订阅") {
            ForEach(feedGroups.folders) { folderGroup in
              DisclosureGroup(
                isExpanded: Binding(
                  get: { expandedFolders.contains(folderGroup.name) },
                  set: { setFolder(folderGroup.name, expanded: $0) }
                )
              ) {
                ForEach(folderGroup.feeds) { feed in
                  rowView(for: feed, now: now)
                }
              } label: {
                HStack(spacing: WorkbenchSpacing.tight) {
                  Label(folderGroup.name, systemImage: "folder")
                  Spacer(minLength: WorkbenchSpacing.tight)
                  let folderUnread = folderGroup.feeds.reduce(0) {
                    $0 + counts.unreadCount(for: $1.id)
                  }
                  if folderUnread > 0 {
                    Text(folderUnread.formatted())
                      .font(.workbenchMetadata.monospacedDigit())
                      .foregroundStyle(.workbenchSecondary)
                  }
                }
              }
              .tag(RSSArticleScope.folder(folderGroup.name))
            }
          }
        }

        Section("我的订阅") {
          if store.feeds.isEmpty {
            Text("还没有订阅")
              .foregroundStyle(.workbenchSecondary)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            ForEach(feedGroups.unfolderedRegular) { feed in
              rowView(for: feed, now: now)
            }
          }
        }
      }
      .listStyle(.sidebar)
      .accessibilityLabel("RSS 订阅和阅读范围")
    }
    .onChange(of: presentation.searchFocusRequestID) { _, _ in
      isSearchFocused = true
    }
  }

  @ViewBuilder
  func managementMenuItems(failedFeedCount: Int) -> some View {
    Button {
      Task { await store.refreshAll() }
    } label: {
      Label(store.isRefreshing ? "正在刷新…" : "刷新全部", systemImage: "arrow.clockwise")
    }
    .disabled(store.isRefreshing || store.feeds.isEmpty)
    .keyboardShortcut("r", modifiers: [.command])
    .accessibilityIdentifier("rss-refresh-all-feeds")

    Button {
      Task { await store.refreshFailedFeeds() }
    } label: {
      Label("重试失败订阅（\(failedFeedCount)）", systemImage: "arrow.triangle.2.circlepath")
    }
    .disabled(store.isRefreshing || failedFeedCount == 0)
    .accessibilityIdentifier("rss-retry-failed-feeds")

    Button {
      Task { await store.refreshFavicons() }
    } label: {
      Label("刷新网站图标", systemImage: "app.badge")
    }
    .disabled(store.feeds.isEmpty)
    .accessibilityIdentifier("rss-refresh-favicons")

    Divider()

    Button(action: createSmartView) {
      Label("新建智能视图…", systemImage: "sparkles.rectangle.stack")
    }
    .accessibilityIdentifier("rss-create-smart-view")

    Button(action: presentAutomationRules) {
      Label("自动化规则…", systemImage: "gearshape.2")
    }
    .accessibilityIdentifier("rss-automation-rules")

    if canComposeDigest {
      Button(action: presentDigestComposer) {
        Label("生成 AI 日报 / 周报…", systemImage: "newspaper")
      }
      .disabled(store.articleHeaders.isEmpty)
      .accessibilityIdentifier("rss-compose-digest")
    }
  }

  func setFolder(_ folderName: String, expanded: Bool) {
    if expanded {
      expandedFolders.insert(folderName)
    } else {
      expandedFolders.remove(folderName)
    }
  }

  private func rowView(for feed: RSSFeed, now: Date) -> some View {
    RSSSidebarFeedRow(
      store: store,
      feed: feed,
      unreadCount: counts.unreadCount(for: feed.id),
      now: now,
      editFeedSettings: editFeedSettings,
      editFeedAddress: editFeedAddress,
      removeFeed: removeFeed,
      onReportError: { presentation.errorMessage = $0 }
    )
  }

  static func deleteSmartView(
    _ view: RSSSmartView,
    store: RSSReaderStore,
    presentation: RSSReaderPresentationState,
    selectedScope: Binding<RSSArticleScope?>
  ) {
    if case .smartView(let selectedID) = selectedScope.wrappedValue, selectedID == view.id {
      selectedScope.wrappedValue = .all
    }
    do {
      try store.deleteSmartView(id: view.id)
    } catch {
      presentation.errorMessage = error.localizedDescription
    }
  }

  private var rssSearchToolbar: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .font(.workbenchMetadata)

      TextField(String(localized: "搜索文章标题或正文"), text: $searchDraft.text)
        .textFieldStyle(.plain)
        .focused($isSearchFocused)
        .accessibilityLabel("搜索 RSS 文章标题或正文")
        .accessibilityIdentifier("rss-article-search")

      if !searchDraft.text.isEmpty {
        Button {
          searchDraft.text = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .foregroundStyle(.workbenchSecondary)
        .help("清除搜索")
        .accessibilityLabel("清除 RSS 文章搜索")
      }

      if searchDraft.text != presentation.debouncedSearchText {
        ProgressView()
          .controlSize(.small)
          .help("正在搜索")
          .accessibilityLabel("正在搜索 RSS 文章")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.icon)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
  }

  private func scopeRow(
    title: String,
    systemImage: String,
    scope: RSSArticleScope,
    count: Int
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: WorkbenchSpacing.control) {
      Label(title, systemImage: systemImage)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: WorkbenchSpacing.tight)
      Text(count.formatted())
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)
        .accessibilityLabel("\(count) 篇")
    }
    .tag(scope)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(title)
    .accessibilityValue("\(count) 篇")
  }
}

struct RSSFeedSidebarFolderGroup: Equatable, Identifiable {
  var id: String { name }
  let name: String
  let feeds: [RSSFeed]
}

struct RSSFeedSidebarFeedGroups: Equatable {
  let needsAttention: [RSSFeed]
  let regular: [RSSFeed]
  let pinned: [RSSFeed]
  let folders: [RSSFeedSidebarFolderGroup]
  let unfolderedRegular: [RSSFeed]

  init(feeds: [RSSFeed], now: Date = Date()) {
    var needsAttention: [RSSFeed] = []
    var regular: [RSSFeed] = []
    for feed in feeds {
      if RSSArticlePresentationSupport.feedNeedsAttention(feed, now: now) {
        needsAttention.append(feed)
      } else {
        regular.append(feed)
      }
    }
    self.needsAttention = needsAttention
    self.regular = regular
    self.pinned = regular.filter(\.isPinned)
    let remaining = regular.filter { !$0.isPinned }
    var byFolder: [String: [RSSFeed]] = [:]
    var unfoldered: [RSSFeed] = []
    for feed in remaining {
      if let folder = feed.normalizedFolder {
        byFolder[folder, default: []].append(feed)
      } else {
        unfoldered.append(feed)
      }
    }
    self.folders =
      byFolder.keys
      .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
      .map { RSSFeedSidebarFolderGroup(name: $0, feeds: byFolder[$0] ?? []) }
    self.unfolderedRegular = unfoldered
  }
}

struct RSSFeedSidebarCounts: Equatable {
  let unreadCount: Int
  let starredCount: Int
  private let unreadCountByFeedID: [UUID: Int]

  init(articles: [RSSArticleHeader], mutedFeedIDs: Set<UUID> = []) {
    var unreadCount = 0
    var starredCount = 0
    var unreadCountByFeedID: [UUID: Int] = [:]

    for article in articles {
      if article.isStarred {
        starredCount += 1
      }
      if !article.isRead {
        if !mutedFeedIDs.contains(article.feedID) {
          unreadCount += 1
        }
        unreadCountByFeedID[article.feedID, default: 0] += 1
      }
    }

    self.unreadCount = unreadCount
    self.starredCount = starredCount
    self.unreadCountByFeedID = unreadCountByFeedID
  }

  func unreadCount(for feedID: UUID) -> Int {
    unreadCountByFeedID[feedID, default: 0]
  }
}

struct RSSFeedLookup {
  private let feedsByID: [UUID: RSSFeed]

  init(feeds: [RSSFeed]) {
    feedsByID = Dictionary(
      feeds.map { ($0.id, $0) },
      uniquingKeysWith: { existing, _ in existing }
    )
  }

  subscript(feedID: UUID) -> RSSFeed? {
    feedsByID[feedID]
  }
}
