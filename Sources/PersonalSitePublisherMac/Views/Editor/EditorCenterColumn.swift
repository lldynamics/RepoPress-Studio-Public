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
  @GestureState private var comparisonTranslation: CGFloat = 0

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

      if !tabsState.isShowingWritingHome, let primaryID = effectivePrimaryDraftID,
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
      let contentWidth = max(1, geometry.size.width - WorkbenchSpacing.control)
      let resize = WorkbenchPaneResize.split(
        contentWidth: contentWidth, fraction: tabsState.splitFraction, trailing: false,
        paneWidth: WritingDualEditorLayoutPolicy.primaryWidth
      )
      let primaryWidth = resize.width(translation: comparisonTranslation)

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
            WorkbenchPaneDivider(
              resize: resize, translation: $comparisonTranslation, step: contentWidth * 0.05
            ) { tabsState.splitFraction = Double($0 / contentWidth) }
            .accessibilityLabel(String(localized: "调整双文档对照宽度"))
            .accessibilityValue(
              Text(primaryWidth / contentWidth, format: .percent.precision(.fractionLength(0)))
            )
            .accessibilityIdentifier("writing-dual-editor-divider")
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

  private var tabDisplayItems: [WritingTabDisplayItem] {
    let activeID = tabsState.activeDraftID ?? selectedDraftID
    let primaryID = effectivePrimaryDraftID
    let secondaryID = effectiveSecondaryDraftID
    return tabsState.tabs.compactMap { tab in
      guard let draft = store.draft(for: tab.draftID) else { return nil }
      return WritingTabDisplayItem(
        id: tab.draftID,
        title: displayTitle(for: draft),
        isPinned: tab.isPinned,
        isPreview: tab.isPreview,
        isPrimaryPane: tab.draftID == primaryID,
        isSecondaryPane: tab.draftID == secondaryID,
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

    let profileID = store.activeProfileID
    let siteDrafts = store.drafts.lazy.filter { $0.belongs(toSiteProfileID: profileID) }
    for draft in siteDrafts.prefix(12) where seen.insert(draft.id).inserted {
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
    let validIDs = tabsState.validReferencedIDs(including: [selectedDraftID]) {
      store.draft(for: $0) != nil
    }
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

  private var emptyWritingState: some View {
    let isLocal = store.draftListContentScope == .general
    let siteID = store.activeProfileID
    return WritingHomeWorkspace(
      persistence: store.persistenceStatus, publishing: store.publishing,
      maintenance: store.siteMaintenance, store: store, activeID: tabsState.activeDraftID,
      resume: {
        guard let id = tabsState.activeDraftID,
          store.writingHomeDrafts().contains(where: { $0.draft.id == id })
        else { return }
        tabsState.isShowingWritingHome = false
      },
      open: { id in
        guard let draft = store.draft(for: id),
          store.draftListContentScope == (isLocal ? .general : .currentSite),
          isLocal || store.activeProfileID == siteID,
          draft.scope == (isLocal ? .general : .site(siteID)),
          draft.softwareGuideID == nil, store.allowsLocalSearchHistory(for: id)
        else { return }
        tabsState.selectDraft(id)
        syncWindowSelection()
      },
      create: createDraftInCurrentScope,
      importSite: {
        if let windowSession {
          windowSession.selectSection(.sync) { store.selectSection($0) }
        } else {
          store.selectSection(.sync)
        }
      })
  }
}
