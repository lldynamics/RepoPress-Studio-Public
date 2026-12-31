import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

enum WorkspaceSidebarMetrics {
  static let horizontalPadding: CGFloat = 12
  static let headerVerticalPadding: CGFloat = 10
  static let toolbarVerticalPadding: CGFloat = 8
  static let rowInsets = EdgeInsets(
    top: WorkbenchSpacing.tight, leading: WorkbenchSpacing.control, bottom: WorkbenchSpacing.tight,
    trailing: WorkbenchSpacing.control)
}

struct WorkspaceContextListHeader<Subtitle: View, Actions: View>: View {
  let title: LocalizedStringKey
  var allowsStackedSubtitle = false
  @ViewBuilder let subtitle: () -> Subtitle
  @ViewBuilder let actions: () -> Actions

  @ViewBuilder var body: some View {
    if allowsStackedSubtitle {
      ViewThatFits(in: .horizontal) {
        headerLine.fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          HStack(spacing: 4) {
            Text(title).font(.workbenchSectionTitle).layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 4) { actions() }.controlSize(.small)
          }
          subtitle().font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        }
      }
    } else {
      headerLine
    }
  }

  private var headerLine: some View {
    HStack(alignment: .center, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        // Keep the section name whole; longer localized actions yield first.
        Text(title)
          .font(.workbenchSectionTitle)
          .lineLimit(1)
          .minimumScaleFactor(0.85)
        subtitle()
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
      }
      .layoutPriority(1)

      Spacer(minLength: 8)

      HStack(spacing: 4) {
        actions()
      }
      .controlSize(.small)
      .frame(minHeight: 28, alignment: .center)
    }
    .frame(minHeight: 38)
  }
}

struct WorkspaceSidebarHeaderIcon: View {
  let systemName: String

  init(_ systemName: String) {
    self.systemName = systemName
  }

  var body: some View {
    Image(systemName: systemName)
      .font(.system(size: WorkbenchIconSize.toolbar, weight: .medium))
      .frame(width: 28, height: 28)
      .contentShape(Rectangle())
  }
}

struct WorkspacePrimarySidebar: View {
  let store: WorkbenchStore
  let selectedSection: WorkspaceSection
  let selectedDraftID: UUID?
  let writingListState: WritingListWindowPresentationState
  @Binding var contentHealthFilter: ContentHealthContextFilter
  @Binding var imageWorkbenchContextStage: ImageWorkbenchContextStage
  let imageBrowserSession: RepositoryImageBrowserSession
  @Binding var repositoryContextStage: RepositoryContextStage
  @ObservedObject var contentHealthSidebarProjection: ContentHealthSidebarProjection
  let rssStore: RSSReaderStore
  let rssPresentation: RSSReaderPresentationState
  let onSelectSection: (WorkspaceSection) -> Void
  let onSelectDraft: (UUID?) -> Void
  let onFocusDraft: (UUID, WorkspaceSection) -> Void

  init(
    store: WorkbenchStore,
    selectedSection: WorkspaceSection,
    selectedDraftID: UUID?,
    writingListState: WritingListWindowPresentationState,
    contentHealthFilter: Binding<ContentHealthContextFilter>,
    imageWorkbenchContextStage: Binding<ImageWorkbenchContextStage>,
    imageBrowserSession: RepositoryImageBrowserSession,
    repositoryContextStage: Binding<RepositoryContextStage>,
    contentHealthSidebarProjection: ContentHealthSidebarProjection,
    rssStore: RSSReaderStore,
    rssPresentation: RSSReaderPresentationState,
    onSelectSection: @escaping (WorkspaceSection) -> Void,
    onSelectDraft: @escaping (UUID?) -> Void,
    onFocusDraft: @escaping (UUID, WorkspaceSection) -> Void
  ) {
    self.store = store
    self.selectedSection = selectedSection
    self.selectedDraftID = selectedDraftID
    self.writingListState = writingListState
    _contentHealthFilter = contentHealthFilter
    _imageWorkbenchContextStage = imageWorkbenchContextStage
    self.imageBrowserSession = imageBrowserSession
    _repositoryContextStage = repositoryContextStage
    self.contentHealthSidebarProjection = contentHealthSidebarProjection
    self.rssStore = rssStore
    self.rssPresentation = rssPresentation
    self.onSelectSection = onSelectSection
    self.onSelectDraft = onSelectDraft
    self.onFocusDraft = onFocusDraft
  }

  var body: some View {
    // Each section's root (knowledge-source-list, rss-reader-sidebar,
    // workspace-quick-search) must stay a separate container inside the sidebar.
    sidebarContent
      .background(WorkbenchSurface.sidebar)
      .workbenchAccessibilityContainer(identifier: "workspace-sidebar", label: Text("侧栏"))
  }

  private var sidebarContent: some View {
    VStack(spacing: 0) {
      if showsContextList {
        contextList
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        WorkspaceQuickSearchView(
          store: store,
          scope: quickSearchScope,
          selectedSection: selectedSection,
          onSelectSection: { section in
            if section == .contentHealth { contentHealthFilter = .overview }
            onSelectSection(section)
          },
          contentHealthSidebarProjection: contentHealthSidebarProjection,
          contentHealthFilter: selectedSection == .contentHealth
            ? $contentHealthFilter
            : nil,
          imageWorkbenchContextStage: selectedSection == .images
            ? $imageWorkbenchContextStage
            : nil,
          imageBrowserSession: imageBrowserSession,
          repositoryContextStage: WorkspaceNavigationRouteDescriptor.primarySection(
            for: selectedSection) == .sync
            ? $repositoryContextStage
            : nil
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var showsContextList: Bool {
    selectedSection == .writing
      || selectedSection == .library
      || selectedSection == .rss
  }

  private var quickSearchScope: WorkspaceQuickSearchScope {
    switch selectedSection {
    case .images:
      return .imageResources
    case .contentHealth:
      return .aiFixes
    case .writing, .library, .rss, .sync:
      return .recent
    }
  }

  @ViewBuilder
  private var contextList: some View {
    switch selectedSection {
    case .writing:
      WritingDraftColumn(
        store: store,
        isCompact: true,
        selectedDraftID: selectedDraftID,
        onSelectDraft: onSelectDraft,
        onFocusDraft: onFocusDraft,
        writingListState: writingListState
      )
    case .library:
      KnowledgeSourceListColumn(store: store, knowledge: store.knowledge)
    case .rss:
      RSSReaderWorkspaceSidebar(
        store: rssStore,
        presentation: rssPresentation,
        workbenchStore: store
      )
    default:
      EmptyView()
    }
  }
}
