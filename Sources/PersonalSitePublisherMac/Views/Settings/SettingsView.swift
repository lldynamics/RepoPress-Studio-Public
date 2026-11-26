import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct SettingsView: View {
  @WorkspaceModuleVisibilityStorage private var moduleVisibility
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let store: WorkbenchStore
  @ObservedObject private var settingsState: WorkbenchSettingsFeatureFacade
  @ObservedObject private var persistenceStatus: WorkbenchPersistenceFeatureFacade
  let rssStore: RSSReaderStore?
  @ObservedObject var launchCoordinator: WorkbenchLaunchCoordinator
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("autoRunPreflight") private var autoRunPreflight = true
  @AppStorage("scanRepositoryOnLaunch") private var scanRepositoryOnLaunch = false
  // One-shot requests can arrive before the native Settings scene exists.
  // Every value is consumed and cleared independently of tab restoration.
  @AppStorage(SettingsNavigation.requestedTabStorageKey)
  private var requestedSettingsTabID = ""
  @AppStorage(SettingsNavigation.lastViewedTabStorageKey)
  private var lastViewedSettingsTabID = ""
  @State private var navigationSession: SettingsNavigationSession
  @State private var pendingSiteKind: SiteKindChangeConfirmation?
  @State private var searchSession = SettingsSearchSession()
  @State private var isSearchFocused = false
  @State private var subsectionAnchorFrames: [SettingsSubsection: CGRect] = [:]
  @State private var controlAnchorFrames: [SettingsControl: CGRect] = [:]
  @State private var detailScrollObservation = 0
  @State private var detailScrollIsAtBottom = false
  @ScaledMetric(relativeTo: .body)
  private var scaledSidebarWidth = WorkbenchSettingsMetrics.sidebarWidth

  init(
    store: WorkbenchStore,
    rssStore: RSSReaderStore? = nil,
    launchCoordinator: WorkbenchLaunchCoordinator, initialRoute: SettingsRoute? = nil
  ) {
    self.store = store
    _settingsState = ObservedObject(wrappedValue: store.settings)
    _persistenceStatus = ObservedObject(wrappedValue: store.persistenceStatus)
    self.rssStore = rssStore
    self.launchCoordinator = launchCoordinator
    _navigationSession = State(
      initialValue: SettingsNavigationSession(
        selectedRoute: initialRoute ?? Self.initialSettingsRoute()
      )
    )
  }

  var body: some View {
    let _ = settingsState
    GeometryReader { geometry in
      let presentation = SettingsWorkspaceLayout.presentation(
        width: geometry.size.width,
        height: geometry.size.height,
        scaledSidebarWidth: scaledSidebarWidth
      )

      VStack(spacing: 0) {
        settingsColumns(presentation: presentation)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .navigationTitle("设置")
    .onAppear {
      applyRequestedSettingsTab(requestedSettingsTabID)
      lastViewedSettingsTabID = selectedSettingsTab.id
      store.setAutomaticallyRefreshPreflightOnEdit(autoRunPreflight)
      requestDetailScroll(to: selectedSubsection)
    }
    .onChange(of: requestedSettingsTabID) { _, requestedTabID in
      applyRequestedSettingsTab(requestedTabID)
    }
    .onChange(of: navigationSession.selectedRoute) { _, route in
      lastViewedSettingsTabID = route.tab.id
    }
    .onChange(of: matchingSearchItems.map(\.id)) { _, _ in
      searchSession.reconcileResults(matchingSearchItems)
    }
    .onChange(of: moduleVisibility, initial: true) { _, visibility in
      let route = visibility.resolvedSettingsRoute(navigationSession.selectedRoute)
      if route != navigationSession.selectedRoute {
        apply(navigationSession.selectSidebarRoute(route))
      }
      if let rssStore {
        launchCoordinator.startBackgroundRefreshIfNeeded(for: rssStore)
      }
    }
    .onChange(of: autoRunPreflight) { _, newValue in
      store.setAutomaticallyRefreshPreflightOnEdit(newValue)
    }
    .onChange(of: store.activeProfile) {
      pendingSiteKind = nil
    }
    .task(id: searchSession.presentedHighlightID) {
      guard let highlightID = searchSession.presentedHighlightID else { return }
      do {
        try await Task.sleep(for: .seconds(3))
        searchSession.dismissHighlight(id: highlightID)
      } catch {
        // A newer search result or navigation cancels the old cue.
      }
    }
    .sheet(item: $pendingSiteKind) { confirmation in
      SiteKindChangeConfirmationView(
        confirmation: confirmation,
        cancelAction: { pendingSiteKind = nil },
        confirmAction: {
          store.applySiteKindDefaults(confirmation.siteKind, expectedTarget: confirmation.target)
          pendingSiteKind = nil
        }
      )
    }
  }

  private func settingsColumns(
    presentation: SettingsWorkspaceLayout.Presentation
  ) -> some View {
    HStack(spacing: 0) {
      settingsSidebar(presentation: presentation)
      Divider()

      VStack(spacing: 0) {
        SettingsDetailHeader(
          tab: selectedSettingsTab,
          subsection: selectedSubsection,
          minimumHeight: presentation.pageHeaderHeight
        ) {
          if selectedSettingsTab.showsSiteSwitcher {
            profileBar
          }
        }

        Divider()

        settingsPageContent
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        SettingsSaveStatusBarOverlay(
          isPresented: shouldShowSaveStatusBar,
          hasUnsavedChanges: persistenceStatus.hasUnsavedChanges,
          lastSaveError: persistenceStatus.lastSaveError,
          isRecoveryWriteProtected: persistenceStatus.isRecoveryWriteProtected,
          recoveryMessage: persistenceStatus.recoveryMessage,
          retry: {
            Task { await store.retryPendingProjectFileWrites() }
          }
        )
        ProjectFileSaveRecoveryBanner(
          summary: persistenceStatus.siteDraftFileSaveFailureSummary,
          isRetrying: persistenceStatus.isRetryingProjectFileWrites,
          recover: { ProjectFileSaveRecoveryPanel.present(for: store) }
        )
      }
      .background(Color(nsColor: .windowBackgroundColor))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings-content")
    }
  }

  private var matchingSearchItems: [SettingsSearchItem] {
    SettingsSearchIndex.search(query: searchSession.query)
      .filter { moduleVisibility.allowsSettingsTab($0.tab) }
  }

  private var shouldShowSaveStatusBar: Bool {
    persistenceStatus.hasUnsavedChanges
      || persistenceStatus.lastSaveError != nil
      || persistenceStatus.isRecoveryWriteProtected
  }

  private func settingsSidebar(
    presentation: SettingsWorkspaceLayout.Presentation
  ) -> some View {
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: WorkbenchSpacing.card) {
        settingsSidebarSearchField(minimumHeight: presentation.searchFieldHeight)
      }
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.top, WorkbenchSpacing.content)
      .padding(.bottom, WorkbenchSpacing.card)

      if searchSession.canReturnToResults {
        Button {
          searchSession.showResults()
          isSearchFocused = true
        } label: {
          Label("返回搜索结果", systemImage: "arrow.uturn.backward")
            .font(.workbenchBody)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        .foregroundStyle(workbenchAccentColor)
        .padding(.horizontal, WorkbenchSpacing.content)
        .padding(.bottom, WorkbenchSpacing.card)
        .accessibilityIdentifier("settings-return-to-search-results")
      }

      Divider()
        .padding(.horizontal, WorkbenchSpacing.content)

      SettingsNavigationList(
        searchText: searchSession.sidebarQuery,
        searchItems: matchingSearchItems,
        groups: SettingsTaskGroup.allCases,
        selection: settingsRouteSelection,
        tabsNeedingAttention: tabsNeedingAttention,
        rowVerticalPadding: presentation.sidebarRowVerticalPadding,
        subsectionVerticalPadding: presentation.subsectionRowVerticalPadding,
        selectedSearchResultID: searchSession.selectedResultID,
        moveSearchSelection: { direction in
          searchSession.moveResultSelection(direction, in: matchingSearchItems)
        },
        openSearchSelection: openSelectedSettingsSearchResult,
        selectSearchItem: selectSettingsSearchItem
      )
    }
    .frame(width: presentation.primarySidebarWidth)
    .workbenchGlassContainer(material: .thinMaterial, drawsBorder: false)
  }

  private func settingsSidebarSearchField(minimumHeight: CGFloat) -> some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "magnifyingglass")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)

      SettingsSearchField(
        text: Binding(
          get: { searchSession.query },
          set: { searchSession.updateQuery($0) }
        ),
        isFocused: $isSearchFocused,
        moveSelection: { direction in
          if !searchSession.isShowingResults { searchSession.showResults() }
          return searchSession.moveResultSelection(direction, in: matchingSearchItems)
        },
        openSelection: openSelectedSettingsSearchResult
      )
      .frame(maxWidth: .infinity)

      if !searchSession.query.isEmpty {
        Button {
          searchSession.updateQuery("")
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.workbenchSecondary)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help("清除搜索")
        .accessibilityLabel("清除设置搜索")
        .accessibilityIdentifier("settings-clear-search")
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
          isSearchFocused ? workbenchAccentColor : Color.primary.opacity(0.10),
          lineWidth: 1
        )
    }
  }

  private func openSelectedSettingsSearchResult() {
    guard let item = searchSession.resultToOpen(in: matchingSearchItems) else { return }
    selectSettingsSearchItem(item)
  }

  private func selectSettingsSearchItem(_ item: SettingsSearchItem) {
    // A result row may outlive a query or module-visibility update by one render.
    guard searchSession.isShowingResults,
      matchingSearchItems.contains(where: { $0.id == item.id }),
      moduleVisibility.allowsSettingsTab(item.tab)
    else { return }
    let target = SettingsNavigationTarget.searchItem(item)
    selectSettingsDestination(
      target.destination,
      healthDestination: target.healthDestination,
      targetRoute: target.route
    )
    searchSession.open(item)
    if let highlight = searchSession.highlight {
      navigationSession.requestDetailScroll(
        to: highlight.subsection, control: highlight.control, id: highlight.id
      )
    }
    isSearchFocused = false
  }

  private var profileBar: some View {
    SettingsProfileBar(
      profiles: store.publishingProfiles,
      activeProfile: store.activeProfile,
      activeProfileIDBinding: activeProfileIDBinding,
      activeProfileBinding: activeProfileBinding,
      createProfile: {
        _ = store.createProfile()
      },
      duplicateActiveProfile: {
        _ = store.duplicateActiveProfile()
      },
      deletionImpact: {
        store.activeProfileDeletionImpact
      },
      deleteActiveProfile: { impact in
        store.deleteActiveProfile(expectedImpact: impact) != nil
      },
      openBackup: {
        openSettingsDestination(.data(.backup))
      },
      recentlyDeletedProfile: store.recentlyDeletedProfile,
      restoreRecentlyDeletedProfile: {
        _ = store.restoreRecentlyDeletedProfile()
      }
    )
  }

  private var settingsContext: SettingsContext {
    SettingsContext(
      store: store,
      rssStore: rssStore,
      launchCoordinator: launchCoordinator,
      activeProfileBinding: activeProfileBinding,
      autoRunPreflightBinding: autoRunPreflightBinding,
      scanRepositoryOnLaunch: $scanRepositoryOnLaunch,
      siteKindBinding: siteKindBinding,
      healthDestination: navigationSession.healthDestination,
      healthNavigationRequestID: navigationSession.healthNavigationRequestID,
      navigationDestination: navigationSession.navigationDestination,
      navigationRequestID: navigationSession.navigationRequestID,
      selectedSubsection: selectedSubsection,
      selectConfigurationHealthDestination: openConfigurationHealthDestination,
      selectSettingsDestination: openSettingsDestination
    )
  }

  private var selectedSettingsTab: SettingsTab {
    navigationSession.selectedRoute.tab
  }

  private var selectedSubsection: SettingsSubsection {
    navigationSession.selectedRoute.subsection
  }

  /// Each top-level page owns one native scroll container: its Form, or a
  /// ScrollView for site overview and data management.
  @ViewBuilder
  private var settingsPageContent: some View {
    let tab = selectedSettingsTab
    let pageID = navigationSession.detailPageID
    ScrollViewReader { proxy in
      selectedSettingsTab.makeContent(context: settingsContext)
        // Child pages render every subsection for their selected tab. Keep the
        // legacy environment value stable within that tab so a manual sidebar
        // sync cannot rebuild page content.
        .environment(
          \.settingsSubsection,
          SettingsSubsection.defaultSection(for: selectedSettingsTab)
        )
        .frame(maxWidth: selectedSettingsTab.contentMaxWidth, maxHeight: .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: SettingsSubsectionAnchor.coordinateSpaceName)
        .overlay {
          SettingsSearchHighlightOverlay(
            highlight: searchSession.presentedHighlight,
            anchorFrames: subsectionAnchorFrames,
            controlFrames: controlAnchorFrames
          )
        }
        .onPreferenceChange(SettingsSubsectionAnchorFramePreferenceKey.self) { frames in
          guard selectedSettingsTab == tab, navigationSession.detailPageID == pageID else { return }
          subsectionAnchorFrames = frames
          if let request = navigationSession.detailScrollRequest,
            navigationSession.needsDetailScroll
          {
            scroll(proxy, in: tab, pageID: pageID, to: request)
          } else {
            synchronizeVisibleSubsection()
          }
        }
        .onPreferenceChange(SettingsControlAnchorFramePreferenceKey.self) { frames in
          guard selectedSettingsTab == tab, navigationSession.detailPageID == pageID else { return }
          controlAnchorFrames = frames
          if let request = navigationSession.detailScrollRequest,
            navigationSession.needsDetailScroll
          {
            scroll(proxy, in: tab, pageID: pageID, to: request)
          }
        }
        .onChange(of: detailScrollObservation) { _, _ in
          synchronizeVisibleSubsection()
        }
        .onChange(of: navigationSession.detailScrollRequest) { _, request in
          guard let request else { return }
          scroll(proxy, in: tab, pageID: pageID, to: request)
        }
        .onAppear {
          if let detailScrollRequest = navigationSession.detailScrollRequest {
            scroll(proxy, in: tab, pageID: pageID, to: detailScrollRequest)
          }
        }
        .onSettingsDetailScroll { position in
          guard selectedSettingsTab == tab, navigationSession.detailPageID == pageID else { return }
          detailScrollIsAtBottom = position.isAtBottom
          detailScrollObservation &+= 1
        }
    }
    // The identity belongs to the top-level tab only. Subsection selection is
    // an in-page scroll request, never a replacement of the detail content.
    .id(selectedSettingsTab.id)
  }

  private var settingsRouteSelection: Binding<SettingsRoute> {
    Binding(
      get: { navigationSession.selectedRoute },
      set: { route in
        apply(navigationSession.selectSidebarRoute(moduleVisibility.resolvedSettingsRoute(route)))
      }
    )
  }

  private static func initialSettingsRoute() -> SettingsRoute {
    WorkspaceModuleVisibility.load(defaults: .standard).resolvedSettingsRoute(
      SettingsRoute.restored(
        lastViewedID: UserDefaults.standard.string(
          forKey: SettingsNavigation.lastViewedTabStorageKey
        )
      )
    )
  }

  private var activeProfileBinding: Binding<SiteProfile> {
    Binding(
      get: { store.activeProfile },
      set: { profile in
        store.updateActiveProfile(profile)
        store.scheduleAutosave()
      }
    )
  }

  private var activeProfileIDBinding: Binding<UUID> {
    Binding(
      get: { store.activeProfileID },
      set: { store.selectProfile($0) }
    )
  }

  private var autoRunPreflightBinding: Binding<Bool> {
    Binding(
      get: { store.automaticallyRefreshPreflightOnEdit },
      set: { value in
        autoRunPreflight = value
        store.setAutomaticallyRefreshPreflightOnEdit(value)
      }
    )
  }

  private var siteKindBinding: Binding<SiteKind> {
    Binding(
      get: { store.activeProfile.siteKind },
      set: { kind in
        guard kind != store.activeProfile.siteKind else { return }
        pendingSiteKind = SiteKindChangeConfirmation(profile: store.activeProfile, siteKind: kind)
      }
    )
  }

  private func openConfigurationHealthDestination(
    _ destination: SettingsConfigurationHealthDestination
  ) {
    selectSettingsDestination(
      Self.settingsDestination(for: destination),
      healthDestination: destination
    )
  }

  private func openSettingsDestination(_ destination: SettingsDestination) {
    selectSettingsDestination(destination, healthDestination: nil)
  }

  private func applyRequestedSettingsTab(_ requestedTabID: String) {
    guard !requestedTabID.isEmpty else {
      return
    }
    guard
      let target = SettingsNavigationTarget.requestedID(
        requestedTabID,
        shouldOpenAIKeyConnection: {
          let config = store.aiProviderConfig(for: store.activeProfile)
          return Self.shouldOpenAIKeyConnection(
            for: config,
            tokenAvailability: store.ai.tokenAvailability
          )
        }
      )
    else {
      requestedSettingsTabID = ""
      return
    }
    selectSettingsDestination(
      target.destination,
      healthDestination: target.healthDestination,
      targetRoute: target.route
    )
    requestedSettingsTabID = ""
  }

  private func selectSettingsDestination(
    _ destination: SettingsDestination,
    healthDestination: SettingsConfigurationHealthDestination?,
    targetRoute: SettingsRoute? = nil
  ) {
    guard moduleVisibility.allowsSettingsTab(destination.tab) else {
      apply(navigationSession.selectSidebarRoute(.subsection(.appearanceModules)))
      return
    }
    apply(
      navigationSession.selectDestination(
        destination,
        healthDestination: healthDestination,
        targetRoute: targetRoute
      )
    )
  }

  private func requestDetailScroll(to subsection: SettingsSubsection) {
    navigationSession.requestDetailScroll(to: subsection)
  }

  private func apply(_ selection: SettingsNavigationSession.RouteSelection) {
    if selection.dismissesSearchHighlight {
      searchSession.dismissHighlight()
    }
    if selection.clearsSubsectionAnchors {
      subsectionAnchorFrames = [:]
      controlAnchorFrames = [:]
      detailScrollIsAtBottom = false
    }
  }

  private func scroll(
    _ proxy: ScrollViewProxy,
    in tab: SettingsTab,
    pageID: UUID,
    to request: SettingsSubsectionScrollRequest
  ) {
    guard tab == selectedSettingsTab, navigationSession.detailPageID == pageID,
      request.subsection.tab == tab,
      subsectionAnchorFrames.keys.contains(where: { $0.tab == selectedSettingsTab }),
      navigationSession.needsDetailScroll
    else { return }
    let controlIsLaidOut =
      request.control.map {
        guard let frame = controlAnchorFrames[$0] else { return false }
        return frame.width > 0 && frame.height > 0
      } ?? false
    let revealsSubsectionOnly = request.control != nil && !controlIsLaidOut
    // Form may realize the row only after its containing subsection is
    // revealed. Wait for its preference rather than completing a missing ID.
    guard
      !revealsSubsectionOnly
        || navigationSession.revealedDetailSubsectionRequestID != request.id
    else { return }
    let scrollTargetID =
      controlIsLaidOut ? (request.control?.id ?? request.subsection.id) : request.subsection.id
    DispatchQueue.main.async {
      guard selectedSettingsTab == tab, navigationSession.detailPageID == pageID,
        navigationSession.beginDetailScroll(request)
      else { return }
      let performScroll = {
        proxy.scrollTo(scrollTargetID, anchor: .top)
      }
      let completeScroll = {
        // Let the final geometry/scroll notification publish before resuming
        // observation. A newer request or page invalidates this completion.
        DispatchQueue.main.async {
          guard selectedSettingsTab == tab, navigationSession.detailPageID == pageID,
            navigationSession.completeDetailScroll(
              request, revealedSubsectionOnly: revealsSubsectionOnly
            )
          else { return }
          if revealsSubsectionOnly {
            // The row preference may already have arrived during animation.
            scroll(proxy, in: tab, pageID: pageID, to: request)
          } else {
            searchSession.presentHighlight(id: request.id)
            synchronizeVisibleSubsection()
          }
        }
      }
      if reduceMotion {
        performScroll()
        completeScroll()
      } else {
        withAnimation(.easeInOut(duration: 0.2), completionCriteria: .removed) {
          performScroll()
        } completion: {
          completeScroll()
        }
      }
    }
  }

  private func synchronizeVisibleSubsection() {
    // Initial/deep-link scrolling waits for the page's first layout. The
    // destination itself may be outside a lazily realized Form viewport.
    // Observations from the old viewport must not replace that selection.
    guard
      searchSession.presentedHighlight == nil,
      navigationSession.detailScrollRequest?.id == navigationSession.appliedDetailScrollRequestID
    else { return }
    guard
      let visibleSubsection = SettingsSubsectionVisibilityPolicy.visibleSubsection(
        in: selectedSettingsTab,
        anchorFrames: subsectionAnchorFrames,
        isAtBottom: detailScrollIsAtBottom
      ),
      visibleSubsection != selectedSubsection
    else {
      return
    }

    // Do not call `selectRoute` here: this state change comes from native
    // scrolling and must never produce a compensating scrollTo feedback loop.
    _ = navigationSession.synchronizeManuallyScrolledSubsection(visibleSubsection)
  }
}
