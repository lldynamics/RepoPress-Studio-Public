import Combine
import Foundation

/// The exact shared state that can change the root workbench presentation.
///
/// Profile menus, repository progress, editor typing, RSS updates, and AI
/// streaming remain on their feature facades so they cannot invalidate the
/// complete `ContentView` hierarchy.
@MainActor
public final class WorkbenchRootPresentationFeatureFacade: ObservableObject {
  private unowned let store: WorkbenchStore
  private lazy var changes = WorkbenchPresentationChanges(objectWillChange)
  private var didPrepareInitialWindowPresentation = false

  init(store: WorkbenchStore) {
    self.store = store
    changes.observe(store.publishingStore.$selectedDraftID)
    changes.observe(store.publishingStore.$selectedSection)
    changes.observe(store.publishingStore.$isInspectorPresented)
    changes.observe(store.persistenceStore.$recoveryMessage)
    changes.observe(store.persistenceStore.$isRecoveryWriteProtected)
    changes.observe(store.aiWorkspaceStore.publisher(for: \.isAIPublishingAssistantPresented))
  }

  public var selectedDraftID: UUID? { store.selectedDraftID }
  public var selectedSection: WorkspaceSection { store.selectedSection }
  public var isInspectorPresented: Bool { store.isInspectorPresented }
  public var persistenceRecoveryMessage: String? { store.persistenceRecoveryMessage }
  public var isPersistenceRecoveryWriteProtected: Bool {
    store.isPersistenceRecoveryWriteProtected
  }
  public var isAssistantPresented: Bool { store.isAIPublishingAssistantPresented }

  public func hideAssistant() {
    store.hideAIPublishingAssistant()
  }

  /// Reset restored visibility once per workbench, not once per window.
  public func prepareInitialWindowPresentation() {
    guard !didPrepareInitialWindowPresentation else { return }
    didPrepareInitialWindowPresentation = true
    hideAssistant()
    store.setInspectorPresented(true)
  }
}

/// Publish committed values once per run-loop turn. Layout updates must
/// also run during tracking. Menu changes wait for the normal mode.
@MainActor
final class WorkbenchPresentationChanges {
  private let publisher: ObservableObjectPublisher
  private let modes: [RunLoop.Mode]
  private var subscriptions = Set<AnyCancellable>()
  private var scheduled = false

  init(_ publisher: ObservableObjectPublisher, menu: Bool = false) {
    self.publisher = publisher
    modes = menu ? [.default] : [.default, RunLoop.Mode("NSEventTrackingRunLoopMode")]
  }

  func observe<P: Publisher>(_ source: P) where P.Failure == Never, P.Output: Equatable {
    source.removeDuplicates().dropFirst()
      .sink { [weak self] _ in self?.schedule() }
      .store(in: &subscriptions)
  }

  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    RunLoop.main.perform(inModes: modes) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.scheduled = false
        self.publisher.send()
      }
    }
  }
}
