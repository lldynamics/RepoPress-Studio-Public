import AppKit
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

struct WritingDraftColumn: View {
  @Environment(\.workbenchProminentActionFill) var workbenchProminentActionFill
  @Environment(\.workbenchAccentColor) var workbenchAccentColor
  @Environment(\.locale) var locale
  let store: WorkbenchStore
  let isCompact: Bool
  /// The draft selected by this window. This is deliberately not derived from
  /// `WorkbenchStore.selectedDraftID`: the same store can back more than one
  /// workspace window.
  let selectedDraftID: UUID?
  let onSelectDraft: (UUID?) -> Void
  let onFocusDraft: (UUID, WorkspaceSection) -> Void
  let writingListState: WritingListWindowPresentationState
  let draftListState: DraftListStore
  @Environment(\.openSettings) var openSettings
  @Environment(\.openWindow) var openWindow
  @Environment(\.workspaceWindowSession) var workspaceWindowSession
  @Environment(\.settingsWorkspaceCommandAction) var settingsWorkspaceCommandAction
  @Environment(\.showPublishChecks) var showPublishChecks
  @State var displayModeRawValue = WritingDraftListDisplayMode.flat.rawValue
  @State var searchText = ""
  @State var filter: DraftListFilter = .all
  @State var sortOrderRawValue = WritingDraftSortOrder.updatedNewest.rawValue
  @State var isDraftListLoading = false
  @State var draftListLoadingNonce = 0
  @State var visibleDraftCount = 0
  @State var filteredDraftCount = 0
  @State var draftCountDelta: Int?
  @State var draftListLoadingTask: Task<Void, Never>?
  @State var draftCountBadgeTask: Task<Void, Never>?
  @State var draftFilterDebounceTask: Task<Void, Never>?
  @State var draftListLimit: Int = 36
  @State var debouncedSearchText = ""
  @State var debouncedFilter: DraftListFilter = .all
  @State var draftListCache = WritingDraftListCache()
  @State var folderExpansionState = WritingDraftFolderExpansionState()
  @State var publicationDateExpansionState = WritingDraftFolderExpansionState()
  @State var hasInitializedPublicationDateExpansion = false
  @State var folderExpansionSiteID: UUID?
  @State var folderExpansionContentScope: DraftListContentScope?
  let draftLoadMorePrefetchThreshold = 15
  @FocusState var isSearchFieldFocused: Bool
  @FocusState var focusedSearchToken: WritingDraftSearchToken?
  @State var draftPendingDeletion: ArticleDraft?
  @State var draftPendingUnpublish: ArticleDraft?
  @State var selectedDraftIDs: Set<UUID> = []
  @State var draftOwnershipTransferPlan: DraftOwnershipTransferPlan?
  @State var isMetadataBatchMaintenancePresented = false
  @State var isAIBatchMaintenancePresented = false
  @State var isTemplatePickerPresented = false
  @State var isWritingCalendarPresented = false
  @State var isSavedFiltersPresented = false
  @State var savedFilterApplication: SavedFilterApplication?
  @State var browserHandoff: WritingHandoff?
  @State var pagesRoot: URL?
  @State var pagesProfile: SiteProfile?
  @State var isGeneralFolderNamePresented = false
  @State var generalFolderNameInput = ""
  @State var generalFolderDraftIDs: [UUID] = []
  @State var generalFolderRenameSource: String?
  @State private var pendingHeadlessInboxEntries: [WorkbenchHeadlessInboxEntry] = []
  @State private var isImportingHeadlessInbox = false
  @State private var sidebarStatusMessage: String?
  @Environment(\.undoManager) var undoManager
  @EnvironmentObject var sceneCommandRouter: WorkspaceSceneCommandRouter
  @State private var sceneCommandOwnerID = UUID()

  init(
    store: WorkbenchStore,
    isCompact: Bool,
    selectedDraftID: UUID?,
    onSelectDraft: @escaping (UUID?) -> Void,
    onFocusDraft: @escaping (UUID, WorkspaceSection) -> Void,
    writingListState: WritingListWindowPresentationState
  ) {
    self.store = store
    self.isCompact = isCompact
    self.selectedDraftID = selectedDraftID
    self.onSelectDraft = onSelectDraft
    self.onFocusDraft = onFocusDraft
    self.writingListState = writingListState
    _displayModeRawValue = State(initialValue: writingListState.displayMode.rawValue)
    _searchText = State(initialValue: writingListState.searchText)
    _filter = State(initialValue: writingListState.filter)
    _sortOrderRawValue = State(initialValue: writingListState.sortOrder.rawValue)
    _folderExpansionState = State(initialValue: writingListState.makeFolderExpansionState())
    draftListState = store.draftList
  }

