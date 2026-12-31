import Combine
import Foundation

@MainActor
public final class WorkbenchShellFeatureFacade: ObservableObject {
  private unowned let store: WorkbenchStore
  private lazy var changes = WorkbenchPresentationChanges(objectWillChange)

  init(store: WorkbenchStore) {
    self.store = store
    changes.observe(store.publishingStore.$profiles)
    changes.observe(store.publishingStore.$activeProfileID)
    changes.observe(store.publishingStore.$selectedDraftID)
    changes.observe(store.publishingStore.$selectedSection)
    changes.observe(store.publishingStore.$isInspectorPresented)
    changes.observe(store.repositoryStore.$repositoryScanState)
    changes.observe(store.persistenceStore.$recoveryMessage)
    changes.observe(store.persistenceStore.$isRecoveryWriteProtected)
  }

  public var activeProfileName: String {
    store.activeProfile.name
  }

  public var publishingProfiles: [SiteProfile] {
    store.publishingProfiles
  }

  public var activeProfile: SiteProfile {
    store.activeProfile
  }

  public var activeProfileID: UUID {
    store.activeProfileID
  }

  public var selectedDraftID: UUID? {
    store.selectedDraftID
  }

  public var selectedSection: WorkspaceSection {
    store.selectedSection
  }

  public var isInspectorPresented: Bool {
    store.isInspectorPresented
  }

  public var persistenceRecoveryMessage: String? {
    store.persistenceRecoveryMessage
  }

  public var isPersistenceRecoveryWriteProtected: Bool {
    store.isPersistenceRecoveryWriteProtected
  }

  public func selectSection(_ section: WorkspaceSection) {
    store.selectSection(section)
  }
}
