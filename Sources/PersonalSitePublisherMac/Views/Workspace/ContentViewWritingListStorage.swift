import Combine
import SwiftUI

/// Scene restoration is kept beside the scene instead of in shared defaults.
/// Observing list choices here also keeps typing out of the root store.
struct WritingListWindowStorageModifier: ViewModifier {
  @ObservedObject var state: WritingListWindowPresentationState
  let windowSession: WorkspaceWindowSession
  @SceneStorage("workspace.writingList.searchText") private var searchText = ""
  @SceneStorage("workspace.writingList.filter") private var filter = "all"
  @SceneStorage("workspace.writingList.displayMode") private var displayMode = "flat"
  @SceneStorage("workspace.writingList.sortOrder") private var sortOrder = "updatedNewest"
  @SceneStorage("workspace.writingList.expandedFolderIDs") private var expandedFolderIDs = ""
  @SceneStorage("workspace.writingTabs") private var writingTabsData = ""
  @State private var didRestoreWritingTabs = false

  init(windowSession: WorkspaceWindowSession) {
    self.windowSession = windowSession
    _state = ObservedObject(wrappedValue: windowSession.writingListState)
  }

  func body(content: Content) -> some View {
    content
      .onAppear {
        persist(
          state.restoreStorageIfNeeded(
            searchText: searchText,
            filterRawValue: filter, displayModeRawValue: displayMode,
            sortOrderRawValue: sortOrder, expandedFolderIDsData: expandedFolderIDs))
        if !didRestoreWritingTabs {
          let session = windowSession
          didRestoreWritingTabs = true
          session.restoreWritingTabs(from: writingTabsData)
          writingTabsData = session.writingTabsState.encodedStorageString
        }
      }
      .onChange(of: state.storageValues) { _, values in persist(values) }
      .onReceive(tabsChangePublisher) { _ in
        guard didRestoreWritingTabs else { return }
        let session = windowSession
        DispatchQueue.main.async {
          writingTabsData = session.writingTabsState.encodedStorageString
        }
      }
  }

  private var tabsChangePublisher: AnyPublisher<Void, Never> {
    windowSession.writingTabsState.objectWillChange.eraseToAnyPublisher()
  }

  private func persist(_ values: WritingListWindowPresentationState.StorageValues) {
    searchText = values.searchText
    filter = values.filterRawValue
    displayMode = values.displayModeRawValue
    sortOrder = values.sortOrderRawValue
    expandedFolderIDs = values.expandedFolderIDsData
  }
}