  var draftSelection: Binding<Set<UUID>> {
    Binding(
      get: { selectedDraftIDs },
      set: { updateDraftSelection($0) }
    )
  }

  var contentScopeSelection: Binding<DraftListContentScope> {
    Binding(
      get: { store.draftListContentScope },
      set: { store.setDraftListContentScope($0) }
    )
  }

  var contentScopePicker: some View {
    let scope =
      store.draftListContentScope == .general
      ? String(localized: "仅本地草稿", comment: "草稿范围：仅本地草稿") : String(localized: "当前站点")
    return Menu {
      Picker("内容范围", selection: contentScopeSelection) {
        Text("当前站点").tag(DraftListContentScope.currentSite)
        Text(String(localized: "仅本地草稿", comment: "草稿范围：仅本地草稿")).tag(DraftListContentScope.general)
      }
      .pickerStyle(.inline)
    } label: {
      HStack(spacing: 2) {
        Text(scope)
          .lineLimit(1)
        Image(systemName: "chevron.down")
          .font(.workbenchMetadata)
      }
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize(horizontal: false, vertical: true)
    .help(scope)
    .accessibilityLabel("内容范围")
    .accessibilityValue(scope)
    .accessibilityIdentifier("writing-content-scope")
  }

  var displayMode: WritingDraftListDisplayMode {
    WritingDraftListDisplayMode(rawValue: displayModeRawValue) ?? .flat
  }

  var isFolderDisplayMode: Bool {
    displayMode == .folders
  }

  var effectiveDisplayMode: WritingDraftListDisplayMode {
    displayMode
  }

  var body: some View {
    VStack(spacing: 0) {
      writingHeader
        .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
        .padding(.vertical, WorkspaceSidebarMetrics.headerVerticalPadding)

      if browserHandoff != nil {
        browserHandoffEntry.padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
      }
      headlessInboxBanner

      draftListToolbar
        .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
        .padding(.vertical, WorkspaceSidebarMetrics.toolbarVerticalPadding)

      Divider()

      draftList
    }
    .onAppear {
      applyWindowListState()
      refreshBrowserHandoff()
      refreshHeadlessInboxEntries()
      sceneCommandRouter.registerWritingDrafts(
        writingDraftCommandActions,
        owner: sceneCommandOwnerID
      )
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in
      refreshHeadlessInboxEntries()
    }
    .onDisappear {
      sceneCommandRouter.unregisterWritingDrafts(owner: sceneCommandOwnerID)
    }
    .onReceive(NotificationCenter.default.publisher(for: WritingHandoff.didChange, object: store)) {
      _ in refreshBrowserHandoff()
    }
    .onChange(of: store.activeProfileID) { _, _ in
      isSavedFiltersPresented = false
      savedFilterApplication = nil
      refreshBrowserHandoff()
      synchronizeFolderExpansionState()
      synchronizePublicationDateExpansionState(reset: true, revealSelection: true)
    }
    .onChange(of: writingListState.restorationRevision) { _, _ in
      applyWindowListState()
    }
    .onChange(of: searchText) { _, value in
      writingListState.searchText = value
    }
    .onChange(of: filter) { _, value in
      writingListState.filter = value
    }
    .onChange(of: displayModeRawValue) { _, value in
      writingListState.displayMode = WritingDraftListDisplayMode(rawValue: value) ?? .flat
    }
    .onChange(of: sortOrderRawValue) { _, value in
      writingListState.sortOrder = WritingDraftSortOrder(rawValue: value) ?? .updatedNewest
    }
    .onChange(of: folderExpansionState.userExpandedFolderIDs) { _, value in
      writingListState.setUserExpandedFolderIDs(value)
    }
    .task(id: store.activeProfile.localRepositoryRootURL) {
      let profile = store.activeProfile
      let root = profile.localRepositoryRootURL
      pagesRoot = nil
      guard let root, profile.purpose != .generalDraftBackup else { return }
      let config = SitePageServiceConfiguration(profile: profile)
      let hasContentRoot = await Task.detached(priority: .utility) {
        if JinfangSiteRepository.matches(rootURL: root) { return true }
        var isDirectory: ObjCBool = false
        let contentURL = root.appendingPathComponent(config.contentRoot, isDirectory: true)
        return FileManager.default.fileExists(atPath: contentURL.path, isDirectory: &isDirectory)
          && isDirectory.boolValue
      }.value
      guard !Task.isCancelled, root == store.activeProfile.localRepositoryRootURL else { return }
      pagesRoot = hasContentRoot ? root : nil
    }
    .sheet(item: $pagesProfile) { profile in
      if let root = profile.localRepositoryRootURL {
        WritingSitePagesSheet(store: store, profile: profile, root: root)
      }
    }
    .sheet(isPresented: $isWritingCalendarPresented) {
      let profile = store.activeProfile
      let scope: ArticleDraftScope =
        store.draftListContentScope == .general ? .general : .site(profile.id)
      WritingCalendarHost(store: store, profile: profile, scope: scope) { draftID in
        guard store.draft(for: draftID) != nil else { return }
        isWritingCalendarPresented = false
        onFocusDraft(draftID, .writing)
      }
    }
    .sheet(item: $draftPendingUnpublish) { draft in
      let profile = store.profile(for: draft)
      DraftUnpublishReviewView(
        target: draft,
        profile: profile,
        displayTitle: { sourceID, fallback in
          guard let source = store.draft(for: sourceID) else { return fallback }
          return store.privateContentDisplay(for: source).title
        },
        isMasked: { sourceID in
          guard let source = store.draft(for: sourceID) else { return true }
          return store.privateContentDisplay(for: source).isMasked
        },
        loadSnapshot: {
          store.flushDraftBodyEditorBuffers()
          guard let current = store.draft(for: draft.id), !current.isGeneralDraft else {
            throw NSError(
              domain: "SiteUnpublishImpact", code: 1,
              userInfo: [NSLocalizedDescriptionKey: String(localized: "文章已不存在或已移出站点，请关闭预览。")]
            )
          }
          let currentProfile = store.profile(for: current)
          return try await SiteUnpublishImpactService().previewAsync(
            target: current,
            drafts: store.drafts,
            profile: currentProfile
          )
        },
        onOpenSource: { sourceID in
          guard store.draft(for: sourceID) != nil else { return }
          draftPendingUnpublish = nil
          onFocusDraft(sourceID, .writing)
        },
        onConfirm: { preview in
          store.flushDraftBodyEditorBuffers()
          guard let current = store.draft(for: draft.id),
            preview.remainsValid(
              target: current, sources: store.drafts, profile: store.profile(for: current)
            )
          else { return false }
          let draftID = draft.id
          draftPendingUnpublish = nil
          _ = await store.unpublishDraft(id: draftID)
          return true
        },
        onCancel: {
          draftPendingUnpublish = nil
        }
      )
    }
    .confirmationDialog(
      "移到回收站？",
      isPresented: deleteConfirmationPresented,
      titleVisibility: .visible,
      presenting: draftPendingDeletion
    ) { draft in
      Button("移到回收站", role: .destructive) {
        store.deleteDraft(id: draft.id)
        draftPendingDeletion = nil
      }
      Button("取消", role: .cancel) {
        draftPendingDeletion = nil
      }
    } message: { draft in
      Text("「\(draft.title.nilIfEmpty ?? "未命名文章")」将保留在回收站中，不会立即删除本地仓库文件。")
    }
    .alert(
      generalFolderRenameSource == nil
        ? String(localized: "新建仅本地草稿文件夹")
        : String(localized: "重命名仅本地草稿文件夹"),
      isPresented: $isGeneralFolderNamePresented
    ) {
      TextField("文件夹名称", text: $generalFolderNameInput)
        .accessibilityLabel("文件夹名称")
      Button("取消", role: .cancel) {
        generalFolderRenameSource = nil
      }
      Button("保存") {
        commitGeneralFolderName()
      }
      .disabled(ArticleDraft.validGeneralDraftFolderName(generalFolderNameInput) == nil)
    } message: {
      Text("文件夹只整理仅本地草稿，不会更改站点仓库中的文章路径。")
    }
    .sheet(item: $draftOwnershipTransferPlan) { plan in
      DraftOwnershipTransferConfirmationView(plan: plan) { confirmedPlan in
        applyDraftOwnershipTransfer(confirmedPlan)
      }
    }
    .sheet(isPresented: $isMetadataBatchMaintenancePresented) {
      MetadataBatchMaintenancePanel(store: store, initialDraftIDs: selectedDraftIDs)
    }
    .sheet(isPresented: $isAIBatchMaintenancePresented) {
      AIBatchMaintenancePanel(store: store, initialDraftIDs: selectedDraftIDs)
    }
    .sheet(isPresented: $isTemplatePickerPresented) {
      WritingDraftTemplatePicker(store: store) { template, asGeneralDraft, title in
        guard
          let draftID = store.createDraft(
            from: template, asGeneralDraft: asGeneralDraft, title: title)
        else {
          return false
        }
        onFocusDraft(draftID, .writing)
        return true
      }
    }
  }

  private func refreshBrowserHandoff() {
    let item = store.makeBrowserWorkbenchSession().writingHandoff()
    browserHandoff = item?.fromBrowser == true ? item : nil
  }

  @ViewBuilder
  var browserHandoffEntry: some View {
    if let item = browserHandoff, let draft = store.draft(for: item.draftID),
      !store.privateContentDisplay(for: draft).isMasked
    {
      Button {
        guard store.makeBrowserWorkbenchSession().writingHandoff() == item else {
          refreshBrowserHandoff()
          sidebarStatusMessage = String(localized: "文章或续写位置已更新，请重新查看。")
          return
        }
        onFocusDraft(item.draftID, .writing)
        store.requestEditorFocus(draftID: item.draftID, field: "handoff", query: item.version)
        if let request = store.editorFocusRequest {
          workspaceWindowSession?.registerEditorFocusRequest(request.id)
        }
      } label: {
        Label {
          VStack(alignment: .leading) {
            Text("继续浏览器写作").font(.workbenchSupporting.weight(.medium))
            Text(
              verbatim:
                "\(item.deviceName) · \(item.savedAt.formatted(.relative(presentation: .named)))"
            )
            .font(.workbenchMetadata).lineLimit(1)
            Text(store.privateContentDisplay(for: draft).title).lineLimit(1)
          }
        } icon: {
          Image(systemName: "laptopcomputer.and.iphone")
        }
      }
      .help(
        [store.privateContentDisplay(for: draft).title, item.deviceName, item.savedAt.formatted()]
          .filter { !$0.isEmpty }.joined(separator: " · ")
      )
      .accessibilityIdentifier("writing-resume-browser")
      Divider()
    }
  }

  private func applyWindowListState() {
    searchText = writingListState.searchText
    filter = writingListState.filter
    displayModeRawValue = writingListState.displayMode.rawValue
    sortOrderRawValue = writingListState.sortOrder.rawValue
    folderExpansionState = writingListState.makeFolderExpansionState()
    if writingListState.hasPersistedFolderExpansion {
      // The cache's first-projection policy would otherwise replace restored
      // choices with defaults before it has a chance to reconcile old IDs.
      folderExpansionSiteID =
        store.draftListContentScope == .general
        ? DraftFolderProjection.generalLibraryID : store.activeProfile.id
      folderExpansionContentScope = store.draftListContentScope
      synchronizeFolderExpansionState()
    }
  }

}

/// Only the presented calendar observes the broad store. Privacy changes or
/// newly protected article IDs replace the snapshot immediately.
struct WritingCalendarHost: View {
  @ObservedObject var store: WorkbenchStore
  let profile: SiteProfile
  let scope: ArticleDraftScope
  let onOpenDraft: (UUID) -> Void

