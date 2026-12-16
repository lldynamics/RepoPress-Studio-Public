import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

struct MetadataColumn: View {
  private let store: WorkbenchStore
  let selectedSection: WorkspaceSection
  let selectedDraftID: UUID?
  let imageBrowserSession: RepositoryImageBrowserSession
  let onOpenImageDraft: (UUID) -> Void
  @Binding private var selectedTab: WorkspaceInspectorTab
  let selectedHealthIssue: ContentHealthIssueSelection?
  let healthInspectorActions: ContentHealthInspectorActions
  let onNavigatePublishIssue: (UUID, PublishReadinessTarget) -> Void
  let onRequestAIFix: (UUID, PublishReadinessTarget) -> Void
  @ObservedObject private var publishStatus: WorkbenchPublishStatusFeatureFacade
  let rssStore: RSSReaderStore
  let rssPresentation: RSSReaderPresentationState
  let windowSession: WorkspaceWindowSession
  @Binding private var repositoryChangedFileSelection: RepositoryChangedFileSelection?
  @Binding private var aiChatSurfaceState: AIChatSurfaceState
  @Binding private var knowledgeInspectorPresentation: KnowledgeLibraryInspectorPresentationState
  private let aiChatOperationSession: AIChatSurfaceOperationSession
  let prioritizesChecks: Bool
  @ObservedObject private var articlePresentation: ArticleInspectorPresentationState

  init(
    store: WorkbenchStore,
    selectedSection: WorkspaceSection,
    selectedDraftID: UUID?,
    imageBrowserSession: RepositoryImageBrowserSession,
    onOpenImageDraft: @escaping (UUID) -> Void,
    rssStore: RSSReaderStore,
    rssPresentation: RSSReaderPresentationState,
    windowSession: WorkspaceWindowSession,
    selectedHealthIssue: ContentHealthIssueSelection?,
    healthInspectorActions: ContentHealthInspectorActions,
    onNavigatePublishIssue: @escaping (UUID, PublishReadinessTarget) -> Void,
    onRequestAIFix: @escaping (UUID, PublishReadinessTarget) -> Void,
    repositoryChangedFileSelection: Binding<RepositoryChangedFileSelection?>,
    aiChatSurfaceState: Binding<AIChatSurfaceState>,
    knowledgeInspectorPresentation: Binding<KnowledgeLibraryInspectorPresentationState>,
    aiChatOperationSession: AIChatSurfaceOperationSession,
    prioritizesChecks: Bool = false,
    articlePresentation: ArticleInspectorPresentationState
  ) {
    self.store = store
    self.selectedSection = selectedSection
    self.selectedDraftID = selectedDraftID
    self.imageBrowserSession = imageBrowserSession
    self.onOpenImageDraft = onOpenImageDraft
    let session = ObservedObject(wrappedValue: windowSession).projectedValue
    _selectedTab = session.inspectorTab
    self.selectedHealthIssue = selectedHealthIssue
    self.healthInspectorActions = healthInspectorActions
    self.onNavigatePublishIssue = onNavigatePublishIssue
    self.onRequestAIFix = onRequestAIFix
    _publishStatus = ObservedObject(wrappedValue: store.publishStatus)
    self.rssStore = rssStore
    self.rssPresentation = rssPresentation
    self.windowSession = windowSession
    _repositoryChangedFileSelection = repositoryChangedFileSelection
    _aiChatSurfaceState = aiChatSurfaceState
    _knowledgeInspectorPresentation = knowledgeInspectorPresentation
    self.aiChatOperationSession = aiChatOperationSession
    _articlePresentation = ObservedObject(wrappedValue: articlePresentation)
    self.prioritizesChecks = prioritizesChecks
  }

