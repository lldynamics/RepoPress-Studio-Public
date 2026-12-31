import Combine
import Foundation

/// Observation boundary for the app's command menus. Publishing messages,
/// repository progress and token-by-token AI responses must not invalidate an
/// open menu; only state that changes command availability or presentation is
/// forwarded.
@MainActor
public final class WorkbenchCommandPresentationFeatureFacade: ObservableObject {
  private unowned let store: WorkbenchStore
  private lazy var changes = WorkbenchPresentationChanges(objectWillChange, menu: true)

  init(store: WorkbenchStore) {
    self.store = store
    changes.observe(store.publishingStore.$selectedDraftID)
    changes.observe(store.publishingStore.$selectedSection)
    changes.observe(store.publishingStore.$isInspectorPresented)
    changes.observe(store.publishingStore.$draftNavigationHistory)
    changes.observe(store.publishingStore.documents.$drafts.map { $0.map(\.id) })
    changes.observe(
      store.publishingStore.publishSession.$localSitePreviewRuntimeStatus.map(\.isRunning))
    changes.observe(store.aiWorkspaceStore.publisher(for: \.isAIPublishingAssistantPresented))
  }

  public var isInspectorPresented: Bool {
    store.isInspectorPresented
  }

  public var selectedDraftID: UUID? {
    store.selectedDraftID
  }

  public var selectedSection: WorkspaceSection {
    store.selectedSection
  }

  public var isLocalSitePreviewRunning: Bool {
    store.localSitePreviewRuntimeStatus.isRunning
  }

  public var canNavigateBackwardInDraftHistory: Bool {
    store.canNavigateBackwardInDraftHistory
  }

  public var canNavigateForwardInDraftHistory: Bool {
    store.canNavigateForwardInDraftHistory
  }

  public var isAIAssistantPresented: Bool {
    store.isAIPublishingAssistantPresented
  }
}