  private var maskedIDs: Set<UUID> {
    Set(store.drafts.filter { store.privateContentDisplay(for: $0).isMasked }.map(\.id))
  }

  var body: some View {
    calendarView.id(maskedIDs)
  }

  /// Keep the snapshot and open actions accessible to window-free behavior tests.
  var calendarView: WritingCalendarView {
    let progress = EditorialPlanning.progress(
      store.drafts.filter {
        $0.scope == scope && !store.privateContentDisplay(for: $0).isMasked
      })
    return WritingCalendarView(
      weeklyAdded: progress.added, writingStreak: progress.streak,
      weekGoal: store.writingPreferences[profile.id].weekly,
      saveGoal: { goal in
        var prefs = store.writingPreferences[profile.id]
        prefs.weekly = goal
        return store.saveWritingPreferences(prefs, for: profile.id)
      },
      scopeTitle: scope.isGeneral ? String(localized: "仅本地草稿") : profile.name,
      loadMonth: { month, start, end, timeZone in
        await loadMonth(month, start: start, end: end, timeZone: timeZone)
      },
      onOpenDraft: { id in
        guard let draft = store.draft(for: id), !store.privateContentDisplay(for: draft).isMasked
        else { return }
        onOpenDraft(id)
      }
    )
  }

  private func loadMonth(
    _ month: Date, start: Date, end: Date, timeZone: TimeZone
  ) async -> WritingCalendarMonth {
    let drafts = store.drafts
    let maskedIDs = maskedIDs
    let profile = profile
    let scope = scope
    let task = Task.detached(priority: .userInitiated) {
      WritingCalendarService().report(
        month: month, drafts: drafts, profile: profile, scope: scope, rangeStart: start,
        rangeEnd: end,
        maskedDraftIDs: maskedIDs, timeZone: timeZone)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

private struct WritingSitePagesSheet: View {
  let profile: SiteProfile
  let root: URL
  @StateObject private var preview: ExternalBrowserPreviewCoordinator

  init(store: WorkbenchStore, profile: SiteProfile, root: URL) {
    self.profile = profile
    self.root = root
    _preview = StateObject(wrappedValue: ExternalBrowserPreviewCoordinator(store: store))
  }

  var body: some View {
    let configuration =
      JinfangSiteRepository.matches(rootURL: root)
      ? SitePageServiceConfiguration.jinfangDefault
      : SitePageServiceConfiguration(profile: profile)
    JinfangSitePagesView(repositoryRoot: root, configuration: configuration) { page in
      preview.openSitePage(page, profileID: profile.id, root: root)
    }
    .overlay(alignment: .bottomLeading) {
      if preview.isBusy {
        ProgressView("正在等待预览页面就绪…")
          .controlSize(.small)
          .padding()
          .allowsHitTesting(false)
      }
    }
    .externalBrowserPreviewPresentation(coordinator: preview)
    .onDisappear { preview.cancelPendingOpen() }
  }
}

extension WritingDraftColumn {
  @ViewBuilder
  var headlessInboxBanner: some View {
    if !pendingHeadlessInboxEntries.isEmpty || sidebarStatusMessage != nil {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        if !pendingHeadlessInboxEntries.isEmpty {
          HStack(spacing: WorkbenchSpacing.tight) {
            Image(systemName: "tray.and.arrow.down")
              .font(.system(size: WorkbenchIconSize.inline))
              .foregroundStyle(.workbenchSecondary)
            Text(
              String(
                format: String(localized: "外部代理暂存了 %lld 项内容"),
                Int64(pendingHeadlessInboxEntries.count)
              )
            )
            .font(.workbenchMetadata.weight(.medium))
            Spacer(minLength: 4)
            Button {
              importPendingHeadlessInbox()
            } label: {
              Text(isImportingHeadlessInbox ? String(localized: "导入中…") : String(localized: "一键导入"))
                .font(.workbenchMetadata)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isImportingHeadlessInbox)
            .accessibilityIdentifier("writing-headless-inbox-import")
          }
        }
        if let sidebarStatusMessage {
          HStack(spacing: WorkbenchSpacing.tight) {
            Text(sidebarStatusMessage)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
            Spacer(minLength: 4)
            Button(String(localized: "关闭")) {
              self.sidebarStatusMessage = nil
            }
            .buttonStyle(.borderless)
            .font(.workbenchMetadata)
          }
        }
      }
      .padding(.horizontal, WorkspaceSidebarMetrics.horizontalPadding)
      .padding(.vertical, WorkbenchSpacing.tight)
      .background(WorkbenchBackgroundStyle.control)
      .accessibilityIdentifier("writing-headless-inbox-banner")
      Divider()
    }
  }

  func refreshHeadlessInboxEntries() {
    pendingHeadlessInboxEntries = store.pendingHeadlessInboxEntries()
  }

  private func importPendingHeadlessInbox() {
    guard !isImportingHeadlessInbox else { return }
    isImportingHeadlessInbox = true
    sidebarStatusMessage = nil
    Task { @MainActor in
      let summary = await store.importAllPendingHeadlessInboxEntries { url, title, tags in
        let metadata = SharedInboxMetadata(title: title, tags: tags)
        _ = try await ExternalKnowledgeImportCoordinator.shared.importWebURL(
          url,
          preferredTitle: title,
          metadata: metadata
        )
      }
      isImportingHeadlessInbox = false
      refreshHeadlessInboxEntries()
      if let firstDraftID = summary.importedDraftIDs.first {
        onFocusDraft(firstDraftID, .writing)
      }
      if summary.failedCount > 0 {
        sidebarStatusMessage = String(
          format: String(localized: "已导入 %@ 项，%@ 项导入失败并保留在暂存区。"),
          summary.totalImported.formatted(),
          summary.failedCount.formatted()
        )
      } else if summary.totalImported > 0 {
        sidebarStatusMessage = String(
          format: String(localized: "已导入 %lld 项外部暂存内容。"),
          Int64(summary.totalImported)
        )
      }
    }
  }
}