  var body: some View {
    VStack(spacing: 0) {
      Group {
        if WorkbenchTextScale.current > 1.15 && visibleTabs.count >= 3 {
          WorkbenchScaledMenuPicker(
            title: String(localized: "详情栏标签"),
            selection: Binding(
              get: { selectedTab.rawValue },
              set: { rawValue in
                if let resolved = WorkspaceInspectorTab(rawValue: rawValue) {
                  selectedTab = resolved
                }
              }
            ),
            options: visibleTabs.map { tab in
              let count = tab == .publish ? pendingCount : 0
              let label =
                count > 0
                ? String(localized: "发布检查 · \(count)")
                : tabTitle(for: tab)
              return .init(value: tab.rawValue, title: label)
            },
            accessibilityIdentifier: "workspace-inspector-tabs"
          )
        } else {
          Picker("详情栏", selection: $selectedTab) {
            ForEach(visibleTabs) { tab in
              let count = tab == .publish ? pendingCount : 0
              if count > 0 {
                Text("发布检查 · \(count)").tag(tab)
              } else {
                Text(tabTitle(for: tab)).tag(tab)
              }
            }
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .accessibilityLabel("详情栏标签")
          .accessibilityValue(tabTitle(for: selectedTab))
          .accessibilityIdentifier("workspace-inspector-tabs")
        }
      }
      .padding(WorkbenchSpacing.control)
      .onChange(of: selectedSection, initial: true) { _, _ in
        if !visibleTabs.contains(selectedTab) {
          selectedTab = .information
        }
      }
      Divider()
      ZStack {
        switch selectedTab {
        case .information:
          informationContent
            .environment(\.showPublishChecks) { selectedTab = .publish }
        case .assistant:
          GeometryReader { geometry in
            AIChatContextInspectorView(
              store: store,
              selectedDraftID: selectedDraftID,
              usesWindowDraftSelection: true,
              surfaceState: $aiChatSurfaceState,
              operationSession: aiChatOperationSession
            )
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .clipped()
          }
        case .publish:
          // Checks only; publishing runs in the window's publish session, so
          // nothing here has to outlive the tab while it is hidden.
          PublishChecklistView(
            publishingFacade: store.publishing,
            store: store,
            draftID: selectedDraftID,
            onNavigateIssue: onNavigatePublishIssue,
            onRequestAIFix: onRequestAIFix
          )
          .accessibilityElement(children: .contain)
          .accessibilityIdentifier("workspace-publish-inspector")
        }
      }
      // Non-scrolling content such as empty states must claim the remaining
      // height; otherwise the whole stack, tabs included, is centered.
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(WorkbenchSurface.inspector)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace-inspector")
    .accessibilityLabel("工作区详情栏")
  }

  private var pendingCount: Int {
    ArticlePublishAttention.make(store: store, draftID: selectedDraftID)?.pendingCount ?? 0
  }

  private var visibleTabs: [WorkspaceInspectorTab] {
    switch selectedSection {
    case .library, .rss:
      return [.information, .assistant]
    case .writing, .sync, .contentHealth, .images:
      return WorkspaceInspectorTab.allCases
    }
  }

  private func tabTitle(for tab: WorkspaceInspectorTab) -> String {
    guard tab == .information else { return tab.title }
    switch selectedSection {
    case .writing, .images:
      return String(localized: "信息")
    case .library:
      return String(localized: "资料详情")
    case .rss:
      return String(localized: "阅读详情")
    case .sync:
      return String(localized: "仓库详情")
    case .contentHealth:
      return String(localized: "问题详情")
    }
  }

  @ViewBuilder
  private var informationContent: some View {
    if selectedSection == .contentHealth {
      ContentHealthSelectedIssueInspector(
        selectedIssue: selectedHealthIssue, actions: healthInspectorActions
      )
    } else {
      switch WorkspaceInspectorPresentation.route(for: selectedSection) {
      case .repository:
        RepositoryContextInspectorView(
          store: store, changedFileSelection: $repositoryChangedFileSelection
        )
      case .knowledgeLibrary:
        KnowledgeInspectorContentView(
          store: store, knowledge: store.knowledge,
          presentation: $knowledgeInspectorPresentation
        )
      case .rssLibrary:
        RSSReaderInspectorPanel(
          rssStore: rssStore, presentation: rssPresentation, workbenchStore: store,
          selectedDraftID: selectedDraftID, onOpenDraft: onOpenImageDraft,
          onOpenDocument: { documentID in
            guard store.knowledge.revealDocument(documentID) else { return }
            windowSession.selectContext(section: .library, draftID: selectedDraftID) { section, _ in
              store.selectSection(section)
            }
          }
        )
      case .articleImages:
        RepositoryImageInspectorHost(
          store: store, session: imageBrowserSession, onOpenDraft: onOpenImageDraft
        )
      case .articleMetadata, .articleChecks:
        articleInspector
      case .aiAssistant, .unavailable:
        EmptyStateView(
          title: "当前页面没有详情栏", message: "此页面的操作已集中在主内容区。",
          systemImage: "sidebar.right", density: .compactPane
        )
      }
    }
  }

}

private struct KnowledgeInspectorContentView: View {
  let store: WorkbenchStore
  @ObservedObject var knowledge: KnowledgeStore
  @Binding var presentation: KnowledgeLibraryInspectorPresentationState

  @ViewBuilder
  var body: some View {
    if let document = knowledge.selectedDocument {
      KnowledgeLibraryInspectorPanel(
        store: store,
        knowledge: knowledge,
        document: document,
        activeSearchResult: activeKnowledgeSearchResult,
        onEditMetadata: { presentation.editMetadata(for: document) },
        onAddAnnotation: { presentation.addAnnotation(to: document) },
        onAnnotateSearchHit: {
          presentation.annotateSearchResult(
            activeKnowledgeSearchResult,
            in: document
          )
        },
        onEditAnnotation: { presentation.editAnnotation($0) },
        onDeleteAnnotation: { annotationID in
          Task { await knowledge.deleteAnnotation(annotationID) }
        },
        onOpenSourceHistory: {
          presentation.openSourceHistory(for: document.id)
        },
        onReportContentIssue: {
          presentation.openSourceHistory(
            for: document.id,
            preparesLocalRepairOnAppear: true
          )
        }
      )
    } else {
      EmptyStateView(
        title: "没有选中的资料",
        message: "从左侧资料列表选择一项后，这里会显示批注、相关内容和版本操作。",
        systemImage: "sidebar.right",
        density: .compactPane
      )
    }
  }

  private var activeKnowledgeSearchResult: KnowledgeSearchResult? {
    guard let result = knowledge.selectedSearchResult,
      result.document.id == knowledge.selectedDocumentID
    else { return nil }
    return result
  }

}

extension MetadataColumn {
  @ViewBuilder
  fileprivate var articleInspector: some View {
    if let selectedDraftID, let fallbackDraft = store.draft(for: selectedDraftID) {
      let draft = Binding<ArticleDraft>(
        get: { store.draft(for: selectedDraftID) ?? fallbackDraft },
        set: { store.updateDraftMetadataFromEditor($0) }
      )
      WorkspaceTaskInspector(
        section: selectedSection,
        draft: draft,
        store: store,
        rssStore: rssStore,
        presentation: articlePresentation,
        prioritizesChecks: prioritizesChecks
      )
    } else {
      EmptyStateView(
        title: "没有元数据",
        message: "选择或新建文章后，这里会显示文章头信息（Front Matter）、SEO、图片、检查和发布任务。",
        systemImage: "sidebar.right",
        density: .compactPane,
        actionTitle: "新建文章",
        actionSystemImage: "square.and.pencil",
        action: {
          store.createDraft()
          store.selectSection(.writing)
        }
      )
    }
  }

}
