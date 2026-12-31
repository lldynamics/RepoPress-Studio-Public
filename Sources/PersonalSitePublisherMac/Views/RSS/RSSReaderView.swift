import AppKit
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct RSSReaderView: View {
  @ObservedObject var store: RSSReaderStore
  let workbenchStore: WorkbenchStore
  @ObservedObject var presentation: RSSReaderPresentationState
  @Environment(\.openSettings) var openSettings
  @Environment(\.settingsWorkspaceCommandAction) var settingsWorkspaceCommandAction
  @EnvironmentObject var sceneCommandRouter: WorkspaceSceneCommandRouter
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
  @State var sceneCommandOwnerID = UUID()
  @State var excerptNoteArticle: RSSArticle?
  @State var highlightDraft: RSSHighlightDraft?
  @State var tagEditorArticle: RSSArticle?
  @State var allowRemoteImages = RSSReaderUserPreferences.defaultRemoteImagesEnabled
  @State var workflowMessage: String?
  @State var workflowIsBusy = false
  @State var isReaderCompact = false
  @State var selectedArticlePayload: RSSArticle?
  @State var selectedArticleLoadError: String?
  @State var selectedArticleIsLoading = false
  @State var selectedArticleReloadToken = 0
  @State var translationCache = RSSReaderRecentValues<
    RSSArticleTranslationCacheKey, RSSArticleTranslationResult
  >(capacity: 32)
  @State var translationIsRunning = false
  @State var translationError: String?
  @State var translationRequestID = UUID()
  @State var appleTranslationRequest: RSSAppleTranslationSessionRequest?
  @State var translationRouteTask: Task<Void, Never>?
  @State var aiSummaryErrorsByArticleID: [String: String] = [:]
  @State var generatingAISummaryArticleIDs: Set<String> = []
  @State var findBarToggleTrigger = 0
  @State var showsHighlightCompilation = false
  @State var readingProgressByArticle = RSSReadingProgressStore.load()
  @State var readingProgressOrder = RSSReadingProgressStore.loadOrder()
  @State var readingProgressRecency: [String: UInt64] = [:]
  @State var readingProgressSequence: UInt64 = 0
  @State var readingProgressSaveTask: Task<Void, Never>?
  @AppStorage(RSSReaderUserPreferences.automaticMarkReadAtEndEnabledKey)
  var automaticMarkReadAtEndEnabled =
    RSSReaderUserPreferences.defaultAutomaticMarkReadAtEndEnabled
  @AppStorage(ReaderTypographyConfiguration.fontSizeKey)
  private var readingFontSize = ReaderTypographyConfiguration.defaultFontSize
  @AppStorage(ReaderTypographyConfiguration.lineSpacingKey)
  private var readingLineSpacing = ReaderTypographyConfiguration.defaultLineSpacing
  @AppStorage(ReaderTypographyConfiguration.paragraphSpacingKey)
  private var readingParagraphSpacing = ReaderTypographyConfiguration.defaultParagraphSpacing
  @AppStorage(ReaderTypographyConfiguration.themeKey)
  private var readingThemeRawValue = RSSReadingTheme.system.rawValue
  @AppStorage(ReaderTypographyConfiguration.fontFamilyKey)
  private var readingFontFamilyRawValue = ReaderTypographyConfiguration.defaultFontFamily.rawValue
  @AppStorage(ReaderTypographyConfiguration.textAlignmentKey)
  private var readingTextAlignmentRawValue = ReaderTypographyConfiguration.defaultTextAlignment
    .rawValue
  @AppStorage(ReaderTypographyConfiguration.codeHighlightThemeKey)
  private var readingCodeHighlightThemeRawValue = ReaderTypographyConfiguration
    .defaultCodeHighlightTheme.rawValue
  @AppStorage("rssReaderTranslationTargetCode") var translationTargetCode =
    RSSArticleTranslationTarget.simplifiedChinese.languageCode
  @AppStorage("rssReaderTranslationCustomLanguage") var translationCustomLanguage = ""
  @AppStorage(RSSReaderUserPreferences.translationBackendKey)
  var translationBackendRawValue = RSSReaderUserPreferences.defaultTranslationBackend.rawValue
  @AppStorage(RSSReaderUserPreferences.automaticTranslationEnabledKey)
  var automaticTranslationEnabled = RSSReaderUserPreferences.defaultAutomaticTranslationEnabled
  @AppStorage(RSSReaderUserPreferences.remoteImagesEnabledKey)
  private var defaultRemoteImagesEnabled = RSSReaderUserPreferences.defaultRemoteImagesEnabled
  @AppStorage(RSSReaderUserPreferences.offlineCacheFullTextOnRefreshEnabledKey)
  private var offlineCacheFullTextOnRefreshEnabled =
    RSSReaderUserPreferences.defaultOfflineCacheFullTextOnRefreshEnabled
  @AppStorage(RSSReaderUserPreferences.automaticFullTextExtractionEnabledKey)
  var automaticFullTextExtractionEnabled =
    RSSReaderUserPreferences.defaultAutomaticFullTextExtractionEnabled

  var translationBackend: RSSArticleTranslationBackend {
    guard let backend = RSSArticleTranslationBackend(rawValue: translationBackendRawValue) else {
      return RSSReaderUserPreferences.defaultTranslationBackend
    }
    if backend == .apple, !RSSReaderUserPreferences.isAppleTranslationAvailable {
      return .ai
    }
    return backend
  }

  var translationBackendBinding: Binding<RSSArticleTranslationBackend> {
    Binding(
      get: { translationBackend },
      set: { translationBackendRawValue = $0.rawValue }
    )
  }

  var body: some View {
    readerAlerts
  }

  private var readerSurface: some View {
    ZStack(alignment: .bottomLeading) {
      readerSplitView
      RSSUndoToastOverlay(
        canUndoLastDeletion: store.canUndoLastDeletion,
        canUndoLastBatchRead: store.canUndoLastBatchRead,
        undoLastDeletion: store.undoLastDeletion,
        undoLastBatchRead: { _ = store.undoLastBatchRead() }
      )
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if let workflowMessage {
        RSSWorkflowFeedback(message: workflowMessage) {
          self.workflowMessage = nil
        }
        .padding(.horizontal, WorkbenchSpacing.card)
        .padding(.vertical, WorkbenchSpacing.control)
        .transition(
          accessibilityReduceMotion
            ? .identity : .move(edge: .top).combined(with: .opacity)
        )
      }
    }
    .onChange(of: workflowMessage) { _, message in
      guard let message else { return }
      EditorAccessibilityAnnouncementCenter.announce(message)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-reader-workspace")
    .background {
      RSSAppleTranslationSessionHost(
        request: appleTranslationRequest,
        onCompletion: applyAppleTranslationResult,
        onFailure: handleAppleTranslationFailure
      )
    }
  }

  private var readerLifecycle: some View {
    readerSurface
      .onChange(of: readerCommandActions?.sceneCommandPresentation, initial: true) { _, _ in
        sceneCommandRouter.registerRSSReader(
          readerCommandActions,
          owner: sceneCommandOwnerID
        )
      }
      .onAppear {
        presentation.synchronizeSelection(in: store)
        allowRemoteImages = defaultRemoteImagesEnabled
        store.isOfflineCacheFullTextEnabled = offlineCacheFullTextOnRefreshEnabled
      }
      .onDisappear {
        sceneCommandRouter.unregisterRSSReader(owner: sceneCommandOwnerID)
        persistReadingProgressAfterDisappear()
        invalidateTranslationRequest()
      }
      .onChange(of: offlineCacheFullTextOnRefreshEnabled) { _, isEnabled in
        store.isOfflineCacheFullTextEnabled = isEnabled
      }
      .onChange(of: automaticFullTextExtractionEnabled) { _, _ in
        guard let article = selectedArticle,
          effectiveAutomaticFullTextExtraction(for: article.feedID),
          presentation.isTruncatedCandidate(article)
        else { return }
        Task {
          await presentation.fetchFullText(for: article, store: store)
        }
      }
      .onChange(of: store.mutationRevision) { _, _ in
        // RSSReaderStore is shared across windows while presentation caches are
        // window-local. Reconcile an already-open article when another window
        // finishes persisting a newer full-text extraction; the presentation
        // method preserves this window's summary/full-text toggle.
        guard let article = selectedArticle else { return }
        _ = presentation.restoreCachedFullText(for: article, store: store)
        if effectiveAutomaticTranslation(for: article.feedID) {
          requestTranslation(for: article, backend: translationBackend, force: false)
        }
      }
      .onChange(of: allowRemoteImages) { _, isAllowed in
        guard isAllowed, let articleID = presentation.selectedArticleID else { return }
        triggerInlineMediaPrefetchIfAllowed(for: articleID, force: true)
      }
      .onChange(of: presentation.selectedArticleID) { _, newArticleID in
        selectedReaderText = ""
        // The article-level switch is intentionally transient. A new article
        // starts from the application default, while changes made in the
        // reader never write back to that default.
        allowRemoteImages = defaultRemoteImagesEnabled
        // A nil selection is an explicit return to the list. For an article to
        // article switch retain the old payload so its existing WebView can be
        // covered by the reader's loading overlay while the new payload loads.
        if newArticleID == nil {
          selectedArticlePayload = nil
        }
        selectedArticleLoadError = nil
        selectedArticleIsLoading = newArticleID != nil
        invalidateTranslationRequest()
      }
      .onChange(of: translationTargetCode) { _, _ in
        invalidateTranslationRequest()
        if let article = selectedArticle, effectiveAutomaticTranslation(for: article.feedID) {
          requestTranslation(for: article, backend: translationBackend, force: false)
        }
      }
      .onChange(of: translationBackendRawValue) { _, _ in
        invalidateTranslationRequest()
        if let article = selectedArticle, effectiveAutomaticTranslation(for: article.feedID) {
          requestTranslation(for: article, backend: translationBackend, force: false)
        }
      }
      .onChange(of: automaticTranslationEnabled) { _, isEnabled in
        guard let article = selectedArticle else {
          if !isEnabled { invalidateTranslationRequest() }
          return
        }
        guard effectiveAutomaticTranslation(for: article.feedID) else {
          invalidateTranslationRequest()
          return
        }
        requestTranslation(for: article, backend: translationBackend, force: false)
      }
  }

  private var readerLoading: some View {
    let loadRequest = selectedArticleLoadRequest
    return
      readerLifecycle
      .task(id: loadRequest) {
        await loadSelectedArticle(loadRequest)
      }
      .onChange(of: filterChangeToken) { oldValue, newValue in
        handleFilterChangeTokenUpdate(from: oldValue, to: newValue)
      }
  }

  private var readerSheets: some View {
    readerLoading
      .sheet(item: $excerptNoteArticle) { article in
        RSSExcerptNoteSheet(article: article, isSaveUnavailable: workflowIsBusy) { excerpt, note in
          saveExcerptNote(for: article, excerpt: excerpt, note: note)
        }
      }
      .sheet(isPresented: $presentation.isAddSubscriptionPresented) {
        RSSAddSubscriptionView(
          initialURL: presentation.subscriptionURLInput,
          onAdd: { value in presentation.addSubscription(value, to: store) }
        )
      }
      .sheet(
        item: $presentation.subscriptionDiscovery,
        onDismiss: { presentation.cancelSubscriptionDiscovery() }
      ) { discovery in
        RSSSubscriptionDiscoveryView(
          discovery: discovery,
          onCancel: { presentation.cancelSubscriptionDiscovery() },
          onAdd: { feedURLs in
            presentation.addDiscoveredSubscriptions(feedURLs, to: store)
          }
        )
      }
      .sheet(item: $highlightDraft) { draft in
        RSSHighlightEditorSheet(
          text: draft.text,
          initialNote: draft.initialNote,
          initialTags: draft.initialTags,
          initialColor: draft.initialColor,
          isSaveUnavailable: workflowIsBusy,
          onSave: { note, tags, color in
            saveHighlight(draft, note: note, tags: tags, color: color)
          }
        )
      }
      .sheet(isPresented: $showsHighlightCompilation) {
        makeHighlightCompilationSheet()
      }
      .sheet(item: $tagEditorArticle) { article in
        RSSArticleTagsSheet(
          article: article,
          onSave: { tags in
            store.setArticleTags(tags, for: article.id)
            selectedArticlePayload?.tags = store.articleHeader(id: article.id)?.tags ?? tags
            workflowMessage = String(localized: "文章标签已保存。")
            tagEditorArticle = nil
          }
        )
      }
  }

  private var readerAlerts: some View {
    readerSheets
      .rssReaderKeyboardTriage(
        isEnabled: !store.feeds.isEmpty,
        onAction: handleTriageShortcut
      )
      .alert("RSS 操作失败", isPresented: errorAlertBinding) {
        Button("确定") { presentation.errorMessage = nil }
      } message: {
        Text(presentation.errorMessage ?? "")
      }
  }

  private var filterChangeToken: RSSReaderFilterChangeToken {
    RSSReaderFilterChangeToken(
      scope: presentation.selectedScope,
      searchText: presentation.debouncedSearchText,
      unreadOnly: presentation.unreadOnly,
      sourceID: presentation.selectedSourceID,
      author: presentation.selectedAuthor,
      tag: presentation.selectedTag,
      dateRange: presentation.dateRange.rawValue,
      sortOrder: presentation.sortOrder.rawValue,
      mutationRevision: store.mutationRevision
    )
  }

  private func handleFilterChangeTokenUpdate(
    from oldValue: RSSReaderFilterChangeToken,
    to newValue: RSSReaderFilterChangeToken
  ) {
    let filterChanged = oldValue.filterOnly != newValue.filterOnly
    handleFilterChange(
      preservingArticle: oldValue.scope == newValue.scope,
      resetsDisplayLimit: filterChanged,
      resetsTransientState: filterChanged
    )
  }

  private func handleFilterChange(
    preservingArticle: Bool,
    resetsDisplayLimit: Bool,
    resetsTransientState: Bool
  ) {
    if resetsDisplayLimit {
      presentation.resetArticleDisplayLimit()
    }
    if !preservingArticle {
      presentation.selectedArticleID = nil
      presentation.selectedSourceID = nil
    }
    if resetsTransientState {
      selectedReaderText = ""
      allowRemoteImages = defaultRemoteImagesEnabled
    }
    presentation.synchronizeSelection(
      in: store,
      preservingExistingArticle: preservingArticle
    )
  }

  private func updateReaderLayout(isCompact: Bool) {
    guard isReaderCompact != isCompact else { return }
    isReaderCompact = isCompact
  }

  private var selectedReadingTheme: RSSReadingTheme {
    RSSReadingTheme(rawValue: readingThemeRawValue) ?? .system
  }

  private var selectedReadingThemeBinding: Binding<RSSReadingTheme> {
    Binding(
      get: { selectedReadingTheme },
      set: { readingThemeRawValue = $0.rawValue }
    )
  }

  private var selectedReadingFontFamilyBinding: Binding<ReaderFontFamily> {
    Binding(
      get: {
        ReaderFontFamily(rawValue: readingFontFamilyRawValue)
          ?? ReaderTypographyConfiguration.defaultFontFamily
      },
      set: { readingFontFamilyRawValue = $0.rawValue }
    )
  }

  private var selectedReadingTextAlignmentBinding: Binding<ReaderTextAlignment> {
    Binding(
      get: {
        ReaderTextAlignment(rawValue: readingTextAlignmentRawValue)
          ?? ReaderTypographyConfiguration.defaultTextAlignment
      },
      set: { readingTextAlignmentRawValue = $0.rawValue }
    )
  }

  private var selectedReadingCodeHighlightThemeBinding: Binding<ReaderCodeHighlightTheme> {
    Binding(
      get: {
        ReaderCodeHighlightTheme(rawValue: readingCodeHighlightThemeRawValue)
          ?? ReaderTypographyConfiguration.defaultCodeHighlightTheme
      },
      set: { readingCodeHighlightThemeRawValue = $0.rawValue }
    )
  }

  private var selectedReadingProgress: Double {
    guard let articleID = presentation.selectedArticleID else { return 0 }
    return readingProgressByArticle[articleID] ?? 0
  }

  @ViewBuilder
  private var readerSplitView: some View {
    if store.feeds.isEmpty {
      RSSReaderWelcomeView(
        onAdd: { presentation.isAddSubscriptionPresented = true },
        onDiscover: { value in presentation.addSubscription(value, to: store) }
      )
    } else {
      GeometryReader { geometry in
        let isWide = !WorkbenchLayoutMode.isCompactRSSReader(width: geometry.size.width)
        let showsArticleList = isWide || selectedArticleHeader == nil

        Group {
          if isWide {
            HSplitView {
              articleColumn
                .frame(
                  minWidth: 260,
                  idealWidth: 320,
                  maxWidth: 400,
                  maxHeight: .infinity
                )
                .layoutPriority(1)

              readerColumn(showsBackButton: false)
                .frame(
                  minWidth: 480,
                  idealWidth: 720,
                  maxWidth: .infinity,
                  maxHeight: .infinity
                )
                .layoutPriority(1)
            }
          } else if showsArticleList {
            articleColumn
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            readerColumn(showsBackButton: true)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
          updateReaderLayout(isCompact: !isWide)
        }
        .onChange(of: geometry.size.width) { _, width in
          updateReaderLayout(isCompact: WorkbenchLayoutMode.isCompactRSSReader(width: width))
        }
      }
    }
  }

  private var articleColumn: some View {
    RSSArticleList(
      store: store,
      presentation: presentation,
      searchDraft: presentation.searchDraft,
      selectedArticleID: $presentation.selectedArticleID,
      workflowIsBusy: workflowIsBusy,
      readingProgressByArticle: readingProgressByArticle,
      onBatchSaveToKnowledge: saveArticlesToKnowledge
    )
  }

  private func readerColumn(showsBackButton: Bool) -> some View {
    // Keep the last loaded payload in the view tree while a newly selected
    // article is fetched. `selectedArticle` is action-safe and only returns a
    // payload whose identity matches the current selection; the retained
    // payload below is only used as a visually covered loading surface.
    let rawArticle = selectedArticlePayload
    let displayedArticle = rawArticle.map { presentation.effectiveArticle(for: $0) }
    let actionArticle = selectedArticle
    let metrics = displayedArticle.map { presentation.readerMetrics(for: $0) }
    let isTruncated = actionArticle.map { presentation.isTruncatedCandidate($0) } ?? false
    let isShowingFullText =
      actionArticle.map { presentation.isShowingFullText(for: $0.id) } ?? false
    let isFetchingFullText =
      actionArticle.map { presentation.isFetchingFullText(for: $0.id) } ?? false
    return RSSArticleReader(
      articleHeader: selectedArticleHeader,
      article: displayedArticle,
      isLoading: selectedArticleIsLoading,
      loadError: selectedArticleLoadError,
      feedTitle: selectedFeedTitle,
      feedIconURL: selectedFeed.flatMap { store.faviconURLByFeedID[$0.id] ?? $0.iconURL },
      highlights: displayedArticle.map { store.highlights(for: $0.id) } ?? [],
      hasRenderableBody: metrics?.hasRenderableBody ?? false,
      readingMinutes: metrics?.readingMinutes ?? 1,
      allowRemoteImages: $allowRemoteImages,
      selectedText: readerSelectionBinding(for: rawArticle?.id),
      readingFontSize: $readingFontSize,
      readingLineSpacing: $readingLineSpacing,
      readingParagraphSpacing: $readingParagraphSpacing,
      readingFontFamily: selectedReadingFontFamilyBinding,
      readingTextAlignment: selectedReadingTextAlignmentBinding,
      readingCodeHighlightTheme: selectedReadingCodeHighlightThemeBinding,
      readingTheme: selectedReadingThemeBinding,
      readingProgress: selectedReadingProgress,
      onReadingProgress: { progress in
        if let articleID = actionArticle?.id {
          recordReadingProgress(progress, for: articleID)
        }
      },
      onBack: showsBackButton
        ? {
          presentation.selectedArticleID = nil
        } : nil,
      onRetryLoad: { selectedArticleReloadToken &+= 1 },
      onOpenOriginal: openOriginal,
      onToggleStarred: toggleSelectedArticleStarred,
      onToggleRead: toggleSelectedArticleRead,
      onNavigationError: { message in workflowMessage = message },
      onBeginHighlight: { beginHighlight(withNote: false) },
      onBeginNote: { beginHighlight(withNote: true) },
      onEditTags: { tagEditorArticle = selectedArticle },
      onDeleteHighlight: { store.deleteHighlight($0) },
      onSaveToKnowledge: saveToKnowledge,
      onAddExcerptNote: { excerptNoteArticle = $0 },
      onInsertReference: insertReference,
      onCreateInspirationDraft: createInspirationDraft,
      translation: selectedTranslation,
      translationBackend: translationBackendBinding,
      translationTargetCode: $translationTargetCode,
      translationCustomLanguage: $translationCustomLanguage,
      automaticTranslation: $automaticTranslationEnabled,
      isAppleTranslationAvailable: RSSReaderUserPreferences.isAppleTranslationAvailable,
      translationIsRunning: translationIsRunning,
      translationError: translationError,
      dataSharingConsent: workbenchStore.ai.dataSharingConsent,
      onTranslate: { backend in
        guard let actionArticle else { return }
        requestTranslation(for: actionArticle, backend: backend, force: true)
      },
      onClearTranslation: clearSelectedTranslation,
      onOpenAISettings: openAISettings,
      workflowIsBusy: workflowIsBusy,
      isTruncatedCandidate: isTruncated,
      isShowingFullText: isShowingFullText,
      isFetchingFullText: isFetchingFullText,
      fullTextError: actionArticle.flatMap { presentation.fullTextError(for: $0.id) },
      isOutsideFilteredResults: presentation.isSelectedArticleOutsideMatchingResults(in: store),
      onReturnToResults: presentation.returnToArticleResults,
      automaticFullTextExtraction: $automaticFullTextExtractionEnabled,
      onToggleFullText: {
        guard let actionArticle else { return }
        presentation.toggleFullText(for: actionArticle, store: store)
        if effectiveAutomaticTranslation(for: actionArticle.feedID) {
          requestTranslation(for: actionArticle, backend: translationBackend, force: false)
        }
      },
      onRefreshFullText: {
        guard let actionArticle else { return }
        Task {
          await presentation.fetchFullText(
            for: actionArticle,
            store: store,
            forceRefresh: true
          )
        }
      },
      onOpenRSSNetworkSettings: openRSSNetworkSettings,
      allowsPrivateNetworkAccess: store.privateNetworkAccessEnabled,
      mediaAssets: displayedArticle.map { store.cachedAssets(for: $0.id) } ?? [],
      mediaCacheDirectoryURL: store.mediaCacheDirectoryURL,
      aiSummary: selectedArticleAISummary,
      isGeneratingAISummary: isSelectedArticleGeneratingAISummary,
      aiSummaryError: selectedArticleAISummaryError,
      findBarToggleTrigger: findBarToggleTrigger,
      onGenerateAISummary: generateAISummary,
      onApplySuggestedTags: { article, tags in
        applySuggestedTags(tags, to: article)
      },
      onSaveCachedImageToKnowledge: saveCachedImageToKnowledge,
      onUpdateHighlightColor: { id, color in
        store.updateHighlightColor(id, color: color)
      },
      onOpenHighlightCompilation: {
        showsHighlightCompilation = true
      },
      onInsertPodcastTimestamp: insertPodcastTimestampFromReader
    )
    .environment(
      \.rssOnDeviceAISummaryAction,
      workbenchStore.ai.appleFoundationModelAvailability.isAvailable
        ? RSSOnDeviceAISummaryAction { article in generateOnDeviceAISummary(for: article) }
        : nil
    )
  }
}
