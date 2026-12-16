import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct EditorCenterColumn: View {
  @Environment(\.workspaceWindowSession) private var windowSession
  let store: WorkbenchStore
  let selectedSection: WorkspaceSection
  let selectedDraftID: UUID?
  @Binding var selectedHealthIssue: ContentHealthIssueSelection?
  let healthInspectorActions: ContentHealthInspectorActions
  @Binding var contentHealthFilter: ContentHealthContextFilter
  @Binding var imageWorkbenchContextStage: ImageWorkbenchContextStage
  let imageBrowserSession: RepositoryImageBrowserSession
  @Binding var repositoryContextStage: RepositoryContextStage
  @Binding var repositoryChangedFileSelection: RepositoryChangedFileSelection?
  let contentHealthSidebarProjection: ContentHealthSidebarProjection
  let rssStore: RSSReaderStore
  let rssPresentation: RSSReaderPresentationState
  @Binding var knowledgeInspectorPresentation: KnowledgeLibraryInspectorPresentationState
  @StateObject private var fallbackTabsState = WorkspaceWritingTabsState()

  init(
    store: WorkbenchStore,
    selectedSection: WorkspaceSection,
    selectedDraftID: UUID?,
    contentHealthFilter: Binding<ContentHealthContextFilter>,
    selectedHealthIssue: Binding<ContentHealthIssueSelection?>,
    healthInspectorActions: ContentHealthInspectorActions,
    imageWorkbenchContextStage: Binding<ImageWorkbenchContextStage>,
    imageBrowserSession: RepositoryImageBrowserSession,
    repositoryContextStage: Binding<RepositoryContextStage>,
    repositoryChangedFileSelection: Binding<RepositoryChangedFileSelection?>,
    contentHealthSidebarProjection: ContentHealthSidebarProjection,
    rssStore: RSSReaderStore,
    rssPresentation: RSSReaderPresentationState,
    knowledgeInspectorPresentation: Binding<KnowledgeLibraryInspectorPresentationState>
  ) {
    self.store = store
    self.selectedSection = selectedSection
    self.selectedDraftID = selectedDraftID
    _contentHealthFilter = contentHealthFilter
    _selectedHealthIssue = selectedHealthIssue
    self.healthInspectorActions = healthInspectorActions
    _imageWorkbenchContextStage = imageWorkbenchContextStage
    self.imageBrowserSession = imageBrowserSession
    _repositoryContextStage = repositoryContextStage
    _repositoryChangedFileSelection = repositoryChangedFileSelection
    self.contentHealthSidebarProjection = contentHealthSidebarProjection
    self.rssStore = rssStore
    self.rssPresentation = rssPresentation
    _knowledgeInspectorPresentation = knowledgeInspectorPresentation
  }

  var body: some View {
    centerSurfaceView(activeSurface)
      .id(activeSurface)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var activeSurface: WorkspaceCenterSurface {
    selectedSection.centerSurface
  }

  @ViewBuilder
  private func centerSurfaceView(_ surface: WorkspaceCenterSurface) -> some View {
    switch surface {
    case .knowledgeLibrary:
      KnowledgeLibraryDetailView(
        knowledge: store.knowledge,
        inspectorPresentation: $knowledgeInspectorPresentation,
        onConvertNoteToDraft: { document, text in
          let draft = store.createDraftWithContent(
            title: document.title,
            summary: document.summary,
            bodyMarkdown: text,
            tags: document.tags,
            asGeneralDraft: true,
            selectCreatedDraft: true
          )
          _ = store.focusDraft(draft.id, section: .writing)
          store.setPublishActionMessage(
            String(format: String(localized: "已将笔记“%@”转为文章草稿。"), document.title),
            status: .success
          )
        }
      )
      .background(KnowledgeStatusAnnouncementObserver(knowledge: store.knowledge))
    case .rssReader:
      RSSReaderView(
        store: rssStore,
        workbenchStore: store,
        presentation: rssPresentation
      )
    case .repository:
      RepositoryWorkspaceView(
        store: store,
        stage: $repositoryContextStage,
        changedFileSelection: $repositoryChangedFileSelection
      )
    case .images:
      ImageWorkbenchView(
        store: store, stage: $imageWorkbenchContextStage, session: imageBrowserSession,
        preferredDraftID: selectedDraftID
      )
    case .contentHealth:
      ContentHealthDetailView(
        store: store,
        filter: $contentHealthFilter,
        sidebarProjection: contentHealthSidebarProjection,
        selectedIssue: $selectedHealthIssue,
        inspectorActions: healthInspectorActions
      )
    case .editor:
      WritingMultiDocumentWorkspaceView(
        store: store,
        selectedDraftID: selectedDraftID,
        windowSession: windowSession,
        tabsState: windowSession?.writingTabsState ?? fallbackTabsState
      )
    }
  }
}

private struct KnowledgeStatusAnnouncementObserver: View {
  @ObservedObject var knowledge: KnowledgeStore
  var body: some View {
    EmptyView().onChange(of: knowledge.statusMessage) { _, message in
      guard let message else { return }
      EditorAccessibilityAnnouncementCenter.announce(message)
    }
  }
}

struct WritingMultiDocumentWorkspaceView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @Environment(\.workspaceWritingFocus) private var windowFocus
  @AppStorage("workspace.markdownCompactHeader") private var isCompactHeaderEnabled = false
  let store: WorkbenchStore
  let selectedDraftID: UUID?
  let windowSession: WorkspaceWindowSession?
  @ObservedObject var tabsState: WorkspaceWritingTabsState
  private let draftList: DraftListStore
  @State private var scrollRelay = DualEditorScrollRelay()
  @State private var dragStartFraction: Double?

  init(
    store: WorkbenchStore,
    selectedDraftID: UUID?,
    windowSession: WorkspaceWindowSession?,
    tabsState: WorkspaceWritingTabsState
  ) {
    self.store = store
    self.selectedDraftID = selectedDraftID
    self.windowSession = windowSession
    _tabsState = ObservedObject(wrappedValue: tabsState)
    draftList = store.draftList
  }

  private var effectivePrimaryDraftID: UUID? {
    tabsState.primaryDraftID ?? selectedDraftID
  }

  private var effectiveSecondaryDraftID: UUID? {
    guard let secondary = tabsState.secondaryDraftID,
      secondary != effectivePrimaryDraftID,
      store.draft(for: secondary) != nil
    else { return nil }
    return secondary
  }

  var body: some View {
    let _ = draftList.presentationRevision
    let items = tabDisplayItems
    let focused = windowFocus?.wrappedValue == true
    let inline = WritingTabPlacement.usesInlineControls(
      items: items, isSplit: effectiveSecondaryDraftID != nil, compactHeader: isCompactHeaderEnabled
    )
    let tabs = WritingWorkspaceTabBarView(
      items: items,
      comparisonCandidates: comparisonCandidates,
      isSplitActive: effectiveSecondaryDraftID != nil,
      isDualScrollSyncEnabled: $tabsState.isDualScrollSyncEnabled,
      isCompactHeaderEnabled: $isCompactHeaderEnabled,
      onSelectTab: { draftID in
        tabsState.activateTab(draftID)
        syncWindowSelection()
      },
      onTogglePin: { tabsState.togglePin($0) },
      onCloseTab: { draftID in
        tabsState.closeTab(draftID)
        syncWindowSelection()
      },
      onCloseUnpinned: {
        tabsState.closeUnpinnedTabs()
        syncWindowSelection()
      },
      onCloseOthers: { draftID in
        tabsState.closeOtherTabs(keeping: draftID)
        syncWindowSelection()
      },
      onOpenInSplit: { draftID in
        tabsState.openInSecondaryPane(draftID)
        syncWindowSelection()
      },
      onSwapSplitPanes: {
        tabsState.swapPanes()
        syncWindowSelection()
      },
      onCloseSplit: {
        tabsState.closeSecondaryPane()
        syncWindowSelection()
      },
      onCreateNewDraft: createDraftInCurrentScope, inline: inline
    )
    VStack(spacing: 0) {
      if !focused && !inline && (!items.isEmpty || effectiveSecondaryDraftID != nil) {
        tabs
        Divider()
      }

      if let primaryID = effectivePrimaryDraftID,
        let primaryFallback = store.draft(for: primaryID)
      {
        dualOrSingleEditorContent(primaryID: primaryID, primaryFallback: primaryFallback)
          .environment(\.writingTabAccessory, inline && !focused ? tabs : nil)
      } else {
        emptyWritingState
      }
    }
    .onAppear {
      synchronizeTabsWithStore()
    }
    .onChange(of: selectedDraftID) { _, nextDraftID in
      guard tabsState.activeDraftID != nextDraftID else { return }
      tabsState.selectDraft(nextDraftID)
    }
    .onChange(of: draftList.presentationRevision) { _, _ in
      synchronizeTabsWithStore()
    }
  }

  private func dualOrSingleEditorContent(
    primaryID: UUID,
    primaryFallback: ArticleDraft
  ) -> some View {
    let secondaryID = effectiveSecondaryDraftID
    let secondaryFallback = secondaryID.flatMap { store.draft(for: $0) }
    let isSplit = secondaryID != nil && secondaryFallback != nil

    return GeometryReader { geometry in
      let sideBySide = WritingDualEditorLayoutPolicy.usesSideBySide(
        availableWidth: geometry.size.width
      )
      let primaryWidth = WritingDualEditorLayoutPolicy.primaryWidth(
        availableWidth: geometry.size.width,
        fraction: tabsState.splitFraction
      )

      VStack(spacing: 0) {
        HStack(spacing: 0) {
          editorPaneContainer(
            draftID: primaryID,
            fallbackDraft: primaryFallback,
            pane: .primary,
            isSplit: isSplit
          )
          .frame(
            width: isSplit && sideBySide ? primaryWidth : nil
          )
          .frame(maxWidth: isSplit && sideBySide ? nil : .infinity, maxHeight: .infinity)

          if isSplit, sideBySide, let secondaryID, let secondaryFallback {
            dualEditorDivider(availableWidth: geometry.size.width)
            editorPaneContainer(
              draftID: secondaryID,
              fallbackDraft: secondaryFallback,
              pane: .comparison,
              isSplit: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if isSplit, !sideBySide, let secondaryID, let secondaryFallback {
          Divider()
          editorPaneContainer(
            draftID: secondaryID,
            fallbackDraft: secondaryFallback,
            pane: .comparison,
            isSplit: true
          )
          .frame(maxWidth: .infinity)
          .frame(height: max(220, geometry.size.height * 0.48))
        }
      }
    }
  }

  private func editorPaneContainer(
    draftID: UUID,
    fallbackDraft: ArticleDraft,
    pane: WritingEditorPane,
    isSplit: Bool
  ) -> some View {
    let isPaneActive = !isSplit || tabsState.activePane == pane
    let draftBinding = Binding<ArticleDraft>(
      get: { store.draft(for: draftID) ?? fallbackDraft },
      set: {
        tabsState.promotePreviewTabIfNeeded($0.id)
        store.updateDraftMetadataFromEditor($0)
      }
    )

    return VStack(spacing: 0) {
      if isSplit {
        Rectangle()
          .fill(isPaneActive ? workbenchAccentColor : Color(nsColor: .separatorColor).opacity(0.25))
          .frame(height: 2)
          .accessibilityHidden(true)
      }

      MacMarkdownComposerView(
        draft: draftBinding,
        store: store,
        isActiveEditorPane: isPaneActive,
        onActivateEditorPane: {
          guard tabsState.activePane != pane else { return }
          tabsState.setActivePane(pane)
          syncWindowSelection()
        },
        onPeerScrollPositionChanged: { position in
          let primaryBody =
            effectivePrimaryDraftID.flatMap { store.draftBodyEditorBuffer(for: $0).bodyMarkdown }
            ?? draftBinding.wrappedValue.bodyMarkdown
          let secondaryBody =
            effectiveSecondaryDraftID.flatMap { store.draftBodyEditorBuffer(for: $0).bodyMarkdown }
            ?? draftBinding.wrappedValue.bodyMarkdown
          if pane == .primary {
            scrollRelay.handlePrimaryScroll(
              position,
              primaryBody: primaryBody,
              secondaryBody: secondaryBody,
              isEnabled: tabsState.isDualScrollSyncEnabled
            )
          } else {
            scrollRelay.handleSecondaryScroll(
              position,
              primaryBody: primaryBody,
              secondaryBody: secondaryBody,
              isEnabled: tabsState.isDualScrollSyncEnabled
            )
          }
        },
        onCommandTargetReady: { target in
          if pane == .primary {
            scrollRelay.primaryCommandTarget = target
          } else {
            scrollRelay.secondaryCommandTarget = target
          }
        }
      )
      .simultaneousGesture(
        TapGesture().onEnded {
          guard isSplit, tabsState.activePane != pane else { return }
          tabsState.setActivePane(pane)
          syncWindowSelection()
        }
      )
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(
      pane == .primary ? "writing-primary-editor-pane" : "writing-secondary-editor-pane"
    )
  }

  private func dualEditorDivider(availableWidth: CGFloat) -> some View {
    ZStack {
      Rectangle()
        .fill(Color(nsColor: .separatorColor))
        .frame(width: 1)
      Color.clear
        .frame(width: WorkbenchSpacing.control)
        .contentShape(Rectangle())
    }
    .frame(width: WorkbenchSpacing.control)
    .frame(maxHeight: .infinity)
    .gesture(
      DragGesture(minimumDistance: 1)
        .onChanged { value in
          let base =
            dragStartFraction
            ?? WritingDualEditorLayoutPolicy.clampedFraction(tabsState.splitFraction)
          if dragStartFraction == nil {
            dragStartFraction = base
          }
          guard availableWidth > 1 else { return }
          let delta = Double(value.translation.width / availableWidth)
          tabsState.splitFraction = WritingDualEditorLayoutPolicy.clampedFraction(base + delta)
        }
        .onEnded { _ in
          dragStartFraction = nil
        }
    )
    .accessibilityElement()
    .accessibilityLabel(String(localized: "调整双文档对照宽度"))
    .accessibilityAdjustableAction { direction in
      let step = direction == .increment ? 0.05 : -0.05
      tabsState.splitFraction = WritingDualEditorLayoutPolicy.clampedFraction(
        tabsState.splitFraction + step
      )
    }
    .accessibilityIdentifier("writing-dual-editor-divider")
  }

  private var tabDisplayItems: [WritingTabDisplayItem] {
    let activeID = tabsState.activeDraftID ?? selectedDraftID
    return tabsState.tabs.compactMap { tab in
      guard let draft = store.draft(for: tab.draftID) else { return nil }
      return WritingTabDisplayItem(
        id: tab.draftID,
        title: displayTitle(for: draft),
        isPinned: tab.isPinned,
        isPreview: tab.isPreview,
        isPrimaryPane: tab.draftID == effectivePrimaryDraftID,
        isSecondaryPane: tab.draftID == effectiveSecondaryDraftID,
        isActive: tab.draftID == activeID
      )
    }
  }

  private var comparisonCandidates: [WritingSplitComparisonCandidate] {
    let primaryID = effectivePrimaryDraftID
    let primaryDraft = primaryID.flatMap { store.draft(for: $0) }
    let translationKey = primaryDraft?.translationKey?.trimmingCharacters(
      in: .whitespacesAndNewlines)
    var seen = Set<UUID>()
    if let primaryID { seen.insert(primaryID) }

    var candidates: [WritingSplitComparisonCandidate] = []
    if let primaryDraft, let translationKey, !translationKey.isEmpty {
      for peer in store.drafts
      where peer.id != primaryDraft.id
        && peer.siteProfileID == primaryDraft.siteProfileID
        && peer.translationKey?.trimmingCharacters(in: .whitespacesAndNewlines) == translationKey
        && seen.insert(peer.id).inserted
      {
        candidates.append(
          WritingSplitComparisonCandidate(
            id: peer.id,
            title: displayTitle(for: peer),
            isLinkedTranslation: true
          )
        )
      }
    }

    for tab in tabsState.tabs where seen.insert(tab.draftID).inserted {
      if let draft = store.draft(for: tab.draftID) {
        candidates.append(
          WritingSplitComparisonCandidate(
            id: draft.id,
            title: displayTitle(for: draft),
            isLinkedTranslation: false
          )
        )
      }
    }

    for draft in store.visibleDrafts.prefix(12) where seen.insert(draft.id).inserted {
      candidates.append(
        WritingSplitComparisonCandidate(
          id: draft.id,
          title: displayTitle(for: draft),
          isLinkedTranslation: false
        )
      )
    }
    return candidates
  }

  private func displayTitle(for draft: ArticleDraft) -> String {
    let display = store.privateContentDisplay(for: draft)
    let trimmed = display.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? String(localized: "未命名文章") : trimmed
  }

  private func synchronizeTabsWithStore() {
    let validIDs = Set(store.drafts.map(\.id))
    tabsState.reconcile(validDraftIDs: validIDs, fallbackDraftID: selectedDraftID)
    if tabsState.primaryDraftID == nil, let selectedDraftID, validIDs.contains(selectedDraftID) {
      tabsState.selectDraft(selectedDraftID)
    }
  }

  private func syncWindowSelection() {
    if let windowSession {
      windowSession.synchronizeActiveTabSelection { nextDraftID in
        _ = store.activateDraftSelectionContext(nextDraftID)
      }
    } else {
      store.selectDraft(tabsState.activeDraftID)
    }
  }

  private func createDraftInCurrentScope() {
    if store.draftListContentScope == .general {
      store.createGeneralDraft()
    } else {
      store.createDraft()
    }
    if let createdID = store.selectedDraftID {
      tabsState.selectDraft(createdID)
      syncWindowSelection()
    }
  }

  @ViewBuilder
  private var emptyWritingState: some View {
    let visibleDrafts = store.visibleDrafts
    let hasConfiguredRepository = !store.activeProfile.localRepositoryRootPath
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .isEmpty

    if let recentDraft = visibleDrafts.max(by: { $0.updatedAt < $1.updatedAt }) {
      let recentTitle = displayTitle(for: recentDraft)
      GuidedEmptyStateView(
        title: "当前未打开文章",
        message: "从左侧文章列表选择一篇，或直接继续最近编辑的文章。",
        systemImage: "doc.text",
        actions: [
          GuidedEmptyStateAction(
            id: "reopen-recent-draft",
            title: "继续编辑：\(recentTitle)",
            subtitle: "重新打开最近修改的文章",
            systemImage: "clock.arrow.circlepath",
            action: {
              tabsState.selectDraft(recentDraft.id)
              syncWindowSelection()
            }
          ),
          GuidedEmptyStateAction(
            id: "create-markdown-draft",
            title: store.draftListContentScope == .general
              ? "新建仅本地草稿"
              : "新建 Markdown 草稿",
            subtitle: "创建空白文章，立即开始写作",
            systemImage: "doc.badge.plus",
            action: createDraftInCurrentScope
          ),
        ]
      )
    } else if store.draftListContentScope == .general {
      GuidedEmptyStateView(
        title: "还没有仅本地草稿",
        message: "仅本地草稿不会直接发布到站点，适合存放跨站点灵感与通用底稿。",
        systemImage: "tray",
        actions: [
          GuidedEmptyStateAction(
            id: "create-general-draft",
            title: "新建仅本地草稿",
            subtitle: "创建跨站点本地文章草稿",
            systemImage: "doc.badge.plus",
            action: createDraftInCurrentScope
          )
        ]
      )
    } else {
      GuidedEmptyStateView(
        title: hasConfiguredRepository ? "当前站点还没有文章" : "创作你的首篇文章",
        message: hasConfiguredRepository
          ? "新建 Markdown 草稿，或前往发布与站点页扫描导入已有文章。"
          : "新建草稿，或从本地站点文件夹导入已有文章。",
        systemImage: "square.and.pencil",
        actions: [
          GuidedEmptyStateAction(
            id: "create-markdown-draft",
            title: "新建 Markdown 草稿",
            subtitle: "创建本地空白文章，开始文字与图文排版",
            systemImage: "doc.badge.plus",
            action: createDraftInCurrentScope
          ),
          GuidedEmptyStateAction(
            id: "select-local-site-repository",
            title: hasConfiguredRepository ? "前往站点页扫描导入" : "选择本地站点仓库",
            subtitle: hasConfiguredRepository
              ? "重新扫描本地仓库或导入已有 Markdown 文章"
              : "前往站点页选择本地文件夹，再导入已有文章",
            systemImage: "arrow.triangle.2.circlepath",
            action: {
              store.selectSection(.sync)
            }
          ),
        ]
      )
    }
  }
}
